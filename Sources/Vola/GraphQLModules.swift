import FalciotBusinessCentral
import Foundation
import CryptoKit

// GraphQL modules: a folder that is a module (`Folder.module`, kind `graphql`) holds the connection to one GraphQL
// endpoint (its URL here; authentication, headers and variables in the folder's own fields, inherited as for any
// folder) and, inside it at any depth, the operations. An operation is an ordinary GraphQL request (a POST whose
// body type is `application/graphql`) whose URL is the module's: the module's URL is the single source of truth,
// and every operation's `url` is kept equal to it (`syncURLs`), in memory and in the file. Writing it into each
// operation as well is for older builds, which know no modules: they read the file as plain GraphQL requests in a
// plain folder and send exactly the same requests (MECHANICS.md, "GraphQL modules").
//
// Loose GraphQL requests (outside any module: files written before modules, imports, a quick request saved into a
// collection) are always moved into one (`convert`), so the collection has one format. The rule never changes what a
// request sends: modules are made per level (the requests' own parent), never across folders, so every request keeps
// the folders above it; what moves up into the module (authentication, headers) is only what every request of the
// group carries identically, and only where nothing between could tell the difference.

enum Modules {
    /// The kinds of operation a GraphQL document can run.
    enum Operation: String, Sendable { case query, mutation, subscription }

    // MARK: reading the tree

    /// The innermost GraphQL module above `id` (the item itself not counted), or nil.
    static func module(holding id: String, in items: [Item]) -> Folder? {
        items.ancestors(of: id)?.last(where: { $0.isGraphQLModule })
    }

    /// The GraphQL module an item belongs to: itself when it is one, else the innermost module above it. nil for the
    /// collection's root (`id` nil) and for anything outside every module.
    static func context(of id: String?, in items: [Item]) -> Folder? {
        guard let id else { return nil }
        if case .folder(let f)? = items.find(id), f.isGraphQLModule { return f }
        return module(holding: id, in: items)
    }

    /// A request that is an operation of a module: a GraphQL request inside one.
    static func isOperation(_ id: String, in items: [Item]) -> Bool {
        guard case .request(let r)? = items.find(id), GraphQL.isGraphQL(r) else { return false }
        return module(holding: id, in: items) != nil
    }

    /// Every GraphQL module of the tree, outermost first, in the order of the array.
    static func all(_ items: [Item]) -> [Folder] {
        var out: [Folder] = []
        for it in items {
            guard case .folder(let f) = it else { continue }
            if f.isGraphQLModule { out.append(f) }
            out += all(f.children ?? [])
        }
        return out
    }

    // MARK: keeping the operations' URL

    /// Sets every operation's `url` to its module's (the innermost one above it). Requests in a module that are not
    /// GraphQL (only a hand-edited file has them) keep their own URL. Returns whether anything changed.
    @discardableResult
    static func syncURLs(_ items: inout [Item], url: String? = nil) -> Bool {
        var changed = false
        for i in items.indices {
            switch items[i] {
            case .request(var r):
                guard let url, GraphQL.isGraphQL(r), r.url != url else { continue }
                r.url = url
                items[i] = .request(r)
                changed = true
            case .folder(var f):
                var kids = f.children ?? []
                let inner = f.isGraphQLModule ? f.module?.url : url
                if syncURLs(&kids, url: inner) {
                    f.children = kids
                    items[i] = .folder(f)
                    changed = true
                }
            case .other:
                continue
            }
        }
        return changed
    }

    // MARK: converting loose GraphQL requests

    /// Moves every loose GraphQL request of the collection into a module and syncs the operations' URLs. Deterministic
    /// and idempotent: a second run changes nothing. Returns how many requests were moved (or became operations of a
    /// folder made a module). `foldersBecomeModules`: a plain folder whose requests, at any depth, are all loose GraphQL
    /// requests of one URL becomes the module itself (on load and import); off for a request made GraphQL by hand, so
    /// the person's folder stays a folder.
    @discardableResult
    static func convert(_ file: inout CollectionFile, foldersBecomeModules: Bool = true) -> Int {
        var items = file.collection ?? []
        var count = 0
        // On load and import: variables an app wrote as text become the object they are.
        if foldersBecomeModules { objectVariables(&items) }
        convertLevel(&items, foldersBecomeModules: foldersBecomeModules, count: &count)
        _ = syncURLs(&items)
        if items != (file.collection ?? []) { file.collection = items }
        return count
    }

    /// The same, on a copy.
    static func converted(_ file: CollectionFile, foldersBecomeModules: Bool = true) -> CollectionFile {
        var f = file
        convert(&f, foldersBecomeModules: foldersBecomeModules)
        return f
    }

    private static func objectVariables(_ items: inout [Item]) {
        for i in items.indices {
            switch items[i] {
            case .request(var r):
                if GraphQL.isGraphQL(r), let fixed = GraphQL.withObjectVariables(r.body?.text) { r.body?.text = fixed; items[i] = .request(r) }
            case .folder(var f):
                var kids = f.children ?? []
                objectVariables(&kids)
                if kids != (f.children ?? []) { f.children = kids; items[i] = .folder(f) }
            case .other: break
            }
        }
    }

    private static func convertLevel(_ items: inout [Item], foldersBecomeModules: Bool, count: inout Int) {
        // Folders first: a folder that qualifies becomes the module; the others are walked.
        for i in items.indices {
            guard case .folder(var f) = items[i] else { continue }
            if f.module != nil {                 // a module (of any kind) holds no loose requests to convert
                // On load and import, what its operations share moves up (again): credentials are set once, on the module.
                if foldersBecomeModules, f.isGraphQLModule { promoteShared(into: &f); items[i] = .folder(f) }
                continue
            }
            if foldersBecomeModules, let found = soleURL(f) {
                f.module = FolderModule(kind: FolderModule.graphQL, url: found.url)
                promoteShared(into: &f)
                items[i] = .folder(f)
                count += found.requests
                continue
            }
            var kids = f.children ?? []
            convertLevel(&kids, foldersBecomeModules: foldersBecomeModules, count: &count)
            f.children = kids
            items[i] = .folder(f)
        }
        // Then the loose GraphQL requests of this level, grouped by URL in the order they are shown.
        let order = displayOrder(items)
        var groups: [(url: String, ids: [String])] = []
        for i in order {
            guard case .request(let r) = items[i], GraphQL.isGraphQL(r) else { continue }
            if let g = groups.firstIndex(where: { $0.url == r.url }) { groups[g].ids.append(r.id) } else { groups.append((r.url, [r.id])) }
        }
        var madeNames: [String] = []
        for g in groups {
            count += g.ids.count
            if absorbIntoSibling(&items, ids: g.ids, url: g.url) { continue }
            makeModule(&items, ids: g.ids, url: g.url, takenNames: &madeNames)
        }
    }

    /// Indices of `items` in the order the sidebar shows them (sort key, then position: deterministic for equal keys).
    private static func displayOrder(_ items: [Item]) -> [Int] {
        items.indices.sorted { a, b in
            let ka = items[a].sortKey, kb = items[b].sortKey
            return ka != kb ? ka < kb : a < b
        }
    }

    /// The URL every request of a plain folder shares, when all of them (at any depth, through plain sub-folders) are
    /// loose GraphQL requests of that one URL and there is at least one; nil when anything else is inside (another
    /// request, a module, an item the app cannot send).
    private static func soleURL(_ f: Folder) -> (url: String, requests: Int)? {
        var url: String?
        var n = 0
        func walk(_ list: [Item]) -> Bool {
            for it in list {
                switch it {
                case .request(let r):
                    guard GraphQL.isGraphQL(r) else { return false }
                    if let u = url, u != r.url { return false }
                    url = r.url
                    n += 1
                case .folder(let sub):
                    if sub.module != nil { return false }
                    if !walk(sub.children ?? []) { return false }
                case .other:
                    return false
                }
            }
            return true
        }
        guard walk(f.children ?? []), let u = url, n > 0 else { return nil }
        return (u, n)
    }

    /// A module already at this level with the same URL takes the group when every request fits into it without a
    /// change to what it sends (`absorbed`). All or none: otherwise a new module is made.
    private static func absorbIntoSibling(_ items: inout [Item], ids: [String], url: String) -> Bool {
        for i in displayOrder(items) {
            guard case .folder(var m) = items[i], m.isGraphQLModule, m.module?.url == url else { continue }
            var moved: [Request] = []
            for id in ids {
                guard case .request(let r)? = items.first(where: { $0.id == id }), let fit = absorbed(r, into: m) else { break }
                moved.append(fit)
            }
            guard moved.count == ids.count else { continue }
            items.removeAll { ids.contains($0.id) }
            guard let j = items.firstIndex(where: { $0.id == m.id }) else { return false }
            m.children = (m.children ?? []) + moved.map { Item.request($0) }
            items[j] = .folder(m)
            return true
        }
        return false
    }

    /// A new module in place of the group's first request (shown first at this level), holding the group with their sort
    /// keys, so their order is kept. Its id comes from that request's id and the URL (the same tree converts to the same
    /// ids); its name is the URL's host, or "GraphQL" when the host is a template.
    private static func makeModule(_ items: inout [Item], ids: [String], url: String, takenNames: inout [String]) {
        let requests: [Request] = ids.compactMap { id in
            if case .request(let r)? = items.first(where: { $0.id == id }) { return r }
            return nil
        }
        guard let first = requests.first, let at = items.firstIndex(where: { $0.id == first.id }) else { return }
        var m = Folder()
        m.meta = Meta(id: stableID(first.id, url), description: nil, sortKey: first.meta.sortKey)
        m.name = uniqueName(name(for: url), taken: takenNames)
        takenNames.append(m.name)
        m.module = FolderModule(kind: FolderModule.graphQL, url: url)
        m.children = requests.map { Item.request($0) }
        promoteShared(into: &m)
        items[at] = .folder(m)
        items.removeAll { $0.id != m.id && ids.contains($0.id) }
    }

    static func stableID(_ requestID: String, _ url: String) -> String {
        let hash = SHA256.hash(data: Data(("graphql-module|" + requestID + "|" + url).utf8)).map { String(format: "%02x", $0) }.joined()
        return "fld_" + hash.prefix(32)
    }

    /// The URL's host when it is written out (no template in it), else "GraphQL".
    static func name(for url: String) -> String {
        let t = url.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, !t.contains("{{"), !t.contains("{%") else { return GraphQL.label }
        let full = t.contains("://") ? t : "http://" + t
        if let host = URL(string: full)?.host, !host.isEmpty { return host }
        return GraphQL.label
    }

    private static func uniqueName(_ base: String, taken: [String]) -> String {
        guard taken.contains(base) else { return base }
        var n = 2
        while taken.contains("\(base) \(n)") { n += 1 }
        return "\(base) \(n)"
    }

    // MARK: what moves up into the module

    private static func validAuth(_ a: JSONValue?) -> JSONValue? {
        guard let a, a["type"] != nil, !a.isEmptyObject, a["disabled"]?.bool != true else { return nil }
        return a
    }

    /// The authentication still holds a value another app encrypted ("enc:insomnia:v1:…"): Vola can never open it, so
    /// it is no credential at all, only a reminder to type one.
    static func isUnreadable(_ a: JSONValue) -> Bool {
        switch a {
        case .string(let s): return s.hasPrefix(EncryptedValue.importedPrefix)
        case .array(let l): return l.contains(where: isUnreadable)
        case .object(let o): return o.contains { isUnreadable($0.value) }
        default: return false
        }
    }

    /// `{% request … %}` reads the request's own headers (and its folders' names): a group that uses it keeps its headers.
    private static func usesRequestTag(_ r: Request) -> Bool {
        guard let data = try? JSONEncoder().encode(r), let text = String(data: data, encoding: .utf8) else { return true }
        return text.range(of: #"\{%-?\s*request\b"#, options: .regularExpression) != nil
    }

    /// The module's operations at any depth, each with the plain folders between the module and it.
    private static func operations(_ list: [Item], between: [Folder] = []) -> [(request: Request, between: [Folder])] {
        var out: [(request: Request, between: [Folder])] = []
        for it in list {
            switch it {
            case .request(let r): out.append((r, between))
            case .folder(let f): out += operations(f.children ?? [], between: between + [f])
            case .other: break
            }
        }
        return out
    }

    /// Authentication and headers that every operation of `m` carries identically move up into `m` (the operations
    /// then inherit them), only where that cannot change what any of them sends:
    /// - authentication: when no folder between `m` and an operation has one and every operation has its own, all
    ///   equal — to each other, and to `m`'s when `m` has one (nothing, or `{}`, is none; a disabled one is kept and
    ///   nothing moves). It becomes `m`'s and theirs "inherit": the nearest valid auth is then `m`'s, the same.
    ///   An operation's auth that is unreadable (`isUnreadable`: imported still encrypted by another app, each
    ///   request with its own ciphertext) counts as equal to any other of the same type: it could never be sent, so
    ///   the person types the credential once, on the module, instead of once per operation. The readable one wins.
    /// - a header: enabled, with a name written once (any case) in every operation's list and in no folder between, nor
    ///   in `m` itself, and equal in all of them. It is appended to `m`'s headers and taken out of the operations: the
    ///   merged headers (collection → folders → `m` → request) are the same list.
    static func promoteShared(into m: inout Folder) {
        let ops = operations(m.children ?? [])
        guard !ops.isEmpty else { return }
        var changes: [String: Request] = [:]
        for op in ops { changes[op.request.id] = op.request }

        // Authentication
        let noAuth = m.authentication == nil || m.authentication?.isEmptyObject == true
        let own = ops.compactMap { validAuth($0.request.authentication) }
        let mine = validAuth(m.authentication)
        if noAuth || mine != nil, own.count == ops.count,
           ops.allSatisfy({ $0.between.allSatisfy { validAuth($0.authentication) == nil } }) {
            let readable = own.filter { !isUnreadable($0) }
            let chosen = mine.flatMap { isUnreadable($0) ? nil : $0 } ?? readable.first ?? mine ?? own[0]
            let type = chosen["type"]
            let fits = own.allSatisfy { a in isUnreadable(a) ? a["type"] == type : a == chosen }
            let moduleFits = mine.map { isUnreadable($0) ? $0["type"] == type : $0 == chosen } ?? true
            if fits && moduleFits {
                m.authentication = chosen
                for op in ops { changes[op.request.id]?.authentication = .object([]) }
            }
        }

        // Headers
        if !ops.contains(where: { usesRequestTag($0.request) }) {
            func key(_ h: KV) -> String { h.name.trimmingCharacters(in: .whitespaces).lowercased() }
            let taken = Set((m.headers ?? []).map(key)).union(ops.flatMap { $0.between.flatMap { ($0.headers ?? []).map(key) } })
            var promoted: [KV] = []
            for h in ops[0].request.headers ?? [] where h.enabled && !key(h).isEmpty && !taken.contains(key(h)) {
                let shared = ops.allSatisfy { op in
                    let same = (op.request.headers ?? []).filter { key($0) == key(h) }
                    return same.count == 1 && same[0] == h
                }
                if shared { promoted.append(h) }
            }
            if !promoted.isEmpty {
                let names = Set(promoted.map(key))
                m.headers = (m.headers ?? []) + promoted
                for op in ops {
                    let rest = (op.request.headers ?? []).filter { !names.contains(key($0)) }
                    changes[op.request.id]?.headers = rest.isEmpty ? nil : rest
                }
            }
        }

        var kids = m.children ?? []
        for (id, r) in changes { kids.mutate(id) { $0 = .request(r) } }
        m.children = kids
    }

    /// `r`, a request at the same level as module `m`, as it can go into `m` without a change to what it sends; nil
    /// when it cannot. What `m` already gives it identically (the same valid auth, the same header written once) is
    /// taken off the request. `m` must add nothing the request did not have: no variables, no auth unless the request
    /// has its own, no header unless the request has the very same one or overrides it (a single-value header).
    static func absorbed(_ r: Request, into m: Folder) -> Request? {
        if let e = m.environment, !e.objectPairs.isEmpty { return nil }
        var out = r
        if let ma = validAuth(m.authentication) {
            guard let ra = validAuth(r.authentication) else { return nil }
            if ra == ma { out.authentication = .object([]) }
        }
        func key(_ h: KV) -> String { h.name.trimmingCharacters(in: .whitespaces).lowercased() }
        var rh = r.headers ?? []
        let mh = (m.headers ?? []).filter { $0.enabled && !key($0).isEmpty }
        if !mh.isEmpty && usesRequestTag(r) { return nil }
        for h in mh {
            guard (m.headers ?? []).filter({ key($0) == key(h) }).count == 1 else { return nil }
            let same = rh.indices.filter { key(rh[$0]) == key(h) }
            if same.count == 1, rh[same[0]] == h { rh.remove(at: same[0]); continue }
            if singleValueHeaders.contains(key(h)), rh.contains(where: { $0.enabled && key($0) == key(h) }) { continue }
            return nil
        }
        out.headers = rh.isEmpty ? nil : rh
        return out
    }

    // MARK: moving

    /// Whether `id` may move into `target` (nil: the collection's root) as far as modules go: a GraphQL operation
    /// only into a GraphQL module (its own or another, where it then uses that one's URL); a request that is not
    /// GraphQL, or an item the app cannot send, never into one; a module (of any kind) never inside another; a folder
    /// only where everything it holds may go. A Business Central module holds plain requests: they come and go as
    /// in any folder (BusinessCentral.swift).
    static func canMove(_ id: String, into target: String?, in items: [Item]) -> Bool {
        guard let it = items.find(id) else { return false }
        let inModule = context(of: target, in: items) != nil
        let inAnyModule = BusinessCentral.anyModule(target, in: items) != nil
        switch it {
        case .request(let r): return GraphQL.isGraphQL(r) && module(holding: id, in: items) != nil ? inModule : !inModule
        case .other: return !inModule
        case .folder(let f):
            if f.module != nil { return !inAnyModule }
            let content = folderContent(f.children ?? [], insideModule: module(holding: id, in: items) != nil)
            if inModule { return !content.modules && !content.plain }
            if inAnyModule && content.modules { return false }
            return !content.operations
        }
    }

    /// What a plain folder holds, at any depth: modules, operations (GraphQL requests not inside a module of its own),
    /// and anything that may not go into a module (another request, an item the app cannot send).
    private static func folderContent(_ list: [Item], insideModule: Bool) -> (modules: Bool, operations: Bool, plain: Bool) {
        var out = (modules: false, operations: false, plain: false)
        for it in list {
            switch it {
            case .request(let r):
                if GraphQL.isGraphQL(r) && insideModule { out.operations = true } else { out.plain = true }
            case .other: out.plain = true
            case .folder(let f):
                if f.module != nil { out.modules = true; continue }
                let inner = folderContent(f.children ?? [], insideModule: insideModule)
                out.modules = out.modules || inner.modules
                out.operations = out.operations || inner.operations
                out.plain = out.plain || inner.plain
            }
        }
        return out
    }

    // MARK: exports

    /// For a format that knows no modules (Insomnia): every module a plain folder. The operations already carry the
    /// module's URL (`syncURLs`), and the folder keeps its authentication, headers and variables (a Business Central
    /// module's requests use those variables).
    static func flattened(_ file: CollectionFile) -> CollectionFile {
        // Nor does it know parameters on folders: each request takes the ones it inherits and does not replace.
        func flat(_ list: [Item], above: [Folder]) -> [Item] {
            list.map { it in
                switch it {
                case .request(var r):
                    let given = RequestBuilder.inheritedParameters(request: r, ancestors: above).filter { !$0.replaced }.map(\.parameter)
                    if !given.isEmpty { r.parameters = given + (r.parameters ?? []) }
                    return .request(r)
                case .folder(var f):
                    if f.module != nil { f.module = nil }
                    f.children = f.children.map { flat($0, above: above + [f]) }
                    f.parameters = nil
                    return .folder(f)
                default:
                    return it
                }
            }
        }
        var c = file
        c.collection = c.collection.map { flat($0, above: []) }
        return c
    }
}

// MARK: - The operation a document runs

extension GraphQL {
    /// Variables kept as text, as some apps write them (`"variables": "{\"first\": 10}"`): the object that text
    /// is. Nil when they are not text, or the text is not a JSON object (a template where a value goes: left alone).
    static func objectVariables(_ v: JSONValue?) -> JSONValue? {
        guard case .string(let s)? = v else { return nil }
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return .object([]) }
        guard let p = try? OrderedJSON.parse(t), case .object = p else { return nil }
        return p
    }

    /// A GraphQL body whose variables are text, with them as the object (what a server expects and what the app
    /// that wrote them sent); nil when there is nothing to change.
    static func withObjectVariables(_ body: String?) -> String? {
        guard let body, var v = try? OrderedJSON.parse(body), let vars = objectVariables(v["variables"]) else { return nil }
        v["variables"] = vars
        return Renderer.compactJSON(v)
    }

    /// The query text and `operationName` of a GraphQL body (`{"query", "variables", "operationName"}`). A body that is
    /// not JSON (a template where a value goes) is read for its `"query"` and `"operationName"` strings alone.
    static func queryAndName(_ body: String?) -> (query: String, name: String?) {
        let text = body ?? ""
        if let v = try? OrderedJSON.parse(text.isEmpty ? "{}" : text) {
            return (v["query"]?.string ?? "", v["operationName"]?.string)
        }
        func stringValue(_ key: String) -> String? {
            guard let r = text.range(of: "\"" + key + "\"\\s*:\\s*\"", options: .regularExpression) else { return nil }
            var i = r.upperBound
            var raw = "\""
            while i < text.endIndex {
                let c = text[i]
                raw.append(c)
                if c == "\\" {
                    i = text.index(after: i)
                    if i < text.endIndex { raw.append(text[i]) }
                } else if c == "\"" {
                    return (try? OrderedJSON.parse(raw))?.string
                }
                i = text.index(after: i)
            }
            return nil
        }
        return (stringValue("query") ?? "", stringValue("operationName"))
    }

    /// The kind of the operation a document would run: the one named `operationName` when it is given, else the only
    /// operation of the document; nil when it is empty, has several operations and no name to pick one (the server
    /// would refuse it too), or names one it does not have. Fragments are not operations. Read with `GQLLang.tokens`
    /// (strings, comments and template tags are tokens of their own, so a `{` inside them counts for nothing).
    static func operationKind(query: String, operationName: String?) -> Modules.Operation? {
        let toks = GQLLang.tokens(query)
        var defs: [(kind: Modules.Operation?, name: String?)] = []      // kind nil: a fragment
        var depth = 0, parens = 0
        var header: (kind: Modules.Operation?, name: String?, keyword: Bool)?
        for t in toks {
            switch t.kind {
            case .comment: continue
            case .punct:
                if header?.keyword == true { header?.keyword = false }
                switch t.text {
                case "(": parens += 1
                case ")": parens = max(0, parens - 1)
                case "{" where parens == 0:
                    if depth == 0 {
                        if let h = header { defs.append((h.kind, h.name)); header = nil } else { defs.append((.query, nil)) }
                    }
                    depth += 1
                case "}" where parens == 0: depth = max(0, depth - 1)
                default: break
                }
            case .name where depth == 0 && parens == 0:
                if header == nil {
                    switch t.text {
                    case "query": header = (.query, nil, true)
                    case "mutation": header = (.mutation, nil, true)
                    case "subscription": header = (.subscription, nil, true)
                    case "fragment": header = (nil, nil, true)
                    default: break
                    }
                } else if header?.keyword == true {
                    header?.name = t.text
                    header?.keyword = false
                }
            default:
                if header?.keyword == true, t.kind != .name { header?.keyword = false }
            }
        }
        let ops = defs.filter { $0.kind != nil }
        if let wanted = operationName?.trimmingCharacters(in: .whitespaces), !wanted.isEmpty {
            return ops.first { $0.name == wanted }?.kind
        }
        return ops.count == 1 ? ops[0].kind : nil
    }

    static func operationKind(_ r: Request) -> Modules.Operation? {
        let q = queryAndName(r.body?.text)
        return operationKind(query: q.query, operationName: q.name)
    }

    /// The sidebar badge of a GraphQL request (`shortMethod`, `methodColor`): its operation's kind, or the neutral GQL.
    static func badge(_ kind: Modules.Operation?) -> String {
        switch kind {
        case .query?: return "GQLQ"
        case .mutation?: return "GQLM"
        case .subscription?: return "GQLS"
        case nil: return "GQL"
        }
    }
}
