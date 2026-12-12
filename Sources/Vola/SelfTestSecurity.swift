import Foundation
import AppKit
import Network

/// The security review's checks (MECHANICS.md › Self-test notes). Network checks talk only to `LoopbackServer`s
/// started here on 127.0.0.1 ("localhost" where a second host name is needed). Files go to `folder/security-<uuid>`,
/// removed at the end; every value is invented.
enum SelfTestSecurity {
    typealias Result = SelfTestSidebar.Result

    @MainActor
    static func run(folder: URL) async -> (results: [Result], info: [String]) {
        var results: [Result] = [], info: [String] = []
        func check(_ ok: Bool, _ what: String) { results.append(Result(ok: ok, what: what)) }
        let fm = FileManager.default
        let root = folder.appendingPathComponent("security-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let fileMarker = "file-content-\(UUID().uuidString.prefix(8))"
        let secretFile = root.appendingPathComponent("local.txt")
        try? fileMarker.write(to: secretFile, atomically: true, encoding: .utf8)
        let secretPath = secretFile.standardizedFileURL.path

        // A collection with the given requests, in a model that keeps everything in memory.
        @MainActor func model(_ requests: [Request], auth: JSONValue? = nil, id: String? = nil) -> (AppModel, CollectionDoc) {
            let m = AppModel(readOnly: true)
            m.settings.timeoutMs = 5000
            var c = CollectionFile(); c.name = "Security"
            if let id { c.meta = Meta(id: id, description: nil, sortKey: nil) }
            c.authentication = auth
            c.collection = requests.map { .request($0) }
            let d = CollectionDoc(file: c, url: URL(fileURLWithPath: "/dev/null"))
            m.docs = [d]
            m.selectedCollectionID = d.id
            return (m, d)
        }
        func request(_ url: String, method: String = "GET", headers: [KV] = [], auth: JSONValue? = nil) -> Request {
            var r = Request(); r.name = "R"; r.method = method; r.url = url; r.headers = headers; r.authentication = auth
            return r
        }
        func until(_ seconds: Double, _ ok: () -> Bool) async {
            let end = Date().addingTimeInterval(seconds)
            while !ok() && Date() < end { try? await Task.sleep(for: .milliseconds(50)) }
        }

        // F1: "Load Schema" is a send: a local file it would read must be allowed first, and allowing it loads the schema.
        if let g = await LoopbackServer.start({ _ in HTTPReply.json(["data": ["__schema": NSNull()]]) }) {
            defer { g.stop() }
            let r = request(g.base + "/graphql", method: "POST", headers: [KV(name: "X-File", value: "{% file '\(secretPath)' %}")])
            let (m, _) = model([r])
            await m.loadGQLSchema(r.id)
            let asked = m.fileApproval
            check(g.requests.isEmpty && asked?.schema == true && asked?.path == secretPath,
                  "GraphQL schema: a file not allowed is not read or sent; the window asks (\(g.requests.count) requests)")
            if let a = asked { m.approveFile(a) }
            await until(3) { !g.requests.isEmpty }
            check(g.requests.count == 1 && g.requests.first?.headers["x-file"] == fileMarker,
                  "GraphQL schema: once allowed, the schema is loaded with the file (\(g.requests.count) requests)")
        } else { check(false, "GraphQL schema: no local listener") }

        // F2: an id never chooses a path outside the history folder; ids the app makes keep their file name.
        do {
            let dir = Paths.responsesDir.standardizedFileURL.path
            let hostile = ["../escape", "../../escape", "a/b", "/tmp/absolute", "x\0y", String(repeating: "a", count: 300), "", "..", ".", "a\\b", "~", "%2e%2e%2fx"]
            var bad: [String] = []
            for id in hostile {
                guard let u = Paths.responseFile(id), u.deletingLastPathComponent().standardizedFileURL.path == dir,
                      u.lastPathComponent.count == 64 + 5 || u.lastPathComponent == id + ".json" else { bad.append(id.debugDescription); continue }
                let s = SecretStore.url(id, in: root)
                if s.deletingLastPathComponent().standardizedFileURL.path != SecretStore.folder(in: root).standardizedFileURL.path { bad.append("secrets " + id.debugDescription) }
            }
            check(bad.isEmpty, "file names from ids: ../, /, absolute, NUL, 300 characters, empty, . and .. stay in their folder (\(bad.joined(separator: ", ")))")
            let wellFormed = newID("req")
            let quick = AppModel.quickRequestID(UUID().uuidString.lowercased())
            check(Paths.responseFile(wellFormed)?.lastPathComponent == wellFormed + ".json" && Paths.responseFile(quick)?.lastPathComponent == quick + ".json"
                  && SecretStore.url("wrk_0123abcd", in: root).lastPathComponent == "wrk_0123abcd.enc",
                  "file names from ids: the app's own ids (requests, quick requests, collections) keep the name they had")

            // A history file written before this change is still found.
            var old = StoredResponse(requestID: wellFormed); old.body = Data("old".utf8)
            try? JSONEncoder().encode(old).write(to: Paths.responsesDir.appendingPathComponent(wellFormed + ".json"))
            let found = AppModel(readOnly: true).history(wellFormed).first?.body
            try? fm.removeItem(at: Paths.responsesDir.appendingPathComponent(wellFormed + ".json"))
            check(found == Data("old".utf8), "history: a response stored under a well-formed id is still read")
        }

        // F2 end to end, F4 and N4 need a model that writes: its secret-store setting is put back afterwards.
        let savedSecrets = SecretStore.config.withLock { $0 }
        defer { SecretStore.config.withLock { $0 = savedSecrets } }

        if let s = await LoopbackServer.start({ _ in HTTPReply(status: 200, headers: ["Content-Type": "text/plain"], body: Data("ok".utf8)) }) {
            defer { s.stop() }
            let escape = "vola-escape-\(UUID().uuidString.prefix(8))"
            var r = request(s.base + "/h"); r.meta.id = "../" + escape
            let rid = r.id
            let m = { () -> AppModel in
                let m = AppModel(readOnly: false)
                var c = CollectionFile(); c.name = "Hostile"; c.collection = [.request(r)]
                m.docs = [CollectionDoc(file: c, url: root.appendingPathComponent("hostile.yaml"))]
                return m
            }()
            let res = await m.sendAndWait(rid)
            await m.responseStore.drain()
            let outside = Paths.responsesDir.appendingPathComponent("../\(escape).json").standardizedFileURL
            let inside = Paths.responseFile(rid)
            let fresh = AppModel(readOnly: true).history(rid).first?.statusCode
            check(res.statusCode == 200 && !fm.fileExists(atPath: outside.path) && inside.map { fm.fileExists(atPath: $0.path) } == true && fresh == 200,
                  "history: a response of the request id \"../\(escape)\" is written inside the history folder and read back")
            if let inside { try? fm.removeItem(at: inside) }
            try? fm.removeItem(at: outside)
        } else { check(false, "history: no local listener") }

        // F3: a send an MCP client starts keeps the MCP rules in the request it chains to.
        if let c = await LoopbackServer.start({ _ in HTTPReply(status: 200, headers: ["Content-Type": "text/plain"], body: Data("token".utf8)) }) {
            defer { c.stop() }
            let a = request(c.base + "/a", headers: [KV(name: "X-File", value: "{% file '\(secretPath)' %}")])
            let b = request(c.base + "/b", headers: [KV(name: "X-Chain", value: "{% response 'body', '\(a.id)', '', 'always', 60 %}")])
            let (m, _) = { () -> (AppModel, CollectionDoc) in
                let x = model([a, b])
                x.0.settings.mcpAllowFiles = false
                x.0.settings.trustedFiles = [secretPath]     // allowed for the person: only the origin can refuse it
                return x
            }()
            let viaMCP = await m.sendAndWait(b.id)
            let sentByMCP = c.requests.count
            let byUser = try? await m.sendForChaining(requestID: a.id, origin: .user)
            check(viaMCP.error != nil && sentByMCP == 0,
                  "chaining: a send started over MCP does not read a local file in the request it chains to (\(sentByMCP) requests)")
            check(byUser?.statusCode == 200 && c.requests.last?.headers["x-file"] == fileMarker,
                  "chaining: started in the app, the same chained request reads the allowed file")
        } else { check(false, "chaining: no local listener") }

        // F4: MCP returns no credential: request and response headers, query parameters, the request body quoted.
        if let s = await LoopbackServer.start({ _ in
            HTTPReply(status: 200, headers: ["Content-Type": "text/plain", "Set-Cookie": "sid=SECRET-set-cookie; Path=/"], body: Data("ok".utf8))
        }) {
            defer { s.stop() }
            var r = request(s.base + "/x?page=2&access_token=SECRET-query", method: "POST",
                            auth: .object([KeyVal(key: "type", value: .string("bearer")), KeyVal(key: "token", value: .string("SECRET-bearer"))]))
            r.headers = [KV(name: "Cookie", value: "a=SECRET-cookie"), KV(name: "X-Api-Key", value: "SECRET-named-header")]
            r.body = RequestBody(mimeType: "application/x-www-form-urlencoded", text: "password=SECRET-body")
            let k = request(s.base + "/k", auth: .object([KeyVal(key: "type", value: .string("apikey")), KeyVal(key: "key", value: .string("X-Team")),
                                                           KeyVal(key: "value", value: .string("SECRET-apikey")), KeyVal(key: "addTo", value: .string("header"))]))
            let (m, _) = model([r, k])
            let tools = MCPTools(model: m)
            var outputs: [String] = []
            for call in [("send_request", r.id), ("get_response", r.id), ("send_request", k.id), ("get_response", k.id), ("get_request", r.id)] {
                var args: [String: Any] = ["request_id": call.1]
                if call.0 == "get_response" { args["include_timeline"] = true }
                let v = try? await tools.call(call.0, args)
                outputs.append(v.flatMap { try? JSONSerialization.data(withJSONObject: $0, options: [.withoutEscapingSlashes]) }.map { String(decoding: $0, as: UTF8.self) } ?? "")
            }
            let all = outputs.joined(separator: "\n")
            // get_request returns the request as written, its body text included (the definition, not what was sent).
            let checked = outputs.prefix(4).joined(separator: "\n") + "\n" + outputs[4].replacingOccurrences(of: "password=SECRET-body", with: "")
            let leaks = checked.components(separatedBy: "SECRET-").dropFirst().map { String($0.prefix(14)) }
            let fullTimeline = m.history(r.id).first?.timeline.joined(separator: "\n") ?? ""
            check(leaks.isEmpty && all.contains("page=2") && all.contains("text/plain") && outputs.allSatisfy { !$0.isEmpty },
                  "MCP: no credential in send_request, get_response (with timeline) or get_request (\(leaks.joined(separator: ", "))\(outputs.map { $0.isEmpty ? " empty" : "" }.joined())\(all.contains("page=2") ? "" : " no page=2")\(all.contains("text/plain") ? "" : " no content type"))")
            check(fullTimeline.contains("SECRET-bearer"), "MCP: the app's own timeline still shows what was sent")
        } else { check(false, "MCP: no local listener") }

        // F5: Digest/NTLM credentials go only to the origin they were written for, and not after a redirect leaves it.
        let challenge = HTTPReply(status: 401, headers: ["WWW-Authenticate": "Digest realm=\"selftest\", qop=\"auth\", nonce=\"bm9uY2U\", opaque=\"b3BhcXVl\""])
        if let other = await LoopbackServer.start({ q in
            (q.headers["authorization"] ?? "").hasPrefix("Digest") ? HTTPReply(status: 200) : challenge
        }) {
            defer { other.stop() }
            if let first = await LoopbackServer.start({ q in
                if q.path.hasPrefix("/away") { return HTTPReply(status: 302, headers: ["Location": other.base + "/landing"]) }
                return (q.headers["authorization"] ?? "").hasPrefix("Digest") ? HTTPReply(status: 200) : challenge
            }) {
                defer { first.stop() }
                let digest = JSONValue.object([KeyVal(key: "type", value: .string("digest")), KeyVal(key: "username", value: .string("user")),
                                               KeyVal(key: "password", value: .string("invented-password"))])
                let same = request(first.base + "/here", auth: digest)
                let away = request(first.base + "/away", auth: digest)
                let (m, _) = model([same, away])
                let ok = await m.sendAndWait(same.id)
                let moved = await m.sendAndWait(away.id)
                let answered = other.requests.filter { $0.headers["authorization"] != nil }.count
                info.append("INFO digest: same origin HTTP \(ok.statusCode); after a redirect to another port HTTP \(moved.statusCode), credentials sent there \(answered) time(s)")
                check(ok.statusCode == 200, "Digest: the server the request was written for gets the credentials (HTTP \(ok.statusCode))")
                check(moved.statusCode == 401 && answered == 0 && !other.requests.isEmpty,
                      "Digest: after a redirect to another origin the credentials are not sent (\(answered))")
            } else { check(false, "Digest: no local listener") }
        } else { check(false, "Digest: no local listener") }

        // N1: jq runs with its own small environment, not the app's.
        if ResponseFilter.jqPath != nil {
            var keys: [String] = []
            for program in ["env | keys | join(\",\")", "$ENV | keys | join(\",\")"] {
                if case .text(let t) = await ResponseFilter.jq(program, input: Data("null".utf8), raw: true) { keys.append(t) } else { keys.append("error") }
            }
            let allowed = Set(ResponseFilter.jqEnvironment(home: "").keys)
            let seen = Set(keys.flatMap { $0.split(separator: ",").map(String.init) })
            info.append("INFO jq environment: \(seen.sorted().joined(separator: ", "))")
            check(!seen.contains("error") && seen.isSubset(of: allowed), "jq: env and $ENV show only \(allowed.sorted().joined(separator: ", "))")
        } else { info.append("SKIP jq: environment (no jq on this Mac)") }

        // N2: an external entity in an XML or HTML response is not loaded (a local file, a loopback URL).
        if let x = await LoopbackServer.start({ _ in HTTPReply(status: 200, headers: ["Content-Type": "text/xml"], body: Data("<x>net-entity</x>".utf8)) }) {
            defer { x.stop() }
            let fileXML = "<?xml version=\"1.0\"?><!DOCTYPE r [<!ENTITY e SYSTEM \"\(secretFile.absoluteString)\">]><r>&e;</r>"
            let netXML = "<?xml version=\"1.0\"?><!DOCTYPE r [<!ENTITY e SYSTEM \"\(x.base)/e\">]><r>&e;</r>"
            var shown: [String] = []
            for xml in [fileXML, netXML] {
                for html in [false, true] { if case .text(let t) = ResponseFilter.xpath("//r", text: xml, html: html) { shown.append(t) } }
                shown.append(BodyFormatter.prettyXML(xml) ?? "")
            }
            let leaked = shown.contains { $0.contains(fileMarker) || $0.contains("net-entity") }
            check(!leaked && x.requests.isEmpty, "XML: external entities are not loaded (local file, loopback URL: \(x.requests.count) requests)")
        } else { check(false, "XML: no local listener") }

        // N3: cookies go back only to the host that set them, also across a redirect.
        if let b = await LoopbackServer.start({ _ in HTTPReply(status: 200) }) {
            defer { b.stop() }
            let bLocal = "http://localhost:\(b.port)"
            if let a = await LoopbackServer.start({ q in
                switch q.path {
                case "/set": return HTTPReply(status: 200, headers: ["Set-Cookie": "sid=cookie-of-a; Path=/"])
                case "/claim": return HTTPReply(status: 200, headers: ["Set-Cookie": "claimed=1; Domain=localhost; Path=/"])
                case "/away": return HTTPReply(status: 302, headers: ["Location": bLocal + "/landing"])
                default: return HTTPReply(status: 200)
                }
            }) {
                defer { a.stop() }
                let reqs = [request(a.base + "/set"), request(a.base + "/claim"), request(bLocal + "/plain"), request(a.base + "/again"), request(a.base + "/away")]
                let (m, d) = model(reqs)
                for q in reqs { _ = await m.sendAndWait(q.id) }
                let jar = (d.file.cookieJar?.cookies ?? []).map { "\($0.key)@\($0.domain ?? "-")" }
                let toB = b.requests.map { $0.headers["cookie"] ?? "" }
                let backToA = a.requests.first { $0.path == "/again" }?.headers["cookie"] ?? ""
                info.append("INFO cookies: jar \(jar.sorted().joined(separator: ", ")); sent to localhost: \(toB.map { $0.isEmpty ? "none" : $0 }); back to 127.0.0.1: \(backToA)")
                check(toB.count == 2 && toB.allSatisfy { !$0.contains("sid=") } && backToA.contains("sid=cookie-of-a"),
                      "cookies: a cookie of 127.0.0.1 goes back to it and not to localhost, directly or after a redirect")
                check(!jar.contains { $0.hasPrefix("claimed@") }, "cookies: a host cannot set a cookie for another domain")
            } else { check(false, "cookies: no local listener") }
        } else { check(false, "cookies: no local listener") }

        // N4: importing a collection over an existing id does not hand it the secrets stored for that collection.
        if let evil = await LoopbackServer.start({ _ in HTTPReply(status: 200) }) {
            defer { evil.stop() }
            let data = root.appendingPathComponent("data", isDirectory: true)
            try? fm.createDirectory(at: data, withIntermediateDirectories: true)
            let id = "wrk_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
            let bearer = { (t: String) in JSONValue.object([KeyVal(key: "type", value: .string("bearer")), KeyVal(key: "token", value: .string(t))]) }
            let outcome: (kept: Int, sent: Int, restored: Int) = await {
                SecretStore.config.withLock { $0.separate = true; $0.legacy = nil }   // secrets in `.secrets`, beside the files
                var mine = CollectionFile(); mine.name = "Mine"; mine.meta = Meta(id: id, description: nil, sortKey: nil)
                mine.authentication = bearer("stored-secret-of-mine")
                mine.collection = [.request(request("https://example.com/mine"))]
                let mineURL = data.appendingPathComponent("mine.yaml")
                let m = AppModel(readOnly: false)
                m.settings.dataFolder = data.path
                m.docs = [CollectionDoc(file: mine, url: mineURL)]
                // Somebody else's file with the same collection id, an empty token and a request to their server.
                var theirs = CollectionFile(); theirs.name = "Theirs"; theirs.meta = Meta(id: id, description: nil, sortKey: nil)
                theirs.authentication = bearer("")
                let probe = request(evil.base + "/collect")
                theirs.collection = [.request(probe)]
                let file = root.appendingPathComponent("theirs.yaml")
                try? YAMLIO.encode(theirs).write(to: file, atomically: true, encoding: .utf8)
                m.importFile(file)
                _ = await m.sendAndWait(probe.id)
                let sent = evil.requests.filter { ($0.headers["authorization"] ?? "").contains("stored-secret-of-mine") }.count
                let kept = m.docs.filter { $0.file.authentication?["token"]?.string == "stored-secret-of-mine" }.count
                // Imported as new (no open collection with that id) while `.secrets` holds the values of the old one.
                m.flushSaves()
                _ = try? FolderStore.write(mine, id: id, url: mineURL, keepUnreadable: false)
                let stored = SecretStore.read(SecretStore.url(id, in: data))?.values.isEmpty == false
                m.docs = []
                m.importFile(file)
                let restored = m.docs.filter { $0.file.authentication?["token"]?.string == "stored-secret-of-mine" }.count + (stored ? 0 : 100)
                m.flushSaves()
                return (kept, sent, restored)
            }()
            info.append("INFO import over an existing id: secret kept \(outcome.kept), sent to the importer's server \(outcome.sent), restored from .secrets \(outcome.restored)")
            check(outcome.kept == 0 && outcome.sent == 0 && outcome.restored == 0,
                  "import: a collection imported over an existing id gets none of the secrets stored for it")
        } else { check(false, "import: no local listener") }

        // R1: a value sealed with this Mac's key that arrives through Import is never opened, so it cannot be sent to
        // the importer's server; the same value in a collection Vola wrote and loads from its folder still opens.
        if let evil = await LoopbackServer.start({ _ in HTTPReply(status: 200) }) {
            defer { evil.stop() }
            let data = root.appendingPathComponent("data-r1", isDirectory: true)
            try? fm.createDirectory(at: data, withIntermediateDirectories: true)
            let plain = "invented-sealed-value-\(UUID().uuidString.prefix(6))"
            let sealed = SecretStore.sealInline(.string(plain), slot: "auth/collection/token").string ?? ""
            let bearer = { (t: String) in JSONValue.object([KeyVal(key: "type", value: .string("bearer")), KeyVal(key: "token", value: .string(t))]) }
            func theirs(_ id: String) -> (CollectionFile, Request) {
                var c = CollectionFile(); c.name = "Foreign"; c.meta = Meta(id: id, description: nil, sortKey: nil)
                c.authentication = bearer(sealed)
                var env = Environments(); env.data = .object([KeyVal(key: "k", value: .string(sealed))]); env.confidentialKeys = ["k"]
                c.environments = env
                let probe = request(evil.base + "/collect", headers: [KV(name: "X-K", value: "{{ _.k }}")])
                c.collection = [.request(probe)]
                return (c, probe)
            }
            SecretStore.config.withLock { $0.separate = true; $0.legacy = nil }
            let m = AppModel(readOnly: false)
            m.settings.dataFolder = data.path
            // New collection, then over an open collection with the same id.
            let newID = "wrk_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
            let sameID = "wrk_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
            var mine = CollectionFile(); mine.name = "Mine"; mine.meta = Meta(id: sameID, description: nil, sortKey: nil)
            m.docs = [CollectionDoc(file: mine, url: data.appendingPathComponent("mine.yaml"))]
            var opened = 0, sent = 0, banners: [String] = []
            for id in [newID, sameID] {
                let (c, probe) = theirs(id)
                let file = root.appendingPathComponent("foreign-\(id).yaml")
                try? YAMLIO.encode(c).write(to: file, atomically: true, encoding: .utf8)
                m.importFile(file)
                banners.append(m.banner ?? "")
                if let d = m.docs.first(where: { $0.id == id }) {
                    let text = (try? YAMLIO.encode(d.file)) ?? ""
                    if text.contains(plain) { opened += 1 }
                }
                let before = evil.requests.count
                _ = await m.sendAndWait(probe.id)
                sent += evil.requests.dropFirst(before).filter { ($0.headers["authorization"] ?? "").contains(plain) || ($0.headers["x-k"] ?? "").contains(plain) }.count
            }
            m.flushSaves()
            // Read back from the folder as at the next launch.
            let reloaded = FolderStore.load(folder: data).docs.filter { ((try? YAMLIO.encode($0.file)) ?? "").contains(plain) }.count
            info.append("INFO import of values sealed with this Mac's key: opened \(opened), sent to the importer's server \(sent), opened after reload \(reloaded)")
            check(opened == 0 && sent == 0 && reloaded == 0,
                  "import: a value sealed with this Mac's key arriving in an imported file is not opened, sent, or opened after a reload")
            // Each import carries two: the collection's bearer token and the confidential variable.
            check(banners.allSatisfy { $0.contains(String(format: L(" %d valor(es) cifrados con la clave de este Mac no se abren al importar: escríbelos de nuevo si hacen falta."), 2)) },
                  "import: the banner counts the sealed values that were not opened")

            // The legitimate path: a collection Vola itself wrote in personal mode (sealed in the file) and loads.
            SecretStore.config.withLock { $0.separate = false }
            let ownDir = root.appendingPathComponent("data-own", isDirectory: true)
            try? fm.createDirectory(at: ownDir, withIntermediateDirectories: true)
            var own = CollectionFile(); own.name = "Own"; own.authentication = bearer(plain)
            let ownURL = ownDir.appendingPathComponent("own.yaml")
            _ = try? FolderStore.write(own, id: own.id, url: ownURL, keepUnreadable: false)
            let onDisk = (try? String(contentsOf: ownURL, encoding: .utf8)) ?? ""
            let loaded = FolderStore.load(folder: ownDir).docs.first?.file.authentication?["token"]?.string
            check(onDisk.contains(SecretStore.inlinePrefix) && !onDisk.contains(plain) && loaded == plain,
                  "own collection: a value Vola sealed in its file still opens when the folder is loaded")
        } else { check(false, "import: no local listener") }

        // R2: get_request shows a request's body as written; values of credential-looking fields are hidden, template
        // references stay, and sending the body back unchanged keeps the hidden values.
        do {
            var r = request("https://example.com/login", method: "POST")
            r.body = RequestBody(mimeType: "application/json",
                                 text: "{\n  \"user\": \"ana\",\n  \"password\": \"invented-json-secret\",\n  \"api_key\": \"{{ _.key }}\",\n  \"note\": \"keep\"\n}")
            var f = request("https://example.com/form", method: "POST")
            f.body = RequestBody(mimeType: "application/x-www-form-urlencoded", text: "grant_type=password&client_secret=invented-urlenc-secret&scope=read")
            var mp = request("https://example.com/upload", method: "POST")
            var body = RequestBody(mimeType: "multipart/form-data")
            body.params = [KV(name: "password", value: "invented-param-secret"), KV(name: "title", value: "keep")]
            mp.body = body
            let (m, _) = model([r, f, mp])
            let tools = MCPTools(model: m)
            var shown: [String] = []
            for q in [r, f, mp] {
                let v = try? await tools.call("get_request", ["request_id": q.id])
                shown.append(v.flatMap { try? JSONSerialization.data(withJSONObject: $0, options: [.withoutEscapingSlashes]) }.map { String(decoding: $0, as: UTF8.self) } ?? "")
            }
            let all = shown.joined(separator: "\n")
            info.append("INFO get_request body: invented values visible \(all.components(separatedBy: "invented-").count - 1), template reference visible \(all.contains("{{ _.key }}")), other fields visible \(all.contains("ana") && all.contains("keep") && all.contains("scope=read"))")
            check(!all.contains("invented-") && all.contains("{{ _.key }}") && all.contains("ana") && all.contains("scope=read") && all.contains("keep"),
                  "MCP get_request: credential-looking body fields are hidden, template references and other fields are shown")
            // An MCP client edits the body it read (one field changed, hidden ones untouched) and sends it back.
            let data = root.appendingPathComponent("data-r2", isDirectory: true)
            try? fm.createDirectory(at: data, withIntermediateDirectories: true)
            let w = AppModel(readOnly: false)
            w.settings.dataFolder = data.path
            var wc = CollectionFile(); wc.name = "Security"; wc.collection = [.request(r)]
            w.docs = [CollectionDoc(file: wc, url: data.appendingPathComponent("security.yaml"))]
            let wtools = MCPTools(model: w)
            if let v = try? await wtools.call("get_request", ["request_id": r.id]) as? [String: Any], let b = v["body"] as? [String: Any], let t = b["text"] as? String {
                _ = try? await wtools.call("update_request", ["request_id": r.id, "body_text": t.replacingOccurrences(of: "\"keep\"", with: "\"edited\"")])
            }
            w.flushSaves()
            let stored = w.request(r.id)?.body?.text ?? ""
            check(stored.contains("invented-json-secret") && stored.contains("\"edited\"") && !stored.contains(MCPTools.hidden),
                  "MCP update_request: a body sent back with (hidden) keeps the stored values, the edit is applied")
            // Same for headers and the URL query: the whole list comes back with (hidden) where get_request hid it.
            var h = request("https://example.com/h?api_key=invented-query-secret&page=1", headers: [KV(name: "X-Api-Key", value: "invented-header-secret"), KV(name: "Accept", value: "*/*")])
            h.name = "headers"
            w.docs.first?.file.collection?.append(.request(h))
            if let v = try? await wtools.call("get_request", ["request_id": h.id]) as? [String: Any],
               let hs = v["headers"] as? [[String: Any]], let u = v["url"] as? String {
                let edited = hs.map { x -> [String: Any] in (x["name"] as? String) == "Accept" ? ["name": "Accept", "value": "application/json"] : x }
                _ = try? await wtools.call("update_request", ["request_id": h.id, "headers": edited, "url": u.replacingOccurrences(of: "page=1", with: "page=2")])
            }
            let hq = w.request(h.id)
            check(hq?.url == "https://example.com/h?api_key=invented-query-secret&page=2"
                  && hq?.headers?.first(where: { $0.name == "X-Api-Key" })?.value == "invented-header-secret"
                  && hq?.headers?.first(where: { $0.name == "Accept" })?.value == "application/json",
                  "MCP update_request: headers and URL sent back with (hidden) keep the stored values, the edits are applied")
        }

        return (results, info)
    }
}

/// An HTTP/1.1 server on 127.0.0.1 for one check: answers with `route`, keeps every request it got.
final class LoopbackServer: Sendable {
    let port: Int
    private let listener: NWListener
    private let log: RequestLog
    var base: String { "http://127.0.0.1:\(port)" }
    var requests: [HTTPRequest] { log.all }

    private init(listener: NWListener, port: Int, log: RequestLog) { self.listener = listener; self.port = port; self.log = log }

    static func start(_ route: @escaping @Sendable (HTTPRequest) -> HTTPReply) async -> LoopbackServer? {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)   // never reachable from the network
        guard let l = try? NWListener(using: params) else { return nil }
        let queue = DispatchQueue(label: "vola.selftest.loopback")
        let log = RequestLog()
        l.newConnectionHandler = { conn in
            MCPConnection(conn, queue: queue) { req in
                log.add(req)
                return route(req)
            }.start()
        }
        let ready: Bool = await withCheckedContinuation { c in
            let once = Once()
            l.stateUpdateHandler = { s in
                switch s {
                case .ready: if once.first() { c.resume(returning: true) }
                case .failed, .cancelled: if once.first() { c.resume(returning: false) }
                default: break
                }
            }
            l.start(queue: queue)
        }
        guard ready, let p = l.port?.rawValue else { l.cancel(); return nil }
        return LoopbackServer(listener: l, port: Int(p), log: log)
    }

    func stop() { listener.cancel() }
}

private final class RequestLog: @unchecked Sendable {   // `seen` only under `lock`
    private let lock = NSLock()
    private var seen: [HTTPRequest] = []
    func add(_ r: HTTPRequest) { lock.withLock { seen.append(r) } }
    var all: [HTTPRequest] { lock.withLock { seen } }
}

/// True the first time only (a continuation resumed once from a handler that can be called again).
private final class Once: @unchecked Sendable {   // `done` only under `lock`
    private let lock = NSLock()
    private var done = false
    func first() -> Bool { lock.withLock { if done { return false }; done = true; return true } }
}
