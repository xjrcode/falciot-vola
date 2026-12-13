import Foundation

/// Checks of the OpenAPI / Swagger, cURL, HAR and WSDL imports (MECHANICS.md › Self-test notes), with hostile cases:
/// cyclic `$ref`, deep nesting, a YAML alias bomb, external entities in a WSDL, shell syntax in a cURL command and
/// a HAR full of credentials. Every value is invented; hosts are example.com names. The only network is a
/// `LoopbackServer` on 127.0.0.1 that remote references point at: it must never be asked anything. Files go to
/// `folder/import-formats-<uuid>`, removed at the end.
enum SelfTestImport {
    typealias Result = SelfTestSidebar.Result

    @MainActor
    static func run(folder: URL) async -> (results: [Result], info: [String]) {
        var results: [Result] = [], info: [String] = []
        func check(_ ok: Bool, _ what: String) { results.append(Result(ok: ok, what: what)) }
        let fm = FileManager.default
        let root = folder.appendingPathComponent("import-formats-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        func requests(_ rep: Importer.Report) -> [Request] { (rep.collections.first?.collection ?? []).allRequests }
        func folders(_ rep: Importer.Report) -> [Folder] {
            (rep.collections.first?.collection ?? []).compactMap { if case .folder(let f) = $0 { return f }; return nil }
        }
        func yaml(_ c: CollectionFile?) -> String { c.flatMap { try? YAMLIO.encode($0) } ?? "" }
        func render(_ s: String) async -> String? { try? await Renderer(context: .object([]), provider: nil).render(s) }
        func timed<T>(_ body: () throws -> T) -> (T?, Error?, Double) {
            let t0 = Date()
            do { let v = try body(); return (v, nil, Date().timeIntervalSince(t0)) } catch { return (nil, error, Date().timeIntervalSince(t0)) }
        }

        // A local listener that remote references and external entities point at. It must never be asked anything.
        let trap = await LoopbackServer.start { _ in HTTPReply(status: 200) }
        let trapBase = trap?.base ?? "http://127.0.0.1:9"
        defer { trap?.stop() }

        // Literal text from a file is never a template.
        do {
            let samples = ["{{ _.x }}", "{% file '/etc/hosts' %}", "{{{", "a}}b{{c{%d", "{", "plain"]
            var same = true
            for s in samples { if await render(ImportText.literal(s)) != s { same = false } }
            check(same, "import text: {{ and {% from a file render as the text itself, never as a tag")
        }

        // MARK: OpenAPI 3
        do {
            let src = """
            {"openapi":"3.0.3","info":{"title":"Pet Store Example","description":"Invented API"},
             "servers":[{"url":"https://{region}.api.example.com/v1/","variables":{"region":{"default":"eu"}},"description":"Production"},
                        {"url":"https://staging.example.com/v1","description":"Staging"}],
             "security":[{"bearerAuth":[]}],
             "tags":[{"name":"pets","description":"Pet operations"},{"name":"unused"}],
             "paths":{
               "/pets/{petId}":{"parameters":[{"name":"petId","in":"path","required":true,"schema":{"type":"integer","example":7}}],
                 "get":{"tags":["pets"],"summary":"Get a pet","operationId":"getPet",
                   "parameters":[{"name":"fields","in":"query","schema":{"type":"string","default":"all"}},
                                 {"name":"X-Trace","in":"header","required":true,"example":"t-1"},
                                 {"name":"Accept","in":"header","schema":{"type":"string"}}]},
                 "put":{"tags":["pets"],"operationId":"updatePet","security":[{"apiKey":[]}],
                   "requestBody":{"content":{"application/xml":{"schema":{"$ref":"#/components/schemas/Pet"}},
                                             "application/json":{"schema":{"$ref":"#/components/schemas/Pet"}}}}}},
               "/files/{name}.json":{"get":{"operationId":"getFile","security":[],
                 "parameters":[{"name":"name","in":"path","required":true,"schema":{"type":"string","example":"report"}}]}},
               "/upload":{"post":{"tags":["files"],"security":[{"oauth":["write","read"]}],
                 "requestBody":{"content":{"multipart/form-data":{"schema":{"type":"object","required":["file"],
                   "properties":{"file":{"type":"string","format":"binary"},"note":{"type":"string","example":"hi"}}}}}}}},
               "/remote":{"post":{"summary":"Remote schema","requestBody":{"content":{"application/json":{"schema":{"$ref":"\(trapBase)/schema.json"}}}}}}
             },
             "components":{"schemas":{
               "Pet":{"type":"object","required":["name"],"properties":{"id":{"type":"integer","readOnly":true},"name":{"type":"string","example":"Rex"},
                      "tags":{"type":"array","items":{"type":"string"}},"owner":{"$ref":"#/components/schemas/Person"},"born":{"type":"string","format":"date"}}},
               "Person":{"type":"object","properties":{"name":{"type":"string"},"pets":{"type":"array","items":{"$ref":"#/components/schemas/Pet"}}}}},
              "securitySchemes":{"bearerAuth":{"type":"http","scheme":"bearer"},"apiKey":{"type":"apiKey","in":"query","name":"api_key"},
                "oauth":{"type":"oauth2","flows":{"authorizationCode":{"authorizationUrl":"https://auth.example.com/authorize","tokenUrl":"https://auth.example.com/token","scopes":{}},
                                                  "clientCredentials":{"tokenUrl":"https://auth.example.com/cc","scopes":{}}}}}}}
            """
            let rep = try Importer.fromText(src, name: "ignored")
            let c = rep.collections.first
            let reqs = requests(rep)
            check(c?.name == "Pet Store Example" && rep.requests == 5 && rep.folders == 2 && folders(rep).map(\.name) == ["pets", "files"],
                  "OpenAPI: one collection, a request per operation, folders by tag in tag order (\(rep.requests), \(folders(rep).map(\.name)))")
            check(c?.environments?.data?["base_url"]?.string == "https://eu.api.example.com/v1" && c?.environments?.subEnvironments?.count == 2
                  && c?.environments?.subEnvironments?.last?.data?["base_url"]?.string == "https://staging.example.com/v1",
                  "OpenAPI: servers as base_url (variables filled, trailing slash dropped), one sub-environment each")
            let get = reqs.first { $0.name == "Get a pet" }
            check(get?.url == "{{ _.base_url }}/pets/:petId" && get?.pathParameters?.first.map { $0.name + "=" + $0.value } == "petId=7"
                  && get?.parameters?.first.map { "\($0.name)=\($0.value) \($0.disabled == true)" } == "fields=all true"
                  && get?.headers?.map(\.name) == ["X-Trace"] && get?.headers?.first?.enabled == true,
                  "OpenAPI: path parameter, optional query disabled with its default, required header, Accept left out (\(get?.url ?? ""))")
            check(c?.authentication?["type"]?.string == "bearer" && c?.authentication?["token"]?.string == "" && get?.authentication?.isEmptyObject == true,
                  "OpenAPI: global security as the collection's auth with an empty token; operations inherit")
            let put = reqs.first { $0.name == "updatePet" }
            let putJSON = (put?.body?.text).flatMap { try? OrderedJSON.parse($0) }
            check(put?.body?.mimeType == "application/json" && putJSON?["name"]?.string == "Rex" && putJSON?["id"] == nil
                  && putJSON?["born"]?.string == "2024-01-01" && putJSON?["owner"]?["pets"] == .array([]),
                  "OpenAPI: JSON preferred over XML, example from the schema, readOnly left out, the Pet → Person → Pet cycle cut")
            check(put?.authentication?["type"]?.string == "apikey" && put?.authentication?["addTo"]?.string == "queryParams"
                  && put?.authentication?["key"]?.string == "api_key" && put?.authentication?["value"]?.string == "",
                  "OpenAPI: apiKey in query with an empty value")
            let file = reqs.first { $0.name == "getFile" }
            check(file?.url == "{{ _.base_url }}/files/{{ _.name }}.json" && c?.environments?.data?["name"]?.string == "report"
                  && file?.authentication?["type"]?.string == "none",
                  "OpenAPI: a parameter inside a segment becomes a variable; security [] is no auth (\(file?.url ?? ""))")
            let up = reqs.first { $0.method == "POST" && $0.url.hasSuffix("/upload") }
            check(up?.body?.mimeType == "multipart/form-data" && up?.body?.params?.first?.type == "file" && up?.body?.params?.first?.enabled == true
                  && up?.body?.params?.last.map { "\($0.name)=\($0.value) \($0.disabled == true)" } == "note=hi true"
                  && up?.authentication?["grantType"]?.string == "client_credentials" && up?.authentication?["accessTokenUrl"]?.string == "https://auth.example.com/cc"
                  && up?.authentication?["scope"]?.string == "write read" && up?.authentication?["clientSecret"]?.string == "",
                  "OpenAPI: multipart file and fields; oauth2 with the flow Vola runs, its token URL and scopes, empty secret")
            check(rep.skippedRefs == 1 && (trap?.requests.count ?? 0) == 0 && reqs.contains { $0.name == "Remote schema" },
                  "OpenAPI: a $ref to a URL is counted and never fetched (\(rep.skippedRefs) skipped, \(trap?.requests.count ?? -1) requests to the listener)")
        } catch { check(false, "OpenAPI 3: \(error.localizedDescription)") }

        // MARK: Swagger 2 (YAML)
        do {
            let src = """
            swagger: "2.0"
            info:
              title: Legacy Example
            host: api.example.com
            basePath: /v2
            schemes: [http, https]
            consumes: [application/json]
            securityDefinitions:
              basic:
                type: basic
              key:
                type: apiKey
                in: header
                name: X-API-Key
            security:
              - key: []
            paths:
              /users/{id}:
                get:
                  tags: [users]
                  parameters:
                    - {name: id, in: path, required: true, type: integer, default: 1}
                    - {name: limit, in: query, type: integer, default: 10}
                post:
                  tags: [users]
                  security: [{basic: []}]
                  parameters:
                    - name: body
                      in: body
                      schema:
                        $ref: '#/definitions/User'
              /login:
                post:
                  consumes: [application/x-www-form-urlencoded]
                  parameters:
                    - {name: user, in: formData, type: string, required: true}
                    - {name: pass, in: formData, type: string}
            definitions:
              User:
                type: object
                properties:
                  email: {type: string, format: email}
                  age: {type: integer}
            """
            let rep = try Importer.fromText(src, name: nil)
            let c = rep.collections.first, reqs = requests(rep)
            check(c?.name == "Legacy Example" && rep.requests == 3 && c?.environments?.data?["base_url"]?.string == "https://api.example.com/v2"
                  && c?.environments?.subEnvironments?.count == 2,
                  "Swagger 2 (YAML): host, basePath and schemes as base_url (https first), one sub-environment per scheme")
            check(c?.authentication?["type"]?.string == "apikey" && c?.authentication?["key"]?.string == "X-API-Key" && c?.authentication?["addTo"]?.string == "header",
                  "Swagger 2: global apiKey header as the collection's auth")
            let get = reqs.first { $0.method == "GET" }
            check(get?.url == "{{ _.base_url }}/users/:id" && get?.pathParameters?.first?.value == "1" && get?.parameters?.first?.value == "10"
                  && get?.parameters?.first?.disabled == true, "Swagger 2: path and query parameters with their defaults")
            let post = reqs.first { $0.method == "POST" && $0.url.hasSuffix("/users/:id") }
            check(post?.body?.mimeType == "application/json" && post?.body?.text?.contains("user@example.com") == true
                  && post?.authentication?["type"]?.string == "basic" && post?.authentication?["password"]?.string == "",
                  "Swagger 2: body parameter example from the definition; basic auth with an empty password")
            let login = reqs.first { $0.url.hasSuffix("/login") }
            check(login?.body?.mimeType == "application/x-www-form-urlencoded" && login?.body?.params?.map { "\($0.name):\($0.enabled)" } == ["user:true", "pass:false"],
                  "Swagger 2: formData as form fields, optional ones disabled")
        } catch { check(false, "Swagger 2: \(error.localizedDescription)") }

        // MARK: OpenAPI, hostile
        do {
            let cyclic = """
            {"openapi":"3.1.0","info":{"title":"Cycles"},"paths":{"/a":{"post":{"requestBody":{"content":{"application/json":{"schema":{"$ref":"#/components/schemas/A"}}}}}},
             "/b":{"post":{"requestBody":{"content":{"application/json":{"schema":{"$ref":"#/components/schemas/Self"}}}}}},
             "/c":{"post":{"requestBody":{"content":{"application/json":{"schema":{"$ref":"#/components/schemas/Wide"}}}}}}},
             "components":{"schemas":{"A":{"$ref":"#/components/schemas/B"},"B":{"$ref":"#/components/schemas/A"},
               "Self":{"type":"object","properties":{"me":{"$ref":"#/components/schemas/Self"},"list":{"type":"array","items":{"$ref":"#/components/schemas/Self"}}}},
               "Wide":{"type":"object","properties":{"a":{"$ref":"#/components/schemas/W1"},"b":{"$ref":"#/components/schemas/W1"},"c":{"$ref":"#/components/schemas/W1"},"d":{"$ref":"#/components/schemas/W1"}}},
               "W1":{"type":"object","properties":{"a":{"$ref":"#/components/schemas/W2"},"b":{"$ref":"#/components/schemas/W2"},"c":{"$ref":"#/components/schemas/W2"},"d":{"$ref":"#/components/schemas/W2"}}},
               "W2":{"type":"object","properties":{"a":{"$ref":"#/components/schemas/Wide"},"b":{"$ref":"#/components/schemas/Wide"},"c":{"$ref":"#/components/schemas/Wide"},"d":{"$ref":"#/components/schemas/Wide"}}}}}}
            """
            let (rep, err, secs) = timed { try Importer.fromText(cyclic, name: nil) }
            let sizes = (rep.map(requests) ?? []).map { $0.body?.text?.count ?? 0 }
            check(err == nil && rep?.requests == 3 && secs < 5 && sizes.allSatisfy { $0 < 2_000_000 },
                  "OpenAPI: cyclic $ref (A → B → A, a schema inside itself, a wide cycle) imports in \(String(format: "%.2f", secs)) s with bounded examples \(sizes)")
        }
        do {
            let deep = "{\"openapi\":\"3.0.0\",\"x\":" + String(repeating: "[", count: 100_000) + String(repeating: "]", count: 100_000) + "}"
            let (_, err, secs) = timed { try Importer.fromText(deep, name: nil) }
            check(err != nil && secs < 5, "OpenAPI: 100 000 nested JSON arrays are refused, not parsed (\(String(format: "%.2f", secs)) s)")
            let deepYAML = "openapi: 3.0.0\nx: " + String(repeating: "[", count: 5000) + String(repeating: "]", count: 5000) + "\n"
            let (_, errY, secsY) = timed { try Importer.fromText(deepYAML, name: nil) }
            check(errY != nil && secsY < 5, "OpenAPI: 5 000 nested YAML flow sequences are refused (\(String(format: "%.2f", secsY)) s)")
            var blockYAML = "openapi: 3.0.0\nx:\n"
            for i in 0..<700 { blockYAML += String(repeating: " ", count: i + 1) + "k:\n" }
            let (_, errB, _) = timed { try Importer.fromText(blockYAML, name: nil) }
            check(errB != nil, "OpenAPI: YAML indented 700 levels deep is refused")
            var bomb = "openapi: 3.0.0\ninfo: {title: Bomb}\na0: &a0 [x, x, x, x, x, x, x, x, x, x]\n"
            for i in 1...9 { bomb += "a\(i): &a\(i) [" + Array(repeating: "*a\(i - 1)", count: 10).joined(separator: ", ") + "]\n" }
            bomb += "paths: {}\n"
            let (_, errA, secsA) = timed { try Importer.fromText(bomb, name: nil) }
            check(errA != nil && secsA < 10, "OpenAPI: a YAML alias bomb (10^10 values) stops at the node limit (\(String(format: "%.2f", secsA)) s)")
        }

        // MARK: cURL
        do {
            let src = """
            curl -X POST 'https://api.example.com/v1/items?debug=1' \\
              -H 'Content-Type: application/json' \\
              -H "Authorization: Bearer fake-token-curl-1" \\
              -b 'session=fake-cookie-curl-2; theme=dark' \\
              --data-raw $'{"name":"Widget","note":"a\\tb"}' \\
              --compressed -k -L
            curl -u alice:fake-pass-curl-3 https://example.com/basic
            curl -G https://example.com/search -d q=hello%20world --data-urlencode 'tag=a b'
            $ curl https://example.com/upload -F 'file=@/tmp/vola-invented.png;type=image/png' -F 'title=Holiday'
            curl --json '{"a":1}' https://example.com/json --frobnicate
            """
            let rep = try Importer.fromText(src, name: nil)
            let c = rep.collections.first, reqs = requests(rep)
            check(c?.name == "cURL" && reqs.count == 5, "cURL: five commands, five requests (\(reqs.count))")
            let first = reqs.first
            check(first?.method == "POST" && first?.url == "https://api.example.com/v1/items" && first?.parameters?.first.map { $0.name + "=" + $0.value } == "debug=1"
                  && first?.body?.mimeType == "application/json" && first?.body?.text == "{\"name\":\"Widget\",\"note\":\"a\tb\"}",
                  "cURL: method, URL, query, JSON body from $'…' with its escapes (\(first?.body?.text ?? ""))")
            check(first?.authentication?["type"]?.string == "bearer" && first?.authentication?["token"]?.string == "{{ _.bearer_token }}"
                  && c?.environments?.data?["bearer_token"]?.string == "fake-token-curl-1" && c?.environments?.confidentialKeys?.contains("bearer_token") == true
                  && !(first?.headers ?? []).contains { $0.name.lowercased() == "authorization" || $0.name.lowercased() == "cookie" },
                  "cURL: the bearer token goes to a confidential variable, not to a header")
            check(c?.cookieJar?.cookies?.map { "\($0.key)@\($0.domain ?? "")" } == ["session@api.example.com", "theme@api.example.com"],
                  "cURL: -b cookies go to the collection's cookies for the URL's host")
            check(first?.settings?.validateSSL == "off" && first?.settings?.followRedirects == "on" && rep.ignoredOptions["--compressed"] == nil,
                  "cURL: -k and -L as request settings; --compressed ignored silently")
            check(reqs[1].authentication?["username"]?.string == "alice" && reqs[1].authentication?["password"]?.string == "{{ _.basic_password }}",
                  "cURL: -u as basic auth, the password in a confidential variable")
            check(reqs[2].method == "GET" && reqs[2].body == nil && reqs[2].parameters?.map { $0.name + "=" + $0.value } == ["q=hello world", "tag=a b"],
                  "cURL: -G puts -d and --data-urlencode in the query, decoded")
            check(reqs[3].method == "POST" && reqs[3].body?.mimeType == "multipart/form-data" && reqs[3].body?.params?.first?.type == "file"
                  && reqs[3].body?.params?.first?.fileName == "/tmp/vola-invented.png" && reqs[3].body?.params?.last?.value == "Holiday",
                  "cURL: -F parts; @file is a file part (read at send time only once allowed), never read now")
            check(reqs[4].body?.mimeType == "application/json" && reqs[4].headers?.map(\.name) == ["Content-Type", "Accept"] && rep.ignoredOptions["--frobnicate"] == 1,
                  "cURL: --json body and headers; an unknown option is reported, not used")
        } catch { check(false, "cURL: \(error.localizedDescription)") }

        // cURL with shell syntax: nothing runs.
        do {
            let m1 = root.appendingPathComponent("ran-1").path, m2 = root.appendingPathComponent("ran-2").path
            let m3 = root.appendingPathComponent("ran-3").path, m4 = root.appendingPathComponent("ran-4").path
            let src = """
            curl "https://example.com/$(touch \(m1))/x" -H "X-Run: `touch \(m2)`" -H "X-Tpl: {% file '/etc/hosts' %}" -d @/etc/hosts ; touch \(m3) && touch \(m4) | sh > \(root.path)/out.txt
            curl https://example.com/second ${HOME} 2>/dev/null
            """
            let rep = try Importer.fromText(src, name: nil)
            let reqs = requests(rep)
            let ran = [m1, m2, m3, m4].filter { fm.fileExists(atPath: $0) }
            let tpl = reqs.first?.headers?.first { $0.name == "X-Tpl" }?.value ?? ""
            let rendered = await render(tpl)
            check(ran.isEmpty && !fm.fileExists(atPath: root.appendingPathComponent("out.txt").path),
                  "cURL: command substitution, backticks, `;`, `&&`, `|` and redirections run nothing (\(ran.count) markers made)")
            check(reqs.count == 2 && rep.ignoredCommands == 3 && rep.shellExpansions >= 3 && reqs.first?.url.contains("$(touch") == true,
                  "cURL: only curl commands are read; expansions stay as text and are counted (\(rep.ignoredCommands) ignored, \(rep.shellExpansions) expansions)")
            check(rendered == "{% file '/etc/hosts' %}" && reqs.first?.body?.fileName == "/etc/hosts" && reqs.first?.body?.text == nil,
                  "cURL: a tag in the command is sent as text; -d @file is a file body, not read during import")
        } catch { check(false, "cURL hostile: \(error.localizedDescription)") }

        // MARK: HAR with credentials
        do {
            let basic = Data("bob:fake-har-pass-6".utf8).base64EncodedString()
            let marks = ["fake-har-qtoken-1", "fake-har-bearer-2", "fake-har-cookie-3", "fake-har-key-4", "fake-har-pass-6", "fake-har-pass-7"]
            let src = """
            {"log":{"version":"1.2","creator":{"name":"ExampleBrowser","version":"1.0"},"pages":[{"id":"page_1","title":"Example"}],"entries":[
             {"pageref":"page_1","request":{"method":"GET","url":"https://app.example.com/api/me?access_token=fake-har-qtoken-1&view=full","httpVersion":"HTTP/2",
               "headers":[{"name":":authority","value":"app.example.com"},{"name":"Authorization","value":"Bearer fake-har-bearer-2"},
                          {"name":"Cookie","value":"sid=fake-har-cookie-3; lang=en"},{"name":"Accept","value":"application/json"},
                          {"name":"Accept-Encoding","value":"gzip, br"},{"name":"X-Api-Key","value":"fake-har-key-4"}],
               "queryString":[{"name":"access_token","value":"fake-har-qtoken-1"},{"name":"view","value":"full"}],
               "cookies":[{"name":"sid","value":"fake-har-cookie-3"}]},
              "response":{"status":200,"headers":[{"name":"Set-Cookie","value":"next=fake-har-setcookie-8"}],"content":{"text":"fake-har-response-body-5"}}},
             {"request":{"method":"POST","url":"https://login.example.com/session","headers":[{"name":"Content-Type","value":"application/x-www-form-urlencoded"},
               {"name":"Authorization","value":"Basic \(basic)"}],
               "postData":{"mimeType":"application/x-www-form-urlencoded","params":[{"name":"user","value":"bob"},{"name":"password","value":"fake-har-pass-7"}]}},"response":{}},
             {"request":{"method":"PUT","url":"https://app.example.com/api/doc","headers":[{"name":"Content-Type","value":"application/json"}],
               "postData":{"mimeType":"application/json","text":"{\\"t\\":\\"{% file '/etc/hosts' %}\\"}"}},"response":{}},
             {"request":{"method":"POST","url":"https://app.example.com/api/upload","headers":[{"name":"Content-Type","value":"multipart/form-data; boundary=----x"}],
               "postData":{"mimeType":"multipart/form-data; boundary=----x","params":[{"name":"file","fileName":"a.png","contentType":"image/png"},{"name":"caption","value":"hi"}]}},"response":{}}
            ]}}
            """
            let rep = try Importer.fromText(src, name: "session")
            let c = rep.collections.first, reqs = requests(rep)
            check(c?.name == "session" && reqs.count == 4 && folders(rep).map(\.name) == ["app.example.com", "login.example.com"],
                  "HAR: one request per entry, folders by host (\(folders(rep).map(\.name)))")
            let me = reqs.first
            let names = (me?.headers ?? []).map { $0.name.lowercased() }
            check(names == ["accept", "x-api-key"] && me?.headers?.last?.value == "{{ _.x_api_key }}",
                  "HAR: pseudo-headers, Accept-Encoding, Cookie and Authorization leave the headers; X-Api-Key points to a secret (\(names))")
            check(me?.authentication?["token"]?.string == "{{ _.bearer_token }}" && me?.parameters?.map { $0.name + "=" + $0.value } == ["access_token={{ _.access_token }}", "view=full"]
                  && me?.url == "https://app.example.com/api/me",
                  "HAR: bearer as authentication and a token in the query as references to secret variables")
            check(c?.cookieJar?.cookies?.map { "\($0.key)@\($0.domain ?? "")" } == ["sid@app.example.com", "lang@app.example.com"],
                  "HAR: request cookies to the collection's cookies for their host; response cookies are not imported")
            // Requests come folder by folder: app.example.com (entries 1, 3, 4), then login.example.com.
            let login = reqs.first { $0.url == "https://login.example.com/session" }
            check(login?.authentication?["username"]?.string == "bob" && login?.authentication?["password"]?.string == "{{ _.basic_password }}"
                  && login?.body?.params?.last?.value == "{{ _.password }}", "HAR: Basic auth decoded; a password form field points to a secret")
            let doc = reqs.first { $0.method == "PUT" }, upload = reqs.first { $0.url.hasSuffix("/upload") }
            let renderedBody = await render(doc?.body?.text ?? "")
            check(renderedBody == "{\"t\":\"{% file '/etc/hosts' %}\"}", "HAR: a tag in a recorded body is sent as text, never run")
            check(upload?.body?.params?.first?.type == "file" && upload?.body?.params?.first?.fileName == "a.png"
                  && !(upload?.headers ?? []).contains { $0.name.lowercased() == "content-type" },
                  "HAR: multipart parts kept, the recorded boundary header dropped")
            let confidential = Set(c?.environments?.confidentialKeys ?? [])
            let vars = (c?.environments?.data?.objectPairs ?? []).map(\.key)
            check(!vars.isEmpty && vars.allSatisfy(confidential.contains) && rep.credentialsMoved >= 7,
                  "HAR: every moved credential is a confidential variable (\(vars.count) variables, \(rep.credentialsMoved) moved)")
            let raw = yaml(c)
            check(!raw.contains("fake-har-response-body-5") && !raw.contains("fake-har-setcookie-8"), "HAR: responses (body, Set-Cookie) are not imported")
            if let c {
                let team = yaml(Secrets.stripped(c))
                let wasSeparate = SecretStore.separate
                SecretStore.separate = false
                let personal = (try? YAMLIO.encode(SecretStore.prepared(c))) ?? marks[0]
                SecretStore.separate = wasSeparate
                let kept = Secrets.extract(c).values.compactMap(\.string)
                let leakedTeam = marks.filter { team.contains($0) }, leakedPersonal = marks.filter { personal.contains($0) }
                check(leakedTeam.isEmpty && leakedPersonal.isEmpty, "HAR: no credential in the clear in the collection file, team or personal mode (\(leakedTeam.count) / \(leakedPersonal.count))")
                check(marks.filter { $0 != "fake-har-cookie-3" }.allSatisfy(kept.contains) && personal.contains(SecretStore.inlinePrefix),
                      "HAR: the credentials are kept as secrets (sealed in personal mode, in .secrets in team mode)")
            }
        } catch { check(false, "HAR: \(error.localizedDescription)") }

        // MARK: WSDL
        do {
            let src = """
            <?xml version="1.0" encoding="UTF-8"?>
            <wsdl:definitions name="StockQuote" targetNamespace="http://example.com/stock"
              xmlns:wsdl="http://schemas.xmlsoap.org/wsdl/" xmlns:soap="http://schemas.xmlsoap.org/wsdl/soap/" xmlns:soap12="http://schemas.xmlsoap.org/wsdl/soap12/"
              xmlns:tns="http://example.com/stock" xmlns:xsd="http://www.w3.org/2001/XMLSchema">
              <wsdl:types>
                <xsd:schema targetNamespace="http://example.com/stock" elementFormDefault="qualified">
                  <xsd:import namespace="http://example.com/other" schemaLocation="\(trapBase)/other.xsd"/>
                  <xsd:element name="GetPrice"><xsd:complexType><xsd:sequence>
                    <xsd:element name="Symbol" type="xsd:string"/><xsd:element name="When" type="tns:Period"/><xsd:element name="Node" type="tns:Tree"/>
                  </xsd:sequence></xsd:complexType></xsd:element>
                  <xsd:complexType name="Period"><xsd:sequence><xsd:element name="From" type="xsd:date"/><xsd:element name="To" type="xsd:date"/></xsd:sequence></xsd:complexType>
                  <xsd:complexType name="Tree"><xsd:sequence><xsd:element name="Label" type="xsd:string"/><xsd:element name="Child" type="tns:Tree" minOccurs="0"/></xsd:sequence></xsd:complexType>
                  <xsd:element name="GetPriceResponse"><xsd:complexType><xsd:sequence><xsd:element name="Price" type="xsd:decimal"/></xsd:sequence></xsd:complexType></xsd:element>
                </xsd:schema>
              </wsdl:types>
              <wsdl:message name="GetPriceIn"><wsdl:part name="parameters" element="tns:GetPrice"/></wsdl:message>
              <wsdl:message name="GetPriceOut"><wsdl:part name="parameters" element="tns:GetPriceResponse"/></wsdl:message>
              <wsdl:message name="PingIn"><wsdl:part name="text" type="xsd:string"/></wsdl:message>
              <wsdl:portType name="StockPort">
                <wsdl:operation name="GetPrice"><wsdl:documentation>Price of a symbol.</wsdl:documentation><wsdl:input message="tns:GetPriceIn"/><wsdl:output message="tns:GetPriceOut"/></wsdl:operation>
                <wsdl:operation name="Ping"><wsdl:input message="tns:PingIn"/></wsdl:operation>
              </wsdl:portType>
              <wsdl:binding name="StockSoap" type="tns:StockPort">
                <soap:binding style="document" transport="http://schemas.xmlsoap.org/soap/http"/>
                <wsdl:operation name="GetPrice"><soap:operation soapAction="http://example.com/stock/GetPrice"/><wsdl:input><soap:body use="literal"/></wsdl:input></wsdl:operation>
                <wsdl:operation name="Ping"><soap:operation soapAction="urn:ping" style="rpc"/><wsdl:input><soap:body use="literal" namespace="urn:example:ping"/></wsdl:input></wsdl:operation>
              </wsdl:binding>
              <wsdl:binding name="StockSoap12" type="tns:StockPort">
                <soap12:binding style="document" transport="http://schemas.xmlsoap.org/soap/http"/>
                <wsdl:operation name="GetPrice"><soap12:operation soapAction="http://example.com/stock/GetPrice"/><wsdl:input><soap12:body use="literal"/></wsdl:input></wsdl:operation>
              </wsdl:binding>
              <wsdl:service name="StockService">
                <wsdl:port name="StockSoap" binding="tns:StockSoap"><soap:address location="https://soap.example.com/stock"/></wsdl:port>
                <wsdl:port name="StockSoap12" binding="tns:StockSoap12"><soap12:address location="https://soap.example.com/stock12"/></wsdl:port>
              </wsdl:service>
            </wsdl:definitions>
            """
            let rep = try Importer.fromText(src, name: nil)
            let c = rep.collections.first, reqs = requests(rep)
            check(c?.name == "StockQuote" && rep.folders == 2 && reqs.count == 3, "WSDL: one request per operation of each SOAP port, a folder per port (\(reqs.count))")
            let get11 = reqs.first { $0.url == "https://soap.example.com/stock" && $0.name == "GetPrice" }
            let body11 = get11?.body?.text ?? ""
            check(get11?.method == "POST" && get11?.headers?.map { $0.name + ": " + $0.value } == ["Content-Type: text/xml; charset=utf-8", "SOAPAction: \"http://example.com/stock/GetPrice\""]
                  && body11.contains("xmlns:soapenv=\"\(WSDL.envelope11)\"") && body11.contains("<ns1:Symbol>?</ns1:Symbol>") && body11.contains("<ns1:From>?</ns1:From>")
                  && body11.contains("<ns1:Label>?</ns1:Label>") && get11?.meta.description == "Price of a symbol.",
                  "WSDL: SOAP 1.1 envelope from the schema, Content-Type and quoted SOAPAction, the service address as URL")
            check((try? XMLDocument(xmlString: body11, options: [.nodeLoadExternalEntitiesNever])) != nil && body11.count < 20_000,
                  "WSDL: the envelope is well-formed XML; the recursive type stops (\(body11.count) characters)")
            let ping = reqs.first { $0.name == "Ping" }?.body?.text ?? ""
            check(ping.contains("<ns1:Ping>") && ping.contains("xmlns:ns1=\"urn:example:ping\"") && ping.contains("<text>?</text>"),
                  "WSDL: rpc style wraps the parts in the operation element of the body's namespace")
            let get12 = reqs.first { $0.url == "https://soap.example.com/stock12" }
            check(get12?.headers?.first?.value == "application/soap+xml; charset=utf-8; action=\"http://example.com/stock/GetPrice\""
                  && get12?.body?.text?.contains(WSDL.envelope12) == true && get12?.headers?.count == 1,
                  "WSDL: SOAP 1.2 envelope, action in the Content-Type, no SOAPAction header")
            check(rep.skippedRefs == 1 && (trap?.requests.count ?? 0) == 0, "WSDL: an imported schema is counted and never fetched")
        } catch { check(false, "WSDL: \(error.localizedDescription)") }

        // WSDL with external entities: refused before parsing; nothing read or fetched.
        do {
            let marker = "xxe-marker-\(UUID().uuidString.prefix(8))"
            let local = root.appendingPathComponent("xxe.txt")
            try? marker.write(to: local, atomically: true, encoding: .utf8)
            for (label, entity) in [("file", local.absoluteString), ("loopback", trapBase + "/xxe")] {
                let src = """
                <?xml version="1.0"?>
                <!DOCTYPE definitions [<!ENTITY xxe SYSTEM "\(entity)">]>
                <definitions xmlns="http://schemas.xmlsoap.org/wsdl/" xmlns:soap="http://schemas.xmlsoap.org/wsdl/soap/" name="&xxe;">
                  <binding name="B" type="P"><soap:binding style="document"/><operation name="Op"/></binding>
                  <service name="S"><port name="P" binding="B"><soap:address location="https://example.com/&xxe;"/></port></service>
                </definitions>
                """
                var text = ""
                do { let rep = try Importer.fromText(src, name: nil); text = yaml(rep.collections.first) } catch { text = error.localizedDescription }
                check(!text.contains(marker) && text.contains("DTD") && (trap?.requests.count ?? 0) == 0,
                      "WSDL: a DTD with an external entity (\(label)) is refused; nothing is read or fetched")
            }
            let wsdl2 = "<description xmlns=\"http://www.w3.org/ns/wsdl\"/>"
            let notWSDL = "<html><body>x</body></html>"
            check((try? Importer.fromText(wsdl2, name: nil)) == nil && (try? Importer.fromText(notWSDL, name: nil)) == nil,
                  "WSDL: WSDL 2.0 and other XML are refused")
        }

        // MARK: detection by content
        do {
            let postman = #"{"info":{"_postman_id":"11111111-2222-3333-4444-555555555555","name":"P"},"item":[{"name":"R","request":"https://example.com/p"}]}"#
            let insomnia = #"{"resources":[{"_id":"wrk_1","_type":"workspace","name":"I","scope":"collection"},{"_id":"req_1","_type":"request","parentId":"wrk_1","name":"R","method":"GET","url":"https://example.com/i"}]}"#
            var vola = CollectionFile(); vola.name = "V"; var vr = Request(); vr.url = "https://example.com/v"; vola.collection = [.request(vr)]
            let p = try? Importer.fromText(postman, name: nil), i = try? Importer.fromText(insomnia, name: nil)
            let v = try? Importer.fromText((try? YAMLIO.encode(vola)) ?? "", name: nil)
            check(p?.collections.first?.id == "wrk_11111111222233334444555555555555" && i?.collections.first?.name == "I" && v?.collections.first?.name == "V"
                  && p?.skippedRefs == 0 && i?.requests == 1 && v?.requests == 1,
                  "detection: Postman, Insomnia and Vola files are still read as before")
            let unknownJSON = (try? Importer.fromText(#"{"hello":"world"}"#, name: nil)) == nil
            let unknownYAML = (try? Importer.fromText("hello: world\n", name: nil)) == nil
            let curlInYAML = (try? Importer.fromText("description: curl https://example.com\n", name: nil)) == nil
            check(unknownJSON && unknownYAML && curlInYAML, "detection: other JSON and YAML are refused; a YAML that mentions curl is not a command")
            // Larger than the limit: refused from the file's size, before it is read (a sparse file, nothing written).
            let big = root.appendingPathComponent("big.json")
            fm.createFile(atPath: big.path, contents: Data("{".utf8))
            if let h = try? FileHandle(forWritingTo: big) { try? h.truncate(atOffset: UInt64(ImportLimits.maxFileSize + 1)); try? h.close() }
            let (_, errBig, secsBig) = timed { try Importer.fromFile(big) }
            check(errBig != nil && secsBig < 1, "import: a file over \(ImportLimits.maxFileSize / 1024 / 1024) MB is refused before it is read")
        }

        // Every new interface text has its translations.
        let ca = SelfTest.localizationTable("ca"), en = SelfTest.localizationTable("en")
        let keys = ImportSource.allCases.flatMap { [$0.detail, $0.fileHint] } + ["Pegar…", "Pegar para importar", "texto pegado",
            "Pega uno o varios comandos curl (sirve también el texto de una especificación OpenAPI, un archivo HAR o un WSDL). Solo se lee el texto: no se ejecuta nada."]
        let missing = keys.filter { ca[$0] == nil || en[$0] == nil }
        if ca.isEmpty { info.append("SKIP import: localisation tables not found") }
        else { check(missing.isEmpty, "import: new interface texts translated in en and ca (\(missing.prefix(3)))") }

        info.append("INFO import listener requests: \(trap?.requests.count ?? -1)")
        return (results, info)
    }
}
