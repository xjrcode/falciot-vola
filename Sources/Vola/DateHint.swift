import FalciotDates
import Foundation

typealias DateHint = FalciotDates.DateHint

extension DateHint {
    /// The date at `index` of a text of any length (a line of JSON, XML, plain text), with its place in it. Only a date
    /// that stands by itself: next to a letter, a digit, a dash, a slash or a dot it is part of something else (an id,
    /// a path, a file's name). Only the few characters around `index` are read, so a one-line body of megabytes is fine.
    static func date(in text: NSString, at index: Int) -> (moment: Moment, range: NSRange)? {
        guard let near = near(text, index) else { return nil }
        return found(in: near.text).first { NSLocationInRange(index - near.from, $0.range) }
            .map { ($0.moment, NSRange(location: $0.range.location + near.from, length: $0.range.length)) }
    }

    private static func near(_ text: NSString, _ index: Int) -> (text: NSString, from: Int)? {
        guard index >= 0, index < text.length else { return nil }
        let from = max(0, index - 48), to = min(text.length, index + 48)
        return (text.substring(with: NSRange(location: from, length: to - from)) as NSString, from)
    }

    /// The dates of a short text, in order.
    private static func found(in text: NSString) -> [(moment: Moment, range: NSRange, http: Bool)] {
        let all = NSRange(location: 0, length: text.length)
        let iso = pattern.matches(in: text as String, range: all).compactMap { m in parse(text.substring(with: m.range)).map { ($0, m.range, false) } }
        let http = httpPattern.matches(in: text as String, range: all).compactMap { m in httpDate(m, text).map { ($0, m.range, true) } }
        return http.isEmpty ? iso : (iso + http).sorted { $0.1.location < $1.1.location }
    }

    /// The dates that are a whole value of `line` (a displayed line of a response): between quotes, or the whole text of
    /// an XML element; in YAML, where a value needs no quotes, any. A date inside a longer text is not one. A line too
    /// long to be one of a formatted body is not read. The headers have their own (`note(header:value:arrived:)`).
    static func values(in line: NSString, language: CodeLanguage) -> [Moment] {
        guard language != .plain, language != .httpHeaders, line.length >= 12, line.length <= 4096 else { return [] }
        return found(in: line).compactMap { d in
            let end = NSMaxRange(d.range)
            if language != .yaml {
                guard d.range.location > 0, end < line.length else { return nil }
                let pair = (line.character(at: d.range.location - 1), line.character(at: end))
                guard pair == (34, 34) || pair == (39, 39) || pair == (62, 60) else { return nil }   // "…"  '…'  >…<
            }
            return d.moment
        }
    }

    private static let pattern = try! NSRegularExpression(pattern:
        #"(?<![\p{L}\p{N}_./-])\d{4}-\d{2}-\d{2}(?:[T ]\d{2}:\d{2}(?::\d{2}(?:\.\d{1,9})?)?(?: ?[Zz]| ?[+-]\d{2}(?::?\d{2})?)?)?(?![\p{L}\p{N}_/:-]|\.\p{N})"#)

    // MARK: Dates of HTTP

    private static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]

    /// The three forms of RFC 9110 (`Wed, 21 Oct 2026 07:28:00 GMT`, `Wednesday, 21-Oct-26 07:28:00 GMT`,
    /// `Wed Oct 21 07:28:00 2026`), the one cookies are often sent with (`Wed, 21-Oct-2026 07:28:00 GMT`) and that of
    /// mail and feeds (`+0200` for a zone). The day of the week is asked for: it is what tells one from other numbers.
    /// A zone by another name (`EST`) is not known, so that date is not read: it is not taken for UTC.
    private static let httpPattern: NSRegularExpression = {
        let day = "(?:mon|tues?|wed(?:nes)?|thu(?:rs)?|fri|sat(?:ur)?|sun)(?:day)?", month = "(" + months.joined(separator: "|") + ")"
        let time = #"(\d{2}:\d{2}:\d{2})"#
        return try! NSRegularExpression(pattern: #"(?<![\p{L}\p{N}_])(?i:"# + day + #"(?:, ?(\d{1,2})([ -])"# + month + #"\2(\d{4}|\d{2}) "# + time
            + #"(?: (GMT|UTC|Z|[+-]\d{4}))?| "# + month + #" {1,2}(\d{1,2}) "# + time + #" (\d{4})))(?![\p{L}\p{N}_:]|\.\p{N}| ?[A-Z]{2,5}(?![\p{L}\p{N}])| ?[+-]\d)"#)
    }()

    private static func httpDate(_ m: NSTextCheckingResult, _ text: NSString) -> Moment? {
        func part(_ i: Int) -> String? { m.range(at: i).location == NSNotFound ? nil : text.substring(with: m.range(at: i)) }
        let short = part(1) == nil   // Wed Oct 21 07:28:00 2026
        guard let day = part(short ? 8 : 1).flatMap({ Int($0) }), let name = part(short ? 7 : 3)?.lowercased(), let month = months.firstIndex(of: name),
              let y = part(short ? 10 : 4), var year = Int(y), let time = part(short ? 9 : 5) else { return nil }
        if y.count == 2 { year += year >= 70 ? 1900 : 2000 }   // as cookies are read (RFC 6265)
        let zone = part(6).map { $0.first == "+" || $0.first == "-" ? $0 : "Z" } ?? ""
        // Written as the date it is, and read as any other: a day or an hour that does not exist is refused there.
        return parse(String(format: "%04d-%02d-%02dT", year, month + 1, day) + time + zone)
    }

    // MARK: Headers and cookies

    /// `Max-Age` of a cookie: seconds from when the response arrived, which is the moment they stand for.
    private static let maxAgePattern = try! NSRegularExpression(pattern: #"(?i)(?<=[;,\s])max-age ?= ?"?(\d{1,10})(?![\d.])"#)

    private static func maxAges(in text: NSString, arrived: Date) -> [(moment: Moment, range: NSRange)] {
        maxAgePattern.matches(in: text as String, range: NSRange(location: 0, length: text.length)).compactMap { m in
            // 0 deletes the cookie: it is no moment.
            guard let seconds = Double(text.substring(with: m.range(at: 1))), seconds > 0 else { return nil }
            return (Moment(ms: Int64((arrived.timeIntervalSince1970 + seconds) * 1000), zoned: true, dayOnly: false), m.range)
        }
    }

    /// The `Max-Age` at `index` of a text, as the moment it stands for. Only a cookie's: that of `Cache-Control` counts
    /// from when the answer was made, less the time it spent in a cache, and that of `Strict-Transport-Security` starts
    /// again with every answer. `cookie`: the text is a `Set-Cookie` value; otherwise its line has to be that header
    /// (`Set-Cookie: …`, or `< Set-Cookie: …` in the timeline).
    static func maxAge(in text: NSString, at index: Int, cookie: Bool, arrived: Date) -> (moment: Moment, range: NSRange)? {
        guard let near = near(text, index),
              let d = maxAges(in: near.text, arrived: arrived).first(where: { NSLocationInRange(index - near.from, $0.range) }) else { return nil }
        if !cookie {
            var start = index
            while start > 0, index - start < 16_384, text.character(at: start - 1) != 10 { start -= 1 }
            guard text.substring(with: NSRange(location: start, length: min(16, text.length - start))).lowercased()
                .trimmingPrefix("< ").hasPrefix("set-cookie:") else { return nil }
        }
        return (d.moment, NSRange(location: d.range.location + near.from, length: d.range.length))
    }

    /// What is noted beside a header: how long ago its date is, or in how long. An HTTP date anywhere in it, another kind
    /// only when it is all the value; of a cookie its `Max-Age`, which counts more than its `Expires` (RFC 6265). nil
    /// without one, or with more than two (several cookies in one header).
    static func note(header name: String, value: String, arrived: Date?, now: Date = Date()) -> String? {
        let v = value as NSString
        guard v.length >= 8, v.length <= 4096 else { return nil }
        let dates = found(in: v).filter { $0.http || $0.range.length == v.length }.map(\.moment)
        let ages = name.lowercased() == "set-cookie" ? arrived.map { maxAges(in: v, arrived: $0).map(\.moment) } ?? [] : []
        let shown = ages.isEmpty ? dates : ages.count >= dates.count ? ages : []
        guard (1...2).contains(shown.count) else { return nil }
        return shown.map { ago($0, now: now) }.joined(separator: " · ")
    }

    /// The same for a line `Name: value` of the headers as text, or of the timeline (`> ` sent, `< ` received).
    static func note(line: String, timeline: Bool, arrived: Date?, now: Date = Date()) -> String? {
        var line = Substring(line)
        if timeline {
            guard line.hasPrefix("< ") || line.hasPrefix("> ") else { return nil }
            line = line.dropFirst(2)
        }
        guard let colon = line.firstIndex(of: ":") else { return nil }
        return note(header: String(line[..<colon]), value: line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces), arrived: arrived, now: now)
    }

    private static let relative: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.locale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "es")   // the app's language
        f.unitsStyle = .full
        f.dateTimeStyle = .named   // "now", "yesterday"
        return f
    }()

    /// "3 years ago", "in 2 days": in the app's language.
    static func ago(_ ms: Int64, now: Date = Date()) -> String {
        relative.localizedString(for: Date(timeIntervalSince1970: Double(ms) / 1000), relativeTo: now)
    }

    /// The same for a date of a text. A day with no time is counted in days from today's date on this Mac ("today",
    /// "yesterday"), not in hours from its midnight.
    static func ago(_ m: Moment, now: Date = Date(), zone: TimeZone = .current) -> String {
        guard m.dayOnly else { return ago(m.ms, now: now) }
        let day = 86_400.0
        let today = ((now.timeIntervalSince1970 + Double(zone.secondsFromGMT(for: now))) / day).rounded(.down)
        let days = Int((Double(m.ms) / 1000 / day).rounded(.down) - today)
        if days == 0 { return relative.localizedString(from: DateComponents(day: 0)) }
        return ago(m.ms, now: Date(timeIntervalSince1970: today * day))
    }
}
