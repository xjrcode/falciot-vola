import CryptoKit
import Foundation

/// The hashes the app knows, and their HMAC: used by the Utilities window, the `hash` tag of the templates and the
/// signature of a JWT.
enum DigestAlgorithm: String, CaseIterable, Sendable {
    case md5 = "MD5", sha1 = "SHA-1", sha256 = "SHA-256", sha384 = "SHA-384", sha512 = "SHA-512"

    /// Bytes of its result.
    var size: Int {
        switch self {
        case .md5: 16
        case .sha1: 20
        case .sha256: 32
        case .sha384: 48
        case .sha512: 64
        }
    }

    func hash(_ data: Data) -> Data {
        switch self {
        case .md5: Data(Insecure.MD5.hash(data: data))
        case .sha1: Data(Insecure.SHA1.hash(data: data))
        case .sha256: Data(SHA256.hash(data: data))
        case .sha384: Data(SHA384.hash(data: data))
        case .sha512: Data(SHA512.hash(data: data))
        }
    }

    func mac(_ data: Data, key: Data) -> Data {
        let key = SymmetricKey(data: key)
        return switch self {
        case .md5: Data(HMAC<Insecure.MD5>.authenticationCode(for: data, using: key))
        case .sha1: Data(HMAC<Insecure.SHA1>.authenticationCode(for: data, using: key))
        case .sha256: Data(HMAC<SHA256>.authenticationCode(for: data, using: key))
        case .sha384: Data(HMAC<SHA384>.authenticationCode(for: data, using: key))
        case .sha512: Data(HMAC<SHA512>.authenticationCode(for: data, using: key))
        }
    }
}

/// One text or file under every algorithm.
struct Digests: Equatable, Sendable {
    var values: [DigestAlgorithm: Data]
    /// How many bytes were read.
    var count: Int64

    static func hashes(of data: Data) -> Digests {
        Digests(values: Dictionary(uniqueKeysWithValues: DigestAlgorithm.allCases.map { ($0, $0.hash(data)) }), count: Int64(data.count))
    }

    static func macs(of data: Data, key: Data) -> Digests {
        Digests(values: Dictionary(uniqueKeysWithValues: DigestAlgorithm.allCases.map { ($0, $0.mac(data, key: key)) }), count: Int64(data.count))
    }

    /// A file, read once and in pieces: its size does not matter to the memory. Stops when its task is cancelled.
    /// `progress` is told the bytes read and those of the file, from before the first piece.
    static func hashes(ofFile url: URL, piece: Int = 4 << 20, progress: (_ read: Int64, _ size: Int64) -> Void = { _, _ in }) throws -> Digests {
        let url = url.resolvingSymlinksInPath()
        // Only a file: a folder has no bytes, and a pipe would never end.
        let about = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard about.isRegularFile == true else { throw ConversionError(L("Elige un archivo, no una carpeta")) }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var md5 = Insecure.MD5(), sha1 = Insecure.SHA1(), sha256 = SHA256(), sha384 = SHA384(), sha512 = SHA512()
        let size = Int64(about.fileSize ?? 0)
        var count: Int64 = 0
        progress(0, size)
        while true {
            try Task.checkCancellation()
            let more = try autoreleasepool {
                guard let d = try file.read(upToCount: piece), !d.isEmpty else { return false }
                md5.update(data: d); sha1.update(data: d); sha256.update(data: d); sha384.update(data: d); sha512.update(data: d)
                count += Int64(d.count)
                return true
            }
            guard more else { break }
            progress(count, size)
        }
        return Digests(values: [.md5: Data(md5.finalize()), .sha1: Data(sha1.finalize()), .sha256: Data(sha256.finalize()),
                                .sha384: Data(sha384.finalize()), .sha512: Data(sha512.finalize())], count: count)
    }

    // MARK: Compared with one that was given

    /// Compared in full, whatever differs first.
    static func same(_ a: Data, _ b: Data) -> Bool {
        a.count == b.count && zip(a, b).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }

    enum Comparison: Equatable, Sendable {
        case none
        /// The text is no hash: neither hexadecimal nor Base64 of a length that one has.
        case unreadable
        case matches(DigestAlgorithm)
        /// It is another, as long as those of this algorithm.
        case differs(DigestAlgorithm)
    }

    /// Which of these `text` is. It is taken as it comes: in hexadecimal, Base64 or Base64URL, alone, after a prefix
    /// (`sha256=`, `sha256:`, `v1=`), or in a line with a file's name or a header's.
    func compare(_ text: String) -> Comparison {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .none }
        let given = Self.read(text)
        for g in given {
            if let hit = DigestAlgorithm.allCases.first(where: { a in values[a].map { Self.same($0, g) } ?? false }) { return .matches(hit) }
        }
        guard let first = given.first, let kind = DigestAlgorithm.allCases.first(where: { $0.size == first.count }) else { return .unreadable }
        return .differs(kind)
    }

    /// What in `text` may be a hash, in order: the bytes of each of its words that has the length of one.
    static func read(_ text: String) -> [Data] {
        let sizes = Set(DigestAlgorithm.allCases.map(\.size))
        // `name=` (what follows is not the padding of a Base64), or the name of an algorithm and `:` or `-`.
        let prefix = /^(?:[A-Za-z0-9_-]{1,24}=(?!=|$)|(?i:hmac-)?(?i:md5|sha-?(?:1|256|384|512))[:-])/
        return text.split { $0.isWhitespace || $0 == "," || $0 == ";" || $0 == "\"" || $0 == "'" }.flatMap { word -> [Data] in
            let w = String(word.replacing(prefix, with: "", maxReplacements: 1))
            // 32 hexadecimal digits are Base64 too: hexadecimal goes first.
            return [try? HexText.decode(w), try? Base64Text.decode(w)].compactMap { $0 }.filter { sizes.contains($0.count) }
        }
    }
}

/// How the bytes of a hash, a key or a random secret are written.
enum ByteEncoding: String, CaseIterable, Sendable {
    case hex = "Hexadecimal", base64 = "Base64", base64URL = "Base64URL"

    func encode(_ d: Data) -> String {
        switch self {
        case .hex: HexText.encode(d)
        case .base64: Base64Text.encode(d, urlSafe: false, padding: true)
        case .base64URL: Base64Text.encode(d, urlSafe: true, padding: false)
        }
    }
}
