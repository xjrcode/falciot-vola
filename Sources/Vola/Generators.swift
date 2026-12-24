import FalciotDates
import Foundation
import Security

/// What the Utilities window makes or reads that is not a conversion: identifiers, random secrets and moments. Pure but
/// for the system's random numbers and its clock.

/// Random bytes of the system's secure generator.
enum SecureRandom {
    static func bytes(_ count: Int) throws -> [UInt8] {
        var b = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &b)
        // Zeros are never handed out as a secret.
        guard status == errSecSuccess else { throw ConversionError(String(format: L("El sistema no ha dado números aleatorios (%d)"), status)) }
        return b
    }
}

// MARK: - UUID

enum UUIDText {
    static func v4() throws -> String {
        text(try SecureRandom.bytes(16), version: 4)
    }

    /// RFC 9562: the milliseconds since 1970, then random bits, so they sort by when they were made. Those made at once
    /// share the millisecond and count up after it, to sort as they are listed.
    static func v7(_ count: Int, now: Date = Date()) throws -> [String] {
        let ms = UInt64(max(0, now.timeIntervalSince1970 * 1000))
        // Twelve bits for the count; it starts in the lower half to have room.
        let start = try SecureRandom.bytes(2)
        let first = Int(start[0] & 0x07) << 8 | Int(start[1])
        return try (0..<count).map { i in
            var b = try SecureRandom.bytes(16)
            let at = ms + UInt64((first + i) >> 12), n = (first + i) & 0xFFF
            for k in 0..<6 { b[k] = UInt8(truncatingIfNeeded: at >> UInt64(40 - 8 * k)) }
            b[6] = UInt8(n >> 8)
            b[7] = UInt8(n & 0xFF)
            return text(b, version: 7)
        }
    }

    private static func text(_ bytes: [UInt8], version: UInt8) -> String {
        var b = bytes
        b[6] = b[6] & 0x0F | version << 4
        b[8] = b[8] & 0x3F | 0x80
        let h = Array(HexText.encode(Data(b)))
        return [h[0..<8], h[8..<12], h[12..<16], h[16..<20], h[20..<32]].map { String($0) }.joined(separator: "-")
    }

    struct Reading: Equatable {
        var version: Int
        /// When it was made, for the versions that say it (1 and 7).
        var ms: Int64?
    }

    /// With dashes or without them, in capitals, between braces or after `urn:uuid:`. nil when it is none.
    static func read(_ text: String) -> Reading? {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if t.hasPrefix("urn:uuid:") { t.removeFirst(9) }
        if t.hasPrefix("{"), t.hasSuffix("}") { t = String(t.dropFirst().dropLast()) }
        let digits = t.filter { $0 != "-" }
        guard digits.count == 32, t.count == 32 || (t.count == 36 && t.split(separator: "-", omittingEmptySubsequences: false).map(\.count) == [8, 4, 4, 4, 12]),
              let d = try? HexText.decode(digits), d.count == 16 else { return nil }
        let b = [UInt8](d), version = Int(b[6] >> 4)
        guard b[8] & 0xC0 == 0x80 else { return Reading(version: 0) }
        switch version {
        case 7: return Reading(version: 7, ms: b[0..<6].reduce(0) { $0 << 8 | Int64($1) })
        case 1:
            // Tenths of a microsecond since 15 October 1582.
            let time = [b[6] & 0x0F, b[7], b[4], b[5], b[0], b[1], b[2], b[3]].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            return Reading(version: 1, ms: Int64(time / 10_000) - 12_219_292_800_000)
        default: return Reading(version: version)
        }
    }
}

// MARK: - Random secret

/// What a random secret is made of.
struct SecretRecipe: Equatable, Sendable {
    var isBytes = false
    var length = 32
    var lowercase = true, uppercase = true, digits = true, symbols = false
    /// Without the characters that are taken for others when read aloud or copied by hand.
    var noLookalikes = false
    var byteCount = 32
    var encoding = ByteEncoding.base64

    static let lengths = 4...1024

    var alphabet: [Character] {
        var s = ""
        if lowercase { s += "abcdefghijklmnopqrstuvwxyz" }
        if uppercase { s += "ABCDEFGHIJKLMNOPQRSTUVWXYZ" }
        if digits { s += "0123456789" }
        if symbols { s += "!#$%&()*+-./:;<=>?@[]^_{}~" }
        return s.filter { !noLookalikes || !"0Oo1lI".contains($0) }
    }

    /// How many bits have to be guessed.
    var bits: Int {
        if isBytes { return byteCount * 8 }
        let n = alphabet.count
        return n < 2 ? 0 : Int(Double(length) * log2(Double(n)))
    }

    /// Every character of the alphabet is as likely as another: a byte past the last whole turn of it is thrown away.
    func make(random: (Int) throws -> [UInt8] = SecureRandom.bytes) throws -> String {
        if isBytes { return encoding.encode(Data(try random(byteCount))) }
        let a = alphabet
        guard a.count > 1 else { throw ConversionError(L("Elige al menos un tipo de carácter")) }
        let limit = 256 - 256 % a.count
        var out = ""
        var left = length
        while left > 0 {
            for b in try random(left + left / 2 + 8) where left > 0 && Int(b) < limit {
                out.append(a[Int(b) % a.count])
                left -= 1
            }
        }
        return out
    }
}

// MARK: - Unix time

/// A moment written as a number or as a date, read one way and written every other.
@MainActor
enum MomentText {
    enum Unit: String, CaseIterable {
        case seconds = "Segundos", milliseconds = "Milisegundos", microseconds = "Microsegundos", nanoseconds = "Nanosegundos"
        fileprivate var perMillisecond: Decimal {
            switch self {
            case .seconds: Decimal(string: "0.001")!
            case .milliseconds: 1
            case .microseconds: 1000
            case .nanoseconds: 1_000_000
            }
        }
    }

    enum Reading: Equatable {
        case empty
        /// What the number was taken for.
        case number(ms: Int64, Unit)
        case date(DateHint.Moment)
        case problem(String)

        var ms: Int64? {
            switch self {
            case .number(let ms, _): ms
            case .date(let m): m.ms
            case .empty, .problem: nil
            }
        }
    }

    /// From year 1 to 9999: what the forms a date is written in can say.
    private static let range: ClosedRange<Int64> = -62_135_596_800_000...253_402_300_799_999

    /// `unit` nil: told from how long the number is, right for the dates since 1973 and until 5138. A date without a
    /// zone is in `zone`.
    static func read(_ text: String, unit: Unit? = nil, zone: TimeZone) -> Reading {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return .empty }
        if t.wholeMatch(of: /-?[0-9]{1,20}(\.[0-9]{1,9})?/) != nil, let n = Decimal(string: t, locale: Locale(identifier: "en_US_POSIX")) {
            let size = abs(n)
            let u = unit ?? (size < 100_000_000_000 ? .seconds : size < 100_000_000_000_000 ? .milliseconds : size < 100_000_000_000_000_000 ? .microseconds : .nanoseconds)
            var exact = n / u.perMillisecond, whole = Decimal()
            NSDecimalRound(&whole, &exact, 0, .down)
            guard whole >= Decimal(range.lowerBound), whole <= Decimal(range.upperBound) else { return .problem(L("Fuera de los años 1 a 9999")) }
            return .number(ms: NSDecimalNumber(decimal: whole).int64Value, u)
        }
        let s = t as NSString
        guard s.length <= 64, let d = DateHint.date(in: s, at: 0), d.range.length == s.length else {
            return .problem(L("No es un número ni una fecha que Vola entienda"))
        }
        guard !d.moment.zoned else { return .date(d.moment) }
        // The offset is that of the moment itself, not of the same numbers in UTC: they differ near a change of hour.
        func offset(_ ms: Int64) -> Int64 { Int64(zone.secondsFromGMT(for: Date(timeIntervalSince1970: Double(ms) / 1000))) * 1000 }
        let near = d.moment.ms - offset(d.moment.ms)
        return .date(DateHint.Moment(ms: d.moment.ms - offset(near), zoned: false, dayOnly: d.moment.dayOnly))
    }

    /// `2026-10-21T07:28:00Z`, with the zone's offset when it is not UTC, and the milliseconds when there are any.
    static func iso(_ ms: Int64, zone: TimeZone) -> String {
        formatter(ms % 1000 == 0 ? "yyyy-MM-dd'T'HH:mm:ssXXX" : "yyyy-MM-dd'T'HH:mm:ss.SSSXXX", zone).string(from: Date(timeIntervalSince1970: Double(ms) / 1000))
    }

    /// `Wed, 21 Oct 2026 07:28:00 GMT`, as HTTP headers and cookies write it.
    static func http(_ ms: Int64) -> String {
        formatter("EEE, dd MMM yyyy HH:mm:ss 'GMT'", .gmt).string(from: Date(timeIntervalSince1970: Double(DateHint.seconds(ms))))
    }

    private static func formatter(_ format: String, _ zone: TimeZone) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        // The same calendar all along, as the dates are read: by itself it changes to the Julian one before 1582.
        f.calendar = Calendar(identifier: .gregorian)
        f.gregorianStartDate = .distantPast
        f.timeZone = zone
        f.dateFormat = format
        return f
    }
}
