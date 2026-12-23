import SwiftUI
import AppKit

/// The find bar of the response body (ResponseFind.swift): the matcher as data (plain text, regular expressions, case,
/// an expression that does not compile, the cap, cancelling, a 2 MB text), then the code view with matches: where they
/// are once rows are collapsed, the collapsed row opened for the match the bar goes to, the boxes it paints, and the
/// keys. Views are never put on screen; no files, no network, invented text.
/// `VOLA_SELFTEST_ONLY=find` runs these alone; with `VOLA_FIND_SNAPSHOT=<folder>` it also writes pictures there
/// (the bar and the code view, drawn off screen) to look at.
enum SelfTestFind {
    struct Result: Sendable { let ok: Bool; let what: String }

    static func run() async -> [Result] {
        var results: [Result] = []
        func check(_ ok: Bool, _ what: String) { results.append(Result(ok: ok, what: "find: " + what)) }
        func ranges(_ o: FindMatcher.Outcome) -> [NSRange] { if case .matches(let r, _) = o { return r } else { return [] } }
        func texts(_ q: FindQuery, _ text: String) -> [String] {
            ranges(FindMatcher.find(q, in: text)).map { (text as NSString).substring(with: $0) }
        }

        // Plain text.
        let body = "{\n  \"Id\": 41,\n  \"name\": \"a.b(c\",\n  \"id\": 7,\n  \"note\": \"IDs: axb(c\"\n}"
        check(texts(FindQuery(text: "id"), body) == ["Id", "id", "ID"], "plain text ignores case unless asked")
        check(texts(FindQuery(text: "id", caseSensitive: true), body) == ["id"], "plain text with case")
        check(texts(FindQuery(text: "a.b(c"), body) == ["a.b(c"], "plain text is taken literally (. and ( are not an expression)")
        check(FindMatcher.find(FindQuery(text: ""), in: body) == .matches([], capped: false), "nothing typed finds nothing")
        check(ranges(FindMatcher.find(FindQuery(text: "zzz"), in: body)).isEmpty, "a text that is not there finds nothing")

        // Regular expressions.
        check(texts(FindQuery(text: #"\d+"#, regex: true), body) == ["41", "7"], "an expression finds each number")
        check(texts(FindQuery(text: "a.b\\(c", regex: true), body) == ["a.b(c", "axb(c"], "an expression's . is any character")
        check(texts(FindQuery(text: #"^\s*"id""#, regex: true, caseSensitive: true), body) == ["  \"id\""], "^ is the start of each line, with case")
        check(texts(FindQuery(text: #"^\s*"id""#, regex: true), body).count == 2, "an expression ignores case unless asked")
        check(FindMatcher.find(FindQuery(text: "(", regex: true), in: body) == .invalid, "an expression that does not compile is said, not thrown")
        check(FindMatcher.find(FindQuery(text: "[a-", regex: true), in: body) == .invalid, "an unfinished class does not compile either")
        check(texts(FindQuery(text: "("), body).count == 2, "the same text as plain text is found")
        check(FindMatcher.find(FindQuery(text: "^", regex: true), in: body) == .matches([], capped: false)
              && FindMatcher.find(FindQuery(text: "z*", regex: true), in: body) == .matches([], capped: false),
              "an expression that matches nothing visible finds nothing, and ends")

        // Ranges are UTF-16, as the code view counts.
        let wide = "😀 café\nnaïve 😀 CAFÉ"
        check(texts(FindQuery(text: "café"), wide) == ["café", "CAFÉ"] && texts(FindQuery(text: "😀"), wide).count == 2,
              "accents and characters of two units are found whole")

        // The cap, and cancelling.
        let many = String(repeating: "ab ", count: 500)
        check(FindMatcher.find(FindQuery(text: "a"), in: many, limit: 10) == .matches((0..<10).map { NSRange(location: $0 * 3, length: 1) }, capped: true),
              "no more than the limit is kept, and it is said")
        check(FindMatcher.find(FindQuery(text: "a"), in: many, limit: 500) == .matches((0..<500).map { NSRange(location: $0 * 3, length: 1) }, capped: false),
              "exactly the limit is not more than the limit")
        check(FindMatcher.find(FindQuery(text: "a"), in: many, isCancelled: { true }) == .cancelled, "a cancelled search says so")

        // A 2 MB body, the most the code view shows.
        let row = #"  {"id": 12345, "name": "Ada Lovelace", "city": "València", "active": true},"# + "\n"
        let rows = 2_000_000 / row.utf16.count
        let big = String(repeating: row, count: rows)
        var start = Date()
        let plain = ranges(await FindMatcher.search(FindQuery(text: "lovelace"), in: big))
        let plainMs = Int(Date().timeIntervalSince(start) * 1000)
        start = Date()
        let regex = ranges(await FindMatcher.search(FindQuery(text: #""id": \d+"#, regex: true), in: big))
        let regexMs = Int(Date().timeIntervalSince(start) * 1000)
        check(plain.count == rows && regex.count == rows && plainMs < 3000 && regexMs < 3000,
              "\(rows) matches in a body of 2 MB (plain \(plainMs) ms, expression \(regexMs) ms)")

        // A slow expression (it backtracks for ever on this text) runs off the main actor, which goes on working
        // meanwhile, and stops when its task is cancelled.
        let slow = Task { await FindMatcher.search(FindQuery(text: "(a+)+$", regex: true), in: String(repeating: "a", count: 4000) + "b") }
        var ticks = 0
        start = Date()
        for _ in 0..<10 {
            try? await Task.sleep(nanoseconds: 10_000_000)
            ticks += await MainActor.run { 1 }
        }
        let waited = Date().timeIntervalSince(start)
        slow.cancel()
        let stopped = await slow.value
        let total = Date().timeIntervalSince(start)
        check(ticks == 10 && waited < 1, "the main actor is free while a search runs (\(Int(waited * 1000)) ms for ten 10 ms waits)")
        check(stopped == .cancelled && total < 3, "a slow expression stops when the search is cancelled (\(Int(total * 1000)) ms in all)")

        for r in await MainActor.run(body: { views() }) { results.append(r) }
        for r in await window() { results.append(r) }
        return results
    }

    /// The real `ContentView` on a read-only model with one invented response, in a window that is never shown: the
    /// bar opened with ⌘F, a search painted in the body, the same search over a filter's result (neither changes the
    /// other), an expression that does not compile, ⌘G, Raw Data, and Escape.
    private static func window() async -> [Result] {
        var results: [Result] = []
        func check(_ ok: Bool, _ what: String) { results.append(Result(ok: ok, what: "find in the window: " + what)) }
        let json = "[\n" + (0..<60).map { "  {\"id\": \($0), \"name\": \"item \($0)\"}," }.joined(separator: "\n") + "\n  {\"id\": -1}\n]"
        let (model, id, window): (AppModel, String, NSWindow) = await MainActor.run {
            let m = AppModel(readOnly: true)
            let c = SampleData.collection()
            var first = ""
            if case .folder(let f)? = c.collection?.first, let kids = f.children {
                for k in kids { if case .request(let r) = k, first.isEmpty { first = r.id } }
            }
            m.docs = [CollectionDoc(file: c, url: URL(fileURLWithPath: "/dev/null"))]
            m.selectedCollectionID = m.docs.first?.id
            var res = StoredResponse(requestID: first)
            res.statusCode = 200; res.statusMessage = "OK"; res.url = "https://example.com/"
            res.headers = [HeaderPair(name: "Content-Type", value: "application/json")]
            res.body = Data(json.utf8); res.bytesRead = res.body.count
            m.responses[first] = [res]
            m.openTabs = []; m.selection = nil
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 800),
                             styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: ContentView().environment(m))
            return (m, first, w)
        }
        guard !id.isEmpty else { check(false, "a sample request"); return results }

        @MainActor func all<T: NSView>(_ type: T.Type) -> [T] {
            func walk(_ v: NSView) -> [T] { ((v as? T).map { [$0] } ?? []) + v.subviews.flatMap(walk) }
            guard let root = window.contentView else { return [] }
            root.layoutSubtreeIfNeeded()
            return walk(root)
        }
        /// The boxes painted in the response body, the text it shows, and whether the bar's field is there.
        @MainActor func state() -> (boxes: Int, current: NSRect?, text: String, field: Bool) {
            let tv = all(FoldingTextView.self).first
            let boxes = tv.map { $0.findRects(in: $0.bounds) } ?? []
            let field = all(NSTextField.self).contains { $0.delegate is FindField.Coordinator }
            return (boxes.count, boxes.first { $0.current }?.rect, tv?.string ?? "", field)
        }
        @MainActor func press(_ characters: String, _ flags: NSEvent.ModifierFlags, code: UInt16) -> Bool {
            guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber,
                                           context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)
            else { return false }
            return window.performKeyEquivalent(with: e)
        }
        func settle(_ ms: UInt64 = 700) async { try? await Task.sleep(nanoseconds: ms * 1_000_000) }

        await MainActor.run { model.openPermanent(.item(id)) }
        await settle(1000)
        let view = await MainActor.run { model.viewState(for: .item(id)) }
        let closed = await MainActor.run { state() }
        check(closed.text.contains("\"item 59\"") && !closed.field && closed.boxes == 0, "the body is shown and the bar starts closed")

        let opened = await MainActor.run { press("f", [.command], code: 3) }
        await settle()
        let bar = await MainActor.run { (view.findOpen, state()) }
        check(opened && bar.0 && bar.1.field && bar.1.boxes == 0, "⌘F opens the bar, with nothing painted yet")

        await MainActor.run { view.find.text = "ITEM 1" }
        await settle()
        let plain = await MainActor.run { state() }
        check(plain.boxes == 11 && plain.current != nil && plain.text == closed.text, "typing paints every match (item 1, item 10 … 19) and the body is as it was")

        let next = await MainActor.run { press("g", [.command], code: 5) }
        await settle(300)
        let stepped = await MainActor.run { state() }
        let back = await MainActor.run { press("G", [.command, .shift], code: 5) }
        await settle(300)
        let returned = await MainActor.run { state() }
        check(next && back && stepped.current != nil && stepped.current != plain.current && returned.current == plain.current,
              "⌘G goes to the next match and ⇧⌘G back")

        // A filter: the search is made again over its result; the filter and the query stay as they were typed.
        await MainActor.run { view.find.text = "item"; view.filter = "$[3]"; view.filterKind = .json }
        await settle(1200)
        let filtered = await MainActor.run { (state(), view.filter, view.find) }
        check(filtered.0.boxes == 1 && filtered.0.text.contains("item 3") && !filtered.0.text.contains("item 4")
              && filtered.1 == "$[3]" && filtered.2 == FindQuery(text: "item"),
              "with a filter the search reads the filter's result, and neither changes the other")
        await MainActor.run { view.filter = "" }
        await settle(1000)
        let unfiltered = await MainActor.run { (state(), view.find) }
        check(unfiltered.0.boxes == 60 && unfiltered.0.text == closed.text && unfiltered.1 == FindQuery(text: "item"),
              "without the filter the same search reads the whole body again")

        await MainActor.run { view.find = FindQuery(text: #"item (\d"#, regex: true) }
        await settle()
        let invalid = await MainActor.run { state() }
        await MainActor.run { view.find = FindQuery(text: #"item \d$"#, regex: true) }
        await settle()
        let fixed = await MainActor.run { state() }
        check(invalid.boxes == 0 && invalid.field && fixed.boxes == 0, "an expression that does not compile paints nothing and the bar stays")
        await MainActor.run { view.find = FindQuery(text: #""item \d""#, regex: true) }
        await settle()
        let ten = await MainActor.run { state() }
        check(ten.boxes == 10, "an expression paints its matches (ten names of one digit)")

        await MainActor.run { view.setPreviewMode(.raw, defaults: UserDefaults(suiteName: "vola-selftest-find-\(UUID().uuidString)") ?? .standard) }
        await settle(1000)
        let raw = await MainActor.run { state() }
        check(raw.boxes == 10 && raw.field, "Raw Data is searched too")

        let escaped: Bool = await MainActor.run {
            all(FoldingTextView.self).first?.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
            return !view.findOpen
        }
        await settle()
        let after = await MainActor.run { (state(), view.find) }
        check(escaped && !after.0.field && after.0.boxes == 0 && after.1 == FindQuery(text: #""item \d""#, regex: true),
              "Escape closes the bar and clears what was painted; what was typed is kept for the next time")
        await MainActor.run { window.close() }
        return results
    }

    @MainActor private static func views() -> [Result] {
        var results: [Result] = []
        func check(_ ok: Bool, _ what: String) { results.append(Result(ok: ok, what: "find: " + what)) }

        // The keys, as data.
        check(FindCommand.from(characters: "f", modifiers: [.command]) == .open
              && FindCommand.from(characters: "g", modifiers: [.command]) == .next
              && FindCommand.from(characters: "G", modifiers: [.command, .shift]) == .previous
              && FindCommand.from(characters: "g", modifiers: [.command, .capsLock]) == .next
              && FindCommand.from(characters: "f", modifiers: []) == nil
              && FindCommand.from(characters: "f", modifiers: [.command, .option]) == nil
              && FindCommand.from(characters: "f", modifiers: [.command, .shift]) == nil,
              "⌘F opens, ⌘G and ⇧⌘G step, and nothing else does")

        // The count beside the field. Through `L`: run from the app bundle the texts are those of the system's language.
        check(ResponseFindBar.Status.count(current: 2, total: 41, capped: false).text == String(format: L("%d de %d"), 3, 41)
              && ResponseFindBar.Status.count(current: 0, total: 100_000, capped: true).text == String(format: L("%d de más de %d"), 1, 100_000)
              && ResponseFindBar.Status.count(current: nil, total: 0, capped: false).text == L("Sin coincidencias")
              && ResponseFindBar.Status.invalid.text == L("Expresión regular no válida") && ResponseFindBar.Status.none.text.isEmpty
              && String(format: "%d de %d", 3, 41) == "3 de 41",
              "the count reads \"3 de 41\", and an expression that does not compile is said in words")

        // Every text of the bar is in both translations.
        let keys = ["Buscar en el cuerpo", "Buscar con una expresión regular", "Expresión regular no válida", "%d de %d", "%d de más de %d",
                    "Distinguir mayúsculas y minúsculas", "Expresión regular", "Coincidencia anterior", "Coincidencia siguiente",
                    "Coincidencia anterior (⇧↩ o ⇧⌘G)", "Coincidencia siguiente (↩ o ⌘G)", "Cerrar la búsqueda", "Cerrar la búsqueda (Esc)",
                    "Buscar en el cuerpo, por texto o expresión regular (⌘F)", "Solo se puede buscar en un cuerpo mostrado como texto",
                    "Sin coincidencias"]
        for lang in ["ca", "en"] {
            let table = SelfTest.localizationTable(lang)
            let missing = keys.filter { (table[$0] ?? "").isEmpty }
            check(missing.isEmpty, "every text of the bar is translated (\(lang))" + (missing.isEmpty ? "" : ": \(missing.count) missing"))
        }

        // The code view. Line 1 opens a fold that ends on line 5; "k" is on lines 2-4 (hidden when it is collapsed),
        // "list" on line 1 before the bracket (always shown), "end" after the fold.
        let text = "{\n  \"list\": [\n    \"k1\",\n    \"k2\",\n    \"k3\"\n  ],\n  \"end\": \"k4 list\"\n}"
        let ns = text as NSString
        let c = CodeFoldController()
        let scroll = c.makeScrollView(lineNumbers: true)
        scroll.frame = NSRect(x: 0, y: 0, width: 420, height: 200)
        let window = NSWindow(contentRect: scroll.frame, styleMask: [.titled], backing: .buffered, defer: true)   // never shown
        window.isReleasedWhenClosed = false
        window.contentView = scroll
        c.show(CodeDocument.make(text: text, language: .json))
        guard let tv = scroll.documentView as? FoldingTextView, let lm = tv.layoutManager, let tc = tv.textContainer else {
            check(false, "the code view is there"); return results
        }
        lm.ensureLayout(for: tc)
        func found(_ q: FindQuery) -> [NSRange] { if case .matches(let r, _) = FindMatcher.find(q, in: text) { return r } else { return [] } }
        func shown(_ r: NSRange) -> String? { c.displayRange(r).map { (tv.string as NSString).substring(with: $0) } }

        let ks = found(FindQuery(text: #"k\d"#, regex: true))
        let lists = found(FindQuery(text: "list"))
        guard ks.count == 4, lists.count == 2 else { check(false, "the test text has its matches"); return results }
        check(ks.allSatisfy { c.displayRange($0) == $0 }, "with nothing collapsed a match is where it is in the text")

        c.showFind(CodeFind(id: 1, ranges: ks, current: 3))
        var boxes = tv.findRects(in: tv.bounds)
        check(boxes.count == 4 && boxes.filter(\.current).count == 1 && boxes.last?.current == true && boxes.allSatisfy { $0.rect.width > 4 && $0.rect.height > 4 },
              "every match gets a box and the current one is marked")
        check(c.collapsed.isEmpty && tv.selectedRange().length == 0, "painting matches folds nothing and selects nothing")

        c.toggle(line: 1)
        lm.ensureLayout(for: tc)
        check(c.collapsed == [1] && ks.prefix(3).allSatisfy { c.displayRange($0) == nil }, "a match inside a collapsed row is not shown")
        check(shown(ks[3]) == "k4" && c.displayRange(ks[3])?.location != ks[3].location, "a match after a collapsed row is found where the text moved to")
        check(shown(lists[0]) == "list" && shown(lists[1]) == "list", "a match on the collapsed row's own line stays")
        boxes = tv.findRects(in: tv.bounds)
        check(boxes.count == 1 && boxes[0].current, "only the matches in sight are painted")
        check(c.displayRange(NSRange(location: ks[0].location, length: NSMaxRange(ks[3]) - ks[0].location)) == nil
              && c.displayRange(NSRange(location: 0, length: ns.length)) == nil, "a range with a hidden part is hidden")

        // Going to a hidden match opens the row that hides it; the same search and match again does not.
        c.showFind(CodeFind(id: 1, ranges: ks, current: 1))
        lm.ensureLayout(for: tc)
        check(c.collapsed.isEmpty && shown(ks[1]) == "k2", "going to a match inside a collapsed row opens it")
        check(tv.string == text, "and the text is whole again")
        c.toggle(line: 1)
        c.showFind(CodeFind(id: 1, ranges: ks, current: 1))
        check(c.collapsed == [1], "the same match shown again (a view update) leaves a row collapsed since then alone")
        c.showFind(CodeFind(id: 2, ranges: ks, current: 3))
        check(c.collapsed == [1], "going to a match in sight opens nothing")
        c.showFind(nil)
        check(tv.findRects(in: tv.bounds).isEmpty && !c.hasFind, "closing the bar leaves no box")
        c.showFind(CodeFind(id: 3, ranges: [NSRange(location: ns.length - 1, length: 5), NSRange(location: ns.length + 10, length: 2)], current: 1))
        check(tv.findRects(in: tv.bounds).isEmpty, "a match past the end of the text (an older, longer text's) is left out")
        c.expandAll()

        // A long text: going to a match far below scrolls to it, and a match already in sight does not move the view.
        let long = (0..<400).map { "  \"row\($0)\": \($0)," }.joined(separator: "\n")
        c.show(CodeDocument.make(text: long, language: .json))
        scroll.layoutSubtreeIfNeeded()
        let far = (long as NSString).range(of: "\"row350\"")
        c.showFind(CodeFind(id: 4, ranges: [NSRange(location: 2, length: 4), far], current: 1))
        let y = scroll.contentView.bounds.minY
        let box = tv.findRects(in: tv.visibleRect).first { $0.current }
        check(y > 100 && box != nil, "going to a match far below scrolls to it")
        check(c.topOffset > 0 && c.topOffset < far.location, "the first line in view is known, for where the next search starts")
        c.showFind(CodeFind(id: 5, ranges: [far], current: 0))
        check(scroll.contentView.bounds.minY == y, "a match already in sight does not move the view")

        // The keys in the window: a key equivalent reaches the code view wherever the keyboard is.
        var commands: [FindCommand] = []
        var open = false
        c.onFind = { command in
            commands.append(command)
            switch command {
            case .open: open = true; return true
            case .close: let was = open; open = false; return was
            case .next, .previous: return open
            }
        }
        func key(_ characters: String, _ flags: NSEvent.ModifierFlags, code: UInt16) -> NSEvent? {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber, context: nil,
                             characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)
        }
        if let g = key("g", [.command], code: 5), let f = key("f", [.command], code: 3), let back = key("G", [.command, .shift], code: 5),
           let other = key("j", [.command], code: 38) {
            let before = window.performKeyEquivalent(with: g)
            let opened = window.performKeyEquivalent(with: f)
            let stepped = window.performKeyEquivalent(with: g) && window.performKeyEquivalent(with: back)
            let ignored = !window.performKeyEquivalent(with: other)
            check(!before && opened && stepped && ignored && commands == [.next, .open, .next, .previous],
                  "⌘F and ⌘G reach the find bar from the window, ⌘G only once it is open, and another key is left alone")
        } else {
            check(false, "key events can be made")
        }
        commands = []
        tv.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        tv.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        check(commands == [.close, .close] && !open, "Escape in the text closes the bar, and is passed on when it is closed")

        // The field's own keys.
        var steps: [Bool] = [], closed = 0, typed = ""
        let field = FindField(text: Binding(get: { typed }, set: { typed = $0 }), placeholder: "", focus: 0,
                              step: { steps.append($0) }, close: { closed += 1 })
        let coordinator = field.makeCoordinator()
        let probe = NSTextField(string: "abc")
        let editor = NSTextView()
        let took = coordinator.control(probe, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:)))
            && coordinator.control(probe, textView: editor, doCommandBy: #selector(NSResponder.cancelOperation(_:)))
        let left = !coordinator.control(probe, textView: editor, doCommandBy: #selector(NSResponder.moveLeft(_:)))
        coordinator.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: probe))
        check(took && left && steps == [true] && closed == 1 && typed == "abc",
              "in the field Return goes to the next match, Escape closes, typing reaches the query and other keys are the field's")

        if let folder = ProcessInfo.processInfo.environment["VOLA_FIND_SNAPSHOT"], !folder.isEmpty {
            snapshots(into: URL(fileURLWithPath: folder, isDirectory: true), code: scroll, controller: c, text: text)
        }
        return results
    }

    /// Test aid: the code view with matches and the bar, drawn off screen into PNG files.
    @MainActor private static func snapshots(into folder: URL, code scroll: NSScrollView, controller c: CodeFoldController, text: String) {
        func write(_ view: NSView, _ name: String) {
            view.layoutSubtreeIfNeeded()
            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name))
        }
        c.show(CodeDocument.make(text: text, language: .json))
        if case .matches(let ranges, _) = FindMatcher.find(FindQuery(text: #"k\d|list"#, regex: true), in: text) {
            c.showFind(CodeFind(id: 100, ranges: ranges, current: 2))
        }
        for (name, appearance) in [("find-code-light.png", NSAppearance.Name.aqua), ("find-code-dark.png", .darkAqua)] {
            scroll.window?.appearance = NSAppearance(named: appearance)
            scroll.documentView?.needsDisplay = true
            write(scroll, name)
        }
        var query = FindQuery(text: #"k\d|list"#, regex: true)
        let bar = ResponseFindBar(query: Binding(get: { query }, set: { query = $0 }), focus: 0,
                                  status: .count(current: 2, total: 6, capped: false), step: { _ in }, close: {})
        let host = NSHostingView(rootView: bar.frame(width: 520).background(Color(nsColor: .windowBackgroundColor)))
        host.frame = NSRect(x: 0, y: 0, width: 520, height: 36)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: true)   // never shown
        window.isReleasedWhenClosed = false
        window.contentView = host
        write(host, "find-bar.png")
    }
}
