import FalciotDates
import Foundation

typealias DateHint = FalciotDates.DateHint

extension DateHint {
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
}
