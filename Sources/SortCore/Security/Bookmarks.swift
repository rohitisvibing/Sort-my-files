import Foundation

/// Persists user-chosen folders as bookmarks so access survives moves/renames and
/// keeps working if the app is ever sandboxed.
public enum Bookmarks {
    public static func make(for url: URL) throws -> Data {
        try url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    public static func makeOrPlain(for url: URL) -> Data? {
        (try? make(for: url)) ?? (try? url.bookmarkData())
    }

    /// Resolves a bookmark; returns the URL and whether the bookmark should be refreshed.
    public static func resolve(_ data: Data) -> (url: URL, stale: Bool)? {
        var stale = false
        if let url = try? URL(resolvingBookmarkData: data, options: [.withSecurityScope],
                              relativeTo: nil, bookmarkDataIsStale: &stale) {
            return (url, stale)
        }
        if let url = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil,
                              bookmarkDataIsStale: &stale) {
            return (url, stale)
        }
        return nil
    }

    /// Runs `body` with security-scoped access when the URL carries a scope.
    public static func withAccess<T>(to url: URL, _ body: () throws -> T) rethrows -> T {
        let started = url.startAccessingSecurityScopedResource()
        defer { if started { url.stopAccessingSecurityScopedResource() } }
        return try body()
    }
}
