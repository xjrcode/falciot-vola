import SwiftUI
import AppKit
import WebKit
import PDFKit

/// The find bar of the response body (ResponseFind.swift): the matcher as data (plain text, regular expressions, case,
/// an expression that does not compile, the cap, cancelling, a 2 MB text), then the code view with matches: where they
/// are once rows are collapsed, the collapsed row opened for the match the bar goes to, the boxes it paints, and the
/// keys; then the other sections of the response: the headers as a table and as text, the cookies, the timeline, a
/// rendered HTML page and a PDF. Views are never put on screen; no files, no network, invented text.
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

        // Several texts (table cells, PDF pages): each is searched alone.
        let cells = ["Content-Type", "application/json", "X-Id", "id-41"]
        check(FindMatcher.find(FindQuery(text: "id"), inParts: cells)
              == .hits([FindHit(part: 2, range: NSRange(location: 2, length: 2)), FindHit(part: 3, range: NSRange(location: 0, length: 2))], capped: false),
              "a search over several texts says in which each match is")
        check(FindMatcher.find(FindQuery(text: "^id", regex: true), inParts: cells) == .hits([FindHit(part: 3, range: NSRange(location: 0, length: 2))], capped: false)
              && FindMatcher.find(FindQuery(text: #"json\s*X"#, regex: true), inParts: cells) == .hits([], capped: false),
              "^ is the start of each text, and no match runs from one text into the next")
        let four = [(0, 0), (0, 1), (1, 0), (1, 1)].map { FindHit(part: $0.0, range: NSRange(location: $0.1, length: 1)) }
        check(FindMatcher.find(FindQuery(text: "a"), inParts: ["aa", "aa"], limit: 3) == .hits(Array(four.prefix(3)), capped: true)
              && FindMatcher.find(FindQuery(text: "a"), inParts: ["aa", "aa"], limit: 4) == .hits(four, capped: false),
              "the limit counts the matches of all the texts together")
        check(FindMatcher.find(FindQuery(text: "(", regex: true), inParts: cells) == .invalid
              && FindMatcher.find(FindQuery(text: "id"), inParts: cells, isCancelled: { true }) == .cancelled
              && FindMatcher.find(FindQuery(text: ""), inParts: cells) == .hits([], capped: false),
              "over several texts too: an expression that does not compile, a cancelled search, nothing typed")
        let source = FindSourceID(pane: .headers, key: "r")
        let several = FindResult(source: source, document: nil, query: FindQuery(text: "id"), id: 1,
                                 hits: [FindHit(part: 0, range: NSRange(location: 0, length: 2)), FindHit(part: 0, range: NSRange(location: 6, length: 2)),
                                        FindHit(part: 2, range: NSRange(location: 1, length: 2))], capped: false, problem: nil, note: nil)
        check(Array(several.hits(inPart: 0).indices) == [0, 1] && Array(several.hits(inPart: 2).indices) == [2] && several.hits(inPart: 1).isEmpty && several.ranges.isEmpty,
              "a result knows which matches are in each text, and their place among all")
        let marked = FoundText.marked("id-41 id", hits: several.hits(inPart: 0), current: 1)
        let painted = marked.runs.filter { $0.swiftUI.backgroundColor != nil }.map { String(marked[$0.range].characters) }
        check(String(marked.characters) == "id-41 id" && painted == ["id", "id"]
              && FoundText.marked("ab", hits: [FindHit(part: 0, range: NSRange(location: 1, length: 9))][...], current: nil).runs.allSatisfy { $0.swiftUI.backgroundColor == nil },
              "a table cell paints its matches and keeps its text; a match that does not fit the text is left out")

        // A PDF made here: the text of each page, and a page without any.
        let pages = await PDFText.pages(of: pdf(["Invoice 2041 for Ada", "", "Second page: invoice total 12"]))
        check(pages.count == 3 && pages[0].contains("Invoice 2041 for Ada") && pages[1].allSatisfy(\.isWhitespace) && pages[2].contains("invoice total 12"),
              "the text of a PDF is read page by page, and a page without text gives none")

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

        // The time limit: the same expression, left to run, is stopped and said so.
        start = Date()
        let limited = FindMatcher.find(FindQuery(text: "(a+)+$", regex: true), in: String(repeating: "a", count: 4000) + "b", timeLimit: 0.2)
        let limitedMs = Int(Date().timeIntervalSince(start) * 1000)
        check(limited == .tooSlow && limitedMs < 2000, "an expression that does not end is stopped at the time limit (\(limitedMs) ms for a limit of 200)")
        check(FindMatcher.find(FindQuery(text: "(a+)+$", regex: true), inParts: ["ab", String(repeating: "a", count: 4000) + "b"], timeLimit: 0.2) == .tooSlow
              && FindMatcher.find(FindQuery(text: "a"), in: "banana", timeLimit: 0.2) == .matches([1, 3, 5].map { NSRange(location: $0, length: 1) }, capped: false)
              && ResponseFindBar.Status.problem(.tooSlow).text == L("La expresión tarda demasiado y se ha detenido")
              && ResponseFindBar.Status.problem(.tooSlow).isProblem && !ResponseFindBar.Status.count(current: 0, total: 1, capped: false).isProblem,
              "the time limit is for all the texts together, a quick search is not touched by it, and the bar says it in words")

        for r in await MainActor.run(body: { views() }) { results.append(r) }
        for r in await released() { results.append(r) }
        for r in await window() { results.append(r) }
        return results
    }

    /// The real `ContentView` on a read-only model with one invented response, in a window that is never shown: the
    /// bar opened with ⌘F, a search painted in the body, the same search over a filter's result (neither changes the
    /// other), an expression that does not compile, ⌘G, Raw Data, and Escape.
    private static func window() async -> [Result] {
        var results: [Result] = []
        func check(_ ok: Bool, _ what: String) { results.append(Result(ok: ok, what: "find in the window: " + what)) }
        let timeline = ["* Preparing request to https://example.com/", "> GET / HTTP/2", "> accept: */*", "< HTTP/2 200",
                        "< content-type: application/json", "* Received 1 kB"]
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
                + (0..<40).map { HeaderPair(name: "X-Demo-\($0)", value: "value \($0)") }
                + [HeaderPair(name: "Set-Cookie", value: "session=abc123; Path=/; HttpOnly"), HeaderPair(name: "Set-Cookie", value: "theme=dark; Path=/")]
            res.timeline = timeline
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
        await panes(model: model, id: id, window: window, timeline: timeline, check: check)
        await MainActor.run { window.close() }
        return results
    }

    /// A view that keeps its code view's controller in its state and gives the code view a find handler that uses that
    /// state, as the response viewer does: taken down, nothing may keep the controller alive (a handler stored in the
    /// controller would: controller, handler, the view's state, controller).
    private struct Keeper: View {
        @State private var folds = CodeFoldController()
        let seen: @MainActor (CodeFoldController) -> Void

        var body: some View {
            let _ = seen(folds)
            CodeBodyView(document: CodeDocument.make(text: "{\n  \"a\": 1\n}", language: .json), controller: folds, onFind: { handle($0) })
        }

        private func handle(_ command: FindCommand) -> Bool { folds.hasFind }
    }

    @MainActor private final class Seen { weak var controller: CodeFoldController?; var count = 0 }

    private static func released() async -> [Result] {
        var alive = 0, made = 0
        for _ in 0..<5 {
            let seen: Seen = await MainActor.run {
                let seen = Seen()
                let host = NSHostingView(rootView: Keeper(seen: { seen.controller = $0; seen.count += 1 }))
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
                window.isReleasedWhenClosed = false
                window.contentView = host
                host.layoutSubtreeIfNeeded()
                window.contentView = NSView()
                window.close()
                return seen
            }
            try? await Task.sleep(nanoseconds: 300_000_000)
            let state = await MainActor.run { (seen.controller != nil, seen.count) }
            if state.0 { alive += 1 }
            if state.1 > 0 { made += 1 }
        }
        return [Result(ok: made == 5 && alive == 0, what: "find: a viewer taken down leaves no code view controller behind (\(alive) of \(made) still alive)")]
    }

    /// A PDF with one line of text per page ("" leaves the page blank, as a scan without a text layer).
    static func pdf(_ pages: [String]) -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 400, height: 300)
        guard let consumer = CGDataConsumer(data: data as CFMutableData), let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { return Data() }
        for text in pages {
            context.beginPDFPage(nil)
            if !text.isEmpty {
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 14)]))
                context.textPosition = CGPoint(x: 20, y: 200)
                CTLineDraw(line, context)
            }
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }

    /// The sections that are not the body as text, in the same never-shown window: the headers as a table and as text,
    /// the cookies, the timeline, an image (nothing to search), a rendered HTML page and a PDF. The bar starts closed.
    private static func panes(model: AppModel, id: String, window: NSWindow, timeline: [String], check: (Bool, String) -> Void) async {
        @MainActor func all<T: NSView>(_ type: T.Type) -> [T] {
            func walk(_ v: NSView) -> [T] { ((v as? T).map { [$0] } ?? []) + v.subviews.flatMap(walk) }
            guard let root = window.contentView else { return [] }
            root.layoutSubtreeIfNeeded()
            return walk(root)
        }
        @MainActor func press(_ characters: String, _ flags: NSEvent.ModifierFlags, code: UInt16) -> Bool {
            guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber,
                                           context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)
            else { return false }
            return window.performKeyEquivalent(with: e)
        }
        /// What the bar last found: where, how many, the match it is on, and its note.
        @MainActor func found() -> (pane: FindPane?, total: Int, current: Int?, note: String?) {
            let p = FindProbe.last
            return (p?.pane, p?.total ?? -1, p?.current, p?.note)
        }
        @MainActor func hasField() -> Bool { all(NSTextField.self).contains { $0.delegate is FindField.Coordinator } }
        /// A number asked of the rendered page, in the find bar's own script world.
        @MainActor func page(_ script: String) async -> Int {
            guard let web = all(WKWebView.self).first else { return -1 }
            return ((try? await web.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: WKContentWorld.world(name: "VolaFind"))) as? Int) ?? -1
        }
        let paintedInPage = "let n = 0; for (const name of ['vola-find', 'vola-find-current']) { const h = CSS.highlights.get(name); if (h) n += h.size; } return n;"
        func settle(_ ms: UInt64 = 700) async { try? await Task.sleep(nanoseconds: ms * 1_000_000) }
        func response(_ type: String, _ body: Data) -> StoredResponse {
            var res = StoredResponse(requestID: id)
            res.statusCode = 200; res.statusMessage = "OK"; res.url = "https://example.com/"
            res.headers = [HeaderPair(name: "Content-Type", value: type)]
            res.body = body; res.bytesRead = body.count
            return res
        }
        let suite = "vola-selftest-find-\(UUID().uuidString)"
        let view = await MainActor.run { model.viewState(for: .item(id)) }

        // The headers as a table: no code view is there, so ⌘F is taken by the response itself.
        await MainActor.run { view.responseTab = .headers; view.setHeadersRaw(false, defaults: UserDefaults(suiteName: suite) ?? .standard); view.find = FindQuery(text: "demo") }
        await settle(400)
        let tableKey = await MainActor.run { press("f", [.command], code: 3) }
        await settle()
        let table = await MainActor.run { (found(), view.findOpen, hasField()) }
        check(tableKey && table.1 && table.2 && table.0.pane == .headers && table.0.total == 40 && table.0.current == 0,
              "the headers table: ⌘F opens the bar and the names are searched (40 X-Demo headers)")
        await MainActor.run { view.find = FindQuery(text: #"^value 3\d?$"#, regex: true) }
        await settle()
        let anchored = await MainActor.run { found() }
        check(anchored.pane == .headers && anchored.total == 11, "the values are searched too, each cell a text of its own (value 3, value 30 … 39)")
        let round = await MainActor.run { press("G", [.command, .shift], code: 5) }
        await settle(500)
        let last: (Int?, CGFloat?) = await MainActor.run {
            (found().current, all(NSTableView.self).first { $0.numberOfRows == 43 }?.enclosingScrollView?.contentView.bounds.minY)
        }
        check(round && last.0 == 10 && (last.1 ?? 0) > 0, "⇧⌘G from the first match goes round to the last, and the table scrolls to its row")

        // The headers as text: the same bar and query, searched again over the text.
        await MainActor.run { view.setHeadersRaw(true, defaults: UserDefaults(suiteName: suite) ?? .standard); view.find = FindQuery(text: "x-demo") }
        await settle(900)
        let text: ((pane: FindPane?, total: Int, current: Int?, note: String?), Int) = await MainActor.run {
            let tv = all(FoldingTextView.self).first
            return (found(), tv.map { $0.findRects(in: $0.bounds).count } ?? -1)
        }
        check(text.0.pane == .headersText && text.0.total == 40 && text.1 == 40, "the headers as text paint every match")

        // The cookies, with what was typed for the headers still in the bar.
        await MainActor.run { view.responseTab = .cookies }
        await settle()
        let carried = await MainActor.run { (found(), view.find, hasField()) }
        check(carried.0.pane == .cookies && carried.0.total == 0 && carried.1 == FindQuery(text: "x-demo") && carried.2,
              "another section keeps the bar and what was typed, and searches it there (no cookie says x-demo)")
        await MainActor.run { view.find = FindQuery(text: "path=/") }
        await settle()
        let cookies = await MainActor.run { found() }
        check(cookies.pane == .cookies && cookies.total == 2 && cookies.current == 0, "the cookies are searched (two with Path=/)")

        // The timeline: painted in its text.
        let lines = timeline.joined(separator: "\n")
        @MainActor func paintedInTimeline() -> Int {
            guard let storage = all(NSTextView.self).first(where: { $0.string == lines })?.textStorage else { return -1 }
            var n = 0
            storage.enumerateAttribute(.backgroundColor, in: NSRange(location: 0, length: storage.length)) { value, _, _ in if value != nil { n += 1 } }
            return n
        }
        await MainActor.run { view.responseTab = .timeline; view.find = FindQuery(text: "http") }
        await settle()
        let time = await MainActor.run { (found(), paintedInTimeline()) }
        check(time.0.pane == .timeline && time.0.total == 3 && time.1 == 3, "the timeline is searched and its three matches painted (https, HTTP/2 twice)")
        let escape = await MainActor.run { press("\u{1b}", [], code: 53) }
        await settle()
        let shut = await MainActor.run { (view.findOpen, paintedInTimeline(), hasField(), FindProbe.last == nil) }
        check(escape && !shut.0 && shut.1 == 0 && !shut.2 && shut.3, "Escape that nobody took closes the bar and clears the timeline")

        // An image has no text: ⌘F is not taken, and the bar stays closed.
        let png: Data = await MainActor.run {
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                       isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
            return rep?.representation(using: .png, properties: [:]) ?? Data()
        }
        await MainActor.run {
            model.responses[id] = [response("image/png", png)]
            view.responseTab = .preview; view.setPreviewMode(.visual, defaults: UserDefaults(suiteName: suite) ?? .standard)
        }
        await settle(900)
        let image = await MainActor.run { (press("f", [.command], code: 3), view.findOpen) }
        check(!png.isEmpty && !image.0 && !image.1, "an image has nothing to search: ⌘F is left alone")

        // A rendered HTML page. Its own script must not run; the hidden paragraph and the script's text are not text
        // of the page; white space is the page's (collapsed outside <pre>).
        let html = """
        <!doctype html><html><head><title>Shop</title><style>.gone{display:none}</style></head><body>
        <h1>Orders   of
           Ada</h1>
        <p>First <b>order</b> shipped.</p><p class="gone">order hidden</p>
        <script>document.title = 'ran'; document.body.append('order from a script');</script>
        <pre>order   kept</pre>
        <div style="height:4000px"></div><p>Last order here</p></body></html>
        """
        await MainActor.run { model.responses[id] = [response("text/html; charset=utf-8", Data(html.utf8))]; view.find = FindQuery(text: "order") }
        await settle(2500)
        let pageKey = await MainActor.run { press("f", [.command], code: 3) }
        await settle(1500)

        // The keyboard: the field takes it when asked (⌘F), and a bar that comes back by itself (a section without
        // text and back to one with) does not take it from wherever it is by then.
        @MainActor func fieldHasKeyboard() -> Bool {
            guard let editor = window.firstResponder as? NSTextView, let field = editor.delegate as? NSTextField else { return false }
            return field.delegate is FindField.Coordinator
        }
        let asked = await MainActor.run { fieldHasKeyboard() }
        await MainActor.run { _ = window.makeFirstResponder(nil); model.responses[id] = [response("image/png", png)] }
        await settle(900)
        let away = await MainActor.run { (hasField(), view.findOpen) }
        await MainActor.run { model.responses[id] = [response("text/html; charset=utf-8", Data(html.utf8))] }
        await settle(2500)
        let returned = await MainActor.run { (hasField(), fieldHasKeyboard()) }
        let again = await MainActor.run { press("f", [.command], code: 3) }
        await settle(500)
        let regained = await MainActor.run { fieldHasKeyboard() }
        check(asked && !away.0 && away.1 && returned.0 && !returned.1 && again && regained,
              "⌘F gives the field the keyboard; a bar that comes back by itself does not take it; ⌘F again does")
        await settle(1000)
        let shop = await MainActor.run { (found(), all(WKWebView.self).first?.title) }
        let shopPainted = await page(paintedInPage)
        check(pageKey && shop.1 == "Shop" && shop.0.pane == .page && shop.0.total == 4 && shopPainted == 4,
              "a rendered page: its visible text is searched and painted (4 of order), and its own script has not run")
        await MainActor.run { view.find = FindQuery(text: "orders of ada") }
        await settle(900)
        let collapsed = await MainActor.run { found() }
        await MainActor.run { view.find = FindQuery(text: #"^First order shipped\.$"#, regex: true) }
        await settle(900)
        let line = await MainActor.run { found() }
        let linePainted = await page(paintedInPage)
        await MainActor.run { view.find = FindQuery(text: #"order\s{3}kept"#, regex: true) }
        await settle(900)
        let kept = await MainActor.run { found() }
        check(collapsed.total == 1 && line.total == 1 && linePainted == 1 && kept.total == 1,
              "the page's text is as rendered: white space collapsed (kept in <pre>), a line per block, an expression across <b>")
        let before = await page("return Math.round(window.scrollY);")
        await MainActor.run { view.find = FindQuery(text: "last order here") }
        await settle(1200)
        let far = await MainActor.run { found() }
        let after = await page("return Math.round(window.scrollY);")
        check(far.total == 1 && before == 0 && after > 0, "the page scrolls to a match far below (\(after) px)")
        await MainActor.run { view.find = FindQuery(text: "zzz") }
        await settle(900)
        let none = await MainActor.run { found() }
        let nonePainted = await page(paintedInPage)
        check(none.pane == .page && none.total == 0 && none.note == nil && nonePainted == 0, "a text the page does not have finds nothing and clears what was painted")

        // Another page in the same view: the search is made over the new page, never over the one it replaced.
        await MainActor.run {
            model.responses[id] = [response("text/html; charset=utf-8", Data("<!doctype html><html><body><p>beta only</p></body></html>".utf8))]
            view.find = FindQuery(text: "order")
        }
        await settle(2500)
        let replaced = await MainActor.run { found() }
        let replacedPainted = await page(paintedInPage)
        await MainActor.run { view.find = FindQuery(text: "beta") }
        await settle(900)
        let beta = await MainActor.run { found() }
        check(replaced.pane == .page && replaced.total == 0 && replaced.note == nil && replacedPainted == 0 && beta.total == 1,
              "a page that replaces another is the one searched (no order left, one beta)")

        // A PDF: matches per page, painted as highlighted selections; one without text says so.
        await MainActor.run {
            model.responses[id] = [response("application/pdf", pdf(["Invoice 2041 for Ada", "", "Second page: invoice total 12"]))]
            view.find = FindQuery(text: "invoice")
        }
        await settle(2000)
        let paper = await MainActor.run { (found(), all(PDFView.self).first?.highlightedSelections?.count ?? -1, all(PDFView.self).first?.currentPage?.label) }
        check(paper.0.pane == .pdf && paper.0.total == 2 && paper.0.current == 0 && paper.0.note == nil && paper.1 == 2,
              "a PDF: the text of its pages is searched and the two matches painted")
        await MainActor.run { view.find = FindQuery(text: #"\d+"#, regex: true) }
        await settle(900)
        let numbers = await MainActor.run { found() }
        let stepped = await MainActor.run { press("g", [.command], code: 5) }
        await settle(400)
        let second = await MainActor.run { (found(), all(PDFView.self).first?.highlightedSelections?.count ?? -1) }
        check(numbers.total == 2 && stepped && second.0.current == 1 && second.1 == 2, "an expression in a PDF (2041, 12), and ⌘G to the match on another page")
        await MainActor.run { model.responses[id] = [response("application/pdf", pdf(["", ""]))] }
        await settle(2000)
        let scan = await MainActor.run { (found(), all(PDFView.self).first?.highlightedSelections?.count ?? 0, hasField()) }
        check(scan.0.pane == .pdf && scan.0.total == 0 && scan.0.note == L("Este PDF no tiene texto en el que buscar") && scan.1 == 0 && scan.2,
              "a PDF without text says it has none, instead of \"no matches\"")
        await MainActor.run { view.findOpen = false }
        await settle(300)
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
                    "Buscar por texto o expresión regular (⌘F)", "Aquí no hay texto en el que buscar",
                    "Buscar en las cabeceras", "Buscar en las cookies", "Buscar en la línea de tiempo", "Buscar en la página", "Buscar en el PDF",
                    "Esta página no tiene texto en el que buscar", "No se ha podido leer el texto de la página",
                    "Este PDF no tiene texto en el que buscar", "Sin coincidencias", "La página se está cargando…",
                    "La expresión tarda demasiado y se ha detenido", "La expresión no se ha podido evaluar"]
        for lang in ["ca", "en"] {
            let table = SelfTest.localizationTable(lang)
            let missing = keys.filter { (table[$0] ?? "").isEmpty }
            check(missing.isEmpty, "every text of the bar is translated (\(lang))" + (missing.isEmpty ? "" : ": \(missing.count) missing"))
        }

        // The rendered page's phases, as data: a load asked for makes the page in the view unreadable at once, and
        // only that view's answers count.
        let finder = PageFindController()
        let web = WKWebView(frame: .zero), other = WKWebView(frame: .zero)
        var phases: [PageFindController.Phase] = [finder.phase]
        finder.began(web); phases.append(finder.phase)
        finder.finished(other); phases.append(finder.phase)
        finder.failed(web); phases.append(finder.phase)
        finder.began(web); finder.finished(web); phases.append(finder.phase)
        finder.failed(web); phases.append(finder.phase)
        finder.began(web); phases.append(finder.phase)
        check(phases == [.none, .loading, .loading, .failed, .ready, .ready, .loading],
              "a page is searched only once loaded: a new load, or a failed one, and another view's answers are told apart")

        // Many collapsed rows hiding one long match are opened together.
        let nested = "{\n" + (0..<30).map { "  \"g\($0)\": {\n    \"in\": {\n      \"v\": \($0)\n    }\n  }," }.joined(separator: "\n") + "\n  \"z\": 0\n}"
        let nc = CodeFoldController()
        let nscroll = nc.makeScrollView(lineNumbers: true)
        nscroll.frame = NSRect(x: 0, y: 0, width: 420, height: 200)
        nc.show(CodeDocument.make(text: nested, language: .json))
        nc.collapseAll()
        let folded = nc.collapsed.count
        let span = (nested as NSString).range(of: "\"g2\"")
        let until = (nested as NSString).range(of: "\"g27\"")
        let wide = NSRange(location: span.location, length: NSMaxRange(until) - span.location)
        nc.showFind(CodeFind(id: 1, ranges: [wide], current: 0))
        check(folded >= 60 && nc.displayRange(wide) != nil && nc.collapsed.count <= folded - 50 && nc.collapsed.count >= 4,
              "a match over many collapsed rows opens all that hide it, and leaves the others (\(folded) collapsed, \(nc.collapsed.count) left)")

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
        tv.onFind = { command in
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
        let field = FindField(text: Binding(get: { typed }, set: { typed = $0 }), placeholder: "", focus: 0, ledger: FindFocusLedger(),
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
