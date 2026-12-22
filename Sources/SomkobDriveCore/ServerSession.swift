import Foundation

/// Any server with the OpenAI chat format: OpenAI, OpenRouter, Gemini, Ollama, LM Studio and others.
/// Each request stands alone, so one object can answer several at once.
public final class ServerSession: Brain, @unchecked Sendable {
    private let server: URL, url: URL, model: String, key: String?, local: Bool, system: String
    private let net: URLSession
    private let lock = NSLock()
    private var work: [UUID: Task<Void, Never>] = [:]
    /// Found on the first request to a local server.
    private var ollama: Ollama?

    /// What a local server is, and how its model can think.
    enum Ollama: Equatable {
        case not
        /// Thinking can be off, or the model has none.
        case quiet
        /// It always thinks, such as Ollama's qwen3:4b. A named level is the lightest one it has.
        case always(String?)

        /// From /api/show. Without the thinking part, as in older versions, off is worth asking for.
        static func from(_ show: [String: Any]) -> Ollama {
            guard let values = (show["thinking"] as? [String: Any])?["values"] as? [Any], !values.isEmpty,
                  !values.contains(where: { ($0 as? Bool) == false }) else { return .quiet }
            let names = values.compactMap { $0 as? String }
            return .always(["minimal", "low"].first(where: names.contains) ?? names.first)
        }
        var think: Any { switch self { case .always(let level): level ?? true; default: false } }
    }

    /// Ollama's default context is 4096 tokens with less than 23 GB for the GPU. Measured with Qwen3: the rules, 116 app names and
    /// a short list are 2,460 tokens, so thinking ran past the end and Ollama dropped the rules. 16K also holds a long list and read text.
    static let context = 16_384
    /// A reply cut at the limit is an error, so these only stop a runaway. A plan of 30 steps is about 500 tokens.
    /// Other local servers may think first, and we cannot switch that off for them, so they get more.
    static let answer = 2_048, localAnswer = 8_192

    public init(_ server: URL, model: String, key: String?, local: Bool, apps: [String] = [], configuration: URLSessionConfiguration = .ephemeral) {
        self.server = server
        url = server.appendingPathComponent("chat/completions")
        self.model = model.trimmingCharacters(in: .whitespacesAndNewlines); self.key = key; self.local = local
        system = Prompt.instructions(apps: apps)
        configuration.urlCache = nil; configuration.httpShouldSetCookies = false
        // Without a byte, then in total. A local model may first have to load, and some servers send empty lines while they wait.
        configuration.timeoutIntervalForRequest = local ? 300 : 45
        configuration.timeoutIntervalForResource = local ? 300 : 90
        net = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }
    deinit { net.invalidateAndCancel() }

    /// Loads a local model into memory. Never spends money on a paid server.
    public func warm() {
        guard local else { return }
        // One token is enough to read the rules in. Ollama answers one request at a time, so a longer reply would hold up the first real one.
        let id = UUID()
        lock.withLock {
            work[id] = Task { [weak self] in
                try? await self?.ask("App: none\nTargets:\n(none)\nRequest: reply done", nil, warm: true) { _ in }
                self?.forget(id)
            }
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

    private var root: URL { server.lastPathComponent == "v1" ? server.deletingLastPathComponent() : server }

    /// Ollama answers /api/version. Its own chat can set the context and says how the model thinks, which /v1 cannot.
    private func kind() async -> Ollama {
        if let known = lock.withLock({ ollama }) { return known }
        func read(_ path: String, _ body: [String: Any]?) async -> (code: Int, row: [String: Any])? {
            var r = URLRequest(url: root.appendingPathComponent(path))
            r.timeoutInterval = 5
            if let body {
                r.httpMethod = "POST"; r.setValue("application/json", forHTTPHeaderField: "Content-Type")
                r.httpBody = try? JSONSerialization.data(withJSONObject: body)
            }
            guard let (data, answer) = try? await net.data(for: r), let code = (answer as? HTTPURLResponse)?.statusCode else { return nil }
            return (code, (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:])
        }
        guard let version = await read("api/version", nil) else { return .not }
        var found = Ollama.not
        if version.code == 200, version.row["version"] is String {
            // A model that is missing or a server that is busy now can answer later, so that is not kept.
            guard let show = await read("api/show", ["model": model]), show.code == 200 else { return .quiet }
            found = .from(show.row)
        }
        lock.withLock { ollama = found }
        return found
    }

    /// The request body. Ollama gets its own chat, with thinking off where the model allows it. A model that always thinks must be
    /// asked to think: told not to, it writes its thoughts into the answer, where a line such as "open Safari" would run.
    func body(_ turn: String, _ picture: Glimpse?, _ kind: Ollama, warm: Bool = false) -> [String: Any] {
        if kind != .not {
            var user: [String: Any] = ["role": "user", "content": turn]
            if let picture { user["images"] = [picture.base64] }
            // shift and truncate off: a prompt that does not fit fails with a clear error instead of losing its rules.
            return ["model": model, "stream": true, "think": kind.think, "keep_alive": "30m", "shift": false, "truncate": false,
                    "options": ["num_ctx": Self.context, "num_predict": warm ? 1 : kind == .quiet ? Self.answer : Self.localAnswer],
                    "messages": [["role": "system", "content": system], user]]
        }
        let content: Any = picture.map { [["type": "text", "text": turn], ["type": "image_url", "image_url": ["url": $0.link]]] as [[String: Any]] } ?? turn
        var body: [String: Any] = ["model": model, "stream": true, "messages": [["role": "system", "content": system], ["role": "user", "content": content]]]
        if local { body["max_tokens"] = Self.localAnswer }
        return body
    }

    private func ask(_ turn: String, _ picture: Glimpse?, warm: Bool = false, _ say: (String) -> Void) async throws {
        let kind = local ? await kind() : .not, native = kind != .not
        var r = URLRequest(url: native ? root.appendingPathComponent("api/chat") : url)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let key, !key.isEmpty { r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        r.httpBody = try JSONSerialization.data(withJSONObject: body(turn, picture, kind, warm: warm))
        let (bytes, answer) = try await net.bytes(for: r)
        // The server's own words are not shown: they can repeat part of a key.
        switch (answer as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200: break
        case 400 where native: throw BrainError("The local model could not take this request. It may be too long for the model, or the model cannot chat.")
        case 401, 403: throw BrainError("The AI server did not accept the key.")
        case 402: throw BrainError("The AI account has no credit left.")
        case 404: throw BrainError("The AI server does not have the model \(model).")
        case 429: throw BrainError("The AI account reached its limit. Wait a little.")
        case let code: throw BrainError("The AI server answered with error \(code).")
        }
        var reply = Reply(), ended = false, thought = false, wrote = false
        func cut() -> BrainError {
            thought && !wrote ? BrainError("The AI model spent its whole answer thinking. Pick a model that can skip thinking.")
                : BrainError("The AI model's answer was cut off.")
        }
        for try await line in bytes.lines {
            let data: String
            if native { data = line } else {
                guard line.hasPrefix("data:") else { continue }
                data = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                if data == "[DONE]" { ended = true; break }
            }
            guard let row = try? JSONSerialization.jsonObject(with: Data(data.utf8)) as? [String: Any] else { continue }
            if row["error"] != nil { throw BrainError("The AI server stopped with an error.") }
            let part: [String: Any]?, why: String?
            if native {
                part = row["message"] as? [String: Any]
                why = row["done"] as? Bool == true ? row["done_reason"] as? String ?? "stop" : nil
            } else {
                guard let first = (row["choices"] as? [[String: Any]])?.first else { continue }
                part = first["delta"] as? [String: Any]; why = first["finish_reason"] as? String
            }
            // Thinking comes in its own field and is never a step. It only explains an answer that ran out.
            if let part, ["thinking", "reasoning", "reasoning_content"].contains(where: { (part[$0] as? String)?.isEmpty == false }) { thought = true }
            if let more = part?["content"] as? String, !more.isEmpty { wrote = true; reply.add(more).forEach(say) }
            if let why {
                guard why == "stop" else { throw cut() }
                ended = true
                if native { break }
            }
        }
        // Half a line must never run as a step.
        guard ended else { throw BrainError("The AI model's answer broke off.") }
        reply.end().forEach(say)
    }

    static func plain(_ error: Error) -> Error {
        guard let e = error as? URLError else { return error }
        switch e.code {
        case .cancelled: return CancellationError()
        case .timedOut: return BrainError("The AI model took too long, so I stopped. Try again.")
        case .cannotConnectToHost, .cannotFindHost: return BrainError("The AI server is not running or cannot be reached.")
        default: return BrainError("The connection to the AI server failed.")
        }
    }

    /// The models a server offers, for the picker.
    public static func models(_ server: URL, key: String?, timeout: TimeInterval = 8, configuration: URLSessionConfiguration = .ephemeral) async throws -> [String] {
        configuration.timeoutIntervalForRequest = timeout
        let net = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
        defer { net.finishTasksAndInvalidate() }
        var r = URLRequest(url: server.appendingPathComponent("models"))
        if let key, !key.isEmpty { r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        do {
            let (data, answer) = try await net.data(for: r)
            guard (answer as? HTTPURLResponse)?.statusCode == 200 else { throw BrainError("The server did not list its models.") }
            let rows = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["data"] as? [[String: Any]] ?? []
            return rows.compactMap { $0["id"] as? String }.sorted()
        } catch { throw plain(error) }
    }
}

/// A redirect could carry the key and the names on screen to another server.
final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_: URLSession, task _: URLSessionTask, willPerformHTTPRedirection _: HTTPURLResponse, newRequest _: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}
