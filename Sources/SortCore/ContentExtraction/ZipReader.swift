import Compression
import Foundation

/// Read-only ZIP reader for extracting small XML parts of Office/iWork files and
/// listing archives. Never writes to disk; every size is bounded to defeat zip bombs.
public struct ZipReader {
    public struct Entry: Sendable, Hashable {
        public let name: String
        public let method: UInt16
        public let compressedSize: UInt64
        public let uncompressedSize: UInt64
        public let localHeaderOffset: UInt64
        public let isEncrypted: Bool
        public var isDirectory: Bool { name.hasSuffix("/") }
    }

    public enum ZipError: Error { case notZip, corrupt, tooLarge, encrypted, unsupported }

    public static let maxEntries = 20_000
    public static let maxEntryBytes = 8 << 20   // 8 MB uncompressed per entry
    public static let maxRatio: UInt64 = 200     // compression-ratio guard

    private let handle: FileHandle
    private let fileSize: UInt64
    public let entries: [Entry]

    public init(url: URL) throws {
        handle = try FileHandle(forReadingFrom: url)
        fileSize = try handle.seekToEnd()
        entries = try Self.readCentralDirectory(handle: handle, fileSize: fileSize)
    }

    public func close() { try? handle.close() }

    public func entry(named name: String) -> Entry? { entries.first { $0.name == name } }

    public func data(for entry: Entry, limit: Int = maxEntryBytes) throws -> Data {
        if entry.isEncrypted { throw ZipError.encrypted }
        guard entry.uncompressedSize <= UInt64(limit) else { throw ZipError.tooLarge }
        if entry.compressedSize > 0, entry.uncompressedSize / max(entry.compressedSize, 1) > Self.maxRatio {
            throw ZipError.tooLarge
        }
        try handle.seek(toOffset: entry.localHeaderOffset)
        guard let header = try handle.read(upToCount: 30), header.count == 30, header.u32(0) == 0x04034b50 else {
            throw ZipError.corrupt
        }
        let nameLen = UInt64(header.u16(26)), extraLen = UInt64(header.u16(28))
        let dataStart = entry.localHeaderOffset + 30 + nameLen + extraLen
        guard dataStart + entry.compressedSize <= fileSize else { throw ZipError.corrupt }
        try handle.seek(toOffset: dataStart)
        guard let compressed = try handle.read(upToCount: Int(entry.compressedSize)) else { throw ZipError.corrupt }
        switch entry.method {
        case 0: return compressed
        case 8: return try Self.inflate(compressed, expected: Int(entry.uncompressedSize))
        default: throw ZipError.unsupported
        }
    }

    public func text(named name: String, limit: Int = maxEntryBytes) -> String? {
        guard let e = entry(named: name), let d = try? data(for: e, limit: limit) else { return nil }
        return String(decoding: d, as: UTF8.self)
    }

    // MARK: - Parsing

    private static func readCentralDirectory(handle: FileHandle, fileSize: UInt64) throws -> [Entry] {
        guard fileSize >= 22 else { throw ZipError.notZip }
        let tailLen = UInt64(min(fileSize, 65_557))
        try handle.seek(toOffset: fileSize - tailLen)
        guard let tail = try handle.read(upToCount: Int(tailLen)) else { throw ZipError.notZip }
        var eocd: Int?
        var i = tail.count - 22
        while i >= 0 {
            if tail.u32(i) == 0x06054b50 { eocd = i; break }
            i -= 1
        }
        guard let e = eocd else { throw ZipError.notZip }
        var count = UInt64(tail.u16(e + 10))
        var cdSize = UInt64(tail.u32(e + 12))
        var cdOffset = UInt64(tail.u32(e + 16))
        // ZIP64 end of central directory locator sits 20 bytes before EOCD.
        if (cdOffset == 0xFFFF_FFFF || count == 0xFFFF) && e >= 20, tail.u32(e - 20) == 0x07064b50 {
            let zip64Offset = tail.u64(e - 20 + 8)
            try handle.seek(toOffset: zip64Offset)
            if let z = try handle.read(upToCount: 56), z.count == 56, z.u32(0) == 0x06064b50 {
                count = z.u64(32); cdSize = z.u64(40); cdOffset = z.u64(48)
            }
        }
        guard count <= UInt64(maxEntries), cdOffset + cdSize <= fileSize, cdSize < 64 << 20 else { throw ZipError.tooLarge }
        try handle.seek(toOffset: cdOffset)
        guard let cd = try handle.read(upToCount: Int(cdSize)) else { throw ZipError.corrupt }

        var entries: [Entry] = []
        var p = 0
        for _ in 0..<count {
            guard p + 46 <= cd.count, cd.u32(p) == 0x02014b50 else { throw ZipError.corrupt }
            let flags = cd.u16(p + 8)
            let method = cd.u16(p + 10)
            var csize = UInt64(cd.u32(p + 20))
            var usize = UInt64(cd.u32(p + 24))
            let nameLen = Int(cd.u16(p + 28)), extraLen = Int(cd.u16(p + 30)), commentLen = Int(cd.u16(p + 32))
            var offset = UInt64(cd.u32(p + 42))
            guard p + 46 + nameLen + extraLen + commentLen <= cd.count else { throw ZipError.corrupt }
            let nameData = cd.subdata(in: (p + 46)..<(p + 46 + nameLen))
            let name = String(data: nameData, encoding: .utf8) ?? String(decoding: nameData, as: UTF8.self)
            // ZIP64 extra field
            var x = p + 46 + nameLen
            let xEnd = x + extraLen
            while x + 4 <= xEnd {
                let id = cd.u16(x), size = Int(cd.u16(x + 2))
                if id == 0x0001 {
                    var q = x + 4
                    if usize == 0xFFFF_FFFF, q + 8 <= xEnd { usize = cd.u64(q); q += 8 }
                    if csize == 0xFFFF_FFFF, q + 8 <= xEnd { csize = cd.u64(q); q += 8 }
                    if offset == 0xFFFF_FFFF, q + 8 <= xEnd { offset = cd.u64(q) }
                }
                x += 4 + size
            }
            entries.append(Entry(name: name, method: method, compressedSize: csize, uncompressedSize: usize,
                                 localHeaderOffset: offset, isEncrypted: flags & 1 == 1))
            p += 46 + nameLen + extraLen + commentLen
        }
        return entries
    }

    private static func inflate(_ data: Data, expected: Int) throws -> Data {
        if expected == 0 { return Data() }
        var out = Data(count: expected)
        let written = out.withUnsafeMutableBytes { dst -> Int in
            data.withUnsafeBytes { src -> Int in
                compression_decode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, expected,
                                          src.bindMemory(to: UInt8.self).baseAddress!, data.count,
                                          nil, COMPRESSION_ZLIB)
            }
        }
        guard written > 0 else { throw ZipError.corrupt }
        out.count = written
        return out
    }
}

extension Data {
    func u16(_ o: Int) -> UInt16 {
        UInt16(self[startIndex + o]) | UInt16(self[startIndex + o + 1]) << 8
    }
    func u32(_ o: Int) -> UInt32 {
        UInt32(u16(o)) | UInt32(u16(o + 2)) << 16
    }
    func u64(_ o: Int) -> UInt64 {
        UInt64(u32(o)) | UInt64(u32(o + 4)) << 32
    }
}
