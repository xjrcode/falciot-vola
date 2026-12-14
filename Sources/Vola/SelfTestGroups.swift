import SwiftUI
import AppKit

/// Groups of collections (Groups.swift): the file (round trip; a collection without a group written byte for byte as
/// before; a `group` of the wrong type), export and import, names (trimmed, case ignored), the picker's filter, order
/// and search as data, putting collections in groups and renaming a group, the pills' colours and contrast, the
/// strings, and the real picker with the filter on. Offline; files only in `<folder>/groups-<uuid>`, removed afterwards.
enum SelfTestGroups {
    struct Result: Sendable { let ok: Bool; let what: String }

    /// An invented collection: two requests to `api.example.com`, one in a folder.
    static func sample(_ group: String? = nil) -> CollectionFile {
        var c = CollectionFile()
        c.name = "Bookshop"
        c.group = group
        c.meta = Meta(id: "wrk_bookshop01", description: nil, sortKey: nil)
        var a = Request(); a.meta = Meta(id: "req_books01", description: nil, sortKey: Num(1)); a.name = "List books"; a.url = "https://api.example.com/books"
        var f = Folder(); f.meta = Meta(id: "fld_orders01", description: nil, sortKey: Num(2)); f.name = "Orders"
        var b = Request(); b.meta = Meta(id: "req_orders01", description: nil, sortKey: Num(3)); b.name = "Place an order"; b.method = "POST"
        b.url = "https://api.example.com/orders"
        f.children = [.request(b)]
        c.collection = [.request(a), .folder(f)]
        return c
    }

    /// The text written for `sample()`: no `group` key, every other key where it always was.
    static let golden = """
    type: collection.vola
    schema_version: '1.0'
    name: Bookshop
    meta:
      id: wrk_bookshop01
    collection:
    - url: https://api.example.com/books
      name: List books
      meta:
        id: req_books01
        sortKey: 1
      method: GET
    - name: Orders
      meta:
        id: fld_orders01
        sortKey: 2
      children:
      - url: https://api.example.com/orders
        name: Place an order
        meta:
          id: req_orders01
          sortKey: 3
        method: POST
    environments:
      data: {}

    """

    static func run(folder: URL) async -> (results: [Result], info: [String]) {
        var results: [Result] = [], info: [String] = []
        func check(_ ok: Bool, _ what: String) { results.append(Result(ok: ok, what: what)) }
        let dir = folder.appendingPathComponent("groups-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. The file: `group:` right after the name, read back; through the data folder as the app saves and loads it.
        let c = sample("Shops")
        let text = YAMLIO.encode2(c)
        check(text.contains("\nname: Bookshop\ngroup: Shops\nmeta:\n") && text.components(separatedBy: "group:").count == 2
              && (try? YAMLIO.decode(text)) == c,
              "collection group: one top-level `group:` right after the name, read back the same")
        let doc = CollectionDoc(file: c, url: dir.appendingPathComponent("bookshop.yaml"))
        let saved = FolderStore.save(doc) == nil
        let loaded = FolderStore.load(folder: dir)
        check(saved && loaded.docs.count == 1 && loaded.docs.first?.file.group == "Shops" && loaded.docs.first?.file == c,
              "collection group: kept by a save and a load of the data folder")

        // 2. Without a group the file is what it was before groups existed.
        let plain = YAMLIO.encode2(sample())
        check(plain == golden && !plain.contains("group"), "collection group: a collection without one is written byte for byte as before")
        var demoOK = 0, demoAll = 0
        if let root = SelfTest.sourceRoot,
           let files = try? FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("demo"), includingPropertiesForKeys: nil) {
            for f in files where f.pathExtension == "yaml" {
                demoAll += 1
                if let t = try? String(contentsOf: f, encoding: .utf8), let d = try? YAMLIO.decode(t), YAMLIO.encode2(d) == t { demoOK += 1 }
            }
        }
        check(demoAll > 0 && demoOK == demoAll, "collection group: the demo collections (no group) are written back byte for byte (\(demoOK) of \(demoAll))")
        var once = sample(); once.group = "Ops"; once.group = "  "
        check(YAMLIO.encode2(once) == golden, "collection group: a blank group is not written")

        // 3. A hand-edited file: a group that is not a text, or blank, is none; the file is still read.
        let asList = text.replacingOccurrences(of: "group: Shops\n", with: "group:\n- a\n- b\n")
        let blank = text.replacingOccurrences(of: "group: Shops\n", with: "group: '   '\n")
        let spaced = text.replacingOccurrences(of: "group: Shops\n", with: "group: \"  Back\\noffice\\t \"\n")
        let l = try? YAMLIO.decode(asList), b = try? YAMLIO.decode(blank), s = try? YAMLIO.decode(spaced)
        check(l != nil && l?.group == nil && l?.collection == c.collection && b != nil && b?.group == nil && s?.group == "Back office",
              "collection group: a list or a blank group reads as none (the rest of the file is read), line breaks and tabs become spaces")
        check(CollectionGroup.normalized("  Shops ") == "Shops" && CollectionGroup.normalized(" \n\t ") == nil && CollectionGroup.normalized(nil) == nil
              && CollectionGroup.key("Shops") == CollectionGroup.key("sHOPS"),
              "collection group: names trimmed, blank is none, compared without case")

        // 4. Export and import: Vola's own format keeps it; Insomnia's leaves it out (it has no groups of collections)
        // and reading that back invents none; Postman's leaves it out and says so.
        check(((try? Importer.fromText(text, name: nil))?.collections.first?.group) == "Shops", "collection group: importing a Vola file keeps it")
        var stripped = Secrets.stripped(c); stripped.secrets = nil
        check(((try? Importer.fromText(YAMLIO.encode2(stripped), name: nil))?.collections.first?.group) == "Shops",
              "collection group: Vola's own export, imported again, keeps it")
        let insomnia = (try? InsomniaFormat.yaml(c)) ?? ""
        let fromInsomnia = (try? Importer.fromText(insomnia, name: nil))?.collections.first
        check(!insomnia.isEmpty && !insomnia.contains("group") && fromInsomnia != nil && fromInsomnia?.group == nil
              && fromInsomnia.map(YAMLIO.encode2) == YAMLIO.encode2(sample()),
              "collection group: the Insomnia export leaves it out, and reading it back gives the same collection without a group")
        let postman = Postman.export(c)
        let fromPostman = (try? Importer.fromText(postman.collection.prettyJSON(), name: nil))?.collections.first
        check(!postman.collection.prettyJSON().contains("Shops") && postman.dropped[L("grupo de la colección")] == 1
              && fromPostman != nil && fromPostman?.group == nil && Postman.export(sample()).dropped.isEmpty,
              "collection group: the Postman export leaves it out and says so; importing it invents none")

        // 5. The picker's filter, order and search, as data.
        typealias E = CollectionGroup.Entry
        let entries = [E(id: "1", name: "Bookshop", group: "Shops"), E(id: "2", name: "Calendar", group: nil),
                       E(id: "3", name: "Countries", group: "Open data"), E(id: "4", name: "Music store", group: " shops "),
                       E(id: "5", name: "Notes", group: ""), E(id: "6", name: "Weather", group: "Open data")]
        let summary = CollectionGroup.summary(entries)
        check(summary.groups == ["Open data", "Shops"] && summary.ungrouped && summary.total == 6 && summary.keys == ["open data", "shops", ""],
              "collection group filter: offers each group once (case ignored) and No group; 6 collections (\(summary.groups))")
        func listed(_ t: Set<String>, _ q: String = "") -> [String] { CollectionGroup.listed(entries, ticked: t, query: q).map(\.name) }
        check(listed([]) == ["Countries", "Weather", "Bookshop", "Music store", "Calendar", "Notes"],
              "collection groups: listed by group, then name, the ones in no group last (\(listed([])))")
        let noGroups = [E(id: "1", name: "Zoo", group: nil), E(id: "2", name: "Atlas", group: nil)]
        let used = [entries[0].id: 10.0, entries[entries.count - 1].id: 30.0]
        let byUse = CollectionGroup.listed(entries, ticked: [], query: "", lastUsed: used)
        let rest = byUse.dropFirst(2).map(\.name)
        check(byUse.first?.id == entries[entries.count - 1].id && byUse.dropFirst().first?.id == entries[0].id
              && rest == rest.sorted { $0.localizedStandardCompare($1) == .orderedAscending },
              "groups: by last use, the last opened first whatever its group, the never opened after them by name")
        var withUse = AppSettings()
        withUse.collectionLastUsed = ["wrk_1": 12.5]; withUse.collectionSort = "recent"
        let again = (try? JSONEncoder().encode(withUse)).flatMap { try? JSONDecoder().decode(AppSettings.self, from: $0) }
        let old = try? JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        check(again?.collectionLastUsed == ["wrk_1": 12.5] && again?.collectionSort == "recent"
              && old?.collectionSort == "name" && old?.collectionLastUsed.isEmpty == true,
              "groups: the picker's order and the last-use dates are kept in the settings; older settings list by name")
        check(CollectionGroup.listed(noGroups, ticked: [], query: "").map(\.name) == ["Zoo", "Atlas"],
              "collection groups: with no group anywhere the order is the model's own, unchanged")
        check(listed(["shops"]) == ["Bookshop", "Music store"] && listed(["shops", ""]) == ["Bookshop", "Music store", "Calendar", "Notes"]
              && listed([""]) == ["Calendar", "Notes"],
              "collection group filter: one group, ticks adding up, No group (\(listed(["shops", ""])))")
        check(CollectionGroup.effective(["shops", "gone"], summary) == ["shops"] && CollectionGroup.effective(["gone"], summary).isEmpty,
              "collection group filter: a tick for a group no longer used is ignored, so it cannot hide everything")
        check(listed([], "open") == ["Countries", "Weather"] && listed([], "SHOP") == ["Bookshop", "Music store"] && listed(["open data"], "wea") == ["Weather"],
              "collection search: matches group names as well as names, inside the filter (\(listed([], "open")), \(listed([], "SHOP")))")

        // 6. Putting collections in groups and renaming a group, through the model (read-only: nothing is written).
        let model: (String?, [String?], [String], Set<String>, String?) = await MainActor.run {
            let m = AppModel(readOnly: true)
            func coll(_ id: String, _ name: String, _ g: String?) -> CollectionDoc {
                var f = CollectionFile(); f.name = name; f.group = g; f.meta = Meta(id: id, description: nil, sortKey: nil)
                return CollectionDoc(file: f, url: URL(fileURLWithPath: "/dev/null"))
            }
            m.docs = [coll("wrk_a", "Bookshop", "Shops"), coll("wrk_b", "Music store", nil), coll("wrk_c", "Weather", "Open data")]
            m.setGroup("wrk_b", "  shops ")             // the spelling in use is taken
            let moved = m.docs[1].file.group
            m.setGroupFilter("shops", true)
            m.renameGroup("SHOPS", to: " Stores ")
            let after = m.docs.map(\.file.group)
            let names = m.collectionGroups.groups
            let filter = m.collectionGroupFilter
            m.setGroup("wrk_c", "")
            return (moved, after, names, filter, m.docs[2].file.group)
        }
        check(model.0 == "Shops" && model.1 == ["Stores", "Stores", "Open data"] && model.2 == ["Open data", "Stores"] && model.3 == ["stores"] && model.4 == nil,
              "collection groups: moving takes the spelling in use; renaming changes every collection that has it and keeps the filter's tick; an empty name is no group (\(model))")

        // 7. Colours: stable and readable.
        check(CollectionGroup.colorIndex("Shops") == CollectionGroup.colorIndex("SHOPS") && CollectionGroup.colorIndex("Public") == 0
              && CollectionGroup.colorIndex("Admin") == 4 && CollectionGroup.colorIndex("Beta") == 7 && CollectionGroup.colorIndex("Catalogue") == 6,
              "group colours: the same name gets the same colour at every launch, whatever its case")
        let contrast = colourContrast()
        info.append("INFO group colours: lowest contrast light \(String(format: "%.2f", contrast.light)), dark \(String(format: "%.2f", contrast.dark))")
        check(contrast.light >= 3 && contrast.dark >= 3 && contrast.bad.isEmpty,
              "group colours: every pill's text is at least 3:1 on its fill over light and dark backgrounds, also on a selected row (lowest \(String(format: "%.2f", min(contrast.light, contrast.dark))); \(contrast.bad))")
        check(Set(CollectionGroup.paletteHex.map(\.light)).count == 8 && Set(CollectionGroup.paletteHex.map(\.dark)).count == 8, "group colours: 8 different colours")

        // 8. Strings: the owner's texts in English and Catalan; the others translated.
        let en = SelfTest.localizationTable("en"), ca = SelfTest.localizationTable("ca"), es = SelfTest.localizationTable("es")
        let want: [(String, String, String)] = [
            ("Grupo", "Group", "Grup"), ("Sin grupo", "No group", "Sense grup"), ("Sin grupo (menú)", "No Group", "Sense grup"),
            ("Mover al grupo", "Move to Group", "Mou al grup"), ("Grupo nuevo…", "New Group…", "Grup nou…"), ("Grupo nuevo", "New Group", "Grup nou"),
            ("Renombrar el grupo «%@»…", "Rename Group “%@”…", "Canvia el nom del grup «%@»…"), ("Renombrar el grupo", "Rename Group", "Canvia el nom del grup"),
        ]
        let wrong = want.filter { en[$0.0] != $0.1 || ca[$0.0] != $0.2 }.map(\.0)
        let others = ["Mostrar todo", "Filtrar por grupo", "%d de %d colecciones visibles", "Grupo: %@", "grupo de la colección",
                      "Ordenar", "Grupo y nombre", "Último uso", "Ordenar y filtrar por grupo"]
            .filter { en[$0]?.isEmpty != false || ca[$0]?.isEmpty != false }
        check(wrong.isEmpty && others.isEmpty && es["Sin grupo (menú)"] == "Sin grupo",
              "collection groups: the texts in English and Catalan as given, the others translated, the Spanish menu item (\(wrong), \(others))")

        // 9. The real picker (a view never shown, read-only model): the filter takes rows away and gives them back.
        let heights: (CGFloat, CGFloat, CGFloat) = await MainActor.run {
            let m = AppModel(readOnly: true)
            m.docs = entries.map { e in
                var f = CollectionFile(); f.name = e.name; f.group = e.group; f.meta = Meta(id: "wrk_" + e.id, description: nil, sortKey: nil)
                return CollectionDoc(file: f, url: URL(fileURLWithPath: "/dev/null"))
            }
            m.selectedCollectionID = m.docs.first?.id
            let host = NSHostingView(rootView: CollectionPicker(close: {}, run: { _ in }).environment(m))
            let all = host.fittingSize.height
            m.setGroupFilter("shops", true)
            host.layoutSubtreeIfNeeded()
            let two = host.fittingSize.height
            m.collectionGroupFilter = []
            host.layoutSubtreeIfNeeded()
            return (all, two, host.fittingSize.height)
        }
        info.append("INFO collection picker height: \(heights.0) pt with 6 collections, \(heights.1) pt with Shops ticked, \(heights.2) pt after Show All")
        check(heights.1 < heights.0 && heights.2 == heights.0, "collection picker: the filter takes rows away and Show All gives them back (\(heights))")
        return (results, info)
    }

    // MARK: contrast

    static func luminance(_ c: NSColor) -> CGFloat {
        guard let s = c.usingColorSpace(.sRGB) else { return 0 }
        func lin(_ v: CGFloat) -> CGFloat { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(s.redComponent) + 0.7152 * lin(s.greenComponent) + 0.0722 * lin(s.blueComponent)
    }
    static func ratio(_ a: NSColor, _ b: NSColor) -> CGFloat {
        let x = luminance(a), y = luminance(b)
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }
    static func rgb(_ v: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((v >> 16) & 0xff) / 255, green: CGFloat((v >> 8) & 0xff) / 255, blue: CGFloat(v & 0xff) / 255, alpha: 1)
    }
    /// `top` at `alpha` over `bottom`.
    static func over(_ top: NSColor, _ alpha: CGFloat, _ bottom: NSColor) -> NSColor {
        guard let t = top.usingColorSpace(.sRGB), let b = bottom.usingColorSpace(.sRGB) else { return bottom }
        return NSColor(srgbRed: t.redComponent * alpha + b.redComponent * (1 - alpha), green: t.greenComponent * alpha + b.greenComponent * (1 - alpha),
                       blue: t.blueComponent * alpha + b.blueComponent * (1 - alpha), alpha: 1)
    }
    /// Each colour as its appearance resolves it: its text on its own fill over a range of backgrounds (light: white to
    /// #DCDCDC; dark: #1E1E1E to #383838; and each under the picker's selected-row tint, the accent at 12 %), and on the
    /// background alone.
    static func colourContrast() -> (light: CGFloat, dark: CGFloat, bad: [String]) {
        var bad: [String] = []
        func lowest(_ appearance: NSAppearance.Name, _ greys: [UInt32]) -> CGFloat {
            var low = CGFloat.infinity
            NSAppearance(named: appearance)?.performAsCurrentDrawingAppearance {
                let accent = NSColor.brand
                let backgrounds = greys.map(rgb) + greys.map { over(accent, 0.12, rgb($0)) }
                for (i, c) in CollectionGroup.palette.enumerated() {
                    guard let text = c.usingColorSpace(.sRGB) else { bad.append("\(i) unresolved"); continue }
                    for bg in backgrounds {
                        let r = min(ratio(text, over(text, CollectionGroup.fillOpacity, bg)), ratio(text, bg))
                        if r < 3 { bad.append(String(format: "%@ %d: %.2f", appearance.rawValue, i, r)) }
                        low = min(low, r)
                    }
                }
            }
            return low
        }
        return (lowest(.aqua, [0xFFFFFF, 0xF2F2F2, 0xE8E8E8, 0xDCDCDC]), lowest(.darkAqua, [0x1E1E1E, 0x262626, 0x2E2E2E, 0x383838]), bad)
    }
}

extension YAMLIO {
    /// The collection's text, or "" (for comparisons in the self-test).
    static func encode2(_ c: CollectionFile) -> String { (try? encode(c)) ?? "" }
}
