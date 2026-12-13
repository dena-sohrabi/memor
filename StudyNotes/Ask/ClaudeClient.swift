import Foundation

/// Talks to the Claude API straight from the iPad, with the user's own key.
/// There is no Memor server in between.
///
/// Raw HTTP, because there is no official Anthropic SDK for Swift. The
/// connection is locked down so the key can't end up anywhere but
/// api.anthropic.com:
/// - an ephemeral session: no disk cache, no cookies, no stored credentials;
/// - redirects are refused, so the key header is never sent to another host;
/// - TLS 1.2 or newer (App Transport Security also requires HTTPS);
/// - the key is read from the Keychain per request and never logged or
///   included in error messages.
@MainActor
enum ClaudeClient {
    /// The study pal's mind, when it's Claude, unless another Claude model
    /// is picked in Settings (`PalBrainModel`).
    static let model = "claude-opus-5-5"
    /// Quick, cheap jobs in the background (her memory).
    static let choresModel = "claude-haiku-5-5"
    private static let apiVersion = "2026-10-21"
    /// Opt-in server-side fallback (if a safety classifier declines, the API
    /// retries on a fallback model within the same request), and the
    /// controls that let a reply's thinking be dropped rather than fail the
    /// request if the history ever doesn't match, and effort notes in a
    /// talk (a turn said out loud is answered at a lower effort without the
    /// cache starting over), and compaction on demand (a long talk
    /// summed up into one block that takes the place of its messages).
    private static let betas = "server-side-fallback-2026-07-01,thinking-binding-controls-2026-08-01,mid-conversation-output-config-2026-07-01,compact-2026-09-04"
    private static let messagesURL = URL(string: "https://api.anthropic.com/v1/messages")!
    private static let modelsURL = URL(string: "https://api.anthropic.com/v1/models")!

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.tlsMinimumSupportedProtocolVersion = .TLSv12
        configuration.timeoutIntervalForRequest = 120
        return URLSession(configuration: configuration, delegate: RefuseRedirects(), delegateQueue: nil)
    }()

    /// Checks a key with a free request (listing models) before it's saved.
    static func validate(key: String) async throws {
        var request = URLRequest(url: modelsURL)
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue(apiVersion, forHTTPHeaderField: "anthropic-version")
        let (data, response) = try await perform { try await session.data(for: request) }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw ClaudeError(status: status, body: data) }
    }

    /// Sends a Messages request with `stream: true` and hands each server
    /// event (a parsed JSON object) to `onEvent` as it arrives. The tokens
    /// it used go into the usage log as `purpose`, with `turn`: the message
    /// it answers.
    static func stream(body: [String: Any], for purpose: AIPurpose, turn: UUID? = nil, onEvent: ([String: Any]) -> Void) async throws {
        var body = body
        body["stream"] = true
        let meter = ClaudeUsageMeter(model: body["model"] as? String ?? Self.model, purpose: purpose, turn: turn, effort: effort(of: body), kind: kind(of: body))
        try await stream(body: JSONSerialization.data(withJSONObject: body), meter: meter, onEvent: onEvent)
    }

    /// Sends a Messages request without streaming and returns the response.
    /// The tokens it used go into the usage log as `purpose`.
    @discardableResult
    static func send(body: [String: Any], for purpose: AIPurpose, turn: UUID? = nil, kind: String? = nil) async throws -> [String: Any] {
        let meter = ClaudeUsageMeter(model: body["model"] as? String ?? Self.model, purpose: purpose, turn: turn, effort: effort(of: body), kind: kind ?? Self.kind(of: body))
        let request = try messagesRequest(body: JSONSerialization.data(withJSONObject: body))
        let (data, response) = try await perform { try await session.data(for: request) }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw ClaudeError(status: status, body: data) }
        let message = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        meter.read(["type": "message_start", "message": message])
        meter.finish()
        return message
    }

    /// The effort a request answers with, for the usage log: the last
    /// effort note in its messages, or its own; "default" when neither.
    private static func effort(of body: [String: Any]) -> String {
        for message in (body["messages"] as? [[String: Any]] ?? []).reversed() where message["role"] as? String == "system" {
            if let effort = (message["output_config"] as? [String: Any])?["effort"] as? String { return effort }
        }
        return (body["output_config"] as? [String: Any])?["effort"] as? String ?? "default"
    }

    /// "keep-warm" for a request that only keeps the cache (`max_tokens`
    /// 0), "compaction" for one that sums up the talk.
    private static func kind(of body: [String: Any]) -> String? {
        if body["compaction"] != nil { return "compaction" }
        return body["max_tokens"] as? Int == 0 ? "keep-warm" : nil
    }

    private static func messagesRequest(body: Data) throws -> URLRequest {
        guard let key = APIKeyStore.read() else { throw ClaudeError.noKey }
        var request = URLRequest(url: messagesURL)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue(apiVersion, forHTTPHeaderField: "anthropic-version")
        request.setValue(betas, forHTTPHeaderField: "anthropic-beta")
        return request
    }

    private static func stream(body: Data, meter: ClaudeUsageMeter, onEvent: ([String: Any]) -> Void) async throws {
        let request = try messagesRequest(body: body)

        let (bytes, response) = try await perform { try await session.bytes(for: request) }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            var data = Data()
            for try await byte in bytes { data.append(byte) }
            throw ClaudeError(status: status, body: data)
        }
        // What it used so far is billed even if it's stopped or fails.
        defer { meter.finish() }
        // Stopping in the middle is a cancellation, not a network error.
        try await perform {
            for try await line in bytes.lines {
                try Task.checkCancellation()
                guard line.hasPrefix("data:") else { continue }
                let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                guard let data = payload.data(using: .utf8),
                      let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                if event["type"] as? String == "error" {
                    throw ClaudeError(eventError: event["error"] as? [String: Any])
                }
                meter.read(event)
                onEvent(event)
            }
        }
    }

    /// Turns network failures into a readable error.
    private static func perform<T>(_ operation: () async throws -> T) async throws -> T {
        do {
            return try await operation()
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as URLError {
            throw ClaudeError.network(error.localizedDescription)
        }
    }
}

/// Never follow a redirect: the request carries the API key.
private final class RefuseRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

enum ClaudeError: LocalizedError {
    case noKey
    case invalidKey
    case noCredits
    case rateLimited
    case overloaded
    case network(String)
    case other(String)

    init(status: Int, body: Data) {
        let error = (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["error"] as? [String: Any]
        self.init(status: status, error: error)
    }

    init(eventError: [String: Any]?) {
        self.init(status: 0, error: eventError)
    }

    private init(status: Int, error: [String: Any]?) {
        let type = error?["type"] as? String
        let message = error?["message"] as? String ?? ""
        if status == 401 || type == "authentication_error" {
            self = .invalidKey
        } else if message.localizedCaseInsensitiveContains("credit balance") {
            self = .noCredits
        } else if status == 429 || type == "rate_limit_error" {
            self = .rateLimited
        } else if status == 529 || status == 503 || type == "overloaded_error" {
            self = .overloaded
        } else {
            self = .other(message.isEmpty ? "Something went wrong (\(status))." : message)
        }
    }

    var errorDescription: String? {
        switch self {
        case .noKey: "Add your Claude API key first."
        case .invalidKey: "Anthropic didn't accept this API key. Check it or create a new one at platform.claude.com."
        case .noCredits: "Your Anthropic account is out of credits. Add some at platform.claude.com → Billing."
        case .rateLimited: "Too many requests right now. Wait a moment and try again."
        case .overloaded: "Claude is busy right now. Try again in a moment."
        case .network(let description): "Couldn't reach Anthropic: \(description)"
        case .other(let message): message
        }
    }
}
