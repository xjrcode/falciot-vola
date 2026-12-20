import FalciotBusinessCentral
import Foundation
import Network

/// Local MCP server: lets an AI client (Claude Code, Claude Desktop…) use Vola the way the user does — read the
/// collections, send requests, read responses, create and edit requests.
///
/// Transport: MCP "Streamable HTTP" answered with plain JSON (no SSE stream, no sessions), which the specification
/// allows. Listens on 127.0.0.1 only; every call needs the bearer token shown in Settings; requests carrying a
/// foreign `Origin` or `Host` are refused (a web page cannot reach it through the browser or DNS rebinding).
/// Off by default.
@MainActor
@Observable
final class MCPServer {
    enum State: Equatable { case stopped, running(Int), failed(String) }
    private(set) var state: State = .stopped
    /// Last tool call, shown in Settings so the user can see what the client is doing.
    private(set) var lastActivity: String?

    @ObservationIgnored weak var model: AppModel?
    @ObservationIgnored private var listener: NWListener?
    @ObservationIgnored private var token = ""
    @ObservationIgnored private var port = 0
    private let queue = DispatchQueue(label: "vola.mcp")

    static func newToken() -> String { (0..<32).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined() }

    @ObservationIgnored private var applied: (Bool, Int, String)?
    @ObservationIgnored private var generation = 0

    func apply(enabled: Bool, port: Int, token: String) {
        // Nothing changed (a settings field re-committing its value): keep the running listener.
        if let a = applied, a == (enabled, port, token), !enabled || listener != nil { return }
        applied = (enabled, port, token)
        generation += 1
        let wasListening = listener != nil
        listener?.cancel(); listener = nil
        state = .stopped
        guard enabled else { return }
        guard (1024...65535).contains(port), let nwPort = NWEndpoint.Port(rawValue: UInt16(port)), !token.isEmpty else {
            state = .failed(L("Puerto no válido (1024–65535).")); return
        }
        self.token = token; self.port = port
        // A cancelled listener gives its port back a moment later: starting at once on the same port fails with
        // "address already in use".
        let gen = generation
        if wasListening { DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.listen(nwPort, attempt: 0, generation: gen) } }
        else { listen(nwPort, attempt: 0, generation: gen) }
    }

    private func listen(_ nwPort: NWEndpoint.Port, attempt: Int, generation gen: Int) {
        guard gen == generation else { return }
        let port = Int(nwPort.rawValue)
        let retry: @MainActor @Sendable (String) -> Void = { [weak self] message in
            guard let self, gen == self.generation else { return }
            self.listener?.cancel(); self.listener = nil
            // The port can still be held by an instance that is quitting (relaunch): try a few more times.
            if attempt < 6 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in self?.listen(nwPort, attempt: attempt + 1, generation: gen) } }
            else { self.state = .failed(message) }
        }
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: nwPort)   // never reachable from the network
        do {
            let l = try NWListener(using: params)
            l.stateUpdateHandler = { [weak self] s in
                Task { @MainActor in
                    guard let self, self.listener === l else { return }
                    switch s {
                    case .ready: self.state = .running(port)
                    case .failed(let e), .waiting(let e): retry(e.localizedDescription)
                    default: break
                    }
                }
            }
            let handler: @Sendable (HTTPRequest) async -> HTTPReply = { [weak self] req in await self?.handle(req) ?? HTTPReply(status: 503) }
            l.newConnectionHandler = { [queue] c in MCPConnection(c, queue: queue, handler: handler).start() }
            l.start(queue: queue)
            listener = l
        } catch { retry(error.localizedDescription) }
    }

    // MARK: HTTP

    private func handle(_ r: HTTPRequest) async -> HTTPReply {
        guard r.path.split(separator: "?").first.map(String.init) == "/mcp" else { return HTTPReply(status: 404) }
        let local = ["127.0.0.1:\(port)", "localhost:\(port)"]
        guard local.contains((r.headers["host"] ?? "").lowercased()) else { return HTTPReply(status: 403) }
        if let o = r.headers["origin"], !local.contains(where: { o.lowercased() == "http://" + $0 }) { return HTTPReply(status: 403) }
        guard Self.sameBytes(r.headers["authorization"] ?? "", "Bearer " + token) else {
            return HTTPReply(status: 401, headers: ["WWW-Authenticate": "Bearer"])
        }
        guard r.method == "POST" else { return HTTPReply(status: 405, headers: ["Allow": "POST"]) }
        guard let json = try? JSONSerialization.jsonObject(with: r.body) else {
            return .json(Self.rpcError(NSNull(), -32700, "Parse error"), status: 400)
        }
        if let batch = json as? [[String: Any]] {
            var out: [[String: Any]] = []
            for m in batch { if let a = await rpc(m) { out.append(a) } }
            return out.isEmpty ? HTTPReply(status: 202) : .json(out)
        }
        guard let msg = json as? [String: Any] else { return .json(Self.rpcError(NSNull(), -32600, "Invalid Request"), status: 400) }
        guard let answer = await rpc(msg) else { return HTTPReply(status: 202) }
        return .json(answer)
    }

    /// Length-independent comparison of the presented credential.
    private static func sameBytes(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        var diff = UInt8(x.count == y.count ? 0 : 1)
        for i in 0..<max(x.count, y.count) { diff |= (i < x.count ? x[i] : 0) ^ (i < y.count ? y[i] : 0) }
        return diff == 0
    }

    // MARK: JSON-RPC

    private static let protocolVersions = ["2025-06-18", "2025-03-26", "2024-11-05"]

    private static func rpcError(_ id: Any, _ code: Int, _ message: String) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]]
    }

    /// Returns nil for notifications (no `id`): they get no JSON-RPC answer.
    private func rpc(_ m: [String: Any]) async -> [String: Any]? {
        guard let id = m["id"], !(id is NSNull) else { return nil }
        guard let method = m["method"] as? String else { return Self.rpcError(id, -32600, "Invalid Request") }
        let params = m["params"] as? [String: Any] ?? [:]
        func ok(_ result: Any) -> [String: Any] { ["jsonrpc": "2.0", "id": id, "result": result] }
        switch method {
        case "initialize":
            let asked = params["protocolVersion"] as? String ?? ""
            return ok([
                "protocolVersion": Self.protocolVersions.contains(asked) ? asked : Self.protocolVersions[0],
                "capabilities": ["tools": [String: Any]()],
                "serverInfo": ["name": "vola", "title": "Vola", "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"],
                "instructions": "Vola is the user's API client. Find requests with list_requests, inspect one with get_request, run it with send_request (templates, environment variables and authentication are resolved by the app; secrets are never returned). Use quick_request for a one-off call that belongs to no collection. Changes made with create_request / update_request are saved to the user's collection files."
            ])
        case "ping": return ok([String: Any]())
        case "tools/list": return ok(["tools": MCPTools.definitions])
        case "tools/call":
            guard let name = params["name"] as? String else { return Self.rpcError(id, -32602, "Missing tool name") }
            guard MCPTools.names.contains(name) else { return Self.rpcError(id, -32602, "Unknown tool: \(name)") }
            guard let model else { return Self.rpcError(id, -32603, "Vola is not ready") }
            lastActivity = "\(Date().formatted(date: .omitted, time: .standard))  \(name)"
            do {
                let value = try await MCPTools(model: model).call(name, params["arguments"] as? [String: Any] ?? [:])
                return ok(["content": [["type": "text", "text": Self.text(value)]], "isError": false])
            } catch {
                return ok(["content": [["type": "text", "text": (error as? MCPToolError)?.message ?? error.localizedDescription]], "isError": true])
            }
        default: return Self.rpcError(id, -32601, "Method not found: \(method)")
        }
    }

    private static func text(_ value: Any) -> String {
        guard JSONSerialization.isValidJSONObject(value),
              let d = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return "\(value)" }
        return String(decoding: d, as: UTF8.self)
    }
}

struct MCPToolError: Error { let message: String }

// MARK: - Tools

@MainActor
struct MCPTools {
    let model: AppModel

    private static func tool(_ name: String, _ description: String, _ props: [String: Any] = [:], required: [String] = []) -> [String: Any] {
        ["name": name, "description": description,
         "inputSchema": ["type": "object", "properties": props, "required": required, "additionalProperties": false] as [String: Any]]
    }
    private static func str(_ d: String) -> [String: Any] { ["type": "string", "description": d] }
    private static func int(_ d: String) -> [String: Any] { ["type": "integer", "description": d] }
    private static let pairs: [String: Any] = [
        "type": "array", "description": "Name/value pairs. Values may use Vola templates such as {{ _.variable }}.",
        "items": ["type": "object", "required": ["name", "value"],
                  "properties": ["name": ["type": "string"], "value": ["type": "string"], "enabled": ["type": "boolean"]]] as [String: Any]]
    private static let requestFields: [String: Any] = [
        "name": str("Request name."), "method": str("HTTP method."), "url": str("URL; may contain templates such as {{ _.base_url }}."),
        "headers": pairs, "parameters": pairs,
        "body_text": str("Raw request body."), "body_mime_type": str("Body content type, e.g. application/json. Empty string removes the body.")]

    static let definitions: [[String: Any]] = [
        tool("list_collections", "List the collections open in Vola, with their environments and the active one."),
        tool("list_requests", "List requests and folders. Filter by collection, folder or a text query (matches name, URL and folder path). Returns id, name, method, URL and folder path. A GraphQL request has graphql: true and its operation (query, mutation, subscription, or null when it cannot be told); inside a GraphQL module (a folder with module: graphql and the endpoint url) it also has module_id and module, and its URL is the module's.",
             ["collection_id": str("Only this collection."), "folder_id": str("Only items inside this folder."),
              "query": str("Case-insensitive text to find in the name, URL or path."), "limit": int("Maximum results (default 200).")]),
        tool("get_request", "Full definition of one request: URL, query parameters, headers, body, authentication type and notes. Secret values are shown as (hidden); template tags such as {{ _.token }} are shown as written.",
             ["request_id": str("Request id from list_requests.")], required: ["request_id"]),
        tool("list_environments", "Environments of a collection and their variables. Values of secret-looking or confidential variables are hidden.",
             ["collection_id": str("Collection id.")], required: ["collection_id"]),
        tool("set_active_environment", "Choose the environment used when sending requests of a collection. The change is visible in the app.",
             ["collection_id": str("Collection id."), "environment": str("Environment name or id; empty string for the base environment only.")],
             required: ["collection_id", "environment"]),
        tool("send_request", "Send a saved request exactly as the app would (templates, environment, inherited headers, authentication, cookies) and return the response. The response also appears in the app.",
             ["request_id": str("Request id."), "max_body_chars": int("Maximum body characters to return (default 20000). Use get_response to read the rest.")],
             required: ["request_id"]),
        tool("get_response", "Read the latest response of a request without sending it again; page through a long body with offset.",
             ["request_id": str("Request id."), "offset": int("First body character to return (default 0)."),
              "max_body_chars": int("Maximum body characters (default 20000)."), "include_timeline": ["type": "boolean", "description": "Include the network timeline."]],
             required: ["request_id"]),
        tool("quick_request", "Send a one-off request that belongs to no collection. It opens as a Quick Request tab in the app and returns the response.",
             requestFields.filter { $0.key != "name" }.merging(["max_body_chars": int("Maximum body characters to return (default 20000).")]) { a, _ in a },
             required: ["url"]),
        tool("create_request", "Create a request in a collection (optionally inside a folder). Saved to the collection file. Inside a GraphQL module the request is one of its operations: a POST with a GraphQL body (body_text {\"query\": ..., \"variables\": {...}}) sent to the module's URL, so leave url, method and body_mime_type out. A GraphQL request (POST, body_mime_type application/graphql) created elsewhere is put into a GraphQL module for its URL.",
             requestFields.merging(["collection_id": str("Collection id."), "folder_id": str("Parent folder id; omit for the collection root.")]) { a, _ in a },
             required: ["collection_id", "name"]),
        tool("update_request", "Change fields of an existing request; fields left out stay as they are. headers and parameters replace the whole list. A value sent as (hidden), as get_request showed it, keeps the stored value. The URL, method and body type of an operation of a GraphQL module are the module's and cannot be changed here.",
             requestFields.merging(["request_id": str("Request id.")]) { a, _ in a }, required: ["request_id"]),
    ]
    static let names = Set(definitions.compactMap { $0["name"] as? String })

    func call(_ name: String, _ a: [String: Any]) async throws -> Any {
        switch name {
        case "list_collections": return listCollections()
        case "list_requests": return listRequests(a)
        case "get_request": return try getRequest(try string(a, "request_id"))
        case "list_environments": return try listEnvironments(try doc(try string(a, "collection_id")))
        case "set_active_environment": return try setEnvironment(try doc(try string(a, "collection_id")), a["environment"] as? String ?? "")
        case "send_request":
            let id = try string(a, "request_id")
            guard model.request(id) != nil else { throw MCPToolError(message: "No request with id \(id)") }
            return response(await model.sendAndWait(id), offset: 0, max: limit(a), timeline: false)
        case "get_response":
            let id = try string(a, "request_id")
            guard let r = model.history(id).first else { throw MCPToolError(message: "This request has no stored response; use send_request.") }
            return response(r, offset: max(0, a["offset"] as? Int ?? 0), max: limit(a), timeline: a["include_timeline"] as? Bool ?? false)
        case "quick_request":
            var r = Request(); r.authentication = .object([])
            try apply(a, to: &r)
            guard case .quick(let draft) = model.newQuick(from: r) else { throw MCPToolError(message: "Could not open a quick request") }
            let id = AppModel.quickRequestID(draft)
            var out = response(await model.sendAndWait(id), offset: 0, max: limit(a), timeline: false)
            out["request_id"] = id
            return out
        case "create_request":
            try writable()
            let d = try doc(try string(a, "collection_id"))
            var r = Request(); r.authentication = .object([])
            let parent = a["folder_id"] as? String
            if let p = parent, model.folder(p) == nil { throw MCPToolError(message: "No folder with id \(p)") }
            if let m = Modules.context(of: parent, in: d.file.collection ?? []) {
                // An operation of a GraphQL module: the module's URL, a POST with a GraphQL body.
                let url = m.module?.url ?? ""
                if let v = a["method"] as? String, !v.isEmpty, v.uppercased() != "POST" { throw MCPToolError(message: "A request in a GraphQL module is a GraphQL operation (POST); leave method out") }
                if let v = a["body_mime_type"] as? String, v != GraphQL.mime { throw MCPToolError(message: "A request in a GraphQL module is a GraphQL operation; leave body_mime_type out") }
                if let v = a["url"] as? String, !v.isEmpty, v != url { throw MCPToolError(message: "A request in a GraphQL module is sent to the module's URL (\(url)); leave url out") }
                var b = a
                b["url"] = nil
                try apply(b, to: &r)
                AppModel.makeOperation(&r, url: url)
            } else {
                guard let url = a["url"] as? String, !url.isEmpty else { throw MCPToolError(message: "Missing argument: url") }
                _ = url
                try apply(a, to: &r)
            }
            guard model.insertRequest(r, in: d.id, parent: parent) else { throw MCPToolError(message: "Could not create the request") }
            return ["request_id": r.id, "collection": d.file.displayName]
        case "update_request":
            try writable()
            let id = try string(a, "request_id")
            guard var r = model.request(id) else { throw MCPToolError(message: "No request with id \(id)") }
            if let m = model.operationModule(id) {
                // An operation keeps the module's URL, POST and GraphQL body.
                if let v = a["method"] as? String, !v.isEmpty, v.uppercased() != "POST" { throw MCPToolError(message: "This request is an operation of the GraphQL module \"\(m.name)\" and is always a POST") }
                if let v = a["body_mime_type"] as? String, v != GraphQL.mime { throw MCPToolError(message: "This request is an operation of the GraphQL module \"\(m.name)\"; its body stays GraphQL") }
                if let v = a["url"] as? String, v != (m.module?.url ?? "") { throw MCPToolError(message: "This request is an operation of the GraphQL module \"\(m.name)\"; its URL is the module's (change it on the module)") }
            }
            try apply(a, to: &r)
            let updated = r
            model.updateRequest(id) { $0 = updated }
            // A request made GraphQL goes into a GraphQL module (GraphQLModules.swift).
            if GraphQL.isGraphQL(updated), model.operationModule(id) == nil, let d = model.doc(containing: id) { model.adoptLooseGraphQL(d.id) }
            return try getRequest(id)
        default: throw MCPToolError(message: "Unknown tool: \(name)")
        }
    }

    // MARK: arguments

    private func string(_ a: [String: Any], _ key: String) throws -> String {
        guard let s = a[key] as? String, !s.isEmpty else { throw MCPToolError(message: "Missing argument: \(key)") }
        return s
    }
    private func limit(_ a: [String: Any]) -> Int { min(max(a["max_body_chars"] as? Int ?? 20_000, 0), 2_000_000) }
    private func doc(_ id: String) throws -> CollectionDoc {
        guard let d = model.docs.first(where: { $0.id == id }) else { throw MCPToolError(message: "No collection with id \(id)") }
        return d
    }
    private func writable() throws { if model.readOnly { throw MCPToolError(message: "Vola is in read-only mode") } }

    private func kvs(_ v: Any?) throws -> [KV]? {
        guard let v else { return nil }
        guard let list = v as? [[String: Any]] else { throw MCPToolError(message: "headers / parameters must be a list of {name, value}") }
        return list.map { KV(name: $0["name"] as? String ?? "", value: $0["value"] as? String ?? "", disabled: ($0["enabled"] as? Bool) == false ? true : nil) }
    }

    /// `(hidden)` sent back for a value `get_request` hid keeps the stored value (headers, parameters, URL query,
    /// body fields): a client that edits what it read does not overwrite the secrets it was not shown.
    private func apply(_ a: [String: Any], to r: inout Request) throws {
        func unhide(_ new: [KV], _ old: [KV]?) -> [KV] {
            new.map { kv in
                guard kv.value == Self.hidden, let o = (old ?? []).first(where: { $0.name.lowercased() == kv.name.lowercased() }) else { return kv }
                var x = kv; x.value = o.value; return x
            }
        }
        if let v = a["name"] as? String { r.name = v }
        if let v = a["method"] as? String, !v.isEmpty { r.method = v.uppercased() }
        if let v = a["url"] as? String { r.url = Pairs.query.restored(v, from: r.url) }
        if let v = try kvs(a["headers"]) { r.headers = unhide(v, r.headers) }
        if let v = try kvs(a["parameters"]) { r.parameters = unhide(v, r.parameters) }
        let mime = a["body_mime_type"] as? String
        if mime == "" && a["body_text"] == nil { r.body = nil }
        else if mime != nil || a["body_text"] != nil {
            var b = r.body ?? RequestBody()
            if let m = mime { b.mimeType = m }
            if let t = a["body_text"] as? String {
                b.text = Self.unhidden(t, old: r.body?.text ?? "", mime: b.mimeType ?? "")
                if (b.mimeType ?? "").isEmpty { b.mimeType = "text/plain" }
            }
            r.body = b
        }
    }

    // MARK: reading

    private struct Row { let item: Item; let path: [String]; let folderIDs: [String] }

    private func rows(_ items: [Item], path: [String] = [], folders: [String] = []) -> [Row] {
        var out: [Row] = []
        for it in items {
            out.append(Row(item: it, path: path, folderIDs: folders))
            if case .folder(let f) = it { out += rows(f.children ?? [], path: path + [f.name], folders: folders + [f.id]) }
        }
        return out
    }

    private func listCollections() -> Any {
        model.docs.map { d -> [String: Any] in
            ["id": d.id, "name": d.file.displayName,
             "requests": rows(d.file.collection ?? []).filter { if case .request = $0.item { return true }; return false }.count,
             "environments": (d.file.environments?.subEnvironments ?? []).map { $0.name },
             "active_environment": model.activeSubEnvironment(for: d)?.name ?? NSNull()]
        }
    }

    private func listRequests(_ a: [String: Any]) -> Any {
        let query = (a["query"] as? String ?? "").lowercased()
        let max = Swift.min(Swift.max(a["limit"] as? Int ?? 200, 1), 2000)
        var found: [[String: Any]] = []
        var total = 0
        for d in model.docs where (a["collection_id"] as? String).map({ $0 == d.id }) ?? true {
            for row in rows(d.file.collection ?? []) {
                if let fid = a["folder_id"] as? String, !row.folderIDs.contains(fid) { continue }
                var e: [String: Any] = ["collection_id": d.id, "collection": d.file.displayName, "path": row.path.joined(separator: " / ")]
                switch row.item {
                case .request(let r):
                    e["type"] = "request"; e["id"] = r.id; e["name"] = r.name; e["method"] = r.method; e["url"] = r.url
                    graphQLFields(r, in: d).forEach { e[$0.key] = $0.value }
                case .folder(let f):
                    e["type"] = "folder"; e["id"] = f.id; e["name"] = f.name
                    // A Business Central module's URL is its root (`bc_root`), the start of every request in it.
                    if let m = f.module { e["module"] = m.kind; e["url"] = f.isBusinessCentralModule ? BusinessCentral.root(m) : m.url }
                case .other: continue
                }
                if !query.isEmpty {
                    let hay = [e["name"], e["url"], e["path"]].compactMap { $0 as? String }.joined(separator: "\n").lowercased()
                    if !hay.contains(query) { continue }
                }
                total += 1
                if found.count < max { found.append(e) }
            }
        }
        return ["total": total, "returned": found.count, "items": found]
    }

    private func getRequest(_ id: String) throws -> Any {
        guard let r = model.request(id) else { throw MCPToolError(message: "No request with id \(id)") }
        var out: [String: Any] = ["id": r.id, "name": r.name, "method": r.method, "url": Self.redactedQuery(r.url, []),
                                  "parameters": Self.list(r.parameters, secretHeaders: true), "headers": Self.list(r.headers, secretHeaders: true)]
        if let d = model.doc(containing: id) {
            graphQLFields(r, in: d).forEach { out[$0.key] = $0.value }
            out["collection_id"] = d.id; out["collection"] = d.file.displayName
            out["path"] = ((d.file.collection ?? []).ancestors(of: id) ?? []).map { $0.name }.joined(separator: " / ")
            out["active_environment"] = model.activeSubEnvironment(for: d)?.name ?? NSNull()
        }
        if let b = r.body, !(b.mimeType ?? "").isEmpty || b.text != nil || b.params != nil {
            var body: [String: Any] = ["mime_type": b.mimeType ?? ""]
            if let t = b.text { body["text"] = Self.redactedBody(t, mime: b.mimeType ?? "") }
            if let p = b.params { body["params"] = Self.list(p, secretHeaders: true) }
            if let f = b.fileName { body["file"] = f }
            out["body"] = body
        }
        if let auth = r.authentication, !auth.objectPairs.isEmpty { out["authentication"] = Self.plain(auth, hideSecrets: true) }
        if let notes = r.meta.description, !notes.isEmpty { out["notes"] = notes }
        return out
    }

    /// A GraphQL request: `graphql`, its `operation`, and for an operation of a module the module's id and name. A
    /// request of a Business Central module: the module's id and name.
    private func graphQLFields(_ r: Request, in d: CollectionDoc) -> [String: Any] {
        let items = d.file.collection ?? []
        var out: [String: Any] = [:]
        if let m = BusinessCentral.module(holding: r.id, in: items) { out["module_id"] = m.id; out["module"] = m.name }
        guard GraphQL.isGraphQL(r) else { return out }
        out["graphql"] = true
        out["operation"] = GraphQL.operationKind(r)?.rawValue ?? NSNull()
        if let m = Modules.module(holding: r.id, in: items) { out["module_id"] = m.id; out["module"] = m.name }
        return out
    }

    private func listEnvironments(_ d: CollectionDoc) throws -> Any {
        let env = d.file.environments
        let active = model.activeSubEnvironment(for: d)
        return [
            "base": ["name": "Base Environment", "variables": Self.variables(env?.data, confidential: env?.confidentialKeys)],
            "active_environment": active?.name ?? NSNull(),
            "environments": (env?.subEnvironments ?? []).map { s -> [String: Any] in
                ["id": s.meta?.id ?? s.name, "name": s.name, "active": s.name == active?.name && s.meta?.id == active?.meta?.id,
                 "variables": Self.variables(s.data, confidential: s.confidentialKeys)]
            },
        ] as [String: Any]
    }

    private func setEnvironment(_ d: CollectionDoc, _ wanted: String) throws -> Any {
        if wanted.isEmpty { model.setActiveEnvironment(nil, for: d); return ["active_environment": NSNull()] }
        guard let s = d.file.environments?.subEnvironments?.first(where: { $0.meta?.id == wanted || $0.name == wanted }) else {
            throw MCPToolError(message: "No environment named \(wanted) in \(d.file.displayName)")
        }
        model.setActiveEnvironment(s.meta?.id ?? s.name, for: d)
        return ["active_environment": s.name]
    }

    private func response(_ stored: StoredResponse, offset: Int, max: Int, timeline: Bool) -> [String: Any] {
        let r = Self.redacted(stored, secretNames: apiKeyNames(stored.requestID))
        var out: [String: Any] = ["request_id": r.requestID, "method": r.method, "url": r.url, "status": r.statusCode,
                                  "status_text": r.statusMessage, "elapsed_ms": r.elapsedMs.rounded(), "size_bytes": r.bytesRead,
                                  "headers": r.headers.map { ["name": $0.name, "value": $0.value] }]
        if let e = r.error { out["error"] = e }
        if let e = r.environmentName { out["environment"] = e }
        let type = r.contentType.lowercased()
        if ["image/", "audio/", "video/", "application/pdf", "application/octet-stream", "application/zip"].contains(where: { type.hasPrefix($0) }) {
            out["body"] = NSNull(); out["body_note"] = "Binary content (\(type)); open it in Vola."
        } else {
            let text = r.bodyText
            let start = text.index(text.startIndex, offsetBy: offset, limitedBy: text.endIndex) ?? text.endIndex
            let end = text.index(start, offsetBy: max, limitedBy: text.endIndex) ?? text.endIndex
            out["body"] = String(text[start..<end])
            out["body_total_chars"] = text.count
            if start != text.startIndex || end != text.endIndex {
                out["body_range"] = ["offset": offset, "returned": text.distance(from: start, to: end)]
            }
        }
        if timeline { out["timeline"] = r.timeline }
        return out
    }

    // MARK: secrets

    /// The name an API Key authentication of this request sends its key under (lower-cased), when it is plain text.
    private func apiKeyNames(_ requestID: String) -> Set<String> {
        guard let b = model.builder(for: requestID),
              let auth = RequestBuilder.effectiveAuth(request: b.request, ancestors: b.ancestors, workspace: b.file.authentication),
              auth["type"]?.string == "apikey", let k = auth["key"]?.string, !k.isEmpty, !Self.isTemplateOnly(k) else { return [] }
        return [k.lowercased()]
    }

    /// Headers whose value is a credential wherever they appear (request or response side).
    static let credentialHeaders: Set<String> = ["authorization", "proxy-authorization", "cookie", "set-cookie", "set-cookie2"]

    static func hidesHeader(_ name: String, _ extra: Set<String>) -> Bool {
        let n = name.lowercased()
        return credentialHeaders.contains(n) || extra.contains(n) || looksSecret(n)
    }

    /// A response as MCP returns it: no credential leaves through it. Headers that carry one (`credentialHeaders`,
    /// the API Key header, any name that looks like a secret) show `(hidden)`, in the headers and in the timeline;
    /// query parameters with such a name show `(hidden)` in every URL; the request body the timeline quotes is left
    /// out (it is rendered: it may hold the value of a secret variable). The response body is returned as received.
    static func redacted(_ r: StoredResponse, secretNames: Set<String> = []) -> StoredResponse {
        var out = r
        out.url = redactedQuery(r.url, secretNames)
        out.headers = r.headers.map { hidesHeader($0.name, secretNames) ? HeaderPair(name: $0.name, value: hidden) : $0 }
        out.timeline = r.timeline.map { line in
            if line.hasPrefix("| ") { return "| (request body not shown)" }
            if line.hasPrefix("> ") || line.hasPrefix("< "), let c = line.firstIndex(of: ":") {
                let name = line[line.index(line.startIndex, offsetBy: 2)..<c].trimmingCharacters(in: .whitespaces)
                if !name.contains(" "), hidesHeader(name, secretNames) { return line[..<c] + ": " + hidden }
            }
            return redactedQuery(line, secretNames)
        }
        return out
    }

    /// `name=value` after `?` or `&` with a secret-looking name (or the API Key's) gets `(hidden)` as value.
    static func redactedQuery(_ text: String, _ secretNames: Set<String>) -> String {
        Pairs.query.redacted(text) { looksSecret($0) || secretNames.contains($0) }
    }

    /// A request body as `get_request` shows it: the value of a credential-looking field (`"password": "…"` in
    /// JSON or GraphQL variables, `client_secret=…` in a form body) is `(hidden)`; a template reference
    /// (`{{ _.password }}`) and everything else are shown as written, so a client can still read and edit the body.
    static func redactedBody(_ text: String, mime: String) -> String {
        var t = Pairs.json.redacted(text, looksSecret)
        if mime.lowercased().contains("x-www-form-urlencoded") { t = Pairs.form.redacted(t, looksSecret) }
        return t
    }

    /// What `update_request` stores when a client sends back what `get_request` showed: a `(hidden)` value is put
    /// back from the stored text (the same field, in the same order), so editing one field keeps the hidden ones.
    static func unhidden(_ new: String, old: String, mime: String) -> String {
        var t = Pairs.json.restored(new, from: old)
        if mime.lowercased().contains("x-www-form-urlencoded") { t = Pairs.form.restored(t, from: old) }
        return t
    }

    /// `name` / `value` pairs found by a pattern in a text: JSON members with a string value, form fields, query
    /// parameters. Names are compared lower-cased (form and query names percent-decoded).
    nonisolated struct Pairs {
        let rx: NSRegularExpression
        let name: Int, value: Int, decode: Bool
        static let json = Pairs(rx: try! NSRegularExpression(pattern: #""((?:[^"\\]|\\.)*)"(\s*:\s*)"((?:[^"\\]|\\.)*)""#), name: 1, value: 3, decode: false)
        static let form = Pairs(rx: try! NSRegularExpression(pattern: #"(^|&)([^=&#\s]+)=([^&#\s]*)"#), name: 2, value: 3, decode: true)
        static let query = Pairs(rx: try! NSRegularExpression(pattern: #"([?&])([^=&#\s]+)=([^&#\s]*)"#), name: 2, value: 3, decode: true)

        private func matches(_ t: String) -> [(name: String, value: NSRange)] {
            let ns = t as NSString
            return rx.matches(in: t, range: NSRange(location: 0, length: ns.length)).map { m in
                let raw = ns.substring(with: m.range(at: name))
                return ((decode ? raw.removingPercentEncoding ?? raw : raw).lowercased(), m.range(at: value))
            }
        }

        /// Values of names `secret` says yes to, not empty and not a template reference, become `(hidden)`.
        func redacted(_ t: String, _ secret: (String) -> Bool) -> String {
            let out = NSMutableString(string: t)
            for m in matches(t).reversed() {
                let v = out.substring(with: m.value)
                if secret(m.name), !v.isEmpty, !isTemplateOnly(v) { out.replaceCharacters(in: m.value, with: hidden) }
            }
            return out as String
        }

        /// Each `(hidden)` value takes the value the same name had in `old`, by order of appearance.
        func restored(_ t: String, from old: String) -> String {
            guard t.contains(hidden) else { return t }
            var before: [String: [String]] = [:]
            let oldNS = old as NSString
            for m in matches(old) { before[m.name, default: []].append(oldNS.substring(with: m.value)) }
            var seen: [String: Int] = [:]
            var edits: [(NSRange, String)] = []
            let ns = t as NSString
            for m in matches(t) {
                let k = seen[m.name, default: 0]; seen[m.name] = k + 1
                if ns.substring(with: m.value) == hidden, let list = before[m.name], k < list.count { edits.append((m.value, list[k])) }
            }
            let out = NSMutableString(string: t)
            for (r, v) in edits.reversed() { out.replaceCharacters(in: r, with: v) }
            return out as String
        }
    }

    /// Names that usually hold credentials. A value that is only a template reference is not a secret and is kept.
    /// Also used by the HAR and cURL imports (`CredentialSink`), so it reads no state of the main actor.
    nonisolated static func looksSecret(_ key: String) -> Bool {
        let k = key.lowercased().replacingOccurrences(of: "_", with: "").replacingOccurrences(of: "-", with: "")
        // "accessTokenUrl", "tokenPrefix", "apiKeyName"… describe a credential, they are not one.
        if ["url", "uri", "endpoint", "type", "prefix", "name", "header", "method"].contains(where: { k.hasSuffix($0) }) { return false }
        return ["password", "passwd", "secret", "token", "apikey", "privatekey", "credential", "authorization", "signature", "cookie"].contains { k.contains($0) }
            || k == "key" || k.hasSuffix("key") || k == "pwd" || k == "pass"
    }
    nonisolated static let hidden = "(hidden)"
    nonisolated private static func isTemplateOnly(_ s: String) -> Bool { s.contains("{{") || s.contains("{%") }

    static func plain(_ v: JSONValue, hideSecrets: Bool, key: String = "", confidential: Set<String> = []) -> Any {
        switch v {
        case .null: return NSNull()
        case .bool(let b): return b
        case .int(let i): return i
        case .double(let d): return d.isFinite ? d : NSNull()
        case .string(let s):
            if hideSecrets, !s.isEmpty, !isTemplateOnly(s), looksSecret(key) || confidential.contains(key) { return hidden }
            return s
        case .array(let a): return a.map { plain($0, hideSecrets: hideSecrets, key: key, confidential: confidential) }
        case .object(let o):
            var d: [String: Any] = [:]
            for kv in o {
                if hideSecrets, confidential.contains(kv.key), !(kv.value.string.map(isTemplateOnly) ?? false) { d[kv.key] = hidden; continue }
                d[kv.key] = plain(kv.value, hideSecrets: hideSecrets, key: kv.key, confidential: confidential)
            }
            return d
        }
    }

    private static func variables(_ data: JSONValue?, confidential: [String]?) -> Any {
        plain(data ?? .object([]), hideSecrets: true, confidential: Set(confidential ?? []))
    }

    private static func list(_ kvs: [KV]?, secretHeaders: Bool = false) -> [[String: Any]] {
        (kvs ?? []).map { kv in
            let hide = secretHeaders && looksSecret(kv.name) && !kv.value.isEmpty && !isTemplateOnly(kv.value)
            return ["name": kv.name, "value": hide ? hidden : kv.value, "enabled": kv.enabled]
        }
    }
}

// MARK: - Minimal HTTP/1.1

struct HTTPRequest: Sendable {
    var method = ""
    var path = ""
    var headers: [String: String] = [:]     // lower-cased names
    var body = Data()
}

struct HTTPReply: Sendable {
    var status: Int
    var headers: [String: String] = [:]
    var body = Data()

    static func json(_ value: Any, status: Int = 200) -> HTTPReply {
        let d = (try? JSONSerialization.data(withJSONObject: value, options: [.withoutEscapingSlashes])) ?? Data("{}".utf8)
        return HTTPReply(status: status, headers: ["Content-Type": "application/json"], body: d)
    }

    var data: Data {
        let reason = [200: "OK", 202: "Accepted", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden", 404: "Not Found",
                      405: "Method Not Allowed", 413: "Payload Too Large", 503: "Service Unavailable"][status] ?? "Error"
        var h = headers
        h["Content-Length"] = String(body.count)
        h["Connection"] = "close"
        let head = "HTTP/1.1 \(status) \(reason)\r\n" + h.map { "\($0.key): \($0.value)\r\n" }.joined() + "\r\n"
        return Data(head.utf8) + body
    }
}

/// One request per connection (`Connection: close`): enough for JSON-RPC calls from a local client.
final class MCPConnection: @unchecked Sendable {
    private let conn: NWConnection
    private let queue: DispatchQueue
    private let handler: @Sendable (HTTPRequest) async -> HTTPReply
    private var buffer = Data()
    private static let maxBytes = 16 * 1024 * 1024

    init(_ c: NWConnection, queue: DispatchQueue, handler: @escaping @Sendable (HTTPRequest) async -> HTTPReply) {
        conn = c; self.queue = queue; self.handler = handler
    }

    func start() {
        conn.start(queue: queue)
        read()
    }

    private func read() {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [self] data, _, done, error in
            if let data { buffer.append(data) }
            if buffer.count > Self.maxBytes { return reply(HTTPReply(status: 413)) }
            switch Self.parse(buffer) {
            case .request(let r):
                Task { let out = await self.handler(r); self.queue.async { self.reply(out) } }
            case .invalid: reply(HTTPReply(status: 400))
            case .incomplete:
                if done || error != nil { conn.cancel() } else { read() }
            }
        }
    }

    private func reply(_ r: HTTPReply) {
        conn.send(content: r.data, completion: .contentProcessed { [conn] _ in conn.cancel() })
    }

    enum Parsed { case incomplete, invalid, request(HTTPRequest) }

    static func parse(_ buffer: Data) -> Parsed {
        guard let split = buffer.range(of: Data("\r\n\r\n".utf8)) else { return buffer.count > 64 * 1024 ? .invalid : .incomplete }
        guard let head = String(data: buffer[buffer.startIndex..<split.lowerBound], encoding: .utf8) else { return .invalid }
        var lines = head.components(separatedBy: "\r\n")
        let first = lines.removeFirst().split(separator: " ")
        guard first.count == 3, first[2].hasPrefix("HTTP/1.") else { return .invalid }
        var req = HTTPRequest(method: String(first[0]).uppercased(), path: String(first[1]))
        for l in lines {
            guard let c = l.firstIndex(of: ":") else { return .invalid }
            req.headers[l[..<c].trimmingCharacters(in: .whitespaces).lowercased()] = l[l.index(after: c)...].trimmingCharacters(in: .whitespaces)
        }
        if req.headers["transfer-encoding"] != nil { return .invalid }     // chunked uploads are not needed here
        let length = Int(req.headers["content-length"] ?? "0") ?? -1
        guard length >= 0, length <= maxBytes else { return .invalid }
        let have = buffer.distance(from: split.upperBound, to: buffer.endIndex)
        guard have >= length else { return .incomplete }
        req.body = Data(buffer[split.upperBound..<buffer.index(split.upperBound, offsetBy: length)])
        return .request(req)
    }
}
