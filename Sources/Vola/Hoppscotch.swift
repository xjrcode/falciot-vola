import Foundation

/// Hoppscotch collections and environments, as the app's Export writes them (JSON). The shapes and their versions
/// come from Hoppscotch's own schema package (`packages/hoppscotch-data`, MECHANICS.md › Hoppscotch): a collection
/// (`v` 1–12, or a legacy one without `v`) holds `folders` (collections again, each with its own `v`) and `requests`;
/// a REST request has `v` as text ("1"–"17", or none for the oldest shape with `url` + `path`), a GraphQL request
/// `v` as a number (1–10) with `url` and `query`. An environment (`v` 0–2) has a `name` and `variables`. A file holds
/// one of them or a list. A version newer than these is refused, so nothing is imported half-understood.
/// Variables are written `<<name>>`; every other `{{` and `{%` in the file is literal text (`ImportText.literal`).
enum Hoppscotch {
    /// The newest schema versions read here.
    static let collectionVersion = 12, restVersion = 17, graphQLVersion = 10, environmentVersion = 2
    /// The newest `version` of a workspaces export's `manifest.json` read here.
    static let workspacesVersion = 1

    // MARK: - Detection

    private static func number(_ v: JSONValue?) -> Int? {
        switch v {
        case .int(let i)?: return i
        case .double(let d)? where d.rounded() == d && abs(d) < 1e9: return Int(d)
        default: return nil
        }
    }

    private static func isArray(_ v: JSONValue?) -> Bool {
        if case .array? = v { return true }
        return false
    }

    /// A collection object: `requests` and `folders` lists (the legacy shape may lack `folders`, then `v` says it).
    static func isCollection(_ j: JSONValue) -> Bool {
        guard case .object = j, isArray(j["requests"]) else { return false }
        return isArray(j["folders"]) || number(j["v"]) != nil
    }

    /// An environment object: `variables` with a `key` each, and a `name` or a `v`; never a collection.
    static func isEnvironment(_ j: JSONValue) -> Bool {
        guard case .object = j, case .array(let vars)? = j["variables"], j["requests"] == nil, j["folders"] == nil else { return false }
        guard case .string? = j["name"] else { return number(j["v"]) != nil && keyed(vars) }
        return keyed(vars)
    }

    private static func keyed(_ vars: [JSONValue]) -> Bool {
        vars.allSatisfy { if case .string? = $0["key"] { return true }; return false }
    }

    /// One collection or environment, or a non-empty list of collections or of environments.
    static func isExport(_ j: JSONValue) -> Bool {
        guard case .array(let list) = j else { return isCollection(j) || isEnvironment(j) }
        return !list.isEmpty && (list.allSatisfy(isCollection) || list.allSatisfy(isEnvironment))
    }

    // MARK: - Import

    static func importJSON(_ j: JSONValue) throws -> Importer.Report {
        let list: [JSONValue]
        if case .array(let a) = j { list = a } else { list = [j] }
        guard !list.isEmpty else { throw RenderError(message: L("La exportación de Hoppscotch está vacía.")) }
        var reader = Reader()
        if list.allSatisfy(isCollection) {
            for c in list { reader.rep.collections.append(try reader.collection(c)) }
        } else if list.allSatisfy(isEnvironment) {
            for e in list { reader.rep.environments.append(try reader.environment(e)) }
        } else {
            throw RenderError(message: L("El JSON no es una exportación de Hoppscotch (colecciones o entornos)."))
        }
        reader.rep.notes = reader.notes()
        return reader.rep
    }

    // MARK: - Workspaces export (.zip)

    /// A workspaces export keeps a collection's or folder's own settings (auth, headers, variables, description) as
    /// JSON text in `data`: they are read as if written on the object itself.
    static func withData(_ j: JSONValue) -> JSONValue {
        guard case .string(let text)? = j["data"], let d = try? OrderedJSON.parse(text), case .object = d else { return j }
        var out = j
        for kv in d.objectPairs where out[kv.key] == nil { out[kv.key] = kv.value }
        return out
    }

    private static func notWorkspaces() -> RenderError {
        RenderError(message: L("El archivo .zip no es una exportación de espacios de trabajo de Hoppscotch."))
    }

    /// The export of every workspace (a .zip): `manifest.json` lists the workspaces and the folder of each, and
    /// the folder (`workspaces/<name>`) holds `collections.json` and `environments.json` (`members.json`, people's names and
    /// addresses, is not read). In Hoppscotch an environment belongs to the workspace and serves all its collections,
    /// so each collection gets the workspace's environments; a workspace without collections gives them as
    /// environments for the selected collection, as an environment file does.
    static func importArchive(_ data: Data) throws -> Importer.Report {
        let zip: ZipReader
        do { zip = try ZipReader(data) } catch { throw RenderError(message: L("El archivo .zip está dañado o usa un formato que Vola no lee (cifrado o ZIP64).")) }
        func json(_ name: String) throws -> JSONValue? {
            let found: Data?
            do { found = try zip.data(name, limit: ImportLimits.maxFileSize) } catch { throw RenderError(message: L("El archivo .zip está dañado o usa un formato que Vola no lee (cifrado o ZIP64).")) }
            guard let found else { return nil }
            guard let text = String(data: found, encoding: .utf8) else { throw notWorkspaces() }
            try ImportLimits.checkJSONDepth(text)
            return try OrderedJSON.parse(text)
        }
        guard let manifest = try json("manifest.json"), case .array(let spaces)? = manifest["workspaces"] else { throw notWorkspaces() }
        if let raw = manifest["version"] {
            guard let v = number(raw) else { throw unknownVersion(L("exportación de espacios de trabajo"), raw) }
            guard v <= workspacesVersion else { throw tooNew(L("exportación de espacios de trabajo"), v, workspacesVersion) }
        }
        var reader = Reader()
        for space in spaces {
            // The folder (`workspaces/<name>`) is a key inside the archive, never a path on disk; one that climbs is not Hoppscotch's.
            guard let folder = space["folder"]?.string, !folder.contains("\\"),
                  folder.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({ !$0.isEmpty && $0 != ".." && $0 != "." }) else { continue }
            var collections: [CollectionFile] = []
            if let j = try json("\(folder)/collections.json") {
                guard case .array(let list) = j, list.allSatisfy(isCollection) else { throw notWorkspaces() }
                for c in list { collections.append(try reader.collection(c)) }
            }
            var environments: [SubEnvironment] = []
            if let j = try json("\(folder)/environments.json") {
                guard case .array(let list) = j, list.allSatisfy(isEnvironment) else { throw notWorkspaces() }
                for e in list { environments.append(try reader.environment(e)) }
            }
            if collections.isEmpty { reader.rep.environments += environments }
            else if !environments.isEmpty {
                for i in collections.indices {
                    var own = collections[i].environments ?? Environments()
                    own.subEnvironments = environments.map { var e = $0; e.meta = Meta.new("env"); return e }
                    collections[i].environments = own
                }
            }
            reader.rep.collections += collections
        }
        guard !reader.rep.collections.isEmpty || !reader.rep.environments.isEmpty else { throw RenderError(message: L("La exportación de Hoppscotch está vacía.")) }
        reader.rep.notes = reader.notes()
        return reader.rep
    }

    /// `kind` is already translated.
    static func tooNew(_ kind: String, _ found: Int, _ newest: Int) -> RenderError {
        RenderError(message: String(format: L("El archivo de Hoppscotch usa la versión %d de su formato de %@, más nueva que las que lee Vola (hasta la %d). No se ha importado nada."),
                                    found, kind, newest))
    }

    static func unknownVersion(_ kind: String, _ raw: JSONValue?) -> RenderError {
        let shown = raw.map { $0.string ?? $0.prettyJSON() } ?? "—"
        return RenderError(message: String(format: L("El archivo de Hoppscotch tiene una versión de formato que Vola no reconoce (%@: %@). No se ha importado nada."),
                                           kind, String(shown.prefix(40))))
    }

    /// Hoppscotch's predefined variables that have a tag here.
    static let dynamicTags: [String: String] = [
        "$guid": "{% uuid %}", "$randomUUID": "{% uuid %}",
        "$timestamp": "{% now 'unix' %}", "$isoTimestamp": "{% now 'iso-8601' %}",
    ]

    private static func isIdentifier(_ s: String) -> Bool {
        guard let f = s.unicodeScalars.first, f == "_" || CharacterSet.letters.contains(f) else { return false }
        return s.unicodeScalars.allSatisfy { $0 == "_" || CharacterSet.alphanumerics.contains($0) }
    }

    /// `name` as a reference to a variable here.
    static func reference(_ name: String) -> String {
        isIdentifier(name) ? "{{ _.\(name) }}" : "{{ _['\(name.replacingOccurrences(of: "'", with: "\\'"))'] }}"
    }

    private static let variablePattern = try! NSRegularExpression(pattern: "<<([^>]*)>>")

    /// `a: 1` lines of an urlencoded body (Hoppscotch's raw key-value text): `#` turns a line off, a key or value in
    /// double quotes is a JSON string, a line without `:` is a key with an empty value.
    static func rawPairs(_ text: String) -> [(key: String, value: String, active: Bool)] {
        var out: [(key: String, value: String, active: Bool)] = []
        for raw in text.components(separatedBy: "\n") {
            var line = Substring(raw.trimmingCharacters(in: .whitespacesAndNewlines))
            guard !line.isEmpty else { continue }
            var active = true
            if line.hasPrefix("#") { active = false; line = line.dropFirst().drop { $0 == " " || $0 == "\t" } }
            let (key, afterKey) = rawToken(line, stop: ":")
            var rest = afterKey.drop { $0 == " " || $0 == "\t" }
            guard rest.first == ":" else {
                if !line.isEmpty { out.append((String(line), "", active)) }
                continue
            }
            rest = rest.dropFirst()
            let (value, _) = rawToken(rest.drop { $0 == " " || $0 == "\t" }, stop: nil)
            out.append((key, value, active))
        }
        return out
    }

    /// A quoted JSON string or the text up to `stop` (trimmed), and what follows it.
    private static func rawToken(_ s: Substring, stop: Character?) -> (String, Substring) {
        if s.first == "\"" {
            var i = s.index(after: s.startIndex), escaped = false
            while i < s.endIndex {
                let c = s[i]
                if escaped { escaped = false } else if c == "\\" { escaped = true } else if c == "\"" { break }
                i = s.index(after: i)
            }
            if i < s.endIndex, let d = String(s[s.startIndex...i]).data(using: .utf8),
               let decoded = try? JSONSerialization.jsonObject(with: d, options: .fragmentsAllowed) as? String {
                return (decoded, s[s.index(after: i)...])
            }
        }
        if let stop, let at = s.firstIndex(of: stop) {
            return (s[..<at].trimmingCharacters(in: .whitespaces), s[at...])
        }
        return (s.trimmingCharacters(in: .whitespaces), s[s.endIndex...])
    }

    // MARK: - Reader

    private struct Reader {
        var rep = Importer.Report()
        var inactiveAuth = 0, oauthInQuery = 0, oauthExtras = 0, missingFiles = 0, partTypes = 0
        var requestVariables = 0, responses = 0, emptySecrets = 0
        var dynamicLeft: [String: Int] = [:]

        // MARK: text

        /// Hoppscotch text as a template here: `<<name>>` becomes `{{ _.name }}` (a request variable is written in
        /// its place, as it is resolved there first), a predefined variable with a tag here becomes that tag, and
        /// everything else is literal text.
        mutating func template(_ s: String, _ vars: [String: String] = [:], depth: Int = 0) -> String {
            guard s.contains("<<") else { return ImportText.literal(s) }
            let ns = s as NSString
            var out = "", last = 0
            for m in Hoppscotch.variablePattern.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
                out += ImportText.literal(ns.substring(with: NSRange(location: last, length: m.range.location - last)))
                let name = ns.substring(with: m.range(at: 1))
                let whole = ns.substring(with: m.range)
                last = m.range.location + m.range.length
                var piece: String
                var isTemplate = true
                if let tag = Hoppscotch.dynamicTags[name] {
                    piece = tag
                } else if name.hasPrefix("$") {
                    dynamicLeft[name, default: 0] += 1
                    piece = ImportText.literal(whole); isTemplate = false
                } else if let v = vars[name], depth < 10 {
                    piece = template(v, vars, depth: depth + 1); isTemplate = false
                } else if name.isEmpty {
                    piece = whole; isTemplate = false
                } else {
                    piece = Hoppscotch.reference(name)
                }
                // A literal `{` right before a tag would read as part of it: it is written as a literal too.
                if isTemplate, out.hasSuffix("{") { out.removeLast(); out += "{{ '{' }}" }
                out += piece
            }
            out += ImportText.literal(ns.substring(from: last))
            return out
        }

        // MARK: key-value lists

        mutating func pairs(_ v: JSONValue?, _ vars: [String: String]) -> [KV]? {
            var out: [KV] = []
            for x in v?.arrayValue ?? [] {
                guard case .object = x else { continue }
                var kv = KV(name: template(x["key"]?.string ?? "", vars), value: template(x["value"]?.string ?? "", vars),
                            disabled: x["active"]?.bool == false ? true : nil)
                if let d = x["description"]?.string, !d.isEmpty { kv.description = d }
                if kv.name.isEmpty && kv.value.isEmpty { continue }
                out.append(kv)
            }
            return out.isEmpty ? nil : out
        }

        /// Collection or environment variables: the value in use (`currentValue`, else `initialValue`, else the
        /// old `value`); a secret one is listed as confidential and keeps whatever value the file carries (an
        /// export carries none). The first of two with the same key wins, as in Hoppscotch.
        mutating func variables(_ v: JSONValue?) -> (data: JSONValue, confidential: [String]) {
            var data = JSONValue.object([]), confidential: [String] = []
            for x in v?.arrayValue ?? [] {
                guard let key = x["key"]?.string, !key.isEmpty, data[key] == nil else { continue }
                let current = x["currentValue"]?.string ?? ""
                let value = current.isEmpty ? (x["initialValue"]?.string ?? x["value"]?.string ?? "") : current
                data[key] = .string(template(value))
                if x["secret"]?.bool == true {
                    confidential.append(key)
                    if value.isEmpty { emptySecrets += 1 }
                }
            }
            return (data, confidential)
        }

        // MARK: authentication

        /// nil = inherit. Turned off (`authActive: false`) sends nothing in Hoppscotch: it becomes no auth here.
        mutating func auth(_ a: JSONValue?, _ vars: [String: String]) -> JSONValue? {
            guard let a, case .object = a, let type = a["authType"]?.string else { return nil }
            if a["authActive"]?.bool == false {
                if type != "none" && type != "inherit" { inactiveAuth += 1 }
                return .object([KeyVal(key: "type", value: .string("none"))])
            }
            var o = JSONValue.object([])
            func field(_ k: String) -> String { a[k]?.string ?? "" }
            switch type {
            case "inherit": return nil
            case "none": o["type"] = .string("none")
            case "basic", "digest":
                o["type"] = .string(type)
                o["username"] = .string(template(field("username"), vars))
                o["password"] = .string(template(field("password"), vars))
            case "bearer":
                o["type"] = .string("bearer"); o["token"] = .string(template(field("token"), vars))
            case "api-key":
                o["type"] = .string("apikey")
                o["key"] = .string(template(field("key"), vars)); o["value"] = .string(template(field("value"), vars))
                let to = field("addTo")
                o["addTo"] = .string(to == "QUERY_PARAMS" || to == "Query params" ? "queryParams" : "header")
            case "oauth-2":
                return oauth2(a, vars)
            default:
                rep.unsupportedAuth[type, default: 0] += 1
                return nil
            }
            return o
        }

        mutating func oauth2(_ a: JSONValue, _ vars: [String: String]) -> JSONValue? {
            var o = JSONValue.object([KeyVal(key: "type", value: .string("oauth2"))])
            func put(_ key: String, _ value: String?) {
                guard let value, !value.isEmpty else { return }
                o[key] = .string(template(value, vars))
            }
            guard let g = a["grantTypeInfo"], case .object = g else {
                // Before request v3 / GraphQL v3: one flow, authorization code.
                o["grantType"] = .string("authorization_code")
                put("authorizationUrl", a["authURL"]?.string); put("accessTokenUrl", a["accessTokenURL"]?.string)
                put("clientId", a["clientID"]?.string); put("scope", a["scope"]?.string); put("accessToken", a["token"]?.string)
                if !(a["oidcDiscoveryURL"]?.string ?? "").isEmpty { oauthExtras += 1 }
                return o
            }
            let grant = g["grantType"]?.string ?? ""
            switch grant {
            case "AUTHORIZATION_CODE":
                o["grantType"] = .string("authorization_code")
                put("authorizationUrl", g["authEndpoint"]?.string); put("accessTokenUrl", g["tokenEndpoint"]?.string)
                put("clientSecret", g["clientSecret"]?.string); put("refreshToken", g["refreshToken"]?.string)
                if g["isPKCE"]?.bool == true { o["usePkce"] = .bool(true) }
            case "CLIENT_CREDENTIALS":
                o["grantType"] = .string("client_credentials")
                put("accessTokenUrl", g["authEndpoint"]?.string); put("clientSecret", g["clientSecret"]?.string)
                // Before this field existed, Hoppscotch sent the credentials in the body (its migration says so).
                if (g["clientAuthentication"]?.string ?? "IN_BODY") == "IN_BODY" { o["credentialsInBody"] = .bool(true) }
            case "PASSWORD":
                o["grantType"] = .string("password")
                put("accessTokenUrl", g["authEndpoint"]?.string); put("clientSecret", g["clientSecret"]?.string)
                put("username", g["username"]?.string); put("password", g["password"]?.string)
            case "IMPLICIT":
                o["grantType"] = .string("implicit")
                put("authorizationUrl", g["authEndpoint"]?.string)
            default:
                rep.unsupportedAuth["oauth-2 " + grant, default: 0] += 1
                return nil
            }
            put("clientId", g["clientID"]?.string); put("scope", g["scopes"]?.string); put("accessToken", g["token"]?.string)
            var extras = false
            for k in ["authRequestParams", "tokenRequestParams", "refreshRequestParams"] where !(g[k]?.arrayValue.isEmpty ?? true) { extras = true }
            if g["tokenType"]?.string == "id_token" { extras = true }
            if extras { oauthExtras += 1 }
            if a["addTo"]?.string == "QUERY_PARAMS" { oauthInQuery += 1 }
            return o
        }

        // MARK: bodies

        mutating func body(_ b: JSONValue?, _ vars: [String: String]) -> RequestBody? {
            guard let b, let type = b["contentType"]?.string, !type.isEmpty else { return nil }
            switch type {
            case "multipart/form-data":
                var params: [KV] = []
                for p in b["body"]?.arrayValue ?? [] {
                    guard case .object = p else { continue }
                    var kv = KV(name: template(p["key"]?.string ?? "", vars), value: "", disabled: p["active"]?.bool == false ? true : nil)
                    // A file part keeps no file in the export (the file is not JSON); an empty one was a text field.
                    if p["isFile"]?.bool == true, !(p["value"]?.arrayValue.isEmpty ?? true) {
                        kv.type = "file"; missingFiles += 1
                    } else {
                        kv.value = template(p["value"]?.string ?? "", vars)
                    }
                    if !(p["contentType"]?.string ?? "").isEmpty { partTypes += 1 }
                    params.append(kv)
                }
                return RequestBody(mimeType: type, params: params)
            case "application/x-www-form-urlencoded":
                let params = Hoppscotch.rawPairs(b["body"]?.string ?? "").map { p in
                    KV(name: template(p.key, vars), value: template(p.value, vars), disabled: p.active ? nil : true)
                }
                return RequestBody(mimeType: type, params: params)
            case "application/octet-stream", "binary":
                missingFiles += 1
                return RequestBody(mimeType: "application/octet-stream", fileName: "")
            default:
                return RequestBody(mimeType: type, text: template(b["body"]?.string ?? "", vars))
            }
        }

        // MARK: requests

        /// Active request variables, the first of a name winning.
        mutating func requestVariables(_ v: JSONValue?) -> [String: String] {
            var out: [String: String] = [:]
            for x in v?.arrayValue ?? [] where x["active"]?.bool != false {
                guard let k = x["key"]?.string, !k.isEmpty, out[k] == nil else { continue }
                out[k] = x["value"]?.string ?? ""
            }
            requestVariables += out.count
            return out
        }

        mutating func scripts(_ j: JSONValue) -> Scripts? {
            let pre = j["preRequestScript"]?.string ?? "", post = j["testScript"]?.string ?? ""
            if pre.isEmpty && post.isEmpty { return nil }
            return Scripts(preRequest: pre.isEmpty ? nil : pre, afterResponse: post.isEmpty ? nil : post)
        }

        mutating func countResponses(_ j: JSONValue) {
            responses += j["responses"]?.objectPairs.count ?? 0
        }

        static func isGraphQL(_ j: JSONValue) -> Bool {
            j["query"] != nil && j["url"] != nil && j["endpoint"] == nil
        }

        mutating func request(_ j: JSONValue, order: Int) throws -> Request {
            guard case .object = j else { throw Hoppscotch.unknownVersion(L("petición REST"), j) }
            var r = Request()
            r.meta = Meta.new("req"); r.meta.sortKey = Num(Double(order))
            r.name = j["name"]?.string ?? L("Petición")
            if let d = j["description"]?.string, !d.isEmpty { r.meta.description = d }
            r.scripts = scripts(j)
            countResponses(j)
            if Self.isGraphQL(j) { try graphQL(j, into: &r) } else { try rest(j, into: &r) }
            return r
        }

        mutating func rest(_ j: JSONValue, into r: inout Request) throws {
            let version: Int
            switch j["v"] {
            case nil:
                guard j["url"]?.string != nil, j["path"]?.string != nil else { throw Hoppscotch.unknownVersion(L("petición REST"), nil) }
                version = 0
            case .string(let s)?:
                // A number written as text ("17"), as Hoppscotch writes it.
                guard !s.isEmpty, s.allSatisfy({ $0.isASCII && $0.isNumber }), let n = Int(s) else { throw Hoppscotch.unknownVersion(L("petición REST"), j["v"]) }
                version = n
            case .int(let i)? where i >= 0: version = i
            default: throw Hoppscotch.unknownVersion(L("petición REST"), j["v"])
            }
            guard version <= Hoppscotch.restVersion else { throw Hoppscotch.tooNew(L("petición REST"), version, Hoppscotch.restVersion) }
            r.method = (j["method"]?.string ?? "GET").uppercased()
            let vars = requestVariables(j["requestVariables"])
            r.parameters = pairs(j["params"], vars)
            r.headers = pairs(j["headers"], vars)
            if version == 0 {
                r.url = template((j["url"]?.string ?? "") + (j["path"]?.string ?? ""), vars)
                if let raw = j["rawParams"]?.string, !raw.isEmpty {
                    let type = j["contentType"]?.string ?? ""
                    r.body = RequestBody(mimeType: type.isEmpty ? "application/json" : type, text: template(raw, vars))
                }
                r.authentication = legacyAuth(j, vars)
                return
            }
            r.url = template(j["endpoint"]?.string ?? "", vars)
            r.body = body(j["body"], vars)
            r.authentication = auth(j["auth"], vars) ?? .object([])
        }

        /// Request v0: `auth` is a label, the credentials sit beside it; anything else is no auth (as Hoppscotch's
        /// own migration reads it).
        mutating func legacyAuth(_ j: JSONValue, _ vars: [String: String]) -> JSONValue {
            var o = JSONValue.object([])
            switch j["auth"]?.string ?? "" {
            case "Basic Auth":
                o["type"] = .string("basic")
                o["username"] = .string(template(j["httpUser"]?.string ?? "", vars))
                o["password"] = .string(template(j["httpPassword"]?.string ?? "", vars))
            case "Bearer Token":
                o["type"] = .string("bearer"); o["token"] = .string(template(j["bearerToken"]?.string ?? "", vars))
            default: o["type"] = .string("none")
            }
            return o
        }

        /// A GraphQL request: a POST whose body is `{"query", "variables"}`. Variables that are not JSON on their
        /// own (a `<<name>>` in place of a value) are written as they are, so they render to JSON when sent.
        mutating func graphQL(_ j: JSONValue, into r: inout Request) throws {
            guard let version = Hoppscotch.number(j["v"]) else { throw Hoppscotch.unknownVersion(L("petición GraphQL"), j["v"]) }
            guard version <= Hoppscotch.graphQLVersion else { throw Hoppscotch.tooNew(L("petición GraphQL"), version, Hoppscotch.graphQLVersion) }
            r.method = "POST"
            r.url = template(j["url"]?.string ?? "")
            r.headers = pairs(j["headers"], [:])
            // Version 1 had no authentication; its migration makes it "none".
            r.authentication = version < 2 ? .object([KeyVal(key: "type", value: .string("none"))]) : (auth(j["auth"], [:]) ?? .object([]))
            let query = j["query"]?.string ?? ""
            let varsText = (j["variables"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            var text: String
            if varsText.isEmpty {
                text = JSONValue.object([KeyVal(key: "query", value: .string(query)), KeyVal(key: "variables", value: .object([]))]).prettyJSON()
            } else if let parsed = try? OrderedJSON.parse(varsText) {
                text = JSONValue.object([KeyVal(key: "query", value: .string(query)), KeyVal(key: "variables", value: parsed)]).prettyJSON()
            } else {
                text = "{\n  \"query\": " + JSONValue.quote(query) + ",\n  \"variables\": " + varsText + "\n}"
            }
            text = template(text)
            r.body = RequestBody(mimeType: "application/graphql", text: text)
        }

        // MARK: collections

        mutating func collectionVersion(_ j: JSONValue) throws {
            guard let raw = j["v"] else { return }      // legacy: no version, read like version 1
            guard let v = Hoppscotch.number(raw) else { throw Hoppscotch.unknownVersion(L("colección"), raw) }
            guard v <= Hoppscotch.collectionVersion else { throw Hoppscotch.tooNew(L("colección"), v, Hoppscotch.collectionVersion) }
        }

        /// Folders first, then requests, as Hoppscotch lists them.
        mutating func items(_ j: JSONValue) throws -> [Item] {
            var out: [Item] = []
            for raw in j["folders"]?.arrayValue ?? [] {
                let f = Hoppscotch.withData(raw)
                guard case .object = f else { throw Hoppscotch.unknownVersion(L("colección"), f) }
                try collectionVersion(f)
                var folder = Folder()
                folder.name = f["name"]?.string ?? L("Carpeta")
                folder.meta = Meta.new("fld"); folder.meta.sortKey = Num(Double(out.count))
                if let d = f["description"]?.string, !d.isEmpty { folder.meta.description = d }
                folder.headers = pairs(f["headers"], [:])
                folder.authentication = auth(f["auth"], [:])
                folder.scripts = scripts(f)
                let v = variables(f["variables"])
                if !v.data.objectPairs.isEmpty { folder.environment = v.data }
                if !v.confidential.isEmpty { folder.confidentialKeys = v.confidential }
                folder.children = try items(f)
                rep.folders += 1
                out.append(.folder(folder))
            }
            for q in j["requests"]?.arrayValue ?? [] {
                out.append(.request(try request(q, order: out.count)))
                rep.requests += 1
            }
            return out
        }

        mutating func collection(_ written: JSONValue) throws -> CollectionFile {
            let j = Hoppscotch.withData(written)
            try collectionVersion(j)
            var c = CollectionFile()
            c.name = j["name"]?.string ?? L("Colección")
            var m = Meta.new("wrk")
            if let d = j["description"]?.string, !d.isEmpty { m.description = d }
            c.meta = m
            c.headers = pairs(j["headers"], [:])
            c.authentication = auth(j["auth"], [:])
            c.scripts = scripts(j)
            let v = variables(j["variables"])
            var env = Environments()
            env.data = v.data
            if !v.confidential.isEmpty { env.confidentialKeys = v.confidential }
            c.environments = env
            c.collection = try items(j)
            return c
        }

        mutating func environment(_ j: JSONValue) throws -> SubEnvironment {
            if let raw = j["v"] {
                guard let v = Hoppscotch.number(raw) else { throw Hoppscotch.unknownVersion(L("entorno"), raw) }
                guard v <= Hoppscotch.environmentVersion else { throw Hoppscotch.tooNew(L("entorno"), v, Hoppscotch.environmentVersion) }
            }
            let v = variables(j["variables"])
            var e = SubEnvironment(name: j["name"]?.string ?? L("Entorno"), meta: Meta.new("env"), data: v.data)
            if !v.confidential.isEmpty { e.confidentialKeys = v.confidential }
            return e
        }

        // MARK: notes

        /// What could not come over as it was, for the import banner.
        func notes() -> [String] {
            var out: [String] = []
            func add(_ n: Int, _ format: String) { if n > 0 { out.append(String(format: format, n)) } }
            add(emptySecrets, L("%d variable(s) secretas llegan vacías (Hoppscotch no exporta su valor): escríbelas de nuevo."))
            add(inactiveAuth, L("%d autenticación(es) desactivadas en Hoppscotch llegan como «Sin autenticación», que es lo que allí se enviaba."))
            add(oauthInQuery, L("%d OAuth 2.0 que ponían el token en la URL lo envían aquí en la cabecera Authorization."))
            add(oauthExtras, L("%d OAuth 2.0 con opciones sin equivalente (parámetros avanzados, id_token, descubrimiento OIDC) llegan sin ellas."))
            add(missingFiles, L("%d archivo(s) (cuerpos binarios y partes multipart) no vienen en la exportación de Hoppscotch: elígelos de nuevo."))
            add(partTypes, L("%d tipo(s) de contenido de partes multipart se pierden: aquí no se guardan por parte."))
            add(requestVariables, L("%d variable(s) de petición se escriben en su petición, donde se usan: aquí no hay variables por petición."))
            add(responses, L("%d respuesta(s) guardadas como ejemplo no se importan."))
            if !dynamicLeft.isEmpty {
                let list = dynamicLeft.sorted { $0.key < $1.key }.map { "<<\($0.key)>> ×\($0.value)" }.joined(separator: ", ")
                out.append(String(format: L("Variables dinámicas de Hoppscotch sin equivalente (quedan como texto): %@."), list))
            }
            return out
        }
    }
}
