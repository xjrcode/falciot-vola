import SwiftUI
import AppKit

/// The sidebar's density and its own outline (`SidebarDensity`, `SidebarOutlineRow`). Offline: the setting is saved
/// and read back; the outline's rows and arrow keys; then the real window (`ContentView` on a read-only model holding
/// only demo data, in a window that is never shown) measured at each density, switched live in the same window.
enum SelfTestSidebar {
    struct Result: Sendable { let ok: Bool; let what: String }

    static func run() async -> (results: [Result], info: [String]) {
        var results: [Result] = [], info: [String] = []
        func check(_ ok: Bool, _ what: String) { results.append(Result(ok: ok, what: what)) }

        // The setting: saved and read back; missing or unknown is Comfortable; a wrong type keeps the other settings.
        do {
            var s = AppSettings(); s.sidebarDensity = "compact"
            let back = (try? JSONEncoder().encode(s)).flatMap { try? JSONDecoder().decode(AppSettings.self, from: $0) }
            let old = try? JSONDecoder().decode(AppSettings.self, from: Data(#"{"timeoutMs":5000}"#.utf8))
            let wrong = try? JSONDecoder().decode(AppSettings.self, from: Data(#"{"sidebarDensity":3,"timeoutMs":5000}"#.utf8))
            check(back?.sidebarDensity == "compact" && SidebarDensity(setting: back?.sidebarDensity ?? "") == .compact
                  && old?.sidebarDensity == "comfortable" && SidebarDensity(setting: "huge") == .comfortable
                  && wrong?.sidebarDensity == "comfortable" && wrong?.timeoutMs == 5000,
                  "densidad de la barra lateral: se guarda y se lee; sin valor o desconocida, Amplia; un tipo erróneo no estropea el resto")
            // Through the settings file, only in a run with its own profile (never the person's settings).
            if Paths.profile != nil {
                let before = SettingsStore.load()
                var t = before; t.sidebarDensity = "cosy"
                SettingsStore.save(t)
                let read = SettingsStore.load().sidebarDensity
                SettingsStore.save(before)
                check(read == "cosy", "densidad de la barra lateral: persiste en settings.json (\(read))")
            } else {
                info.append("SKIP densidad de la barra lateral: settings.json solo con --profile")
            }
            check(SidebarDensity.allCases.map(\.rawValue) == ["comfortable", "cosy", "compact"]
                  && SidebarDensity.comfortable.fontSize(systemRowSize: .medium) == nil
                  && SidebarDensity.cosy.fontSize(systemRowSize: .medium) == 13 && SidebarDensity.compact.fontSize(systemRowSize: .large) == 13
                  && SidebarDensity.cosy.rowSize == .small && SidebarDensity.compact.minRowHeight == 20 && SidebarDensity.compact.minHeaderHeight == 22
                  && SidebarDensity.allCases.map(\.methodFont) == [10, 9, 9] && SidebarDensity.allCases.map(\.indentStep) == [12.5, 12.5, 10],
                  "densidad de la barra lateral: orden, letra, filas, sangría y etiquetas de método")
        }

        // The outline: a folder's rows only while it is open; arrows as in an outline.
        do {
            let tree = [TreeNode(id: "f1", name: "A", kind: .folder, children: [
                            TreeNode(id: "r1", name: "x", kind: .request("GET"), children: nil),
                            TreeNode(id: "f2", name: "B", kind: .folder, children: [TreeNode(id: "r2", name: "y", kind: .request("POST"), children: nil)])]),
                        TreeNode(id: "r3", name: "z", kind: .request("GET"), children: nil)]
            let all = SidebarOutlineRow.rows(tree, isOpen: { _ in true })
            let shut = SidebarOutlineRow.rows(tree, isOpen: { $0 != "f2" })
            check(all.map { "\($0.id)@\($0.level)" } == ["f1@1", "r1@2", "f2@2", "r2@3", "r3@1"]
                  && shut.map(\.id) == ["f1", "r1", "f2", "r3"] && shut[2].open == false && shut[1].open == nil,
                  "contorno propio: filas planas por nivel; una carpeta cerrada no muestra lo suyo")
            check(SidebarOutlineRow.key(open: true, selected: "f2", in: shut) == .toggle("f2")
                  && SidebarOutlineRow.key(open: true, selected: "f2", in: all) == .select("r2")
                  && SidebarOutlineRow.key(open: false, selected: "f2", in: all) == .toggle("f2")
                  && SidebarOutlineRow.key(open: false, selected: "r2", in: all) == .select("f2")
                  && SidebarOutlineRow.key(open: false, selected: "r3", in: all) == .none
                  && SidebarOutlineRow.key(open: true, selected: "r1", in: all) == .none,
                  "contorno propio: flechas derecha e izquierda abren, cierran y van a la carpeta de arriba")
        }

        // The real window, live at each density.
        struct Measure: Sendable {
            var rows = 0, expandable = 0
            var heights: [CGFloat] = []
            var selected: Int?
        }
        let (model, ids, window): (AppModel, (folder: String, sub: String), NSWindow) = await MainActor.run {
            let m = AppModel(readOnly: true)
            var c = SampleData.collection()
            var sub = Folder(); sub.name = "Administración"; sub.meta.sortKey = Num(9)
            var r = Request(); r.name = "Permisos"; r.method = "PATCH"; r.url = "https://example.com/admin"
            sub.children = [.request(r)]
            var folderID = ""
            if case .folder(var f)? = c.collection?.first {
                f.children = (f.children ?? []) + [.folder(sub)]
                folderID = f.id
                c.collection?[0] = .folder(f)
            }
            m.docs = [CollectionDoc(file: c, url: URL(fileURLWithPath: "/dev/null"))]
            m.selectedCollectionID = m.docs.first?.id
            m.settings.sidebarDensity = SidebarDensity.comfortable.rawValue
            m.settings.expandedFolders = [folderID, sub.id]
            m.openTabs = []; m.selection = nil
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 800),
                             styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: ContentView().environment(m))
            return (m, (folderID, sub.id), w)
        }

        @MainActor func sidebarTable() -> NSTableView? {
            func all(_ v: NSView) -> [NSTableView] { (v as? NSTableView).map { [$0] } ?? v.subviews.flatMap(all) }
            guard let root = window.contentView else { return nil }
            root.layoutSubtreeIfNeeded()
            return all(root).min { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }
        }
        @MainActor func measure() -> Measure {
            var m = Measure()
            guard let t = sidebarTable() else { return m }
            m.rows = t.numberOfRows
            m.heights = (0..<t.numberOfRows).map { t.rect(ofRow: $0).height }
            if let o = t as? NSOutlineView {
                m.expandable = (0..<o.numberOfRows).filter { o.isExpandable(o.item(atRow: $0)) }.count
            }
            m.selected = t.selectedRowIndexes.first
            return m
        }
        /// Waits for the list to settle: the same rows and heights twice in a row.
        func settled() async -> Measure {
            var last = Measure(rows: -1)
            for _ in 0..<60 {
                try? await Task.sleep(nanoseconds: 50_000_000)
                let now = await MainActor.run { measure() }
                if now.rows > 0, now.rows == last.rows, now.heights == last.heights, now.selected == last.selected { return now }
                last = now
            }
            return last
        }

        // Rows: the "Requests" header row, the collection, Usuarios, its 3 requests, Administración and its request, and
        // the root request.
        let expected = 9
        _ = await settled()
        // A row selected, as a click would: the selection goes through the model and back to the list.
        await MainActor.run { model.selection = .item(ids.sub) }
        var measured: [SidebarDensity: Measure] = [:]
        for d in [SidebarDensity.comfortable, .cosy, .compact, .comfortable] {
            await MainActor.run { model.settings.sidebarDensity = d.rawValue }
            let m = await settled()
            let rows = Array(m.heights.dropFirst())     // row 0 is the header row
            let header = m.heights.first ?? 0
            info.append("INFO barra lateral \(d.rawValue): \(m.rows) filas; alto de fila \(Set(rows).sorted().map { "\($0)" }.joined(separator: "/")) pt; cabecera \(header) pt; seleccionada \(m.selected.map(String.init) ?? "ninguna")")
            if measured[d] == nil { measured[d] = m }
            let want: ClosedRange<CGFloat> = d == .compact ? 20...22 : d == .cosy ? 24...24 : 24...44
            check(m.rows == expected && rows.allSatisfy { want.contains($0) } && Set(rows).count == 1,
                  "densidad \(d.rawValue) en la ventana real: \(m.rows) filas de \(expected), todas de \(rows.first ?? 0) pt (\(want.lowerBound)–\(want.upperBound))")
            check(m.expandable == 0, "densidad \(d.rawValue): la lista no puede plegar ninguna fila por su cuenta (\(m.expandable))")
            check(await MainActor.run { model.isExpanded(ids.folder) && model.isExpanded(ids.sub) } && m.selected == measured[.comfortable]?.selected && m.selected != nil,
                  "densidad \(d.rawValue): lo abierto y la selección siguen igual tras el cambio")
        }
        if let c = measured[.comfortable]?.heights.dropFirst().first, let y = measured[.cosy]?.heights.dropFirst().first,
           let k = measured[.compact]?.heights.dropFirst().first {
            check(c >= y && y > k, "densidad: Amplia (\(c)) ≥ Media (\(y)) > Compacta (\(k))")
        }

        // The selected row's band is the app's grey one: the list draws none of its own, also with the row focused (a
        // focused list's rows are emphasised: accent band, white text).
        let band: (Bool, Bool)? = await MainActor.run {
            guard let t = sidebarTable(), let i = t.selectedRowIndexes.first, let row = t.rowView(atRow: i, makeIfNecessary: true) else { return nil }
            row.isEmphasized = true
            return (t.selectionHighlightStyle == .none, row.interiorBackgroundStyle == .normal)
        }
        check(band.map { $0.0 && $0.1 } ?? false,
              "sidebar: the selected row is drawn by the app, with its own colours also when focused (\(String(describing: band)))")

        // Folding goes through the model only: closing Administración takes exactly its one row away.
        await MainActor.run { model.setExpanded(ids.sub, false) }
        let folded = await settled()
        await MainActor.run { model.setExpanded(ids.sub, true) }
        let reopened = await settled()
        check(folded.rows == expected - 1 && reopened.rows == expected, "contorno propio: plegar una carpeta quita sus filas, y abrirla las devuelve (\(folded.rows), \(reopened.rows))")

        // Arrow keys on the list, sent to it as key events: left closes the selected open folder, right opens it.
        let keys: (Bool, Bool)? = await MainActor.run {
            guard let t = sidebarTable() else { return nil }
            window.makeFirstResponder(t)
            @MainActor func press(_ code: UInt16, _ char: Int) {
                let s = String(Character(UnicodeScalar(char)!))
                if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.numericPad, .function], timestamp: 0,
                                            windowNumber: window.windowNumber, context: nil, characters: s,
                                            charactersIgnoringModifiers: s, isARepeat: false, keyCode: code) {
                    window.sendEvent(e)
                }
            }
            press(123, NSLeftArrowFunctionKey)
            let closed = !model.isExpanded(ids.sub)
            press(124, NSRightArrowFunctionKey)
            return (closed, model.isExpanded(ids.sub))
        }
        if let keys {
            info.append("INFO barra lateral: flecha izquierda cierra \(keys.0), derecha abre \(keys.1)")
            check(keys.0 && keys.1, "contorno propio: las flechas izquierda y derecha pliegan y despliegan la carpeta seleccionada")
        } else {
            check(false, "contorno propio: no se encontró la lista de la barra lateral")
        }
        // Up and down arrows are the list's own: from the collection's row, Up stays (the header row above it is not
        // selectable) and Down goes to the next row.
        await MainActor.run { model.selection = .collection(model.docs.first?.id ?? "") }
        let atCollection = await settled().selected
        let upDown: (Int?, Int?) = await MainActor.run {
            guard let t = sidebarTable() else { return (nil, nil) }
            window.makeFirstResponder(t)
            @MainActor func press(_ code: UInt16, _ char: Int) {
                let s = String(Character(UnicodeScalar(char)!))
                if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.numericPad, .function], timestamp: 0,
                                            windowNumber: window.windowNumber, context: nil, characters: s,
                                            charactersIgnoringModifiers: s, isARepeat: false, keyCode: code) {
                    window.sendEvent(e)
                }
            }
            press(126, NSUpArrowFunctionKey)
            let up = t.selectedRowIndexes.first
            press(125, NSDownArrowFunctionKey)
            return (up, t.selectedRowIndexes.first)
        }
        info.append("INFO barra lateral: fila de la colección \(atCollection.map(String.init) ?? "-"), tras ↑ \(upDown.0.map(String.init) ?? "-"), tras ↓ \(upDown.1.map(String.init) ?? "-")")
        check(atCollection == 1 && upDown.0 == 1 && upDown.1 == 2,
              "barra lateral: las flechas arriba y abajo recorren las filas y no seleccionan la cabecera")
        // The outline is cached: a new selection or a send redraws the sidebar without building the tree again; a change
        // to the collection does build it again.
        let before = await MainActor.run { SidebarCache.treeBuilds }
        await MainActor.run { model.selection = .item(ids.sub) }
        _ = await settled()
        await MainActor.run { _ = model.sending.insert(ids.sub) }
        _ = await settled()
        await MainActor.run { _ = model.sending.remove(ids.sub) }
        _ = await settled()
        let afterRedraws = await MainActor.run { SidebarCache.treeBuilds }
        await MainActor.run { model.rename(ids.sub, to: "Administración 2") }
        _ = await settled()
        let afterChange = await MainActor.run { SidebarCache.treeBuilds }
        info.append("INFO sidebar: trees built \(before) → \(afterRedraws) (selection, send) → \(afterChange) (change)")
        check(afterRedraws == before && afterChange > afterRedraws,
              "sidebar: selection and sends redraw without rebuilding the tree; a change to the collection rebuilds it (\(before), \(afterRedraws), \(afterChange))")
        await MainActor.run { window.close() }
        for d in SidebarDensity.allCases {
            let r = await iconSlots(d)
            check(r.ok, r.what)
            info.append(r.info)
        }
        // Opening and closing every folder of the current collection, nested ones too; another collection's stay.
        let fold: (Bool, Bool, Bool, Bool) = await MainActor.run {
            let m = AppModel(readOnly: true)
            var inner = Folder(); inner.name = "Refunds"
            var outer = Folder(); outer.name = "Orders"; outer.children = [.folder(inner)]
            var other = Folder(); other.name = "Items"
            var file = CollectionFile(); file.collection = [.folder(outer), .folder(other)]
            let doc = CollectionDoc(file: file, url: URL(fileURLWithPath: "/dev/null"))
            m.docs = [doc]; m.selectedCollectionID = doc.id
            m.settings.expandedFolders = ["fld_elsewhere", other.id]
            let before = !m.allFoldersExpanded
            m.setAllFoldersExpanded(true)
            let opened = m.allFoldersExpanded && Set(m.settings.expandedFolders) == ["fld_elsewhere", outer.id, inner.id, other.id]
            m.setAllFoldersExpanded(false)
            let closed = m.settings.expandedFolders == ["fld_elsewhere"] && !m.allFoldersExpanded
            return (before, opened, closed, file.collection?.folderIDs == [outer.id, inner.id, other.id])
        }
        check(fold.0 && fold.1 && fold.2 && fold.3,
              "barra lateral: desplegar y plegar todas las carpetas de la colección, también las anidadas; las de otras colecciones no cambian (\(fold))")
        // What a new tab opens on: a GraphQL operation on its query, a module on its authentication, the rest as before.
        let opens: (Bool, Bool, Bool, Bool) = await MainActor.run {
            let m = AppModel(readOnly: true)
            var op = Request(); op.name = "Books"; GraphQL.makeGraphQL(&op)
            var plain = Request(); plain.name = "Health"
            var mod = Folder(); mod.name = "Bookshop GraphQL"; mod.module = FolderModule(kind: FolderModule.graphQL, url: "https://shop.example.test/graphql")
            mod.children = [.request(op)]
            var other = Folder(); other.name = "Orders"
            var file = CollectionFile(); file.collection = [.folder(mod), .folder(other), .request(plain)]
            let doc = CollectionDoc(file: file, url: URL(fileURLWithPath: "/dev/null"))
            m.docs = [doc]; m.selectedCollectionID = doc.id
            return (m.viewState(for: .item(op.id)).requestTab == .body, m.viewState(for: .item(plain.id)).requestTab == .params,
                    m.viewState(for: .item(mod.id)).folderTab == 2, m.viewState(for: .item(other.id)).folderTab == 0)
        }
        check(opens.0 && opens.1 && opens.2 && opens.3,
              "pestañas: una operación GraphQL se abre en su consulta y un módulo en su autenticación; el resto, en la primera sección (\(opens))")
        return (results, info)
    }

    /// Where each probe row's icon ends and text starts, by row.
    @MainActor private final class SlotProbe {
        var icon: [Int: CGFloat] = [:]
        var text: [Int: CGFloat] = [:]
    }

    /// The rows' icon slot at density `d`, in the sidebar list in a window that is never shown: on one level, rows of
    /// every kind (the collection's box, a folder with its chevron, an item that cannot be sent, requests with the
    /// narrowest and the widest method badges) start their text on the same x; the symbols' slots end on one x,
    /// `iconGap` before it; and every method badge fits in the room before the text (`methodRoom`). Then every symbol
    /// of `SidebarSymbol` as a row draws it, rasterised: its ink the width the table gives at `iconHeight` and
    /// centred in the `iconWidth` slot, within 0.5 pt; and each method badge's ink starts where the row's
    /// chevron slot does (up to 1.5 pt after it: the first letter's own margin).
    static func iconSlots(_ d: SidebarDensity) async -> (ok: Bool, what: String, info: String) {
        let (probe, window, count) = await MainActor.run { () -> (SlotProbe, NSWindow, Int) in
            let probe = SlotProbe()
            // The GraphQL and Business Central modules' rows are a folder's: they have the chevron too.
            let symbols: [SidebarSymbol] = [.collection, .folder, .other, .graphQLModule, .businessCentralModule]
            let methods = ["GET", "PATCH", "HEAD", "DELETE"]
            let list = List {
                ForEach(symbols.indices, id: \.self) { i in
                    Label {
                        Text(verbatim: symbols[i].rawValue)
                            .onGeometryChange(for: CGFloat.self, of: { $0.frame(in: .global).minX }) { probe.text[i] = $0 }
                    } icon: {
                        SidebarSymbolIcon(symbols[i])
                            .onGeometryChange(for: CGFloat.self, of: { $0.frame(in: .global).maxX }) { probe.icon[i] = $0 }
                    }
                    .sidebarIndent(level: 2, disclosure: i == 1 || i >= 3 ? SidebarDisclosureState(open: false, toggle: {}) : nil)
                    .sidebarDensityRow()
                }
                ForEach(methods.indices, id: \.self) { k in
                    let i = symbols.count + k
                    MethodRowLabel(method: methods[k]) {
                        Text(verbatim: methods[k])
                            .onGeometryChange(for: CGFloat.self, of: { $0.frame(in: .global).minX }) { probe.text[i] = $0 }
                    }
                    .sidebarIndent(level: 2)
                    .sidebarDensityRow()
                }
            }
            .sidebarDensity(d)
            .environment(\.sidebarDensity, d)
            let w = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 300, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: list.frame(width: 300, height: 400))
            w.orderBack(nil)
            return (probe, w, symbols.count + methods.count)
        }
        let symbolCount = 5
        for _ in 0..<60 {
            try? await Task.sleep(nanoseconds: 50_000_000)
            if await MainActor.run(body: { probe.text.count >= count && probe.icon.count >= symbolCount }) { break }
        }
        return await MainActor.run {
            window.orderOut(nil); window.close()
            let texts = (0..<count).compactMap { probe.text[$0] }, ends = (0..<symbolCount).compactMap { probe.icon[$0] }
            let symbolTexts = Array(texts.prefix(symbolCount)), methodTexts = Array(texts.dropFirst(symbolCount))
            let methodSpread = (methodTexts.max() ?? 0) - (methodTexts.min() ?? 0)
            // A request's name starts `iconGap` after the widest badge's room, which starts where the chevron slot does.
            let methodShift = (symbolTexts.first ?? 0) - (methodTexts.first ?? 0) - (d.chevronSlot + d.chevronGap + d.iconWidth - d.methodRoom)
            let textSpread = (symbolTexts.max() ?? 0) - (symbolTexts.min() ?? 0), endSpread = (ends.max() ?? 0) - (ends.min() ?? 0)
            let start = texts.first ?? 0
            let gap = start - (ends.first ?? 0)
            // The method badges' own widths: each fits in the room before the text (chevron slot, gap, icon slot).
            let badges = ["GET", "PATCH", "HEAD", "DELETE", "OPTIONS", "QUERY", "POST", "PUT", "GQL", "GQLQ", "GQLM", "GQLS"].map { m in
                NSHostingView(rootView: MethodLabel(method: m).environment(\.sidebarDensity, d)).fittingSize.width
            }
            let ink = symbolInk(d)
            let ok = texts.count == count && ends.count == symbolCount && textSpread < 0.5 && methodSpread < 0.5 && abs(methodShift) < 0.5 && endSpread < 0.5 && abs(gap - d.iconGap) < 0.5
                && badges.allSatisfy { $0 > 0 && $0 <= d.methodRoom } && ink.bad.isEmpty
            let what = "sidebar icon slot, \(d.rawValue): on one level the collection, a folder, a GraphQL module and a Business Central module with their chevrons, and an item that cannot be sent start their text on the same x (spread \(textSpread) pt), the requests (GET, PTCH, HEAD, DEL) theirs on one x too (spread \(methodSpread) pt), \(d.iconGap) pt after the widest badge's room (off by \(methodShift) pt); the symbols' texts, \(d.iconGap) pt after the symbols' slots, which end on one x (spread \(endSpread) pt, gap \(gap)); every method badge fits in the \(d.methodRoom) pt before the text (widest \(badges.max() ?? 0) pt); every symbol is drawn at \(d.iconHeight) pt, or smaller so that its ink is no wider than the slot, its ink the width the table gives and centred in the \(d.iconWidth) pt slot, within 0.5 pt, and every method badge's ink starts where the chevron slot does (off: \(ink.bad))"
            let info = "INFO sidebar icon slot, \(d.rawValue): text starts \(texts.map { String(format: "%.1f", $0) }.joined(separator: ", ")); method badges \(badges.map { String(format: "%.1f", $0) }.joined(separator: ", ")) pt; ink (w x h, right edge from the slot's): \(ink.rows.joined(separator: "; "))"
            return (ok, what, info)
        }
    }

    /// The ink box of `view` drawn at 4x, in points from its own top left.
    @MainActor
    static func inkBox<V: View>(_ view: V) -> (size: CGSize, ink: CGRect)? {
        let r = ImageRenderer(content: view)
        r.scale = 4
        guard let cg = r.cgImage, let data = cg.dataProvider?.data, let bytes = CFDataGetBytePtr(data),
              cg.bitsPerPixel == 32 else { return nil }
        // The alpha byte of each pixel (premultiplied RGBA or ARGB, by the image's own layout).
        let alphaFirst = [CGImageAlphaInfo.premultipliedFirst, .first, .noneSkipFirst].contains(cg.alphaInfo)
        let little = cg.bitmapInfo.contains(.byteOrder32Little)
        let offset = (alphaFirst != little) ? 0 : 3
        var l = cg.width, rr = -1, t = cg.height, b = -1
        for y in 0..<cg.height {
            for x in 0..<cg.width where bytes[y * cg.bytesPerRow + x * 4 + offset] > 127 {
                l = min(l, x); rr = max(rr, x); t = min(t, y); b = max(b, y)
            }
        }
        guard rr >= l else { return nil }
        let size = CGSize(width: CGFloat(cg.width) / 4, height: CGFloat(cg.height) / 4)
        return (size, CGRect(x: CGFloat(l) / 4, y: CGFloat(t) / 4, width: CGFloat(rr + 1 - l) / 4, height: CGFloat(b + 1 - t) / 4))
    }

    /// Every symbol of `SidebarSymbol` and every method badge as a row draws it at density `d` (see `iconSlots`): what
    /// is off, and a line per icon.
    @MainActor
    static func symbolInk(_ d: SidebarDensity) -> (bad: [String], rows: [String]) {
        let pad: CGFloat = 10
        var bad: [String] = [], rows: [String] = []
        let fmt = { (v: CGFloat) in String(format: "%.2f", v) }
        for symbol in SidebarSymbol.allCases {
            let view = SidebarSymbolIcon(symbol).foregroundStyle(Color.black).padding(pad).environment(\.sidebarDensity, d)
            guard let (size, ink) = inkBox(view) else { bad.append("\(symbol.rawValue) not drawn"); continue }
            let want = symbol.ink.width * symbol.fontSize(d)
            let right = ink.midX - size.width / 2
            let sizeOK = abs(ink.width - want) <= 0.5
            rows.append("\(symbol.rawValue) \(fmt(ink.width))x\(fmt(ink.height)) centre \(fmt(right))")
            if !sizeOK || abs(right) > 0.5 { bad.append("\(symbol.rawValue) \(fmt(ink.width))x\(fmt(ink.height)), centre \(fmt(right)) off the slot's") }
        }
        for m in ["GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS", "QUERY"] {
            let pad = d.chevronSlot + d.chevronGap + 10
            let view = MethodRowIcon(method: m).padding(pad).environment(\.sidebarDensity, d).environment(\.colorScheme, .light)
            guard let (size, ink) = inkBox(view) else { bad.append("\(m) not drawn"); continue }
            // The badge starts where the row's chevron slot would: `methodRoom` before the icon slot's trailing edge.
            let left = ink.minX - (size.width - pad - d.methodRoom)
            rows.append("\(m) \(fmt(ink.width)) left \(fmt(left))")
            if left < -0.5 || left > 1.5 { bad.append("\(m) left edge \(fmt(left))") }
        }
        return (bad, rows)
    }
}
