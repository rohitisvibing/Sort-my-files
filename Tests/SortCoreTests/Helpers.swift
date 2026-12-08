import Foundation
@testable import SortCore

/// Isolated scratch folder per test; never touches real user files.
final class TempDir {
    let url: URL

    init() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("SortTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        url = base.resolvingSymlinksInPath()
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    @discardableResult
    func file(_ path: String, _ contents: String = "hello") throws -> URL {
        let u = url.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: u)
        return u
    }

    @discardableResult
    func dir(_ path: String) throws -> URL {
        let u = url.appendingPathComponent(path, isDirectory: true)
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: url.appendingPathComponent(path).path)
    }

    func read(_ path: String) -> String? {
        try? String(contentsOf: url.appendingPathComponent(path), encoding: .utf8)
    }
}

func makeEnv() throws -> SortEnvironment {
    SortEnvironment(db: try Database(url: nil), keychain: Keychain(service: "app.sort.tests.\(UUID().uuidString)"))
}

func item(_ url: URL, root: URL? = nil) throws -> DiscoveredItem {
    switch DiscoveryService.describe(url, unit: nil, dropRoot: root ?? url.deletingLastPathComponent()) {
    case .success(let i): return i
    case .failure(let s): throw SortError.other(s.reason)
    }
}

func card(for item: DiscoveredItem, created: Date? = nil) -> FileCard {
    FileCard(itemID: item.id, fileName: item.name, typeIdentifier: item.typeIdentifier, typeDescription: "File",
             size: item.size, created: created ?? item.created, modified: item.modified, textExcerpt: "sample")
}

func proposal(_ item: DiscoveredItem, path: String, category: String? = nil, confidence: Double = 0.95,
              review: Bool = false, name: String? = nil) -> ClassificationProposal {
    ClassificationProposal(fileID: item.id, originalName: item.name, suggestedName: name, description: "",
                           category: category ?? (path.split(separator: "/").first.map(String.init) ?? path),
                           destinationPath: path, confidence: confidence, reasoningSummary: "test", requiresReview: review)
}

func run(_ executable: String, _ args: [String], cwd: URL? = nil) throws {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: executable)
    p.arguments = args
    if let cwd { p.currentDirectoryURL = cwd }
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    try p.run()
    p.waitUntilExit()
}

/// Mock HTTP layer for Gemini tests.
final class MockURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) -> (Int, [String: String], Data))?
    nonisolated(unsafe) static var requests: [URLRequest] = []
    static let lock = NSLock()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        var req = request
        if req.httpBody == nil, let stream = req.httpBodyStream {
            stream.open()
            var data = Data()
            var buf = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let n = stream.read(&buf, maxLength: buf.count)
                if n <= 0 { break }
                data.append(buf, count: n)
            }
            req.httpBody = data
        }
        Self.requests.append(req)
        let (status, headers, body) = Self.handler?(req) ?? (500, [:], Data())
        Self.lock.unlock()
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        return URLSession(configuration: config)
    }
}
