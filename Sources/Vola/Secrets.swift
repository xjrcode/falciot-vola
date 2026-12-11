import Foundation
import CryptoKit
import CommonCrypto
import os

/// Which values of a collection are secrets, and how they leave and come back to the file.
///
/// A secret is: a variable listed in `confidentialKeys` (base environment, sub-environments, folders) and the
/// credential fields of an authentication block. A value written as a template (`{{ _.token }}`) is a reference,
/// not a secret, and always stays in the file. The collection's cookies travel with the secrets too.
enum Secrets {
    static let authFields: Set<String> = ["password", "token", "value", "clientSecret", "refreshToken", "accessToken"]
    static let empty = JSONValue.string("")

    /// True when the value is something to protect: not empty and not a template reference.
    static func holds(_ v: JSONValue) -> Bool {
        switch v {
        case .null: return false
        case .string(let s): return !s.isEmpty && !s.contains("{{") && !s.contains("{%")
        default: return true
        }
    }

    /// Visits every place a secret can be, with a key that is stable across saves; `body` returns the value to keep.
    static func map(_ file: CollectionFile, _ body: (String, JSONValue) -> JSONValue) -> CollectionFile {
        var f = file
        f.authentication = auth(f.authentication, "auth/collection", body)
        if var e = f.environments {
            e.data = env(e.data, e.confidentialKeys, "env/base", body)
            e.subEnvironments = e.subEnvironments?.map { sub in
                var s = sub
                s.data = env(s.data, s.confidentialKeys, "env/\(s.meta?.id ?? s.name)", body)
                return s
            }
            f.environments = e
        }
        f.collection = f.collection?.map { item($0, body) }
        return f
    }

    private static func item(_ it: Item, _ body: (String, JSONValue) -> JSONValue) -> Item {
        switch it {
        case .folder(var fo):
            fo.authentication = auth(fo.authentication, "auth/\(fo.id)", body)
            fo.environment = env(fo.environment, fo.confidentialKeys, "folder/\(fo.id)", body)
            fo.children = fo.children?.map { item($0, body) }
            return .folder(fo)
        case .request(var r):
            r.authentication = auth(r.authentication, "auth/\(r.id)", body)
            return .request(r)
        case .other:
            return it
        }
    }

    private static func auth(_ v: JSONValue?, _ prefix: String, _ body: (String, JSONValue) -> JSONValue) -> JSONValue? {
        guard case .object(let o)? = v else { return v }
        return .object(o.map { kv in
            guard authFields.contains(kv.key), case .string = kv.value else { return kv }
            return KeyVal(key: kv.key, value: body("\(prefix)/\(kv.key)", kv.value))
        })
    }

    private static func env(_ v: JSONValue?, _ confidential: [String]?, _ prefix: String, _ body: (String, JSONValue) -> JSONValue) -> JSONValue? {
        guard case .object(let o)? = v, let keys = confidential, !keys.isEmpty else { return v }
        let set = Set(keys)
        return .object(o.map { kv in
            set.contains(kv.key) ? KeyVal(key: kv.key, value: body("\(prefix)/\(kv.key)", kv.value)) : kv
        })
    }

    /// An imported file with every value sealed with a Vola key (`enc:vola:v1:…`) emptied wherever the app could
    /// ever open one: environment variables (all of them, confidential or not, since marking one confidential
    /// later would open it), authentication fields and cookies. Such a value in an imported file was copied from
    /// somewhere else: opening it with this Mac's key could hand the secret to whatever the file's requests point
    /// at. Returns how many were emptied. A sealed text anywhere else (a header, a URL) is never opened and a send
    /// carrying one is refused (`RequestBuilder.refuseLocked`).
    static func withoutSealed(_ file: CollectionFile) -> (file: CollectionFile, emptied: Int) {
        var n = 0
        func clean(_ v: JSONValue?) -> JSONValue? {
            guard let v else { return nil }
            switch v {
            case .string(let s) where SecretStore.hasSealedPrefix(s): n += 1; return .string("")
            case .array(let a): return .array(a.map { clean($0) ?? .null })
            case .object(let o): return .object(o.map { KeyVal(key: $0.key, value: clean($0.value) ?? .null) })
            default: return v
            }
        }
        func item(_ it: Item) -> Item {
            switch it {
            case .folder(var fo):
                fo.authentication = clean(fo.authentication); fo.environment = clean(fo.environment)
                fo.children = fo.children?.map(item)
                return .folder(fo)
            case .request(var r):
                r.authentication = clean(r.authentication)
                return .request(r)
            case .other: return it
            }
        }
        var f = file
        f.authentication = clean(f.authentication)
        if var e = f.environments {
            e.data = clean(e.data)
            e.subEnvironments = e.subEnvironments?.map { var s = $0; s.data = clean(s.data); return s }
            f.environments = e
        }
        f.collection = f.collection?.map(item)
        if let list = f.cookieJar?.cookies {
            f.cookieJar = CookieJar(cookies: list.filter { c in
                guard SecretStore.hasSealedPrefix(c.value) else { return true }
                n += 1; return false
            })
        }
        return (f, n)
    }

    /// The secret values the collection holds now, by key.
    static func extract(_ file: CollectionFile) -> [String: JSONValue] {
        var out: [String: JSONValue] = [:]
        _ = map(file) { key, v in if holds(v) { out[key] = v }; return v }
        return out
    }

    /// The collection as it may be shared: every secret replaced by an empty text, and no cookies.
    static func stripped(_ file: CollectionFile) -> CollectionFile {
        var f = map(file) { _, v in holds(v) ? empty : v }
        f.cookieJar = CookieJar()
        return f
    }

    /// Puts `values` back where the file has an empty place. A value present in the file always wins.
    static func filled(_ file: CollectionFile, from values: [String: JSONValue]) -> CollectionFile {
        guard !values.isEmpty else { return file }
        return map(file) { key, v in v == empty ? (values[key] ?? v) : v }
    }
}

/// The key that encrypts the secrets kept on disk. The app makes one the first time; Settings shows it and lets
/// the person replace it, so that their other Macs can use the same one and open the same secrets.
/// It lives in the app's own folder (0600), never in the data folder.
enum SecretKey {
    static let minimumLength = 16
    static var file: URL { Paths.support.appendingPathComponent("secrets.key") }

    /// 25 characters of a 32-letter alphabet without look-alikes: 125 bits, written in groups of five.
    static func generate() -> String {
        let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        var bytes = [UInt8](repeating: 0, count: 25)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let chars = bytes.map { alphabet[Int($0) & 31] }
        return stride(from: 0, to: 25, by: 5).map { String(chars[$0..<$0 + 5]) }.joined(separator: "-")
    }

    static func problem(_ key: String) -> String? {
        key.trimmingCharacters(in: .whitespacesAndNewlines).count < minimumLength
            ? String(format: L("La clave debe tener al menos %d caracteres."), minimumLength) : nil
    }

    /// What Settings shows while the key is hidden: one dot per character, at most 29 (the length of a generated key).
    static func masked(_ key: String) -> String { String(repeating: "•", count: min(key.count, 29)) }

    /// Shown instead of the real key by a read-only model (`--screenshot`, `--ui-demo`), so a picture never holds it.
    static let demo = "DEMO2-DEMO3-DEMO4-DEMO5-DEMO6"

    /// The key Settings works with: the saved one, or `demo` for a read-only model (which never reads the real one).
    static func forSettings(readOnly: Bool) -> String { readOnly ? demo : load() }

    /// The saved key; a new one is made (and saved) only when there is none.
    static func load() -> String {
        if let t = try? String(contentsOf: file, encoding: .utf8) {
            let k = t.trimmingCharacters(in: .whitespacesAndNewlines)
            if !k.isEmpty { return k }
        }
        let k = generate()
        try? save(k)
        return k
    }

    static func save(_ key: String) throws {
        let data = Data((key.trimmingCharacters(in: .whitespacesAndNewlines) + "\n").utf8)
        let fm = FileManager.default
        let tmp = file.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).tmp")
        guard fm.createFile(atPath: tmp.path, contents: data, attributes: [.posixPermissions: 0o600]) else { throw CocoaError(.fileWriteUnknown) }
        if fm.fileExists(atPath: file.path) { _ = try fm.replaceItemAt(file, withItemAt: tmp) } else { try fm.moveItem(at: tmp, to: file) }
    }
}

/// Where the secrets of each collection are kept, always encrypted with the key of `SecretKey`:
///
/// - `<data folder>/.secrets/<collection id>.enc`, one per collection, written on every save. The folder's
///   `.gitignore` leaves `.secrets/` out, so git never carries it; a synced folder (Drive, iCloud) does, and another
///   Mac with the same key opens it.
/// - With secrets kept apart ("team", the default) the collection file has an empty text where a secret was.
///   Otherwise ("personal") the file carries each secret as `enc:vola:v1:…`, so it can go anywhere, git included.
///
/// A value that the key does not open is never thrown away: it stays as it is until the right key is set.
enum SecretStore {
    struct Keys: Sendable { let enc: SymmetricKey; let mac: SymmetricKey }
    struct Config: Sendable { var separate = true; var keys: Keys?; var legacy: URL? }
    static let config = OSAllocatedUnfairLock(initialState: Config())
    static let inlinePrefix = "enc:vola:v1:"
    /// PBKDF2 salt of the key text. Fixed forever: never change it, not even if the app is renamed. Another value
    /// derives another key, and every secret already stored stops opening.
    static let keySalt = Data("vola.secrets.v1".utf8)

    /// A value this app sealed: `enc:vola:v1:<base64>`, and nothing else (Insomnia's tag is handled by `EncryptedValue`).
    static func hasSealedPrefix(_ s: String) -> Bool { s.hasPrefix(inlinePrefix) }
    static let folderName = ".secrets"

    struct Entry: Codable {
        var values: [String: JSONValue] = [:]
        var cookies: [Cookie]?
        var isEmpty: Bool { values.isEmpty && (cookies ?? []).isEmpty }
    }

    /// True when collection files are saved without their secrets ("team" mode).
    static var separate: Bool {
        get { config.withLock { $0.separate } }
        set { config.withLock { $0.separate = newValue } }
    }

    /// Deriving takes a moment on purpose (PBKDF2); it happens once per key.
    static func use(key: String) {
        let keys = derive(key, salt: keySalt)
        config.withLock { $0.keys = keys }
    }

    static func derive(_ key: String, salt: Data) -> Keys {
        let master = (try? SealedSecrets.derive(key.trimmingCharacters(in: .whitespacesAndNewlines), salt: salt, iterations: SealedSecrets.iterations))
            ?? SymmetricKey(size: .bits256)
        return Keys(enc: HKDF<SHA256>.deriveKey(inputKeyMaterial: master, info: Data("enc".utf8), outputByteCount: 32),
                    mac: HKDF<SHA256>.deriveKey(inputKeyMaterial: master, info: Data("nonce".utf8), outputByteCount: 32))
    }

    static var keys: Keys {
        if let k = config.withLock({ $0.keys }) { return k }
        use(key: SecretKey.load())
        return config.withLock { $0.keys! }
    }

    // MARK: one value inside a collection file

    private static func plain(_ v: JSONValue) -> Data {
        let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys]
        return (try? enc.encode([v])) ?? Data("[null]".utf8)
    }

    /// Same place and same value give the same text, so a save that changes nothing changes no file; the nonce
    /// comes from a keyed hash of both, and so is never reused for two different values.
    static func sealInline(_ v: JSONValue, slot: String) -> JSONValue {
        let k = keys, data = plain(v)
        let tag = HMAC<SHA256>.authenticationCode(for: Data(slot.utf8) + [0] + data, using: k.mac)
        guard let nonce = try? AES.GCM.Nonce(data: Data(tag.prefix(12))),
              let box = try? AES.GCM.seal(data, using: k.enc, nonce: nonce), let combined = box.combined else { return v }
        return .string(inlinePrefix + combined.base64EncodedString())
    }

    static func openInline(_ text: String) -> JSONValue? { openInline(text, with: keys) }

    static func openInline(_ text: String, with k: Keys) -> JSONValue? {
        guard hasSealedPrefix(text), let raw = Data(base64Encoded: String(text.dropFirst(inlinePrefix.count))),
              let box = try? AES.GCM.SealedBox(combined: raw), let data = try? AES.GCM.open(box, using: k.enc),
              let list = try? JSONDecoder().decode([JSONValue].self, from: data) else { return nil }
        return list.first
    }

    static func isSealed(_ v: JSONValue) -> Bool { if case .string(let s) = v { return hasSealedPrefix(s) }; return false }

    static func cookieSlot(_ c: Cookie) -> String { "cookie/\(c.domain ?? "")/\(c.path ?? "")/\(c.key)" }

    /// The collection as it is written to its file in the current mode.
    static func prepared(_ file: CollectionFile) -> CollectionFile {
        if separate { return Secrets.stripped(file) }
        var f = Secrets.map(file) { slot, v in Secrets.holds(v) && !isSealed(v) ? sealInline(v, slot: slot) : v }
        if let list = f.cookieJar?.cookies {
            f.cookieJar = CookieJar(cookies: list.map { c in
                guard !c.value.isEmpty, !c.value.hasPrefix("enc:") else { return c }
                var x = c
                if let t = sealInline(.string(c.value), slot: cookieSlot(c)).string { x.value = t }
                return x
            })
        }
        return f
    }

    // MARK: the file of a collection in `.secrets`

    /// A collection id comes from a file somebody else may have written: never let it choose the path (`SafeFileName`).
    static func safeName(_ id: String) -> String { SafeFileName.of(id) }

    static func folder(in dataFolder: URL) -> URL { dataFolder.appendingPathComponent(folderName, isDirectory: true) }
    static func url(_ id: String, in dataFolder: URL) -> URL { file(id, ".enc", in: dataFolder) }
    /// A file the key did not open when something new had to be written: kept beside, for when the right key comes.
    static func asideURL(_ id: String, in dataFolder: URL) -> URL { file(id, ".unreadable.enc", in: dataFolder) }
    /// `SafeFileName.of` only gives letters, digits, "_" and "-", so the checked URL is always there; the hash is
    /// a second line of defence that keeps the result inside the folder whatever happens to that rule.
    private static func file(_ id: String, _ suffix: String, in dataFolder: URL) -> URL {
        let dir = folder(in: dataFolder)
        return SafeFileName.url(id, suffix: suffix, in: dir) ?? dir.appendingPathComponent(SafeFileName.hashed(id) + suffix)
    }

    static func encoded(_ e: Entry) -> Data {
        let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys]
        return (try? enc.encode(e)) ?? Data()
    }

    /// nil when there is no file or the key does not open it.
    static func read(_ url: URL) -> Entry? {
        guard let raw = try? Data(contentsOf: url) else { return nil }
        return openEntry(raw, with: keys)
    }

    static func openEntry(_ raw: Data, with k: Keys) -> Entry? {
        guard let box = try? AES.GCM.SealedBox(combined: raw), let data = try? AES.GCM.open(box, using: k.enc) else { return nil }
        return try? JSONDecoder().decode(Entry.self, from: data)
    }

    static func entry(of file: CollectionFile) -> Entry {
        let cookies = file.cookieJar?.cookies ?? []
        return Entry(values: Secrets.extract(file), cookies: cookies.isEmpty ? nil : cookies)
    }

    /// Writes only when something changed. `keepUnreadable`: the collection was loaded without some of its secrets
    /// (other key), so a file the key does not open is put aside instead of being replaced.
    static func write(_ entry: Entry, id: String, dataFolder: URL, keepUnreadable: Bool) throws {
        let fm = FileManager.default
        let u = url(id, in: dataFolder), aside = asideURL(id, in: dataFolder)
        let exists = fm.fileExists(atPath: u.path)
        let current = exists ? read(u) : nil
        if entry.isEmpty {
            if exists, current != nil || !keepUnreadable { try fm.removeItem(at: u) }
            return
        }
        if let current, encoded(current) == encoded(entry) { return }
        try fm.createDirectory(at: folder(in: dataFolder), withIntermediateDirectories: true)
        ensureIgnored(in: dataFolder)
        if exists, current == nil, keepUnreadable, !fm.fileExists(atPath: aside.path) { try fm.moveItem(at: u, to: aside) }
        guard let combined = try AES.GCM.seal(encoded(entry), using: keys.enc).combined else { throw CocoaError(.fileWriteUnknown) }
        try combined.write(to: u, options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: u.path)
        // What was put aside has been read back with this key (see `restore`): it is in `entry` now.
        if fm.fileExists(atPath: aside.path), read(aside) != nil { try? fm.removeItem(at: aside) }
    }

    /// The data folder's `.gitignore` leaves `.secrets/` out. Made when missing; a line is added to an existing one.
    static func ensureIgnored(in dataFolder: URL) {
        let u = dataFolder.appendingPathComponent(".gitignore")
        let line = folderName + "/"
        refreshIgnoreHeader(in: dataFolder)
        if let text = try? String(contentsOf: u, encoding: .utf8) {
            let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            if lines.contains(where: { $0 == line || $0 == folderName || $0 == "/" + line || $0 == "/" + folderName }) { return }
            try? (text + (text.hasSuffix("\n") || text.isEmpty ? "" : "\n") + line + "\n").write(to: u, atomically: true, encoding: .utf8)
        } else if !FileManager.default.fileExists(atPath: u.path) {
            try? (ignoreHeader + "\n" + line + "\n").write(to: u, atomically: true, encoding: .utf8)
        }
    }

    /// The comment line the app writes above `.secrets/` in the data folder's `.gitignore`.
    static let ignoreHeader = "# Vola: " + ignoreHeaderText
    private static let ignoreHeaderText = "secrets of the collections (encrypted). Never commit them."

    /// True for a comment line in the app's own format, whatever app name it carries: `# <name>: secrets of the
    /// collections (encrypted). Never commit them.`, the name being 1-40 letters, digits or spaces.
    static func isIgnoreHeader(_ line: Substring) -> Bool {
        guard line.hasPrefix("# "), line.hasSuffix(": " + ignoreHeaderText) else { return false }
        let name = line.dropFirst(2).dropLast(ignoreHeaderText.count + 2)
        return (1...40).contains(name.count) && name.allSatisfy { $0.isLetter || $0.isNumber || $0 == " " }
    }

    /// An existing `.gitignore` gets the current comment in place of an earlier one the app wrote. Only lines in the
    /// app's own comment format change; every other line (the person's own patterns, `.secrets/`, blank lines, line
    /// endings) stays byte for byte, nothing is added or removed, and a missing file is not created.
    static func refreshIgnoreHeader(in dataFolder: URL) {
        let u = dataFolder.appendingPathComponent(".gitignore")
        guard let text = try? String(contentsOf: u, encoding: .utf8) else { return }
        var changed = false
        // Split on the scalar "\n" (Foundation, UTF-16): Swift's `split` keeps "\r\n" whole as one Character.
        let lines = text.components(separatedBy: "\n").map { raw -> String in
            let cr = raw.hasSuffix("\r"), line = cr ? Substring(raw.dropLast()) : Substring(raw)
            guard isIgnoreHeader(line), line != ignoreHeader else { return raw }
            changed = true
            return ignoreHeader + (cr ? "\r" : "")
        }
        if changed { try? lines.joined(separator: "\n").write(to: u, atomically: true, encoding: .utf8) }
    }

    /// What `FolderStore.load` does with a file just read: empty places and a missing cookie list come from
    /// `.secrets`, and values encrypted in the file are opened. `locked` counts what the key did not open.
    static func restore(_ file: CollectionFile, dataFolder: URL) -> (file: CollectionFile, locked: Int) {
        var f = file, locked = 0
        let fm = FileManager.default
        func fill(_ e: Entry) {
            f = Secrets.filled(f, from: e.values)
            if (f.cookieJar?.cookies ?? []).isEmpty, let c = e.cookies, !c.isEmpty { f.cookieJar = CookieJar(cookies: c) }
        }
        for u in [url(file.id, in: dataFolder), asideURL(file.id, in: dataFolder)] where fm.fileExists(atPath: u.path) {
            if let e = read(u) { fill(e) } else { locked += 1 }
        }
        // Written by an earlier build, in the app's own folder and in the clear: still read, never written.
        if let legacy = config.withLock({ $0.legacy }),
           let d = try? Data(contentsOf: (SafeFileName.url(file.id, suffix: ".json", in: legacy) ?? legacy.appendingPathComponent(SafeFileName.hashed(file.id) + ".json"))),
           let e = try? JSONDecoder().decode(Entry.self, from: d) { fill(e) }
        f = Secrets.map(f) { _, v in
            guard isSealed(v), let s = v.string else { return v }
            if let opened = openInline(s) { return opened }
            locked += 1
            return v
        }
        if let list = f.cookieJar?.cookies {
            f.cookieJar = CookieJar(cookies: list.map { c in
                guard hasSealedPrefix(c.value) else { return c }
                guard let opened = openInline(c.value)?.string else { locked += 1; return c }
                var x = c; x.value = opened
                return x
            })
        }
        return (f, locked)
    }
}

/// The `secrets` section of an exported collection: the secret values, encrypted with a password the person types
/// when exporting and whoever imports the file has to know.
/// AES-256-GCM; the key comes from the password with PBKDF2-HMAC-SHA256 and a random salt.
enum SealedSecrets {
    static let iterations = 600_000
    struct Failure: LocalizedError { let errorDescription: String? }

    static func seal(_ values: [String: JSONValue], password: String) throws -> JSONValue {
        var salt = Data(count: 16)
        let status = salt.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
        guard status == errSecSuccess else { throw Failure(errorDescription: L("No se pudo cifrar.")) }
        let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys]
        let box = try AES.GCM.seal(try enc.encode(values), using: try derive(password, salt: salt, iterations: iterations))
        guard let combined = box.combined else { throw Failure(errorDescription: L("No se pudo cifrar.")) }
        return .object([
            KeyVal(key: "cipher", value: .string("aes-256-gcm")),
            KeyVal(key: "kdf", value: .string("pbkdf2-hmac-sha256")),
            KeyVal(key: "iterations", value: .int(iterations)),
            KeyVal(key: "salt", value: .string(salt.base64EncodedString())),
            KeyVal(key: "data", value: .string(combined.base64EncodedString())),
        ])
    }

    static func open(_ sealed: JSONValue, password: String) throws -> [String: JSONValue] {
        var rounds = 0
        if case .int(let n)? = sealed["iterations"] { rounds = n }
        guard sealed["cipher"]?.string == "aes-256-gcm", sealed["kdf"]?.string == "pbkdf2-hmac-sha256",
              (10_000...10_000_000).contains(rounds),
              let salt = sealed["salt"]?.string.flatMap({ Data(base64Encoded: $0) }),
              let data = sealed["data"]?.string.flatMap({ Data(base64Encoded: $0) }),
              let box = try? AES.GCM.SealedBox(combined: data) else {
            throw Failure(errorDescription: L("La sección de secretos del archivo no se puede leer."))
        }
        guard let plain = try? AES.GCM.open(box, using: try derive(password, salt: salt, iterations: rounds)) else {
            throw Failure(errorDescription: L("Contraseña incorrecta."))
        }
        return try JSONDecoder().decode([String: JSONValue].self, from: plain)
    }

    static func derive(_ password: String, salt: Data, iterations: Int) throws -> SymmetricKey {
        var out = [UInt8](repeating: 0, count: 32)
        let pw = Array(password.precomposedStringWithCanonicalMapping.utf8)
        let status = salt.withUnsafeBytes { s in
            pw.withUnsafeBufferPointer { p in
                p.withMemoryRebound(to: CChar.self) { chars in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), chars.baseAddress, pw.count,
                                         s.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                         CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(iterations), &out, out.count)
                }
            }
        }
        guard status == kCCSuccess else { throw Failure(errorDescription: L("No se pudo cifrar.")) }
        return SymmetricKey(data: out)
    }
}
