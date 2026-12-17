import Foundation

/// Postman Collection v2.0 / v2.1 and Postman environment files.
/// RapidAPI for Mac (Paw) reads and writes the same collection format, so this is also its exchange format.
enum Postman {
    static let schema = "https://schema.getpostman.com/json/collection/v2.1.0/collection.json"

    static func isCollection(_ j: JSONValue) -> Bool {
        guard case .object? = j["info"], case .array? = j["item"] else { return false }
        return true
    }

    static func isEnvironment(_ j: JSONValue) -> Bool {
        guard case .array? = j["values"], j["item"] == nil, j["resources"] == nil else { return false }
        return j["name"] != nil
    }

    // MARK: - Template syntax

    private static func isIdentifier(_ s: String) -> Bool {
        guard let f = s.unicodeScalars.first, f == "_" || CharacterSet.letters.contains(f) else { return false }
        return s.unicodeScalars.allSatisfy { $0 == "_" || CharacterSet.alphanumerics.contains($0) }
    }

    /// Rewrites every `open … close` span with `body` (nil keeps the span as it is).
    private static func rewrite(_ text: String, open: String, close: String, _ body: (String) -> String?) -> String {
        guard text.contains(open) else { return text }
        var out = "", rest = Substring(text)
        while let a = rest.range(of: open) {
            guard let b = rest[a.upperBound...].range(of: close) else { break }
            out += rest[..<a.lowerBound]
            let inner = String(rest[a.upperBound..<b.lowerBound])
            out += body(inner.trimmingCharacters(in: .whitespaces)) ?? (open + inner + close)
            rest = rest[b.upperBound...]
        }
        return out + rest
    }

    /// `{{name}}` → `{{ _.name }}`; Postman's dynamic variables that have a tag here become that tag.
    static func toVola(_ text: String) -> String {
        rewrite(text, open: "{{", close: "}}") { name in
            if name.hasPrefix("$") {
                switch name {
                case "$guid", "$randomUUID": return "{% uuid %}"
                case "$timestamp": return "{% now 'unix' %}"
                case "$isoTimestamp": return "{% now 'iso-8601' %}"
                default: return nil
                }
            }
            if name.isEmpty || name.hasPrefix("_.") || name.hasPrefix("_[") { return nil }
            return isIdentifier(name) ? "{{ _.\(name) }}" : "{{ _['\(name.replacingOccurrences(of: "'", with: "\\'"))'] }}"
        }
    }

    /// `{{ _.name }}` → `{{name}}`; the tags Postman has a dynamic variable for become that variable.
    static func toPostman(_ text: String) -> String {
        let vars = rewrite(text, open: "{{", close: "}}") { name in
            var n = name
            if n.hasPrefix("_.") { n.removeFirst(2) }
            else if n.hasPrefix("_['") && n.hasSuffix("']") { n = String(n.dropFirst(3).dropLast(2)).replacingOccurrences(of: "\\'", with: "'") }
            else if n.hasPrefix("_[\"") && n.hasSuffix("\"]") { n = String(n.dropFirst(3).dropLast(2)) }
            return n.isEmpty ? nil : "{{\(n)}}"
        }
        return rewrite(vars, open: "{%", close: "%}") { tag in
            let name = String(tag.prefix { !$0.isWhitespace })
            let args = tag.dropFirst(name.count).lowercased()
            switch name {
            case "uuid": return "{{$guid}}"
            case "now":
                if args.contains("unix") || args.contains("seconds") { return "{{$timestamp}}" }
                if args.contains("iso") || args.trimmingCharacters(in: .whitespaces).isEmpty { return "{{$isoTimestamp}}" }
                return nil
            default: return nil
            }
        }
    }

    // MARK: - Import

    private static func text(_ v: JSONValue?) -> String? {
        switch v {
        case .string(let s)?: return s
        case .object?: return v?["content"]?.string
        case .int?, .double?, .bool?: return v?.string
        default: return nil
        }
    }

    private static func pairs(_ v: JSONValue?) -> [KV]? {
        guard case .array(let a)? = v else { return nil }
        let out: [KV] = a.compactMap { x in
            guard case .object = x else { return nil }
            var kv = KV(name: toVola(x["key"]?.string ?? ""), value: toVola(text(x["value"]) ?? ""),
                        disabled: x["disabled"]?.bool == true ? true : nil)
            if let d = text(x["description"]), !d.isEmpty { kv.description = d }
            if x["type"]?.string == "file" {
                kv.type = "file"
                if case .array(let srcs)? = x["src"] { kv.fileName = srcs.first?.string } else { kv.fileName = x["src"]?.string }
            }
            return (kv.name.isEmpty && kv.value.isEmpty && kv.fileName == nil) ? nil : kv
        }
        return out.isEmpty ? nil : out
    }

    private static func scripts(_ v: JSONValue?) -> Scripts? {
        guard case .array(let events)? = v else { return nil }
        func code(_ listen: String) -> String? {
            let parts: [String] = events.filter { $0["listen"]?.string == listen }.compactMap { e in
                switch e["script"]?["exec"] {
                case .array(let lines)?: return lines.compactMap { $0.string }.joined(separator: "\n")
                case .string(let s)?: return s
                default: return nil
                }
            }
            let joined = parts.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            return joined.isEmpty ? nil : joined
        }
        let pre = code("prerequest"), post = code("test")
        return (pre == nil && post == nil) ? nil : Scripts(preRequest: pre, afterResponse: post)
    }

    /// nil = nothing said (inherit). `unsupported` collects the types that have no equivalent here.
    private static func auth(_ v: JSONValue?, unsupported: inout [String: Int]) -> JSONValue? {
        guard let v = v, case .object = v, let type = v["type"]?.string else { return nil }
        // v2.1 keeps the fields as [{key, value}], v2.0 as an object.
        func get(_ k: String) -> String? {
            switch v[type] {
            case .array(let a)?: return (a.first { $0["key"]?.string == k }?["value"]).flatMap { text($0) }.map(toVola)
            case .object?: return text(v[type]?[k]).map(toVola)
            default: return nil
            }
        }
        var o = JSONValue.object([])
        func put(_ key: String, _ value: String?) { if let value, !value.isEmpty { o[key] = .string(value) } }
        switch type {
        case "noauth": o["type"] = .string("none")
        case "bearer": o["type"] = .string("bearer"); o["token"] = .string(get("token") ?? "")
        case "basic", "digest", "ntlm":
            o["type"] = .string(type); o["username"] = .string(get("username") ?? ""); o["password"] = .string(get("password") ?? "")
        case "apikey":
            o["type"] = .string("apikey"); o["key"] = .string(get("key") ?? ""); o["value"] = .string(get("value") ?? "")
            o["addTo"] = .string(get("in") == "query" ? "queryParams" : "header")
        case "oauth2":
            o["type"] = .string("oauth2")
            let grant = get("grant_type") ?? "authorization_code"
            switch grant {
            case "client_credentials": o["grantType"] = .string("client_credentials")
            case "password_credentials": o["grantType"] = .string("password")
            case "implicit": o["grantType"] = .string("implicit")
            default:
                o["grantType"] = .string("authorization_code")
                if grant == "authorization_code_with_pkce" { o["usePkce"] = .bool(true) }
            }
            put("accessTokenUrl", get("accessTokenUrl")); put("authorizationUrl", get("authUrl"))
            put("clientId", get("clientId")); put("clientSecret", get("clientSecret"))
            put("scope", get("scope")); put("audience", get("audience")); put("redirectUrl", get("redirect_uri"))
            put("username", get("username")); put("password", get("password")); put("state", get("state"))
            put("accessToken", get("accessToken")); put("tokenPrefix", get("headerPrefix"))
            if get("client_authentication") == "body" { o["credentialsInBody"] = .bool(true) }
        default:
            unsupported[type, default: 0] += 1
            return nil
        }
        return o
    }

    private static func splitQuery(_ raw: String) -> (String, [KV]) {
        guard let q = raw.firstIndex(of: "?") else { return (raw, []) }
        var rest = String(raw[raw.index(after: q)...])
        if let h = rest.firstIndex(of: "#") { rest = String(rest[..<h]) }
        let kvs: [KV] = rest.split(separator: "&").map { part in
            let bits = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            return KV(name: String(bits[0]), value: bits.count > 1 ? String(bits[1]) : "")
        }
        return (String(raw[..<q]), kvs)
    }

    private static func request(_ item: JSONValue, order: Int, unsupported: inout [String: Int]) -> Request {
        var r = Request()
        r.name = item["name"]?.string ?? L("Petición")
        r.meta = Meta.new("req"); r.meta.sortKey = Num(Double(order))
        let q = item["request"] ?? .object([])
        if case .string(let url) = q {          // shorthand: the request is just a URL
            let (base, query) = splitQuery(toVola(url))
            r.url = base; r.parameters = query.isEmpty ? nil : query
            r.authentication = .object([])
            return r
        }
        r.method = (q["method"]?.string ?? "GET").uppercased()
        if let d = text(q["description"]) ?? text(item["description"]), !d.isEmpty { r.meta.description = d }

        let raw: String
        if case .string(let s)? = q["url"] { raw = s } else { raw = q["url"]?["raw"]?.string ?? rebuilt(q["url"]) }
        let (base, fromRaw) = splitQuery(toVola(raw))
        r.url = base
        r.parameters = pairs(q["url"]?["query"]) ?? (fromRaw.isEmpty ? nil : fromRaw)
        r.pathParameters = pairs(q["url"]?["variable"])
        r.headers = pairs(q["header"])
        r.authentication = auth(q["auth"], unsupported: &unsupported) ?? .object([])
        r.scripts = scripts(item["event"])

        if let b = q["body"], case .object = b, b["disabled"]?.bool != true {
            switch b["mode"]?.string ?? "" {
            case "raw":
                let t = b["raw"]?.string ?? ""
                let declared = (r.headers ?? []).first { $0.name.lowercased() == "content-type" && $0.enabled }?.value
                    .split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
                let mime: String
                switch b["options"]?["raw"]?["language"]?.string ?? "" {
                case "text": mime = "text/plain"
                case "json": mime = "application/json"
                case "xml": mime = "application/xml"
                case "html": mime = "text/html"
                case "javascript": mime = "application/javascript"
                default:
                    let s = t.trimmingCharacters(in: .whitespacesAndNewlines)
                    mime = declared ?? ((s.hasPrefix("{") || s.hasPrefix("[")) ? "application/json" : "text/plain")
                }
                if !t.isEmpty { r.body = RequestBody(mimeType: mime, text: toVola(t)) }
            case "urlencoded":
                r.body = RequestBody(mimeType: "application/x-www-form-urlencoded", params: pairs(b["urlencoded"]) ?? [])
            case "formdata":
                r.body = RequestBody(mimeType: "multipart/form-data", params: pairs(b["formdata"]) ?? [])
            case "file":
                r.body = RequestBody(mimeType: "application/octet-stream", fileName: b["file"]?["src"]?.string ?? "")
            case "graphql":
                var g = JSONValue.object([])
                g["query"] = .string(b["graphql"]?["query"]?.string ?? "")
                if let vars = b["graphql"]?["variables"] {
                    if case .string(let s) = vars { g["variables"] = (try? OrderedJSON.parse(s)) ?? vars } else { g["variables"] = vars }
                }
                r.body = RequestBody(mimeType: "application/graphql", text: toVola(g.prettyJSON()))
            default: break
            }
        }
        return r
    }

    /// A URL object without `raw`.
    private static func rebuilt(_ u: JSONValue?) -> String {
        guard let u = u, case .object = u else { return "" }
        func joined(_ v: JSONValue?, _ sep: String) -> String {
            if case .array(let a)? = v { return a.compactMap { $0.string ?? $0["value"]?.string }.joined(separator: sep) }
            return v?.string ?? ""
        }
        var s = ""
        if let p = u["protocol"]?.string, !p.isEmpty { s += p + "://" }
        s += joined(u["host"], ".")
        if let port = u["port"]?.string, !port.isEmpty { s += ":" + port }
        let path = joined(u["path"], "/")
        if !path.isEmpty { s += "/" + path }
        return s
    }

    private static func items(_ v: JSONValue?, rep: inout Importer.Report) -> [Item] {
        guard case .array(let a)? = v else { return [] }
        var out: [Item] = []
        for (i, it) in a.enumerated() {
            if it["request"] == nil, case .array? = it["item"] {
                var f = Folder()
                f.name = it["name"]?.string ?? L("Carpeta")
                f.meta = Meta.new("fld"); f.meta.sortKey = Num(Double(i))
                if let d = text(it["description"]), !d.isEmpty { f.meta.description = d }
                f.authentication = auth(it["auth"], unsupported: &rep.unsupportedAuth)
                f.scripts = scripts(it["event"])
                f.children = items(it["item"], rep: &rep)
                rep.folders += 1
                out.append(.folder(f))
            } else if it["request"] != nil {
                out.append(.request(request(it, order: i, unsupported: &rep.unsupportedAuth)))
                rep.requests += 1
            }
        }
        return out
    }

    private static func variables(_ v: JSONValue?, key: String = "key") -> JSONValue {
        var data = JSONValue.object([])
        if case .array(let a)? = v {
            for x in a where x["disabled"]?.bool != true && x["enabled"]?.bool != false {
                guard let k = x[key]?.string, !k.isEmpty else { continue }
                data[k] = .string(toVola(text(x["value"]) ?? ""))
            }
        }
        return data
    }

    static func importCollection(_ j: JSONValue) -> Importer.Report {
        var rep = Importer.Report()
        var c = CollectionFile()
        c.name = j["info"]?["name"]?.string ?? L("Colección")
        var m = Meta.new("wrk")
        // The same Postman collection imported twice updates the first one instead of duplicating it.
        if let pid = j["info"]?["_postman_id"]?.string, !pid.isEmpty {
            m.id = "wrk_" + pid.replacingOccurrences(of: "-", with: "").lowercased()
        }
        if let d = text(j["info"]?["description"]), !d.isEmpty { m.description = d }
        c.meta = m
        c.collection = items(j["item"], rep: &rep)
        c.authentication = auth(j["auth"], unsupported: &rep.unsupportedAuth)
        c.scripts = scripts(j["event"])
        var env = Environments()
        env.data = variables(j["variable"])
        c.environments = env
        rep.collections = [c]
        return rep
    }

    static func importEnvironment(_ j: JSONValue) -> SubEnvironment {
        SubEnvironment(name: j["name"]?.string ?? L("Entorno"), meta: Meta.new("env"), data: variables(j["values"]))
    }

    // MARK: - Export

    private static func obj(_ pairs: [(String, JSONValue)]) -> JSONValue { .object(pairs.map { KeyVal(key: $0.0, value: $0.1) }) }

    private static func uuid(from id: String) -> String {
        let hex = id.split(separator: "_").last.map(String.init) ?? ""
        guard hex.count == 32, hex.allSatisfy({ $0.isHexDigit }) else { return UUID().uuidString.lowercased() }
        let c = Array(hex)
        return [c[0..<8], c[8..<12], c[12..<16], c[16..<20], c[20..<32]].map { String($0) }.joined(separator: "-")
    }

    private static func pairsOut(_ kvs: [KV]?, form: Bool = false) -> JSONValue {
        .array((kvs ?? []).map { kv in
            var o = obj([("key", .string(toPostman(kv.name)))])
            if form && kv.type == "file" { o["type"] = .string("file"); o["src"] = .string(kv.fileName ?? "") }
            else { o["value"] = .string(toPostman(kv.value)); if form { o["type"] = .string("text") } }
            if let d = kv.description, !d.isEmpty { o["description"] = .string(d) }
            if !kv.enabled { o["disabled"] = .bool(true) }
            return o
        })
    }

    private static func eventsOut(_ s: Scripts?) -> JSONValue? {
        var out: [JSONValue] = []
        for (listen, code) in [("prerequest", s?.preRequest), ("test", s?.afterResponse)] {
            guard let code, !code.isEmpty else { continue }
            let lines = code.components(separatedBy: "\n").map { JSONValue.string($0) }
            out.append(obj([("listen", .string(listen)), ("script", obj([("type", .string("text/javascript")), ("exec", .array(lines))]))]))
        }
        return out.isEmpty ? nil : .array(out)
    }

    /// nil = inherit (Postman's meaning of a missing `auth`).
    private static func authOut(_ a: JSONValue?, dropped: inout [String: Int]) -> JSONValue? {
        guard let a = a, let type = a["type"]?.string, !type.isEmpty else { return nil }
        func s(_ k: String) -> String { toPostman(a[k]?.string ?? "") }
        func fields(_ list: [(String, String)]) -> JSONValue {
            .array(list.filter { !$0.1.isEmpty }.map { obj([("key", .string($0.0)), ("value", .string($0.1)), ("type", .string("string"))]) })
        }
        switch type {
        case "none": return obj([("type", .string("noauth"))])
        case "bearer": return obj([("type", .string("bearer")), ("bearer", fields([("token", s("token"))]))])
        case "basic", "digest", "ntlm":
            return obj([("type", .string(type)), (type, fields([("username", s("username")), ("password", s("password"))]))])
        case "apikey":
            return obj([("type", .string("apikey")), ("apikey", fields([("key", s("key")), ("value", s("value")),
                                                                         ("in", a["addTo"]?.string == "queryParams" ? "query" : "header")]))])
        case "oauth2":
            let grant: String
            switch a["grantType"]?.string ?? "client_credentials" {
            case "password": grant = "password_credentials"
            case "authorization_code": grant = a["usePkce"]?.bool == true ? "authorization_code_with_pkce" : "authorization_code"
            case "implicit": grant = "implicit"
            default: grant = "client_credentials"       // Postman has no stand-alone refresh_token grant
            }
            return obj([("type", .string("oauth2")), ("oauth2", fields([
                ("grant_type", grant), ("accessTokenUrl", s("accessTokenUrl")), ("authUrl", s("authorizationUrl")),
                ("clientId", s("clientId")), ("clientSecret", s("clientSecret")), ("scope", s("scope")), ("audience", s("audience")),
                ("redirect_uri", s("redirectUrl")), ("username", s("username")), ("password", s("password")), ("state", s("state")),
                ("accessToken", s("accessToken")), ("headerPrefix", s("tokenPrefix")),
                ("client_authentication", a["credentialsInBody"]?.bool == true ? "body" : "header"), ("addTokenTo", "header")]))])
        default:
            dropped[type, default: 0] += 1
            return nil
        }
    }

    private static func urlOut(_ r: Request) -> JSONValue {
        // A query typed into the URL itself joins the parameter list, where Postman keeps it.
        let (base, embedded) = splitQuery(toPostman(r.url))
        var r = r
        if !embedded.isEmpty { r.parameters = embedded + (r.parameters ?? []) }
        let enabled = (r.parameters ?? []).filter { $0.enabled && !$0.name.isEmpty }
        let query = enabled.map { toPostman($0.name) + "=" + toPostman($0.value) }.joined(separator: "&")
        var o = obj([("raw", .string(query.isEmpty ? base : base + "?" + query))])
        var rest = base
        if let p = rest.range(of: "://") { o["protocol"] = .string(String(rest[..<p.lowerBound])); rest = String(rest[p.upperBound...]) }
        if let h = rest.firstIndex(of: "#") { rest = String(rest[..<h]) }
        if let q = rest.firstIndex(of: "?") { rest = String(rest[..<q]) }
        let slash = rest.firstIndex(of: "/")
        var host = String(slash.map { rest[..<$0] } ?? Substring(rest))
        let path = slash.map { String(rest[rest.index(after: $0)...]) } ?? ""
        if !host.contains("{{"), let colon = host.lastIndex(of: ":"), host.index(after: colon) < host.endIndex,
           host[host.index(after: colon)...].allSatisfy({ $0.isNumber }) {
            o["port"] = .string(String(host[host.index(after: colon)...])); host = String(host[..<colon])
        }
        if !host.isEmpty {
            o["host"] = .array(host.contains("{{") ? [.string(host)] : host.split(separator: ".").map { .string(String($0)) })
        }
        if !path.isEmpty { o["path"] = .array(path.split(separator: "/", omittingEmptySubsequences: false).map { .string(String($0)) }) }
        if !(r.parameters ?? []).isEmpty { o["query"] = pairsOut(r.parameters) }
        if !(r.pathParameters ?? []).isEmpty { o["variable"] = pairsOut(r.pathParameters) }
        return o
    }

    private static func bodyOut(_ b: RequestBody?) -> JSONValue? {
        guard let b = b else { return nil }
        let mime = (b.mimeType ?? "").lowercased()
        if mime == "application/x-www-form-urlencoded" { return obj([("mode", .string("urlencoded")), ("urlencoded", pairsOut(b.params))]) }
        if mime == "multipart/form-data" { return obj([("mode", .string("formdata")), ("formdata", pairsOut(b.params, form: true))]) }
        if mime == "application/octet-stream" || (b.text == nil && b.fileName != nil) {
            return obj([("mode", .string("file")), ("file", obj([("src", .string(b.fileName ?? ""))]))])
        }
        guard let t = b.text, !t.isEmpty else { return nil }
        if mime == "application/graphql", let g = try? OrderedJSON.parse(t) {
            var q = obj([("query", .string(toPostman(g["query"]?.string ?? "")))])
            if var v = g["variables"], v != .null {
                // Variables kept as JSON text are written the same way as variables kept as an object.
                if case .string(let s) = v, let parsed = try? OrderedJSON.parse(s) { v = parsed }
                q["variables"] = .string(toPostman(v.string ?? v.prettyJSON()))
            }
            return obj([("mode", .string("graphql")), ("graphql", q)])
        }
        let language: String
        if mime.contains("json") { language = "json" }
        else if mime.contains("xml") { language = "xml" }
        else if mime.contains("html") { language = "html" }
        else if mime.contains("javascript") { language = "javascript" }
        else { language = "text" }
        return obj([("mode", .string("raw")), ("raw", .string(toPostman(t))), ("options", obj([("raw", obj([("language", .string(language))]))]))])
    }

    private static func itemsOut(_ list: [Item], inherited: [KV], above: [Folder] = [], dropped: inout [String: Int]) -> [JSONValue] {
        var out: [JSONValue] = []
        for it in list.sortedForDisplay {
            switch it {
            case .folder(let f):
                var o = obj([("name", .string(f.name))])
                if let d = f.meta.description, !d.isEmpty { o["description"] = .string(d) }
                o["item"] = .array(itemsOut(f.children ?? [], inherited: inherited + (f.headers ?? []).filter { $0.enabled }, above: above + [f], dropped: &dropped))
                if let a = authOut(f.authentication, dropped: &dropped) { o["auth"] = a }
                if let e = eventsOut(f.scripts) { o["event"] = e }
                if !(f.environment?.objectPairs.isEmpty ?? true) { dropped[L("variables de carpeta"), default: 0] += 1 }
                out.append(o)
            case .request(let r):
                var o = obj([("name", .string(r.name))])
                if let e = eventsOut(r.scripts) { o["event"] = e }
                var q = obj([("method", .string(r.method))])
                // Postman has no headers on folders or collections: the inherited ones go into each request.
                let own = Set((r.headers ?? []).map { $0.name.lowercased() })
                q["header"] = pairsOut(inherited.filter { !own.contains($0.name.lowercased()) } + (r.headers ?? []))
                if let b = bodyOut(r.body) { q["body"] = b }
                // Nor parameters on folders: the ones the request inherits and does not replace go into it too.
                var sent = r
                let given = RequestBuilder.inheritedParameters(request: r, ancestors: above).filter { !$0.replaced }.map(\.parameter)
                if !given.isEmpty { sent.parameters = given + (r.parameters ?? []) }
                q["url"] = urlOut(sent)
                if let a = authOut(r.authentication, dropped: &dropped) { q["auth"] = a }
                if let d = r.meta.description, !d.isEmpty { q["description"] = .string(d) }
                o["request"] = q
                o["response"] = .array([])
                out.append(o)
            case .other(let v):
                dropped[v["reflectionApi"] != nil ? "gRPC" : "WebSocket", default: 0] += 1
            }
        }
        return out
    }

    private static func variablesOut(_ data: JSONValue?, extra: [(String, JSONValue)]) -> JSONValue {
        // Unnamed variables are left out and a repeated name keeps its last value, as it does when rendering.
        var unique = JSONValue.object([])
        for kv in data?.objectPairs ?? [] where !kv.key.isEmpty { unique[kv.key] = kv.value }
        return .array(unique.objectPairs.map { kv in
            let value = kv.value.string ?? (kv.value == .null ? "" : kv.value.prettyJSON())
            return obj([("key", .string(kv.key)), ("value", .string(toPostman(value)))] + extra)
        })
    }

    struct Export {
        var collection: JSONValue
        /// One Postman environment file per sub-environment.
        var environments: [(name: String, json: JSONValue)] = []
        /// What Postman has no place for, by kind.
        var dropped: [String: Int] = [:]
    }

    static func export(_ c: CollectionFile) -> Export {
        var dropped: [String: Int] = [:]
        // Postman has no groups of collections: left out, and said so.
        if CollectionGroup.normalized(c.group) != nil { dropped[L("grupo de la colección"), default: 0] += 1 }
        var info = obj([("_postman_id", .string(uuid(from: c.id))), ("name", .string(c.displayName))])
        if let d = c.meta?.description, !d.isEmpty { info["description"] = .string(d) }
        info["schema"] = .string(schema)
        var root = obj([("info", info)])
        root["item"] = .array(itemsOut(c.collection ?? [], inherited: (c.headers ?? []).filter { $0.enabled }, dropped: &dropped))
        if let a = authOut(c.authentication, dropped: &dropped) { root["auth"] = a }
        if let e = eventsOut(c.scripts) { root["event"] = e }
        let vars = variablesOut(c.environments?.data, extra: [("type", .string("string"))])
        if case .array(let a) = vars, !a.isEmpty { root["variable"] = vars }
        var out = Export(collection: root)
        for sub in c.environments?.subEnvironments ?? [] {
            let e = obj([("id", .string(uuid(from: sub.meta?.id ?? ""))), ("name", .string(sub.name)),
                         ("values", variablesOut(sub.data, extra: [("type", .string("default")), ("enabled", .bool(true))])),
                         ("_postman_variable_scope", .string("environment"))])
            out.environments.append((sub.name, e))
        }
        out.dropped = dropped
        return out
    }
}
