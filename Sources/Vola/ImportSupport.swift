import Foundation
import Yams

/// Limits every import applies before and while it reads a file: imported files are untrusted input.
enum ImportLimits {
    /// Larger files are refused before they are read.
    static let maxFileSize = 100 * 1024 * 1024
    /// Nesting of JSON arrays and objects (the parser is recursive).
    static let maxJSONDepth = 256
    /// Columns of indentation and indicators in front of a YAML line, and nesting of YAML flow collections.
    static let maxYAMLPrefix = 512
    static let maxYAMLFlowDepth = 128
    /// Nodes visited when a YAML document is turned into a value: aliases are not expanded beyond this.
    static let maxYAMLNodes = 2_000_000
    /// Requests one import creates at most (HAR entries, cURL commands).
    static let maxRequests = 5000

    static func tooLarge() -> RenderError {
        RenderError(message: String(format: L("El archivo es demasiado grande para importarlo (máximo %d MB)."), maxFileSize / 1024 / 1024))
    }

    static func tooDeep() -> RenderError {
        RenderError(message: L("El archivo está anidado a demasiada profundidad para importarlo."))
    }

    /// Throws when the JSON text nests deeper than `maxJSONDepth` (strings are skipped).
    static func checkJSONDepth(_ text: String) throws {
        var depth = 0, inString = false, escaped = false
        for b in text.utf8 {
            if inString {
                if escaped { escaped = false } else if b == UInt8(ascii: "\\") { escaped = true } else if b == UInt8(ascii: "\"") { inString = false }
                continue
            }
            switch b {
            case UInt8(ascii: "\""): inString = true
            case UInt8(ascii: "{"), UInt8(ascii: "["):
                depth += 1
                if depth > maxJSONDepth { throw tooDeep() }
            case UInt8(ascii: "}"), UInt8(ascii: "]"): depth = max(0, depth - 1)
            default: break
            }
        }
    }

    /// Throws when a YAML text could nest deeper than the composer should recurse: a block level needs at least one
    /// more column of indentation or one more `- ` / `? ` indicator, and flow collections are counted directly.
    static func checkYAMLDepth(_ text: String) throws {
        var flow = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            var prefix = 0
            for ch in line.utf8 {
                if ch == UInt8(ascii: " ") || ch == UInt8(ascii: "\t") || ch == UInt8(ascii: "-") || ch == UInt8(ascii: "?") { prefix += 1 } else { break }
            }
            if prefix > maxYAMLPrefix { throw tooDeep() }
            var quote: UInt8? = nil
            for ch in line.utf8 {
                if let q = quote { if ch == q { quote = nil }; continue }
                switch ch {
                case UInt8(ascii: "\""), UInt8(ascii: "'"): quote = ch
                case UInt8(ascii: "#"): break
                case UInt8(ascii: "["), UInt8(ascii: "{"):
                    flow += 1
                    if flow > maxYAMLFlowDepth { throw tooDeep() }
                case UInt8(ascii: "]"), UInt8(ascii: "}"): flow = max(0, flow - 1)
                default: continue
                }
            }
        }
    }

    /// A YAML document as a JSON value. Aliases (`*a`) are followed, but the walk stops after `maxYAMLNodes` nodes,
    /// so an alias bomb cannot grow without end; merge keys (`<<`) are applied.
    static func yamlValue(_ text: String) throws -> JSONValue {
        try checkYAMLDepth(text)
        guard let node = try Yams.compose(yaml: text) else { return .null }
        var budget = maxYAMLNodes
        func convert(_ n: Node, _ depth: Int) throws -> JSONValue {
            budget -= 1
            if budget < 0 { throw RenderError(message: L("El YAML se expande a demasiados valores (alias repetidos) para importarlo.")) }
            if depth > maxJSONDepth { throw tooDeep() }
            switch n {
            case .scalar(let s):
                switch n.tag.rawValue {
                case Tag.Name.null.rawValue: return .null
                case Tag.Name.bool.rawValue: return n.bool.map { .bool($0) } ?? .string(s.string)
                case Tag.Name.int.rawValue: return n.int.map { .int($0) } ?? .string(s.string)
                case Tag.Name.float.rawValue: return n.float.map { .double($0) } ?? .string(s.string)
                default: return .string(s.string)
                }
            case .sequence(let seq):
                return .array(try seq.map { try convert($0, depth + 1) })
            case .mapping(let m):
                var out = JSONValue.object([])
                for (k, v) in m {
                    if k.tag.rawValue == Tag.Name.merge.rawValue {
                        // `<<: *base` or `<<: [*a, *b]`: keys of the merged maps that are not set here.
                        let sources: [Node] = { if case .sequence(let s) = v { return Array(s) }; return [v] }()
                        for src in sources {
                            for kv in try convert(src, depth + 1).objectPairs where out[kv.key] == nil { out[kv.key] = kv.value }
                        }
                        continue
                    }
                    let key = try k.string ?? convert(k, depth + 1).string ?? ""
                    out[key] = try convert(v, depth + 1)
                }
                return out
            case .alias:
                return .null
            }
        }
        return try convert(node, 0)
    }
}

/// Text taken from a recording or a specification is data, not a template: `{{` and `{%` in it are written so
/// that they are sent as typed and never run a tag (`{% file %}`, `{% response %}`) that came with the file.
enum ImportText {
    static func literal(_ s: String) -> String {
        guard s.contains("{{") || s.contains("{%") else { return s }
        var out = ""
        var i = s.startIndex
        while i < s.endIndex {
            let c = s[i], n = s.index(after: i)
            if c == "{", n < s.endIndex, s[n] == "{" || s[n] == "%" {
                out += s[n] == "{" ? "{{ '{{' }}" : "{{ '{%' }}"
                i = s.index(after: n)
            } else {
                out.append(c); i = n
            }
        }
        return out
    }

    /// A URL split at its query (the fragment is dropped); names and values are percent-decoded, because the sender
    /// encodes them again.
    static func splitURL(_ raw: String) -> (base: String, query: [KV]) {
        var s = raw
        if let h = s.firstIndex(of: "#") { s = String(s[..<h]) }
        guard let q = s.firstIndex(of: "?") else { return (s, []) }
        let rest = String(s[s.index(after: q)...])
        return (String(s[..<q]), formPairs(rest))
    }

    /// `a=1&b=2` as pairs, decoded (`+` is a space, as in a form).
    static func formPairs(_ text: String) -> [KV] {
        text.split(separator: "&", omittingEmptySubsequences: true).map { part in
            let bits = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            return KV(name: decode(String(bits[0])), value: bits.count > 1 ? decode(String(bits[1])) : "")
        }
    }

    static func decode(_ s: String) -> String {
        let spaced = s.replacingOccurrences(of: "+", with: " ")
        return spaced.removingPercentEncoding ?? spaced
    }

    /// Host (and port, when it is not the scheme's default) of a URL, for folders and cookie domains.
    static func host(_ url: String) -> (host: String, label: String) {
        guard let c = URLComponents(string: url), let h = c.host, !h.isEmpty else { return ("", "") }
        if let p = c.port, !(c.scheme == "https" && p == 443) && !(c.scheme == "http" && p == 80) { return (h, "\(h):\(p)") }
        return (h, h)
    }

    /// The path of a URL for a request name (no scheme, no host, no query), at most 80 characters.
    static func path(_ url: String) -> String {
        let p = URLComponents(string: url)?.percentEncodedPath ?? ""
        let shown = p.isEmpty ? "/" : p
        return shown.count > 80 ? String(shown.prefix(79)) + "…" : shown
    }
}

/// Credentials found in recorded traffic (HAR entries, cURL commands) are real secrets. They are moved to the places
/// Vola keeps secrets (MECHANICS.md › Secrets kept out of the files): each value becomes a variable of the base
/// environment listed in `confidentialKeys` (one variable per distinct value), referenced from the request's
/// authentication, header or parameter; cookies go to the collection's cookie list. So the collection file never
/// holds them in the clear: with secrets kept apart they are in `.secrets`, otherwise sealed with this Mac's key.
struct CredentialSink {
    private(set) var variables: [KeyVal] = []
    private(set) var cookies: [Cookie] = []
    /// Values moved out of headers, parameters and authentication (cookies included).
    private(set) var moved = 0
    /// Values dropped because they look like a template or a sealed value (they would not be kept as secrets).
    private(set) var dropped = 0
    private var nameOf: [String: String] = [:]

    /// Header names that always carry a credential.
    static let credentialHeaders: Set<String> = ["authorization", "proxy-authorization", "cookie"]

    static func isCredentialName(_ name: String) -> Bool {
        let n = name.lowercased()
        return credentialHeaders.contains(n) || MCPTools.looksSecret(n)
    }

    /// A variable holding `value` (the same value always gets the same variable) and the reference to it.
    mutating func reference(_ value: String, hint: String) -> String {
        // A secret that reads as a template or as sealed text would not be kept as a secret: it is left out.
        if value.contains("{{") || value.contains("{%") || value.hasPrefix(SecretStore.inlinePrefix) { dropped += 1; return "" }
        moved += 1
        if let n = nameOf[value] { return "{{ _.\(n) }}" }
        var base = String(hint.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "_" }.prefix(40))
        while base.contains("__") { base = base.replacingOccurrences(of: "__", with: "_") }
        base = base.trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        if base.isEmpty || base.first!.isNumber { base = "secret_" + base }
        var name = base, n = 2
        while variables.contains(where: { $0.key == name }) { name = "\(base)_\(n)"; n += 1 }
        nameOf[value] = name
        variables.append(KeyVal(key: name, value: .string(value)))
        return "{{ _.\(name) }}"
    }

    /// `name=value; other=value` (a Cookie header or `curl -b`) into the cookie list, for `host`.
    mutating func addCookies(_ header: String, host: String) {
        for part in header.split(separator: ";") {
            let bits = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let k = bits[0].trimmingCharacters(in: .whitespaces)
            guard !k.isEmpty else { continue }
            addCookie(k, bits.count > 1 ? bits[1].trimmingCharacters(in: .whitespaces) : "", host: host)
        }
    }

    mutating func addCookie(_ key: String, _ value: String, host: String) {
        guard !host.isEmpty else { dropped += 1; return }
        if value.hasPrefix(SecretStore.inlinePrefix) { dropped += 1; return }
        moved += 1
        var c = Cookie(key: key, value: value)
        c.domain = host; c.path = "/"; c.hostOnly = true
        if let i = cookies.firstIndex(where: { $0.key == key && $0.domain == host }) { cookies[i] = c } else { cookies.append(c) }
    }

    /// Takes the credentials out of a request's headers: `Authorization: Bearer` and `Basic` become the request's
    /// authentication, `Cookie` goes to the cookie list, and any other credential header keeps its name with a
    /// reference to a secret variable. Returns the headers left, every other name and value written as literal text
    /// (`ImportText.literal`), and the authentication (nil = none found). Values go in as they were recorded.
    mutating func take(headers: [KV], host: String) -> (headers: [KV], auth: JSONValue?) {
        var out: [KV] = [], auth: JSONValue? = nil
        for h in headers {
            let n = h.name.lowercased()
            if n == "cookie" { addCookies(h.value, host: host); continue }
            if n == "authorization", auth == nil, let a = authentication(h.value) { auth = a; continue }
            var kv = h
            kv.name = ImportText.literal(h.name)
            kv.value = Self.isCredentialName(n) && !h.value.isEmpty ? reference(h.value, hint: h.name) : ImportText.literal(h.value)
            out.append(kv)
        }
        return (out, auth)
    }

    /// Parameters (query or form) whose name looks like a credential get a reference to a secret variable; every other
    /// name and value is written as literal text. Values go in as they were recorded.
    mutating func take(params: [KV]) -> [KV] {
        params.map { p in
            var kv = p
            kv.name = ImportText.literal(p.name)
            kv.value = p.type != "file" && !p.value.isEmpty && MCPTools.looksSecret(p.name) ? reference(p.value, hint: p.name) : ImportText.literal(p.value)
            return kv
        }
    }

    /// `Bearer x` and `Basic base64(user:pass)` as authentication; nil for any other scheme (kept as a header).
    mutating func authentication(_ value: String) -> JSONValue? {
        let parts = value.trimmingCharacters(in: .whitespaces).split(separator: " ", maxSplits: 1)
        guard parts.count == 2 else { return nil }
        let scheme = parts[0].lowercased(), cred = parts[1].trimmingCharacters(in: .whitespaces)
        switch scheme {
        case "bearer":
            return .object([KeyVal(key: "type", value: .string("bearer")), KeyVal(key: "token", value: .string(reference(cred, hint: "bearer_token")))])
        case "basic":
            guard let d = Data(base64Encoded: cred), let pair = String(data: d, encoding: .utf8) ?? String(data: d, encoding: .isoLatin1),
                  let colon = pair.firstIndex(of: ":") else { return nil }
            return basic(user: String(pair[..<colon]), password: String(pair[pair.index(after: colon)...]))
        default: return nil
        }
    }

    mutating func basic(user: String, password: String, type: String = "basic") -> JSONValue {
        .object([KeyVal(key: "type", value: .string(type)), KeyVal(key: "username", value: .string(ImportText.literal(user))),
                 KeyVal(key: "password", value: .string(password.isEmpty ? "" : reference(password, hint: "\(type)_password")))])
    }

    /// The variables and cookies into the collection: variables in the base environment, marked confidential.
    func apply(to c: inout CollectionFile) {
        if !variables.isEmpty {
            var env = c.environments ?? Environments()
            var data = env.data ?? .object([])
            for kv in variables { data[kv.key] = kv.value }
            env.data = data
            env.confidentialKeys = (env.confidentialKeys ?? []) + variables.map(\.key)
            c.environments = env
        }
        if !cookies.isEmpty { c.cookieJar = CookieJar(cookies: (c.cookieJar?.cookies ?? []) + cookies) }
    }
}
