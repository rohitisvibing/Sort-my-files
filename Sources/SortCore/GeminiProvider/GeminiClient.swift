import Foundation

public struct GeminiFile: Codable, Sendable {
    public var name: String
    public var uri: String?
    public var mimeType: String?
    public var state: String?
}

public struct GeminiUsage: Sendable {
    public var promptTokens: Int
    public var outputTokens: Int
}

/// Plain REST client. The API key travels only in the `x-goog-api-key` header.
public struct GeminiClient: Sendable {
    public static let defaultBase = URL(string: "https://generativelanguage.googleapis.com")!

    let apiKey: String
    let base: URL
    let session: URLSession
    let maxAttempts: Int
    let baseDelay: Double

    public init(apiKey: String, base: URL = defaultBase, session: URLSession = .shared,
                maxAttempts: Int = 4, baseDelay: Double = 1.0) {
        self.apiKey = apiKey
        self.base = base
        self.session = session
        self.maxAttempts = maxAttempts
        self.baseDelay = baseDelay
    }

    // MARK: Decisions

    /// `POST v1beta/decisions`: typed questions over multimodal input, answered with
    /// probabilities. Generates no text, so only input tokens are billed.
    public func decide(body: JSONValue) async throws -> (JSONValue, GeminiUsage) {
        var req = request(base.appendingPathComponent("v1beta/decisions"), method: "POST")
        req.httpBody = try JSONEncoder().encode(body)
        req.timeoutInterval = 180
        let data = try await send(req)
        let json = try JSONDecoder().decode(JSONValue.self, from: data)
        let usage = GeminiUsage(promptTokens: Int(json["usage"]?["total_input_tokens"]?.numberValue ?? 0),
                                outputTokens: Int(json["usage"]?["total_output_tokens"]?.numberValue ?? 0))
        return (json, usage)
    }

    // MARK: Files API

    public func uploadFile(_ fileURL: URL, mimeType: String, displayName: String) async throws -> GeminiFile {
        let size = (try fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        var start = request(base.appendingPathComponent("upload/v1beta/files"), method: "POST")
        start.setValue("resumable", forHTTPHeaderField: "X-Goog-Upload-Protocol")
        start.setValue("start", forHTTPHeaderField: "X-Goog-Upload-Command")
        start.setValue(String(size), forHTTPHeaderField: "X-Goog-Upload-Header-Content-Length")
        start.setValue(mimeType, forHTTPHeaderField: "X-Goog-Upload-Header-Content-Type")
        start.httpBody = try JSONEncoder().encode(JSONValue.object(["file": ["display_name": .string(displayName)]]))
        let (_, startResponse) = try await sendRaw(start)
        guard let uploadURLString = startResponse.value(forHTTPHeaderField: "x-goog-upload-url"),
              let uploadURL = URL(string: uploadURLString) else {
            throw SortError.invalidModelResponse("upload URL missing")
        }
        var upload = URLRequest(url: uploadURL)
        upload.httpMethod = "POST"
        upload.setValue("0", forHTTPHeaderField: "X-Goog-Upload-Offset")
        upload.setValue("upload, finalize", forHTTPHeaderField: "X-Goog-Upload-Command")
        upload.setValue(String(size), forHTTPHeaderField: "Content-Length")
        upload.timeoutInterval = 600
        let (data, response) = try await session.upload(for: upload, fromFile: fileURL)
        try Self.check(data: data, response: response)
        struct Wrapper: Decodable { var file: GeminiFile }
        var file = try JSONDecoder().decode(Wrapper.self, from: data).file

        // Wait until processed (video/audio may take a while).
        let deadline = Date().addingTimeInterval(120)
        while file.state == "PROCESSING" && Date() < deadline {
            try await Task.sleep(for: .seconds(2))
            file = try await getFile(file.name)
        }
        if file.state == "FAILED" { throw SortError.unreadableFile("Gemini couldn't process the upload") }
        if file.state == "PROCESSING" { throw SortError.network }
        return file
    }

    public func getFile(_ name: String) async throws -> GeminiFile {
        let data = try await send(request(base.appendingPathComponent("v1beta/\(name)"), method: "GET"))
        return try JSONDecoder().decode(GeminiFile.self, from: data)
    }

    public func deleteFile(_ name: String) async {
        _ = try? await sendRaw(request(base.appendingPathComponent("v1beta/\(name)"), method: "DELETE"))
    }

    // MARK: Transport

    func request(_ url: URL, method: String) -> URLRequest {
        var r = URLRequest(url: url)
        r.httpMethod = method
        r.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.timeoutInterval = 60
        return r
    }

    func send(_ request: URLRequest) async throws -> Data {
        try await sendRaw(request).0
    }

    /// Sends with exponential backoff and jitter on 408/429/5xx and transient network errors.
    func sendRaw(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        var attempt = 0
        while true {
            try Task.checkCancellation()
            attempt += 1
            do {
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse else { throw SortError.network }
                if [408, 429, 500, 502, 503, 504].contains(http.statusCode) && attempt < maxAttempts {
                    let err = Self.mapError(status: http.statusCode, data: data)
                    if err != .quotaExhausted {
                        try await backoff(attempt: attempt, retryAfter: http.value(forHTTPHeaderField: "Retry-After"))
                        continue
                    }
                }
                try Self.check(data: data, response: http)
                return (data, http)
            } catch let error as URLError {
                if error.code == .cancelled { throw CancellationError() }
                let transient: Set<URLError.Code> = [.timedOut, .networkConnectionLost, .cannotConnectToHost,
                                                     .dnsLookupFailed, .cannotFindHost]
                if transient.contains(error.code) && attempt < maxAttempts {
                    try await backoff(attempt: attempt, retryAfter: nil)
                    continue
                }
                throw SortError.network
            }
        }
    }

    private func backoff(attempt: Int, retryAfter: String?) async throws {
        var delay = baseDelay * pow(2, Double(attempt - 1)) + Double.random(in: 0...(baseDelay * 0.5))
        if let retryAfter, let seconds = Double(retryAfter) { delay = max(delay, min(seconds, 60)) }
        try await Task.sleep(for: .seconds(delay))
    }

    static func check(data: Data, response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { throw SortError.network }
        guard (200..<300).contains(http.statusCode) else { throw mapError(status: http.statusCode, data: data) }
    }

    /// Accepts both documented error shapes: `{error:{code:429,status:"RESOURCE_EXHAUSTED"}}`
    /// and `{error:{code:"rate_limit_exceeded"}}`.
    static func mapError(status: Int, data: Data) -> SortError {
        let json = try? JSONDecoder().decode(JSONValue.self, from: data)
        let err = json?["error"]
        let code = err?["code"]?.stringValue ?? ""
        let statusText = err?["status"]?.stringValue ?? ""
        let message = Redactor.redact(err?["message"]?.stringValue ?? "")
        let lower = (message + " " + code + " " + statusText).lowercased()
        Log.gemini.error("Gemini HTTP \(status): \(code, privacy: .public) \(statusText, privacy: .public)")

        if lower.contains("api key") || lower.contains("api_key") || code == "authentication" || status == 401 {
            return .invalidAPIKey
        }
        switch status {
        case 400:
            return .invalidModelResponse(message.isEmpty ? "bad request" : message)
        case 402:
            return .quotaExhausted
        case 403:
            return .invalidAPIKey
        case 404:
            return .modelUnavailable(message)
        case 429:
            if code == "quota_exceeded" || lower.contains("quota") || lower.contains("billing") || lower.contains("spend") {
                return .quotaExhausted
            }
            return .rateLimited
        case 500...599:
            return .network
        default:
            return .other("HTTP \(status) \(message)")
        }
    }
}
