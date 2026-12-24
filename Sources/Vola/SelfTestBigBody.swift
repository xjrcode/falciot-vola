import AppKit

/// A JSON body of any size is shown whole (`BodyFormatter.limit`, `CodeDocument.breaks`, `CodeFoldController.colorRun`):
/// first small texts whose rows, colours and copies are known, then invented bodies of the sizes asked for, with the
/// time each step takes. No files, no network; the view is never on screen (it is drawn into a picture that is dropped).
enum SelfTestBigBody {
    typealias Result = SelfTestSidebar.Result

    /// An invented list of books of about `megabytes` MB, on one line as a server sends it.
    static func books(megabytes: Int) -> StoredResponse {
        var s = "["
        s.reserveCapacity(megabytes * 1_000_000 + 400)
        var n = 0
        while s.utf8.count < megabytes * 1_000_000 {
            n += 1
            s += (n > 1 ? "," : "") + #"{"id":\#(n),"title":"Llibre número \#(n)","price":\#(n % 97).5,"active":\#(n % 2 == 0),"added":"2024-05-01T10:00:00Z","tags":["a","b"],"author":{"name":"Ada","city":null}}"#
        }
        s += "]"
        var r = StoredResponse(requestID: "big")
        r.statusCode = 200
        r.headers = [HeaderPair(name: "Content-Type", value: "application/json")]
        r.body = Data(s.utf8)
        r.bytesRead = r.body.count
        return r
    }

    static func run(sizes: [Int]) async -> [Result] {
        var results: [Result] = []
        func check(_ ok: Bool, _ what: String) { results.append(Result(ok: ok, what: "big body: " + what)) }

        // What is cut and what is not.
        var r = StoredResponse(requestID: "r")
        func body(_ type: String, _ count: Int, received: Int? = nil) -> StoredResponse {
            r.headers = [HeaderPair(name: "Content-Type", value: type)]
            r.body = Data(repeating: 0x20, count: count); r.bytesRead = received ?? count
            return r
        }
        check(!BodyFormatter.isCut(body("application/json", 3_000_000)) && BodyFormatter.shownText(r).utf8.count == 3_000_000
              && !BodyFormatter.isCut(body("text/plain", 3_000_000)) && BodyFormatter.truncationNote(r).isEmpty
              && BodyFormatter.isCut(body("text/html", 3_000_000)) && BodyFormatter.shownText(r).utf8.count == 2_000_000 && !BodyFormatter.truncationNote(r).isEmpty
              && !BodyFormatter.isCut(body("text/html", 1_000_000)),
              "JSON and plain text have no limit; HTML keeps its 2 MB, with its note")
        check(BodyFormatter.isPartialCopy(body("application/json", 5_000_000, received: 9_000_000)) && !BodyFormatter.isPartialCopy(body("application/json", 5_000_000))
              && !BodyFormatter.isPartialCopy(body("application/json", 4_000_000, received: 4_100_000)),
              "a copy an older version cut in the history is told from a whole one and from several pages joined")

        for x in await MainActor.run(body: { rows() }) { results.append(x) }
        for megabytes in sizes {
            for raw in [false, true] { for x in await show(megabytes, raw: raw) { results.append(x) } }
        }
        return results
    }

    @MainActor private static func view(_ c: CodeFoldController, width: CGFloat = 700) -> (scroll: NSScrollView, text: FoldingTextView, window: NSWindow) {
        let scroll = c.makeScrollView(lineNumbers: true)
        scroll.frame = NSRect(x: 0, y: 0, width: width, height: 700)
        let window = NSWindow(contentRect: scroll.frame, styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = scroll
        return (scroll, scroll.documentView as! FoldingTextView, window)
    }

    /// Broken lines and colours, over small texts.
    @MainActor private static func rows() -> [Result] {
        var results: [Result] = []
        func check(_ ok: Bool, _ what: String) { results.append(Result(ok: ok, what: "big body: " + what)) }
        let length = CodeDocument.rowLength
        // A line of 5 rows and a bit between two short ones: words with an accent and a mark, so offsets are not bytes.
        let long = String(repeating: "número 😀 u,", count: length * 5 / 12)
        let text = "first\n" + long + "\nlast 2024-05-01"
        let ns = text as NSString
        let c = CodeFoldController()
        let (scroll, tv, window) = view(c)
        defer { window.close() }
        c.show(CodeDocument.make(text: text, language: .plain))
        let shown = tv.string as NSString
        let breaks = c.document?.breaks[1] ?? []
        check(breaks.count >= 3 && c.document?.breaks.count == 1 && c.rowCount == 3 + breaks.count
              && shown.length == ns.length + breaks.count && tv.string.replacingOccurrences(of: "\n", with: "") == text.replacingOccurrences(of: "\n", with: "")
              && breaks.allSatisfy { [0x20, 0x2C].contains(ns.character(at: 6 + $0 - 1)) },
              "a long line is shown in \(breaks.count + 1) rows, broken after a space or a comma, and nothing of it is missing")
        check((0..<c.rowCount).map { c.isContinuation($0) } == [false, false] + breaks.map { _ in true } + [false]
              && c.rowsOfLine(2) == 1...(1 + breaks.count) && c.rowsOfLine(0) == 0...0,
              "only the first row of a broken line has its number")
        // Every offset goes to the screen and back.
        var same = true
        for k in stride(from: 0, to: ns.length, by: 7) {
            guard let d = c.displayOffset(k), shown.character(at: d) == ns.character(at: k) else { same = false; break }
        }
        let across = NSRange(location: 6 + breaks[0] - 5, length: 12)
        let whole = c.displayRange(NSRange(location: 0, length: ns.length))
        check(same && c.displayRange(across)?.length == 13 && whole == NSRange(location: 0, length: shown.length)
              && c.originalText(NSRange(location: 0, length: shown.length)) == text
              && c.displayRange(across).map { c.originalText($0) } == ns.substring(with: across),
              "a place in the text is found on screen, also across a break, and what is copied has no breaks")
        let board = NSPasteboard(name: NSPasteboard.Name("vola-selftest-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        tv.setSelectedRange(NSRange(location: 0, length: shown.length))
        check(tv.writeSelection(to: board, types: [.string]) && board.string(forType: .string) == text, "a selection dragged elsewhere is the text itself")
        // A line with no space to break at: never inside a character.
        let family = "👨‍👩‍👧"
        let solid = String(repeating: family, count: 4 * length / family.utf16.count)
        c.show(CodeDocument.make(text: solid, language: .plain))
        check((c.document?.breaks[0]?.count ?? 0) >= 2 && tv.string.replacingOccurrences(of: "\n", with: "") == solid
              && c.document?.breaks[0]?.allSatisfy { $0 % family.utf16.count == 0 } == true, "a line without spaces is not broken inside a character")

        // Colours, asked for as the text is drawn: the same as the tokens, with rows collapsed and with a broken line.
        let json = "{\n  \"a\": {\n    \"b\": 12,\n    \"c\": true\n  },\n  \"s\": \"" + String(repeating: "word ", count: length) + "\",\n  \"z\": null\n}"
        let doc = CodeDocument.make(text: json, language: .json)
        c.show(doc)
        func wrong() -> Int {
            let s = tv.string as NSString, j = json as NSString
            var bad = 0, d = 0
            while d < s.length {
                let run = c.colorRun(at: d)
                guard NSLocationInRange(d, run.range) else { return -1 }
                let original = j.range(of: s.substring(with: run.range))
                if let color = run.color, original.location != NSNotFound {
                    let kind = doc.color(at: original.location).kind
                    if kind.map(CodeTheme.color) !== color { bad += 1 }
                }
                d = NSMaxRange(run.range)
            }
            return bad
        }
        func color(_ what: String) -> NSColor? { c.colorRun(at: (tv.string as NSString).range(of: what).location).color }
        let open = wrong() == 0 && color("\"a\"") === CodeTheme.key && color("12") === CodeTheme.number && color("true") === CodeTheme.keyword
            && color("word") === CodeTheme.string && color("null") === CodeTheme.keyword && color(": {") == nil
        c.toggle(line: 1)
        let folded = wrong() == 0 && color(" … ") == nil && color("\"z\"") === CodeTheme.key && color("word") === CodeTheme.string
            && tv.string.contains("\"a\": { … }") && c.originalText(NSRange(location: 0, length: (tv.string as NSString).length)) == json
        c.toggle(line: 1)
        check(open && folded && c.originalText(NSRange(location: 0, length: (tv.string as NSString).length)) == json,
              "the colours are those of the tokens, also beside a collapsed row and in a broken line")
        // Tokens come in order and apart, which finding one by its place needs.
        let samples: [(String, CodeLanguage)] = [
            (json, .json), ("<a b=\"1\" c='2'><!-- x --><d>&amp; t</d><e/></a>", .xml),
            ("<!doctype html><p class=x>a<br><script>if (a < b) {}</script></p>", .html),
            ("# c\na: 1\nb:\n  - \"x\" # y\n  - true\nd: |\n  text\n  more\n---\ne: &f z", .yaml), ("HTTP/2 200 OK\nA: b\nC: d", .httpHeaders),
        ]
        check(samples.allSatisfy { s in
            var end: Int32 = 0
            return CodeOutline.analyze(s.0, language: s.1).tokens.allSatisfy { t in defer { end = t.start + t.length }; return t.start >= end }
        }, "the tokens of every language are in order and do not overlap")
        // A view that is out of its scroll view draws nothing (it would draw all of it).
        tv.removeFromSuperview()
        let orphan = tv.bitmapImageRepForCachingDisplay(in: NSRect(x: 0, y: 0, width: 200, height: 40))
        if let orphan { tv.cacheDisplay(in: NSRect(x: 0, y: 0, width: 200, height: 40), to: orphan) }
        let inks = (0..<(orphan?.pixelsWide ?? 0)).contains { x in (0..<(orphan?.pixelsHigh ?? 0)).contains { (orphan?.colorAt(x: x, y: $0)?.alphaComponent ?? 0) > 0 } }
        check(orphan != nil && !inks, "a text view taken out of its scroll view draws nothing")
        _ = scroll
        return results
    }

    private static func ms(_ since: Date) -> Int { Int(Date().timeIntervalSince(since) * 1000) }

    /// One body as the viewer shows it: made ready off the main actor, then each thing a person does, timed on it.
    private static func show(_ megabytes: Int, raw: Bool) async -> [Result] {
        let name = "\(megabytes) MB \(raw ? "raw" : "formatted")"
        let r = books(megabytes: megabytes)
        var start = Date()
        let text = raw ? BodyFormatter.shownText(r) : BodyFormatter.source(r)
        let doc = CodeDocument.make(text: text, language: raw ? .plain : .json)
        let ready = ms(start)
        start = Date()
        var found = 0
        if case .hits(let hits, _) = await FindMatcher.search(FindQuery(text: "número 77"), inParts: [doc.text as String]) { found = hits.count }
        let search = ms(start)
        let last = doc.text.range(of: "Llibre", options: .backwards)

        return await steps(doc, text, last, raw: raw, enough: found > 0,
                           what: "\(name) is shown whole; off the main actor: ready \(ready) ms, search \(search) ms (\(found) found)")
    }

    @MainActor private static func steps(_ doc: CodeDocument, _ text: String, _ last: NSRange, raw: Bool, enough: Bool, what: String) -> [Result] {
        var steps: [(String, Int)] = []
        func step(_ what: String, _ f: () -> Void) { let t = Date(); f(); steps.append((what, ms(t))) }
        let c = CodeFoldController()
        let (scroll, tv, window) = view(c)
        defer { window.close() }
        func draw() {
            guard let rep = scroll.bitmapImageRepForCachingDisplay(in: scroll.bounds) else { return }
            scroll.cacheDisplay(in: scroll.bounds, to: rep)
        }
        step("show") { c.show(doc); draw() }
        step("page") { tv.scroll(NSPoint(x: 0, y: 650)); draw() }
        step("middle") { tv.scroll(NSPoint(x: 0, y: tv.frame.height / 2)); draw() }
        step("end") { tv.scroll(NSPoint(x: 0, y: tv.frame.height)); draw() }
        step("last match") { c.showFind(CodeFind(id: 1, ranges: [last], current: 0)); draw() }
        let reached = tv.findRects(in: tv.visibleRect).count == 1
        step("narrower") { window.setContentSize(NSSize(width: 560, height: 700)); draw() }
        var folds = true
        if !raw {
            step("fold") { c.toggle(line: 1); draw() }
            folds = c.collapsed == [1]
            step("collapse all") { c.collapseAll(); draw() }
            step("expand all") { c.expandAll(); draw() }
        }
        let whole = c.originalText(NSRange(location: 0, length: tv.textStorage?.length ?? 0)) == text
        let slowest = steps.map(\.1).max() ?? 0
        return [Result(ok: whole && reached && folds && enough && doc.hasFolds == !raw && slowest < 3000,
                       what: "big body: " + what + "; on it: "
                           + steps.map { "\($0.0) \($0.1)" }.joined(separator: ", ") + " ms; footprint \(footprint()) MB")]
    }

    /// The memory of the process, as Activity Monitor counts it, in MB.
    private static func footprint() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return status == KERN_SUCCESS ? Int(info.phys_footprint / 1_048_576) : 0
    }
}
