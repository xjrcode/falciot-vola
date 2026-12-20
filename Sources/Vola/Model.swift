import Foundation

// MARK: - Generic value (keeps unknown fields and key order intact)

struct DynKey: CodingKey {
    var stringValue: String
    var intValue: Int?
    init(_ s: String) { stringValue = s }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { self.stringValue = String(intValue); self.intValue = intValue }
}

struct KeyVal: Equatable {
    var key: String
    var value: JSONValue
}

indirect enum JSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([KeyVal])

    init(from decoder: Decoder) throws {
        if let c = try? decoder.container(keyedBy: DynKey.self) {
            var out: [KeyVal] = []
            for k in c.allKeys {
                out.append(KeyVal(key: k.stringValue, value: try c.decode(JSONValue.self, forKey: k)))
            }
            self = .object(out)
            return
        }
        if var a = try? decoder.unkeyedContainer() {
            var out: [JSONValue] = []
            while !a.isAtEnd { out.append(try a.decode(JSONValue.self)) }
            self = .array(out)
            return
        }
        let s = try decoder.singleValueContainer()
        if s.decodeNil() { self = .null }
        else if let b = try? s.decode(Bool.self) { self = .bool(b) }
        else if let i = try? s.decode(Int.self) { self = .int(i) }
        else if let d = try? s.decode(Double.self) { self = .double(d) }
        else { self = .string(try s.decode(String.self)) }
    }

    func encode(to encoder: Encoder) throws {
        switch self {
        case .null: var s = encoder.singleValueContainer(); try s.encodeNil()
        case .bool(let b): var s = encoder.singleValueContainer(); try s.encode(b)
        case .int(let i): var s = encoder.singleValueContainer(); try s.encode(i)
        case .double(let d):
            var s = encoder.singleValueContainer()
            if d.isFinite { try s.encode(d) } else { try s.encode(d.isNaN ? "nan" : (d > 0 ? "inf" : "-inf")) }
        case .string(let t): var s = encoder.singleValueContainer(); try s.encode(t)
        case .array(let a):
            var c = encoder.unkeyedContainer()
            for v in a { try c.encode(v) }
        case .object(let o):
            var c = encoder.container(keyedBy: DynKey.self)
            for kv in o { try c.encode(kv.value, forKey: DynKey(kv.key)) }
        }
    }

    subscript(key: String) -> JSONValue? {
        get { if case .object(let o) = self { return o.first(where: { $0.key == key })?.value }; return nil }
        set {
            var o: [KeyVal]
            if case .object(let cur) = self { o = cur } else { o = [] }
            if let nv = newValue {
                if let i = o.firstIndex(where: { $0.key == key }) { o[i].value = nv } else { o.append(KeyVal(key: key, value: nv)) }
            } else {
                o.removeAll { $0.key == key }
            }
            self = .object(o)
        }
    }

    var string: String? {
        switch self {
        case .string(let s): return s
        case .int(let i): return String(i)
        case .double(let d): return String(d)
        case .bool(let b): return b ? "true" : "false"
        default: return nil
        }
    }
    var bool: Bool? { if case .bool(let b) = self { return b }; return nil }
    var isEmptyObject: Bool { if case .object(let o) = self { return o.isEmpty }; return false }
    var objectPairs: [KeyVal] { if case .object(let o) = self { return o }; return [] }
    var arrayValue: [JSONValue] { if case .array(let a) = self { return a }; return [] }

    /// Convert to Foundation objects (for JSONSerialization).
    var foundation: Any {
        switch self {
        case .null: return NSNull()
        case .bool(let b): return b
        case .int(let i): return i
        case .double(let d): return d
        case .string(let s): return s
        case .array(let a): return a.map { $0.foundation }
        case .object(let o):
            var d: [String: Any] = [:]
            for kv in o { d[kv.key] = kv.value.foundation }
            return d
        }
    }

    static func from(foundation v: Any?) -> JSONValue {
        guard let v = v, !(v is NSNull) else { return .null }
        if let n = v as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return .bool(n.boolValue) }
            let d = n.doubleValue
            if d.rounded() == d && abs(d) < 9e15 { return .int(n.intValue) }
            return .double(d)
        }
        if let s = v as? String { return .string(s) }
        if let a = v as? [Any] { return .array(a.map { from(foundation: $0) }) }
        if let d = v as? [String: Any] {
            return .object(d.keys.sorted().map { KeyVal(key: $0, value: from(foundation: d[$0])) })
        }
        return .string("\(v)")
    }

    /// Pretty JSON text that keeps key order.
    func prettyJSON(indent: Int = 0) -> String {
        let pad = String(repeating: "  ", count: indent)
        let pad2 = String(repeating: "  ", count: indent + 1)
        switch self {
        case .null: return "null"
        case .bool(let b): return b ? "true" : "false"
        case .int(let i): return String(i)
        case .double(let d): return String(d)
        case .string(let s): return JSONValue.quote(s)
        case .array(let a):
            if a.isEmpty { return "[]" }
            return "[\n" + a.map { pad2 + $0.prettyJSON(indent: indent + 1) }.joined(separator: ",\n") + "\n" + pad + "]"
        case .object(let o):
            if o.isEmpty { return "{}" }
            return "{\n" + o.map { pad2 + JSONValue.quote($0.key) + ": " + $0.value.prettyJSON(indent: indent + 1) }.joined(separator: ",\n") + "\n" + pad + "}"
        }
    }

    static func quote(_ s: String) -> String {
        var out = "\""
        for ch in s.unicodeScalars {
            switch ch {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if ch.value < 0x20 { out += String(format: "\\u%04x", ch.value) } else { out.unicodeScalars.append(ch) }
            }
        }
        return out + "\""
    }
}

/// Minimal ordered JSON parser (keeps key order, unlike JSONSerialization).
enum OrderedJSON {
    static func parse(_ text: String) throws -> JSONValue {
        var p = Parser(Array(text.utf8))
        p.skipWS()
        let v = try p.value()
        p.skipWS()
        if p.i < p.b.count { throw ParseError.msg(String(format: L("Texto extra después del JSON (posición %d)"), p.i)) }
        return v
    }
    enum ParseError: Error, LocalizedError {
        case msg(String)
        var errorDescription: String? { if case .msg(let m) = self { return m }; return nil }
    }
    struct Parser {
        let b: [UInt8]; var i = 0
        init(_ b: [UInt8]) { self.b = b }
        mutating func skipWS() { while i < b.count, [0x20, 0x0a, 0x0d, 0x09].contains(b[i]) { i += 1 } }
        mutating func value() throws -> JSONValue {
            guard i < b.count else { throw ParseError.msg(L("JSON incompleto")) }
            switch b[i] {
            case UInt8(ascii: "{"):
                i += 1; var o: [KeyVal] = []; skipWS()
                if i < b.count && b[i] == UInt8(ascii: "}") { i += 1; return .object(o) }
                while true {
                    skipWS(); let k = try str(); skipWS()
                    guard i < b.count, b[i] == UInt8(ascii: ":") else { throw ParseError.msg(String(format: L("Falta ':' en la posición %d"), i)) }
                    i += 1; skipWS()
                    let v = try value()
                    if let idx = o.firstIndex(where: { $0.key == k }) { o[idx].value = v } else { o.append(KeyVal(key: k, value: v)) }
                    skipWS()
                    guard i < b.count else { throw ParseError.msg(L("JSON incompleto")) }
                    if b[i] == UInt8(ascii: ",") { i += 1; continue }
                    if b[i] == UInt8(ascii: "}") { i += 1; return .object(o) }
                    throw ParseError.msg(String(format: L("Se esperaba ',' o '}' en la posición %d"), i))
                }
            case UInt8(ascii: "["):
                i += 1; var a: [JSONValue] = []; skipWS()
                if i < b.count && b[i] == UInt8(ascii: "]") { i += 1; return .array(a) }
                while true {
                    skipWS(); a.append(try value()); skipWS()
                    guard i < b.count else { throw ParseError.msg(L("JSON incompleto")) }
                    if b[i] == UInt8(ascii: ",") { i += 1; continue }
                    if b[i] == UInt8(ascii: "]") { i += 1; return .array(a) }
                    throw ParseError.msg(String(format: L("Se esperaba ',' o ']' en la posición %d"), i))
                }
            case UInt8(ascii: "\""): return .string(try str())
            case UInt8(ascii: "t"): try lit("true"); return .bool(true)
            case UInt8(ascii: "f"): try lit("false"); return .bool(false)
            case UInt8(ascii: "n"): try lit("null"); return .null
            default:
                let start = i
                while i < b.count, "+-0123456789.eE".utf8.contains(b[i]) { i += 1 }
                let s = String(decoding: b[start..<i], as: UTF8.self)
                if let n = Int(s) { return .int(n) }
                if let d = Double(s) { return .double(d) }
                throw ParseError.msg(String(format: L("Valor no válido en la posición %d"), start))
            }
        }
        mutating func lit(_ s: String) throws {
            let u = Array(s.utf8)
            guard i + u.count <= b.count, Array(b[i..<i + u.count]) == u else { throw ParseError.msg(String(format: L("Valor no válido en la posición %d"), i)) }
            i += u.count
        }
        mutating func str() throws -> String {
            guard i < b.count, b[i] == UInt8(ascii: "\"") else { throw ParseError.msg(String(format: L("Se esperaba texto entre comillas en la posición %d"), i)) }
            i += 1
            var out = [UInt8]()
            while i < b.count {
                let c = b[i]
                if c == UInt8(ascii: "\"") { i += 1; return String(decoding: out, as: UTF8.self) }
                if c == UInt8(ascii: "\\") {
                    i += 1; guard i < b.count else { break }
                    let e = b[i]
                    switch e {
                    case UInt8(ascii: "n"): out.append(0x0a)
                    case UInt8(ascii: "t"): out.append(0x09)
                    case UInt8(ascii: "r"): out.append(0x0d)
                    case UInt8(ascii: "b"): out.append(0x08)
                    case UInt8(ascii: "f"): out.append(0x0c)
                    case UInt8(ascii: "u"):
                        guard i + 4 < b.count, let code = UInt32(String(decoding: b[i+1...i+4], as: UTF8.self), radix: 16) else { throw ParseError.msg(L("Escape no válido")) }
                        i += 4
                        var scalar = code
                        if (0xD800...0xDBFF).contains(code), i + 6 < b.count, b[i+1] == UInt8(ascii: "\\"), b[i+2] == UInt8(ascii: "u"),
                           let low = UInt32(String(decoding: b[i+3...i+6], as: UTF8.self), radix: 16) {
                            scalar = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00); i += 6
                        }
                        out.append(contentsOf: Array(String(Character(Unicode.Scalar(scalar) ?? "?")).utf8))
                    default: out.append(e)
                    }
                    i += 1
                } else { out.append(c); i += 1 }
            }
            throw ParseError.msg(L("Texto sin cerrar"))
        }
    }
}

/// Numbers that keep integers as integers (sortKey, timestamps).
struct Num: Codable, Equatable, Sendable {
    var value: Double
    init(_ v: Double) { value = v }
    init(from decoder: Decoder) throws {
        let s = try decoder.singleValueContainer()
        if let i = try? s.decode(Int.self) { value = Double(i) }
        else if let d = try? s.decode(Double.self) { value = d }
        else if let t = try? s.decode(String.self), let d = Double(t) { value = d }
        else { value = 0 }
    }
    func encode(to encoder: Encoder) throws {
        var s = encoder.singleValueContainer()
        if value.rounded() == value && abs(value) < 9e15 { try s.encode(Int(value)) } else { try s.encode(value) }
    }
}

// MARK: - Vola collection file ("collection.vola", schema 1.0)
//
// One YAML document per collection: name, group, meta, the tree of folders and requests, cookies, environments, headers,
// scripts and authentication. The decoder also reads Insomnia v5 files (for import): keys Vola does not keep are
// ignored, and InsomniaFormat (Importer.swift) writes them again on export.

struct Meta: Codable, Equatable, Sendable {
    var id: String
    var description: String?
    var sortKey: Num?

    static func new(_ prefix: String) -> Meta {
        let now = Date().timeIntervalSince1970 * 1000
        return Meta(id: newID(prefix), description: nil, sortKey: Num(-now.rounded()))
    }
}

func newID(_ prefix: String) -> String {
    prefix + "_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
}

struct KV: Codable, Equatable, Identifiable {
    var name: String
    var value: String
    var description: String?
    var disabled: Bool?
    var type: String?          // "text" | "file" (multipart)
    var fileName: String?
    var localID = UUID()

    enum CodingKeys: String, CodingKey { case name, value, description, disabled, type, fileName }
    var id: UUID { localID }
    var enabled: Bool { disabled != true }

    init(name: String = "", value: String = "", disabled: Bool? = nil) {
        self.name = name; self.value = value; self.disabled = disabled
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? ""
        value = (try? c.decodeIfPresent(JSONValue.self, forKey: .value))??.string ?? ""
        description = try? c.decodeIfPresent(String.self, forKey: .description)
        disabled = try? c.decodeIfPresent(Bool.self, forKey: .disabled)
        type = try? c.decodeIfPresent(String.self, forKey: .type)
        fileName = try? c.decodeIfPresent(String.self, forKey: .fileName)
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(value, forKey: .value)
        try c.encodeIfPresent(description, forKey: .description)
        try c.encodeIfPresent(disabled, forKey: .disabled)
        try c.encodeIfPresent(type, forKey: .type)
        try c.encodeIfPresent(fileName, forKey: .fileName)
    }
    static func == (a: KV, b: KV) -> Bool {
        a.name == b.name && a.value == b.value && a.description == b.description && a.disabled == b.disabled && a.type == b.type && a.fileName == b.fileName
    }
}

struct Scripts: Codable, Equatable, Sendable {
    var preRequest: String?
    var afterResponse: String?
}

struct RequestBody: Codable, Equatable, Sendable {
    var mimeType: String?
    var text: String?
    var fileName: String?
    var params: [KV]?
}

struct CookieSettings: Codable, Equatable, Sendable {
    var send: Bool = true
    var store: Bool = true
}

struct RequestSettings: Codable, Equatable, Sendable {
    var renderRequestBody: Bool = true
    var encodeUrl: Bool = true
    var followRedirects: String = "global"   // global | on | off
    var validateSSL: String = "global"       // global | on | off
    var cookies: CookieSettings = CookieSettings()
    /// This request's own timeout in milliseconds (0: no limit); nil follows the general setting.
    var timeoutMs: Int?

    enum CodingKeys: String, CodingKey { case renderRequestBody, encodeUrl, followRedirects, validateSSL, cookies, timeoutMs }

    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        renderRequestBody = (try? c.decodeIfPresent(Bool.self, forKey: .renderRequestBody)) ?? true
        encodeUrl = (try? c.decodeIfPresent(Bool.self, forKey: .encodeUrl)) ?? true
        followRedirects = (try? c.decodeIfPresent(String.self, forKey: .followRedirects)) ?? "global"
        validateSSL = (try? c.decodeIfPresent(String.self, forKey: .validateSSL)) ?? "global"
        cookies = (try? c.decodeIfPresent(CookieSettings.self, forKey: .cookies)) ?? CookieSettings()
        timeoutMs = ((try? c.decodeIfPresent(Int.self, forKey: .timeoutMs)) ?? nil).flatMap { $0 >= 0 ? $0 : nil }
    }
    /// `validateSSL` and `timeoutMs` are written only when they override the general setting, so files that never use
    /// them stay as they were.
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(renderRequestBody, forKey: .renderRequestBody)
        try c.encode(encodeUrl, forKey: .encodeUrl)
        try c.encode(followRedirects, forKey: .followRedirects)
        if validateSSL != "global" { try c.encode(validateSSL, forKey: .validateSSL) }
        try c.encode(cookies, forKey: .cookies)
        if let t = timeoutMs, t >= 0 { try c.encode(t, forKey: .timeoutMs) }
    }
}

struct Request: Codable, Equatable, Sendable {
    var url: String = ""
    var name: String = L("Nueva petición")
    var meta: Meta = Meta.new("req")
    var method: String = "GET"
    var body: RequestBody?
    var parameters: [KV]?
    var headers: [KV]?
    var authentication: JSONValue?
    var scripts: Scripts?
    var settings: RequestSettings? = RequestSettings()
    var pathParameters: [KV]?

    var id: String { meta.id }

    enum CodingKeys: String, CodingKey { case url, name, meta, method, body, parameters, headers, authentication, scripts, settings, pathParameters }

    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        url = try c.decodeIfPresent(String.self, forKey: .url) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        meta = try c.decode(Meta.self, forKey: .meta)
        method = try c.decodeIfPresent(String.self, forKey: .method) ?? "GET"
        body = try c.decodeIfPresent(RequestBody.self, forKey: .body)
        parameters = try c.decodeIfPresent([KV].self, forKey: .parameters)
        headers = try c.decodeIfPresent([KV].self, forKey: .headers)
        authentication = try c.decodeIfPresent(JSONValue.self, forKey: .authentication)
        scripts = try c.decodeIfPresent(Scripts.self, forKey: .scripts)
        settings = try c.decodeIfPresent(RequestSettings.self, forKey: .settings) ?? RequestSettings()
        pathParameters = try c.decodeIfPresent([KV].self, forKey: .pathParameters)
    }
    /// Settings left at their defaults are not written.
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(url, forKey: .url)
        try c.encode(name, forKey: .name)
        try c.encode(meta, forKey: .meta)
        try c.encode(method, forKey: .method)
        try c.encodeIfPresent(body, forKey: .body)
        try c.encodeIfPresent(parameters, forKey: .parameters)
        try c.encodeIfPresent(headers, forKey: .headers)
        try c.encodeIfPresent(authentication, forKey: .authentication)
        try c.encodeIfPresent(scripts, forKey: .scripts)
        if let st = settings, st != RequestSettings() { try c.encode(st, forKey: .settings) }
        try c.encodeIfPresent(pathParameters, forKey: .pathParameters)
    }
}

struct Folder: Codable, Equatable, Sendable {
    var name: String = L("Nueva carpeta")
    var meta: Meta = Meta.new("fld")
    /// A folder that is a module (GraphQLModules.swift): its kind and endpoint. Written only when set, right after
    /// `meta`, so a plain folder is written exactly as before.
    var module: FolderModule?
    var children: [Item]? = []
    var scripts: Scripts?
    var authentication: JSONValue?
    var headers: [KV]?
    /// Query parameters every request inside the folder sends (`RequestBuilder.inheritedParameters`). Written only
    /// when set, right after `headers`, so a folder without them is written exactly as before.
    var parameters: [KV]?
    var environment: JSONValue?
    var confidentialKeys: [String]?

    var id: String { meta.id }
    /// A GraphQL module: the requests inside it, at any depth, are its operations (sent to `module.url`).
    var isGraphQLModule: Bool { module?.kind == FolderModule.graphQL }
    /// A Business Central module (BusinessCentral.swift): its requests are plain HTTP requests that use its variables.
    var isBusinessCentralModule: Bool { module?.kind == FolderModule.businessCentral }

    enum CodingKeys: String, CodingKey { case name, meta, module, children, scripts, authentication, headers, parameters, environment, confidentialKeys }

    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        meta = try c.decode(Meta.self, forKey: .meta)
        // Never an error: a module of another shape (a hand-edited file) is none, and the folder is a plain one.
        module = (try? c.decodeIfPresent(FolderModule.self, forKey: .module)) ?? nil
        children = try c.decodeIfPresent([Item].self, forKey: .children)
        scripts = try c.decodeIfPresent(Scripts.self, forKey: .scripts)
        authentication = try c.decodeIfPresent(JSONValue.self, forKey: .authentication)
        headers = try c.decodeIfPresent([KV].self, forKey: .headers)
        parameters = (try? c.decodeIfPresent([KV].self, forKey: .parameters)) ?? nil
        environment = try c.decodeIfPresent(JSONValue.self, forKey: .environment)
        confidentialKeys = try c.decodeIfPresent([String].self, forKey: .confidentialKeys)
    }
}

/// What makes a folder a module (GraphQLModules.swift): a container that holds the connection (the endpoint here,
/// the authentication, headers and variables in the folder's own fields, inherited as usual) and, inside it, the
/// operations. `kind` is kept as written, so a kind this version does not know (a later version's) is read, kept and
/// written back untouched, and the folder behaves as a plain one. In the file:
///
///     module:
///       kind: graphql
///       url: https://shop.example.test/graphql
///
/// A Business Central module (BusinessCentral.swift) keeps its settings here too; `url` is then the custom root (empty
/// for Business Central online):
///
///     module:
///       kind: businesscentral
///       tenant: 00000000-0000-0000-0000-000000000000
///       environment: production
///       companyId: 11111111-1111-1111-1111-111111111111
///       companyName: Bookshop Ltd
///
/// Keys this version does not know (a later version's) are kept in `extra` and written back after the known ones.
struct FolderModule: Codable, Equatable, Sendable {
    static let graphQL = "graphql"
    static let businessCentral = "businesscentral"
    var kind: String
    /// The endpoint, as written (templates and environment variables allowed, like any URL). A Business Central
    /// module: the custom root (on-premises or another host), empty for Business Central online.
    var url: String
    /// Business Central: the Microsoft Entra tenant id, the environment's name, the chosen company (its id and name).
    /// nil for any other kind, and for a module an older build saved (it drops them; see `BusinessCentral.sync`).
    var tenant: String?
    var environment: String?
    var companyId: String?
    var companyName: String?
    /// What this version does not know, as it was written.
    var extra: [KeyVal] = []

    private static let known: Set<String> = ["kind", "url", "tenant", "environment", "companyId", "companyName"]

    init(kind: String, url: String) { self.kind = kind; self.url = url }
    init(from decoder: Decoder) throws {
        guard case .object(let pairs) = try JSONValue(from: decoder), case .string(let k)? = pairs.first(where: { $0.key == "kind" })?.value else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "module without kind"))
        }
        func text(_ key: String) -> String? { pairs.first { $0.key == key }?.value.string }
        kind = k
        url = text("url") ?? ""
        tenant = text("tenant")
        environment = text("environment")
        companyId = text("companyId")
        companyName = text("companyName")
        extra = pairs.filter { !Self.known.contains($0.key) }
    }
    /// `url` is always written for a GraphQL module (as before), otherwise only when set; the Business Central fields
    /// only when set; then the unknown keys.
    func encode(to encoder: Encoder) throws {
        var o: [KeyVal] = [KeyVal(key: "kind", value: .string(kind))]
        if kind == Self.graphQL || !url.isEmpty { o.append(KeyVal(key: "url", value: .string(url))) }
        let fields: [(String, String?)] = [("tenant", tenant), ("environment", environment), ("companyId", companyId), ("companyName", companyName)]
        for (k, v) in fields { if let v { o.append(KeyVal(key: k, value: .string(v))) } }
        try JSONValue.object(o + extra).encode(to: encoder)
    }
}

enum Item: Codable, Equatable, Sendable {
    case folder(Folder)
    case request(Request)
    case other(JSONValue)   // gRPC, WebSocket, Socket.IO…: kept untouched

    init(from decoder: Decoder) throws {
        let raw = try JSONValue(from: decoder)
        let hasMethod = (raw["method"]?.string ?? "").isEmpty == false
        if raw["method"] == nil && raw["reflectionApi"] == nil && raw["url"] == nil {
            self = .folder(try Folder(from: decoder))
        } else if hasMethod && raw["reflectionApi"] == nil {
            self = .request(try Request(from: decoder))
        } else {
            self = .other(raw)
        }
    }
    func encode(to encoder: Encoder) throws {
        switch self {
        case .folder(let f): try f.encode(to: encoder)
        case .request(let r): try r.encode(to: encoder)
        case .other(let v): try v.encode(to: encoder)
        }
    }
    var id: String {
        switch self {
        case .folder(let f): return f.id
        case .request(let r): return r.id
        case .other(let v): return v["meta"]?["id"]?.string ?? "other"
        }
    }
    var name: String {
        switch self {
        case .folder(let f): return f.name
        case .request(let r): return r.name
        case .other(let v): return v["name"]?.string ?? L("(sin nombre)")
        }
    }
    var sortKey: Double {
        switch self {
        case .folder(let f): return f.meta.sortKey?.value ?? 0
        case .request(let r): return r.meta.sortKey?.value ?? 0
        case .other(let v):
            if case .int(let i)? = v["meta"]?["sortKey"] { return Double(i) }
            if case .double(let d)? = v["meta"]?["sortKey"] { return d }
            return 0
        }
    }
}

struct Cookie: Codable, Equatable, Identifiable {
    var key: String
    var value: String
    var domain: String?
    var path: String?
    var expires: JSONValue?
    var secure: Bool?
    var httpOnly: Bool?
    var hostOnly: Bool?
    var sameSite: String?
    var localID = UUID()
    enum CodingKeys: String, CodingKey { case key, value, domain, path, expires, secure, httpOnly, hostOnly, sameSite }
    var id: UUID { localID }

    init(key: String, value: String) { self.key = key; self.value = value }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = (try? c.decodeIfPresent(String.self, forKey: .key)) ?? ""
        value = (try? c.decodeIfPresent(JSONValue.self, forKey: .value))??.string ?? ""
        domain = try? c.decodeIfPresent(String.self, forKey: .domain)
        path = try? c.decodeIfPresent(String.self, forKey: .path)
        expires = try? c.decodeIfPresent(JSONValue.self, forKey: .expires)
        secure = try? c.decodeIfPresent(Bool.self, forKey: .secure)
        httpOnly = try? c.decodeIfPresent(Bool.self, forKey: .httpOnly)
        hostOnly = try? c.decodeIfPresent(Bool.self, forKey: .hostOnly)
        sameSite = try? c.decodeIfPresent(String.self, forKey: .sameSite)
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(key, forKey: .key)
        try c.encode(value, forKey: .value)
        try c.encodeIfPresent(domain, forKey: .domain)
        try c.encodeIfPresent(path, forKey: .path)
        try c.encodeIfPresent(expires, forKey: .expires)
        try c.encodeIfPresent(secure, forKey: .secure)
        try c.encodeIfPresent(httpOnly, forKey: .httpOnly)
        try c.encodeIfPresent(hostOnly, forKey: .hostOnly)
        try c.encodeIfPresent(sameSite, forKey: .sameSite)
    }
    static func == (a: Cookie, b: Cookie) -> Bool {
        a.key == b.key && a.value == b.value && a.domain == b.domain && a.path == b.path && a.expires == b.expires
    }

    var expiryDate: Date? {
        guard let e = expires else { return nil }
        switch e {
        case .string(let s):
            if s == "Infinity" { return nil }
            let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return f.date(from: s) ?? ISO8601DateFormatter().date(from: s)
        case .int(let i): return Date(timeIntervalSince1970: Double(i) / 1000)
        case .double(let d): return Date(timeIntervalSince1970: d / 1000)
        default: return nil
        }
    }
}

/// The collection's cookies. In the file they are the top-level `cookies` list; Insomnia nests them in `cookieJar`.
struct CookieJar: Codable, Equatable, Sendable {
    var cookies: [Cookie]? = []
}

struct SubEnvironment: Codable, Equatable, Sendable {
    var name: String
    var meta: Meta?
    var data: JSONValue? = .object([])
    var color: String?
    var confidentialKeys: [String]?
}

/// The base environment (`data`) and the ones that override it.
struct Environments: Codable, Equatable, Sendable {
    var data: JSONValue? = .object([])
    var subEnvironments: [SubEnvironment]?
    var confidentialKeys: [String]?
}

struct CollectionFile: Codable, Equatable, Sendable {
    static let fileType = "collection.vola"
    static let schemaVersion = "1.0"

    var type: String = CollectionFile.fileType
    var schema_version: String? = CollectionFile.schemaVersion
    var name: String? = L("Mi colección")
    /// The collection's group (`CollectionGroup`): one free-text name, nil = none. Written only when set, right after
    /// the name, so a collection without one is written exactly as before.
    var group: String?
    var meta: Meta? = Meta.new("wrk")
    var collection: [Item]? = []
    var cookieJar: CookieJar? = CookieJar()
    var environments: Environments? = Environments()
    var headers: [KV]?
    var scripts: Scripts?
    var authentication: JSONValue?
    /// The address the collection was imported from and follows (`CollectionSource`, SourceSync.swift). Written only
    /// when set, after `authentication`, so a collection without one is written exactly as before.
    var source: CollectionSource?
    /// Only in an exported file: the secret values, encrypted with a password (see `SealedSecrets`).
    var secrets: JSONValue?

    var id: String { meta?.id ?? "wrk" }
    var displayName: String { name ?? L("Sin nombre") }

    enum CodingKeys: String, CodingKey {
        case type, schema_version, name, group, meta, collection, cookies, cookieJar, environments, headers, scripts, authentication, source, secrets
    }

    init() {}

    /// Reads a Vola file or an Insomnia v5 one; either way the result is a Vola collection.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        // Never an error: a group of another type (a hand-edited file) is no group.
        group = CollectionGroup.normalized((try? c.decodeIfPresent(String.self, forKey: .group)) ?? nil)
        meta = try c.decodeIfPresent(Meta.self, forKey: .meta)
        collection = try c.decodeIfPresent([Item].self, forKey: .collection)
        if let list = try c.decodeIfPresent([Cookie].self, forKey: .cookies) {
            cookieJar = CookieJar(cookies: list)
        } else {
            cookieJar = try c.decodeIfPresent(CookieJar.self, forKey: .cookieJar) ?? CookieJar()
        }
        environments = try c.decodeIfPresent(Environments.self, forKey: .environments)
        headers = try c.decodeIfPresent([KV].self, forKey: .headers)
        scripts = try c.decodeIfPresent(Scripts.self, forKey: .scripts)
        authentication = try c.decodeIfPresent(JSONValue.self, forKey: .authentication)
        // Never an error: a source of another shape (a hand-edited file) is none.
        source = (try? c.decodeIfPresent(CollectionSource.self, forKey: .source)) ?? nil
        secrets = try? c.decodeIfPresent(JSONValue.self, forKey: .secrets)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(CollectionFile.fileType, forKey: .type)
        try c.encode(CollectionFile.schemaVersion, forKey: .schema_version)
        try c.encodeIfPresent(name, forKey: .name)
        try c.encodeIfPresent(CollectionGroup.normalized(group), forKey: .group)
        try c.encodeIfPresent(meta, forKey: .meta)
        try c.encodeIfPresent(collection, forKey: .collection)
        if let list = cookieJar?.cookies, !list.isEmpty { try c.encode(list, forKey: .cookies) }
        try c.encodeIfPresent(environments, forKey: .environments)
        try c.encodeIfPresent(headers, forKey: .headers)
        try c.encodeIfPresent(scripts, forKey: .scripts)
        try c.encodeIfPresent(authentication, forKey: .authentication)
        try c.encodeIfPresent(source, forKey: .source)
        try c.encodeIfPresent(secrets, forKey: .secrets)
    }
}

/// Where a collection imported from a URL came from, and what the document had the last time it was read (at the
/// import, or at the last update): each operation by its key (`SourceSync.key`, `METHOD url` as the importer writes
/// it) with the request it made here. An update adds what is new in the document and asks before deleting what left
/// it (SourceSync.swift). In the file:
///
///     source:
///       url: https://api.example.test/openapi.json
///       operations:
///       - key: GET {{ _.base_url }}/items
///         request: req_…
struct CollectionSource: Codable, Equatable, Sendable {
    var url: String
    var operations: [Operation]?

    struct Operation: Codable, Equatable, Sendable {
        var key: String
        /// The request the operation made in this collection; nil when there is none (the person deleted it, or the
        /// collection already had a request of that key that the import did not make).
        var request: String?
    }

    init(url: String, operations: [Operation]? = nil) { self.url = url; self.operations = operations }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        url = try c.decode(String.self, forKey: .url)
        // A list that is not one of operations (a hand-edited file) is no list: the next update starts afresh.
        operations = (try? c.decodeIfPresent([Operation].self, forKey: .operations)) ?? nil
    }
}

// MARK: - Tree helpers

extension Array where Element == Item {
    func find(_ id: String) -> Item? {
        for it in self {
            if it.id == id { return it }
            if case .folder(let f) = it, let r = (f.children ?? []).find(id) { return r }
        }
        return nil
    }

    /// The ids of every item, at any depth (folders and what they hold).
    var allItemIDs: [String] {
        flatMap { it -> [String] in
            if case .folder(let f) = it { return [f.id] + (f.children ?? []).allItemIDs }
            return [it.id]
        }
    }

    /// The ids of every folder, at any depth.
    var folderIDs: [String] {
        var ids: [String] = []
        for it in self {
            if case .folder(let f) = it { ids.append(f.id); ids.append(contentsOf: (f.children ?? []).folderIDs) }
        }
        return ids
    }

    /// Folders from the root down to the parent of `id`.
    func ancestors(of id: String) -> [Folder]? {
        for it in self {
            if it.id == id { return [] }
            if case .folder(let f) = it, let r = (f.children ?? []).ancestors(of: id) { return [f] + r }
        }
        return nil
    }

    @discardableResult
    mutating func mutate(_ id: String, _ body: (inout Item) -> Void) -> Bool {
        for i in indices {
            if self[i].id == id { body(&self[i]); return true }
            if case .folder(var f) = self[i] {
                var kids = f.children ?? []
                if kids.mutate(id, body) { f.children = kids; self[i] = .folder(f); return true }
            }
        }
        return false
    }

    @discardableResult
    mutating func remove(_ id: String) -> Item? {
        if let i = firstIndex(where: { $0.id == id }) { return self.remove(at: i) }
        for i in indices {
            if case .folder(var f) = self[i] {
                var kids = f.children ?? []
                if let r = kids.remove(id) { f.children = kids; self[i] = .folder(f); return r }
            }
        }
        return nil
    }

    /// Insert into folder `parent` (nil = root).
    mutating func insert(_ item: Item, into parent: String?) {
        guard let parent = parent else { append(item); return }
        mutate(parent) { it in
            if case .folder(var f) = it { f.children = (f.children ?? []) + [item]; it = .folder(f) }
        }
    }

    var sortedForDisplay: [Item] { sorted { $0.sortKey < $1.sortKey } }

    var allRequests: [Request] {
        var out: [Request] = []
        for it in self {
            switch it {
            case .request(let r): out.append(r)
            case .folder(let f): out += (f.children ?? []).allRequests
            default: break
            }
        }
        return out
    }
}

/// Fresh copy of an item with new ids (for duplicate).
func reidentify(_ item: Item) -> Item {
    switch item {
    case .request(var r):
        let old = r.meta; r.meta = Meta.new("req"); r.meta.sortKey = Num((old.sortKey?.value ?? 0) + 1); r.meta.description = old.description
        return .request(r)
    case .folder(var f):
        let old = f.meta; f.meta = Meta.new("fld"); f.meta.sortKey = Num((old.sortKey?.value ?? 0) + 1); f.meta.description = old.description
        f.children = f.children?.map(reidentify)
        return .folder(f)
    case .other: return item
    }
}
