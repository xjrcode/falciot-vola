import Foundation

/// What a date's card says (`DateHintPanel`), when the pointer rests on a date of a response's body: how long ago or in
/// how long it is, the moment in UTC, in the Mac's time zone, and as a timestamp.
///
/// A text is a date when it is one whole: `2024-05-01`, `2024-05-01 10:00:00`, `2024-05-01T10:00:00.123Z`, with a
/// zone (`Z`, `+02`, `+02:00`, `+0200`) or without. Read by hand, not with a formatter: it is asked as the pointer
/// moves, and APIs write these few forms.
@MainActor
enum DateHint {
    /// The second a millisecond timestamp is in (floor, also before 1970; no overflow at the ends of Int64, which
    /// some programs write as "never").
    nonisolated static func seconds(_ ms: Int64) -> Int64 { ms / 1000 - (ms % 1000 < 0 ? 1 : 0) }

    struct Moment: Equatable {
        /// Milliseconds since 1970, UTC.
        let ms: Int64
        /// The text said its zone. Without one (a date alone, say) it is read as UTC.
        let zoned: Bool
        /// The text is a day with no time.
        let dayOnly: Bool
    }

    static func parse(_ text: String) -> Moment? {
        guard text.utf8.count <= 40 else { return nil }
        let u = Array(text.utf8)
        guard u.count >= 10, u[4] == 45, u[7] == 45 else { return nil }
        func number(_ from: Int, _ count: Int) -> Int? {
            guard from + count <= u.count else { return nil }
            var n = 0
            for c in u[from ..< from + count] {
                guard c >= 48, c <= 57 else { return nil }
                n = n * 10 + Int(c - 48)
            }
            return n
        }
        guard let y = number(0, 4), let mo = number(5, 2), let d = number(8, 2), y >= 1, (1...12).contains(mo) else { return nil }
        let leap = (y % 4 == 0 && y % 100 != 0) || y % 400 == 0
        let lengths = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        guard d >= 1, d <= lengths[mo - 1] else { return nil }
        var h = 0, mi = 0, s = 0, milli = 0, at = 10, zoned = false, offset = 0
        if at < u.count {
            guard u[at] == 84 || u[at] == 32, let hh = number(at + 1, 2), at + 3 < u.count, u[at + 3] == 58,
                  let mm = number(at + 4, 2), hh < 24, mm < 60 else { return nil }
            h = hh; mi = mm; at += 6
            if at < u.count, u[at] == 58 {
                guard let ss = number(at + 1, 2), ss < 61 else { return nil }
                s = min(ss, 59); at += 3
                if at < u.count, u[at] == 46 || u[at] == 44 {
                    at += 1
                    var digits = 0
                    while at < u.count, u[at] >= 48, u[at] <= 57 {
                        if digits < 3 { milli = milli * 10 + Int(u[at] - 48) }
                        digits += 1; at += 1
                    }
                    guard digits > 0 else { return nil }
                    if digits == 1 { milli *= 100 } else if digits == 2 { milli *= 10 }
                }
            }
            if at + 1 < u.count, u[at] == 32, u[at + 1] == 43 || u[at + 1] == 45 { at += 1 }
            if at < u.count {
                if u[at] == 90 || u[at] == 122 {
                    zoned = true; at += 1
                } else if u[at] == 43 || u[at] == 45 {
                    let sign = u[at] == 45 ? -1 : 1
                    guard let oh = number(at + 1, 2), oh <= 15 else { return nil }
                    at += 3
                    var om = 0
                    if at < u.count, u[at] == 58 {
                        at += 1
                        guard at < u.count else { return nil }
                    }
                    if at < u.count {
                        guard let m = number(at, 2), m < 60 else { return nil }
                        om = m; at += 2
                    }
                    zoned = true; offset = sign * (oh * 60 + om)
                }
                guard at == u.count else { return nil }
            }
        }
        // Days since 1970 (the days-from-civil arithmetic, proleptic Gregorian).
        let yy = mo <= 2 ? y - 1 : y
        let era = (yy >= 0 ? yy : yy - 399) / 400
        let yoe = yy - era * 400
        let doy = (153 * (mo + (mo > 2 ? -3 : 9)) + 2) / 5 + d - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        let days = era * 146_097 + doe - 719_468
        let seconds = Int64(days) * 86_400 + Int64(h * 3600 + mi * 60 + s) - Int64(offset * 60)
        return Moment(ms: seconds * 1000 + Int64(milli), zoned: zoned, dayOnly: u.count == 10)
    }

    /// The date at `index` of a text of any length (a line of JSON, XML, plain text), with its place in it. Only a date
    /// that stands by itself: next to a letter, a digit, a dash, a slash or a dot it is part of something else (an id,
    /// a path, a file's name). Only the few characters around `index` are read, so a one-line body of megabytes is fine.
    static func date(in text: NSString, at index: Int) -> (moment: Moment, range: NSRange)? {
        guard index >= 0, index < text.length else { return nil }
        let from = max(0, index - 48), to = min(text.length, index + 48)
        let near = text.substring(with: NSRange(location: from, length: to - from)) as NSString
        for m in pattern.matches(in: near as String, range: NSRange(location: 0, length: near.length)) {
            let r = NSRange(location: m.range.location + from, length: m.range.length)
            guard NSLocationInRange(index, r) else { continue }
            return parse(near.substring(with: m.range)).map { ($0, r) }
        }
        return nil
    }

    /// The dates that are a whole value of `line` (a displayed line of a response): between quotes, or the whole text of
    /// an XML element; in YAML, where a value needs no quotes, any. A date inside a longer text is not one. A line too
    /// long to be one of a formatted body is not read.
    static func values(in line: NSString, language: CodeLanguage) -> [Moment] {
        guard language != .plain, line.length >= 12, line.length <= 4096 else { return [] }
        return pattern.matches(in: line as String, range: NSRange(location: 0, length: line.length)).compactMap { m in
            let end = NSMaxRange(m.range)
            if language != .yaml {
                guard m.range.location > 0, end < line.length else { return nil }
                let pair = (line.character(at: m.range.location - 1), line.character(at: end))
                guard pair == (34, 34) || pair == (39, 39) || pair == (62, 60) else { return nil }   // "…"  '…'  >…<
            }
            return parse(line.substring(with: m.range))
        }
    }

    private static let pattern = try! NSRegularExpression(pattern:
        #"(?<![\p{L}\p{N}_./-])\d{4}-\d{2}-\d{2}(?:[T ]\d{2}:\d{2}(?::\d{2}(?:\.\d{1,9})?)?(?: ?[Zz]| ?[+-]\d{2}(?::?\d{2})?)?)?(?![\p{L}\p{N}_/:-]|\.\p{N})"#)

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

    // The card runs on the main actor. Retain one pair, replacing it when regional settings change.
    private static var formatters: (locale: Locale, zone: TimeZone, utc: DateFormatter, local: DateFormatter)?

    /// The moment written every way: in UTC and in `zone` (with its name) as the Mac's own settings write a date and
    /// its time (day, month and year in the region's order, the time to the second, 12 or 24 hours as set), and as a
    /// timestamp.
    static func lines(_ ms: Int64, zone: TimeZone = .current, locale: Locale = .current)
        -> (utc: String, zone: String, local: String, seconds: String, milliseconds: String) {
        // (`seconds`: the second a millisecond is in, also before 1970 and at the ends of Int64.)
        let d = Date(timeIntervalSince1970: Double(ms) / 1000)
        let pair: (locale: Locale, zone: TimeZone, utc: DateFormatter, local: DateFormatter)
        if let cached = formatters, cached.locale == locale, cached.zone == zone {
            pair = cached
        } else {
            let utc = DateFormatter()
            utc.locale = locale
            utc.setLocalizedDateFormatFromTemplate("ddMMyyyyjjmmss")
            utc.timeZone = TimeZone(identifier: "UTC")
            let local = DateFormatter()
            local.locale = locale
            local.dateFormat = utc.dateFormat
            local.timeZone = zone
            pair = (locale, zone, utc, local)
            formatters = pair
        }
        return (pair.utc.string(from: d), zone.identifier, pair.local.string(from: d), String(seconds(ms)), String(ms))
    }
}
