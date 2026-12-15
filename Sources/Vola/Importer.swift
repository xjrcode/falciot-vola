import Foundation
import Yams

/// Imports from the installed Insomnia database (NeDB files), Insomnia v4 JSON exports, v5 YAML files, Postman v2
/// files (see `Postman`), RapidAPI documents (see `Paw`), OpenAPI 3 / Swagger 2 (`OpenAPI`), cURL commands (`Curl`),
/// HAR archives (`HAR`), WSDL 1.1 (`WSDL`) and Hoppscotch collections and environments (`Hoppscotch`). The format is
/// read from the content, never from the file name.
enum Importer {
    struct Report {
        var collections: [CollectionFile] = []
        var requests = 0
        var folders = 0
        var skippedKinds: [String: Int] = [:]
        var privateEnvironments = 0
        /// Auth types with no equivalent here (Postman, OpenAPI, cURL): the request inherits instead.
        var unsupportedAuth: [String: Int] = [:]
        /// RapidAPI dynamic values with no equivalent here (left empty).
        var unsupportedValues: [String: Int] = [:]
        /// Postman environment files: added to the selected collection.
        var environments: [SubEnvironment] = []
        /// References to other files or URLs (`$ref`, XML Schema / WSDL imports) or to places that do not exist:
        /// never fetched, never followed.
        var skippedRefs = 0
        /// Credentials of a HAR or cURL import moved to secret variables and the cookie list.
        var credentialsMoved = 0
        /// Credentials left out because they look like a template or a sealed value.
        var credentialsDropped = 0
        /// cURL options with no use here, by name.
        var ignoredOptions: [String: Int] = [:]
        /// Commands of a cURL text that are not `curl`: never run, not imported.
        var ignoredCommands = 0
        /// Shell expansions (`$(…)`, backticks, `$VAR`) in a cURL command: kept as plain text, never run.
        var shellExpansions = 0
        /// HAR entries left out (no URL, or past `ImportLimits.maxRequests`).
        var skippedEntries = 0
        /// Other notes for the banner, already in the person's language (Hoppscotch).
        var notes: [String] = []
        /// The text was an OpenAPI or Swagger document: what "Import from a URL" keeps up to date (SourceSync.swift).
        var openAPI = false
    }

    static var insomniaDataFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Insomnia", isDirectory: true)
    }

    /// NeDB: one JSON document per line, later lines replace earlier ones, `$$deleted` removes.
    static func readNeDB(_ url: URL) -> [JSONValue] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        var byID: [String: JSONValue] = [:]
        var order: [String] = []
        for line in text.split(separator: "\n") where !line.isEmpty {
            guard let v = try? OrderedJSON.parse(String(line)), let id = v["_id"]?.string else { continue }
            if v["$$deleted"]?.bool == true { byID[id] = nil; continue }
            if byID[id] == nil { order.append(id) }
            byID[id] = v
        }
        return order.compactMap { byID[$0] }
    }

    static func fromInstalledInsomnia() throws -> Report {
        let dir = insomniaDataFolder
        guard FileManager.default.fileExists(atPath: dir.path) else {
            throw RenderError(message: String(format: L("No se encontraron datos de Insomnia en %@"), dir.path))
        }
        var docs: [JSONValue] = []
        for kind in ["Workspace", "RequestGroup", "Request", "Environment", "CookieJar", "ApiSpec", "GrpcRequest", "WebSocketRequest", "SocketIORequest", "McpRequest", "Project"] {
            docs += readNeDB(dir.appendingPathComponent("insomnia.\(kind).db"))
        }
        return convert(docs)
    }

    /// The address typed in "Import from a URL": http or https with a host; without a scheme, https.
    static func documentURL(_ typed: String) -> URL? {
        var s = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, !s.contains(" ") else { return nil }
        if !s.contains("://") { s = "https://" + s }
        guard let u = URL(string: s), let scheme = u.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = u.host, !host.isEmpty else { return nil }
        return u
    }

    /// Downloads the document at `url` (one GET, no cookies or stored credentials, 30 s) and returns its text.
    static func download(_ url: URL) async throws -> String {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        var request = URLRequest(url: url)
        request.setValue("application/json, application/yaml, text/yaml, */*;q=0.5", forHTTPHeaderField: "Accept")
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw RenderError(message: String(format: L("El servidor respondió %d."), http.statusCode))
        }
        if data.count > ImportLimits.maxFileSize { throw ImportLimits.tooLarge() }
        guard let text = String(data: data, encoding: .utf8) else { throw RenderError(message: L("La respuesta no es texto UTF-8.")) }
        return text
    }

    /// Reads only the picked file, and only up to `ImportLimits.maxFileSize`.
    static func fromFile(_ url: URL) throws -> Report {
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > ImportLimits.maxFileSize { throw ImportLimits.tooLarge() }
        let data = try Data(contentsOf: url)
        if data.count > ImportLimits.maxFileSize { throw ImportLimits.tooLarge() }
        let name = url.deletingPathExtension().lastPathComponent
        return try fromData(data, name: name)
    }

    /// A file's bytes: a .zip is Hoppscotch's export of its workspaces, a binary store a RapidAPI document, the rest text.
    static func fromData(_ data: Data, name: String?) throws -> Report {
        if data.count > ImportLimits.maxFileSize { throw ImportLimits.tooLarge() }
        if ZipReader.isZip(data) { return try Hoppscotch.importArchive(data) }
        if Paw.isPaw(data) { return try Paw.importDocument(data, name: name ?? "") }
        guard let text = String(data: data, encoding: .utf8) else { throw RenderError(message: L("El archivo no es texto UTF-8 ni un documento de RapidAPI.")) }
        return try fromText(text, name: name)
    }

    /// Text from a file or pasted in the import sheet; `name` (the file's name) names collections that carry none.
    /// `documentURL`: the address the text was downloaded from (an OpenAPI document's servers are relative to it).
    static func fromText(_ text: String, name: String?, documentURL: URL? = nil) throws -> Report {
        if text.utf8.count > ImportLimits.maxFileSize { throw ImportLimits.tooLarge() }
        let trimmed = text.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}")))
        if trimmed.hasPrefix("{") {
            try ImportLimits.checkJSONDepth(trimmed)
            let json = try OrderedJSON.parse(trimmed)
            if Postman.isCollection(json) { return Postman.importCollection(json) }
            if Postman.isEnvironment(json) {
                var rep = Report(); rep.environments = [Postman.importEnvironment(json)]
                return rep
            }
            if case .array(let resources)? = json["resources"] {
                let typeMap = ["workspace": "Workspace", "request_group": "RequestGroup", "request": "Request", "environment": "Environment",
                               "cookie_jar": "CookieJar", "api_spec": "ApiSpec", "grpc_request": "GrpcRequest", "websocket_request": "WebSocketRequest"]
                let docs: [JSONValue] = resources.map { r in
                    var d = r
                    if let t = r["_type"]?.string { d["type"] = .string(typeMap[t] ?? t) }
                    return d
                }
                return convert(docs)
            }
            if OpenAPI.isDocument(json) { return OpenAPI.importDocument(json, documentURL: documentURL) }
            if HAR.isArchive(json) { return HAR.importArchive(json, name: name) }
            if Hoppscotch.isExport(json) { return try Hoppscotch.importJSON(json) }
            throw RenderError(message: L("El JSON no es una exportación de Insomnia o Hoppscotch, una colección o entorno de Postman, una especificación OpenAPI o Swagger ni un archivo HAR."))
        }
        if trimmed.hasPrefix("[") {
            // A JSON list: only Hoppscotch writes one (its collections or its environments).
            try ImportLimits.checkJSONDepth(trimmed)
            let json = try OrderedJSON.parse(trimmed)
            if Hoppscotch.isExport(json) { return try Hoppscotch.importJSON(json) }
            throw RenderError(message: L("El JSON no es una exportación de Hoppscotch (colecciones o entornos)."))
        }
        if trimmed.hasPrefix("<") { return try WSDL.importDocument(trimmed, name: name) }
        if Curl.looksLikeCurl(trimmed) { return try Curl.importText(trimmed, name: name) }
        let t = YAMLIO.peekType(text) ?? ""
        if t == CollectionFile.fileType || InsomniaFormat.fileTypes.contains(t) {
            let c = try YAMLIO.decode(text)
            var rep = Report(); rep.collections = [c]
            rep.requests = (c.collection ?? []).allRequests.count
            return rep
        }
        if OpenAPI.looksLikeYAML(text) {
            let json = try ImportLimits.yamlValue(text)
            if OpenAPI.isDocument(json) { return OpenAPI.importDocument(json, documentURL: documentURL) }
        }
        throw RenderError(message: L("Formato no reconocido. Se aceptan exportaciones de Insomnia (JSON v4 o YAML v5), colecciones de Postman v2, colecciones y entornos de Hoppscotch, documentos de RapidAPI (.paw), especificaciones OpenAPI 3 y Swagger 2 (JSON o YAML), comandos cURL, archivos HAR y WSDL 1.1."))
    }

    // MARK: conversion

    private static func number(_ v: JSONValue?) -> Double? {
        switch v { case .int(let i)?: return Double(i); case .double(let x)?: return x; default: return nil }
    }

    private static func meta(_ d: JSONValue) -> Meta {
        let desc = d["description"]?.string
        return Meta(id: d["_id"]?.string ?? newID("x"), description: (desc?.isEmpty ?? true) ? nil : desc, sortKey: number(d["metaSortKey"]).map { Num($0) })
    }

    private static func kvs(_ v: JSONValue?) -> [KV]? {
        guard case .array(let a)? = v else { return nil }
        let out: [KV] = a.compactMap { x in
            var kv = KV(name: x["name"]?.string ?? "", value: x["value"]?.string ?? "", disabled: x["disabled"]?.bool)
            if let d = x["description"]?.string, !d.isEmpty { kv.description = d }
            kv.type = x["type"]?.string
            kv.fileName = x["fileName"]?.string
            return (kv.name.isEmpty && kv.value.isEmpty && kv.fileName == nil) ? nil : kv
        }
        return out.isEmpty ? nil : out
    }

    private static func scripts(_ d: JSONValue) -> Scripts? {
        let pre = d["preRequestScript"]?.string ?? "", post = d["afterResponseScript"]?.string ?? ""
        if pre.isEmpty && post.isEmpty { return nil }
        return Scripts(preRequest: pre.isEmpty ? nil : pre, afterResponse: post.isEmpty ? nil : post)
    }

    private static func auth(_ v: JSONValue?) -> JSONValue? {
        guard let v = v, !v.isEmptyObject, case .object = v else { return nil }
        return v
    }

    private static func request(_ d: JSONValue) -> Request {
        var r = Request()
        r.url = d["url"]?.string ?? ""
        r.name = d["name"]?.string ?? L("Petición")
        r.meta = meta(d)
        r.method = d["method"]?.string ?? "GET"
        if let b = d["body"], !b.isEmptyObject {
            r.body = RequestBody(mimeType: b["mimeType"]?.string, text: b["text"]?.string, fileName: b["fileName"]?.string, params: kvs(b["params"]))
        }
        r.parameters = kvs(d["parameters"])
        r.headers = kvs(d["headers"])
        r.authentication = auth(d["authentication"]) ?? .object([])
        r.scripts = scripts(d)
        var s = RequestSettings()
        s.renderRequestBody = !(d["settingDisableRenderRequestBody"]?.bool ?? false)
        s.encodeUrl = d["settingEncodeUrl"]?.bool ?? true
        s.followRedirects = d["settingFollowRedirects"]?.string ?? "global"
        s.cookies = CookieSettings(send: d["settingSendCookies"]?.bool ?? true, store: d["settingStoreCookies"]?.bool ?? true)
        r.settings = s
        r.pathParameters = kvs(d["pathParameters"])
        return r
    }

    private static func folder(_ d: JSONValue) -> Folder {
        var f = Folder()
        f.name = d["name"]?.string ?? L("Carpeta")
        f.meta = meta(d)
        f.scripts = scripts(d)
        f.authentication = auth(d["authentication"])
        f.headers = kvs(d["headers"])
        if let e = d["environment"], !e.isEmptyObject { f.environment = e }
        f.children = []
        return f
    }

    /// Other request kinds are kept in the file (v5 shape) so Insomnia can still open them.
    private static func otherItem(_ d: JSONValue) -> JSONValue {
        var o = JSONValue.object([])
        o["url"] = d["url"] ?? .string("")
        o["name"] = d["name"] ?? .string("")
        var m = JSONValue.object([])
        m["id"] = d["_id"]
        if let c = d["created"] { m["created"] = c }
        if let c = d["modified"] { m["modified"] = c }
        if let c = d["metaSortKey"] { m["sortKey"] = c }
        o["meta"] = m
        for k in ["protoMethodName", "metadata", "body", "reflectionApi", "protoFileId", "headers", "parameters", "authentication", "eventListeners"] {
            if let v = d[k] { o[k] = v }
        }
        return o
    }

    static func convert(_ docs: [JSONValue]) -> Report {
        var rep = Report()
        var byParent: [String: [JSONValue]] = [:]
        for d in docs { byParent[d["parentId"]?.string ?? "", default: []].append(d) }

        func children(of id: String) -> [Item] {
            var items: [Item] = []
            for d in byParent[id] ?? [] {
                switch d["type"]?.string ?? "" {
                case "RequestGroup":
                    var f = folder(d)
                    f.children = children(of: f.meta.id)
                    rep.folders += 1
                    items.append(.folder(f))
                case "Request":
                    rep.requests += 1
                    items.append(.request(request(d)))
                case "GrpcRequest", "WebSocketRequest", "SocketIORequest":
                    rep.skippedKinds[d["type"]!.string!, default: 0] += 1
                    items.append(.other(otherItem(d)))
                default: break
                }
            }
            return items.sorted { $0.sortKey < $1.sortKey }
        }

        let workspaces = docs.filter { $0["type"]?.string == "Workspace" }
        for w in workspaces {
            let scope = w["scope"]?.string ?? "collection"
            guard scope == "collection" || scope == "design" else {
                rep.skippedKinds["Workspace (\(scope))", default: 0] += 1
                continue
            }
            let wid = w["_id"]?.string ?? newID("wrk")
            var c = CollectionFile()
            c.name = w["name"]?.string ?? L("Colección")
            c.meta = meta(w)
            c.collection = children(of: wid)
            c.headers = kvs(w["headers"])
            c.authentication = auth(w["authentication"])
            if let s = scripts(w) { c.scripts = s }

            // Environments: base (parent = workspace) and its sub-environments
            let envs = byParent[wid]?.filter { $0["type"]?.string == "Environment" } ?? []
            if let base = envs.sorted(by: { (number($0["created"]) ?? 0) < (number($1["created"]) ?? 0) }).first {
                var e = Environments()
                e.data = base["data"] ?? .object([])
                let subs = (byParent[base["_id"]?.string ?? ""] ?? []).filter { $0["type"]?.string == "Environment" }
                    .sorted { (meta($0).sortKey?.value ?? 0) < (meta($1).sortKey?.value ?? 0) }
                e.subEnvironments = subs.map { s in
                    if s["isPrivate"]?.bool == true { rep.privateEnvironments += 1 }
                    return SubEnvironment(name: s["name"]?.string ?? L("Entorno"), meta: meta(s), data: s["data"] ?? .object([]), color: s["color"]?.string)
                }
                if e.subEnvironments?.isEmpty ?? true { e.subEnvironments = nil }
                c.environments = e
            }
            if let jar = byParent[wid]?.first(where: { $0["type"]?.string == "CookieJar" }), case .array(let arr)? = jar["cookies"] {
                c.cookieJar = CookieJar(cookies: arr.compactMap { v -> Cookie? in
                    guard let d = try? JSONSerialization.data(withJSONObject: v.foundation),
                          let ck = try? JSONDecoder().decode(Cookie.self, from: d) else { return nil }
                    return ck
                })
            }
            // A design document's API spec has no place in a Vola collection; its requests are imported.
            if scope == "design" { rep.skippedKinds["ApiSpec", default: 0] += (byParent[wid]?.contains { $0["type"]?.string == "ApiSpec" } ?? false) ? 1 : 0 }
            rep.collections.append(c)
        }
        return rep
    }
}

// MARK: - Export to Insomnia

/// Writes a collection as an Insomnia v5 file. Vola's own format leaves out what it does not use, so the
/// export puts it back in the shape Insomnia writes: creation and modification times, private flags, the cookie
/// jar with its name and ids, the base environment's name, and the request settings spelled out.
enum InsomniaFormat {
    static let collectionType = "collection.insomnia.rest/5.0"
    /// File types of Insomnia documents Vola reads.
    static let fileTypes: Set<String> = [collectionType, "spec.insomnia.rest/5.0"]

    static func yaml(_ c: CollectionFile) throws -> String {
        let enc = YAMLEncoder()
        enc.options.allowUnicode = true
        enc.options.width = -1
        return try enc.encode(document(c))
    }

    static func document(_ c: CollectionFile) -> JSONValue {
        let now = JSONValue.int(Int(Date().timeIntervalSince1970 * 1000))
        let wid = c.id

        func meta(_ m: Meta?, prefix: String, isPrivate: Bool, fallbackID: String? = nil) -> JSONValue {
            var o = JSONValue.object([])
            o["id"] = .string(m?.id ?? fallbackID ?? newID(prefix))
            o["created"] = now
            o["modified"] = now
            if isPrivate { o["isPrivate"] = .bool(false) }
            if let d = m?.description, !d.isEmpty { o["description"] = .string(d) }
            if let k = m?.sortKey { o["sortKey"] = k.value.rounded() == k.value ? .int(Int(k.value)) : .double(k.value) }
            return o
        }

        /// The encoded item with its `meta` completed, and for requests the settings Insomnia expects.
        func item(_ it: Item) -> JSONValue {
            switch it {
            case .other(let v): return v
            case .request(let r):
                var o = encoded(r)
                o["meta"] = meta(r.meta, prefix: "req", isPrivate: true)
                let st = r.settings ?? RequestSettings()
                var s = JSONValue.object([])
                s["renderRequestBody"] = .bool(st.renderRequestBody)
                s["encodeUrl"] = .bool(st.encodeUrl)
                s["followRedirects"] = .string(st.followRedirects)
                var ck = JSONValue.object([]); ck["send"] = .bool(st.cookies.send); ck["store"] = .bool(st.cookies.store)
                s["cookies"] = ck
                s["rebuildPath"] = .bool(true)
                o["settings"] = s
                return o
            case .folder(let f):
                var shell = f; shell.children = nil
                var o = encoded(shell)
                o["meta"] = meta(f.meta, prefix: "fld", isPrivate: false)
                o["children"] = .array((f.children ?? []).map(item))
                return o
            }
        }

        var doc = JSONValue.object([])
        doc["type"] = .string(collectionType)
        doc["schema_version"] = .string("5.1")
        doc["name"] = .string(c.displayName)
        // The collection's group is not written: Insomnia has no groups of collections.
        doc["meta"] = meta(c.meta, prefix: "wrk", isPrivate: false)
        doc["collection"] = .array((c.collection ?? []).map(item))
        if let h = c.headers { doc["headers"] = encoded(h) }
        if let s = c.scripts { doc["scripts"] = encoded(s) }
        if let a = c.authentication { doc["authentication"] = a }

        var jar = JSONValue.object([])
        jar["name"] = .string("Default Jar")
        jar["meta"] = meta(nil, prefix: "jar", isPrivate: false, fallbackID: "jar_" + stableSuffix(wid))
        jar["cookies"] = .array((c.cookieJar?.cookies ?? []).map { ck in
            var o = encoded(ck)
            o["id"] = .string(UUID().uuidString.lowercased())
            return o
        })
        doc["cookieJar"] = jar

        let e = c.environments ?? Environments()
        var env = JSONValue.object([])
        env["name"] = .string("Base Environment")
        env["meta"] = meta(nil, prefix: "env", isPrivate: true, fallbackID: "env_" + stableSuffix(wid))
        env["data"] = e.data ?? .object([])
        if let k = e.confidentialKeys { env["confidentialKeys"] = encoded(k) }
        if let subs = e.subEnvironments, !subs.isEmpty {
            env["subEnvironments"] = .array(subs.map { s in
                var o = JSONValue.object([])
                o["name"] = .string(s.name)
                o["meta"] = meta(s.meta, prefix: "env", isPrivate: true)
                o["data"] = s.data ?? .object([])
                if let col = s.color { o["color"] = .string(col) }
                if let k = s.confidentialKeys { o["confidentialKeys"] = encoded(k) }
                return o
            })
        }
        doc["environments"] = env
        return doc
    }

    /// The id's own suffix, so the jar and the base environment keep the same id from one export to the next.
    private static func stableSuffix(_ id: String) -> String {
        String(id.split(separator: "_").last ?? Substring(id))
    }

    /// Any of the model's values as a JSON tree, keys in the order the model writes them.
    private static func encoded<T: Encodable>(_ v: T) -> JSONValue {
        guard let text = try? YAMLEncoder().encode(v), let j = try? YAMLDecoder().decode(JSONValue.self, from: text) else { return .null }
        return j
    }
}
