import FalciotBusinessCentral
import Foundation

/// Driver checks on loopback only. No user collections or real credentials.
enum SelfTestAPI {
    @MainActor
    static func run(echo: String?) async -> [SelfTestSidebar.Result] {
        var results: [SelfTestSidebar.Result] = []
        func check(_ ok: Bool, _ what: String) {
            results.append(.init(ok: ok, what: "api checks: " + what))
        }
        func model(_ items: [Item]) -> AppModel {
            var c = CollectionFile()
            c.collection = items
            let m = AppModel(readOnly: true)
            m.settings.timeoutMs = 2500
            m.docs = [CollectionDoc(file: BusinessCentral.synced(c), url: URL(fileURLWithPath: "/dev/null"))]
            return m
        }
        guard let server = await LoopbackServer.start({ req in
            switch req.path {
            case "/bad-token":
                return .json(["access_token": UUID().uuidString], status: 401)
            case "/slow-token":
                Thread.sleep(forTimeInterval: 0.6)
                return .json(["access_token": UUID().uuidString])
            case "/empty-token": return .json(["access_token": " "])
            case "/refresh":
                var body: [String: Any] = ["access_token": UUID().uuidString, "expires_in": 1]
                if !String(decoding: req.body, as: UTF8.self).contains("grant_type=refresh_token") {
                    body["refresh_token"] = UUID().uuidString
                }
                return .json(body)
            case "/rejected": return HTTPReply(status: 400)
            case "/schema":
                return HTTPReply(status: 503, body: Data(SelfTestModules.schemaDocument.utf8))
            case "/slow-write":
                Thread.sleep(forTimeInterval: 0.4)
                return .json(["done": true])
            case "/api/v2.0/companies":
                return .json(["value": [["id": "1", "name": "First"]], "@odata.nextLink": "?page=two%2Bmore"])
            case "/api/v2.0/companies?page=two%2Bmore":
                return .json(["value": [["id": "2", "name": "Last"]]])
            case "/routes-next":
                return .json(["value": [["route": "acme/books/v1.0"]]])
            default:
                if req.path.hasSuffix("/apiRoutes") {
                    return .json(["value": [["route": "v2.0"]], "@odata.nextLink": "/routes-next"])
                }
                return .json(["ok": true])
            }
        }) else { check(false, "loopback listener"); return results }
        defer { server.stop() }

        for path in ["bad-token", "empty-token", "slow-token"] {
            var r = Request()
            r.method = "POST"
            r.url = server.base + "/target-" + path
            r.authentication = .object([KeyVal(key: "type", value: .string("oauth2")),
                                        KeyVal(key: "accessTokenUrl", value: .string(server.base + "/" + path))])
            let m = model([.request(r)])
            if path == "slow-token" { m.settings.timeoutMs = 150 }
            let response = await m.sendAndWait(r.id)
            check(response.error != nil && server.requests.contains { $0.path == "/" + path }
                  && !server.requests.contains { $0.path == "/target-" + path },
                  "OAuth stops before sending the operation (\(path))")
        }

        var refresh = Request()
        refresh.url = server.base + "/books"
        refresh.authentication = .object([KeyVal(key: "type", value: .string("oauth2")),
                                           KeyVal(key: "accessTokenUrl", value: .string(server.base + "/refresh"))])
        let authenticated = model([.request(refresh)])
        for _ in 0..<3 { _ = await authenticated.sendAndWait(refresh.id) }
        let exchanges = server.requests.filter { $0.path == "/refresh" }
        check(exchanges.count == 3 && exchanges.dropFirst().allSatisfy {
            String(decoding: $0.body, as: UTF8.self).contains("grant_type=refresh_token")
        } && server.requests.filter { $0.path == "/books" }.count == 3,
              "an omitted replacement refresh token keeps the previous one")

        var upload = Request()
        upload.method = "POST"
        upload.url = server.base + "/upload"
        upload.body = RequestBody(mimeType: "multipart/form-data", params: [KV(name: "title", value: "Sample")])
        let multipart = model([.request(upload)])
        multipart.docs[0].file.headers = [KV(name: "Content-Type", value: "multipart/form-data; boundary=previous")]
        _ = await multipart.sendAndWait(upload.id)
        let received = server.requests.first { $0.path == "/upload" }
        check(received?.headers["content-type"] == "multipart/form-data; boundary=\(multipartBoundary)"
              && received?.body.starts(with: Data("--\(multipartBoundary)\r\n".utf8)) == true,
              "multipart boundary in the inherited header matches the transmitted body")

        var schema = Folder()
        schema.module = FolderModule(kind: FolderModule.graphQL, url: server.base + "/schema")
        let gql = model([.folder(schema)])
        let schemaKey = gql.moduleSchemaKey(gql.docs[0], schema)
        await gql.loadModuleSchema(schema.id)
        check(gql.gqlSchemas.errors[schemaKey]?.contains("503") == true && gql.gqlSchemas.schema(schemaKey) == nil,
              "an HTTP error cannot replace a GraphQL schema")

        var bc = BusinessCentral.newModule()
        bc.module?.url = server.base
        bc.module?.companyId = "1"
        bc.authentication = .object([])
        bc.headers = [KV(name: "X-Probe", value: "pages")]
        let business = model([.folder(bc)])
        await business.discoverBusinessCentral(bc.id)
        let key = business.bcStateKey(bc.id) ?? ""
        let state = business.bcStore.state(key)
        check(state.companies?.map(\.name) == ["First", "Last"] && state.routes == ["v2.0", "acme/books/v1.0"]
              && server.requests.contains { $0.path == "/routes-next" && $0.headers["x-probe"] == "pages" },
              "Business Central reads every company and route page with the module headers")
        for link in ["?page=loop", "https://other.invalid/example"] {
            var calls = 0
            business.bcStore.fetcher = { _ in
                calls += 1
                return BCFetch(status: 200, body: HTTPReply.json(["value": [], "@odata.nextLink": link]).body)
            }
            await business.loadBusinessCentralCompanies(bc.id)
            let after = business.bcStore.state(key)
            check(after.companiesError != nil && after.companies == state.companies && calls == (link.hasPrefix("?") ? 2 : 1),
                  "invalid or cyclic continuation stops and preserves the previous company list")
        }

        let moduleID = bc.id
        business.bcStore.fetcher = { [weak business] url in
            if url.path.contains("companies(1)") {
                business?.updateFolder(moduleID) { $0.module?.companyId = "2" }
                await business?.loadBusinessCentralRoutes(moduleID)
                return BCFetch(status: 200, body: HTTPReply.json(["value": [["route": "old"]]]).body)
            }
            return BCFetch(status: 200, body: HTTPReply.json(["value": [["route": "v2.0"]]]).body)
        }
        await business.loadBusinessCentralRoutes(moduleID)
        let changed = business.bcStore.state(key)
        check(changed.routesCompany == "2" && changed.routes == ["v2.0"],
              "a company switch starts new discovery and discards late routes")

        var write = Request()
        write.url = server.base + "/slow-write"
        write.method = "POST"
        let client = model([.request(write)])
        let first = Task { await client.sendAndWait(write.id) }
        for _ in 0..<100 where !client.sending.contains(write.id) { try? await Task.sleep(for: .milliseconds(5)) }
        let second = await client.sendAndWait(write.id)
        let original = await first.value
        check(second.error != nil && original.statusCode == 200 && server.requests.filter { $0.path == "/slow-write" }.count == 1
              && client.history(write.id).count == 1 && !client.sending.contains(write.id),
              "two concurrent sends of one saved request perform a single write")

        let warning = L("Es posible que el servidor haya aplicado la operación. Comprueba el resultado antes de repetirla.")
        var rejected = Request()
        rejected.method = "POST"
        rejected.url = server.base + "/rejected"
        let rejection = model([.request(rejected)])
        let cancelled = Task { @MainActor in await rejection.sendAndWait(rejected.id) }
        cancelled.cancel()
        let early = await cancelled.value
        check(early.error != nil && early.error?.contains(warning) == false && !server.requests.contains { $0.path == "/rejected" },
              "a cancelled request sends nothing and reports no uncertain write")
        let answer = await rejection.sendAndWait(rejected.id)
        check(answer.error == nil && answer.statusCode == 400 && server.requests.filter { $0.path == "/rejected" }.count == 1,
              "a known HTTP rejection remains a response")
        let slow = model([.request(write)])
        slow.settings.timeoutMs = 150
        let timeout = await slow.sendAndWait(write.id)
        check(timeout.error?.contains(warning) == true && server.requests.filter { $0.path == "/slow-write" }.count == 2,
              "a timed-out write warns and is not resubmitted")

        if let echo, URL(string: echo)?.host == "127.0.0.1" {
            for kind in ["POST", "PATCH", "mutation", "query"] {
                let url = echo + "/__vola_lost_reply/" + kind
                var r = Request()
                r.url = url
                r.method = kind
                if kind == "mutation" || kind == "query" {
                    r = SelfTestModules.gql(newID("req"), kind, url: url, query: kind + " Test { books { title } }", sort: 1)
                } else {
                    r.body = RequestBody(mimeType: "application/json", text: "{}")
                }
                var count = Request()
                count.url = url + "/count"
                let m = model([.request(r), .request(count)])
                let failed = await m.sendAndWait(r.id)
                let seen = await m.sendAndWait(count.id)
                check(failed.error?.contains(warning) == (kind != "query") && seen.bodyText == "1",
                      "a lost \(kind) reply reports uncertainty only for writes, received once")
            }
        }
        return results
    }
}
