import Foundation

/// Claude through Anthropic's own Messages API, with the owner's API key. Each request is billed per token to that key.
/// The rules go to Anthropic once and stay in its prompt cache, so a request sends only the screen and the words.
/// Steps arrive line by line, so the first one runs while the rest of the plan is still coming.
/// Each request stands alone, so one object can answer several at once.
public final class AnthropicSession: Brain, @unchecked Sendable {
    public static let address = "https://api.anthropic.com/v1"
    public static let quickModels = ["claude-sonnet-5-5", "claude-haiku-5-5"]
    /// The same quick model as the Claude plan. In offline replays (2026-12-21) Haiku 5.5 got 11 of 30 sums wrong and Sonnet none.
    public static let quickModel = "claude-sonnet-5-5", strongModel = "claude-opus-5-5"
    /// A busy Anthropic gets one more try after this many seconds, plus up to half a second.
    nonisolated(unsafe) static var retryAfter = 1.0
    /// One line for the local log when the warm request fails. It holds no key and none of the server's words.
    nonisolated(unsafe) static var note: (String) -> Void = { line in
        let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Dive")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("brain.log"), row = Data("\(ISO8601DateFormatter().string(from: Date())) \(line)\n".utf8)
        if let h = try? FileHandle(forWritingTo: file) { h.seekToEndOfFile(); h.write(row); try? h.close() } else { try? row.write(to: file) }
    }

    private let url: URL, model: String, key: String, strong: Bool, system: String
    private let net: URLSession
    private let lock = NSLock()
    private var work: [UUID: Task<Void, Never>] = [:]
    private var warmed = false

    public static func serves(_ server: URL) -> Bool { server.host?.lowercased() == "api.anthropic.com" }

    public init(model: String, key: String, strong: Bool, apps: [String] = [], configuration: URLSessionConfiguration = .ephemeral) {
        url = URL(string: Self.address)!.appendingPathComponent("messages")
        self.model = model.trimmingCharacters(in: .whitespacesAndNewlines); self.key = key; self.strong = strong
        system = Prompt.instructions(apps: apps)
        configuration.urlCache = nil; configuration.httpShouldSetCookies = false
        // Without a byte, then in total. The strong model thinks before it writes.
        configuration.timeoutIntervalForRequest = strong ? 60 : 30
        configuration.timeoutIntervalForResource = strong ? 180 : 90
        net = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }
    deinit { net.invalidateAndCancel() }

    /// Puts the rules in Anthropic's cache before the first request, once for each session. It writes no answer,
    /// so it costs only the cache write. Later the owner's own requests keep the cache fresh, so an idle Mac costs nothing.
    public func warm() {
        lock.lock(); let first = !warmed; warmed = true; lock.unlock()
        guard first, var r = try? request(Self.body(model: model, system: system, turn: "App: none\nTargets:\n(none)\nRequest: reply done", picture: nil, strong: strong, stream: false))
        else { return }
        r.timeoutInterval = 20
        let net = net, model = model
        Task.detached {
            do {
                let (_, answer) = try await net.data(for: r)
                let code = (answer as? HTTPURLResponse)?.statusCode ?? 0
                if code != 200 { Self.note("anthropic warm failed: status \(code), model \(model)") }
            } catch { Self.note("anthropic warm failed: \((error as? URLError)?.code.rawValue ?? -1)") }
        }
    }

    public func stop() { lock.lock(); let all = work.values; work = [:]; lock.unlock(); all.forEach { $0.cancel() } }

    public func lines(for turn: String, picture: Glimpse?) -> AsyncThrowingStream<String, Error> {
        let (stream, out) = AsyncThrowingStream<String, Error>.makeStream()
        let id = UUID()
        lock.lock()
        work[id] = Task { [weak self] in
            do { try await self?.ask(turn, picture) { out.yield($0) }; out.finish() } catch { out.finish(throwing: Self.plain(error)) }
            self?.forget(id)
        }
        let task = work[id]
        lock.unlock()
        out.onTermination = { if case .cancelled = $0 { task?.cancel() } }
        return stream
    }

    private func forget(_ id: UUID) { lock.lock(); work[id] = nil; lock.unlock() }

    private func request(_ body: [String: Any]) throws -> URLRequest {
        var r = URLRequest(url: url)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue(key, forHTTPHeaderField: "x-api-key")
        r.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        r.httpBody = try JSONSerialization.data(withJSONObject: body)
        return r
    }

    /// A busy Anthropic gets one more try, but only before any step ran.
    private func ask(_ turn: String, _ picture: Glimpse?, _ say: (String) -> Void) async throws {
        var said = false
        do { try await once(turn, picture) { said = true; say($0) } } catch is Busy where !said {
            try await Task.sleep(nanoseconds: UInt64((Self.retryAfter + Double.random(in: 0...0.5) * min(1, Self.retryAfter)) * 1e9))
            try await once(turn, picture, say)
        }
    }

    private func once(_ turn: String, _ picture: Glimpse?, _ say: (String) -> Void) async throws {
        let r = try request(Self.body(model: model, system: system, turn: turn, picture: picture, strong: strong, stream: true))
        let (bytes, answer) = try await net.bytes(for: r)
        try Self.check((answer as? HTTPURLResponse)?.statusCode ?? 0, model: model)
        var events = MessageEvents()
        for try await line in bytes.lines {
            events.take(line).forEach(say)
            if let error = events.error { throw error }
            if events.ended { break }
        }
        // Half a line must never run as a step.
        guard events.ended else { throw BrainError("The AI model's answer broke off.") }
        events.end().forEach(say)
    }

    /// The server's own words are not shown: they can repeat part of a key.
    static func check(_ status: Int, model: String) throws {
        switch status {
        case 200: return
        case 400: throw BrainError("Anthropic did not take the request. Check the model name and the credit on your Anthropic account.")
        case 401, 403: throw BrainError("Anthropic did not accept the API key.")
        case 404: throw BrainError("Anthropic does not have the model \(model).")
        case 429: throw BrainError("Your Anthropic account reached its limit. Wait a little.")
        case 529: throw Busy()
        case let code: throw BrainError("Anthropic answered with error \(code).")
        }
    }

    /// The request. The rules carry a cache mark, so later requests read them from the cache.
    /// Quick lanes run without thinking, like the Claude plan's quick lanes; the strong one thinks at low effort.
    static func body(model: String, system: String, turn: String, picture: Glimpse?, strong: Bool, stream: Bool) -> [String: Any] {
        let content: Any = picture.map { [["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": $0.base64]], ["type": "text", "text": turn]] as [[String: Any]] } ?? turn
        var b: [String: Any] = [
            "model": model,
            // Zero writes the cache and no answer.
            "max_tokens": stream ? (strong ? 16000 : 4096) : 0,
            "system": [["type": "text", "text": system, "cache_control": ["type": "ephemeral", "ttl": "1h"]]],
            "messages": [["role": "user", "content": content]],
        ]
        if stream { b["stream"] = true }
        // The warm request must match real ones, or it fills a cache they never read.
        if let t = thinking(model, strong: strong) { b["thinking"] = t }
        if strong { b["output_config"] = ["effort": "low"] }
        return b
    }

    /// The lowest thinking setting each quick model accepts. Others keep their default.
    static func thinking(_ model: String, strong: Bool) -> [String: String]? {
        if strong { return nil }
        if model.hasPrefix("claude-haiku-5") { return ["type": "disabled"] }
        if model.hasPrefix("claude-sonnet-5-5") { return ["type": "between_tools"] }
        return nil
    }

    struct Busy: LocalizedError { var errorDescription: String? { "Anthropic is busy right now. Try again." } }

    private static func plain(_ error: Error) -> Error {
        guard let e = error as? URLError else { return error }
        switch e.code {
        case .cancelled: return CancellationError()
        case .timedOut: return BrainError("Claude took too long, so I stopped. Try again.")
        case .cannotConnectToHost, .cannotFindHost, .notConnectedToInternet: return BrainError("Anthropic cannot be reached. Check the internet connection.")
        default: return BrainError("The connection to Anthropic failed.")
        }
    }
}

/// Reads Anthropic's event stream. Only text becomes steps; thinking and anything else is left out.
struct MessageEvents {
    private var reply = Reply(), stopped = false
    private(set) var ended = false
    private(set) var error: Error?

    /// One line of the stream. Returns the whole step lines it completes.
    mutating func take(_ line: String) -> [String] {
        guard error == nil, !ended, line.hasPrefix("data:") else { return [] }
        let data = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        guard let event = try? JSONSerialization.jsonObject(with: Data(data.utf8)) as? [String: Any] else { return [] }
        switch event["type"] as? String {
        case "content_block_delta":
            guard let delta = event["delta"] as? [String: Any], delta["type"] as? String == "text_delta", let text = delta["text"] as? String else { return [] }
            return reply.add(text)
        case "message_delta":
            guard let why = (event["delta"] as? [String: Any])?["stop_reason"] as? String else { return [] }
            switch why {
            case "end_turn", "stop_sequence": stopped = true
            case "refusal": error = BrainError("Claude declined this request.")
            default: error = BrainError("The AI model's answer was cut off.")
            }
        case "message_stop":
            if stopped { ended = true } else { error = BrainError("The AI model's answer was cut off.") }
        case "error":
            let kind = (event["error"] as? [String: Any])?["type"] as? String
            error = kind == "overloaded_error" ? AnthropicSession.Busy() : BrainError("Anthropic stopped with an error. Try again.")
        default: break
        }
        return []
    }

    /// The last line, once the answer ended properly.
    mutating func end() -> [String] { ended ? reply.end() : [] }
}
