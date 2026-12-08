import CryptoKit
import Foundation
import os

public enum AppPaths {
    /// ~/Library/Application Support/Sort (overridable for tests).
    public static func supportDirectory() throws -> URL {
        if let override = ProcessInfo.processInfo.environment["SORT_SUPPORT_DIR"] {
            let url = URL(fileURLWithPath: override, isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: true)
        let url = base.appendingPathComponent("Sort", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

/// Logging that never records file contents or secrets. Paths are logged as
/// private so they are redacted in system logs unless explicitly unlocked.
public enum Log {
    public static let pipeline = Logger(subsystem: "app.sort.Sort", category: "pipeline")
    public static let gemini = Logger(subsystem: "app.sort.Sort", category: "gemini")
    public static let files = Logger(subsystem: "app.sort.Sort", category: "files")
    public static let ui = Logger(subsystem: "app.sort.Sort", category: "ui")
}

public enum Redactor {
    /// Removes anything that looks like an API key or bearer token from a string.
    public static func redact(_ text: String) -> String {
        var out = text
        let patterns = [
            #"AIza[0-9A-Za-z_\-]{20,}"#,              // Google API keys
            #"(?i)(x-goog-api-key|key|token|authorization)\s*[:=]\s*[^\s&"']+"#,
            #"ya29\.[0-9A-Za-z_\-\.]+"#,                // OAuth access tokens
        ]
        for p in patterns {
            if let re = try? NSRegularExpression(pattern: p) {
                out = re.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out),
                                                  withTemplate: "[redacted]")
            }
        }
        return out
    }
}

public enum Hashing {
    /// Streams a file through SHA-256 in 1 MB chunks.
    public static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 1 << 20) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().hexString
    }

    public static func sha256(_ string: String) -> String {
        SHA256.hash(data: Data(string.utf8)).hexString
    }

    public static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).hexString
    }
}

extension Sequence where Element == UInt8 {
    var hexString: String { map { String(format: "%02x", $0) }.joined() }
}

extension SHA256Digest {
    var hexString: String { Array(self).hexString }
}

public extension URL {
    /// Real path (via realpath(3)) of the deepest existing ancestor plus the
    /// not-yet-existing remainder. Unlike `resolvingSymlinksInPath`, this keeps
    /// `/private` so `/var/…` and `/private/var/…` compare equal.
    var canonicalPath: String {
        var existing = standardizedFileURL.path
        var tail: [String] = []
        while !FileManager.default.fileExists(atPath: existing) && existing != "/" {
            tail.insert((existing as NSString).lastPathComponent, at: 0)
            existing = (existing as NSString).deletingLastPathComponent
        }
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        let base = realpath(existing, &buffer) != nil
            ? String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self) : existing
        return tail.reduce(base) { ($0 as NSString).appendingPathComponent($1) }
    }

    func isContained(in root: URL) -> Bool {
        let r = root.canonicalPath
        let p = canonicalPath
        return p == r || p.hasPrefix(r.hasSuffix("/") ? r : r + "/")
    }
}

public extension Date {
    static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
}

extension ISO8601DateFormatter: @retroactive @unchecked Sendable {}
