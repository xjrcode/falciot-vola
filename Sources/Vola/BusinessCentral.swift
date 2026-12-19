import Foundation

// Business Central modules: a folder that is a module (`Folder.module`, kind `businesscentral`) holds the connection to
// one Business Central environment: its settings (tenant, environment, an optional custom root, the chosen company) in
// the module, the credentials as the folder's own authentication (inherited by its requests, as for any folder), and,
// inside it at any depth, ordinary HTTP requests (GET, POST, PATCH, DELETE…) that address it through a few folder
// variables the module keeps in sync from its settings (`sync`): `{{ _.bc_root }}/api/v2.0/companies({{ _.bc_company_id }})/customers`.
// Changing the environment or the company on the module page changes every request, as a GraphQL module's URL does.
//
// Backwards compatible on purpose: an older build (1.4.1) reads a module of a kind it does not know as a plain folder,
// keeps `kind` and `url` and drops the other settings when it saves; the variables stay in the folder, so it sends
// exactly the same requests, and this build reads the settings back from them (`recovered`). Nothing converts
// existing requests into a Business Central module (MECHANICS.md, "Business Central modules").

enum BusinessCentral {
    /// Business Central online: `https://api.businesscentral.dynamics.com/v2.0/{tenant}/{environment}` is the root.
    static let saasBase = "https://api.businesscentral.dynamics.com/v2.0"
    /// OAuth 2.0 client credentials with Microsoft Entra: the token URL (the tenant from the module's variable) and scope.
    static let tokenURL = "https://login.microsoftonline.com/{{ _.bc_tenant }}/oauth2/v2.0/token"
    static let scope = "https://api.businesscentral.dynamics.com/.default"
    static let defaultEnvironment = "production"
    static let label = "Business Central"

    /// The folder variables a module keeps (`sync`), in the order they are written.
    enum Var {
        /// The root every URL starts with: Business Central online's, or the custom root.
        static let root = "bc_root"
        static let tenant = "bc_tenant"
        static let environment = "bc_environment"
        static let companyID = "bc_company_id"
        static let companyName = "bc_company_name"
        /// The company's name as an OData key in a URL path (`Company('…')`): quotes doubled, URL-reserved characters
        /// percent-encoded, so a name such as `O'Neil & Sons / Retail` still builds a valid URL.
        static let companyKey = "bc_company_key"
        static let all = [root, tenant, environment, companyID, companyName, companyKey]
    }

    // MARK: reading the tree

    /// The innermost Business Central module above `id` (the item itself not counted), or nil.
    static func module(holding id: String, in items: [Item]) -> Folder? {
        items.ancestors(of: id)?.last(where: { $0.isBusinessCentralModule })
    }

    /// The module an item belongs to: itself when it is one, else the innermost one above it.
    static func context(of id: String?, in items: [Item]) -> Folder? {
        guard let id else { return nil }
        if case .folder(let f)? = items.find(id), f.isBusinessCentralModule { return f }
        return module(holding: id, in: items)
    }

    /// Every Business Central module of the tree, outermost first.
    static func all(_ items: [Item]) -> [Folder] {
        var out: [Folder] = []
        for it in items {
            guard case .folder(let f) = it else { continue }
            if f.isBusinessCentralModule { out.append(f) }
            out += all(f.children ?? [])
        }
        return out
    }

    // MARK: settings and variables

    private static func trimmed(_ s: String?) -> String { (s ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }

    /// The root, written out: the custom root without its trailing slash, else Business Central online's for the
    /// module's tenant and environment.
    static func root(_ m: FolderModule) -> String {
        let custom = trimmed(m.url)
        if !custom.isEmpty { return custom.hasSuffix("/") ? String(custom.dropLast()) : custom }
        let env = trimmed(m.environment).isEmpty ? defaultEnvironment : trimmed(m.environment)
        return saasBase + "/" + trimmed(m.tenant) + "/" + env
    }

    /// A company name as an OData string key inside a URL path: `'` doubled, then `%`, `/`, `?`, `#` and `\`
    /// percent-encoded (spaces and the rest are encoded by the sending path, as in any URL).
    static func companyKey(_ name: String) -> String {
        var out = ""
        for ch in name.replacingOccurrences(of: "'", with: "''") {
            switch ch {
            case "%": out += "%25"
            case "/": out += "%2F"
            case "?": out += "%3F"
            case "#": out += "%23"
            case "\\": out += "%5C"
            default: out.append(ch)
            }
        }
        return out
    }

    /// The variables a module's settings give, in their order.
    static func variables(_ m: FolderModule) -> [(name: String, value: String)] {
        let env = trimmed(m.environment).isEmpty ? defaultEnvironment : trimmed(m.environment)
        let name = m.companyName ?? ""
        return [(Var.root, root(m)), (Var.tenant, trimmed(m.tenant)), (Var.environment, env),
                (Var.companyID, trimmed(m.companyId)), (Var.companyName, name), (Var.companyKey, companyKey(name))]
    }

    /// The folder's variables with the module's own set to its settings: each kept where it is, a missing one added
    /// after the others; every other variable untouched.
    static func withVariables(_ env: JSONValue?, _ m: FolderModule) -> JSONValue {
        var pairs = env?.objectPairs ?? []
        for v in variables(m) {
            if let i = pairs.firstIndex(where: { $0.key == v.name }) { pairs[i].value = .string(v.value) }
            else { pairs.append(KeyVal(key: v.name, value: .string(v.value))) }
        }
        return .object(pairs)
    }

    /// A module an older build saved has lost its settings (it keeps `kind` and `url` only): they are read back from
    /// the variables it kept. A module with any setting of its own is returned as it is.
    static func recovered(_ m: FolderModule, from env: JSONValue?) -> FolderModule {
        guard m.tenant == nil, m.environment == nil, m.companyId == nil, m.companyName == nil else { return m }
        var out = m
        func value(_ k: String) -> String? { env?[k]?.string }
        out.tenant = value(Var.tenant) ?? ""
        out.environment = value(Var.environment).flatMap { $0.isEmpty ? nil : $0 } ?? defaultEnvironment
        out.companyId = value(Var.companyID) ?? ""
        out.companyName = value(Var.companyName) ?? ""
        return out
    }

    /// Every Business Central module's settings (read back when an older build dropped them) and the variables they
    /// give, kept in step. Run on load, on import and after every change (`AppModel.changed`). Returns whether
    /// anything changed.
    @discardableResult
    static func sync(_ items: inout [Item]) -> Bool {
        var changed = false
        for i in items.indices {
            guard case .folder(var f) = items[i] else { continue }
            var touched = false
            if f.isBusinessCentralModule, let m = f.module {
                let settled = recovered(m, from: f.environment)
                let env = withVariables(f.environment, settled)
                if settled != m { f.module = settled; touched = true }
                if env != f.environment { f.environment = env; touched = true }
            }
            var kids = f.children ?? []
            if sync(&kids) { f.children = kids; touched = true }
            if touched { items[i] = .folder(f); changed = true }
        }
        return changed
    }

    static func synced(_ file: CollectionFile) -> CollectionFile {
        var c = file
        var items = c.collection ?? []
        if sync(&items) { c.collection = items }
        return c
    }

    /// The authentication a new module starts with: OAuth 2.0 client credentials against Microsoft Entra, the token
    /// URL with the module's tenant variable, Business Central's scope; client id and secret left for the person.
    static func defaultAuthentication() -> JSONValue {
        let pairs: [(String, JSONValue)] = [
            ("type", .string("oauth2")), ("grantType", .string("client_credentials")), ("accessTokenUrl", .string(tokenURL)),
            ("clientId", .string("")), ("clientSecret", .string("")), ("scope", .string(scope)), ("credentialsInBody", .bool(true)),
        ]
        return .object(pairs.map { KeyVal(key: $0.0, value: $0.1) })
    }

    /// A new module: named "Business Central", the environment `production`, no tenant or company yet, the Entra
    /// authentication preset and its variables written.
    static func newModule() -> Folder {
        var f = Folder()
        f.name = label
        var m = FolderModule(kind: FolderModule.businessCentral, url: "")
        m.tenant = ""; m.environment = defaultEnvironment; m.companyId = ""; m.companyName = ""
        f.module = m
        f.authentication = defaultAuthentication()
        f.environment = withVariables(nil, m)
        return f
    }

    // MARK: moving

    /// The innermost module of any kind that is `id` or holds it (nil for the collection's root).
    static func anyModule(_ id: String?, in items: [Item]) -> Folder? {
        guard let id else { return nil }
        if case .folder(let f)? = items.find(id), f.module != nil { return f }
        return items.ancestors(of: id)?.last(where: { $0.module != nil })
    }

    /// A folder, at any depth, that is a module.
    static func holdsModule(_ list: [Item]) -> Bool {
        list.contains { it in
            guard case .folder(let f) = it else { return false }
            return f.module != nil || holdsModule(f.children ?? [])
        }
    }

    // MARK: exports

    /// For Postman, which keeps no folder variables: in each module's own fields and in everything inside it, the
    /// module's variables written as their values (as a GraphQL module's URL is written into each operation), and
    /// taken out of the folder's variables. The person's other variables stay as they are.
    static func inlined(_ file: CollectionFile) -> CollectionFile {
        func walk(_ list: [Item]) -> [Item] {
            list.map { it in
                guard case .folder(var f) = it else { return it }
                guard f.isBusinessCentralModule, let m = f.module else {
                    f.children = f.children.map(walk)
                    return .folder(f)
                }
                var values: [String: String] = [:]
                for v in variables(m) { values[v.name] = v.value }
                f.children = f.children.map(walk)
                guard case .folder(var g) = substitute(.folder(f), values) else { return .folder(f) }
                let rest = (g.environment?.objectPairs ?? []).filter { !Var.all.contains($0.key) }
                g.environment = rest.isEmpty ? nil : .object(rest)
                return .folder(g)
            }
        }
        var c = file
        c.collection = c.collection.map(walk)
        return c
    }

    /// `{{ _.bc_… }}` written as the value, in every string of an item.
    private static func substitute(_ item: Item, _ values: [String: String]) -> Item {
        guard let data = try? JSONEncoder().encode(item), let v = try? JSONDecoder().decode(JSONValue.self, from: data) else { return item }
        let replaced = replacing(v, values)
        guard let back = try? JSONEncoder().encode(replaced), let out = try? JSONDecoder().decode(Item.self, from: back) else { return item }
        return out
    }

    private static func replacing(_ v: JSONValue, _ values: [String: String]) -> JSONValue {
        switch v {
        case .string(let s): return .string(replaceVariables(s, values))
        case .array(let a): return .array(a.map { replacing($0, values) })
        case .object(let o): return .object(o.map { KeyVal(key: $0.key, value: replacing($0.value, values)) })
        default: return v
        }
    }

    static func replaceVariables(_ s: String, _ values: [String: String]) -> String {
        guard s.contains("{{") else { return s }
        let re = try! NSRegularExpression(pattern: #"\{\{\s*_\.(bc_[a-z_]+)\s*\}\}"#)
        let ns = s as NSString
        var out = ""
        var last = 0
        for match in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            let name = ns.substring(with: match.range(at: 1))
            guard let value = values[name] else { continue }
            out += ns.substring(with: NSRange(location: last, length: match.range.location - last)) + value
            last = match.range.location + match.range.length
        }
        return out + ns.substring(from: last)
    }
}

// MARK: - URLs

extension BusinessCentral {
    /// The three URL families of an environment, which are not interchangeable: the standard API (one of its versions,
    /// `v2.0`), an extension's API (`publisher/group/version`) and the OData V4 web services.
    enum Family: Hashable, Sendable {
        case standard(String)
        case custom(String)
        case webServices

        /// The path after the root: `api/v2.0`, `api/acme/books/v1.0`, `ODataV4`.
        var path: String {
            switch self {
            case .standard(let v): return "api/" + v
            case .custom(let route): return "api/" + route
            case .webServices: return "ODataV4"
            }
        }
        /// The base every request of the family starts with, with the module's variable.
        var base: String { "{{ _.\(Var.root) }}/" + path }
        var label: String {
            switch self {
            case .standard(let v): return String(format: L("API estándar (%@)"), v)
            case .custom(let route): return route
            case .webServices: return L("Servicios web OData V4")
            }
        }
        var isWebServices: Bool { self == .webServices }
    }

    /// The families the module's routes give: the standard API's versions (routes without a `/`, `v2.0` when none is
    /// known), the extensions' routes, then the web services.
    static func families(routes: [String]?) -> [Family] {
        let list = routes ?? []
        var versions = list.filter { !$0.contains("/") }
        if !versions.contains("v2.0") { versions.insert("v2.0", at: 0) }
        let custom = list.filter { $0.contains("/") }
        return versions.map { Family.standard($0) } + custom.map { Family.custom($0) } + [.webServices]
    }

    /// A route as `apiRoutes` lists it: `route`, else `publisher/group/version` (a bare version for the standard API).
    static func route(_ v: JSONValue) -> String? {
        if let r = v["route"]?.string, !r.isEmpty { return r }
        let parts = ["publisher", "group", "version"].compactMap { v[$0]?.string }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: "/")
    }

    /// The company segment of a family: `companies({{ _.bc_company_id }})` in the APIs, `Company('{{ _.bc_company_key }}')`
    /// in the web services.
    static func companySegment(_ f: Family) -> String {
        f.isWebServices ? "Company('{{ _.\(Var.companyKey) }}')" : "companies({{ _.\(Var.companyID) }})"
    }

    /// The `?company=` value of an unbound action: the company's name in the web services, its id in the APIs.
    static func companyParameter(_ f: Family) -> String {
        f.isWebServices ? "{{ _.\(Var.companyName) }}" : "{{ _.\(Var.companyID) }}"
    }

    /// A key value as OData writes it: GUIDs and numbers bare, text (anything else) in single quotes with `'` doubled.
    static func formatKey(_ value: String, type: String) -> String {
        let t = value.trimmingCharacters(in: .whitespaces)
        if CSDL.isBareKeyType(type) { return t }
        return "'" + t.replacingOccurrences(of: "'", with: "''") + "'"
    }

    /// The key segment: `(value)` for one key, `(a=1,b='x')` for several.
    static func keySegment(_ keys: [(name: String, type: String, value: String)]) -> String {
        if keys.count == 1 { return "(" + formatKey(keys[0].value, type: keys[0].type) + ")" }
        return "(" + keys.map { $0.name + "=" + formatKey($0.value, type: $0.type) }.joined(separator: ",") + ")"
    }
}

// MARK: - $metadata (CSDL)

/// What the assistant needs from a family's `$metadata` (CSDL XML), read with Foundation's `XMLParser`: entity types
/// (properties, navigation properties, keys), enum types, actions and the entity container's entity sets and action
/// imports. Type names are kept qualified (`Namespace.Name`), a schema's alias resolved.
struct CSDL: Equatable, Sendable {
    struct Property: Equatable, Sendable { var name: String; var type: String; var computed = false }
    struct Navigation: Equatable, Sendable { var name: String; var type: String; var containsTarget: Bool }
    struct EntityType: Equatable, Sendable {
        var name: String
        var namespace: String
        var key: [String] = []
        var properties: [Property] = []
        var navigation: [Navigation] = []
        var qualifiedName: String { namespace + "." + name }
    }
    struct Parameter: Equatable, Sendable { var name: String; var type: String }
    struct Action: Equatable, Sendable {
        var name: String
        var namespace: String
        var isBound: Bool
        var parameters: [Parameter] = []
        var returnType: String?
        var qualifiedName: String { namespace + "." + name }
    }
    struct EntitySet: Equatable, Sendable { var name: String; var entityType: String }
    struct ActionImport: Equatable, Sendable { var name: String; var action: String }

    var entityTypes: [String: EntityType] = [:]
    var enumTypes: [String: [String]] = [:]
    var complexTypes: Set<String> = []
    var actions: [Action] = []
    var entitySets: [EntitySet] = []
    var actionImports: [ActionImport] = []

    /// Key types written bare in a URL.
    static func isBareKeyType(_ type: String) -> Bool {
        ["Edm.Guid", "Edm.Int16", "Edm.Int32", "Edm.Int64", "Edm.Byte", "Edm.SByte", "Edm.Decimal", "Edm.Double", "Edm.Single"].contains(type)
    }

    /// `Collection(NS.X)` → `NS.X`.
    static func elementType(_ t: String) -> String {
        guard t.hasPrefix("Collection("), t.hasSuffix(")") else { return t }
        return String(t.dropFirst("Collection(".count).dropLast())
    }

    func entityType(_ name: String) -> EntityType? { entityTypes[CSDL.elementType(name)] }

    /// Something the assistant can address: an entity set, or (web services) one of the company's pages and queries.
    struct Target: Hashable, Sendable {
        /// The URL segment.
        var name: String
        /// Its entity type, qualified.
        var type: String
        /// Under the company segment (every target but the APIs' own `companies`).
        var scoped: Bool
    }

    // Built once after alias resolution. Keep the first overload and preserve declaration order.
    private var byAction: [String: Int] = [:]
    private var bindings: [String: [Action]] = [:]
    private var apiTargets: [Target] = []
    private var webTargets: [Target] = []
    private var bySet: [String: Int] = [:]

    fileprivate mutating func indexCatalog() {
        for (i, action) in actions.enumerated() {
            if byAction[action.qualifiedName] == nil { byAction[action.qualifiedName] = i }
            if action.isBound, let arg = action.parameters.first {
                bindings[CSDL.elementType(arg.type), default: []].append(action)
            }
        }
        for (i, set) in entitySets.enumerated() where bySet[set.name] == nil { bySet[set.name] = i }
        apiTargets = makeTargets(webServices: false)
        webTargets = makeTargets(webServices: true)
    }

    func entitySet(_ name: String) -> EntitySet? { bySet[name].map { entitySets[$0] } }

    /// The targets of a family: the APIs' entity sets (all under the company but `companies` itself); in the web
    /// services, the containment navigation properties of the `Company` entity set's type (the published pages and
    /// queries), or, without one, the entity sets but `Company`.
    func targets(webServices: Bool) -> [Target] {
        webServices ? webTargets : apiTargets
    }

    private func makeTargets(webServices: Bool) -> [Target] {
        if webServices, let company = entitySets.first(where: { $0.name == "Company" }), let t = entityType(company.entityType) {
            return t.navigation.filter(\.containsTarget).map { Target(name: $0.name, type: CSDL.elementType($0.type), scoped: true) }
        }
        return entitySets.filter { !(webServices && $0.name == "Company") }
            .map { Target(name: $0.name, type: $0.entityType, scoped: webServices || $0.name != "companies") }
    }

    /// Actions bound to an entity type (or to a collection of it).
    func boundActions(_ type: String) -> [Action] {
        bindings[type] ?? []
    }

    /// Whether the action is bound to a collection (called without a key).
    static func bindsCollection(_ a: Action) -> Bool { a.parameters.first?.type.hasPrefix("Collection(") == true }

    func action(_ qualified: String) -> Action? { byAction[qualified].map { actions[$0] } }

    /// A typed placeholder for a value of `type` in a JSON body.
    func placeholder(_ type: String) -> JSONValue {
        if type.hasPrefix("Collection(") { return .array([]) }
        switch type {
        case "Edm.String", "Edm.Binary", "Edm.Stream": return .string("")
        case "Edm.Boolean": return .bool(false)
        case "Edm.Int16", "Edm.Int32", "Edm.Int64", "Edm.Byte", "Edm.SByte": return .int(0)
        case "Edm.Decimal", "Edm.Double", "Edm.Single": return .int(0)
        case "Edm.Guid": return .string("00000000-0000-0000-0000-000000000000")
        case "Edm.Date": return .string("0001-01-01")
        case "Edm.DateTimeOffset": return .string("0001-01-01T00:00:00Z")
        case "Edm.TimeOfDay": return .string("00:00:00")
        case "Edm.Duration": return .string("PT0S")
        default:
            if let members = enumTypes[type] { return .string(members.first ?? "") }
            if complexTypes.contains(type) { return .object([]) }
            return .string("")
        }
    }

    /// The properties a body may carry: not computed nor read only, not a stream, and not a GUID key (the system id the
    /// server gives).
    func writable(_ t: EntityType) -> [Property] {
        t.properties.filter { p in
            !p.computed && p.type != "Edm.Stream" && !(t.key.contains(p.name) && p.type == "Edm.Guid")
        }
    }

    // MARK: parsing

    static func parse(_ data: Data) -> CSDL? {
        let reader = CSDLReader()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.shouldProcessNamespaces = false
        parser.delegate = reader
        guard parser.parse(), reader.sawSchema else { return nil }
        return reader.result()
    }
}

/// The `XMLParser` delegate behind `CSDL.parse`: one pass, element by element (prefixes dropped: `edmx:Edmx` → `Edmx`).
private final class CSDLReader: NSObject, XMLParserDelegate {
    var sawSchema = false
    private var namespace = ""
    private var aliases: [String: String] = [:]
    private var types: [CSDL.EntityType] = []
    private var enums: [(String, [String])] = []
    private var complex: [String] = []
    private var actions: [CSDL.Action] = []
    private var sets: [CSDL.EntitySet] = []
    private var imports: [CSDL.ActionImport] = []
    private var stack: [String] = []
    private var annotationTerm: String?
    private var text = ""

    private static func local(_ name: String) -> String {
        guard let colon = name.lastIndex(of: ":") else { return name }
        return String(name[name.index(after: colon)...])
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?,
                attributes a: [String: String] = [:]) {
        let el = Self.local(elementName)
        let parent = stack.last ?? ""
        stack.append(el)
        text = ""
        switch el {
        case "Schema":
            sawSchema = true
            namespace = a["Namespace"] ?? ""
            if let alias = a["Alias"], !alias.isEmpty { aliases[alias] = namespace }
        case "EntityType":
            types.append(CSDL.EntityType(name: a["Name"] ?? "", namespace: namespace))
        case "ComplexType":
            complex.append(namespace + "." + (a["Name"] ?? ""))
        case "EnumType":
            enums.append((namespace + "." + (a["Name"] ?? ""), []))
        case "Member" where parent == "EnumType":
            if !enums.isEmpty { enums[enums.count - 1].1.append(a["Name"] ?? "") }
        case "PropertyRef" where stack.dropLast().last == "Key":
            if !types.isEmpty { types[types.count - 1].key.append(a["Name"] ?? "") }
        case "Property" where parent == "EntityType":
            if !types.isEmpty { types[types.count - 1].properties.append(CSDL.Property(name: a["Name"] ?? "", type: a["Type"] ?? "Edm.String")) }
        case "NavigationProperty" where parent == "EntityType":
            let nav = CSDL.Navigation(name: a["Name"] ?? "", type: a["Type"] ?? "", containsTarget: a["ContainsTarget"]?.lowercased() == "true")
            if !types.isEmpty { types[types.count - 1].navigation.append(nav) }
        case "Action":
            actions.append(CSDL.Action(name: a["Name"] ?? "", namespace: namespace, isBound: a["IsBound"]?.lowercased() == "true"))
        case "Parameter" where parent == "Action":
            if !actions.isEmpty { actions[actions.count - 1].parameters.append(CSDL.Parameter(name: a["Name"] ?? "", type: a["Type"] ?? "")) }
        case "ReturnType" where parent == "Action":
            if !actions.isEmpty { actions[actions.count - 1].returnType = a["Type"] }
        case "EntitySet" where parent == "EntityContainer":
            sets.append(CSDL.EntitySet(name: a["Name"] ?? "", entityType: a["EntityType"] ?? ""))
        case "ActionImport" where parent == "EntityContainer":
            imports.append(CSDL.ActionImport(name: a["Name"] ?? "", action: a["Action"] ?? ""))
        case "Annotation" where parent == "Property" && stack.dropLast(2).last == "EntityType":
            let term = a["Term"] ?? ""
            annotationTerm = term
            if readOnly(term: term, bool: a["Bool"], member: a["EnumMember"]) { markComputed() }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let el = Self.local(elementName)
        // `<Annotation Term="…Permissions"><EnumMember>…/Read</EnumMember></Annotation>`
        if el == "EnumMember", let term = annotationTerm, readOnly(term: term, bool: nil, member: text) { markComputed() }
        if el == "Annotation" { annotationTerm = nil }
        if !stack.isEmpty { stack.removeLast() }
        text = ""
    }

    /// `Core.Computed` (true, or with no value), or `Core.Permissions` that only reads.
    private func readOnly(term: String, bool: String?, member: String?) -> Bool {
        if term.hasSuffix("Computed") { return bool?.lowercased() != "false" }
        if term.hasSuffix("Permissions"), let m = member?.trimmingCharacters(in: .whitespacesAndNewlines), !m.isEmpty {
            return m.hasSuffix("/Read") || m.hasSuffix("Permission'Read'") || m == "Read"
        }
        return false
    }

    private func markComputed() {
        guard !types.isEmpty, !types[types.count - 1].properties.isEmpty else { return }
        let t = types.count - 1
        types[t].properties[types[t].properties.count - 1].computed = true
    }

    /// `Alias.Name` → `Namespace.Name`, also inside `Collection(…)`.
    private func resolve(_ name: String) -> String {
        guard name.hasPrefix("Collection(") else { return resolveName(name) }
        let element = CSDL.elementType(name)
        if element != name { return "Collection(" + resolveName(element) + ")" }
        return resolveName(name)
    }

    private func resolveName(_ name: String) -> String {
        guard !aliases.isEmpty, let dot = name.lastIndex(of: ".") else { return name }
        let prefix = String(name[..<dot])
        guard let ns = aliases[prefix] else { return name }
        return ns + name[dot...]
    }

    // A collection holds one non-collection type. Never recurse on untrusted type expressions.
    private func validType(_ name: String) -> Bool {
        let element = CSDL.elementType(name)
        return !element.isEmpty && !element.utf8.contains(where: { $0 == 40 || $0 == 41 })
    }

    func result() -> CSDL? {
        var c = CSDL()
        for var t in types {
            guard !t.name.isEmpty, c.entityTypes[t.qualifiedName] == nil else { return nil }
            var fields = Set<String>()
            for p in t.properties {
                guard !p.name.isEmpty, fields.insert(p.name).inserted, validType(p.type) else { return nil }
            }
            for n in t.navigation {
                guard !n.name.isEmpty, fields.insert(n.name).inserted, validType(n.type) else { return nil }
            }
            t.properties = t.properties.map { CSDL.Property(name: $0.name, type: resolve($0.type), computed: $0.computed) }
            t.navigation = t.navigation.map { CSDL.Navigation(name: $0.name, type: resolve($0.type), containsTarget: $0.containsTarget) }
            c.entityTypes[t.qualifiedName] = t
        }
        for (name, members) in enums { c.enumTypes[name] = members }
        c.complexTypes = Set(complex)
        for action in actions {
            guard !action.name.isEmpty, action.parameters.allSatisfy({ validType($0.type) }),
                  action.returnType.map(validType) ?? true else { return nil }
        }
        guard sets.allSatisfy({ !$0.name.isEmpty && validType($0.entityType) }) else { return nil }
        c.actions = actions.map { a in
            var out = a
            out.parameters = a.parameters.map { CSDL.Parameter(name: $0.name, type: resolve($0.type)) }
            out.returnType = a.returnType.map(resolve)
            return out
        }
        c.entitySets = sets.map { CSDL.EntitySet(name: $0.name, entityType: resolve($0.entityType)) }
        c.actionImports = imports.map { CSDL.ActionImport(name: $0.name, action: resolve($0.action)) }
        c.indexCatalog()
        return c
    }
}

// MARK: - The assistant's request

extension BusinessCentral {
    enum Operation: String, CaseIterable, Hashable, Sendable {
        case list, get, create, update, delete, action
        var method: String {
            switch self {
            case .list, .get: return "GET"
            case .create, .action: return "POST"
            case .update: return "PATCH"
            case .delete: return "DELETE"
            }
        }
        var label: String {
            switch self {
            case .list: return L("Listar")
            case .get: return L("Obtener uno")
            case .create: return L("Crear")
            case .update: return L("Actualizar")
            case .delete: return L("Eliminar")
            case .action: return L("Llamar a la acción")
            }
        }
        var needsKey: Bool { self == .get || self == .update || self == .delete }
    }

    /// What the assistant was told: the family, the target (or the action import), the operation and its options.
    struct Spec: Sendable {
        var family: Family = .standard("v2.0")
        /// An entity set (or a company page); nil for an action import.
        var target: CSDL.Target?
        var operation: Operation = .list
        /// The key's properties with the values typed (Get, Update, Delete, an action bound to one entity).
        var keys: [(name: String, type: String, value: String)] = []
        var select: [String] = []
        var filter = ""
        var top = ""
        var orderby = ""
        var expand: [String] = []
        /// Create / Update: the properties of the body skeleton.
        var body: [CSDL.Property] = []
        /// Call action: a bound action, or an action import (with `target` nil).
        var action: CSDL.Action?
        var actionImport: String?
        var schemaVersion1 = false
        var readOnlyIntent = false
        var name = ""
    }

    /// The name a request gets: "List customers", "Get customer", "Create customer"…
    static func defaultName(_ s: Spec, typeName: String?) -> String {
        let set = s.target?.name ?? s.actionImport ?? ""
        let one = typeName ?? set
        switch s.operation {
        case .list: return String(format: L("Listar %@"), set)
        case .get: return String(format: L("Obtener %@"), one)
        case .create: return String(format: L("Crear %@"), one)
        case .update: return String(format: L("Actualizar %@"), one)
        case .delete: return String(format: L("Eliminar %@"), one)
        case .action: return s.action.map { $0.name + " · " + set } ?? set
        }
    }

    /// The request the assistant creates: an ordinary HTTP request whose URL uses the module's variables, its query
    /// options as query parameters (editable), `If-Match: *` for Update and Delete, the read-only intent header for a
    /// GET when asked, a JSON body skeleton for Create, Update and an action's parameters. It inherits the module's
    /// authentication.
    static func request(_ s: Spec, metadata: CSDL?) -> Request {
        var r = Request()
        r.method = s.operation.method
        r.authentication = .object([])
        var path = s.family.base
        var params: [KV] = []
        var headers: [KV] = []
        if let t = s.target {
            path += "/" + (t.scoped ? companySegment(s.family) + "/" : "") + t.name
            let bound = s.action.map { !CSDL.bindsCollection($0) } ?? false
            if s.operation.needsKey || (s.operation == .action && bound) { path += keySegment(s.keys) }
            if s.operation == .action, let a = s.action { path += "/" + a.qualifiedName }
        } else if let imp = s.actionImport {
            path += "/" + imp
            params.append(KV(name: "company", value: companyParameter(s.family)))
        }
        r.url = path
        if s.operation == .list || s.operation == .get {
            if !s.select.isEmpty { params.append(KV(name: "$select", value: s.select.joined(separator: ","))) }
            if !s.expand.isEmpty { params.append(KV(name: "$expand", value: s.expand.joined(separator: ","))) }
        }
        if s.operation == .list {
            let opts: [(String, String)] = [("$filter", s.filter), ("$orderby", s.orderby), ("$top", s.top)]
            for (k, v) in opts where !v.trimmingCharacters(in: .whitespaces).isEmpty { params.append(KV(name: k, value: v.trimmingCharacters(in: .whitespaces))) }
        }
        if s.schemaVersion1 { params.append(KV(name: "$schemaversion", value: "1.0")) }
        r.parameters = params.isEmpty ? nil : params
        if s.operation == .update || s.operation == .delete { headers.append(KV(name: "If-Match", value: "*")) }
        if s.readOnlyIntent, r.method == "GET" { headers.append(KV(name: "Data-Access-Intent", value: "ReadOnly")) }
        if let body = bodySkeleton(s, metadata: metadata) {
            r.body = RequestBody(mimeType: "application/json", text: body.prettyJSON())
            headers.insert(KV(name: "Content-Type", value: "application/json"), at: 0)
        }
        r.headers = headers.isEmpty ? nil : headers
        let typeName = s.target.flatMap { metadata?.entityType($0.type)?.name }
        let n = s.name.trimmingCharacters(in: .whitespaces)
        r.name = n.isEmpty ? defaultName(s, typeName: typeName) : n
        return r
    }

    /// Create / Update: the chosen properties with typed placeholders; an action: its parameters (the binding one left
    /// out). nil when the operation sends no body.
    static func bodySkeleton(_ s: Spec, metadata: CSDL?) -> JSONValue? {
        let c = metadata ?? CSDL()
        switch s.operation {
        case .create, .update:
            return .object(s.body.map { KeyVal(key: $0.name, value: c.placeholder($0.type)) })
        case .action:
            var ps = s.action?.parameters ?? []
            if s.action?.isBound == true, !ps.isEmpty { ps.removeFirst() }
            if s.action == nil, let imp = s.actionImport, let ai = c.actionImports.first(where: { $0.name == imp }), let a = c.action(ai.action) {
                ps = a.parameters
            }
            return .object(ps.map { KeyVal(key: $0.name, value: c.placeholder($0.type)) })
        default:
            return nil
        }
    }
}
