import Foundation

/// The conversions of the Utilities window: pure functions from a text to a text or to bytes. Nothing here touches the
/// network, the disk or the state of the app.

/// Why a text cannot be converted, in the app's language.
struct ConversionError: LocalizedError, Equatable {
    var message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

// MARK: - Base64

enum Base64Text {
    static func encode(_ data: Data, urlSafe: Bool, padding: Bool) -> String {
        var s = data.base64EncodedString()
        if urlSafe { s = s.replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_") }
        if !padding { while s.hasSuffix("=") { s.removeLast() } }
        return s
    }

    /// Either alphabet (never both in one text), with or without padding; spaces and line breaks are skipped, and so is
    /// the start of a `data:` address.
    static func decode(_ text: String) throws(ConversionError) -> Data {
        var u = Array(text.utf8)
        if text.hasPrefix("data:"), let comma = text.range(of: ";base64,") {
            u = Array(text[comma.upperBound...].utf8)
        }
        var out: [UInt8] = []
        out.reserveCapacity(u.count + 3)
        var padding = 0, standard = false, urlSafe = false
        for (i, c) in u.enumerated() {
            switch c {
            case 0x20, 0x09, 0x0A, 0x0D: continue
            case 0x3D: padding += 1; continue                       // =
            case 0x2B, 0x2F: standard = true; out.append(c)          // + /
            case 0x2D: urlSafe = true; out.append(0x2B)              // -
            case 0x5F: urlSafe = true; out.append(0x2F)              // _
            case 0x30...0x39, 0x41...0x5A, 0x61...0x7A: out.append(c)
            default: throw ConversionError(String(format: L("El carácter %d no es de Base64"), i + 1))
            }
            if padding > 0 { throw ConversionError(L("Hay texto después del relleno (=)")) }
        }
        if standard, urlSafe { throw ConversionError(L("Mezcla los dos alfabetos de Base64 (+ / y - _)")) }
        let missing = (4 - out.count % 4) % 4
        guard missing != 3, padding == 0 || padding == missing else { throw ConversionError(L("El texto está cortado: no es un Base64 entero")) }
        out.append(contentsOf: repeatElement(0x3D, count: missing))
        guard let d = Data(base64Encoded: Data(out)) else { throw ConversionError(L("El texto no es Base64")) }
        return d
    }
}

/// Bytes as something to read: their text, or what they look like.
enum ByteText {
    /// The text of the bytes when they are one: UTF-8 without control characters other than tabs and line breaks.
    static func text(_ data: Data) -> String? {
        guard let s = String(data: data, encoding: .utf8) else { return nil }
        for u in s.unicodeScalars where u.value < 0x20 || u.value == 0x7F {
            guard u == "\n" || u == "\r" || u == "\t" else { return nil }
        }
        return s
    }

    /// The kind of file the first bytes say, with the extension it is saved with; nil when they say nothing known.
    static func format(_ data: Data) -> (name: String, ext: String)? {
        let b = [UInt8](data.prefix(12))
        func starts(_ s: [UInt8]) -> Bool { b.starts(with: s) }
        if starts([0x89, 0x50, 0x4E, 0x47]) { return ("PNG", "png") }
        if starts([0xFF, 0xD8, 0xFF]) { return ("JPEG", "jpg") }
        if starts(Array("GIF8".utf8)) { return ("GIF", "gif") }
        if starts(Array("%PDF".utf8)) { return ("PDF", "pdf") }
        if starts([0x50, 0x4B, 0x03, 0x04]) { return ("ZIP", "zip") }
        if starts([0x1F, 0x8B]) { return ("gzip", "gz") }
        if b.count >= 12, starts(Array("RIFF".utf8)), Array(b[8..<12]) == Array("WEBP".utf8) { return ("WebP", "webp") }
        return nil
    }

    static let hexLimit = 64 * 1024

    /// The first bytes, sixteen to a line: where, in hexadecimal and as characters.
    static func hexDump(_ data: Data, limit: Int = hexLimit) -> String {
        let b = [UInt8](data.prefix(limit))
        var lines: [String] = []
        for at in stride(from: 0, to: b.count, by: 16) {
            let row = b[at..<min(at + 16, b.count)]
            var hex = row.map { String(format: "%02x", $0) }
            hex += Array(repeating: "  ", count: 16 - hex.count)
            let chars = String(row.map { $0 >= 0x20 && $0 < 0x7F ? Character(UnicodeScalar($0)) : "." })
            lines.append(String(format: "%08x  ", at) + hex[0..<8].joined(separator: " ") + "  " + hex[8..<16].joined(separator: " ") + "  " + chars)
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - URL

enum URLText {
    /// What RFC 3986 never needs to encode.
    private static let unreserved = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~".utf8)
    /// What gives a URL its shape: left alone when a whole one is encoded.
    private static let reserved = Set(":/?#[]@!$&'()*+,;=".utf8)

    /// `whole`: a complete address, whose separators stay. Otherwise the text is one value and everything but letters,
    /// digits and `-._~` is encoded.
    static func encode(_ text: String, whole: Bool) -> String {
        var out: [UInt8] = []
        let hex = Array("0123456789ABCDEF".utf8)
        for b in text.utf8 {
            if unreserved.contains(b) || (whole && reserved.contains(b)) { out.append(b) }
            else { out += [0x25, hex[Int(b >> 4)], hex[Int(b & 15)]] }
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// `plusIsSpace`: a `+` is a space, as forms write it.
    static func decode(_ text: String, plusIsSpace: Bool) throws(ConversionError) -> String {
        let u = Array(text.utf8)
        func digit(_ c: UInt8) -> UInt8? {
            switch c {
            case 0x30...0x39: c - 0x30
            case 0x41...0x46: c - 0x37
            case 0x61...0x66: c - 0x57
            default: nil
            }
        }
        var out: [UInt8] = []
        out.reserveCapacity(u.count)
        var i = 0
        while i < u.count {
            if u[i] == 0x25 {
                guard i + 2 < u.count, let a = digit(u[i + 1]), let b = digit(u[i + 2]) else {
                    throw ConversionError(String(format: L("El %% de la posición %d no va seguido de dos cifras hexadecimales"), i + 1))
                }
                out.append(a << 4 | b)
                i += 3
            } else {
                out.append(plusIsSpace && u[i] == 0x2B ? 0x20 : u[i])
                i += 1
            }
        }
        guard let s = String(bytes: out, encoding: .utf8) else { throw ConversionError(L("Los bytes descodificados no son texto UTF-8")) }
        return s
    }
}

// MARK: - JSON

enum JSONText {
    /// `text` as a JSON string, between quotes. Slashes and accents stay as they are.
    static func escape(_ text: String) -> String { JSONValue.quote(text) }

    /// The text a JSON string holds, given with its quotes or without them.
    static func unescape(_ text: String) throws(ConversionError) -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.utf8.count >= 2, t.hasPrefix("\""), t.hasSuffix("\""), let s = string(t) { return s }
        // Without the quotes around it: what is copied from between them. A line break in it is a line break.
        let loose = text.replacingOccurrences(of: "\r\n", with: "\\n").replacingOccurrences(of: "\n", with: "\\n").replacingOccurrences(of: "\t", with: "\\t")
        if let s = string("\"" + loose + "\"") { return s }
        throw ConversionError(L("No es el texto de una cadena JSON: hay comillas sin escapar o una barra invertida que no se entiende"))
    }

    private static func string(_ literal: String) -> String? {
        (try? JSONSerialization.jsonObject(with: Data(literal.utf8), options: .fragmentsAllowed)) as? String
    }

    /// Whether the text is one JSON value; the reason, with its position when it can be told, when it is not.
    static func check(_ text: String) throws(ConversionError) {
        do { _ = try JSONSerialization.jsonObject(with: Data(text.utf8), options: .fragmentsAllowed) } catch {
            do { _ = try OrderedJSON.parse(text) } catch let e { throw ConversionError(e.localizedDescription) }
            throw ConversionError(L("El texto no es JSON"))
        }
    }

    /// Two spaces per level. Numbers, escapes and the order of the keys stay as they were written.
    static func format(_ text: String) throws(ConversionError) -> String {
        try check(text)
        return BodyFormatter.indentJSON(text)
    }

    /// The same value in one line, without the spaces between its parts.
    static func minify(_ text: String) throws(ConversionError) -> String {
        try check(text)
        var out: [UInt8] = []
        var inString = false, escaped = false
        for c in text.utf8 {
            if inString {
                out.append(c)
                if escaped { escaped = false } else if c == 0x5C { escaped = true } else if c == 0x22 { inString = false }
            } else if c == 0x22 { inString = true; out.append(c) }
            else if c != 0x20, c != 0x09, c != 0x0A, c != 0x0D { out.append(c) }
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// Whether the text is a JSON object or list (a bare number or word is JSON too, but nobody means it).
    static func isContainer(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let a = t.first, let b = t.last, (a == "{" && b == "}") || (a == "[" && b == "]") else { return false }
        return (try? JSONSerialization.jsonObject(with: Data(t.utf8))) != nil
    }
}

// MARK: - Hexadecimal

enum HexText {
    static func encode(_ data: Data, spaced: Bool = false) -> String {
        let digits = Array("0123456789abcdef".utf8)
        var out: [UInt8] = []
        out.reserveCapacity(data.count * 3)
        for b in data {
            if spaced, !out.isEmpty { out.append(0x20) }
            out.append(digits[Int(b >> 4)])
            out.append(digits[Int(b & 15)])
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// The bytes of pairs of digits, together or apart: spaces, line breaks, `:`, `-` and `,` between them, and `0x` or
    /// `\x` before them, are skipped.
    static func decode(_ text: String) throws(ConversionError) -> Data {
        let u = Array(text.utf8), between = Set(" \t\r\n:-,".utf8)
        var out = Data(capacity: u.count / 2)
        var high: UInt8?
        var i = 0
        while i < u.count {
            let c = u[i]
            i += 1
            if high == nil {
                if between.contains(c) { continue }
                if c == 0x5C || c == 0x30, i < u.count, u[i] == 0x78 || (u[i] == 0x58 && c == 0x30) { i += 1; continue }     // \x 0x 0X
            }
            let digit: UInt8
            switch c {
            case 0x30...0x39: digit = c - 0x30
            case 0x41...0x46: digit = c - 0x37
            case 0x61...0x66: digit = c - 0x57
            default: throw ConversionError(String(format: L("El carácter %d no es una cifra hexadecimal"), i))
            }
            if let h = high { out.append(h << 4 | digit); high = nil } else { high = digit }
        }
        guard high == nil else { throw ConversionError(L("Falta una cifra: cada byte son dos")) }
        return out
    }
}

// MARK: - HTML entities

enum HTMLText {
    /// `& < > " '` as entities, which is what a text needs to be written in HTML or in one of its attributes; `all`:
    /// what is not ASCII too, by its number.
    static func encode(_ text: String, all: Bool) -> String {
        var out = String.UnicodeScalarView()
        for u in text.unicodeScalars {
            switch u {
            case "&": out.append(contentsOf: "&amp;".unicodeScalars)
            case "<": out.append(contentsOf: "&lt;".unicodeScalars)
            case ">": out.append(contentsOf: "&gt;".unicodeScalars)
            case "\"": out.append(contentsOf: "&quot;".unicodeScalars)
            case "'": out.append(contentsOf: "&#39;".unicodeScalars)
            default: if all, !u.isASCII { out.append(contentsOf: "&#\(u.value);".unicodeScalars) } else { out.append(u) }
            }
        }
        return String(out)
    }

    /// The names of HTML 4 and `&apos;`, and any number. What is not one of them, or has no `;`, stays as it is.
    static func decode(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        var rest = text.unicodeScalars[...]
        while let and = rest.firstIndex(of: "&") {
            out.append(contentsOf: rest[..<and])
            let after = rest[rest.index(after: and)...]
            if let end = after.prefix(12).firstIndex(of: ";"), let s = character(String(after[..<end])) {
                out.append(s)
                rest = after[after.index(after: end)...]
            } else {
                out.append("&")
                rest = after
            }
        }
        out.append(contentsOf: rest)
        return String(out)
    }

    private static func character(_ name: String) -> Unicode.Scalar? {
        guard name.first == "#" else { return named[name] }
        let hex = name.dropFirst().first.map { $0 == "x" || $0 == "X" } ?? false
        let digits = name.dropFirst(hex ? 2 : 1)
        guard digits.first?.isHexDigit == true, let n = UInt32(digits, radix: hex ? 16 : 10), n > 0 else { return nil }
        // 128 to 159 are controls nobody means: browsers read them as Windows wrote them (&#150; is a dash).
        if (0x80...0x9F).contains(n) { return String(bytes: [UInt8(n)], encoding: .windowsCP1252)?.unicodeScalars.first }
        return Unicode.Scalar(n)
    }

    private static let named: [String: Unicode.Scalar] = {
        var t: [String: Unicode.Scalar] = [:]
        for (i, name) in latin.split(whereSeparator: \.isWhitespace).enumerated() { t[String(name)] = Unicode.Scalar(UInt32(160 + i)) }
        for pair in others.split(whereSeparator: \.isWhitespace) {
            let p = pair.split(separator: "=")
            t[String(p[0])] = UInt32(p[1]).flatMap(Unicode.Scalar.init)
        }
        return t
    }()

    /// Those of 160 to 255, in order.
    private static let latin = """
        nbsp iexcl cent pound curren yen brvbar sect uml copy ordf laquo not shy reg macr deg plusmn sup2 sup3 acute
        micro para middot cedil sup1 ordm raquo frac14 frac12 frac34 iquest Agrave Aacute Acirc Atilde Auml Aring AElig
        Ccedil Egrave Eacute Ecirc Euml Igrave Iacute Icirc Iuml ETH Ntilde Ograve Oacute Ocirc Otilde Ouml times Oslash
        Ugrave Uacute Ucirc Uuml Yacute THORN szlig agrave aacute acirc atilde auml aring aelig ccedil egrave eacute
        ecirc euml igrave iacute icirc iuml eth ntilde ograve oacute ocirc otilde ouml divide oslash ugrave uacute ucirc
        uuml yacute thorn yuml
        """
    private static let others = """
        quot=34 amp=38 apos=39 lt=60 gt=62 OElig=338 oelig=339 Scaron=352 scaron=353 Yuml=376 fnof=402 circ=710
        tilde=732 Alpha=913 Beta=914 Gamma=915 Delta=916 Epsilon=917 Zeta=918 Eta=919 Theta=920 Iota=921 Kappa=922
        Lambda=923 Mu=924 Nu=925 Xi=926 Omicron=927 Pi=928 Rho=929 Sigma=931 Tau=932 Upsilon=933 Phi=934 Chi=935 Psi=936
        Omega=937 alpha=945 beta=946 gamma=947 delta=948 epsilon=949 zeta=950 eta=951 theta=952 iota=953 kappa=954
        lambda=955 mu=956 nu=957 xi=958 omicron=959 pi=960 rho=961 sigmaf=962 sigma=963 tau=964 upsilon=965 phi=966
        chi=967 psi=968 omega=969 thetasym=977 upsih=978 piv=982 ensp=8194 emsp=8195 thinsp=8201 zwnj=8204 zwj=8205
        lrm=8206 rlm=8207 ndash=8211 mdash=8212 lsquo=8216 rsquo=8217 sbquo=8218 ldquo=8220 rdquo=8221 bdquo=8222
        dagger=8224 Dagger=8225 bull=8226 hellip=8230 permil=8240 prime=8242 Prime=8243 lsaquo=8249 rsaquo=8250
        oline=8254 frasl=8260 euro=8364 image=8465 weierp=8472 real=8476 trade=8482 alefsym=8501 larr=8592 uarr=8593
        rarr=8594 darr=8595 harr=8596 crarr=8629 lArr=8656 uArr=8657 rArr=8658 dArr=8659 hArr=8660 forall=8704 part=8706
        exist=8707 empty=8709 nabla=8711 isin=8712 notin=8713 ni=8715 prod=8719 sum=8721 minus=8722 lowast=8727
        radic=8730 prop=8733 infin=8734 ang=8736 and=8743 or=8744 cap=8745 cup=8746 int=8747 there4=8756 sim=8764
        cong=8773 asymp=8776 ne=8800 equiv=8801 le=8804 ge=8805 sub=8834 sup=8835 nsub=8836 sube=8838 supe=8839
        oplus=8853 otimes=8855 perp=8869 sdot=8901 lceil=8968 rceil=8969 lfloor=8970 rfloor=8971 lang=9001 rang=9002
        loz=9674 spades=9824 clubs=9827 hearts=9829 diams=9830
        """
}

// MARK: - What a value holds

/// What a value of a response looks like it holds, encoded: offered to be opened decoded in the Utilities window.
struct EncodedValue: Equatable, Sendable {
    enum Kind: String, Sendable { case jwt, json, base64, url }
    var kind: Kind
    /// What the Utilities window gets: the token alone for a JWT, the value for the others.
    var text: String

    /// Every way to read `value`, the most exact first. A percent-encoded value (cookies hold them) is read inside too.
    static func detect(_ value: String) -> [EncodedValue] {
        var out = plain(value)
        if value.utf8.contains(0x25), let decoded = try? URLText.decode(value, plusIsSpace: false), decoded != value {
            out += plain(decoded).filter { d in !out.contains { $0.kind == d.kind } }
            out.append(EncodedValue(kind: .url, text: value))
        }
        return out
    }

    private static func plain(_ value: String) -> [EncodedValue] {
        let v = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard v.utf8.count >= 2 else { return [] }
        if let token = JWT.find(v) { return [EncodedValue(kind: .jwt, text: token)] }
        if JSONText.isContainer(v) { return [EncodedValue(kind: .json, text: v)] }
        // JSON encoded twice: a string whose text is a string that holds JSON.
        if v.hasPrefix("\""), v.hasSuffix("\""), let inner = try? JSONText.unescape(v), JSONText.isContainer(inner) {
            return [EncodedValue(kind: .json, text: v)]
        }
        if isBase64(v) { return [EncodedValue(kind: .base64, text: v)] }
        return []
    }

    /// Letters and digits alone are Base64 by accident (a word, an identifier), so what they decode to has to be a text
    /// or a file of a known kind; padding (`=`) is a sign by itself.
    private static func isBase64(_ v: String) -> Bool {
        let padded = v.hasSuffix("=")
        guard v.utf8.count >= (padded ? 8 : 16) || v.hasPrefix("data:"), let d = try? Base64Text.decode(v), !d.isEmpty else { return false }
        if ByteText.text(d) != nil || ByteText.format(d) != nil { return true }
        return padded && v.utf8.count % 4 == 0 && d.count >= 8
    }

    /// The value at `index` of a text that is not JSON (a header, a cookie, a line of the timeline): what stands
    /// between spaces, quotes, brackets, `;`, `,`, `?` and `&`, without the name before its `=`.
    static func run(in text: NSString, at index: Int) -> String? {
        guard index >= 0, index < text.length else { return nil }
        func stops(_ i: Int) -> Bool {
            switch text.character(at: i) {
            case 9, 10, 13, 32, 34, 38, 39, 40, 41, 44, 59, 60, 62, 63, 91, 93, 123, 125: true     // " & ' ( ) , ; < > ? [ ] { }
            default: false
            }
        }
        guard !stops(index) else { return nil }
        // Read to its ends, up to a size no value has: past it, it is a text, not a value.
        let most = 8_000_000
        var from = index, to = index + 1
        while from > 0, !stops(from - 1) { from -= 1; if index - from > most { return nil } }
        while to < text.length, !stops(to) { to += 1; if to - index > most { return nil } }
        let run = text.substring(with: NSRange(location: from, length: to - from))
        // `name=value`; the `=` of a Base64 padding has nothing after it.
        guard let equals = run.firstIndex(of: "="), let value = run[equals...].firstIndex(where: { $0 != "=" }) else { return run }
        return String(run[value...])
    }

    /// What to offer at `index` of a text: what is selected there; else the whole text when it is one value (`whole`: a
    /// header, a cookie) and holds something; else the run under the pointer. A `%` somewhere in a header is of the
    /// parameter it is in, not of the whole.
    static func offers(in text: NSString, at index: Int, selected: String? = nil, whole: Bool = false) -> [EncodedValue] {
        if let selected, !selected.isEmpty { return detect(selected) }
        if whole {
            let all = detect(text as String)
            if all.contains(where: { $0.kind != .url }) { return all }
        }
        return run(in: text, at: index).map(detect) ?? []
    }
}
