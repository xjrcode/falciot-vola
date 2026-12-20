import Foundation

/// A collection that follows the URL it was imported from (SourceSync.swift): the name typed in the sheet, `source` in
/// the file (round trip through the data folder, an older file without it, a hand-edited one, the exports, a file's
/// import), the comparison as data, and an end-to-end run on a writable model against a loopback server that serves
/// version 1, 2 and 3 of an invented "Shop" document: import, the picker's list and search, opening again, an update
/// (added into the right folders, nothing of the person's changed, one request asked about), delete and keep, up to
/// date, failures, a reload, a launch, stop following, and a read-only model that never downloads. Files only in
/// `<folder>/source-<uuid>`, removed afterwards; network only to 127.0.0.1; the settings of the test profile are put
/// back as they were.
enum SelfTestSourceSync {
    struct Result: Sendable { let ok: Bool; let what: String }

    // MARK: invented documents

    static let head = #"{"openapi":"3.0.3","info":{"title":"TITLE","version":"1"},"servers":[{"url":"SERVER"}],"#
    static let ok = #""responses":{"200":{"description":"ok"}}"#
    static let items = #""/items":{"get":{"tags":["Items"],"summary":"SUMMARY","# + ok + "}}"
    static let item = #""/items/{id}":{"get":{"tags":["Items"],"summary":"Get item","parameters":[{"name":"id","in":"path","required":true,"schema":{"type":"string"}}],"# + ok + "}}"
    static let health = #""/health":{"get":{"summary":"Health","# + ok + "}}"
    static let stock = #""/stock":{"get":{"tags":["Stock"],"summary":"List stock","# + ok + "}}"

    static func orders(post: Bool) -> String {
        let get = #""get":{"tags":["Orders"],"summary":"List orders","# + ok + "}"
        let place = #""post":{"tags":["Orders"],"summary":"Place order","requestBody":{"content":{"application/json":{"example":{"item":"a1"}}}},"# + ok + "}"
        return #""/orders":{"# + get + (post ? "," + place : "") + "}"
    }

    static func document(title: String, server: String, summary: String, tags: String, paths: [String]) -> String {
        let top = head.replacingOccurrences(of: "TITLE", with: title).replacingOccurrences(of: "SERVER", with: server)
        let list = paths.map { $0.replacingOccurrences(of: "SUMMARY", with: summary) }.joined(separator: ",")
        return top + #""tags":["# + tags + #"],"paths":{"# + list + "}}"
    }

    /// Version 1: Items (list, get), Orders (list), Health at the root.
    static let v1 = document(title: "Shop", server: "/api", summary: "List items", tags: #"{"name":"Items"},{"name":"Orders"}"#,
                             paths: [items, item, orders(post: false), health])
    /// Version 2: another title, server and summary (none of which may change the collection), Place order in Orders,
    /// List stock in a new Stock tag; Health gone.
    static let v2 = document(title: "Shop v2", server: "/v2", summary: "All items",
                             tags: #"{"name":"Items"},{"name":"Orders"},{"name":"Stock","description":"Warehouse stock"}"#,
                             paths: [items, item, orders(post: true), stock])
    /// Version 3: List stock gone too.
    static let v3 = document(title: "Shop v2", server: "/v2", summary: "All items", tags: #"{"name":"Items"},{"name":"Orders"}"#,
                             paths: [items, item, orders(post: true)])

    static func run(folder: URL) async -> (results: [Result], info: [String]) {
        var results: [Result] = [], info: [String] = []
        func check(_ ok: Bool, _ what: String) { results.append(Result(ok: ok, what: what)) }
        let dir = folder.appendingPathComponent("source-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        fileChecks(dir, check)
        diffChecks(check)
        stringChecks(check)

        guard let server = LoopbackHTTP.start(document: v1) else {
            check(false, "source: start a loopback server")
            return (results, info)
        }
        defer { server.stop() }
        let saved = SettingsStore.load()
        let e2e = await endToEnd(dir: dir.appendingPathComponent("data", isDirectory: true), server: server)
        await MainActor.run { SettingsStore.save(saved) }
        info += e2e.info
        results += e2e.results
        return (results, info)
    }

    // MARK: the file

    static func sample() -> CollectionFile {
        var c = SelfTestGroups.sample()
        c.source = CollectionSource(url: "https://api.example.test/shop/openapi.json",
                                    operations: [.init(key: "GET {{ _.base_url }}/books", request: "req_books01"), .init(key: "POST {{ _.base_url }}/gone", request: nil)])
        return c
    }

    static func fileChecks(_ dir: URL, _ check: (Bool, String) -> Void) {
        let c = sample()
        let text = YAMLIO.encode2(c)
        let decoded = try? YAMLIO.decode(text)
        check(text.contains("\nsource:\n  url: https://api.example.test/shop/openapi.json\n  operations:\n  - key: ")
              && text.contains("    request: req_books01\n") && text.components(separatedBy: "source:").count == 2 && decoded == c,
              "source: one top-level `source:` with the address and the operations, read back the same")
        let doc = CollectionDoc(file: c, url: dir.appendingPathComponent("bookshop.yaml"))
        let saved = FolderStore.save(doc) == nil
        let loaded = FolderStore.load(folder: dir).docs.first
        check(saved && loaded?.file.source == c.source && loaded?.file == c, "source: kept by a save and a load of the data folder")
        try? FileManager.default.removeItem(at: doc.url)

        // Files written before it: read without one, written back byte for byte.
        let old = try? YAMLIO.decode(SelfTestGroups.golden)
        check(old != nil && old?.source == nil && old.map(YAMLIO.encode2) == SelfTestGroups.golden,
              "source: a file written before it loads without one and is written back byte for byte")
        // Hand-edited: a source that is not an object, or operations that are not a list of them.
        let asText = text.replacingOccurrences(of: "source:\n  url:", with: "source: oops\nother:\n  url:")
        let badOps = text.replacingOccurrences(of: "  operations:\n  - key:", with: "  operations: 7\n  stray:\n  - key:")
        let t = try? YAMLIO.decode(asText), o = try? YAMLIO.decode(badOps)
        check(t != nil && t?.source == nil && t?.collection == c.collection && o?.source?.url == c.source?.url && o?.source?.operations == nil,
              "source: a hand-edited one of another shape reads as none (or without operations); the rest of the file is read")

        // Exports and imports: Insomnia's and Postman's never carry it; a file's import never brings it.
        let insomnia = (try? InsomniaFormat.yaml(c)) ?? ""
        let postman = Postman.export(c).collection.prettyJSON()
        check(!insomnia.isEmpty && !insomnia.contains("source") && !insomnia.contains("openapi.json") && !postman.contains("openapi.json"),
              "source: the Insomnia and Postman exports leave it out")
        let imported = (try? Importer.fromText(text, name: nil)).map(SourceSync.unfollowed)
        check(imported?.collections.first?.source == nil && imported?.collections.first?.collection == c.collection,
              "source: importing a Vola file that has one does not follow its address")
    }

    // MARK: the comparison, as data

    static func req(_ method: String, _ path: String, _ name: String, base: Bool = true) -> Request {
        var r = Request()
        r.method = method; r.name = name; r.url = (base ? "{{ _.base_url }}" : "") + path
        r.authentication = .object([])
        return r
    }

    static func folder(_ name: String, _ kids: [Request], description: String? = nil) -> Item {
        var f = Folder(); f.name = name; f.meta.description = description
        f.children = kids.enumerated().map { i, r in var x = r; x.meta.sortKey = Num(Double(i)); return .request(x) }
        return .folder(f)
    }

    /// The items in the order given (new ids carry time-based sort keys, which would order them by creation).
    static func ordered(_ items: [Item]) -> [Item] {
        items.enumerated().map { i, it in
            switch it {
            case .folder(var f): f.meta.sortKey = Num(Double(i)); return .folder(f)
            case .request(var r): r.meta.sortKey = Num(Double(i)); return .request(r)
            case .other: return it
            }
        }
    }

    static func names(_ items: [Item], in folderName: String?) -> [String] {
        guard let folderName else { return items.sortedForDisplay.compactMap { if case .request(let r) = $0 { return r.name }; return nil } }
        for case .folder(let f) in items where f.name == folderName { return (f.children ?? []).sortedForDisplay.map(\.name) }
        return []
    }

    static func diffChecks(_ check: (Bool, String) -> Void) {
        // The document now: Items (list, add), Orders (list), Stock (new tag), Health at the root.
        let fresh: [Item] = ordered([folder("Items", [req("GET", "/items", "List items"), req("POST", "/items", "Add item")]),
                                     folder("Orders", [req("GET", "/orders", "List orders")]),
                                     folder("Stock", [req("GET", "/stock", "List stock")], description: "Warehouse stock"),
                                     .request(req("GET", "/health", "Health"))])
        // The collection: List items renamed with a header of the person's; a request made by hand; Old, which left the
        // document, and a duplicate of it; Removed by hand (in the document, deleted here: not brought back).
        var mine = req("GET", "/items", "My items"); mine.headers = [KV(name: "X-Mine", value: "1")]
        let orders = req("GET", "/orders", "List orders"), health = req("GET", "/health", "Health")
        let old = req("GET", "/old", "Old"), copy = req("GET", "/old", "Old (copy)")
        let byHand = req("GET", "https://other.example.test/ping", "Ping", base: false)
        let stored: [Item] = ordered([folder("Items", [mine]), folder("Orders", [orders]), .request(health), .request(old), .request(copy), .request(byHand)])
        let mineStored = stored.allRequests.first { $0.id == mine.id }, byHandStored = stored.allRequests.first { $0.id == byHand.id }
        let remembered: [CollectionSource.Operation] = [.init(key: SourceSync.key(mine), request: mine.id), .init(key: "GET {{ _.base_url }}/removed", request: nil),
                                                        .init(key: SourceSync.key(orders), request: orders.id), .init(key: SourceSync.key(health), request: health.id),
                                                        .init(key: SourceSync.key(old), request: old.id)]
        var removedByHand = req("GET", "/removed", "Removed by hand"); removedByHand.meta.sortKey = Num(10)
        let freshWithRemoved = fresh + [.request(removedByHand)]
        let d = SourceSync.diff(stored: stored, remembered: remembered, fresh: freshWithRemoved)
        check(d.added.map(\.request.name) == ["Add item", "List stock"] && d.added.map(\.folder) == ["Items", "Stock"],
              "source diff: new operations are added with the folder of their tag; one removed by hand is not brought back (\(d.added.map(\.request.name)))")
        check(d.gone.map(\.id) == [old.id], "source diff: the request of an operation that left is listed once; its duplicate and a request made by hand never (\(d.gone.map(\.name)))")
        var items = stored
        SourceSync.insert(d.added, into: &items)
        let stockFolder = items.compactMap { if case .folder(let f) = $0, f.name == "Stock" { return f }; return nil }.first
        check(names(items, in: "Items") == ["My items", "Add item"] && stockFolder?.meta.description == "Warehouse stock"
              && names(items, in: "Stock") == ["List stock"] && items.last.map { if case .folder = $0 { return true }; return false } == true,
              "source diff: added into the folder of the same name, after what is there; a missing folder is made at the end (\(names(items, in: "Items")))")
        check(mineStored != nil && items.allRequests.first { $0.id == mine.id } == mineStored && items.allRequests.first { $0.id == byHand.id } == byHandStored,
              "source diff: a request the person changed (name, headers) and one made by hand stay exactly as they were")
        check(d.operations.map(\.key).count == 7 && d.operations.last?.key == SourceSync.key(old)
              && d.operations.first { $0.key == "GET {{ _.base_url }}/removed" }?.request == nil,
              "source diff: the operations remembered are the document's, then the one gone until the person decides")

        // Nothing changed: nothing to do, the same operations.
        let ops = SourceSync.operations(fresh)
        let same = SourceSync.diff(stored: fresh, remembered: ops, fresh: fresh)
        check(same.isEmpty && same.operations == ops, "source diff: an identical document changes nothing")
        // No operations remembered (a hand-edited file): nothing is gone, what is here is not added again.
        let bare = SourceSync.diff(stored: stored, remembered: nil, fresh: fresh)
        check(bare.gone.isEmpty && bare.added.map(\.request.name) == ["Add item", "List stock"]
              && bare.operations.allSatisfy { $0.request == nil || $0.key == "POST {{ _.base_url }}/items" || $0.key == "GET {{ _.base_url }}/stock" },
              "source diff: without remembered operations nothing is offered for deletion and nothing already here is added")
        // The same operation twice in a document is one.
        let twice = SourceSync.diff(stored: [], remembered: [], fresh: [.request(req("GET", "/a", "A")), .request(req("GET", "/a", "A again"))])
        check(twice.added.count == 1 && twice.operations.count == 1, "source diff: an operation that appears twice is added once")
        // base_url: an update fills it only when nobody gave it a value (base environment and sub-environments).
        var unset = CollectionFile()
        unset.environments = Environments(data: .object([KeyVal(key: "base_url", value: .string(""))]))
        var chosen = unset
        chosen.environments?.data?["base_url"] = .string("https://api.example.test")
        var inSub = unset
        inSub.environments?.subEnvironments = [SubEnvironment(name: "Prod", data: .object([KeyVal(key: "base_url", value: .string("https://api.example.test"))]))]
        check(SourceSync.emptyBaseURL(unset) && SourceSync.emptyBaseURL(CollectionFile()) && !SourceSync.emptyBaseURL(chosen) && !SourceSync.emptyBaseURL(inSub),
              "source update: base_url is filled only when it is empty everywhere")

        // The sheet's name: typed (trimmed) names the collection; blank leaves the document's title. Only an OpenAPI
        // document follows its address.
        let url = URL(string: "https://api.example.test/shop/openapi.json")!
        let rep = try? Importer.fromText(v1.replacingOccurrences(of: "\"/api\"", with: "\"https://api.example.test/api\""), name: "x", documentURL: url)
        let named = rep.map { SourceSync.followed($0, url: url, name: "  Shop Mirror \n") }?.collections.first
        let blank = rep.map { SourceSync.followed($0, url: url, name: "   ") }?.collections.first
        check(named?.name == "Shop Mirror" && blank?.name == "Shop" && named?.source?.url == url.absoluteString && named?.source?.operations?.count == 4,
              "import URL name: a typed name (trimmed) names the collection, blank keeps the document's title; it follows the address with 4 operations")
        let curl = (try? Importer.fromText("curl https://api.example.test/ping", name: "x")).map { SourceSync.followed($0, url: url, name: "") }
        check(curl?.collections.first?.source == nil, "import URL: a document that is not OpenAPI or Swagger does not follow its address")
    }

    // MARK: strings

    static func stringChecks(_ check: (Bool, String) -> Void) {
        let keys = ["Nombre de la colección (vacío: el título del documento)", "Actualizar desde la URL", "Dejar de seguir la URL",
                    "Se actualiza desde %@", "Comprobando…", "Al día", "No se pudo comprobar", "Conservar", "y %d más",
                    "«%@», desde su URL: %d petición(es) nueva(s): %@.", "«%@» está al día con su URL.",
                    "No se pudo actualizar «%@» desde su URL: %@", "%d petición(es) que ya no están en el documento se conservan.",
                    "%d petición(es) de «%@» ya no están en el documento de su URL", "%d petición(es) eliminadas de «%@».",
                    "¿Eliminarlas de la colección? Si las conservas, no se vuelve a preguntar por ellas hasta que abras Vola de nuevo.",
                    "La dirección ya no devuelve una especificación OpenAPI o Swagger.",
                    "La dirección de una especificación OpenAPI o Swagger, en JSON o YAML, sin cookies ni credenciales; si el documento no dice el servidor, se usa el de la dirección. La colección la recuerda: cada vez que se abre se vuelve a descargar y se añaden las operaciones nuevas."]
        for lang in ["en", "ca"] {
            let table = SelfTest.localizationTable(lang)
            let missing = keys.filter { table[$0]?.isEmpty != false }
            check(missing.isEmpty, "source [\(lang)]: the texts of following a URL are translated (\(missing))")
        }
    }

    // MARK: end to end

    @MainActor
    static func endToEnd(dir: URL, server: LoopbackHTTP) async -> (results: [Result], info: [String]) {
        var results: [Result] = [], info: [String] = []
        func check(_ ok: Bool, _ what: String) { results.append(Result(ok: ok, what: what)) }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let address = "http://127.0.0.1:\(server.port)/shop/openapi.json"
        server.serve(v1)

        let m = AppModel(readOnly: false)
        m.settings.dataFolder = dir.path
        m.docs = []
        m.selectedCollectionID = nil
        m.collectionGroupFilter = []

        // 1. Import with a name; it is the current collection, in the picker's list and found by its name.
        await m.importURL(address, name: "  Shop Mirror ")?.value
        guard let d = m.docs.first(where: { $0.file.source?.url == address }) else {
            check(false, "source: import from the loopback server (\(m.banner ?? "no banner"))")
            return (results, info)
        }
        let id = d.id
        let base = d.file.environments?.data?["base_url"]?.string ?? ""
        check(d.file.name == "Shop Mirror" && d.file.source?.operations?.count == 4 && base == "http://127.0.0.1:\(server.port)/api" && server.requests == 1,
              "source: imported from a URL with the typed name, following the address with 4 operations (\(d.file.displayName), \(base), \(server.requests) download)")
        let entries = m.collectionEntries
        let ticked = CollectionGroup.effective(m.collectionGroupFilter, CollectionGroup.summary(entries))
        let found = CollectionGroup.listed(entries, ticked: ticked, query: "shop mirror").map(\.id)
        let partial = CollectionGroup.listed(entries, ticked: ticked, query: "Mirror").map(\.id)
        check(m.selectedCollectionID == id && entries.contains { $0.id == id } && found == [id] && partial == [id],
              "source: the imported collection is the current one, in the collection picker's list and found by a search for its name")
        // The sidebar's search ("Search requests") matches the collection's name in each request's path; not the host,
        // which is only in base_url (the URLs are `{{ _.base_url }}/…`).
        let hits = searchRequests(m.docs, query: "shop mirror")
        let byHost = searchRequests(m.docs, query: "127.0.0.1:\(server.port)")
        check(hits.count == 4 && byHost.isEmpty, "source: the sidebar's search finds its 4 requests by the collection's name, none by the host (\(hits.count), \(byHost.count))")
        // Opening it again in this run downloads nothing.
        m.selectedCollectionID = nil
        m.selectedCollectionID = id
        check(m.sourceTasks[id] == nil && server.requests == 1, "source: opening a collection just imported does not download it again")

        // 2. The person's changes: a request renamed with a header, one deleted, one made by hand, a duplicate of
        // Health, base_url changed.
        let all = (d.file.collection ?? []).allRequests
        guard let list = all.first(where: { $0.name == "List items" }), let get = all.first(where: { $0.name == "Get item" }),
              let health = all.first(where: { $0.name == "Health" }) else {
            check(false, "source: the imported requests (\(all.map(\.name)))")
            return (results, info)
        }
        m.updateRequest(list.id) { $0.name = "My items"; $0.headers = [KV(name: "X-Mine", value: "1")] }
        m.delete(get.id)
        m.duplicate(health.id)
        m.insertRequest(req("GET", "https://other.example.test/ping", "Ping", base: false), in: id, parent: nil)
        m.updateCollection(id) { $0.environments?.data?["base_url"] = .string("http://127.0.0.1:\(server.port)/mine") }
        let mine = m.request(list.id)

        // 3. Version 2, as when the collection is opened in a new run.
        server.serve(v2)
        m.sourceChecked.remove(id)
        m.banner = nil
        m.selectedCollectionID = nil
        m.selectedCollectionID = id
        let opened = m.sourceTasks[id] != nil
        await m.sourceTasks[id]?.value
        let after = d.file.collection ?? []
        check(opened && server.requests == 2, "source: opening a collection that follows a URL downloads it again, in the background")
        check(names(after, in: "Orders") == ["List orders", "Place order"] && names(after, in: "Stock") == ["List stock"],
              "source: version 2's new operations are added to their folders, Stock made (\(names(after, in: "Orders")), \(names(after, in: "Stock")))")
        let names2 = after.allRequests.map(\.name)
        check(m.request(list.id) == mine && !names2.contains("All items") && !names2.contains("Get item") && names2.contains("Ping"),
              "source: the request the person changed is untouched, the one deleted is not brought back, the one made by hand stays")
        check(d.file.environments?.data?["base_url"]?.string == "http://127.0.0.1:\(server.port)/mine" && d.file.name == "Shop Mirror"
              && (d.file.environments?.subEnvironments ?? []).isEmpty,
              "source: base_url, the environments and the collection's name are not overwritten")
        check((m.banner ?? "").contains("2") && (m.banner ?? "").contains("Place order"), "source: a short banner says what was added (\(m.banner ?? "none"))")
        let asked = m.sourceRemovals.first
        check(m.sourceRemovals.count == 1 && asked?.gone.map(\.id) == [health.id],
              "source: Health left the document: only its request is asked about, not its duplicate nor the one made by hand (\(asked?.gone.map(\.name) ?? []))")

        // 4. Delete: Health goes, its duplicate stays; then nothing changed is "up to date".
        if let asked { m.resolveSourceRemoval(asked, delete: true) }
        let names3 = (d.file.collection ?? []).allRequests.map(\.name)
        check(!names3.contains("Health") && names3.contains { $0.hasPrefix("Health ") } && m.sourceRemovals.isEmpty
              && d.file.source?.operations?.contains { $0.key == "GET {{ _.base_url }}/health" } == false,
              "source: deleting removes only that request, and the operation is forgotten")
        m.banner = nil
        await m.updateFromSource(id, manual: true)?.value
        check(m.banner == String(format: L("«%@» está al día con su URL."), "Shop Mirror") && m.sourceRemovals.isEmpty && m.sourceStatus[id] == .upToDate,
              "source: an update with nothing new says it is up to date (\(m.banner ?? "none"))")

        // 5. Version 3: List stock left; kept, it is not asked about again in this run.
        server.serve(v3)
        await m.updateFromSource(id, manual: true)?.value
        if let p = m.sourceRemovals.first { m.resolveSourceRemoval(p, delete: false) }
        await m.updateFromSource(id, manual: true)?.value
        check(m.sourceRemovals.isEmpty && names(d.file.collection ?? [], in: "Stock") == ["List stock"]
              && m.banner == String(format: L("%d petición(es) que ya no están en el documento se conservan."), 1),
              "source: a request kept is not asked about again in this run, and stays (\(m.banner ?? "none"))")
        let afterV3 = d.file
        check(server.requests == 5, "source: one download per update (\(server.requests))")

        // 6. Failures: the manual command says so in the banner; when opened, only a note beside the address.
        m.updateCollection(id) { $0.source?.url = "http://127.0.0.1:\(server.port)/missing" }
        await m.updateFromSource(id, manual: true)?.value
        let failedManual = m.banner ?? ""
        m.banner = nil
        m.sourceChecked.remove(id)
        m.selectedCollectionID = nil
        m.selectedCollectionID = id
        await m.sourceTasks[id]?.value
        var failedNote = false
        if case .failed(let why)? = m.sourceStatus[id] { failedNote = why.contains("404") }
        check(failedManual.contains("404") && m.banner == nil && failedNote && d.file.collection == afterV3.collection,
              "source: a failed download changes nothing; asked for, the banner says why; on opening, only the note (\(failedManual))")
        m.updateCollection(id) { $0.source?.url = address }

        // 7. Saved: the address and the operations read back from the folder; Vola's own export leaves it out.
        m.flushSaves()
        let reloaded = FolderStore.load(folder: dir).docs.first { $0.id == id }
        check(reloaded?.file.source == d.file.source && reloaded?.file.source?.url == address, "source: the address and the operations are saved in the collection's file")
        let exported = dir.deletingLastPathComponent().appendingPathComponent("export-\(UUID().uuidString).yaml")
        m.export(id, toFile: exported)
        let exportText = (try? String(contentsOf: exported, encoding: .utf8)) ?? ""
        try? FileManager.default.removeItem(at: exported)
        check(!exportText.isEmpty && !exportText.contains("source:") && !exportText.contains("openapi.json"), "source: Vola's own export leaves the address out")

        // 8. A launch with that collection shown downloads it again; nothing else does.
        var s = m.settings
        s.dataFolder = dir.path
        s.openTabs = ["c:" + id]
        s.activeTab = "c:" + id
        SettingsStore.save(s)
        let before = server.requests
        let launched = AppModel(readOnly: false)
        let atLaunch = launched.sourceTasks[id] != nil
        await launched.sourceTasks[id]?.value
        launched.flushSaves()
        check(atLaunch && server.requests == before + 1 && launched.selectedCollectionID == id,
              "source: at launch the collection shown is downloaded again (\(server.requests - before) download)")

        // 9. A read-only model (pictures, demos) never downloads.
        let ro = AppModel(readOnly: true)
        ro.docs = [CollectionDoc(file: d.file, url: URL(fileURLWithPath: "/dev/null"))]
        ro.selectedCollectionID = nil
        ro.selectedCollectionID = id
        let none = ro.updateFromSource(id, manual: true)
        try? await Task.sleep(for: .milliseconds(300))
        check(ro.sourceTasks.isEmpty && none == nil && server.requests == before + 1, "source: a read-only model never downloads")

        // 10. Stop following: nothing else changes, and it is saved.
        let kept = d.file.collection
        m.stopFollowingSource(id)
        m.flushSaves()
        let stopped = FolderStore.load(folder: dir).docs.first { $0.id == id }
        check(d.file.source == nil && d.file.collection == kept && stopped != nil && stopped?.file.source == nil,
              "source: stop following removes the address and keeps every request")
        info.append("INFO source: \(server.requests) downloads from the loopback server in the end-to-end run")
        return (results, info)
    }
}
