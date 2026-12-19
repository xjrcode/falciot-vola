import Foundation
import CryptoKit

struct RenderError: Error, LocalizedError {
    var message: String
    var errorDescription: String? { message }
}

/// Answers `{% response ... %}` tags: the stored response of another request.
protocol ResponseProvider: AnyObject, Sendable {
    func storedResponse(for requestID: String) async -> StoredResponse?
    /// `origin`: who started the send that needs this response; the linked send gets the same rules (`AppModel.fileGate`).
    func sendForChaining(requestID: String, origin: SendOrigin) async throws -> StoredResponse
}

/// What `{% request %}` and `{% cookie %}` can read about the request being rendered (set by `RequestBuilder`).
struct RequestTagContext {
    var name: String
    /// Closest first: parent folders, then the collection (the order `request 'folder'` uses).
    var parents: [String]
    var parameters: [KV]
    var headers: [KV]
    var cookies: [Cookie]
    /// The request URL, rendered, with the enabled query parameters (`request 'url'`).
    var url: (Renderer) async throws -> String
}

/// Templating (Nunjucks-style syntax):
///  - `{{ _.name }}`, `{{ name }}`, `{{ _.a.b[0] }}`, `{{ _['a-b'] }}`
///  - built-in tags:
///    `{% faker 'randomEmail' %}`, `{% uuid 'v4' %}`, `{% now 'iso-8601'|'millis'|'unix'|'custom', 'date-fns format' %}`,
///    `{% base64 'encode'|'decode', 'normal'|'url'|'hex', 'text' %}`, `{% hash 'md5'|'sha1'|'sha256'|'sha512', 'hex'|'base64', 'text' %}`,
///    `{% file '/path' %}`, `{% os 'arch'|'cpus'|'freemem'|'hostname'|'platform'|'release'|'userInfo', '$.filter' %}`,
///    `{% jsonpath 'json', 'b64::…::46b' %}`, `{% cookie 'url', 'name' %}`,
///    `{% request 'name'|'folder'|'url'|'parameter'|'header'|'cookie', 'name', index %}`,
///    `{% response 'body'|'header'|'raw'|'url', 'req_id', 'b64::…::46b', 'never'|'no-history'|'when-expired'|'always', maxAge %}`
///  - plugin tags found in the person's data: `{% DateTimeAdd y, m, d, h, min, s, 'moment format' %}`, `{% timestamp %}`.
/// Not implemented: `prompt` (needs a dialog while sending) and `request 'oauth2…'` (token lives in the OAuth client).
final class Renderer {
    let context: JSONValue
    weak var provider: ResponseProvider?
    /// false = preview mode: `{% response %}` never sends the linked request (its trigger is ignored);
    /// it uses the stored response if there is one, or fails with an explanatory error. Random tags (`faker`, `uuid`)
    /// use a seed taken from the tag text, so a live preview shows a stable sample instead of changing on every keystroke.
    var allowsSideEffects = true
    /// Request data for `{% request %}` / `{% cookie %}` (nil: those tags fail with an explanation).
    var request: RequestTagContext?
    /// Asked before `{% file %}` reads a file; throws to refuse (see `RequestBuilder.fileGate`).
    var fileGate: ((String) throws -> Void)?
    /// Who started the send being rendered: a linked request sent by `{% response %}` is sent as started by them too.
    var origin: SendOrigin = .user
    private var depth = 0
    private var tagOccurrences: [String: Int] = [:]

    /// Tag names `renderTag` understands (anything else fails when sending).
    static let supportedTags: Set<String> = ["uuid", "now", "DateTimeAdd", "dateTimeAdd", "timestamp", "base64", "hash", "response",
                                             "faker", "file", "os", "jsonpath", "cookie", "request"]

    init(context: JSONValue, provider: ResponseProvider?) {
        self.context = context
        self.provider = provider
    }

    /// Layers merged in order (later layers override earlier ones, nested objects merged).
    static func merge(_ layers: [JSONValue]) -> JSONValue {
        var out = JSONValue.object([])
        for l in layers { out = deepMerge(out, l) }
        return out
    }
    static func deepMerge(_ a: JSONValue, _ b: JSONValue) -> JSONValue {
        guard case .object(let ao) = a, case .object(let bo) = b else { return b }
        guard !bo.isEmpty else { return a }
        var res = ao
        // Preserve the original order and first-key semantics. Tiny overlays are cheaper to scan.
        if bo.count >= 16 {
            var positions: [String: Int] = [:]
            positions.reserveCapacity(ao.count + bo.count)
            for i in ao.indices where positions[ao[i].key] == nil { positions[ao[i].key] = i }
            for kv in bo {
                if let i = positions[kv.key] {
                    res[i].value = deepMerge(res[i].value, kv.value)
                } else {
                    positions[kv.key] = res.count
                    res.append(kv)
                }
            }
            return .object(res)
        }
        for kv in bo {
            if let i = res.firstIndex(where: { $0.key == kv.key }) {
                res[i].value = deepMerge(res[i].value, kv.value)
            } else { res.append(kv) }
        }
        return .object(res)
    }

    func render(_ text: String) async throws -> String {
        guard text.contains("{{") || text.contains("{%") else { return text }
        depth += 1
        defer { depth -= 1 }
        if depth > 8 { throw RenderError(message: String(format: L("Variables que se referencian a sí mismas (bucle) en: %@"), String(text.prefix(60)))) }
        var out = ""
        var rest = Substring(text)
        while let open = rest.range(of: "{") {
            out += rest[rest.startIndex..<open.lowerBound]
            let after = rest[open.upperBound...]
            if after.hasPrefix("{") {
                guard let close = after.range(of: "}}") else { out += rest[open.lowerBound...]; rest = ""; break }
                let expr = String(after[after.index(after.startIndex, offsetBy: 1)..<close.lowerBound]).trimmingCharacters(in: .whitespaces)
                out += try await renderVariable(expr)
                rest = after[close.upperBound...]
            } else if after.hasPrefix("%") {
                guard let close = after.range(of: "%}") else { out += rest[open.lowerBound...]; rest = ""; break }
                let tag = String(after[after.index(after.startIndex, offsetBy: 1)..<close.lowerBound]).trimmingCharacters(in: .whitespaces)
                out += try await renderTag(tag)
                rest = after[close.upperBound...]
            } else {
                out += "{"
                rest = after
            }
        }
        out += rest
        return out
    }

    // MARK: variables

    private func renderVariable(_ exprIn: String) async throws -> String {
        // Filters ("| default('x')") are supported only for `default`.
        var expr = exprIn
        var fallback: String?
        if let pipe = expr.firstIndex(of: "|") {
            let filter = expr[expr.index(after: pipe)...].trimmingCharacters(in: .whitespaces)
            expr = expr[..<pipe].trimmingCharacters(in: .whitespaces)
            if filter.hasPrefix("default") {
                fallback = Renderer.parseArgs(String(filter.dropFirst(7)).trimmingCharacters(in: CharacterSet(charactersIn: "() "))).first ?? ""
            }
        }
        if let lit = Renderer.literal(expr) { return lit }
        guard let v = lookup(expr) else {
            if let f = fallback { return f }
            throw RenderError(message: String(format: L("Variable de entorno no definida: %@"), expr))
        }
        switch v {
        case .string(let s) where EncryptedValue.isLocked(s):
            // Sealed with a key this Mac does not have: it reads as missing, and is never sent as ciphertext.
            if let f = fallback { return f }
            throw RenderError(message: String(format: L("La variable «%@» está cifrada con otra clave y no se puede enviar. Pon la clave correcta en Configuración › General."), expr))
        case .string(let s): return try await render(s)
        case .object, .array: return Renderer.compactJSON(v)
        case .null: return ""
        default: return v.string ?? ""
        }
    }

    static func literal(_ e: String) -> String? {
        if (e.hasPrefix("'") && e.hasSuffix("'") || e.hasPrefix("\"") && e.hasSuffix("\"")) && e.count >= 2 {
            return String(e.dropFirst().dropLast())
        }
        if Double(e) != nil { return e }
        return nil
    }

    func lookup(_ path: String) -> JSONValue? { Renderer.lookup(path, in: context) }

    static func lookup(_ path: String, in context: JSONValue) -> JSONValue? {
        var parts = Renderer.splitPath(path)
        if parts.first == "_" { parts.removeFirst() }
        if parts.isEmpty { return context }
        var cur: JSONValue = context
        for p in parts {
            switch cur {
            case .object: guard let n = cur[p] else { return nil }; cur = n
            case .array(let a): guard let i = Int(p), i >= 0, i < a.count else { return nil }; cur = a[i]
            default: return nil
            }
        }
        return cur
    }

    static func splitPath(_ s: String) -> [String] {
        var parts: [String] = []
        var cur = ""
        var i = s.startIndex
        while i < s.endIndex {
            let c = s[i]
            if c == "." { if !cur.isEmpty { parts.append(cur) }; cur = ""; i = s.index(after: i); continue }
            if c == "[" {
                if !cur.isEmpty { parts.append(cur) }; cur = ""
                guard let close = s[i...].firstIndex(of: "]") else { break }
                var inner = s[s.index(after: i)..<close].trimmingCharacters(in: .whitespaces)
                if (inner.hasPrefix("'") || inner.hasPrefix("\"")) && inner.count >= 2 { inner = String(inner.dropFirst().dropLast()) }
                parts.append(inner)
                i = s.index(after: close); continue
            }
            cur.append(c); i = s.index(after: i)
        }
        if !cur.isEmpty { parts.append(cur) }
        return parts
    }

    static func compactJSON(_ v: JSONValue) -> String {
        if let d = try? JSONSerialization.data(withJSONObject: v.foundation, options: [.fragmentsAllowed, .withoutEscapingSlashes]) {
            return String(decoding: d, as: UTF8.self)
        }
        return v.prettyJSON()
    }

    // MARK: tags

    /// moment.js-style format (YYYY MM DD HH mm ss SSS Z); empty = ISO 8601.
    static func momentFormat(_ date: Date, _ fmt: String) -> String {
        if fmt.trimmingCharacters(in: .whitespaces).isEmpty {
            let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return f.string(from: date)
        }
        let map: [(String, String)] = [("YYYY", "yyyy"), ("YY", "yy"), ("DD", "dd"), ("D", "d"), ("SSS", "SSS"), ("A", "a"), ("ZZ", "xx"), ("Z", "xxx")]
        var out = ""
        var i = fmt.startIndex
        outer: while i < fmt.endIndex {
            if fmt[i] == "[" , let close = fmt[i...].firstIndex(of: "]") {   // literal text in moment
                out += "'" + fmt[fmt.index(after: i)..<close] + "'"; i = fmt.index(after: close); continue
            }
            for (m, u) in map where fmt[i...].hasPrefix(m) {
                out += u; i = fmt.index(i, offsetBy: m.count); continue outer
            }
            let c = fmt[i]
            if c.isLetter && !"MHhmsa".contains(c) { out += "'\(c)'" } else { out.append(c) }
            i = fmt.index(after: i)
        }
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = out
        return f.string(from: date)
    }

    /// `{% now 'custom', fmt %}`: Unicode date tokens (yyyy-MM-dd HH:mm:ss, `do`, `t`, `T`).
    /// A format with moment-style tokens (`YYYY`, `DD`), found in older files, keeps working through
    /// `momentFormat` (date-fns would reject them).
    static func customDateFormat(_ date: Date, _ fmt: String) -> String {
        if fmt.contains("YY") || fmt.contains("DD") { return momentFormat(date, fmt) }
        if fmt.trimmingCharacters(in: .whitespaces).isEmpty { return momentFormat(date, "") }
        var out = ""
        let chars = Array(fmt)
        var i = 0
        func quoted(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "''") + "'" }
        while i < chars.count {
            let c = chars[i]
            if c == "'" {     // literal text, as in date-fns and ICU
                var j = i + 1
                while j < chars.count && chars[j] != "'" { j += 1 }
                out += String(chars[i...min(j, chars.count - 1)])
                i = j + 1
                continue
            }
            var j = i
            while j < chars.count && chars[j] == c { j += 1 }
            let run = j - i
            if c == "d" && j < chars.count && chars[j] == "o" {          // "do": ordinal day of month
                let day = Calendar.current.component(.day, from: date)
                let suffix = (11...13).contains(day % 100) ? "th" : (["th", "st", "nd", "rd"] + Array(repeating: "th", count: 6))[day % 10]
                out += quoted("\(day)\(suffix)"); i = j + 1; continue
            }
            switch c {
            case "t": out += quoted(String(Int64(date.timeIntervalSince1970)))
            case "T": out += quoted(String(Int64(date.timeIntervalSince1970 * 1000)))
            default: out += String(repeating: String(c), count: run)
            }
            i = j
        }
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = out
        return f.string(from: date)
    }

    static func parseArgs(_ s: String) -> [String] {
        var args: [String] = []
        var cur = ""
        var quote: Character?
        var hadQuote = false
        for c in s {
            if let q = quote {
                if c == q { quote = nil } else { cur.append(c) }
            } else if c == "'" || c == "\"" {
                quote = c; hadQuote = true
            } else if c == "," {
                args.append(hadQuote ? cur : cur.trimmingCharacters(in: .whitespaces)); cur = ""; hadQuote = false
            } else if c == " " && !hadQuote && cur.isEmpty {
                continue
            } else if !hadQuote || c != " " {
                cur.append(c)
            }
        }
        if !cur.isEmpty || hadQuote { args.append(hadQuote ? cur : cur.trimmingCharacters(in: .whitespaces)) }
        return args
    }

    /// Random source for one tag: system randomness when sending, a seed from the tag text (and its occurrence) in previews.
    private func random(for tag: String) -> TemplateRandom {
        if allowsSideEffects { return TemplateRandom() }
        let n = tagOccurrences[tag, default: 0]
        tagOccurrences[tag] = n + 1
        return TemplateRandom(seed: TemplateRandom.seed(for: "\(tag)#\(n)"))
    }

    /// Some arguments are stored as `b64::<base64>::46b`.
    static func decodeEncoding(_ s: String) -> String {
        guard s.hasPrefix("b64::"), s.hasSuffix("::46b"), s.count > 9 else { return s }
        let inner = String(s.dropFirst(5).dropLast(5))
        guard let d = Data(base64Encoded: inner) else { return s }
        return String(decoding: d, as: UTF8.self)
    }

    private func renderTag(_ tag: String) async throws -> String {
        let name = String(tag.prefix { !$0.isWhitespace })
        var args = Renderer.parseArgs(String(tag.dropFirst(name.count)))
        // Arguments may themselves be variables (`_.token`).
        for i in args.indices where args[i].hasPrefix("_.") {
            if let v = lookup(args[i]) { args[i] = v.string ?? Renderer.compactJSON(v) }
        }
        func arg(_ i: Int, _ fallback: String = "") -> String { args.count > i ? args[i] : fallback }
        switch name {
        case "uuid":
            return random(for: tag).uuid()
        case "faker":
            let fn = arg(0, "guid")
            guard let v = Faker.generate(fn, random(for: tag)) else {
                throw RenderError(message: String(format: L("faker: función desconocida «%@»"), fn))
            }
            return v
        case "now":
            let fmt = arg(0, "iso-8601").lowercased()
            let now = Date()
            switch fmt {
            case "millis", "ms": return String(Int64(now.timeIntervalSince1970 * 1000))
            case "unix", "seconds", "s": return String(Int64((now.timeIntervalSince1970).rounded()))
            case "custom": return Renderer.customDateFormat(now, arg(1))
            case "iso-8601":
                let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                return f.string(from: now)
            default:
                throw RenderError(message: String(format: L("now: formato no válido «%@»"), fmt))
            }
        case "DateTimeAdd", "dateTimeAdd":
            // Plugin tag: years, months, days, hours, minutes, seconds, moment-style format.
            var comps = DateComponents()
            let nums = (0..<6).map { i in args.count > i ? Int(args[i].trimmingCharacters(in: .whitespaces)) ?? 0 : 0 }
            comps.year = nums[0]; comps.month = nums[1]; comps.day = nums[2]; comps.hour = nums[3]; comps.minute = nums[4]; comps.second = nums[5]
            let date = Calendar.current.date(byAdding: comps, to: Date()) ?? Date()
            return Renderer.momentFormat(date, arg(6))
        case "timestamp":
            return String(Int64(Date().timeIntervalSince1970 * 1000))
        case "base64":
            let action = arg(0, "encode")
            let kind = arg(1, "normal")
            let text = try await render(arg(2))
            if action == "decode" {
                var s = text
                if kind == "url" { s = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/") }
                while s.count % 4 != 0 { s += "=" }
                guard let d = Data(base64Encoded: s) else { throw RenderError(message: L("base64: texto no válido")) }
                return kind == "hex" ? d.map { String(format: "%02x", $0) }.joined() : String(decoding: d, as: UTF8.self)
            }
            if kind == "hex" {
                // Hex text → bytes → base64 (the "Hex" kind).
                var bytes: [UInt8] = []
                var it = Array(text)
                if it.count % 2 == 1 { it.append("0") }
                for i in stride(from: 0, to: it.count, by: 2) {
                    guard let b = UInt8(String(it[i...i + 1]), radix: 16) else { throw RenderError(message: L("base64: texto no válido")) }
                    bytes.append(b)
                }
                return Data(bytes).base64EncodedString()
            }
            var e = Data(text.utf8).base64EncodedString()
            if kind == "url" { e = e.replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }
            return e
        case "hash":
            let algo = arg(0, "md5").lowercased()
            let enc = arg(1, "hex")
            let data = Data(try await render(arg(2)).utf8)
            let digest: Data
            switch algo {     // md5 by name, sha1/sha512 by name, anything else SHA-256
            case "md5": digest = Data(Insecure.MD5.hash(data: data))
            case "sha1": digest = Data(Insecure.SHA1.hash(data: data))
            case "sha512": digest = Data(SHA512.hash(data: data))
            default: digest = Data(SHA256.hash(data: data))
            }
            return enc == "base64" ? digest.base64EncodedString() : digest.map { String(format: "%02x", $0) }.joined()
        case "file":
            let path = try await render(arg(0))
            guard !path.isEmpty else { throw RenderError(message: L("file: no se ha elegido ningún archivo")) }
            let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            try fileGate?(url.standardizedFileURL.path)
            guard let d = try? Data(contentsOf: url) else {
                throw RenderError(message: String(format: L("file: no se puede leer %@"), url.path))
            }
            return String(decoding: d, as: UTF8.self)
        case "os":
            return try OSInfo.value(arg(0, "arch"), filter: Renderer.decodeEncoding(arg(1)))
        case "jsonpath":
            let text = try await render(arg(0))
            let filter = Renderer.decodeEncoding(arg(1))
            guard let json = try? OrderedJSON.parse(text) else { throw RenderError(message: L("jsonpath: el texto no es JSON")) }
            guard let first = JSONPath.query(json, filter).first else {
                throw RenderError(message: String(format: L("JSONPath %@ no encontró nada"), filter))
            }
            if case .string(let s) = first { return s }
            return Renderer.compactJSON(first)
        case "cookie":
            guard let rq = request else { throw RenderError(message: L("cookie: solo disponible al enviar una petición")) }
            let urlText = try await render(arg(0))
            let cookieName = arg(1)
            let jar = urlText.isEmpty ? rq.cookies : URL(string: urlText).map { CookieMatcher.matching(rq.cookies, url: $0) } ?? []
            guard let c = jar.first(where: { $0.key == cookieName }) else {
                throw RenderError(message: String(format: L("cookie: no hay ninguna cookie «%@»"), cookieName))
            }
            return c.value
        case "request":
            return try await renderRequestTag(args)
        case "response":
            return try await renderResponseTag(args)
        default:
            throw RenderError(message: String(format: L("Etiqueta no disponible en esta versión: {%% %@ %%}"), name))
        }
    }

    /// `{% request 'attribute', 'name', folderIndex %}` (OAuth 2 attributes excepted).
    private func renderRequestTag(_ args: [String]) async throws -> String {
        guard let rq = request else { throw RenderError(message: L("request: solo disponible al enviar una petición")) }
        let attribute = args.first ?? "name"
        let key = args.count > 1 ? args[1] : ""
        switch attribute {
        case "name":
            return rq.name
        case "folder":
            let i = args.count > 2 ? Int(args[2].trimmingCharacters(in: .whitespaces)) ?? 0 : 0
            guard i >= 0, i < rq.parents.count else {
                throw RenderError(message: String(format: L("request: no hay carpeta con el índice %d"), i))
            }
            return rq.parents[i]
        case "url":
            return try await rq.url(self)
        case "parameter", "header":
            guard !key.isEmpty else { throw RenderError(message: L("request: falta el nombre")) }
            for kv in (attribute == "header" ? rq.headers : rq.parameters) {
                if try await render(kv.name).lowercased() == key.lowercased() { return try await render(kv.value) }
            }
            throw RenderError(message: String(format: L("request: no hay ningún elemento «%@»"), key))
        case "cookie":
            guard !key.isEmpty else { throw RenderError(message: L("request: falta el nombre")) }
            let u = URL(string: try await rq.url(self))
            let jar = u.map { CookieMatcher.matching(rq.cookies, url: $0) } ?? rq.cookies
            guard let c = jar.first(where: { $0.key == key }) else {
                throw RenderError(message: String(format: L("cookie: no hay ninguna cookie «%@»"), key))
            }
            return c.value
        default:
            throw RenderError(message: String(format: L("request: «%@» no está disponible en esta versión"), attribute))
        }
    }

    private func renderResponseTag(_ args: [String]) async throws -> String {
        guard args.count >= 2 else { throw RenderError(message: L("response: faltan argumentos")) }
        let field = args[0]
        let reqID = args[1]
        var filter = args.count > 2 ? args[2] : ""
        let trigger = args.count > 3 ? args[3] : "never"
        let maxAge = args.count > 4 ? Double(args[4]) ?? 0 : 0
        if filter.hasPrefix("b64::") {
            let parts = filter.components(separatedBy: "::")
            if parts.count >= 2, let d = Data(base64Encoded: parts[1]) { filter = String(decoding: d, as: UTF8.self) }
        }
        guard let provider = provider else { throw RenderError(message: L("response: sin historial disponible")) }
        var resp = await provider.storedResponse(for: reqID)
        var mustSend = false
        switch trigger {
        case "always": mustSend = true
        case "no-history": mustSend = resp == nil
        case "when-expired":
            if let r = resp { mustSend = maxAge > 0 && Date().timeIntervalSince(r.date) > maxAge } else { mustSend = true }
        default: mustSend = false
        }
        if mustSend && allowsSideEffects { resp = try await provider.sendForChaining(requestID: reqID, origin: origin) }
        guard let r = resp else {
            if mustSend { throw RenderError(message: L("response: la petición enlazada se enviará al enviar esta")) }
            throw RenderError(message: L("response: la petición enlazada aún no tiene respuesta. Envíala primero."))
        }
        switch field {
        case "header":
            guard let h = r.headers.first(where: { $0.name.lowercased() == filter.lowercased() }) else {
                throw RenderError(message: String(format: L("response: no hay cabecera %@"), filter))
            }
            return h.value
        case "url": return r.url
        case "raw": return r.bodyText
        default:
            if filter.isEmpty { return r.bodyText }
            if filter.hasPrefix("$") {
                guard let json = try? OrderedJSON.parse(r.bodyText) else { throw RenderError(message: L("response: el cuerpo no es JSON")) }
                let found = JSONPath.query(json, filter)
                guard let first = found.first else { throw RenderError(message: String(format: L("response: %@ no encontró nada"), filter)) }
                if case .string(let s) = first { return s }
                return Renderer.compactJSON(first)
            }
            // Anything else is a jq program (`.data.token`, `.items[] | select(.active) | .id`), printed raw.
            switch await ResponseFilter.jq(filter, input: Data(r.bodyText.utf8), raw: true) {
            case .text(let s):
                guard !s.isEmpty, s != "null" else { throw RenderError(message: String(format: L("response: %@ no encontró nada"), filter)) }
                return s
            case .error(let e):
                throw RenderError(message: "response: " + e)
            }
        }
    }
}

/// Small JSONPath subset: $, .key, ['key'], [n], [*], .*, ..key
enum JSONPath {
    static func query(_ root: JSONValue, _ path: String) -> [JSONValue] {
        var p = path
        if p.hasPrefix("$") { p.removeFirst() }
        var current: [JSONValue] = [root]
        var i = p.startIndex
        while i < p.endIndex {
            if p[i...].hasPrefix("..") {
                i = p.index(i, offsetBy: 2)
                let key = String(p[i...].prefix { $0 != "." && $0 != "[" })
                guard !key.isEmpty else { return [] }
                i = p.index(i, offsetBy: key.count)
                current = current.flatMap { descend($0, key) }
            } else if p[i] == "." {
                i = p.index(after: i)
                let key = String(p[i...].prefix { $0 != "." && $0 != "[" })
                guard !key.isEmpty else { return [] }
                i = p.index(i, offsetBy: key.count)
                current = current.flatMap { child($0, key) }
            } else if p[i] == "[" {
                i = p.index(after: i)
                func skipSpaces() { while i < p.endIndex && p[i].isWhitespace { i = p.index(after: i) } }
                skipSpaces()
                guard i < p.endIndex else { return [] }
                if p[i] == "'" || p[i] == "\"" {
                    let quote = p[i]
                    i = p.index(after: i)
                    var key = ""
                    while i < p.endIndex, p[i] != quote {
                        if p[i] == "\\" {
                            i = p.index(after: i)
                            guard i < p.endIndex else { return [] }
                            if p[i] != quote && p[i] != "\\" { key.append("\\") }
                        }
                        key.append(p[i])
                        i = p.index(after: i)
                    }
                    guard i < p.endIndex else { return [] }
                    i = p.index(after: i)
                    skipSpaces()
                    guard i < p.endIndex, p[i] == "]" else { return [] }
                    current = current.compactMap { $0[key] }
                } else {
                    guard let end = p[i...].firstIndex(of: "]") else { return [] }
                    let key = p[i..<end].trimmingCharacters(in: .whitespaces)
                    guard !key.isEmpty else { return [] }
                    current = current.flatMap { child($0, key) }
                    i = end
                }
                i = p.index(after: i)
            } else { return [] }
        }
        return current
    }
    private static func child(_ v: JSONValue, _ key: String) -> [JSONValue] {
        switch v {
        case .object(let o):
            if key == "*" { return o.map { $0.value } }
            return v[key].map { [$0] } ?? []
        case .array(let a):
            if key == "*" { return a }
            if let n = Int(key) { let idx = n < 0 ? a.count + n : n; return (idx >= 0 && idx < a.count) ? [a[idx]] : [] }
            return []
        default: return []
        }
    }
    private static func descend(_ v: JSONValue, _ key: String) -> [JSONValue] {
        var out = child(v, key)
        switch v {
        case .object(let o): for kv in o { out += descend(kv.value, key) }
        case .array(let a): for x in a { out += descend(x, key) }
        default: break
        }
        return out
    }
}

/// A `{{ … }}` variable or `{% … %}` tag found in a template, with UTF-16 ranges (NSString/AppKit offsets).
/// Recognised exactly like `Renderer.render` does: the first `}}` / `%}` closes it, an unclosed one ends the scan.
struct TemplateToken: Equatable {
    enum Kind: Equatable { case variable, tag }
    enum Resolution: Equatable {
        case defined(String)       // value (raw, before any nested rendering)
        case undefined
        case tag(supported: Bool)
    }

    var kind: Kind
    var range: NSRange        // the whole token, delimiters included
    var nameRange: NSRange    // the part worth emphasising: variable path without `_.`, or the tag name
    var name: String          // e.g. "COMPANY_ID", "user.id", "response"
    var expression: String    // trimmed inner text, e.g. "_.COMPANY_ID | default('x')"

    static func scan(_ text: String) -> [TemplateToken] {
        let ns = text as NSString
        let len = ns.length
        var out: [TemplateToken] = []
        var i = 0
        while i < len - 1 {
            let open = ns.range(of: "{", options: .literal, range: NSRange(location: i, length: len - i))
            guard open.location != NSNotFound, open.location + 1 < len else { break }
            let second = ns.character(at: open.location + 1)
            guard second == 0x7B || second == 0x25 else { i = open.location + 1; continue }   // "{" or "%"
            let isTag = second == 0x25
            let innerStart = open.location + 2
            let close = ns.range(of: isTag ? "%}" : "}}", options: .literal, range: NSRange(location: innerStart, length: len - innerStart))
            guard close.location != NSNotFound else { break }   // the renderer keeps the rest as literal text
            let inner = ns.substring(with: NSRange(location: innerStart, length: close.location - innerStart))
            let leading = inner.prefix { $0.unicodeScalars.allSatisfy { CharacterSet.whitespaces.contains($0) } }.utf16.count
            let expr = inner.trimmingCharacters(in: .whitespaces)
            var name: String
            var nameOffset = leading
            if isTag {
                name = String(expr.prefix { !$0.isWhitespace })
            } else {
                name = expr.firstIndex(of: "|").map { expr[..<$0].trimmingCharacters(in: .whitespaces) } ?? expr
                if name.hasPrefix("_.") { name.removeFirst(2); nameOffset += 2 }
                else if name.hasPrefix("_[") { name.removeFirst(1); nameOffset += 1 }
            }
            let range = NSRange(location: open.location, length: NSMaxRange(close) - open.location)
            out.append(TemplateToken(kind: isTag ? .tag : .variable, range: range,
                                     nameRange: NSRange(location: innerStart + nameOffset, length: name.utf16.count),
                                     name: name, expression: expr))
            i = NSMaxRange(close)
        }
        return out
    }

    /// Whether the token can be rendered with `context` (same lookup and `default` filter rules as the renderer).
    func resolution(in context: JSONValue) -> Resolution {
        if kind == .tag { return .tag(supported: Renderer.supportedTags.contains(name)) }
        var expr = expression
        var hasDefault = false
        if let pipe = expr.firstIndex(of: "|") {
            hasDefault = expr[expr.index(after: pipe)...].trimmingCharacters(in: .whitespaces).hasPrefix("default")
            expr = expr[..<pipe].trimmingCharacters(in: .whitespaces)
        }
        if let lit = Renderer.literal(expr) { return .defined(lit) }
        guard let v = Renderer.lookup(expr, in: context) else { return hasDefault ? .defined("") : .undefined }
        switch v {
        case .object, .array: return .defined(Renderer.compactJSON(v))
        case .null: return .defined("")
        default: return .defined(v.string ?? "")
        }
    }
}

/// `{% os 'function', '$.filter' %}`: the same values Node's `os` module gives, read from the local system.
enum OSInfo {
    static func value(_ function: String, filter: String) throws -> String {
        let v: JSONValue
        switch function {
        case "arch":
            #if arch(arm64)
            v = .string("arm64")
            #else
            v = .string("x64")
            #endif
        case "platform": v = .string("darwin")
        case "release": v = .string(kernelRelease())
        case "hostname": v = .string(hostname())
        case "freemem": v = .int(freeMemory())
        case "cpus":
            let model = sysctlString("machdep.cpu.brand_string") ?? ""
            let speed = sysctlInt("hw.cpufrequency").map { $0 / 1_000_000 } ?? 0
            let one = JSONValue.object([KeyVal(key: "model", value: .string(model)), KeyVal(key: "speed", value: .int(speed))])
            v = .array(Array(repeating: one, count: ProcessInfo.processInfo.processorCount))
        case "userInfo":
            let pw = getpwuid(getuid())
            let name = pw.flatMap { $0.pointee.pw_name.map { String(cString: $0) } } ?? NSUserName()
            let shell = pw.flatMap { $0.pointee.pw_shell.map { String(cString: $0) } } ?? ""
            v = .object([KeyVal(key: "uid", value: .int(Int(getuid()))), KeyVal(key: "gid", value: .int(Int(getgid()))),
                         KeyVal(key: "username", value: .string(name)), KeyVal(key: "homedir", value: .string(NSHomeDirectory())),
                         KeyVal(key: "shell", value: .string(shell))])
        default:
            throw RenderError(message: String(format: L("os: función desconocida «%@»"), function))
        }
        var out = v
        if filter.hasPrefix("$") {
            guard let first = JSONPath.query(v, filter).first else {
                throw RenderError(message: String(format: L("JSONPath %@ no encontró nada"), filter))
            }
            out = first
        }
        if case .string(let s) = out { return s }
        return Renderer.compactJSON(out)
    }

    private static func kernelRelease() -> String {
        var u = utsname()
        guard uname(&u) == 0 else { return "" }
        return withUnsafeBytes(of: &u.release) { raw in String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self) }
    }
    /// `gethostname` (local, never a DNS lookup, unlike `ProcessInfo.hostName`).
    private static func hostname() -> String {
        var buf = [CChar](repeating: 0, count: 256)
        guard gethostname(&buf, buf.count) == 0 else { return "" }
        return String(decoding: buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
    private static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buf = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buf, &size, nil, 0) == 0 else { return nil }
        return String(decoding: buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
    private static func sysctlInt(_ name: String) -> Int? {
        var v: Int64 = 0
        var size = MemoryLayout<Int64>.size
        guard sysctlbyname(name, &v, &size, nil, 0) == 0 else { return nil }
        return Int(v)
    }
    /// Free pages × page size (what Node's `os.freemem()` reports on macOS).
    private static func freeMemory() -> Int {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &stats) { p in
            p.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
        }
        guard kr == KERN_SUCCESS else { return 0 }
        return Int(stats.free_count) * Int(getpagesize())
    }
}
