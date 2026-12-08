import Foundation

/// Validates every path that comes from outside Sort's own code (model output,
/// user edits, dropped files) before any filesystem operation uses it.
public enum PathGuard {
    public static let maxDepth = 6
    public static let maxComponentBytes = 255

    private static let invisibleScalars: Set<UInt32> = [
        0x200B, 0x200C, 0x200D, 0x2060, 0xFEFF,                 // zero-width
        0x202A, 0x202B, 0x202C, 0x202D, 0x202E,                 // bidi embedding/override
        0x2066, 0x2067, 0x2068, 0x2069, 0x200E, 0x200F,         // bidi isolates/marks
    ]

    /// Cleans one folder or file-name component. Returns nil when nothing usable remains.
    public static func sanitizeComponent(_ raw: String) -> String? {
        let nfc = raw.precomposedStringWithCanonicalMapping
        var scalars = String.UnicodeScalarView()
        for s in nfc.unicodeScalars {
            if s.properties.generalCategory == .control || invisibleScalars.contains(s.value) { continue }
            switch s {
            case "/", ":", "\\": scalars.append("-")
            default: scalars.append(s)
            }
        }
        var name = String(scalars).trimmingCharacters(in: .whitespacesAndNewlines)
        while name.hasPrefix(".") { name.removeFirst() }
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty || name == "." || name == ".." { return nil }
        while name.utf8.count > maxComponentBytes { name.removeLast() }
        return name
    }

    /// Parses a model-proposed relative path. Rejects absolute paths, home
    /// references and parent traversal outright instead of trying to repair them.
    public static func relativeComponents(_ path: String, maxDepth: Int = maxDepth) throws -> [String] {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("/") || trimmed.hasPrefix("~") || trimmed.hasPrefix("\\") {
            throw SortError.pathRejected("absolute path: \(trimmed)")
        }
        let raw = trimmed.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        if raw.contains(where: { $0.trimmingCharacters(in: .whitespaces) == ".." }) {
            throw SortError.pathRejected("parent traversal: \(trimmed)")
        }
        let parts = raw.filter { $0 != "." }.compactMap(sanitizeComponent)
        if parts.count > maxDepth {
            throw SortError.pathRejected("too deep (\(parts.count) levels): \(trimmed)")
        }
        return parts
    }

    /// Joins components under a root and proves the result stays inside the root,
    /// even when existing intermediate folders are symbolic links.
    public static func resolve(_ components: [String], under root: URL) throws -> URL {
        var url = root
        for c in components {
            guard let clean = sanitizeComponent(c), clean == c else {
                throw SortError.pathRejected("unsafe component: \(c)")
            }
            url.appendPathComponent(c, isDirectory: true)
        }
        // Walk existing ancestors; any symlink among them must still resolve inside root.
        var probe = url
        while probe.path.count > root.path.count {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: probe.path, isDirectory: &isDir) {
                if !probe.isContained(in: root) {
                    throw SortError.pathRejected("escapes destination via link: \(probe.path)")
                }
                break
            }
            probe.deleteLastPathComponent()
        }
        if !url.standardizedFileURL.path.hasPrefix(root.standardizedFileURL.path) {
            throw SortError.pathRejected("outside destination")
        }
        return url
    }

    /// Produces a safe filename from a model suggestion, always keeping the original extension.
    public static func fileName(suggested: String?, original: String) -> String {
        let ext = (original as NSString).pathExtension
        guard let suggested, var base = sanitizeComponent(suggested) else { return original }
        let suggestedExt = (base as NSString).pathExtension
        if !suggestedExt.isEmpty, suggestedExt.lowercased() == ext.lowercased() {
            base = (base as NSString).deletingPathExtension
        }
        base = base.trimmingCharacters(in: .whitespaces)
        if base.isEmpty { return original }
        let candidate = ext.isEmpty ? base : "\(base).\(ext)"
        return sanitizeComponent(candidate) ?? original
    }

    /// Locations Sort must never reorganize or write into.
    public static func isProtectedLocation(_ url: URL) -> Bool {
        let path = url.canonicalPath
        let home = FileManager.default.homeDirectoryForCurrentUser.canonicalPath
        let blocked = ["/System", "/Library", "/bin", "/sbin", "/usr", "/private", "/etc", "/var",
                       "/Applications", "/opt", "/cores", "/Volumes/Recovery"]
        if blocked.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) {
            // Allow per-user temp dirs used by tests (/private/var/folders, /private/tmp).
            if path.hasPrefix("/private/var/folders/") || path.hasPrefix("/private/tmp/") { return false }
            return true
        }
        let homeBlocked = ["Library", ".Trash", ".ssh", ".gnupg", ".config"]
        if homeBlocked.contains(where: { path == home + "/" + $0 || path.hasPrefix(home + "/" + $0 + "/") }) {
            return true
        }
        if path == home || path == "/" { return true }
        return false
    }
}
