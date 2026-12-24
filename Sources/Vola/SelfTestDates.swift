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
        // HTTP dates: the three forms of RFC 9110, that of cookies and that of mail; 1792567680 is 21 October 2026, 07:28.
        func http(_ t: String) -> DateHint.Moment? { DateHint.date(in: t as NSString, at: 0).flatMap { $0.range.length == (t as NSString).length ? $0.moment : nil } }
        let october = DateHint.Moment(ms: 1_792_567_680_000, zoned: true, dayOnly: false)
        check(["Wed, 21 Oct 2026 07:28:00 GMT", "Wednesday, 21-Oct-26 07:28:00 GMT", "Wed, 21-Oct-2026 07:28:00 GMT", "wed, 21 oct 2026 07:28:00 gmt".replacingOccurrences(of: "gmt", with: "GMT"),
               "Wed, 21 Oct 2026 09:28:00 +0200", "Wed, 21 Oct 2026 07:28:00 UTC"].allSatisfy { http($0) == october }
              && http("Wed Oct 21 07:28:00 2026") == .init(ms: october.ms, zoned: false, dayOnly: false)
              && http("Sun Nov  6 08:49:37 1994")?.ms == 784_111_777_000 && http("Sunday, 06-Nov-94 08:49:37 GMT")?.ms == 784_111_777_000
              && http("Thu, 01 Jan 1970 00:00:00 GMT")?.ms == 0,
              "dates: an HTTP date is read in each of its forms")
        check(["Wed, 31 Feb 2026 07:28:00 GMT", "Wed, 21 Oct 2026 25:28:00 GMT", "Wed, 21 Oct 2026 07:28:00 EST", "Wed, 21 Oct 2026", "21 Oct 2026 07:28:00 GMT", "Wed, 21 Okt 2026 07:28:00 GMT",
               "Wed, 21 Oct-2026 07:28:00 GMT"].allSatisfy { t in (0..<(t as NSString).length).allSatisfy { DateHint.date(in: t as NSString, at: $0) == nil } },
              "dates: one that does not exist, is cut or has a zone it does not know is not")
        check(found("a=1; Expires=Wed, 21 Oct 2026 07:28:00 GMT; Path=/", "Oct") == "Wed, 21 Oct 2026 07:28:00 GMT"
              && found("a=1; expires=Wed, 21-Oct-2026 07:28:00 GMT, b=2", "GMT") == "Wed, 21-Oct-2026 07:28:00 GMT" && found("a=1; Expires=Wed, 21 Oct 2026 07:28:00 GMT", "Expires") == nil
              && values(#"  "at": "Wed, 21 Oct 2026 07:28:00 GMT","#, .json) == [october.ms] && values("<pubDate>Wed, 21 Oct 2026 07:28:00 GMT</pubDate>", .xml) == [october.ms],
              "dates: an HTTP date is found in a cookie, in JSON and in a feed")

        // Max-Age: of a cookie only, from when the response arrived.
        let arrived = Date(timeIntervalSince1970: 1_700_000_000)
        func age(_ t: String, cookie: Bool = false, at mark: String = "ax-") -> Int64? {
            DateHint.maxAge(in: t as NSString, at: (t as NSString).range(of: mark, options: .caseInsensitive).location, cookie: cookie, arrived: arrived)?.moment.ms
        }
        check(age("a=1; Max-Age=3600; Path=/", cookie: true) == 1_700_003_600_000 && age("a=1;max-age=60", cookie: true) == 1_700_000_060_000
              && age("HTTP/2 200 OK\nSet-Cookie: a=1; Max-Age=60\nX: 1") == 1_700_000_060_000 && age("* x\n< set-cookie: a=1; Max-Age=60") == 1_700_000_060_000
              && age("Cache-Control: max-age=60") == nil && age("< Strict-Transport-Security: max-age=60") == nil && age("Set-Cookie: a=1\nCache-Control: public, max-age=60") == nil
              && age("a=1; Max-Age=0", cookie: true) == nil && age("a=1; Max-Age=99999999999999", cookie: true) == nil && age("a=1; Max-Age=60", cookie: true, at: "a=1") == nil,
              "dates: a cookie's Max-Age counts from when the response arrived; that of a cache does not")
        let later = arrived.addingTimeInterval(600)
        func note(_ h: String, _ v: String) -> String? { DateHint.note(header: h, value: v, arrived: arrived, now: later) }
        check(note("Date", "Tue, 14 Nov 2023 22:13:20 GMT") == DateHint.ago(1_700_000_000_000, now: later) && note("X-At", "2023-11-14T22:13:20Z") == DateHint.ago(1_700_000_000_000, now: later)
              && note("Set-Cookie", "a=1; Max-Age=3600; Expires=Wed, 21 Oct 2026 07:28:00 GMT") == DateHint.ago(1_700_003_600_000, now: later)
              && note("Set-Cookie", "a=1; Expires=Wed, 21 Oct 2026 07:28:00 GMT") == DateHint.ago(october.ms, now: later)
              && note("Cache-Control", "max-age=3600") == nil && note("X-Id", "order 2023-11-14 of 7") == nil && note("Server", "nothing here") == nil
              && DateHint.note(line: "< Date: Tue, 14 Nov 2023 22:13:20 GMT", timeline: true, arrived: arrived, now: later) != nil
              && DateHint.note(line: "* Date: Tue, 14 Nov 2023 22:13:20 GMT", timeline: true, arrived: arrived, now: later) == nil,
              "dates: how long ago is noted beside a header and a cookie, whose Max-Age counts more than its Expires")
        let demo = StoredResponse(requestID: "x", date: Date(timeIntervalSince1970: 1_699_999_999.5), elapsedMs: 500)
        check(demo.arrived == arrived, "dates: a response arrives when it has taken its time")

        // The views: a cookie, and the timeline, whose lines end where they end.
        let cookie = HintTextView.make()
        cookie.header = "Set-Cookie"; cookie.dates?.arrived = arrived
        cookie.setFrameSize(NSSize(width: 1400, height: 40)); cookie.textContainer?.containerSize = NSSize(width: 1400, height: 1000)
        cookie.string = "sid=abc; Max-Age=3600; Expires=Wed, 21 Oct 2026 07:28:00 GMT"
        func under(_ v: HintTextView, _ s: String) -> (moment: DateHint.Moment, range: NSRange, rect: NSRect, isMaxAge: Bool)? {
            guard let lm = v.layoutManager, let tc = v.textContainer else { return nil }
            let r = lm.boundingRect(forGlyphRange: lm.glyphRange(forCharacterRange: (v.string as NSString).range(of: s), actualCharacterRange: nil), in: tc)
            return v.dates?.date(at: NSPoint(x: r.midX + v.textContainerOrigin.x, y: r.midY + v.textContainerOrigin.y))
        }
        let byAge = under(cookie, "Age=3"), byDate = under(cookie, "21 Oct")
        check(byAge?.isMaxAge == true && byAge?.moment.ms == 1_700_003_600_000 && byDate?.isMaxAge == false && byDate?.moment == october && under(cookie, "sid") == nil
              && cookie.dateNotes(in: cookie.bounds).map(\.text) == [DateHint.ago(1_700_003_600_000)] && !cookie.string.contains(DateHint.ago(1_700_003_600_000)),
              "dates: a cookie's view finds both, and notes the one that counts")
        cookie.setFrameSize(NSSize(width: 100, height: 40))
        let narrow = cookie.dateNotes(in: cookie.bounds).isEmpty
        let line = HintTextView.make()
        line.dates?.arrived = arrived
        line.setFrameSize(NSSize(width: 1400, height: 200)); line.textContainer?.containerSize = NSSize(width: 1400, height: 1000)
        line.string = "* 2023-11-14\n> GET / HTTP/1.1\n< Date: Tue, 14 Nov 2023 22:13:20 GMT\n< set-cookie: a=1; Max-Age=60\n< cache-control: max-age=60\n"
        check(narrow && under(line, "14 Nov")?.moment.ms == 1_700_000_000_000 && under(line, "Max-Age=60")?.isMaxAge == true && under(line, "2023-11-14")?.moment.dayOnly == true
              && under(line, "cache") == nil && line.dateNotes(in: line.bounds).count == 2, "dates: the timeline finds those of its headers; no note where it has no room")
        // The headers as text, in the code view.
        c.show(CodeDocument.make(text: "HTTP/2 200 OK\nDate: Tue, 14 Nov 2023 22:13:20 GMT\nSet-Cookie: a=1; Max-Age=60", language: .httpHeaders))
        tv.dates?.arrived = arrived
        scroll.setFrameSize(NSSize(width: 1000, height: 300)); tv.setFrameSize(NSSize(width: 980, height: 300)); lm.ensureLayout(for: tc)
        check(tv.dateNotes(in: tv.bounds).map(\.text) == [1_700_000_000_000, 1_700_000_060_000].map { DateHint.ago($0) }, "dates: the headers as text have their notes")
        for lang in ["ca", "en"] {
            check(!(SelfTest.localizationTable(lang)["Contado desde que llegó la respuesta"] ?? "").isEmpty, "dates: the text of a Max-Age is translated to \(lang)")
        }
        check(CodeDateHover.instancesRespond(to: NSSelectorFromString("mouseMoved:"))
              && CodeDateHover.instancesRespond(to: NSSelectorFromString("mouseEntered:"))
              && CodeDateHover.instancesRespond(to: NSSelectorFromString("mouseExited:")),
              "dates: the code view's dates answer the tracking area's messages")
        return results
    }
}
