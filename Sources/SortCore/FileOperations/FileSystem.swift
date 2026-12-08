import Darwin
import Foundation

/// Low-level, no-overwrite primitives. Every function refuses to replace an existing item.
public enum SafeFS {
    public enum MoveOutcome: Sendable { case renamed, copiedAndTrashed(trashPath: String?) }

    /// Atomic rename that fails if `dst` exists. Falls back to copy + verify + trash
    /// (never delete) when crossing volumes.
    public static func move(_ src: URL, to dst: URL, expectedHash: String?, isDirectory: Bool) throws -> MoveOutcome {
        if renamex_np(src.path, dst.path, UInt32(RENAME_EXCL)) == 0 { return .renamed }
        let err = errno
        switch err {
        case EEXIST: throw SortError.conflict(dst.lastPathComponent)
        case EXDEV:
            try copy(src, to: dst)
            try verifyCopy(src: src, dst: dst, expectedHash: expectedHash, isDirectory: isDirectory)
            var trashed: NSURL?
            try FileManager.default.trashItem(at: src, resultingItemURL: &trashed)
            return .copiedAndTrashed(trashPath: trashed?.path)
        case EACCES, EPERM: throw SortError.permissionDenied(src.deletingLastPathComponent().path)
        case ENOSPC: throw SortError.insufficientStorage
        case ENOENT: throw SortError.unreadableFile("source no longer exists")
        default: throw SortError.other(String(cString: strerror(err)))
        }
    }

    /// Copies a file or folder (recursively, preserving metadata) without overwriting.
    public static func copy(_ src: URL, to dst: URL) throws {
        if FileManager.default.fileExists(atPath: dst.path) { throw SortError.conflict(dst.lastPathComponent) }
        let flags = copyfile_flags_t(COPYFILE_ALL | COPYFILE_RECURSIVE | COPYFILE_EXCL | COPYFILE_NOFOLLOW_SRC)
        if copyfile(src.path, dst.path, nil, flags) != 0 {
            let err = errno
            // Remove our partial copy only (it is ours: EXCL guaranteed nothing was there).
            if err != EEXIST { try? FileManager.default.removeItem(at: dst) }
            switch err {
            case EEXIST: throw SortError.conflict(dst.lastPathComponent)
            case ENOSPC: throw SortError.insufficientStorage
            case EACCES, EPERM: throw SortError.permissionDenied(dst.deletingLastPathComponent().path)
            default: throw SortError.other(String(cString: strerror(err)))
            }
        }
    }

    static func verifyCopy(src: URL, dst: URL, expectedHash: String?, isDirectory: Bool) throws {
        if isDirectory {
            let a = DiscoveryService.manifestHash(src).0, b = DiscoveryService.manifestHash(dst).0
            guard a == b else {
                try? FileManager.default.trashItem(at: dst, resultingItemURL: nil)
                throw SortError.other("copy verification failed")
            }
            return
        }
        let hash = try Hashing.sha256(of: dst)
        let expected = try expectedHash ?? Hashing.sha256(of: src)
        guard hash == expected else {
            try? FileManager.default.trashItem(at: dst, resultingItemURL: nil)
            throw SortError.other("copy verification failed")
        }
    }

    /// Creates one directory level; returns false if it already existed.
    public static func makeDirectory(_ url: URL) throws -> Bool {
        if mkdir(url.path, 0o755) == 0 { return true }
        let err = errno
        if err == EEXIST {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue { return false }
            throw SortError.conflict(url.lastPathComponent)
        }
        if err == EACCES || err == EPERM { throw SortError.permissionDenied(url.deletingLastPathComponent().path) }
        throw SortError.other(String(cString: strerror(err)))
    }

    /// Removes a directory only if it is empty (ignoring .DS_Store).
    @discardableResult
    public static func removeDirectoryIfEmpty(_ url: URL) -> Bool {
        let fm = FileManager.default
        guard let children = try? fm.contentsOfDirectory(atPath: url.path) else { return false }
        if children == [".DS_Store"] { try? fm.removeItem(at: url.appendingPathComponent(".DS_Store")) }
        else if !children.isEmpty { return false }
        return rmdir(url.path) == 0
    }

    public static func attributes(_ url: URL) -> (size: Int64, mtime: Double)? {
        guard let v = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isDirectoryKey]) else { return nil }
        if v.isDirectory == true {
            return (DiscoveryService.manifestHash(url).0, v.contentModificationDate?.timeIntervalSince1970 ?? 0)
        }
        return (Int64(v.fileSize ?? 0), v.contentModificationDate?.timeIntervalSince1970 ?? 0)
    }
}
