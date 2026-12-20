import FalciotOpenAPI
import Foundation

/// OpenAPI 3.0 / 3.1 and Swagger 2.0 documents (JSON, or YAML read by `ImportLimits.yamlValue`) as one collection.
///
/// One request per path and method, in folders by the operation's first tag (untagged ones at the root). The first
/// server (Swagger: scheme, host and basePath) is `base_url` in the base environment, each other server a
/// sub-environment; URLs are `{{ _.base_url }}/path`. A whole path segment `{id}` becomes `:id` with a path parameter;
/// a parameter inside a segment becomes `{{ _.name }}` with a variable. Query and header parameters are added with
/// their example (disabled when optional); a body gets an example built from `example`, `examples` or the schema.
/// Security schemes become authentication with empty secrets. Only references inside the document (`#/…`) are
/// followed: a `$ref` to another file or a URL is never fetched and is counted in the report.
typealias OpenAPI = OpenAPIParser

extension OpenAPIParser {
    /// The value a parameter or form field starts with: an example or default it declares, never an invented one.
    private static func hint(_ p: JSONValue, schema: JSONValue?, _ doc: inout Doc) -> String {
        func text(_ v: JSONValue) -> String {
            switch v {
            case .null: return ""
            case .array(let a): return a.map(text).joined(separator: ",")
            case .object: return v.prettyJSON().replacingOccurrences(of: "\n", with: "").replacingOccurrences(of: "  ", with: "")
            default: return v.string ?? ""
            }
        }
        if let e = p["example"] { return text(e) }
        if let ex = p["examples"]?.objectPairs.first?.value, let v = doc.resolve(ex)?["value"] { return text(v) }
        if let e = p["x-example"] { return text(e) }
        let s = doc.resolve(schema)
        for k in ["example", "default"] { if let e = s?[k] { return text(e) } }
        if case .array(let list)? = s?["examples"], let first = list.first { return text(first) }
        if case .array(let list)? = s?["enum"], let first = list.first { return text(first) }
        if let d = p["default"] { return text(d) }
        if case .array(let list)? = p["enum"], let first = list.first { return text(first) }
        return ""
    }

    /// A small XML document for an XML body: the schema's properties as elements.
    private static func xml(_ value: JSONValue, name: String, indent: String = "") -> String {
        func esc(_ s: String) -> String { s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;") }
        let tag = name.isEmpty ? "root" : name
        switch value {
        case .object(let o):
            if o.isEmpty { return "\(indent)<\(tag)/>" }
            return "\(indent)<\(tag)>\n" + o.map { xml($0.value, name: $0.key, indent: indent + "  ") }.joined(separator: "\n") + "\n\(indent)</\(tag)>"
        case .array(let a): return a.map { xml($0, name: tag, indent: indent) }.joined(separator: "\n")
        case .null: return "\(indent)<\(tag)/>"
        default: return "\(indent)<\(tag)>\(esc(value.string ?? ""))</\(tag)>"
        }
    }

    // MARK: security

    /// A security scheme as authentication (secrets empty); nil when Vola has no equivalent (counted by kind).
    private static func auth(_ schemeIn: JSONValue?, scopes: [String], _ doc: inout Doc, unsupported: inout [String: Int]) -> JSONValue? {
        guard let s = doc.resolve(schemeIn) else { return nil }
        var o = JSONValue.object([])
        func put(_ k: String, _ v: String?) { if let v, !v.isEmpty { o[k] = .string(ImportText.literal(v)) } }
        switch s["type"]?.string ?? "" {
        case "basic":                                    // Swagger 2
            o["type"] = .string("basic"); o["username"] = .string(""); o["password"] = .string("")
        case "http":
            switch (s["scheme"]?.string ?? "").lowercased() {
            case "basic": o["type"] = .string("basic"); o["username"] = .string(""); o["password"] = .string("")
            case "bearer": o["type"] = .string("bearer"); o["token"] = .string("")
            case "digest": o["type"] = .string("digest"); o["username"] = .string(""); o["password"] = .string("")
            default: unsupported["http " + (s["scheme"]?.string ?? ""), default: 0] += 1; return nil
            }
        case "apiKey":
            let place = s["in"]?.string ?? "header"
            o["type"] = .string("apikey"); o["key"] = .string(ImportText.literal(s["name"]?.string ?? "")); o["value"] = .string("")
            o["addTo"] = .string(place == "query" ? "queryParams" : (place == "cookie" ? "cookie" : "header"))
        case "oauth2":
            o["type"] = .string("oauth2")
            if doc.swagger2 {
                switch s["flow"]?.string ?? "" {
                case "application": o["grantType"] = .string("client_credentials")
                case "password": o["grantType"] = .string("password")
                case "implicit": o["grantType"] = .string("implicit")
                default: o["grantType"] = .string("authorization_code")
                }
                put("authorizationUrl", s["authorizationUrl"]?.string); put("accessTokenUrl", s["tokenUrl"]?.string)
            } else {
                let flows = s["flows"] ?? .object([])
                // The flows Vola runs itself first; the others need a token pasted in.
                let order: [(String, String)] = [("clientCredentials", "client_credentials"), ("password", "password"),
                                                 ("authorizationCode", "authorization_code"), ("implicit", "implicit")]
                guard let (key, grant) = order.first(where: { flows[$0.0] != nil }) else { unsupported["oauth2", default: 0] += 1; return nil }
                let f = flows[key] ?? .object([])
                o["grantType"] = .string(grant)
                put("authorizationUrl", f["authorizationUrl"]?.string); put("accessTokenUrl", f["tokenUrl"]?.string)
            }
            o["clientId"] = .string(""); o["clientSecret"] = .string("")
            put("scope", scopes.joined(separator: " "))
        default:
            unsupported[s["type"]?.string ?? "?", default: 0] += 1
            return nil
        }
        return o
    }

    /// The first alternative of a security requirement list, as authentication. `[]` or `[{}]` = none.
    private static func requirement(_ list: JSONValue?, schemes: JSONValue?, _ doc: inout Doc, unsupported: inout [String: Int]) -> JSONValue? {
        guard case .array(let alternatives)? = list else { return nil }
        guard let first = alternatives.first, let pick = first.objectPairs.first else { return .object([KeyVal(key: "type", value: .string("none"))]) }
        let scopes = pick.value.arrayValue.compactMap(\.string)
        guard let scheme = schemes?[pick.key] else { unsupported[pick.key, default: 0] += 1; return nil }
        return auth(scheme, scopes: scopes, &doc, unsupported: &unsupported)
    }

    // MARK: operations

    private static func path(_ raw: String, params: [JSONValue], _ doc: inout Doc, variables: inout JSONValue) -> (url: String, pathParams: [KV]) {
        var out = "", pathParams: [KV] = []
        func value(_ n: String) -> String {
            guard let p = params.first(where: { $0["name"]?.string == n && $0["in"]?.string == "path" }) else { return "" }
            return ImportText.literal(hint(p, schema: p["schema"], &doc))
        }
        let segments = raw.split(separator: "/", omittingEmptySubsequences: false)
        for (i, seg) in segments.enumerated() {
            if i > 0 { out += "/" }
            let s = String(seg)
            if s.hasPrefix("{"), s.hasSuffix("}"), s.count > 2, !s.dropFirst().dropLast().contains("{") {
                let n = String(s.dropFirst().dropLast())
                out += ":" + n
                if !pathParams.contains(where: { $0.name == n }) { pathParams.append(KV(name: n, value: value(n))) }
            } else if s.contains("{") {
                // A parameter inside a segment (`{name}.json`) cannot be a path parameter: it becomes a variable.
                var rest = Substring(s)
                while let a = rest.firstIndex(of: "{"), let b = rest[a...].firstIndex(of: "}") {
                    out += ImportText.literal(String(rest[..<a]))
                    let n = String(rest[rest.index(after: a)..<b])
                    let safe = n.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" } && !(n.first?.isNumber ?? true)
                    if safe {
                        out += "{{ _.\(n) }}"
                        if variables[n] == nil { variables[n] = .string(value(n)) }
                    } else { out += ImportText.literal("{" + n + "}") }
                    rest = rest[rest.index(after: b)...]
                }
                out += ImportText.literal(String(rest))
            } else {
                out += ImportText.literal(s)
            }
        }
        return (out, pathParams)
    }

    private static func mediaPick(_ types: [String]) -> String? {
        let lower = types.map { $0.lowercased() }
        if let i = lower.firstIndex(of: "application/json") { return types[i] }
        if let i = lower.firstIndex(where: { $0.hasSuffix("+json") || $0.contains("/json") }) { return types[i] }
        for t in ["application/x-www-form-urlencoded", "multipart/form-data", "application/xml", "text/xml", "text/plain"] {
            if let i = lower.firstIndex(of: t) { return types[i] }
        }
        return types.first
    }

    /// A body for the chosen media type from its example(s) or schema.
    private static func body(mime: String, media: JSONValue?, schema: JSONValue?, required: [String], _ doc: inout Doc) -> RequestBody {
        let m = mime.lowercased()
        var budget = exampleBudget
        func sample() -> JSONValue {
            if let e = media?["example"] { return e }
            if let first = media?["examples"]?.objectPairs.first?.value, let v = doc.resolve(first)?["value"] { return v }
            return example(schema, &doc, budget: &budget)
        }
        if m == "application/x-www-form-urlencoded" || m == "multipart/form-data" {
            let props = doc.resolve(doc.resolve(schema)?["properties"])?.objectPairs ?? []
            let req = Set(doc.resolve(schema)?["required"]?.arrayValue.compactMap(\.string) ?? required)
            let params: [KV] = props.prefix(200).map { kv in
                let s = doc.resolve(kv.value)
                var p = KV(name: ImportText.literal(kv.key), value: "", disabled: req.contains(kv.key) ? nil : true)
                let format = s?["format"]?.string ?? "", isFile = format == "binary" || format == "base64" || s?["contentMediaType"] != nil
                if m == "multipart/form-data" && isFile { p.type = "file"; p.fileName = "" }
                else { p.value = ImportText.literal(hint(.object([]), schema: kv.value, &doc)) }
                if let d = s?["description"]?.string, !d.isEmpty { p.description = d }
                return p
            }
            return RequestBody(mimeType: m, params: params)
        }
        if m == "application/octet-stream" || m.hasPrefix("image/") || m.hasPrefix("audio/") || m.hasPrefix("video/") || m == "application/pdf" {
            return RequestBody(mimeType: "application/octet-stream", fileName: "")
        }
        let value = sample()
        let text: String
        if m.contains("json") {
            text = value == .null ? "" : value.prettyJSON()
        } else if m.contains("xml") {
            if case .string(let s) = value { text = s } else {
                let name = doc.resolve(schema)?["xml"]?["name"]?.string ?? (schema?["$ref"]?.string?.split(separator: "/").last.map(String.init) ?? "root")
                text = value == .null ? "" : "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n" + xml(value, name: name)
            }
        } else {
            text = value.string ?? (value == .null ? "" : value.prettyJSON())
        }
        return RequestBody(mimeType: mime, text: ImportText.literal(text))
    }

    static func importDocument(_ root: JSONValue, documentURL: URL? = nil) -> Importer.Report {
        var rep = Importer.Report()
        rep.openAPI = true
        let swagger2 = root["swagger"] != nil
        var doc = Doc(root: root, swagger2: swagger2)
        rep.skippedRefs = remoteRefs(root)

        var c = CollectionFile()
        c.name = root["info"]?["title"]?.string.flatMap { $0.isEmpty ? nil : $0 } ?? L("Colección")
        var meta = Meta.new("wrk")
        let desc = root["info"]?["description"]?.string ?? ""
        meta.description = desc.isEmpty ? nil : desc
        c.meta = meta

        // Servers: the first is base_url in the base environment, every one a sub-environment when there are several.
        let list = servers(root, swagger2: swagger2, documentURL: documentURL)
        var data = JSONValue.object([KeyVal(key: "base_url", value: .string(ImportText.literal(list.first?.url ?? "")))])
        var env = Environments()
        if list.count > 1 {
            env.subEnvironments = list.map { SubEnvironment(name: $0.name, meta: Meta.new("env"), data: .object([KeyVal(key: "base_url", value: .string(ImportText.literal($0.url)))])) }
        }

        let schemes = securitySchemes(root)
        c.authentication = requirement(root["security"], schemes: schemes, &doc, unsupported: &rep.unsupportedAuth)
        if c.authentication?["type"]?.string == "none" { c.authentication = nil }

        // Folders by tag: the order of the top-level tag list, then the order tags are first used.
        var folders: [Folder] = []
        let tagInfo = root["tags"]?.arrayValue ?? []
        func folderIndex(_ tag: String) -> Int {
            if let i = folders.firstIndex(where: { $0.name == tag }) { return i }
            var f = Folder(); f.name = tag; f.meta = Meta.new("fld"); f.children = []
            if let d = tagInfo.first(where: { $0["name"]?.string == tag })?["description"]?.string, !d.isEmpty { f.meta.description = d }
            folders.append(f)
            return folders.count - 1
        }
        for t in tagInfo { if let n = t["name"]?.string, !n.isEmpty { _ = folderIndex(n) } }

        var rootItems: [Item] = []
        var order = 0
        let globalConsumes = root["consumes"]?.arrayValue.compactMap(\.string) ?? []
        for operation in operations(&doc, limit: ImportLimits.maxRequests) {
            let rawPath = operation.path, op = operation.value, params = operation.parameters
            var r = Request()
            r.method = operation.method
            let summary = op["summary"]?.string ?? "", opID = op["operationId"]?.string ?? ""
            r.name = !summary.isEmpty ? summary : (!opID.isEmpty ? opID : "\(r.method) \(rawPath)")
            r.meta = Meta.new("req"); r.meta.sortKey = Num(Double(order)); order += 1
            let d = op["description"]?.string ?? ""
            if !d.isEmpty { r.meta.description = d }
            // An operation or path with its own servers uses the first of them instead of base_url.
            let ownServer = operation.servers.flatMap { servers(.object([KeyVal(key: "servers", value: $0)]), swagger2: false).first?.url }
            let built = path(rawPath, params: params, &doc, variables: &data)
            r.url = (ownServer.map(ImportText.literal) ?? "{{ _.base_url }}") + built.url
            r.pathParameters = built.pathParams.isEmpty ? nil : built.pathParams
            var query: [KV] = [], headers: [KV] = [], cookies: [String] = [], cookiesRequired = false
            var formParams: [JSONValue] = [], bodyParam: JSONValue?
            for p in params {
                let n = p["name"]?.string ?? ""
                let required = p["required"]?.bool == true
                let value = ImportText.literal(hint(p, schema: swagger2 ? p : p["schema"], &doc))
                var kv = KV(name: ImportText.literal(n), value: value, disabled: required ? nil : true)
                if let pd = p["description"]?.string, !pd.isEmpty { kv.description = pd }
                switch p["in"]?.string ?? "" {
                case "query": query.append(kv)
                case "header":
                    // The specification says these three are not described as parameters; they come from elsewhere.
                    if ["accept", "content-type", "authorization"].contains(n.lowercased()) { continue }
                    headers.append(kv)
                case "cookie": cookies.append("\(kv.name)=\(value)"); cookiesRequired = cookiesRequired || required
                case "formData": formParams.append(p)
                case "body": bodyParam = p
                default: break
                }
            }
            if !cookies.isEmpty { headers.append(KV(name: "Cookie", value: cookies.joined(separator: "; "), disabled: cookiesRequired ? nil : true)) }
            // Body
            if !swagger2, let rb = doc.resolve(op["requestBody"]), let content = rb["content"], case .object(let media) = content, !media.isEmpty {
                let mime = mediaPick(media.map(\.key)) ?? media[0].key
                let chosen = content[mime]
                r.body = body(mime: mime, media: chosen, schema: chosen?["schema"], required: [], &doc)
            } else if swagger2 {
                let consumes = op["consumes"]?.arrayValue.compactMap(\.string) ?? globalConsumes
                if let bp = bodyParam {
                    let mime = mediaPick(consumes) ?? "application/json"
                    r.body = body(mime: mime, media: .object(bp["x-example"].map { [KeyVal(key: "example", value: $0)] } ?? []), schema: bp["schema"], required: [], &doc)
                } else if !formParams.isEmpty {
                    let multipart = consumes.contains { $0.lowercased() == "multipart/form-data" } || formParams.contains { $0["type"]?.string == "file" }
                    let props = JSONValue.object(formParams.map { KeyVal(key: $0["name"]?.string ?? "", value: $0["type"]?.string == "file" ? .object([KeyVal(key: "type", value: .string("string")), KeyVal(key: "format", value: .string("binary"))]) : $0) })
                    let req = formParams.filter { $0["required"]?.bool == true }.compactMap { $0["name"]?.string }
                    let schema = JSONValue.object([KeyVal(key: "properties", value: props), KeyVal(key: "required", value: .array(req.map { .string($0) }))])
                    r.body = body(mime: multipart ? "multipart/form-data" : "application/x-www-form-urlencoded", media: nil, schema: schema, required: req, &doc)
                }
            }
            r.parameters = query.isEmpty ? nil : query
            r.headers = headers.isEmpty ? nil : headers
            // Security: the operation's own requirement, when it has one, else the collection's.
            if op["security"] != nil {
                let a = requirement(op["security"], schemes: schemes, &doc, unsupported: &rep.unsupportedAuth)
                r.authentication = (a == c.authentication && a != nil) ? .object([]) : (a ?? .object([]))
            } else {
                r.authentication = .object([])
            }
            rep.requests += 1
            let tag = op["tags"]?.arrayValue.first?.string ?? ""
            if tag.isEmpty { rootItems.append(.request(r)) } else {
                let i = folderIndex(tag)
                folders[i].children = (folders[i].children ?? []) + [.request(r)]
            }
        }
        // Folders first, in tag order; then the untagged requests. Folders without requests are left out.
        let used = folders.filter { !($0.children ?? []).isEmpty }
        var items: [Item] = []
        for (i, f) in used.enumerated() { var x = f; x.meta.sortKey = Num(Double(i - used.count - 1)); items.append(.folder(x)) }
        items += rootItems
        rep.folders = used.count
        c.collection = items
        env.data = data
        c.environments = env
        rep.skippedRefs += doc.missingRefs.count
        rep.collections = [c]
        return rep
    }
}
