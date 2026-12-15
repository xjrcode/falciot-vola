import Foundation

/// GraphQL modules (GraphQLModules.swift): the file (round trip, files written before, what an older build leaves),
/// the conversion of loose GraphQL requests (several URLs, mixed folders, a folder that becomes the module, ids, order,
/// the authentication and headers rule, idempotence, the request sent identical before and after, persisted like any
/// migration, nothing written by a read-only model), creating and moving, a URL change reaching every operation, the
/// operation's kind, the exporters, MCP, the demo collection, and the schema loaded once per run against a loopback
/// server (again after a URL change; never in read-only; a failure keeps the schema). Every host and name is
/// invented; files only in `<folder>/modules-<uuid>`, removed afterwards; network only to 127.0.0.1; the settings of
/// the test profile are put back as they were.
enum SelfTestModules {
    struct Result: Sendable { let ok: Bool; let what: String }

    static let shop = "https://shop.example.test/graphql"
    static let books = "https://books.example.test/graphql"
    static let stock = "{{ _.stock_url }}"

    // MARK: building blocks

    static func gql(_ id: String, _ name: String, url: String, query: String, sort: Double, operationName: String? = nil) -> Request {
        var r = Request()
        r.meta = Meta(id: id, description: nil, sortKey: Num(sort))
        r.name = name
        r.method = "POST"
        r.url = url
        let op = operationName.map { ",\"operationName\":\"\($0)\"" } ?? ""
        let q = query.replacingOccurrences(of: "\"", with: "\\\"")
        r.body = RequestBody(mimeType: GraphQL.mime, text: "{\"query\":\"\(q)\",\"variables\":{}\(op)}")
        r.headers = [KV(name: "Content-Type", value: "application/json")]
        r.authentication = .object([])
        return r
    }

    static func get(_ id: String, _ name: String, url: String, sort: Double) -> Request {
        var r = Request()
        r.meta = Meta(id: id, description: nil, sortKey: Num(sort))
        r.name = name; r.url = url; r.authentication = .object([])
        return r
    }

    static func bearer(_ token: String) -> JSONValue {
        .object([KeyVal(key: "type", value: .string("bearer")), KeyVal(key: "token", value: .string(token))])
    }

    static func folder(_ id: String, _ name: String, sort: Double, _ kids: [Item]) -> Folder {
        var f = Folder()
        f.meta = Meta(id: id, description: nil, sortKey: Num(sort))
        f.name = name
        f.children = kids
        return f
    }

    /// A Bookshop collection written before modules: loose GraphQL requests of three URLs at the root, in a mixed
    /// folder and in a folder (with a sub-folder) that holds only GraphQL requests of one URL.
    static func legacy() -> CollectionFile {
        var a1 = gql("req_gqlshop01", "Products", url: shop, query: "query Products { products { id } }", sort: 1)
        a1.authentication = bearer("invented-shop-token")
        a1.headers = [KV(name: "Content-Type", value: "application/json"), KV(name: "X-Tenant", value: "bookshop")]
        var a2 = gql("req_gqlshop02", "Add to cart", url: shop, query: "mutation Add { addToCart(id: 1) { id } }", sort: 3)
        a2.authentication = bearer("invented-shop-token")
        a2.headers = [KV(name: "Content-Type", value: "application/json"), KV(name: "X-Tenant", value: "bookshop"), KV(name: "X-Debug", value: "1")]
        let b1 = gql("req_gqlbook01", "Authors", url: books, query: "{ authors { name } }", sort: 2)
        let health = get("req_health001", "Health", url: "https://shop.example.test/health", sort: 0)
        var a3 = gql("req_gqlshop03", "Orders", url: shop, query: "subscription Orders { orderPlaced { id } }", sort: 2)
        a3.authentication = .object([KeyVal(key: "type", value: .string("basic")), KeyVal(key: "username", value: .string("ana")), KeyVal(key: "password", value: .string("invented-pass"))])
        let list = get("req_orders001", "List orders", url: "https://shop.example.test/orders", sort: 1)
        var mixed = folder("fld_mixed0001", "Orders", sort: 4, [.request(list), .request(a3)])
        mixed.headers = [KV(name: "X-Area", value: "orders")]
        let c1 = gql("req_gqlstock1", "Stock", url: stock, query: "query { stock { sku } }", sort: 1)
        let c2 = gql("req_gqlstock2", "Restock", url: stock, query: "mutation { restock(sku: \"a\") { sku } }", sort: 2)
        let sub = folder("fld_stocksub1", "Writes", sort: 2, [.request(c2)])
        var only = folder("fld_stock0001", "Stock API", sort: 5, [.request(c1), .folder(sub)])
        only.headers = [KV(name: "X-Warehouse", value: "north")]
        var c = CollectionFile()
        c.name = "Bookshop"
        c.meta = Meta(id: "wrk_modules01", description: nil, sortKey: nil)
        c.environments = Environments()
        c.environments?.data = .object([KeyVal(key: "stock_url", value: .string("https://stock.example.test/graphql"))])
        c.collection = [.request(health), .request(a1), .request(b1), .request(a2), .folder(mixed), .folder(only)]
        return c
    }

    @MainActor
    static func run(folder: URL) async -> (results: [Result], info: [String]) {
        var results: [Result] = [], info: [String] = []
        func check(_ ok: Bool, _ what: String) { results.append(Result(ok: ok, what: what)) }
        let dir = folder.appendingPathComponent("modules-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let saved = SettingsStore.load()

        fileChecks(check)
        await conversionChecks(dir, check)
        kindChecks(check)
        await editingChecks(dir, check)
        await exportChecks(dir, check)
        await mcpChecks(dir, check)
        await demoChecks(dir, check)
        if let server = LoopbackHTTP.start(document: schemaDocument) {
            await schemaChecks(dir, server: server, check)
            server.stop()
        } else {
            check(false, "modules: start a loopback server")
        }
        SettingsStore.save(saved)
        info.append("INFO modules: \(results.filter(\.ok).count) of \(results.count) checks passed")
        // Credentials another app left encrypted: typed once, on the module.
        do {
            func key(_ n: String, _ v: String) -> JSONValue {
                .object([KeyVal(key: "type", value: .string("apikey")), KeyVal(key: "key", value: .string(n)), KeyVal(key: "value", value: .string(v))])
            }
            let sealed = EncryptedValue.importedPrefix
            func ops(_ auths: [JSONValue]) -> [Item] {
                auths.enumerated().map { i, a in
                    var r = gql("req_sealed0\(i)", "Op \(i)", url: shop, query: "query Q\(i) { books { id } }", sort: Double(i + 1))
                    r.authentication = a
                    return Item.request(r)
                }
            }
            func module(_ f: CollectionFile) -> Folder? {
                for it in f.collection ?? [] { if case .folder(let x) = it, x.isGraphQLModule { return x } }
                return nil
            }
            func inherits(_ f: Folder?) -> Bool {
                (f?.children ?? []).allSatisfy { if case .request(let r) = $0 { return r.authentication?.isEmptyObject == true }; return true }
            }
            var all = CollectionFile(); all.collection = ops([key(sealed + "aaa", sealed + "bbb"), key(sealed + "ccc", sealed + "ddd"), key(sealed + "eee", sealed + "fff")])
            let c1 = Modules.converted(all)
            let m1 = module(c1)
            check(m1?.authentication?["type"]?.string == "apikey" && inherits(m1) && Modules.converted(c1) == c1,
                  "modules: operations whose credentials came encrypted by another app give the module one credential to type; a second run changes nothing")
            var mixed = CollectionFile(); mixed.collection = ops([key(sealed + "aaa", sealed + "bbb"), key("X-Shop-Token", "invented-token"), key(sealed + "eee", sealed + "fff")])
            let m2 = module(Modules.converted(mixed))
            check(m2?.authentication == key("X-Shop-Token", "invented-token") && inherits(m2),
                  "modules: the one readable credential among unreadable ones of the same type becomes the module's")
            var other = CollectionFile(); other.collection = ops([key(sealed + "aaa", sealed + "bbb"), bearer("invented-token")])
            let m3 = module(Modules.converted(other))
            var two = CollectionFile(); two.collection = ops([key("X-Shop-Token", "one"), key("X-Shop-Token", "two"), key(sealed + "aaa", sealed + "bbb")])
            let m4 = module(Modules.converted(two))
            check(m3 != nil && m3?.authentication == nil && !inherits(m3) && m4 != nil && m4?.authentication == nil && !inherits(m4),
                  "modules: credentials of another type, or two different readable ones, stay on their operations")
            // A module made by an earlier build, its operations still with their own unreadable credentials: on load.
            var old = Folder(); old.name = "Bookshop GraphQL"; old.module = FolderModule(kind: FolderModule.graphQL, url: shop)
            old.children = ops([key(sealed + "aaa", sealed + "bbb"), key(sealed + "ccc", sealed + "ddd")])
            var had = CollectionFile(); had.collection = [.folder(old)]
            let m5 = module(Modules.converted(had))
            var typed = had; Modules.convert(&typed, foldersBecomeModules: false)
            check(m5?.authentication?["type"]?.string == "apikey" && inherits(m5) && typed == had,
                  "modules: a module that already exists gets its operations' shared credential when the collection is loaded, not while it is edited")
        }
        // Variables another app wrote as text.
        do {
            var asText = gql("req_vartext01", "Books", url: shop, query: "query Books($first: Int!) { books(first: $first) { id } }", sort: 1)
            asText.body?.text = #"{"query":"query Books($first: Int!) { books(first: $first) { id } }","variables":"{\n\t\"first\": 10,\n\t\"q\": \"status:OPEN\"\n}"}"#
            var templ = gql("req_vartext02", "Tagged", url: shop, query: "query T { books { id } }", sort: 2)
            let tagged = #"{"query":"query T { books { id } }","variables":"{ \"first\": {{ _.n }} }"}"#
            templ.body?.text = tagged
            var f = CollectionFile(); f.collection = [.request(asText), .request(templ)]
            let c = Modules.converted(f)
            func body(_ id: String) -> JSONValue? { (c.collection ?? []).find(id).flatMap { if case .request(let r) = $0 { return try? OrderedJSON.parse(r.body?.text ?? "") }; return nil } }
            let vars = body("req_vartext01")?["variables"]
            let kept: Bool = { if case .request(let r)? = (c.collection ?? []).find("req_vartext02") { return r.body?.text == tagged }; return false }()
            check(vars?["first"] == .int(10) && vars?["q"]?.string == "status:OPEN" && kept && Modules.converted(c) == c
                  && GraphQL.objectVariables(.string("")) == .object([]) && GraphQL.objectVariables(.object([])) == nil,
                  "modules: variables written as text become the object they are on load and import; text that is not JSON (a template) is left alone")
        }
        return (results, info)
    }

    // MARK: the file

    static func fileChecks(_ check: (Bool, String) -> Void) {
        let converted = Modules.converted(legacy())
        let text = YAMLIO.encode2(converted)
        let back = try? YAMLIO.decode(text)
        check(back == converted && back.map(YAMLIO.encode2) == text,
              "modules file: a collection with modules is read back the same and written back byte for byte")
        check(text.contains("    module:\n      kind: graphql\n      url: https://shop.example.test/graphql\n")
              && text.contains("  module:\n    kind: graphql\n    url: '{{ _.stock_url }}'\n"),
              "modules file: `module:` with kind and url, under the folder's meta (templates kept as written)")
        // Every operation still carries the URL, where a build without modules reads it.
        let ops = (converted.collection ?? []).allRequests.filter(GraphQL.isGraphQL)
        check(ops.count == 6 && ops.allSatisfy { r in Modules.module(holding: r.id, in: converted.collection ?? [])?.module?.url == r.url },
              "modules file: each operation also carries its module's URL (for builds without modules)")
        // Files written before modules: read and written back byte for byte (no GraphQL in them: nothing to convert).
        let old = try? YAMLIO.decode(SelfTestGroups.golden)
        check(old.map { YAMLIO.encode2(Modules.converted($0)) } == SelfTestGroups.golden,
              "modules file: a file written before modules, without GraphQL requests, is read and written back byte for byte")
        // What an older build does: it does not know `module`, drops it when it saves; opened again, the same modules
        // come back, with the same ids, URLs, authentication and headers.
        let stripped = text.components(separatedBy: "\n").reduce(into: (lines: [String](), skip: "")) { acc, line in
            if !acc.skip.isEmpty, line.hasPrefix(acc.skip + " ") { return }
            acc.skip = ""
            if line.trimmingCharacters(in: .whitespaces) == "module:" { acc.skip = String(line.prefix { $0 == " " }); return }
            acc.lines.append(line)
        }.lines.joined(separator: "\n")
        let oldBuild = try? YAMLIO.decode(stripped)
        check(!stripped.contains("module:") && oldBuild != nil && oldBuild.map { Modules.all($0.collection ?? []).isEmpty } == true,
              "modules file: without `module` (as a build without modules saves it) the file reads as plain folders of GraphQL requests")
        let again = oldBuild.map { Modules.converted($0) }
        check(again == converted, "modules file: opened again, the folders an older build saved become the same modules (ids, URLs, auth, headers)")
        // A module of a kind this build does not know is kept and written back; it is a plain folder here.
        let other = text.replacingOccurrences(of: "kind: graphql\n", with: "kind: ledger\n")
        let o = try? YAMLIO.decode(other)
        check(other != text && o.map(YAMLIO.encode2) == other && o.map { Modules.all($0.collection ?? []).count } == 0,
              "modules file: a module of another kind is kept as written and is not a GraphQL module")
        let bad = text.replacingOccurrences(of: "  module:\n    kind: graphql\n    url: '{{ _.stock_url }}'\n", with: "  module: oops\n")
        let b = try? YAMLIO.decode(bad)
        check(bad != text && b != nil && b.map { Modules.all($0.collection ?? []).count } == 3, "modules file: a hand-edited module of another shape reads as none; the rest of the file is read")
    }

    // MARK: conversion

    @MainActor
    static func conversionChecks(_ dir: URL, _ check: (Bool, String) -> Void) async {
        let before = legacy()
        let after = Modules.converted(before)
        let root = after.collection ?? []
        let mods = Modules.all(root)
        let shopRoot = root.compactMap { if case .folder(let f) = $0, f.isGraphQLModule, f.module?.url == shop { return f }; return nil }.first
        let booksRoot = root.compactMap { if case .folder(let f) = $0, f.isGraphQLModule, f.module?.url == books { return f }; return nil }.first
        check(mods.count == 4 && shopRoot != nil && booksRoot != nil,
              "modules conversion: one module per URL and level (root: shop and books; the mixed folder: shop; the GraphQL-only folder) (\(mods.map { $0.name }))")
        // Order: the module takes its first request's place; the requests keep theirs.
        let names = root.sortedForDisplay.map { it -> String in
            switch it { case .request(let r): return r.name; case .folder(let f): return f.name; case .other: return "?" }
        }
        check(names == ["Health", "shop.example.test", "books.example.test", "Orders", "Stock API"]
              && (shopRoot?.children ?? []).sortedForDisplay.map(\.id) == ["req_gqlshop01", "req_gqlshop02"],
              "modules conversion: each module where its first request was, its requests in their order (\(names))")
        // Every id kept, nothing lost.
        let ids = Set(before.collection?.allRequests.map(\.id) ?? []), idsAfter = Set(after.collection?.allRequests.map(\.id) ?? [])
        check(ids == idsAfter && ids.count == 8, "modules conversion: every request kept with its id (\(idsAfter.count))")
        // The mixed folder keeps its other request; its GraphQL request goes into a module inside it.
        if case .folder(let mixed)? = root.find("fld_mixed0001") {
            let inner = Modules.all(mixed.children ?? [])
            check(!mixed.isGraphQLModule && (mixed.children ?? []).contains { $0.id == "req_orders001" } && inner.count == 1
                  && Modules.module(holding: "req_gqlshop03", in: root)?.id == inner.first?.id,
                  "modules conversion: in a mixed folder the GraphQL request goes into a module inside it; the rest stays")
        } else { check(false, "modules conversion: the mixed folder is kept") }
        // A folder that holds only GraphQL requests of one URL (with a sub-folder) becomes the module itself.
        if case .folder(let only)? = root.find("fld_stock0001") {
            check(only.isGraphQLModule && only.module?.url == stock && only.headers?.first?.name == "X-Warehouse"
                  && Modules.module(holding: "req_gqlstock2", in: root)?.id == "fld_stock0001",
                  "modules conversion: a folder of GraphQL requests of one URL becomes the module, its sub-folder kept")
        } else { check(false, "modules conversion: the GraphQL-only folder") }
        // Authentication and headers: what every request carries the same moves up; the rest stays.
        let a1 = after.collection?.allRequests.first { $0.id == "req_gqlshop01" }, a2 = after.collection?.allRequests.first { $0.id == "req_gqlshop02" }
        let a3 = after.collection?.allRequests.first { $0.id == "req_gqlshop03" }
        check(shopRoot?.authentication == bearer("invented-shop-token") && a1?.authentication == .object([]) && a2?.authentication == .object([])
              && (shopRoot?.headers ?? []).map(\.name) == ["Content-Type", "X-Tenant"]
              && a1?.headers == nil && a2?.headers?.map(\.name) == ["X-Debug"],
              "modules conversion: the shared authentication and headers move into the module, X-Debug stays on its request")
        let mixedModule = Modules.module(holding: "req_gqlshop03", in: root)
        check(mixedModule?.authentication?["type"]?.string == "basic" && a3?.authentication == .object([]) && booksRoot?.authentication == nil,
              "modules conversion: a module with one request takes its authentication; a module whose requests have none gets none")
        // A group whose requests use `{% request %}` (which reads the request's own headers) keeps its headers.
        var t1 = gql("req_tag00001", "T1", url: books, query: "{ a }", sort: 0), t2 = gql("req_tag00002", "T2", url: books, query: "{ b }", sort: 1)
        t1.headers = [KV(name: "X-Tenant", value: "bookshop"), KV(name: "X-Echo", value: "{% request 'header', 'X-Tenant' %}")]
        t2.headers = [KV(name: "X-Tenant", value: "bookshop")]
        var tagged = CollectionFile(); tagged.collection = [.request(t1), .request(t2)]
        let taggedAfter = Modules.converted(tagged)
        check(Modules.all(taggedAfter.collection ?? []).first.map { ($0.headers ?? []).isEmpty } == true
              && taggedAfter.collection?.allRequests.allSatisfy { ($0.headers ?? []).contains { $0.name == "X-Tenant" } } == true,
              "modules conversion: requests that use {% request %} keep their headers (nothing moves into the module)")
        // Deterministic and idempotent.
        var twice = after
        let moved = Modules.convert(&twice)
        check(Modules.converted(before) == after && twice == after && moved == 0,
              "modules conversion: the same input gives the same modules (ids included); a second run changes nothing")

        // The request sent is identical: URL, method, every header (authentication included) and body.
        let m0 = AppModel(readOnly: true), m1 = AppModel(readOnly: true)
        m0.docs = [CollectionDoc(file: before, url: dir.appendingPathComponent("before.yaml"))]
        m1.docs = [CollectionDoc(file: after, url: dir.appendingPathComponent("after.yaml"))]
        var same = 0, diff: [String] = []
        for id in ids.sorted() {
            guard let b0 = m0.builder(for: id), let b1 = m1.builder(for: id),
                  let p0 = try? await b0.build(oauth: OAuth2Client()), let p1 = try? await b1.build(oauth: OAuth2Client()) else { diff.append(id + " not built"); continue }
            let u0 = p0.urlRequest, u1 = p1.urlRequest
            if u0.url == u1.url && u0.httpMethod == u1.httpMethod && u0.allHTTPHeaderFields == u1.allHTTPHeaderFields && u0.httpBody == u1.httpBody { same += 1 }
            else { diff.append("\(id): \(u0.allHTTPHeaderFields ?? [:]) vs \(u1.allHTTPHeaderFields ?? [:])") }
        }
        check(same == ids.count, "modules conversion: every request sends exactly the same (URL, method, headers, authentication, body) before and after (\(same) of \(ids.count); \(diff))")

        // Persisted as any migration: a writable model saves it; the secrets keep their value; read-only writes nothing.
        let data = dir.appendingPathComponent("data", isDirectory: true)
        try? FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        let file = data.appendingPathComponent("bookshop.yaml")
        let original = YAMLIO.encode2(before)
        try? original.write(to: file, atomically: true, encoding: .utf8)
        let ro = AppModel(readOnly: true)
        ro.load(folder: data)
        let roText = try? String(contentsOf: file, encoding: .utf8)
        check(roText == original && Modules.all(ro.docs.first?.file.collection ?? []).count == 4,
              "modules conversion: a read-only model shows the modules and writes nothing")
        let w = AppModel(readOnly: false)
        w.settings.dataFolder = data.path
        w.load(folder: data)
        w.flushSaves()
        let written = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        let reread = FolderStore.load(folder: data).docs.first?.file
        let token = reread.flatMap { Modules.all($0.collection ?? []).first { $0.module?.url == shop && $0.authentication != nil }?.authentication?["token"]?.string }
        check(written.contains("module:\n") && reread.map { Modules.converted($0) == $0 } == true && token == "invented-shop-token",
              "modules conversion: a writable model saves the converted file once (opened again, nothing to convert; the token keeps its value)")
    }

    // MARK: the operation's kind

    static func kindChecks(_ check: (Bool, String) -> Void) {
        func k(_ q: String, _ name: String? = nil) -> String { GraphQL.operationKind(query: q, operationName: name)?.rawValue ?? "-" }
        let cases: [(String, String?, String)] = [
            ("{ books { id } }", nil, "query"), ("query Q { a }", nil, "query"), ("mutation M { a }", nil, "mutation"),
            ("subscription { a }", nil, "subscription"), ("fragment F on X { a }\nmutation { b { ...F } }", nil, "mutation"),
            ("query A { a } mutation B { b }", "B", "mutation"), ("query A { a } mutation B { b }", nil, "-"),
            ("query A { a } mutation B { b }", "C", "-"), ("", nil, "-"), ("# mutation\n{ a }", nil, "query"),
            ("query Q($x: String = \"{\") { a(x: $x) }", nil, "query"), ("mutation($id: ID!) { del(id: $id) { ok } }", nil, "mutation"),
            ("subscription S { a(t: {{ _.topic }}) }", nil, "subscription"),
        ]
        let bad = cases.filter { k($0.0, $0.1) != $0.2 }.map { "\($0.0) → \(k($0.0, $0.1))" }
        check(bad.isEmpty, "modules kind: query, mutation, subscription read from the document, by operationName when there are several (\(bad))")
        let named = gql("req_kind0001", "K", url: shop, query: "query A { a } mutation B { b }", sort: 0, operationName: "B")
        var template = named
        template.body?.text = "{\"query\":\"mutation { a(id: {{ _.id }}) }\",\"variables\":{{ _.vars }}}"
        check(GraphQL.operationKind(named) == .mutation && GraphQL.operationKind(template) == .mutation,
              "modules kind: from the body's operationName, and from a body that is not JSON (a template where a value goes)")
        let badges = [gql("q", "q", url: shop, query: "{ a }", sort: 0), gql("m", "m", url: shop, query: "mutation { a }", sort: 0),
                      gql("s", "s", url: shop, query: "subscription { a }", sort: 0), gql("n", "n", url: shop, query: "", sort: 0)]
            .map { shortMethod(GraphQL.displayMethod($0)) }
        check(badges == ["QRY", "MUT", "SUB", "GQL"], "modules kind: the sidebar badges QRY, MUT, SUB and the neutral GQL (\(badges))")
    }

    // MARK: creating, moving, a URL change

    @MainActor
    static func editingChecks(_ dir: URL, _ check: (Bool, String) -> Void) async {
        let data = dir.appendingPathComponent("edit", isDirectory: true)
        try? FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        let m = AppModel(readOnly: false)
        m.settings.dataFolder = data.path
        let d = CollectionDoc(file: Modules.converted(legacy()), url: data.appendingPathComponent("bookshop.yaml"))
        m.docs = [d]
        let items = { d.file.collection ?? [] }
        guard let shopModule = Modules.module(holding: "req_gqlshop01", in: items()), let booksModule = Modules.module(holding: "req_gqlbook01", in: items()) else {
            check(false, "modules editing: the converted collection"); return
        }
        // New request and new folder inside a module.
        m.addRequest(in: d.id, parent: shopModule.id)
        let made = m.selectedRequestID.flatMap { m.request($0) }
        check(made.map { GraphQL.isGraphQL($0) && $0.url == shop } == true && made.map { m.operationModule($0.id)?.id == shopModule.id } == true,
              "modules editing: a new request inside a module is a GraphQL operation sent to the module's URL")
        m.addFolder(in: d.id, parent: shopModule.id)
        let sub: String? = { if case .item(let id)? = m.selection { return id }; return nil }()
        m.addRequest(in: d.id, parent: sub)
        let deep = m.selectedRequestID.flatMap { m.request($0) }
        check(sub.flatMap { m.folder($0) }.map { !$0.isGraphQLModule } == true && deep.map { GraphQL.isGraphQL($0) && $0.url == shop } == true,
              "modules editing: a new folder inside a module is a plain sub-folder; a request made in it is an operation too")
        // Moves.
        m.banner = nil
        m.move("req_gqlshop01", toFolder: nil)
        let refusedOut = Modules.module(holding: "req_gqlshop01", in: items())?.id == shopModule.id && m.banner != nil
        m.banner = nil
        m.move("req_health001", toFolder: shopModule.id)
        let refusedIn = Modules.module(holding: "req_health001", in: items()) == nil && m.banner != nil
        m.move(booksModule.id, toFolder: shopModule.id)
        let refusedNest = Modules.module(holding: booksModule.id, in: items()) == nil
        m.move(["req_gqlbook01", "req_health001"], toFolder: "fld_mixed0001")
        let bulkRefused = Modules.module(holding: "req_gqlbook01", in: items())?.id == booksModule.id && (items().find("fld_mixed0001").map { if case .folder(let f) = $0 { return (f.children ?? []).contains { $0.id == "req_health001" } }; return false } ?? false)
        check(refusedOut && refusedIn && refusedNest && bulkRefused,
              "modules editing: an operation cannot leave the modules, a plain request cannot go in, a module cannot go inside another; several at once: the others still move")
        m.move("req_gqlbook01", toFolder: shopModule.id)
        let movedOp = m.request("req_gqlbook01")
        check(Modules.module(holding: "req_gqlbook01", in: items())?.id == shopModule.id && movedOp?.url == shop,
              "modules editing: an operation moved into another module uses that module's URL")
        check(Modules.canMove("fld_mixed0001", into: shopModule.id, in: items()) == false && Modules.canMove(sub ?? "", into: nil, in: items()) == false
              && Modules.canMove(shopModule.id, into: "fld_mixed0001", in: items()) == true,
              "modules editing: a folder with plain requests cannot go into a module, nor a sub-folder with operations out of it; a module may go into a plain folder")
        // The method menu: GraphQL makes a request an operation of a module of its URL.
        m.updateRequest("req_orders001") { $0.url = books }
        m.makeGraphQLOperation("req_orders001")
        let made2 = Modules.module(holding: "req_orders001", in: items())
        check(made2?.module?.url == books && made2.map { m.folder($0.id) != nil } == true && GraphQL.isGraphQL(m.request("req_orders001") ?? Request()),
              "modules editing: GraphQL chosen in the method menu puts the request into a module of its URL")
        // Duplicate a module: a new module with new ids, the same URL.
        let countBefore = Modules.all(items()).count
        m.duplicate(shopModule.id)
        let copies = Modules.all(items()).filter { $0.module?.url == shop && $0.id != shopModule.id && $0.name.hasPrefix(shopModule.name) }
        check(Modules.all(items()).count == countBefore + 1 && copies.contains { ($0.children ?? []).allRequests.allSatisfy { !$0.id.hasPrefix("req_gqlshop") } },
              "modules editing: a module duplicated is a module with new ids")
        // A URL change reaches every operation, at any depth, and what is sent.
        let v2 = "https://shop.example.test/v2/graphql"
        m.updateFolder(shopModule.id) { $0.module?.url = v2 }
        let opsNow = (m.folder(shopModule.id)?.children ?? []).allRequests
        let sent = try? await m.builder(for: deep?.id ?? "")?.build(oauth: OAuth2Client()).urlRequest.url?.absoluteString
        check(!opsNow.isEmpty && opsNow.allSatisfy { $0.url == v2 } && sent == v2,
              "modules editing: a new module URL is every operation's, sub-folders included, and the one sent (\(opsNow.count) operations, \(sent ?? "-"))")
        // A quick request saved into the collection goes into a module.
        if case .quick(let draft) = m.newQuick(from: gql("req_quick0001", "Quick", url: books, query: "{ a }", sort: 0)) {
            let q = AppModel.quickRequestID(draft)
            m.saveQuick(q, to: d.id)
            let loose = items().compactMap { if case .request(let r) = $0, GraphQL.isGraphQL(r) { return r.id }; return nil }
            check(loose.isEmpty, "modules editing: a GraphQL quick request saved into a collection goes into a module")
        } else { check(false, "modules editing: a quick request") }
        m.flushSaves()
    }

    // MARK: exports and imports

    @MainActor
    static func exportChecks(_ dir: URL, _ check: (Bool, String) -> Void) async {
        let c = Modules.converted(legacy())
        let insomnia = (try? InsomniaFormat.yaml(Modules.flattened(c).compactedValues())) ?? ""
        let shopURLs = insomnia.components(separatedBy: "url: \(shop)").count - 1
        check(!insomnia.isEmpty && !insomnia.contains("module:") && shopURLs == 3,
              "modules export: Insomnia gets plain folders, each operation with its module's URL (\(shopURLs) shop operations)")
        let postman = Postman.export(c.compactedValues()).collection.prettyJSON()
        let postmanURLs = postman.components(separatedBy: shop).count - 1
        check(postmanURLs >= 3,
              "modules export: Postman gets each operation with its module's URL (\(postmanURLs))")
        let vola = YAMLIO.encode2(c)
        check(vola.contains("module:\n"), "modules export: Vola's own format keeps the modules")
        // Imports go through the conversion: an Insomnia export comes back as modules; a Vola file keeps them.
        let data = dir.appendingPathComponent("import", isDirectory: true)
        try? FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        let m = AppModel(readOnly: false)
        m.settings.dataFolder = data.path
        m.docs = []
        m.importText(insomnia)
        let imported = m.docs.first?.file.collection ?? []
        let looseAfter = imported.compactMap { if case .request(let r) = $0, GraphQL.isGraphQL(r) { return r.id }; return nil }
        check(Modules.all(imported).count >= 3 && looseAfter.isEmpty && imported.allRequests.count == 8,
              "modules import: an Insomnia file's GraphQL requests come in as modules (\(Modules.all(imported).count) modules)")
        m.importText(vola)
        let again = m.docs.last?.file.collection ?? []
        check(Modules.all(again).count == 4, "modules import: a Vola file's modules come in as they are")
        m.flushSaves()
    }

    // MARK: MCP

    @MainActor
    static func mcpChecks(_ dir: URL, _ check: (Bool, String) -> Void) async {
        let data = dir.appendingPathComponent("mcp", isDirectory: true)
        try? FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        let m = AppModel(readOnly: false)
        m.settings.dataFolder = data.path
        let d = CollectionDoc(file: Modules.converted(legacy()), url: data.appendingPathComponent("bookshop.yaml"))
        m.docs = [d]
        let tools = MCPTools(model: m)
        let listed = (try? await tools.call("list_requests", ["collection_id": d.id])) as? [String: Any]
        let rows = listed?["items"] as? [[String: Any]] ?? []
        let op = rows.first { $0["id"] as? String == "req_gqlshop02" }
        let mod = rows.first { $0["type"] as? String == "folder" && $0["module"] as? String == "graphql" && $0["url"] as? String == shop }
        check(op?["graphql"] as? Bool == true && op?["operation"] as? String == "mutation" && op?["url"] as? String == shop
              && op?["module_id"] as? String == mod?["id"] as? String && mod != nil,
              "modules MCP: list_requests marks an operation as GraphQL, its kind, its module and the module's URL")
        let shopID = mod?["id"] as? String ?? ""
        let created = (try? await tools.call("create_request", ["collection_id": d.id, "folder_id": shopID, "name": "Wishlist",
                                                                "body_text": "{\"query\":\"{ wishlist { id } }\"}"])) as? [String: Any]
        let newID = created?["request_id"] as? String ?? ""
        check(m.request(newID).map { GraphQL.isGraphQL($0) && $0.url == shop } == true,
              "modules MCP: create_request in a module makes an operation without a URL of its own")
        let wrong = try? await tools.call("create_request", ["collection_id": d.id, "folder_id": shopID, "name": "Bad", "method": "GET"])
        let wrongURL = try? await tools.call("update_request", ["request_id": newID, "url": "https://elsewhere.example.test/graphql"])
        check(wrong == nil && wrongURL == nil && m.request(newID)?.url == shop,
              "modules MCP: a GET in a module, or another URL for an operation, is refused")
        let loose = (try? await tools.call("create_request", ["collection_id": d.id, "name": "Loose", "url": books, "method": "POST",
                                                              "body_mime_type": GraphQL.mime, "body_text": "{\"query\":\"{ a }\"}"])) as? [String: Any]
        let looseID = loose?["request_id"] as? String ?? ""
        check(Modules.module(holding: looseID, in: d.file.collection ?? [])?.module?.url == books,
              "modules MCP: a GraphQL request created outside a module goes into one of its URL")
        m.flushSaves()
    }

    // MARK: the demo collection

    @MainActor
    static func demoChecks(_ dir: URL, _ check: (Bool, String) -> Void) async {
        guard let root = SelfTest.sourceRoot,
              let text = try? String(contentsOf: root.appendingPathComponent("demo/countries.yaml"), encoding: .utf8),
              let before = try? YAMLIO.decode(text) else {
            check(false, "modules demo: read demo/countries.yaml"); return
        }
        let after = Modules.converted(before)
        let mods = Modules.all(after.collection ?? [])
        let ids = (before.collection ?? []).allRequests.filter(GraphQL.isGraphQL).map(\.id)
        let m0 = AppModel(readOnly: true), m1 = AppModel(readOnly: true)
        m0.docs = [CollectionDoc(file: before, url: dir.appendingPathComponent("c0.yaml"))]
        m1.docs = [CollectionDoc(file: after, url: dir.appendingPathComponent("c1.yaml"))]
        var same = 0
        for id in ids {
            let u0 = try? await m0.builder(for: id)?.build(oauth: OAuth2Client()).urlRequest
            let u1 = try? await m1.builder(for: id)?.build(oauth: OAuth2Client()).urlRequest
            if let u0, let u1, u0.url == u1.url, u0.allHTTPHeaderFields == u1.allHTTPHeaderFields, u0.httpBody == u1.httpBody { same += 1 }
        }
        check(mods.count == 1 && ids.count >= 3 && ids.allSatisfy { Modules.module(holding: $0, in: after.collection ?? []) != nil } && same == ids.count,
              "modules demo: the demo GraphQL collection converts into one module and sends the same (\(same) of \(ids.count))")
    }

    // MARK: the schema

    static let schemaDocument = #"{"data":{"__schema":{"queryType":{"name":"Query"},"mutationType":null,"subscriptionType":null,"types":[{"kind":"OBJECT","name":"Query","fields":[{"name":"books","args":[],"isDeprecated":false,"type":{"kind":"LIST","ofType":{"kind":"OBJECT","name":"Book"}}}]},{"kind":"OBJECT","name":"Book","fields":[{"name":"title","args":[],"isDeprecated":false,"type":{"kind":"SCALAR","name":"String"}}]},{"kind":"SCALAR","name":"String"}]}}}"#

    @MainActor
    static func schemaChecks(_ dir: URL, server: LoopbackHTTP, _ check: (Bool, String) -> Void) async {
        let data = dir.appendingPathComponent("schema", isDirectory: true)
        try? FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        let url = "http://127.0.0.1:\(server.port)/graphql"
        var c = CollectionFile(); c.name = "Countries"; c.meta = Meta(id: "wrk_schema001", description: nil, sortKey: nil)
        var mod = folder("fld_schemamod", "Countries", sort: 0, [.request(gql("req_schemaop1", "Books", url: url, query: "{ books { title } }", sort: 0))])
        mod.module = FolderModule(kind: FolderModule.graphQL, url: url)
        c.collection = [.folder(mod)]
        let m = AppModel(readOnly: false)
        m.settings.dataFolder = data.path
        m.docs = [CollectionDoc(file: c, url: data.appendingPathComponent("countries.yaml"))]
        let start = server.requests
        await m.refreshSchemaOnOpen("req_schemaop1")?.value
        let key = m.gqlSchemaKey("req_schemaop1") ?? ""
        let first = server.requests - start
        let again = m.refreshSchemaOnOpen("fld_schemamod")
        await again?.value
        check(first == 1 && again == nil && server.requests - start == 1 && m.gqlSchemas.schema(key)?.types.count == 3
              && key == m.moduleSchemaKey(m.docs[0], mod) && m.history("req_schemaop1").isEmpty,
              "modules schema: opening an operation loads the module's schema once in the run (opening the module after: no request); nothing in the history (\(first) request)")
        // A new URL loads it again at the next opening.
        m.updateFolder("fld_schemamod") { $0.module?.url = url + "?v=2" }
        await m.refreshSchemaOnOpen("fld_schemamod")?.value
        check(server.requests - start == 2 && m.gqlSchemas.errors[key] == nil, "modules schema: after a URL change the next opening loads it again")
        // A failure keeps the schema there was and is noted.
        m.updateFolder("fld_schemamod") { $0.module?.url = "http://127.0.0.1:1/graphql" }
        await m.refreshSchemaOnOpen("req_schemaop1")?.value
        check(m.gqlSchemas.schema(key) != nil && m.gqlSchemas.errors[key] != nil && m.fileApproval == nil,
              "modules schema: a failed load keeps the previous schema and notes the error, quietly")
        // A URL with a variable: another environment loads it again; the same one does not.
        m.updateFolder("fld_schemamod") { $0.module?.url = "{{ _.gql_url }}" }
        func env(_ id: String, _ v: String) -> SubEnvironment {
            SubEnvironment(name: id, meta: Meta(id: id, description: nil, sortKey: nil), data: .object([KeyVal(key: "gql_url", value: .string(url + "?env=" + v))]))
        }
        m.updateCollection(m.docs[0].id) { $0.environments = Environments(); $0.environments?.subEnvironments = [env("env_north01", "n"), env("env_south01", "s")] }
        m.setActiveEnvironment("env_north01", for: m.docs[0])
        let e0 = server.requests
        await m.refreshSchemaOnOpen("req_schemaop1")?.value
        let sameEnv = m.refreshSchemaOnOpen("fld_schemamod")
        m.setActiveEnvironment("env_south01", for: m.docs[0])
        await m.refreshSchemaOnOpen("fld_schemamod")?.value
        check(server.requests - e0 == 2 && sameEnv == nil && m.gqlSchemas.errors[key] == nil,
              "modules schema: with a variable in the URL, another environment loads it again at the next opening, the same one does not (\(server.requests - e0) requests)")
        // Never in read-only.
        let ro = AppModel(readOnly: true)
        ro.docs = [CollectionDoc(file: c, url: data.appendingPathComponent("ro.yaml"))]
        let before = server.requests
        check(ro.refreshSchemaOnOpen("req_schemaop1") == nil && server.requests == before, "modules schema: a read-only model never loads it")
        m.flushSaves()
    }
}
