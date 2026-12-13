import SwiftUI
import AppKit

/// Several requests at once (BulkEdit.swift): what a bulk edit does to one request, which requests a sidebar selection
/// reaches, the batch commands (edit, duplicate, move, delete) on a writable model with files in the test folder (one
/// save per collection file, secrets sealed), the bulk text of a key-value list changed from outside, and the real
/// window's sidebar holding several rows without opening any.
enum SelfTestBulkEdit {
    struct Result: Sendable { let ok: Bool; let what: String }

    @MainActor static func run(folder: URL) async -> (results: [Result], info: [String]) {
        var results: [Result] = [], info: [String] = []
        func check(_ ok: Bool, _ what: String) { results.append(Result(ok: ok, what: what)) }

        // 1. One request: each part only when asked for.
        await MainActor.run {
            var r = Request(); r.name = "Uno"
            r.authentication = .object([KeyVal(key: "type", value: .string("basic")), KeyVal(key: "username", value: .string("ana"))])
            r.headers = [KV(name: "Accept", value: "*/*"), KV(name: "x-api-key", value: "vieja", disabled: true),
                         KV(name: "X-Trace", value: "1"), KV(name: "X-API-KEY", value: "otra")]
            r.settings = nil
            let original = r

            var same = r
            BulkEdit().apply(to: &same)
            check(BulkEdit().isEmpty && same == original, "edición en bloque: sin nada marcado no cambia nada")

            var inherit = r
            BulkEdit(authentication: .object([])).apply(to: &inherit)
            check(inherit.authentication == .object([]) && AuthKind(rawValue: inherit.authentication?["type"]?.string ?? "inherit") == .inherit
                  && inherit.headers == original.headers && inherit.settings == nil,
                  "edición en bloque: autenticación heredada, y nada más cambia")

            var set = r
            BulkEdit(setHeaders: [KV(name: " X-Api-Key ", value: "nueva")]).apply(to: &set)
            let names = (set.headers ?? []).map(\.name)
            let key = (set.headers ?? []).first { $0.name.lowercased() == "x-api-key" }
            check(names == ["Accept", "X-Api-Key", "X-Trace"] && key?.value == "nueva" && key?.enabled == true,
                  "edición en bloque: sustituir una cabecera deja una sola, activada, en el sitio de la primera \(names)")

            var added = r
            BulkEdit(setHeaders: [KV(name: "X-Nueva", value: "v")]).apply(to: &added)
            check((added.headers ?? []).map(\.name) == ["Accept", "x-api-key", "X-Trace", "X-API-KEY", "X-Nueva"],
                  "edición en bloque: una cabecera que no tenía se añade al final")

            var removed = r
            BulkEdit(removeHeaders: ["X-Api-Key"]).apply(to: &removed)
            check((removed.headers ?? []).map(\.name) == ["Accept", "X-Trace"], "edición en bloque: quitar una cabecera quita todas las de ese nombre")

            var settings = r
            BulkEdit(followRedirects: "off", validateSSL: "on").apply(to: &settings)
            var want = RequestSettings(); want.followRedirects = "off"; want.validateSSL = "on"
            check(settings.settings == want, "edición en bloque: solo los ajustes marcados cambian (los demás, por defecto)")
            var noop = r; noop.settings = RequestSettings()
            BulkEdit(encodeUrl: true).apply(to: &noop)
            check(noop.settings == RequestSettings(), "edición en bloque: un ajuste que ya tenía ese valor no cambia la petición")
        }

        // 2. A key-value list in bulk text, changed from outside (a bulk edit): its text is made again.
        do {
            let pairs = [KV(name: "Accept", value: "*/*"), KV(name: "X-Off", value: "1", disabled: true)]
            let text = KeyValueEditor.text(of: pairs)
            var changed = pairs; changed[0].value = "application/json"
            check(KeyValueEditor.text(text, matches: pairs) && !KeyValueEditor.text(text, matches: changed)
                  && !KeyValueEditor.text(text, matches: Array(pairs.dropLast())) && KeyValueEditor.text(text + "\n", matches: pairs),
                  "edición en bloque: el texto en bloque de una lista se rehace si la lista cambia desde fuera")
        }

        // 3. A writable model with two collection files in the test folder.
        let dir = folder.appendingPathComponent("bulk-edit", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let savedConfig = SecretStore.config.withLock { $0 }
        SecretStore.config.withLock { $0.separate = false }      // secrets sealed inside the file: checkable in its text
        let plain = "BULK-SECRET-" + UUID().uuidString.prefix(8)
        await MainActor.run {
            func req(_ name: String, _ key: Double) -> Request {
                var r = Request(); r.name = name; r.url = "https://example.com/" + name; r.meta.sortKey = Num(key)
                r.authentication = .object([KeyVal(key: "type", value: .string("none"))])
                return r
            }
            let a1 = req("a1", 1), a2 = req("a2", 2), a3 = req("a3", 1), a4 = req("a4", 20), a5 = req("a5", 30)
            var sub = Folder(); sub.name = "S"; sub.meta.sortKey = Num(3); sub.children = [.request(a3)]
            var f = Folder(); f.name = "F"; f.meta.sortKey = Num(10); f.children = [.request(a1), .request(a2), .folder(sub)]
            var ca = CollectionFile(); ca.name = "A"; ca.collection = [.folder(f), .request(a4), .request(a5)]
            let b1 = req("b1", 1), b2 = req("b2", 2)
            var cb = CollectionFile(); cb.name = "B"; cb.collection = [.request(b1), .request(b2)]

            let m = AppModel(readOnly: false)
            m.settings.dataFolder = dir.path
            let da = CollectionDoc(file: ca, url: dir.appendingPathComponent("a.yaml"))
            let db = CollectionDoc(file: cb, url: dir.appendingPathComponent("b.yaml"))
            m.docs = [da, db]
            m.selectedCollectionID = da.id
            m.flushSaves()

            // What the selection reaches.
            let sel: Set<Selection> = [.item(f.id), .item(a1.id), .item(a4.id), .collection(da.id)]
            let t = m.bulkTargets(sel)
            check(t.requestIDs == [a1.id, a2.id, a3.id, a4.id] && t.direct == 2 && t.insideFolders == 2 && t.folders == 1 && t.collectionIDs == [da.id],
                  "selección: las peticiones de dentro de una carpeta seleccionada cuentan una vez; la colección no cuenta (\(t.requestIDs.count))")
            check(m.topLevelItems(sel) == [f.id, a4.id], "selección: duplicar, mover y eliminar actúan sobre lo de más arriba")
            let both = m.bulkTargets([.item(a5.id), .item(b1.id)])
            check(both.requestIDs == [a5.id, b1.id] && both.collectionIDs == [da.id, db.id], "selección: de dos colecciones (resultados de búsqueda)")
            check(m.bulkTargets([.item(f.id)]).requestIDs.count == 3 && m.bulkTargets([.item(sub.id)]).requestIDs == [a3.id] && m.bulkTargets([]).requestIDs.isEmpty,
                  "selección: carpetas a cualquier profundidad")

            // Apply: bearer with a secret and a header, to requests of both collections.
            m.openTabs = [.item(a2.id), .item(b1.id)]; m.selection = .item(a2.id)
            let before = (m.collectionGeneration[da.id] ?? 0, m.collectionGeneration[db.id] ?? 0)
            var edit = BulkEdit()
            edit.authentication = .object([KeyVal(key: "type", value: .string("bearer")), KeyVal(key: "token", value: .string(plain))])
            edit.setHeaders = [KV(name: "X-Bulk", value: "1")]
            let r = m.applyBulkEdit(edit, to: t.requestIDs + [b1.id])
            check(r.requests == 5 && r.collections == 2, "aplicar: 5 peticiones en 2 colecciones (\(r.requests), \(r.collections))")
            let shown = m.request(a2.id)
            check(shown?.authentication?["token"]?.string == plain && shown?.headers?.first?.name == "X-Bulk",
                  "aplicar: la pestaña abierta lee la petición cambiada al momento")
            check(m.request(a5.id)?.authentication?["type"]?.string == "none" && m.request(b2.id)?.headers == nil,
                  "aplicar: las peticiones no seleccionadas no cambian")
            m.flushSaves()
            let after = (m.collectionGeneration[da.id] ?? 0, m.collectionGeneration[db.id] ?? 0)
            check(after.0 - before.0 == 1 && after.1 - before.1 == 1, "aplicar: un solo guardado por archivo de colección (\(after.0 - before.0), \(after.1 - before.1))")
            // Sealed by the writer as any other save: inside the file, or in `.secrets` beside it, depending on the mode
            // the model runs in; never in clear text in either.
            let textA = (try? String(contentsOf: da.url, encoding: .utf8)) ?? ""
            let apart = (try? Data(contentsOf: SecretStore.url(da.id, in: dir))).map { String(decoding: $0, as: UTF8.self) }
            let sealedSomewhere = textA.contains(SecretStore.inlinePrefix) || apart?.isEmpty == false
            info.append("INFO aplicar: token cifrado dentro del archivo \(textA.contains(SecretStore.inlinePrefix)), en .secrets \(apart?.isEmpty == false)")
            check(!textA.contains(plain) && apart?.contains(plain) != true && sealedSomewhere && textA.contains("X-Bulk"),
                  "aplicar: el token nuevo se guarda cifrado, nunca en claro")
            let reloaded = FolderStore.load(folder: dir).docs.first { $0.id == da.id }
            check(reloaded?.file.collection?.find(a3.id).flatMap { if case .request(let q) = $0 { return q.authentication?["token"]?.string }; return nil } == plain,
                  "aplicar: el token se abre al volver a cargar la carpeta")
            check(m.applyBulkEdit(edit, to: t.requestIDs) == (0, 0) && m.applyBulkEdit(BulkEdit(), to: t.requestIDs) == (0, 0),
                  "aplicar: sin cambios reales no se guarda nada")

            // Duplicate, move, delete.
            let g0 = m.collectionGeneration[da.id] ?? 0
            let copies = m.duplicate([f.id, a4.id])
            m.flushSaves()
            check(copies.count == 2 && da.file.collection?.count == 5 && (m.collectionGeneration[da.id] ?? 0) - g0 == 1,
                  "duplicar varios: una copia de cada uno, un guardado")
            m.move([a4.id, a5.id], toFolder: sub.id)
            let inSub = m.folder(sub.id)?.children?.map(\.id) ?? []
            check(inSub == [a3.id, a4.id, a5.id], "mover varios: a la carpeta, en orden, detrás de lo que había")
            m.move([f.id], toFolder: sub.id)
            check(da.file.collection?.contains { $0.id == f.id } == true, "mover varios: una carpeta no va a una carpeta suya")
            m.openTabs = [.item(a5.id), .item(a2.id), .item(b1.id)]; m.selection = .item(a2.id)
            m.delete([f.id])
            check(m.openTabs == [.item(b1.id)] && m.selection == .item(b1.id) && m.request(a2.id) == nil && m.request(a5.id) == nil,
                  "eliminar varios: las pestañas de lo eliminado (también dentro de carpetas) se cierran")
            m.flushSaves()
        }
        SecretStore.config.withLock { $0 = savedConfig }

        // 4. Strings of the feature, in both translations.
        let keys = ["Editar %d peticiones…", "Editar 1 petición…", "Editar peticiones seleccionadas…", "Aplicar a %d peticiones",
                    "Aplicar a 1 petición", "Eliminar %d elementos…", "¿Eliminar %d elementos?", "Cambiar la autenticación",
                    "Incluye %d petición(es) de dentro de %d carpeta(s) seleccionada(s); las carpetas en sí no cambian."]
        for lang in ["en", "ca"] {
            let table = SelfTest.localizationTable(lang)
            check(keys.allSatisfy { table[$0]?.isEmpty == false }, "edición en bloque [\(lang)]: textos traducidos")
        }
        check(SelfTest.localizationTable("en")["Editar %d peticiones…"] == "Edit %d Requests…"
              && SelfTest.localizationTable("ca")["Editar %d peticiones…"] == "Edita %d peticions…",
              "edición en bloque: «Edit N Requests…» / «Edita N peticions…»")

        // 5. The real window: several rows selected in the sidebar open nothing; one row still opens.
        let (model, ids, window): (AppModel, [String], NSWindow) = await MainActor.run {
            let m = AppModel(readOnly: true)
            let c = SampleData.collection()
            m.docs = [CollectionDoc(file: c, url: URL(fileURLWithPath: "/dev/null"))]
            m.selectedCollectionID = m.docs.first?.id
            m.settings.expandedFolders = (c.collection ?? []).compactMap { if case .folder(let f) = $0 { return f.id }; return nil }
            m.openTabs = []; m.selection = nil
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 800),
                             styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: ContentView().environment(m))
            return (m, (c.collection ?? []).allRequests.map(\.id), w)
        }
        @MainActor func table() -> NSTableView? {
            func all(_ v: NSView) -> [NSTableView] { (v as? NSTableView).map { [$0] } ?? v.subviews.flatMap(all) }
            guard let root = window.contentView else { return nil }
            root.layoutSubtreeIfNeeded()
            return all(root).min { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }
        }
        func wait(_ ok: @MainActor () -> Bool) async -> Bool {
            for _ in 0..<60 {
                if await MainActor.run(body: { ok() }) { return true }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            return false
        }
        let rows = await wait { (table()?.numberOfRows ?? 0) > 4 }
        if rows, ids.count >= 2 {
            // Row 0 is the header, row 1 the collection; the folder and its requests follow (all open).
            let pick = [2, 3]
            await MainActor.run { table()?.selectRowIndexes(IndexSet(pick[0...0]), byExtendingSelection: false) }
            let opened = await wait { model.selection != nil && model.sidebarItems.count == 1 }
            let first = await MainActor.run { model.selection }
            check(opened && first != nil, "barra lateral: una fila seleccionada se abre en una pestaña, como antes")
            await MainActor.run { table()?.selectRowIndexes(IndexSet(pick), byExtendingSelection: false) }
            let multiple = await wait { model.sidebarItems.count == 2 }
            try? await Task.sleep(nanoseconds: 300_000_000)
            let (still, tabs, listed) = await MainActor.run { (model.selection, model.openTabs.count, table()?.selectedRowIndexes.count ?? 0) }
            check(multiple && still == first && tabs == 1 && listed == 2,
                  "barra lateral: con dos filas seleccionadas la pestaña no cambia y la lista conserva las dos (\(listed))")
            let n = await MainActor.run { model.bulkTargets(model.sidebarItems).requestIDs.count }
            check(n >= 1, "barra lateral: la selección múltiple da peticiones para «Editar N peticiones…» (\(n))")
        } else {
            info.append("SKIP barra lateral con varias filas: la lista no apareció en la ventana")
        }
        await MainActor.run { window.close() }
        return (results, info)
    }
}
