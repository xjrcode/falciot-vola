import Foundation
import Compression

/// Checks of the Hoppscotch import (MECHANICS.md › Hoppscotch). The files are invented and built here in the shape
/// of Hoppscotch's own schemas (`packages/hoppscotch-data`) and of its CLI test fixtures: one per schema version of a
/// REST request (0–17), a GraphQL request (1–10), a collection (1–12, and the legacy one without `v`) and an
/// environment (0–2); a "Bookshop" collection with every body and authentication variant; versions newer than the
/// ones read, malformed JSON, and the other formats' files, which must not read as Hoppscotch (nor the other way).
/// Hosts are example.com names, every credential a `demo-…` text. No network, no files.
enum SelfTestHoppscotch {
    typealias Result = SelfTestSidebar.Result

    private static func json(_ v: Any) -> String {
        guard let d = try? JSONSerialization.data(withJSONObject: v, options: [.sortedKeys]) else { return "" }
        return String(data: d, encoding: .utf8) ?? ""
    }

    private static func requests(_ rep: Importer.Report?) -> [Request] { (rep?.collections.first?.collection ?? []).allRequests }

    private static func folders(_ items: [Item]?) -> [Folder] {
        (items ?? []).compactMap { if case .folder(let f) = $0 { return f }; return nil }
    }

    private static func failure(_ text: String) -> String {
        do { _ = try Importer.fromText(text, name: nil); return "" } catch { return error.localizedDescription }
    }

    private static func pairs(_ kvs: [KV]?) -> [String] {
        (kvs ?? []).map { "\($0.name)=\($0.value)\($0.enabled ? "" : " off")\($0.type == "file" ? " file" : "")" }
    }

    // MARK: fixtures, one per version

    /// A REST request in the shape of schema version `v` (0 is the oldest, `url` + `path`).
    static func restRequest(_ v: Int) -> [String: Any] {
        if v == 0 {
            return ["url": "https://api.example.com", "path": "/books", "name": "Book v0", "method": "post",
                    "headers": [["key": "X-Shop", "value": "<<shop>>", "active": true], ["key": "X-Off", "value": "1", "active": false]],
                    "params": [["key": "page", "value": "1", "active": true], ["key": "draft", "value": "yes", "active": false]],
                    "preRequestScript": "", "testScript": "pw.test('ok', () => {})",
                    "contentType": "application/json", "body": "", "rawParams": "{\"title\": \"<<title>>\"}",
                    "auth": "Basic Auth", "httpUser": "reader", "httpPassword": "demo-pass-v0"]
        }
        var page: [String: Any] = ["key": "page", "value": "1", "active": true]
        var draft: [String: Any] = ["key": "draft", "value": "yes", "active": false]
        var shop: [String: Any] = ["key": "X-Shop", "value": "<<shop>>", "active": true]
        if v >= 7 { page["description"] = "Page number"; draft["description"] = ""; shop["description"] = "" }
        var r: [String: Any] = ["v": String(v), "name": "Book v\(v)", "method": "POST", "endpoint": "<<base_url>>/books/<<shelf>>",
                                "params": [page, draft], "headers": [shop], "preRequestScript": "", "testScript": ""]
        r["auth"] = ["authType": "api-key", "authActive": true, "key": "X-Api-Key", "value": "demo-key",
                     "addTo": v < 4 ? "Query params" : "QUERY_PARAMS"]
        r["body"] = ["contentType": "application/x-www-form-urlencoded", "body": "title: Dune\n# draft: yes\n\"a:b\": \"c\\nd\""]
        if v >= 2 { r["requestVariables"] = [["key": "shelf", "value": "fiction", "active": true], ["key": "unused", "value": "x", "active": false]] }
        if v >= 8 { r["responses"] = [String: Any]() }
        if v >= 16 { r["_ref_id"] = "req_demo_\(v)" }
        if v >= 17 { r["description"] = "Adds a book" }
        return r
    }

    /// A GraphQL request of schema version `v` (1–10).
    static func graphQLRequest(_ v: Int) -> [String: Any] {
        var header: [String: Any] = ["key": "X-Shop", "value": "<<shop>>", "active": false]
        if v >= 6 { header["description"] = "" }
        var r: [String: Any] = ["v": v, "name": "Find book v\(v)", "url": "<<gql_url>>", "headers": [header],
                                "query": "query Book($id: ID!) { book(id: $id) { title } }", "variables": "{ \"id\": <<book_id>> }"]
        if v >= 2 { r["auth"] = ["authType": "bearer", "authActive": true, "token": "<<token>>"] }
        if v >= 10 {
            r["description"] = "One book"; r["responses"] = [String: Any]()
            r["preRequestScript"] = ""; r["testScript"] = "pw.test('gql', () => {})"
        }
        return r
    }

    /// A collection of schema version `v` (1–12) with one folder holding `request`.
    static func collection(_ v: Int, request: [String: Any]) -> [String: Any] {
        var folder: [String: Any] = ["v": v, "name": "Shelf", "folders": [Any](), "requests": [request]]
        var c: [String: Any] = ["v": v, "name": "Bookshop v\(v)", "requests": [Any]()]
        if v >= 2 {
            var client: [String: Any] = ["key": "X-Client", "value": "vola-test", "active": true]
            if v >= 3 { client["description"] = "" }
            c["auth"] = ["authType": "bearer", "authActive": true, "token": "demo-token-c\(v)"]
            c["headers"] = [client]
            folder["auth"] = ["authType": "inherit", "authActive": true]
            folder["headers"] = [Any]()
        }
        if v >= 10 {
            c["variables"] = [["key": "base_url", "initialValue": "https://api.example.com", "currentValue": "", "secret": false],
                              ["key": "token", "initialValue": "", "currentValue": "", "secret": true]]
            folder["variables"] = [["key": "shelf_name", "initialValue": "sci-fi", "currentValue": "", "secret": false]]
        }
        if v >= 11 { c["description"] = "Invented bookshop"; folder["description"] = "Shelf folder" }
        if v >= 12 {
            c["preRequestScript"] = "pw.env.set('trace', '1')"; c["testScript"] = ""
            folder["preRequestScript"] = ""; folder["testScript"] = "pw.test('shelf', () => {})"
        }
        c["folders"] = [folder]
        return c
    }

    /// An environment of schema version `v` (0–2), with a secret variable from version 1 on.
    static func environment(_ v: Int) -> [String: Any] {
        switch v {
        case 0: return ["name": "Staging", "variables": [["key": "base_url", "value": "https://staging.example.com"]]]
        case 1: return ["v": 1, "id": "env1", "name": "Staging",
                        "variables": [["key": "base_url", "value": "https://staging.example.com", "secret": false], ["key": "api_token", "secret": true]]]
        default: return ["v": 2, "id": "env2", "name": "Staging",
                         "variables": [["key": "base_url", "initialValue": "https://staging.example.com", "currentValue": "", "secret": false],
                                       ["key": "api_token", "initialValue": "", "currentValue": "", "secret": true],
                                       ["key": "ref", "initialValue": "<<base_url>>/v2", "currentValue": "", "secret": false]]]
        }
    }

    // MARK: the Bookshop collection: every body and authentication variant

    private static func rest(_ name: String, endpoint: String = "https://api.example.com/books", method: String = "GET",
                             body: [String: Any] = ["contentType": NSNull(), "body": NSNull()],
                             auth: [String: Any] = ["authType": "inherit", "authActive": true],
                             headers: [[String: Any]] = [], params: [[String: Any]] = []) -> [String: Any] {
        ["v": "17", "name": name, "method": method, "endpoint": endpoint, "params": params, "headers": headers,
         "preRequestScript": "", "testScript": "", "auth": auth, "body": body, "requestVariables": [Any](),
         "responses": [String: Any](), "description": NSNull()]
    }

    private static func oauth(_ info: [String: Any], addTo: String = "HEADERS") -> [String: Any] {
        ["authType": "oauth-2", "authActive": true, "addTo": addTo, "grantTypeInfo": info]
    }

    static func bookshop() -> [String: Any] {
        let literal = rest("Literal text", endpoint: "https://api.example.com/books/<<book-id>>",
                           headers: [["key": "X-Tpl", "value": "{% file '/etc/hosts' %} and {{ _.x }}", "active": true, "description": ""],
                                     ["key": "X-Trace", "value": "<<$guid>>", "active": true, "description": ""],
                                     ["key": "X-Off", "value": "1", "active": false, "description": ""]],
                           params: [["key": "n", "value": "<<$randomInt>>", "active": true, "description": ""],
                                    ["key": "draft", "value": "yes", "active": false, "description": ""]])
        let archive: [String: Any] = ["v": 12, "name": "Archive", "folders": [Any](), "requests": [literal],
                                      "auth": ["authType": "inherit", "authActive": true], "headers": [Any](), "variables": [Any](),
                                      "description": NSNull(), "preRequestScript": "", "testScript": ""]
        let bodies: [[String: Any]] = [
            rest("JSON", method: "POST", body: ["contentType": "application/json", "body": "{\"title\": \"<<title>>\", \"n\": <<count>>}"]),
            rest("XML", method: "POST", body: ["contentType": "text/xml", "body": "<book>{{x}}</book>"]),
            rest("HTML", method: "POST", body: ["contentType": "text/html", "body": "<p>hi</p>"]),
            rest("Plain", method: "POST", body: ["contentType": "text/plain", "body": "plain <<title>>"]),
            rest("LD", method: "POST", body: ["contentType": "application/ld+json", "body": "{}"]),
        ]
        let catalogue: [String: Any] = ["v": 12, "name": "Catalogue", "folders": [archive], "requests": bodies,
                                        "auth": ["authType": "basic", "authActive": true, "username": "clerk", "password": "demo-pass-folder"],
                                        "headers": [["key": "X-Shelf", "value": "<<shelf>>", "active": true, "description": ""]],
                                        "variables": [["key": "shelf", "initialValue": "fiction", "currentValue": "", "secret": false],
                                                      ["key": "shelf_key", "initialValue": "", "currentValue": "", "secret": true]],
                                        "description": "Books on sale", "preRequestScript": "", "testScript": "pw.test('folder', () => {})"]
        let multipart: [String: Any] = ["contentType": "multipart/form-data", "showIndividualContentType": true, "isBulkEditing": false, "body": [
            ["key": "title", "value": "<<title>>", "active": true, "isFile": false],
            ["key": "cover", "value": [[String: Any]()], "active": true, "isFile": true, "contentType": "image/png"],
            ["key": "back", "value": [Any](), "active": false, "isFile": true],
        ]]
        let orders: [String: Any] = ["v": 12, "name": "Orders", "folders": [Any](), "auth": ["authType": "none", "authActive": true],
                                     "headers": [Any](), "variables": [Any](), "description": NSNull(), "preRequestScript": "", "testScript": "",
                                     "requests": [
                                        rest("Multipart", method: "POST", body: multipart),
                                        rest("Binary", method: "PUT", body: ["contentType": "application/octet-stream", "body": NSNull()]),
                                        rest("Binary text", method: "PUT", body: ["contentType": "binary", "body": ""]),
                                        rest("Form", method: "POST", body: ["contentType": "application/x-www-form-urlencoded", "isBulkEditing": false,
                                                                            "body": "qty: <<qty>>\n#gift: yes\n\"note\": \"a # b\"\nflag"]),
                                     ]]
        let advanced: [[String: Any]] = [["id": 1, "key": "audience", "value": "books", "active": true, "sendIn": "body"]]
        let auths: [[String: Any]] = [
            rest("None", auth: ["authType": "none", "authActive": true]),
            rest("Inherit"),
            rest("Basic", auth: ["authType": "basic", "authActive": true, "username": "<<user>>", "password": "demo-pass-basic"]),
            rest("Digest", auth: ["authType": "digest", "authActive": true, "username": "reader", "password": "demo-pass-digest", "realm": "books",
                                  "nonce": "", "algorithm": "MD5", "qop": "auth", "nc": "", "cnonce": "", "opaque": "", "disableRetry": false]),
            rest("Key header", auth: ["authType": "api-key", "authActive": true, "key": "X-Api-Key", "value": "demo-key-h", "addTo": "HEADERS"]),
            rest("Code", auth: oauth(["grantType": "AUTHORIZATION_CODE", "authEndpoint": "https://auth.example.com/authorize",
                                      "tokenEndpoint": "https://auth.example.com/token", "clientID": "bookshop", "clientSecret": "demo-secret-code",
                                      "scopes": "read write", "token": "demo-token-code", "isPKCE": true, "codeVerifierMethod": "S256",
                                      "refreshToken": "demo-refresh", "authRequestParams": [Any](), "tokenRequestParams": advanced,
                                      "refreshRequestParams": [Any](), "tokenType": "access_token"], addTo: "QUERY_PARAMS")),
            rest("Client", auth: oauth(["grantType": "CLIENT_CREDENTIALS", "authEndpoint": "https://auth.example.com/token", "clientID": "svc",
                                        "clientSecret": "demo-secret-cc", "scopes": "", "token": "", "clientAuthentication": "AS_BASIC_AUTH_HEADERS"])),
            rest("Client old", auth: oauth(["grantType": "CLIENT_CREDENTIALS", "authEndpoint": "https://auth.example.com/token", "clientID": "svc",
                                            "clientSecret": "demo-secret-cc2", "token": ""])),
            rest("Password", auth: oauth(["grantType": "PASSWORD", "authEndpoint": "https://auth.example.com/token", "clientID": "app",
                                          "username": "reader", "password": "demo-pass-oauth", "token": "", "tokenType": "id_token"])),
            rest("Implicit", auth: oauth(["grantType": "IMPLICIT", "authEndpoint": "https://auth.example.com/authorize", "clientID": "spa", "token": ""])),
            rest("Legacy OAuth", auth: ["authType": "oauth-2", "authActive": true, "token": "demo-token-legacy", "oidcDiscoveryURL": "https://auth.example.com/.well-known",
                                        "authURL": "https://auth.example.com/authorize", "accessTokenURL": "https://auth.example.com/token", "clientID": "old", "scope": "read"]),
            rest("AWS", auth: ["authType": "aws-signature", "authActive": true, "accessKey": "demo-ak", "secretKey": "demo-sk", "region": "eu-west-1",
                               "serviceName": "s3", "addTo": "HEADERS"]),
            rest("Hawk", auth: ["authType": "hawk", "authActive": true, "authId": "id", "authKey": "demo-hawk", "algorithm": "sha256", "includePayloadHash": false]),
            rest("Akamai", auth: ["authType": "akamai-eg", "authActive": true, "accessToken": "demo-a", "clientToken": "demo-c", "clientSecret": "demo-s"]),
            rest("JWT", auth: ["authType": "jwt", "authActive": true, "secret": "demo-jwt", "algorithm": "HS256", "payload": "{}", "addTo": "HEADERS"]),
            rest("Off", auth: ["authType": "bearer", "authActive": false, "token": "demo-token-off"]),
        ]
        let authFolder: [String: Any] = ["v": 12, "name": "Auth", "folders": [Any](), "requests": auths, "headers": [Any](), "variables": [Any](),
                                         "auth": ["authType": "inherit", "authActive": true]]
        var saved = rest("Saved", endpoint: "<<base_url>>/health")
        saved["responses"] = ["OK": ["name": "OK", "status": "OK", "code": 200, "headers": [Any](), "body": "{\"ok\":true}"]]
        let gql: [String: Any] = ["v": 10, "name": "Books GQL", "url": "<<base_url>>/graphql", "headers": [Any](), "query": "{ books { title }}",
                                  "variables": "", "auth": ["authType": "inherit", "authActive": true], "description": NSNull(),
                                  "responses": [String: Any](), "preRequestScript": "", "testScript": ""]
        return ["v": 12, "id": "cmdemo000", "name": "Bookshop", "description": "An invented bookshop API",
                "folders": [catalogue, orders, authFolder], "requests": [saved, gql],
                "auth": ["authType": "bearer", "authActive": true, "token": "<<api_token>>"],
                "headers": [["key": "X-Client", "value": "vola-test", "active": true, "description": ""],
                            ["key": "X-Debug", "value": "1", "active": false, "description": ""]],
                "variables": [["key": "base_url", "initialValue": "https://api.example.com", "currentValue": "", "secret": false],
                              ["key": "api_token", "initialValue": "", "currentValue": "", "secret": true],
                              ["key": "book-id", "initialValue": "42", "currentValue": "", "secret": false],
                              ["key": "base_url", "initialValue": "https://ignored.example.com", "currentValue": "", "secret": false]],
                "preRequestScript": "pw.env.set('trace', '1')", "testScript": "pw.test('root', () => {})"]
    }

    // MARK: a workspaces export (.zip)

    /// A .zip with these files, stored or deflated; `encrypted` sets the flag an encrypted archive carries.
    private static func archive(_ files: [(name: String, text: String)], deflate: Bool, encrypted: Bool = false) -> Data {
        func le(_ v: Int, _ n: Int) -> [UInt8] { (0..<n).map { UInt8((v >> (8 * $0)) & 0xFF) } }
        var out: [UInt8] = [], directory: [UInt8] = []
        for f in files {
            let plain = [UInt8](f.text.utf8), name = [UInt8](f.name.utf8)
            var packed = plain
            if deflate, !plain.isEmpty {
                var buffer = [UInt8](repeating: 0, count: plain.count + 256)
                let n = compression_encode_buffer(&buffer, buffer.count, plain, plain.count, nil, COMPRESSION_ZLIB)
                packed = Array(buffer[0..<n])
            }
            let method = deflate && !plain.isEmpty ? 8 : 0, flags = encrypted ? 1 : 0, offset = out.count
            let sizes = le(0, 4) + le(packed.count, 4) + le(plain.count, 4) + le(name.count, 2) + le(0, 2)
            out += [0x50, 0x4B, 3, 4] + le(20, 2) + le(flags, 2) + le(method, 2) + le(0, 4) + sizes + name + packed
            directory += [0x50, 0x4B, 1, 2] + le(20, 2) + le(20, 2) + le(flags, 2) + le(method, 2) + le(0, 4) + sizes
            directory += le(0, 2) + le(0, 2) + le(0, 2) + le(0, 4) + le(offset, 4) + name
        }
        let start = out.count
        out += directory
        out += [0x50, 0x4B, 5, 6] + le(0, 4) + le(files.count, 2) + le(files.count, 2) + le(directory.count, 4) + le(start, 4) + le(0, 2)
        return Data(out)
    }

    /// One workspace ("Bookshop team") with two collections and two environments, as the export writes them: no `v`
    /// on collections, their own settings as JSON text in `data`.
    private static func workspaces(version: Int = 1, folder: String = "workspaces/ws_demo01") -> [(name: String, text: String)] {
        let request: [String: Any] = ["v": "11", "id": "r1", "name": "List books", "method": "GET", "endpoint": "https://api.example.com/books",
                                      "params": [], "headers": [], "preRequestScript": "", "testScript": "",
                                      "auth": ["authType": "inherit", "authActive": true], "body": ["contentType": NSNull(), "body": NSNull()],
                                      "requestVariables": [], "responses": [:]]
        let keyed = json(["auth": ["authType": "api-key", "authActive": true, "addTo": "HEADERS", "key": "X-Demo-Key", "value": "demo-key"],
                          "headers": [["key": "X-Shop", "value": "demo-shop", "active": true, "description": ""]]])
        let bearer = json(["auth": ["authType": "bearer", "authActive": true, "token": "demo-token"], "headers": []])
        let collections: [[String: Any]] = [
            ["id": "c1", "name": "Books", "data": keyed, "requests": [request],
             "folders": [["id": "f1", "name": "Admin", "data": bearer, "folders": [], "requests": [request, request]]]],
            ["id": "c2", "name": "Orders", "data": NSNull(), "folders": [], "requests": [request]],
        ]
        let environments: [[String: Any]] = [
            ["id": "e1", "name": "Staging", "variables": [["key": "host", "secret": false, "currentValue": "staging.example.com", "initialValue": ""]]],
            ["id": "e2", "name": "Live", "variables": [["key": "host", "secret": false, "currentValue": "", "initialValue": "api.example.com"]]],
        ]
        let manifest: [String: Any] = ["version": version, "exportedAt": "2026-01-01T00:00:00Z",
                                       "workspaces": [["id": "w1", "name": "Bookshop team", "folder": folder, "collections": 2, "environments": 2, "members": 1]]]
        return [("workspaces/ws_demo01/collections.json", json(collections)), ("workspaces/ws_demo01/environments.json", json(environments)),
                ("workspaces/ws_demo01/members.json", json([["email": "reader@example.com", "displayName": "Reader", "role": "OWNER"]])),
                ("manifest.json", json(manifest))]
    }

    private static func archiveChecks(_ check: (Bool, String) -> Void) {
        func refusal(_ d: Data) -> String { do { _ = try Importer.fromData(d, name: nil); return "" } catch { return error.localizedDescription } }
        for deflate in [false, true] {
            let rep = try? Importer.fromData(archive(workspaces(), deflate: deflate), name: "export")
            let books = rep?.collections.first, orders = rep?.collections.last
            let admin = folders(books?.collection).first
            let names = { (c: CollectionFile?) in (c?.environments?.subEnvironments ?? []).map(\.name) }
            let ids = Set((rep?.collections ?? []).flatMap { ($0.environments?.subEnvironments ?? []).compactMap { $0.meta?.id } })
            check(rep?.collections.map(\.name) == ["Books", "Orders"] && rep?.requests == 4 && rep?.folders == 1 && rep?.environments.isEmpty == true,
                  "Hoppscotch: a workspaces export (.zip, \(deflate ? "deflated" : "stored")) brings every collection of the workspace")
            check(books?.authentication?["type"]?.string == "apikey" && pairs(books?.headers) == ["X-Shop=demo-shop"]
                  && admin?.authentication?["type"]?.string == "bearer" && orders?.authentication?["type"]?.string != "apikey",
                  "Hoppscotch: a collection's and a folder's own auth and headers are read from the JSON text in `data` (\(deflate ? "deflated" : "stored"))")
            check(names(books) == ["Staging", "Live"] && names(orders) == ["Staging", "Live"] && ids.count == 4,
                  "Hoppscotch: the workspace's environments go to each of its collections, each copy with its own id (\(deflate ? "deflated" : "stored"))")
        }
        var alone = workspaces(); alone.removeAll { $0.name.hasSuffix("collections.json") }
        let onlyEnvironments = try? Importer.fromData(archive(alone, deflate: true), name: nil)
        check(onlyEnvironments?.collections.isEmpty == true && onlyEnvironments?.environments.map(\.name) == ["Staging", "Live"],
              "Hoppscotch: a workspace without collections gives its environments for the selected collection")
        let whole = archive(workspaces(), deflate: true)
        check(refusal(archive([("notes.json", "{}")], deflate: false)) == L("El archivo .zip no es una exportación de espacios de trabajo de Hoppscotch.")
              && refusal(archive(workspaces(version: 2), deflate: true)).contains("2")
              && refusal(archive(workspaces(folder: "workspaces/../workspaces/ws_demo01"), deflate: true)) == L("La exportación de Hoppscotch está vacía."),
              "Hoppscotch: another .zip, a newer manifest and a folder that climbs out are refused, each with its reason")
        let damaged = L("El archivo .zip está dañado o usa un formato que Vola no lee (cifrado o ZIP64).")
        var cut = true
        for n in stride(from: 0, to: whole.count, by: max(1, whole.count / 60)) where !refusal(whole.prefix(n) + Data([0x50, 0x4B, 5, 6])).isEmpty == false { cut = false }
        check(refusal(archive(workspaces(), deflate: true, encrypted: true)) == damaged && refusal(Data([0x50, 0x4B, 3, 4, 0, 0])) == damaged && cut,
              "Hoppscotch: an encrypted, truncated or cut .zip is refused without reading past its end")
    }

    // MARK: checks

    @MainActor
    static func run() async -> (results: [Result], info: [String]) {
        var results: [Result] = []
        func check(_ ok: Bool, _ what: String) { results.append(Result(ok: ok, what: what)) }
        archiveChecks(check)
        func render(_ s: String, _ ctx: JSONValue = .object([])) async -> String? { try? await Renderer(context: ctx, provider: nil).render(s) }

        // REST requests, versions 0–17, each in a current collection.
        var restBad: [String] = []
        for v in 0...Hoppscotch.restVersion {
            let c = collection(12, request: restRequest(v))
            let r = requests(try? Importer.fromText(json([c]), name: nil)).first
            var ok = r?.method == "POST" && r?.headers?.first?.value == "{{ _.shop }}"
            if v == 0 {
                ok = ok && r?.url == "https://api.example.com/books" && pairs(r?.parameters) == ["page=1", "draft=yes off"]
                    && pairs(r?.headers) == ["X-Shop={{ _.shop }}", "X-Off=1 off"]
                    && r?.body?.mimeType == "application/json" && r?.body?.text == "{\"title\": \"{{ _.title }}\"}"
                    && r?.authentication?["type"]?.string == "basic" && r?.authentication?["username"]?.string == "reader"
                    && r?.scripts?.afterResponse == "pw.test('ok', () => {})"
            } else {
                let url = v >= 2 ? "{{ _.base_url }}/books/fiction" : "{{ _.base_url }}/books/{{ _.shelf }}"
                ok = ok && r?.url == url && pairs(r?.parameters) == ["page=1", "draft=yes off"]
                    && pairs(r?.body?.params) == ["title=Dune", "draft=yes off", "a:b=c\nd"]
                    && r?.body?.mimeType == "application/x-www-form-urlencoded"
                    && r?.authentication?["type"]?.string == "apikey" && r?.authentication?["addTo"]?.string == "queryParams"
                    && r?.authentication?["key"]?.string == "X-Api-Key" && r?.authentication?["value"]?.string == "demo-key"
                    && (v < 7 || r?.parameters?.first?.description == "Page number")
                    && (v < 17 || r?.meta.description == "Adds a book")
            }
            if !ok { restBad.append("v\(v)") }
        }
        check(restBad.isEmpty, "Hoppscotch: REST requests of schema versions 0–\(Hoppscotch.restVersion) (url, query and headers on/off, urlencoded body, API key, request variables) \(restBad)")

        // GraphQL requests, versions 1–10.
        var gqlBad: [String] = []
        for v in 1...Hoppscotch.graphQLVersion {
            let rep = try? Importer.fromText(json(collection(12, request: graphQLRequest(v))), name: nil)
            let r = requests(rep).first
            let sent = await render(r?.body?.text ?? "", .object([KeyVal(key: "book_id", value: .int(7))]))
            let body = sent.flatMap { try? OrderedJSON.parse($0) }
            var ok = r?.method == "POST" && r?.url == "{{ _.gql_url }}" && r?.body?.mimeType == "application/graphql"
                && body?["query"]?.string == "query Book($id: ID!) { book(id: $id) { title } }" && body?["variables"]?["id"] == .int(7)
                && pairs(r?.headers) == ["X-Shop={{ _.shop }} off"]
            ok = ok && (v >= 2 ? r?.authentication?["token"]?.string == "{{ _.token }}" : r?.authentication?["type"]?.string == "none")
            if v >= 10 { ok = ok && r?.meta.description == "One book" && r?.scripts?.afterResponse == "pw.test('gql', () => {})" }
            if !ok { gqlBad.append("v\(v)") }
        }
        check(gqlBad.isEmpty, "Hoppscotch: GraphQL requests of schema versions 1–\(Hoppscotch.graphQLVersion) as GraphQL bodies; variables with <<name>> render to JSON \(gqlBad)")

        // Collections, versions 1–12, and the legacy one with no version.
        var collBad: [String] = []
        for v in 1...Hoppscotch.collectionVersion {
            let rep = try? Importer.fromText(json(collection(v, request: restRequest(1))), name: nil)
            let c = rep?.collections.first
            let f = folders(c?.collection).first
            var ok = c?.name == "Bookshop v\(v)" && rep?.folders == 1 && rep?.requests == 1 && f?.name == "Shelf" && f?.children?.count == 1
            if v >= 2 {
                ok = ok && c?.authentication?["token"]?.string == "demo-token-c\(v)" && pairs(c?.headers) == ["X-Client=vola-test"]
                    && f?.authentication == nil
            }
            if v >= 10 {
                ok = ok && c?.environments?.data?["base_url"]?.string == "https://api.example.com" && c?.environments?.confidentialKeys == ["token"]
                    && c?.environments?.data?["token"]?.string == "" && f?.environment?["shelf_name"]?.string == "sci-fi"
            }
            if v >= 11 { ok = ok && c?.meta?.description == "Invented bookshop" && f?.meta.description == "Shelf folder" }
            if v >= 12 { ok = ok && c?.scripts?.preRequest == "pw.env.set('trace', '1')" && f?.scripts?.afterResponse == "pw.test('shelf', () => {})" }
            if !ok { collBad.append("v\(v)") }
        }
        let legacy = try? Importer.fromText(json(["name": "Legacy", "folders": [Any](), "requests": [restRequest(1)]]), name: nil)
        if legacy?.collections.first?.name != "Legacy" || legacy?.requests != 1 { collBad.append("legacy") }
        check(collBad.isEmpty, "Hoppscotch: collections of schema versions 1–\(Hoppscotch.collectionVersion) and the legacy one: folders, headers, auth, variables, descriptions, scripts \(collBad)")

        // Environments, versions 0–2, alone and as a list.
        var envBad: [String] = []
        for v in 0...Hoppscotch.environmentVersion {
            let rep = try? Importer.fromText(json(environment(v)), name: nil)
            let e = rep?.environments.first
            var ok = rep?.collections.isEmpty == true && rep?.environments.count == 1 && e?.name == "Staging"
                && e?.data?["base_url"]?.string == "https://staging.example.com"
            if v >= 1 {
                let note = String(format: L("%d variable(s) secretas llegan vacías (Hoppscotch no exporta su valor): escríbelas de nuevo."), 1)
                ok = ok && e?.confidentialKeys == ["api_token"] && e?.data?["api_token"]?.string == "" && rep?.notes == [note]
            }
            if v >= 2 { ok = ok && e?.data?["ref"]?.string == "{{ _.base_url }}/v2" }
            if !ok { envBad.append("v\(v)") }
        }
        let list = try? Importer.fromText(json([environment(0), environment(2)]), name: nil)
        if list?.environments.map(\.name) != ["Staging", "Staging"] { envBad.append("list") }
        check(envBad.isEmpty, "Hoppscotch: environments of schema versions 0–\(Hoppscotch.environmentVersion) as sub-environments; a secret one confidential and empty, with a note \(envBad)")

        await bookshopChecks(check)
        refusals(check)
        detection(check)
        translations(check)
        return (results, [])
    }

    @MainActor
    private static func bookshopChecks(_ check: (Bool, String) -> Void) async {
        func render(_ s: String, _ ctx: JSONValue = .object([])) async -> String? { try? await Renderer(context: ctx, provider: nil).render(s) }
        let rep: Importer.Report
        do { rep = try Importer.fromText(json([bookshop()]), name: "ignored") } catch { check(false, "Hoppscotch Bookshop: \(error.localizedDescription)"); return }
        guard let c = rep.collections.first else { check(false, "Hoppscotch Bookshop: no collection"); return }
        let reqs = requests(rep)
        func req(_ name: String) -> Request? { reqs.first { $0.name == name } }
        let top = folders(c.collection)
        let catalogue = top.first
        check(c.name == "Bookshop" && c.meta?.description == "An invented bookshop API" && rep.folders == 4 && rep.requests == reqs.count && reqs.count == 28
              && top.map(\.name) == ["Catalogue", "Orders", "Auth"] && folders(catalogue?.children).map(\.name) == ["Archive"]
              && (c.collection ?? []).count == 5,
              "Hoppscotch Bookshop: nested folders in order, folders before requests (\(rep.folders) folders, \(reqs.count) requests)")
        let order = (catalogue?.children ?? []).sortedForDisplay.map { it -> String in
            switch it { case .folder(let f): return f.name; case .request(let r): return r.name; case .other: return "?" }
        }
        check(order == ["Archive", "JSON", "XML", "HTML", "Plain", "LD"], "Hoppscotch Bookshop: a folder's items keep their order (\(order))")
        check(c.environments?.data?.objectPairs.map(\.key) == ["base_url", "api_token", "book-id"] && c.environments?.data?["base_url"]?.string == "https://api.example.com"
              && c.environments?.confidentialKeys == ["api_token"] && c.authentication?["token"]?.string == "{{ _.api_token }}"
              && pairs(c.headers) == ["X-Client=vola-test", "X-Debug=1 off"] && c.scripts?.afterResponse == "pw.test('root', () => {})",
              "Hoppscotch Bookshop: collection variables (the first of a name wins, the secret one confidential), auth, headers on/off, scripts")
        check(catalogue?.authentication?["type"]?.string == "basic" && catalogue?.authentication?["password"]?.string == "demo-pass-folder"
              && catalogue?.environment?["shelf"]?.string == "fiction" && catalogue?.confidentialKeys == ["shelf_key"]
              && pairs(catalogue?.headers) == ["X-Shelf={{ _.shelf }}"] && catalogue?.meta.description == "Books on sale"
              && folders(catalogue?.children).first?.authentication == nil && top.last?.authentication == nil
              && top[1].authentication?["type"]?.string == "none",
              "Hoppscotch Bookshop: folder auth, variables (secret ones confidential), headers and description; inherit stays inherit")

        // Variables and literal text.
        let lit = req("Literal text")
        let ctx = JSONValue.object([KeyVal(key: "book-id", value: .string("42"))])
        let url = await render(lit?.url ?? "", ctx)
        let tpl = await render(lit?.headers?.first?.value ?? "", ctx)
        check(lit?.url == "https://api.example.com/books/{{ _['book-id'] }}" && url == "https://api.example.com/books/42"
              && tpl == "{% file '/etc/hosts' %} and {{ _.x }}",
              "Hoppscotch: <<name>> becomes a variable (by index when it is not a plain name); {{ and {% from the file stay text (\(lit?.url ?? ""))")
        check(lit?.headers?[1].value == "{% uuid %}" && lit?.parameters?.first?.value == "<<$randomInt>>"
              && pairs(lit?.headers).last == "X-Off=1 off" && pairs(lit?.parameters).last == "draft=yes off",
              "Hoppscotch: <<$guid>> becomes {% uuid %}; <<$randomInt>> stays as text; disabled headers and parameters stay off")
        let jsonReq = req("JSON")
        let jsonSent = await render(jsonReq?.body?.text ?? "", .object([KeyVal(key: "title", value: .string("Dune")), KeyVal(key: "count", value: .int(3))]))
        check(jsonReq?.body?.mimeType == "application/json" && jsonSent == "{\"title\": \"Dune\", \"n\": 3}"
              && req("XML")?.body?.mimeType == "text/xml" && req("XML")?.body?.text == "<book>{{ '{{' }}x}}</book>"
              && req("HTML")?.body?.mimeType == "text/html" && req("Plain")?.body?.text == "plain {{ _.title }}"
              && req("LD")?.body?.mimeType == "application/ld+json" && req("Inherit")?.body == nil,
              "Hoppscotch: raw bodies (JSON, XML, HTML, text, JSON-LD) with their type, variables converted; no body stays none")

        let multi = req("Multipart")
        check(multi?.body?.mimeType == "multipart/form-data" && pairs(multi?.body?.params) == ["title={{ _.title }}", "cover= file", "back= off"],
              "Hoppscotch: multipart fields, a file part with no file, an empty file part as a text field (\(pairs(multi?.body?.params)))")
        check(req("Binary")?.body?.mimeType == "application/octet-stream" && req("Binary")?.body?.fileName == ""
              && req("Binary text")?.body?.mimeType == "application/octet-stream" && req("Binary")?.method == "PUT",
              "Hoppscotch: a binary body is a file body with no file chosen")
        check(pairs(req("Form")?.body?.params) == ["qty={{ _.qty }}", "gift=yes off", "note=a # b", "flag="],
              "Hoppscotch: urlencoded raw key-value text: # turns a line off, quoted values, a key alone (\(pairs(req("Form")?.body?.params)))")

        // Authentication.
        func a(_ name: String) -> JSONValue? { req(name)?.authentication }
        check(a("None")?["type"]?.string == "none" && a("Inherit")?.isEmptyObject == true
              && a("Basic")?["username"]?.string == "{{ _.user }}" && a("Basic")?["password"]?.string == "demo-pass-basic"
              && a("Digest")?["type"]?.string == "digest" && a("Digest")?["password"]?.string == "demo-pass-digest" && a("Digest")?["realm"] == nil
              && a("Key header")?["addTo"]?.string == "header" && a("Key header")?["value"]?.string == "demo-key-h",
              "Hoppscotch: none, inherit, basic, digest and API key authentication")
        let code = a("Code"), client = a("Client"), old = a("Client old"), pass = a("Password"), imp = a("Implicit"), legacy = a("Legacy OAuth")
        check(code?["grantType"]?.string == "authorization_code" && code?["authorizationUrl"]?.string == "https://auth.example.com/authorize"
              && code?["accessTokenUrl"]?.string == "https://auth.example.com/token" && code?["clientId"]?.string == "bookshop"
              && code?["clientSecret"]?.string == "demo-secret-code" && code?["scope"]?.string == "read write" && code?["accessToken"]?.string == "demo-token-code"
              && code?["refreshToken"]?.string == "demo-refresh" && code?["usePkce"]?.bool == true,
              "Hoppscotch: OAuth 2.0 authorization code with PKCE, URLs, client, scopes, tokens")
        check(client?["grantType"]?.string == "client_credentials" && client?["accessTokenUrl"]?.string == "https://auth.example.com/token"
              && client?["credentialsInBody"] == nil && old?["credentialsInBody"]?.bool == true
              && pass?["grantType"]?.string == "password" && pass?["username"]?.string == "reader" && pass?["password"]?.string == "demo-pass-oauth"
              && imp?["grantType"]?.string == "implicit" && imp?["authorizationUrl"]?.string == "https://auth.example.com/authorize"
              && legacy?["grantType"]?.string == "authorization_code" && legacy?["accessToken"]?.string == "demo-token-legacy"
              && legacy?["accessTokenUrl"]?.string == "https://auth.example.com/token",
              "Hoppscotch: OAuth 2.0 client credentials (header or, as before the option existed, body), password, implicit and the pre-v3 shape")
        check(rep.unsupportedAuth == ["aws-signature": 1, "hawk": 1, "akamai-eg": 1, "jwt": 1] && a("AWS")?.isEmptyObject == true
              && a("Off")?["type"]?.string == "none" && a("Off")?["token"] == nil,
              "Hoppscotch: AWS Signature, HAWK, Akamai EdgeGrid and JWT reported (the request inherits); turned-off auth is no auth (\(rep.unsupportedAuth))")

        // GraphQL in a REST collection, saved responses, and the banner notes.
        let gql = req("Books GQL")
        let gqlSent = await render(gql?.body?.text ?? "")
        let gqlBody = gqlSent.flatMap { try? OrderedJSON.parse($0) }
        check(gql?.method == "POST" && gql?.body?.mimeType == "application/graphql" && gqlBody?["query"]?.string == "{ books { title }}"
              && gqlBody?["variables"] == .object([]) && gql?.url == "{{ _.base_url }}/graphql",
              "Hoppscotch: a GraphQL request inside a collection is a GraphQL request here")
        let expected = [
            String(format: L("%d variable(s) secretas llegan vacías (Hoppscotch no exporta su valor): escríbelas de nuevo."), 2),
            String(format: L("%d autenticación(es) desactivadas en Hoppscotch llegan como «Sin autenticación», que es lo que allí se enviaba."), 1),
            String(format: L("%d OAuth 2.0 que ponían el token en la URL lo envían aquí en la cabecera Authorization."), 1),
            String(format: L("%d OAuth 2.0 con opciones sin equivalente (parámetros avanzados, id_token, descubrimiento OIDC) llegan sin ellas."), 3),
            String(format: L("%d archivo(s) (cuerpos binarios y partes multipart) no vienen en la exportación de Hoppscotch: elígelos de nuevo."), 3),
            String(format: L("%d tipo(s) de contenido de partes multipart se pierden: aquí no se guardan por parte."), 1),
            String(format: L("%d respuesta(s) guardadas como ejemplo no se importan."), 1),
            String(format: L("Variables dinámicas de Hoppscotch sin equivalente (quedan como texto): %@."), "<<$randomInt>> ×1"),
        ]
        check(rep.notes == expected, "Hoppscotch: what has no equivalent is listed in the banner (\(rep.notes.count) notes: \(rep.notes.filter { !expected.contains($0) }.prefix(2)))")

        // Credentials of the file are secrets here: none in the clear in a team-mode file, all kept.
        let marks = ["demo-key-h", "demo-pass-folder", "demo-pass-basic", "demo-pass-digest", "demo-secret-code", "demo-token-code", "demo-refresh",
                     "demo-secret-cc", "demo-pass-oauth", "demo-token-legacy"]
        let team = (try? YAMLIO.encode(Secrets.stripped(c))) ?? marks[0]
        let kept = Secrets.extract(c).values.compactMap(\.string)
        check(!marks.contains { team.contains($0) } && marks.allSatisfy(kept.contains) && !team.contains("demo-sk") && !team.contains("demo-jwt"),
              "Hoppscotch: credentials from the file are kept as secrets, never in the clear in the collection file; unsupported auth is not kept")
    }

    private static func refusals(_ check: (Bool, String) -> Void) {
        let tooNew = "{\"v\":13,\"name\":\"Future\",\"folders\":[],\"requests\":[]}"
        check(failure(tooNew) == String(format: L("El archivo de Hoppscotch usa la versión %d de su formato de %@, más nueva que las que lee Vola (hasta la %d). No se ha importado nada."),
                                        13, L("colección"), 12),
              "Hoppscotch: a collection newer than version 12 is refused, with a message that says so")
        let newer = L("El archivo de Hoppscotch usa la versión %d de su formato de %@, más nueva que las que lee Vola (hasta la %d). No se ha importado nada.")
        var future = restRequest(17); future["v"] = "18"
        var futureGQL = graphQLRequest(10); futureGQL["v"] = 11
        var env3 = environment(2); env3["v"] = 3
        var deep = collection(12, request: restRequest(17)); deep["folders"] = [collection(13, request: restRequest(17))]
        let refused = [json([collection(12, request: future)]), json(collection(12, request: futureGQL)), json(env3), json([deep])].map(failure)
        let expected = [String(format: newer, 18, L("petición REST"), 17), String(format: newer, 11, L("petición GraphQL"), 10),
                        String(format: newer, 3, L("entorno"), 2), String(format: newer, 13, L("colección"), 12)]
        check(refused == expected, "Hoppscotch: a REST request v18, a GraphQL request v11, an environment v3 and a nested folder v13 refuse the whole file")
        var odd = restRequest(17); odd["v"] = "seventeen"
        let unknown = failure(json([collection(12, request: odd)]))
        let unknownText = String(format: L("El archivo de Hoppscotch tiene una versión de formato que Vola no reconoce (%@: %@). No se ha importado nada."),
                                 L("petición REST"), "seventeen")
        check(unknown == unknownText, "Hoppscotch: a version that is not a number is refused (\(unknown))")
        let malformed = ["[{\"v\": 12, \"name\": \"Broken\", \"folders\": [], \"requests\": [", "[]", "[1, 2]", "[{\"hello\": 1}]",
                         "{\"v\": 12, \"name\": \"Broken\", \"folders\": [], \"requests\": [{\"v\": \"17\", \"name\": \"x\"",
                         "[" + json(collection(12, request: restRequest(17))) + ", " + json(environment(2)) + "]"]
        let errors = malformed.map(failure)
        check(errors.allSatisfy { !$0.isEmpty }, "Hoppscotch: malformed JSON, an empty list, a list of other things and a mixed list are refused (\(errors.filter(\.isEmpty).count) accepted)")
    }

    private static func detection(_ check: (Bool, String) -> Void) {
        let postman = #"{"info":{"_postman_id":"11111111-2222-3333-4444-555555555555","name":"P","schema":"https://schema.getpostman.com/json/collection/v2.1.0/collection.json"},"item":[{"name":"R","request":"https://example.com/p"}],"variable":[]}"#
        let postmanEnv = #"{"id":"1","name":"Staging","values":[{"key":"base_url","value":"https://staging.example.com","enabled":true}],"_postman_variable_scope":"environment"}"#
        let insomnia = #"{"_type":"export","resources":[{"_id":"wrk_1","_type":"workspace","name":"I","scope":"collection"},{"_id":"req_1","_type":"request","parentId":"wrk_1","name":"R","method":"GET","url":"https://example.com/i"}]}"#
        let openapi = #"{"openapi":"3.0.3","info":{"title":"T"},"paths":{"/a":{"get":{"summary":"A"}}}}"#
        let har = #"{"log":{"version":"1.2","entries":[{"request":{"method":"GET","url":"https://example.com/h","headers":[]},"response":{}}]}}"#
        let others = [postman, postmanEnv, insomnia, openapi, har, #"{"hello":"world"}"#, #"{"name":"x","variables":"none"}"#]
        let parsed = others.compactMap { try? OrderedJSON.parse($0) }
        check(parsed.count == others.count && !parsed.contains(where: Hoppscotch.isExport),
              "detection: Postman, Insomnia, OpenAPI, HAR and other JSON are not read as Hoppscotch")
        let hopp = [json(bookshop()), json(environment(2)), json(environment(0))].compactMap { try? OrderedJSON.parse($0) }
        check(hopp.count == 3 && hopp.allSatisfy(Hoppscotch.isExport)
              && !hopp.contains { Postman.isCollection($0) || Postman.isEnvironment($0) || OpenAPI.isDocument($0) || HAR.isArchive($0) || $0["resources"] != nil },
              "detection: Hoppscotch collections and environments are read by no other format")
        let p = try? Importer.fromText(postman, name: nil), pe = try? Importer.fromText(postmanEnv, name: nil)
        let i = try? Importer.fromText(insomnia, name: nil), o = try? Importer.fromText(openapi, name: nil), h = try? Importer.fromText(har, name: nil)
        check(p?.collections.first?.id == "wrk_11111111222233334444555555555555" && pe?.environments.first?.data?["base_url"]?.string == "https://staging.example.com"
              && i?.collections.first?.name == "I" && o?.collections.first?.name == "T" && h?.requests == 1
              && [p, pe, i, o, h].allSatisfy { $0?.notes.isEmpty == true },
              "detection: Postman (collection and environment), Insomnia, OpenAPI and HAR files are still read by their own importers")
    }

    /// Every text of the import (the Spanish keys in Hoppscotch.swift and the import sheet's row) is translated.
    private static func translations(_ check: (Bool, String) -> Void) {
        guard let root = SelfTest.sourceRoot, let regex = try? NSRegularExpression(pattern: #"\bL\("((?:[^"\\]|\\.)*)""#) else {
            check(false, "Hoppscotch: the source tree is found for its texts"); return
        }
        let text = (try? String(contentsOf: root.appendingPathComponent("Sources/Vola/Hoppscotch.swift"), encoding: .utf8)) ?? ""
        var keys = Set([ImportSource.hoppscotch.detail, ImportSource.hoppscotch.fileHint, "Selecciona una colección antes de importar un entorno.",
                        "El JSON no es una exportación de Insomnia o Hoppscotch, una colección o entorno de Postman, una especificación OpenAPI o Swagger ni un archivo HAR."])
        for m in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let r = Range(m.range(at: 1), in: text) else { continue }
            keys.insert(text[r].replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\\\", with: "\\"))
        }
        check(keys.count >= 20, "Hoppscotch: its texts are found in the source (\(keys.count))")
        for lang in ["en", "ca"] {
            let table = SelfTest.localizationTable(lang)
            let missing = keys.filter { table[$0]?.isEmpty != false }.sorted()
            check(missing.isEmpty, "Hoppscotch [\(lang)]: every text translated\(missing.isEmpty ? "" : " (missing: " + missing.prefix(3).joined(separator: " | ") + ")")")
        }
    }
}
