import AppKit

/// The card of a date in a response's body (`DateHint`, `DateHintPanel`, `CodeDateHover`): what reads as a date, where it
/// is found in a long text, and that the code view finds the one under the pointer. No card is shown.
enum SelfTestDates {
    typealias Result = SelfTestSidebar.Result

    @MainActor static func run() -> [Result] {
        var results: [Result] = []
        func check(_ ok: Bool, _ what: String) { results.append(Result(ok: ok, what: what)) }
        let at = { (t: String) in DateHint.parse(t) }
        check(at("2023-11-14T22:13:20Z") == .init(ms: 1_700_000_000_000, zoned: true, dayOnly: false)
              && at("2023-11-14 22:13:20.5") == .init(ms: 1_700_000_000_500, zoned: false, dayOnly: false)
              && at("2023-11-15T00:13:20.123+02:00") == .init(ms: 1_700_000_000_123, zoned: true, dayOnly: false)
              && at("2023-11-14T17:13:20.1234567-05:00") == .init(ms: 1_700_000_000_123, zoned: true, dayOnly: false)
              && at("1970-01-01") == .init(ms: 0, zoned: false, dayOnly: true) && at("0001-01-01T00:00:00Z") != nil
              && at("2023-02-29") == nil && at("2023-13-01") == nil && at("2023-11-14T25:00:00Z") == nil && at("12345678901") == nil,
              "dates: a text that is a date is read, with its zone or as UTC; another is not")
        // 23:30 UTC on 17 December is already the 18th in Madrid.
        let night = Date(timeIntervalSince1970: 1_797_550_200), madrid = TimeZone(identifier: "Europe/Madrid")!
        let days = ["2026-12-17", "2026-12-18", "2026-12-19"].compactMap(at).map { DateHint.ago($0, now: night, zone: madrid) }
        let f = RelativeDateTimeFormatter()
        f.locale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "es"); f.unitsStyle = .full; f.dateTimeStyle = .named
        check(days == [-1, 0, 1].map { f.localizedString(from: DateComponents(day: $0)) },
              "dates: a day with no time is counted in days, from today on this Mac (\(days.joined(separator: ", ")))")
        let l = DateHint.lines(1_700_000_000_500, zone: TimeZone(identifier: "Europe/Madrid")!, locale: Locale(identifier: "es_ES"))
        check(l.utc.contains("22:13:20") && l.local.contains("23:13:20") && l.zone == "Europe/Madrid" && l.seconds == "1700000000" && l.milliseconds == "1700000000500",
              "dates: the card says the moment in UTC, in the Mac's zone and as a timestamp")

        // What is found around a place of a text.
        func found(_ text: String, _ mark: String) -> String? {
            let s = text as NSString
            let r = DateHint.date(in: s, at: s.range(of: mark).location)
            return r.map { s.substring(with: $0.range) }
        }
        check(found(#"{"at":"2024-05-01T10:00:00.1234567Z","n":1}"#, "10:00") == "2024-05-01T10:00:00.1234567Z"
              && found("<posted>2024-05-01</posted>", "05-01") == "2024-05-01"
              && found("on 2024-05-01 10:00:00 +0200.", "2024") == "2024-05-01 10:00:00 +0200"
              && found("a,2024-05-01 10:00:00,5", "2024") == "2024-05-01 10:00:00",
              "dates: the whole date under the pointer is found in JSON, XML, text and CSV")
        check(found("INV-2024-05-01", "2024") == nil && found("2024-05-01-7", "2024") == nil && found("/2024-05-01/x", "2024") == nil
              && found("12024-05-01", "2024") == nil && found("2024-05-01.5", "2024") == nil && found(#"{"at":"2024-05-01"}"#, "at") == nil
              && found(#"{"at":"2024-15-01"}"#, "2024") == nil,
              "dates: part of an id, a path or a number is not a date, nor is the text beside one")
        let long = String(repeating: #"{"id":1,"at":"2024-05-01T10:00:00Z"},"#, count: 100_000) as NSString
        let start = Date()
        var hits = 0
        for k in 0..<1000 where DateHint.date(in: long, at: k * 3000) != nil { hits += 1 }
        let took = Date().timeIntervalSince(start)
        check(took < 1 && hits > 0, "dates: looking in a one-line body of \(long.length / 1_000_000) MB reads only what is near (\(Int(took * 1000)) ms for 1000)")

        // The code view: the date under a point, also after a fold is closed; nothing past the end of its line.
        let c = CodeFoldController()
        let scroll = c.makeScrollView(lineNumbers: true)
        scroll.frame = NSRect(x: 0, y: 0, width: 500, height: 300)
        c.show(CodeDocument.make(text: "{\n  \"id\": 7,\n  \"posted\": \"2024-05-01T10:00:00Z\"\n}", language: .json))
        guard let tv = scroll.documentView as? FoldingTextView, let hover = tv.dates, let lm = tv.layoutManager, let tc = tv.textContainer else {
            check(false, "dates: the code view looks for dates"); return results
        }
        lm.ensureLayout(for: tc)   // a view on screen has its visible lines laid out
        let shown = tv.string as NSString
        func middle(_ s: String) -> NSPoint {
            let g = lm.glyphRange(forCharacterRange: shown.range(of: s), actualCharacterRange: nil)
            let r = lm.boundingRect(forGlyphRange: g, in: tc)
            return NSPoint(x: r.midX + tv.textContainerOrigin.x, y: r.midY + tv.textContainerOrigin.y)
        }
        let on = hover.date(at: middle("05-01T10"))
        let end = middle("2024-05-01T10:00:00Z\"")
        check(on?.moment.ms == 1_714_557_600_000 && on.map { shown.substring(with: $0.range) } == "2024-05-01T10:00:00Z"
              && on.map { $0.rect.contains(middle("05-01T10")) } == true
              && hover.date(at: middle("\"id\"")) == nil && hover.date(at: NSPoint(x: 480, y: end.y)) == nil,
              "dates: the code view finds the date under the pointer, and none beside it")
        // The note beside a date that is a whole value: drawn after its line, in no text; none on Raw, on a folded row,
        // beside a date inside a longer text, nor where it has no room.
        let values = { (t: String, l: CodeLanguage) in DateHint.values(in: t as NSString, language: l).map(\.ms) }
        check(values(#"  "at": "2023-11-14T22:13:20Z","#, .json) == [1_700_000_000_000] && values("<at>1970-01-01</at>", .xml) == [0]
              && values("at: 1970-01-01", .yaml) == [0] && values(#"  "at": "2023-11-14T22:13:20Z","#, .plain).isEmpty
              && values(#"  "text": "sent on 2023-11-14, late","#, .json).isEmpty && values("  \"n\": 20231114000000", .json).isEmpty,
              "dates: a line's dates are those that are a whole value; none in Raw")
        let notes = tv.dateNotes(in: tv.bounds)
        let dateEnd = lm.boundingRect(forGlyphRange: lm.glyphRange(forCharacterRange: shown.range(of: "00Z\""), actualCharacterRange: nil), in: tc).maxX
        check(notes.count == 1 && notes[0].text == DateHint.ago(1_714_557_600_000) && notes[0].x > dateEnd && !tv.string.contains(notes[0].text),
              "dates: how long ago is noted after the date's line, and is not in the text")
        scroll.setFrameSize(NSSize(width: 330, height: 300)); tv.setFrameSize(NSSize(width: 290, height: 300)); lm.ensureLayout(for: tc)
        check(tv.dateNotes(in: tv.bounds).isEmpty, "dates: no note where it has no room")
        tv.setFrameSize(NSSize(width: 470, height: 300)); c.toggle(line: 0); lm.ensureLayout(for: tc)
        check(tv.dateNotes(in: tv.bounds).isEmpty, "dates: no note on a collapsed row")
        check(CodeDateHover.instancesRespond(to: NSSelectorFromString("mouseMoved:"))
              && CodeDateHover.instancesRespond(to: NSSelectorFromString("mouseEntered:"))
              && CodeDateHover.instancesRespond(to: NSSelectorFromString("mouseExited:")),
              "dates: the code view's dates answer the tracking area's messages")
        return results
    }
}
