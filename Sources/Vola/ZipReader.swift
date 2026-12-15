import Foundation
import Compression

/// The files of a .zip, read from memory: nothing is written to disk, so an entry's name is only ever a key to look
/// up, never a path. Enough of the format for the archives apps export: entries stored or deflated, no encryption,
/// no ZIP64, one disk. Sizes come from the central directory and are bounded before anything is inflated.
struct ZipReader {
    struct Failure: Error {}

    struct Entry {
        let method: Int, compressedSize: Int, size: Int, localOffset: Int
    }

    /// Entries an archive may hold, and the bytes one of them may inflate to.
    static let maxEntries = 10_000

    private let bytes: [UInt8]
    private(set) var entries: [String: Entry] = [:]

    static func isZip(_ data: Data) -> Bool {
        data.count >= 4 && data[data.startIndex] == 0x50 && data[data.startIndex + 1] == 0x4B
            && [(3, 4), (5, 6)].contains { data[data.startIndex + 2] == $0.0 && data[data.startIndex + 3] == $0.1 }
    }

    private func u16(_ i: Int) -> Int { Int(bytes[i]) | Int(bytes[i + 1]) << 8 }
    private func u32(_ i: Int) -> Int { u16(i) | u16(i + 2) << 16 }

    init(_ data: Data) throws {
        bytes = [UInt8](data)
        let n = bytes.count
        guard n >= 22 else { throw Failure() }
        // End of central directory: the last `PK\5\6`, at most a comment (65535 bytes) from the end.
        var end = -1
        var i = n - 22
        let lowest = max(0, n - 22 - 65_535)
        while i >= lowest {
            if bytes[i] == 0x50, bytes[i + 1] == 0x4B, bytes[i + 2] == 5, bytes[i + 3] == 6 { end = i; break }
            i -= 1
        }
        guard end >= 0 else { throw Failure() }
        let count = u16(end + 10), size = u32(end + 12), start = u32(end + 16)
        // 0xFFFF / 0xFFFFFFFF: the real numbers are in a ZIP64 record, which is not read.
        guard count != 0xFFFF, size != 0xFFFF_FFFF, start != 0xFFFF_FFFF, count <= Self.maxEntries,
              start <= n, size <= n - start else { throw Failure() }
        var p = start
        for _ in 0..<count {
            guard p + 46 <= n, u32(p) == 0x0201_4B50 else { throw Failure() }
            let flags = u16(p + 8), nameLength = u16(p + 28), extra = u16(p + 30), comment = u16(p + 32)
            guard flags & 1 == 0, p + 46 + nameLength <= n else { throw Failure() }      // bit 0: encrypted
            let entry = Entry(method: u16(p + 10), compressedSize: u32(p + 20), size: u32(p + 24), localOffset: u32(p + 42))
            guard entry.compressedSize != 0xFFFF_FFFF, entry.size != 0xFFFF_FFFF, entry.localOffset != 0xFFFF_FFFF else { throw Failure() }
            if let name = String(bytes: bytes[(p + 46)..<(p + 46 + nameLength)], encoding: .utf8), entries[name] == nil { entries[name] = entry }
            p += 46 + nameLength + extra + comment
        }
    }

    /// The contents of the entry with exactly this name; nil when the archive has none. Throws for an entry that is
    /// larger than `limit`, compressed in another way, or does not inflate to the size the directory states.
    func data(_ name: String, limit: Int) throws -> Data? {
        guard let e = entries[name] else { return nil }
        let n = bytes.count
        guard e.size <= limit, e.localOffset + 30 <= n, u32(e.localOffset) == 0x0403_4B50 else { throw Failure() }
        let from = e.localOffset + 30 + u16(e.localOffset + 26) + u16(e.localOffset + 28)
        guard from <= n, e.compressedSize <= n - from else { throw Failure() }
        switch e.method {
        case 0:
            guard e.compressedSize == e.size else { throw Failure() }
            return Data(bytes[from..<(from + e.size)])
        case 8:
            if e.size == 0 { return Data() }
            var out = [UInt8](repeating: 0, count: e.size)
            let written = bytes.withUnsafeBufferPointer { src -> Int in
                guard let base = src.baseAddress else { return 0 }
                return compression_decode_buffer(&out, e.size, base + from, e.compressedSize, nil, COMPRESSION_ZLIB)
            }
            guard written == e.size else { throw Failure() }
            return Data(out)
        default:
            throw Failure()
        }
    }
}
