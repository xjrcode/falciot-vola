import SwiftUI
import CryptoKit

/// GraphQL is a meta-type, not a stored one: a POST whose body type is `application/graphql`
/// (the body text is the JSON `{"query": …, "variables": …}`).
enum GraphQL {
    static let mime = "application/graphql"
    static let label = "GraphQL"
    static let emptyBody = "{\"query\":\"\",\"variables\":{}}"

    static func isGraphQL(_ r: Request) -> Bool { r.method.uppercased() == "POST" && r.body?.mimeType == mime }

    /// The method shown for a request: for the meta-type, the kind of operation it runs (`badge`: QRY, MUT, SUB, or
    /// the neutral GQL when that cannot be told).
    static func displayMethod(_ r: Request) -> String { isGraphQL(r) ? badge(operationKind(r)) : r.method }

    static func makeGraphQL(_ r: inout Request) {
        r.method = "POST"
        var b = r.body ?? RequestBody()
        b.mimeType = mime
        if (b.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { b.text = emptyBody }
        r.body = b
        var headers = r.headers ?? []
        if let i = headers.firstIndex(where: { $0.name.lowercased() == "content-type" }) { headers[i].value = "application/json" }
        else { headers.insert(KV(name: "Content-Type", value: "application/json"), at: 0) }
        r.headers = headers
    }

    /// Leaving the meta-type keeps the body: it is JSON already.
    static func setMethod(_ method: String, on r: inout Request) {
        if method == label { makeGraphQL(&r); return }
        if isGraphQL(r) { r.body?.mimeType = "application/json" }
        r.method = method
    }

    static let introspectionQuery = """
    query IntrospectionQuery { __schema { queryType { name } mutationType { name } subscriptionType { name }
      types { kind name description
        fields(includeDeprecated: true) { name description isDeprecated args { name description defaultValue type { ...TypeRef } } type { ...TypeRef } }
        inputFields { name description defaultValue type { ...TypeRef } }
        enumValues(includeDeprecated: true) { name description isDeprecated }
        possibleTypes { name } } } }
    fragment TypeRef on __Type { kind name ofType { kind name ofType { kind name ofType { kind name ofType { kind name ofType { kind name ofType { kind name ofType { kind name } } } } } } } }
    """

    static func introspectionBody() -> String {
        Renderer.compactJSON(.object([KeyVal(key: "query", value: .string(introspectionQuery)), KeyVal(key: "operationName", value: .string("IntrospectionQuery"))]))
    }
}

// MARK: - Schema

indirect enum GQLTypeRef: Equatable, Sendable {
    case named(String)
    case list(GQLTypeRef)
    case nonNull(GQLTypeRef)

    init(_ j: JSONValue?) {
        switch j?["kind"]?.string {
        case "NON_NULL": self = .nonNull(GQLTypeRef(j?["ofType"]))
        case "LIST": self = .list(GQLTypeRef(j?["ofType"]))
        default: self = .named(j?["name"]?.string ?? "String")
        }
    }

    /// `[User!]!`
    var text: String {
        switch self {
        case .named(let n): return n
        case .list(let t): return "[" + t.text + "]"
        case .nonNull(let t): return t.text + "!"
        }
    }
    var base: String {
        switch self {
        case .named(let n): return n
        case .list(let t), .nonNull(let t): return t.base
        }
    }
    var isRequired: Bool { if case .nonNull = self { return true }; return false }
    var isList: Bool {
        switch self {
        case .list: return true
        case .nonNull(let t): return t.isList
        case .named: return false
        }
    }
}

struct GQLArg: Equatable, Sendable {
    var name: String
    var type: GQLTypeRef
    var description: String?
    var defaultValue: String?
}

struct GQLField: Equatable, Sendable {
    var name: String
    var type: GQLTypeRef
    var args: [GQLArg] = []
    var description: String?
    var deprecated = false
}

struct GQLType: Equatable, Sendable {
    var name: String
    var kind: String                // OBJECT, INTERFACE, UNION, ENUM, INPUT_OBJECT, SCALAR
    var fields: [GQLField] = []
    var inputFields: [GQLArg] = []
    var enumValues: [String] = []
    var possibleTypes: [String] = []
    var isComposite: Bool { kind == "OBJECT" || kind == "INTERFACE" || kind == "UNION" }
}

struct GQLSchema: Equatable, Sendable {
    var queryType: String?
    var mutationType: String?
    var subscriptionType: String?
    var types: [String: GQLType] = [:]

    /// Accepts the whole response (`{"data": {"__schema": …}}`) or the schema object itself.
    init?(json: JSONValue) {
        guard let s = json["data"]?["__schema"] ?? json["__schema"], case .array(let list)? = s["types"] else { return nil }
        queryType = s["queryType"]?["name"]?.string
        mutationType = s["mutationType"]?["name"]?.string
        subscriptionType = s["subscriptionType"]?["name"]?.string
        func args(_ v: JSONValue?) -> [GQLArg] {
            guard case .array(let a)? = v else { return [] }
            return a.map { GQLArg(name: $0["name"]?.string ?? "", type: GQLTypeRef($0["type"]), description: $0["description"]?.string, defaultValue: $0["defaultValue"]?.string) }
        }
        for t in list {
            guard let name = t["name"]?.string else { continue }
            var type = GQLType(name: name, kind: t["kind"]?.string ?? "SCALAR")
            if case .array(let fs)? = t["fields"] {
                type.fields = fs.map { GQLField(name: $0["name"]?.string ?? "", type: GQLTypeRef($0["type"]), args: args($0["args"]),
                                                description: $0["description"]?.string, deprecated: $0["isDeprecated"]?.bool ?? false) }
            }
            type.inputFields = args(t["inputFields"])
            if case .array(let es)? = t["enumValues"] { type.enumValues = es.compactMap { $0["name"]?.string } }
            if case .array(let ps)? = t["possibleTypes"] { type.possibleTypes = ps.compactMap { $0["name"]?.string } }
            types[name] = type
        }
    }

    func rootType(_ operation: String) -> GQLType? {
        (operation == "mutation" ? mutationType : operation == "subscription" ? subscriptionType : queryType).flatMap { types[$0] }
    }
    var operations: [String] { (queryType != nil ? ["query"] : []) + (mutationType != nil ? ["mutation"] : []) }
    func isComposite(_ t: GQLTypeRef) -> Bool { types[t.base]?.isComposite ?? false }
}

// MARK: - Building an operation from ticked fields

/// What the assistant holds: ticked field paths ("user/posts/title", fragments as "node/... on User/name") and argument texts ("user#id").
struct GQLSelection: Equatable {
    var operation = "query"
    var selected: Set<String> = []
    var args: [String: String] = [:]

    static func fragment(_ type: String) -> String { "... on " + type }
}

enum GQLBuilder {
    struct Output: Equatable {
        var query: String
        var variables: JSONValue
    }

    /// `separateVariables`: arguments become `$variables` declared on the operation, with their values in `variables`;
    /// otherwise the values are written into the operation itself.
    static func build(_ schema: GQLSchema, _ sel: GQLSelection, separateVariables: Bool, name: String = "") -> Output {
        guard let root = schema.rootType(sel.operation) else { return Output(query: "", variables: .object([])) }
        var declarations: [String] = []
        var variables = JSONValue.object([])
        var used: Set<String> = []

        func arguments(_ f: GQLField, _ path: String) -> String {
            var parts: [String] = []
            for a in f.args {
                let raw = (sel.args[path + "#" + a.name] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !raw.isEmpty else { continue }
                if raw.hasPrefix("$"), raw.count > 1, raw.dropFirst().allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) {
                    // A variable written by hand (or read from a request whose value is not known): kept by name.
                    if separateVariables, used.insert(String(raw.dropFirst())).inserted { declarations.append("\(raw): \(a.type.text)") }
                    parts.append("\(a.name): \(raw)")
                } else if separateVariables {
                    var v = a.name, n = 2
                    while used.contains(v) { v = a.name + String(n); n += 1 }
                    used.insert(v)
                    declarations.append("$\(v): \(a.type.text)")
                    variables[v] = value(raw, a.type, schema)
                    parts.append("\(a.name): $\(v)")
                } else {
                    parts.append("\(a.name): \(literal(raw, a.type, schema))")
                }
            }
            return parts.isEmpty ? "" : "(" + parts.joined(separator: ", ") + ")"
        }

        func body(_ type: GQLType, _ prefix: String, _ depth: Int) -> [String] {
            let pad = String(repeating: "  ", count: depth)
            var lines: [String] = []
            for f in type.fields {
                let path = prefix + f.name
                guard sel.selected.contains(path) else { continue }
                let head = pad + f.name + arguments(f, path)
                if let child = schema.types[f.type.base], child.isComposite {
                    var inner = body(child, path + "/", depth + 1)
                    if inner.isEmpty { inner = defaults(child, depth + 1) }
                    lines.append(head + " {"); lines += inner; lines.append(pad + "}")
                } else {
                    lines.append(head)
                }
            }
            for p in type.possibleTypes {
                let path = prefix + GQLSelection.fragment(p)
                guard sel.selected.contains(path), let child = schema.types[p] else { continue }
                var inner = body(child, path + "/", depth + 1)
                if inner.isEmpty { inner = defaults(child, depth + 1) }
                lines.append(pad + GQLSelection.fragment(p) + " {"); lines += inner; lines.append(pad + "}")
            }
            return lines
        }

        /// A ticked object with nothing ticked inside asks for its plain values, so the operation is valid as it stands.
        func defaults(_ type: GQLType, _ depth: Int) -> [String] {
            let pad = String(repeating: "  ", count: depth)
            let leaves = type.fields.filter { f in !schema.isComposite(f.type) && !f.deprecated && !f.args.contains { $0.type.isRequired } }
            return leaves.isEmpty ? [pad + "__typename"] : leaves.map { pad + $0.name }
        }

        let lines = body(root, "", 1)
        guard !lines.isEmpty else { return Output(query: "", variables: .object([])) }
        var head = sel.operation
        if !name.isEmpty { head += " " + name }
        if !declarations.isEmpty { head += "(" + declarations.joined(separator: ", ") + ")" }
        // A bare `{ … }` is only allowed for an unnamed query without variables; the keyword is always written.
        return Output(query: head + " {\n" + lines.joined(separator: "\n") + "\n}", variables: variables)
    }

    private static let numeric: Set<String> = ["Int", "Float"]

    /// JSON value for the variables object.
    static func value(_ raw: String, _ type: GQLTypeRef, _ schema: GQLSchema) -> JSONValue {
        if type.isList || schema.types[type.base]?.kind == "INPUT_OBJECT" { return (try? OrderedJSON.parse(raw)) ?? .string(raw) }
        switch type.base {
        case "Int": return Int(raw).map { .int($0) } ?? .string(raw)
        case "Float": return Double(raw).map { .double($0) } ?? .string(raw)
        case "Boolean": return raw == "true" ? .bool(true) : raw == "false" ? .bool(false) : .string(raw)
        default: return .string(unquoted(raw))
        }
    }

    /// GraphQL literal written into the operation.
    static func literal(_ raw: String, _ type: GQLTypeRef, _ schema: GQLSchema) -> String {
        let kind = schema.types[type.base]?.kind
        if type.isList || kind == "INPUT_OBJECT" || kind == "ENUM" || numeric.contains(type.base) || type.base == "Boolean" { return raw }
        if raw.hasPrefix("$") { return raw }             // a variable the person declares by hand
        return JSONValue.quote(unquoted(raw))
    }

    private static func unquoted(_ s: String) -> String {
        guard s.count >= 2, s.hasPrefix("\""), s.hasSuffix("\""), case .string(let inner)? = try? OrderedJSON.parse(s) else { return s }
        return inner
    }
}

// MARK: - Formatting

/// Re-indents a GraphQL document: one selection per line, two spaces per level, arguments kept on their line.
/// Strings, block strings, comments and template tags are copied as they are.
enum GQLFormat {
    private enum Tok: Equatable { case name(String), punct(Character), spread, literal(String), comment(String) }

    private static func tokens(_ text: String) -> [Tok] {
        var out: [Tok] = []
        let c = Array(text)
        var i = 0
        func run(from start: Int, to end: Int) -> String { String(c[start..<min(end, c.count)]) }
        while i < c.count {
            let ch = c[i]
            if ch.isWhitespace || ch == "," { i += 1; continue }
            if ch == "#" {
                let start = i
                while i < c.count, c[i] != "\n" { i += 1 }
                out.append(.comment(run(from: start, to: i))); continue
            }
            if ch == "\"" {
                let start = i
                if i + 2 < c.count, c[i + 1] == "\"", c[i + 2] == "\"" {
                    i += 3
                    while i < c.count, !(c[i] == "\"" && i + 2 < c.count && c[i + 1] == "\"" && c[i + 2] == "\"" && c[i - 1] != "\\") { i += 1 }
                    i = min(c.count, i + 3)
                } else {
                    i += 1
                    while i < c.count, c[i] != "\"" { i += c[i] == "\\" ? 2 : 1 }
                    i = min(c.count, i + 1)
                }
                out.append(.literal(run(from: start, to: i))); continue
            }
            // Template tags travel whole: `{{ _.id }}`, `{% uuid %}`.
            if ch == "{", i + 1 < c.count, c[i + 1] == "{" || c[i + 1] == "%" {
                let close: [Character] = c[i + 1] == "{" ? ["}", "}"] : ["%", "}"]
                let start = i
                i += 2
                while i + 1 < c.count, !(c[i] == close[0] && c[i + 1] == close[1]) { i += 1 }
                i = min(c.count, i + 2)
                out.append(.literal(run(from: start, to: i))); continue
            }
            if ch == ".", i + 2 < c.count, c[i + 1] == ".", c[i + 2] == "." { out.append(.spread); i += 3; continue }
            if ch.isLetter || ch.isNumber || ch == "_" || ch == "-" || ch == "." {
                let start = i
                while i < c.count, c[i].isLetter || c[i].isNumber || c[i] == "_" || c[i] == "-" || c[i] == "." || c[i] == "+" { i += 1 }
                out.append(.name(run(from: start, to: i))); continue
            }
            out.append(.punct(ch)); i += 1
        }
        return out
    }

    static func format(_ text: String) -> String {
        let toks = tokens(text)
        var out = ""
        var depth = 0          // selection sets
        var parens = 0         // ( … ) and [ … ]: arguments, kept on one line
        var inline = 0         // { … } inside arguments: input objects
        var prev: Tok?
        var beforePrev: Tok?
        func newline() {
            while out.hasSuffix(" ") { out.removeLast() }
            if !out.isEmpty && !out.hasSuffix("\n") { out += "\n" }
            out += String(repeating: "  ", count: depth)
        }
        func space() { if let l = out.last, l != " ", l != "\n", l != "(", l != "[", l != "$", l != "@" { out += " " } }
        for t in toks {
            defer { beforePrev = prev; prev = t }
            if parens > 0 {
                switch t {
                case .punct("("), .punct("["): parens += 1; if case .punct(":")? = prev { out += " " } else if case .punct("=")? = prev { out += " " }; out.append(t == .punct("(") ? "(" : "[")
                case .punct(")"), .punct("]"): parens -= 1; out.append(t == .punct(")") ? ")" : "]")
                case .punct("{"): inline += 1; if case .punct(":")? = prev { out += " " }; out += "{"
                case .punct("}"): inline -= 1; out += "}"
                case .punct(":"): out += ":"
                case .punct("!"): out += "!"
                case .punct("="): out += " ="
                case .punct("$"), .punct("@"):
                    if !(out.hasSuffix("(") || out.hasSuffix("[") || out.hasSuffix("{")) { out += out.hasSuffix(":") || out.hasSuffix("=") ? " " : ", " }
                    out.append(t == .punct("$") ? "$" : "@")
                case .punct(let p): out.append(p)
                case .name(let n), .literal(let n), .comment(let n):
                    if out.hasSuffix(":") || out.hasSuffix("=") { out += " " }
                    else if !(out.hasSuffix("(") || out.hasSuffix("[") || out.hasSuffix("{") || out.hasSuffix("$") || out.hasSuffix("@")) { out += ", " }
                    out += n
                case .spread: out += "..."
                }
                continue
            }
            switch t {
            case .punct("{"):
                space(); out += "{"; depth += 1; newline()
            case .punct("}"):
                depth = max(0, depth - 1); newline(); out += "}"
                if depth == 0 { out += "\n" }
            case .punct("("), .punct("["): parens += 1; out.append(t == .punct("(") ? "(" : "[")
            case .punct(":"): out += ":"
            case .punct("!"): out += "!"
            case .punct("@"): space(); out += "@"
            case .punct("$"): space(); out += "$"
            case .punct(let p): space(); out.append(p)
            case .spread:
                if depth > 0 { newline() } else { space() }
                out += "..."
            case .comment(let text):
                if depth == 0, out.hasSuffix("}\n") { out += "\n" }
                newline(); out += text; newline()
            case .name(let n), .literal(let n):
                var startsSelection = depth > 0
                switch prev {
                case .punct(":")?, .punct("@")?, .punct("$")?, .punct("=")?: startsSelection = false      // alias target, directive name
                case .spread?: startsSelection = false                                                        // `... on` / `...Fragment`
                case .name("on")?: if case .spread? = beforePrev { startsSelection = false }
                case .punct("{")?, .comment?: startsSelection = false                                          // already on a fresh line
                default: break
                }
                if startsSelection { newline() }
                else if depth == 0, out.hasSuffix("}\n") { out += "\n" }                           // blank line between operations
                else if case .punct(":")? = prev { out += " " }
                else if case .spread? = prev { if n == "on" { out += " " } }
                else if case .punct("@")? = prev {} else if case .punct("$")? = prev {} else if case .punct("{")? = prev {} else if case .comment? = prev {} else { space() }
                out += n
            }
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The whole GraphQL body: the operation re-indented, the variables as indented JSON.
    static func formatBody(_ text: String) throws -> String {
        var v = try OrderedJSON.parse(text.isEmpty ? "{}" : text)
        if let q = v["query"]?.string { v["query"] = .string(format(q)) }
        return Renderer.compactJSON(v)
    }
}

// MARK: - Schema cache (memory + Application Support; never the collection file)

@MainActor
@Observable
final class GQLSchemaStore {
    private(set) var schemas: [String: GQLSchema] = [:]
    var loading: Set<String> = []
    var errors: [String: String] = [:]
    @ObservationIgnored private var missing: Set<String> = []
    @ObservationIgnored private var reading: Set<String> = []
    /// When each schema was saved, read from its file once (the views ask at every pass).
    @ObservationIgnored private var dates: [String: Date] = [:]

    static var folder: URL {
        let u = Paths.support.appendingPathComponent("graphql-schemas", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    private static func file(_ key: String) -> URL {
        let hash = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return folder.appendingPathComponent(String(hash.prefix(32)) + ".json")
    }

    func date(_ key: String) -> Date? {
        if let d = dates[key] { return d }
        let d = (try? FileManager.default.attributesOfItem(atPath: Self.file(key).path))?[.modificationDate] as? Date
        if let d { dates[key] = d }
        return d
    }

    /// The schema held for `key`; reads the saved copy the first time, off the main thread.
    func schema(_ key: String) -> GQLSchema? {
        if let s = schemas[key] { return s }
        guard !missing.contains(key), !reading.contains(key) else { return nil }
        let url = Self.file(key)
        guard FileManager.default.fileExists(atPath: url.path) else { missing.insert(key); return nil }
        // Called while a view is drawn: nothing published changes until the task runs.
        reading.insert(key)
        Task {
            self.loading.insert(key)
            let parsed = await Task.detached { () -> GQLSchema? in
                guard let text = try? String(contentsOf: url, encoding: .utf8), let j = try? OrderedJSON.parse(text) else { return nil }
                return GQLSchema(json: j)
            }.value
            self.loading.remove(key); self.reading.remove(key)
            if let parsed { self.schemas[key] = parsed } else { self.missing.insert(key) }
        }
        return nil
    }

    func store(_ key: String, response: Data, schema: GQLSchema) {
        schemas[key] = schema
        missing.remove(key)
        errors[key] = nil
        dates[key] = Date()
        // Several megabytes at times: written off the main actor.
        let file = Self.file(key)
        Task.detached(priority: .utility) { try? response.write(to: file, options: .atomic) }
    }

    /// A schema kept under an earlier key (before modules: the collection and the request's URL) is copied to `key`
    /// once, when `key` has none yet, so a converted collection keeps the schema it had.
    func adopt(_ legacy: String, as key: String) {
        guard !adopted.contains(key) else { return }
        adopted.insert(key)
        let to = Self.file(key), from = Self.file(legacy)
        let fm = FileManager.default
        guard !fm.fileExists(atPath: to.path), fm.fileExists(atPath: from.path) else { return }
        try? fm.copyItem(at: from, to: to)
        missing.remove(key)
    }
    @ObservationIgnored private var adopted: Set<String> = []
}

extension AppModel {
    /// The schema belongs to the module: every operation of a GraphQL module shares it, whatever the module's URL is
    /// now (a new URL keeps the old schema until the new one is in). A request outside any module (a quick request)
    /// shares it with the requests of its collection that have the same URL, as before modules.
    func gqlSchemaKey(_ requestID: String) -> String? {
        if Self.isQuick(requestID) { return quickDrafts[Self.draftID(requestID)].map { "quick|" + $0.url } }
        guard let d = doc(containing: requestID), let r = request(requestID) else { return nil }
        if let m = Modules.module(holding: requestID, in: d.file.collection ?? []) { return moduleSchemaKey(d, m) }
        return d.id + "|" + r.url
    }

    /// The key of a module's schema; the first time, the schema its operations had before (kept by collection and URL)
    /// is taken over.
    func moduleSchemaKey(_ d: CollectionDoc, _ m: Folder) -> String {
        let key = d.id + "|module|" + m.id
        gqlSchemas.adopt(d.id + "|" + (m.module?.url ?? ""), as: key)
        return key
    }

    /// A request that asks for the module's schema with the module's own connection: its URL, and the authentication,
    /// headers and variables the module and the folders above it give (as an operation with nothing of its own).
    func moduleBuilder(_ moduleID: String) -> RequestBuilder? {
        guard let d = doc(containing: moduleID), let m = folder(moduleID), m.isGraphQLModule else { return nil }
        var r = Request()
        r.meta = Meta(id: moduleID, description: nil, sortKey: nil)
        r.name = m.name
        r.url = m.module?.url ?? ""
        r.method = "POST"
        r.authentication = .object([])
        r.headers = nil
        let anc = ((d.file.collection ?? []).ancestors(of: moduleID) ?? []) + [m]
        return RequestBuilder(file: d.file, request: r, ancestors: anc, subEnvironment: activeSubEnvironment(for: d), settings: settings, provider: self)
    }

    /// Asks the endpoint for its schema with the request's own URL, headers, authentication and environment.
    /// Nothing is stored in the history or the cookie jar. It is a send: a local file the request reads must be allowed
    /// first, as for the Send button (`fileGate(.user)`), and the question asked is answered by loading the schema.
    /// For an operation of a module the request's URL is the module's and the schema is the module's. `quiet` (the
    /// automatic load when a module is opened): a file not allowed yet is not asked about, only noted.
    func loadGQLSchema(_ requestID: String, quiet: Bool = false) async {
        guard let key = gqlSchemaKey(requestID), let b = builder(for: requestID) else { return }
        await loadSchema(key: key, builder: b, sendID: requestID, quiet: quiet)
    }

    /// "Load Schema" on a module's page: the module's own connection (`moduleBuilder`).
    func loadModuleSchema(_ moduleID: String, quiet: Bool = false) async {
        guard let d = doc(containing: moduleID), let m = folder(moduleID), let b = moduleBuilder(moduleID) else { return }
        // The schema is the module's whatever its URL: an answer from the URL it had when the load began is not
        // kept once the URL is another, and the schema is asked for again at the new one.
        let url = m.module?.url
        let key = moduleSchemaKey(d, m)
        guard !gqlSchemas.loading.contains(key) else { return }
        await loadSchema(key: key, builder: b, sendID: moduleID, quiet: quiet) { [weak self] in self?.folder(moduleID)?.module?.url == url }
        if let now = folder(moduleID)?.module?.url, now != url, !now.trimmingCharacters(in: .whitespaces).isEmpty {
            await loadModuleSchema(moduleID, quiet: quiet)
        }
    }

    private func loadSchema(key: String, builder b: RequestBuilder, sendID requestID: String, quiet: Bool,
                            still: @MainActor () -> Bool = { true }) async {
        guard !gqlSchemas.loading.contains(key) else { return }
        gqlSchemas.loading.insert(key)
        defer { gqlSchemas.loading.remove(key) }
        var r = b.request
        r.method = "POST"
        r.body = RequestBody(mimeType: GraphQL.mime, text: GraphQL.introspectionBody())
        var probe = RequestBuilder(file: b.file, request: r, ancestors: b.ancestors, subEnvironment: b.subEnvironment, settings: b.settings, provider: self)
        probe.fileGate = fileGate(.user)
        gqlSchemaLoads += 1
        do {
            let p = try await probe.build(oauth: oauth)
            let (res, _) = await HTTPClient.send(p, requestID: requestID + "#schema") { _ in }
            guard still() else { return }
            if let e = res.error { gqlSchemas.errors[key] = e; return }
            let body = res.body
            let parsed = await Task.detached { () -> (GQLSchema?, String?) in
                guard let j = try? OrderedJSON.parse(String(decoding: body, as: UTF8.self)) else { return (nil, nil) }
                if (200..<300).contains(res.statusCode), let s = GQLSchema(json: j) { return (s, nil) }
                if case .array(let errs)? = j["errors"] { return (nil, errs.first?["message"]?.string) }
                return (nil, nil)
            }.value
            guard still(), !Task.isCancelled else { return }
            if let s = parsed.0 { gqlSchemas.store(key, response: body, schema: s) }
            else {
                gqlSchemas.errors[key] = parsed.1 ?? String(format: L("El servidor no devolvió un esquema GraphQL (HTTP %d). Puede que la introspección esté desactivada."), res.statusCode)
            }
        } catch {
            if let e = error as? FileApprovalNeeded, !quiet, folder(requestID) == nil {
                fileApproval = FileApproval(requestID: requestID, path: e.path, schema: true)
            }
            gqlSchemas.errors[key] = error.localizedDescription
        }
    }

    /// A GraphQL module, or one of its operations, was opened: the module's schema is loaded in the background, at
    /// most once per run for each module, URL and (when the URL has a template) active environment, so a new URL or
    /// another environment loads it again the next time. Never in a read-only model. A failure keeps the schema there
    /// was and is noted beside it (`SchemaStatus`). Returns the task (for the self-test).
    @discardableResult
    func refreshSchemaOnOpen(_ itemID: String) -> Task<Void, Never>? {
        guard !readOnly, let d = doc(containing: itemID), let m = Modules.context(of: itemID, in: d.file.collection ?? []) else { return nil }
        let url = m.module?.url ?? ""
        guard !url.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        let templated = url.contains("{{") || url.contains("{%")
        let env = templated ? (activeSubEnvironment(for: d)?.meta?.id ?? activeSubEnvironment(for: d)?.name ?? "") : ""
        let gate = m.id + "|" + url + "|" + env
        guard !gqlSchemaRefreshed.contains(gate) else { return nil }
        gqlSchemaRefreshed.insert(gate)
        let isRequest = request(itemID) != nil
        let moduleID = m.id
        return Task { @MainActor in
            if isRequest { await self.loadGQLSchema(itemID, quiet: true) } else { await self.loadModuleSchema(moduleID, quiet: true) }
        }
    }
}

// MARK: - Editor

/// GraphQL body: the operation and its variables in two panes, or the JSON that is sent as it is (RAW).
struct GraphQLEditor: View {
    @Environment(AppModel.self) var model
    @Binding var text: String
    var requestID: String?
    /// Observed here so the status and the buttons follow the schema as it loads.
    var store: GQLSchemaStore
    /// "Query and Variables" or RAW is kept per open tab (`TabViewState.graphQLRaw`); a new tab starts with the last choice.
    @Environment(\.tabViewState) private var tabState
    @State private var assistant = false
    @State private var formatError: String?

    private var parsed: JSONValue? { try? OrderedJSON.parse(text.isEmpty ? "{}" : text) }
    private var view: TabViewState { tabState ?? .detached }
    private var raw: Bool { view.graphQLRaw }

    private func set(_ key: String, _ value: JSONValue) {
        var v = parsed ?? .object([])
        v[key] = value
        text = Renderer.compactJSON(v)
    }

    private var modePicker: some View {
        Picker("", selection: Binding(get: { view.graphQLRaw }, set: { view.setGraphQLRaw($0) })) {
            Text("Consulta y variables").tag(false)
            Text("RAW").tag(true)
        }
        .pickerStyle(.segmented).labelsHidden().fixedSize()
    }

    @ViewBuilder
    private func schemaControls(_ key: String?) -> some View {
        if let key, let requestID {
            Button(model.gqlSchemas.schema(key) == nil ? L("Cargar esquema") : L("Recargar esquema")) { Task { await model.loadGQLSchema(requestID) } }
                .disabled(model.gqlSchemas.loading.contains(key)).fixedSize()
            Button("Asistente…") { assistant = true }
                .disabled(model.gqlSchemas.schema(key) == nil).fixedSize()
                .help("Elige campos del esquema y rellena sus argumentos para escribir la consulta")
            SchemaStatus(store: model.gqlSchemas, schemaKey: key).layoutPriority(-1)
        }
    }

    var body: some View {
        let key = requestID.flatMap { model.gqlSchemaKey($0) }
        VStack(alignment: .leading, spacing: 6) {
            // Two rows: the request pane can be narrow, and one row of picker, status and buttons pushed it wider.
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) { modePicker; Spacer(minLength: 0) }
                HStack(spacing: 8) { schemaControls(key); Spacer(minLength: 0) }
            }
            .padding(.horizontal, 12)       // the buttons, off the pane's edges; the code panes run edge to edge
            if raw {
                CodeTextView(text: $text, highlightTemplates: true, json: true, scrollSlot: "graphql.raw")
                if parsed == nil { Text("El cuerpo no es JSON válido: se envía tal cual.").font(.caption).foregroundStyle(.orange) }
            } else if let p = parsed {
                VSplitView {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Consulta").font(.caption).foregroundStyle(.secondary).padding(.leading, 12)
                        CodeTextView(text: Binding(get: { p["query"]?.string ?? "" }, set: { set("query", .string($0)) }), highlightTemplates: true,
                                     graphQL: GQLEditing(schema: key.flatMap { model.gqlSchemas.schema($0) }, stamp: key.flatMap { model.gqlSchemas.date($0) }),
                                     scrollSlot: "graphql.query")
                            .help("Control+Espacio (u Opción+Esc) lista lo que el esquema permite escribir en ese punto")
                    }
                    .frame(minHeight: 120)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Variables (JSON)").font(.caption).foregroundStyle(.secondary).padding(.leading, 12)
                        CodeTextView(text: Binding(get: { (GraphQL.objectVariables(p["variables"]) ?? p["variables"]).map { $0.prettyJSON() } ?? "{}" }, set: { vtext in
                            guard let vars = try? OrderedJSON.parse(vtext.isEmpty ? "{}" : vtext) else { return }
                            set("variables", vars)
                        }), highlightTemplates: true, json: true, scrollSlot: "graphql.variables")
                    }
                    .frame(minHeight: 80)
                }
            } else {
                Text("El cuerpo no es JSON con «query» y «variables». Edítalo en RAW.").foregroundStyle(.secondary)
                Spacer()
            }
            HStack {
                Button("Formatear") {
                    do {
                        if raw { text = try OrderedJSON.parse(text).prettyJSON() } else { text = try GQLFormat.formatBody(text) }
                        formatError = nil
                    } catch { formatError = error.localizedDescription }
                }
                .help("Ordena y sangra la consulta y las variables")
                if let e = formatError { Text(e).font(.caption).foregroundStyle(.red).lineLimit(1) }
                Spacer()
            }
            .padding(.horizontal, 12).padding(.bottom, 8)
        }
        // Test aid (`--ui-demo open:graphql-assistant`, read-only run): the assistant open once the schema is read.
        .task {
            guard UIDemoOpen.wants("graphql-assistant"), let id = requestID, let key = model.gqlSchemaKey(id) else { return }
            for _ in 0..<50 {
                if store.schema(key) != nil { assistant = true; return }
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
        .sheet(isPresented: $assistant) {
            if let key, let schema = model.gqlSchemas.schema(key) {
                GQLAssistant(schema: schema, current: GQLLang.parse(parsed?["query"]?.string ?? "", variables: parsed?["variables"], schema: schema)) { out in
                    assistant = false
                    guard let out else { return }
                    var v = JSONValue.object([])
                    v["query"] = .string(out.query)
                    v["variables"] = out.variables
                    text = Renderer.compactJSON(v)
                }
            }
        }
    }
}

/// The schema's state: loading, how many types and when, or the error. A failed load that leaves an earlier schema
/// keeps showing it, with a quiet note (the reason in its tooltip).
struct SchemaStatus: View {
    var store: GQLSchemaStore
    let schemaKey: String
    var body: some View {
        if store.loading.contains(schemaKey) {
            ProgressView().controlSize(.small)
        } else if let s = store.schema(schemaKey) {
            let when = store.date(schemaKey).map { $0.formatted(date: .abbreviated, time: .shortened) } ?? ""
            HStack(spacing: 6) {
                Text(String(format: L("Esquema: %d tipos · %@"), s.types.count, when)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if let e = store.errors[schemaKey] {
                    Label("No se pudo actualizar", systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange).lineLimit(1).help(e)
                }
            }
        } else if let e = store.errors[schemaKey] {
            Label(e, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange).lineLimit(1).help(e)
        } else {
            Text("Sin esquema").font(.caption).foregroundStyle(.tertiary)
        }
    }
}

// MARK: - Assistant

/// Tick fields of the schema, fill their arguments, and get the operation written in one of two shapes.
struct GQLAssistant: View {
    let schema: GQLSchema
    /// What the request already has, read into ticks and argument texts.
    let current: GQLLang.Parsed
    let done: (GQLBuilder.Output?) -> Void
    @State private var sel: GQLSelection
    @State private var filter = ""
    @State private var name: String
    @State private var separate: Bool

    init(schema: GQLSchema, current: GQLLang.Parsed = GQLLang.Parsed(), done: @escaping (GQLBuilder.Output?) -> Void) {
        self.schema = schema
        self.current = current
        self.done = done
        _sel = State(initialValue: current.selection)
        _name = State(initialValue: current.name)
        // The shape of the operation being edited wins over the last one used.
        let stored = UserDefaults.standard.object(forKey: "graphqlSeparateVariables") as? Bool ?? true
        _separate = State(initialValue: current.usesVariables ?? stored)
    }

    private var output: GQLBuilder.Output { GQLBuilder.build(schema, sel, separateVariables: separate, name: name.filter { $0.isLetter || $0.isNumber || $0 == "_" }) }

    var body: some View {
        let out = output
        let root = schema.rootType(sel.operation)
        let q = filter.trimmingCharacters(in: .whitespaces).lowercased()
        let shown = (root?.fields ?? []).filter { q.isEmpty || $0.name.lowercased().contains(q) || sel.selected.contains($0.name) }
        // Ticked fields first: a big schema has hundreds of root fields.
        let fields = shown.filter { sel.selected.contains($0.name) } + shown.filter { !sel.selected.contains($0.name) }
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Asistente GraphQL").font(.headline)
                Spacer()
                if schema.operations.count > 1 {
                    Picker("", selection: Binding(get: { sel.operation }, set: { sel = GQLSelection(operation: $0) })) {
                        Text("Consulta").tag("query")
                        Text("Mutación").tag("mutation")
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                }
            }
            HSplitView {
                VStack(alignment: .leading, spacing: 6) {
                    TextField("Filtrar campos", text: $filter).textFieldStyle(.roundedBorder)
                    List {
                        ForEach(fields, id: \.name) { f in
                            GQLFieldRow(schema: schema, field: f, path: f.name, sel: $sel)
                        }
                    }
                    .listStyle(.bordered)
                }
                .frame(minWidth: 340)
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Picker("", selection: $separate) {
                            Text("Variables aparte").tag(true)
                            Text("Todo en la consulta").tag(false)
                        }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                        TextField("Nombre (opcional)", text: $name).textFieldStyle(.roundedBorder)
                    }
                    Text(separate ? L("Los argumentos se declaran como $variables y sus valores van en «variables».")
                                  : L("Los valores de los argumentos se escriben dentro de la consulta."))
                        .font(.caption).foregroundStyle(.secondary)
                    CodeTextView(text: .constant(out.query.isEmpty ? L("Marca algún campo de la izquierda.") : out.query), editable: false)
                    if !current.unsupported.isEmpty {
                        Label(String(format: L("La consulta actual tiene partes que el asistente no representa y se perderían: %@"),
                                     current.unsupported.prefix(6).joined(separator: ", ")), systemImage: "exclamationmark.triangle")
                            .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    }
                    if separate {
                        Text("Variables (JSON)").font(.caption).foregroundStyle(.secondary)
                        CodeTextView(text: .constant(out.variables.prettyJSON()), editable: false).frame(height: 110)
                    }
                }
                .frame(minWidth: 340)
                .padding(.leading, 8)
            }
            HStack {
                Text("Sustituye la consulta y las variables de la petición.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancelar") { done(nil) }.keyboardShortcut(.cancelAction)
                Button("Usar consulta") { done(out) }.keyboardShortcut(.defaultAction).disabled(out.query.isEmpty)
            }
        }
        .padding(18)
        .frame(minWidth: 820, idealWidth: 920, minHeight: 520, idealHeight: 600)
        .glassSheet()
        .onChange(of: separate) { _, v in UserDefaults.standard.set(v, forKey: "graphqlSeparateVariables") }
    }
}

private struct GQLFieldRow: View {
    let schema: GQLSchema
    let field: GQLField
    let path: String
    @Binding var sel: GQLSelection
    @State private var expanded: Bool

    init(schema: GQLSchema, field: GQLField, path: String, sel: Binding<GQLSelection>) {
        self.schema = schema
        self.field = field
        self.path = path
        _sel = sel
        // Opens on what is already ticked inside (an operation read from the request).
        _expanded = State(initialValue: sel.wrappedValue.selected.contains { $0.hasPrefix(path + "/") })
    }

    private var child: GQLType? { schema.types[field.type.base].flatMap { $0.isComposite ? $0 : nil } }

    private func toggle(_ on: Bool) {
        if on { sel.selected.insert(path); if child != nil { expanded = true } }
        else {
            // Unticking a field also drops what was ticked and typed under it.
            sel.selected = sel.selected.filter { $0 != path && !$0.hasPrefix(path + "/") }
            sel.args = sel.args.filter { !$0.key.hasPrefix(path + "#") && !$0.key.hasPrefix(path + "/") }
            expanded = false
        }
    }

    var body: some View {
        let on = sel.selected.contains(path)
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                if child != nil {
                    Button { expanded.toggle() } label: {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right").font(.caption2).frame(width: 10)
                    }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                } else {
                    Color.clear.frame(width: 10, height: 1)
                }
                Toggle(isOn: Binding(get: { on }, set: { toggle($0) })) {
                    HStack(spacing: 6) {
                        Text(field.name).font(MonoFont.ui(0)).strikethrough(field.deprecated)
                        Text(field.type.text).font(MonoFont.ui(-2)).foregroundStyle(.secondary)
                    }
                }
                .help(field.description ?? "")
            }
            if on {
                ForEach(field.args, id: \.name) { a in
                    HStack(spacing: 6) {
                        Text(a.name + (a.type.isRequired ? " *" : "")).font(MonoFont.ui(-1)).foregroundStyle(a.type.isRequired ? .primary : .secondary)
                            .frame(width: 110, alignment: .trailing)
                        TextField(placeholder(a), text: Binding(get: { sel.args[path + "#" + a.name] ?? "" }, set: { sel.args[path + "#" + a.name] = $0.isEmpty ? nil : $0 }))
                            .textFieldStyle(.roundedBorder).font(MonoFont.ui(-1))
                            .help(a.description ?? "")
                    }
                    .padding(.leading, 26)
                }
            }
            if expanded, let child {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(child.fields, id: \.name) { f in
                        GQLFieldRow(schema: schema, field: f, path: path + "/" + f.name, sel: $sel)
                    }
                    ForEach(child.possibleTypes, id: \.self) { t in
                        // A member of a union or interface: ticked as `... on Type`.
                        GQLFieldRow(schema: schema, field: GQLField(name: GQLSelection.fragment(t), type: .named(t)), path: path + "/" + GQLSelection.fragment(t), sel: $sel)
                    }
                }
                .padding(.leading, 16)
            }
        }
    }

    private func placeholder(_ a: GQLArg) -> String {
        let t = schema.types[a.type.base]
        if t?.kind == "ENUM" { return t!.enumValues.prefix(4).joined(separator: " | ") }
        if let d = a.defaultValue { return a.type.text + " = " + d }
        return a.type.text
    }
}
