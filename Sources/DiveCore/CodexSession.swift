import Foundation

/// The owner's ChatGPT plan, through the Codex CLI they installed and signed in to.
/// Codex runs with its shell, apps, web search and MCP servers off, so it can only return text.
/// The sign-in stays inside Codex: nothing here reads it.
public final class CodexSession: Brain, @unchecked Sendable {
    private final class Turn: @unchecked Sendable {
        let reply: AsyncThrowingStream<String, Error>.Continuation
        var lines = Reply(), id = "", last = ContinuousClock.now, said = false, ended = false
        init(_ r: AsyncThrowingStream<String, Error>.Continuation) { reply = r }
    }
    /// Anything else means Codex started a tool, and the request stops.
    private static let textOnly: Set<String> = ["userMessage", "agentMessage", "reasoning", "plan", "contextCompaction"]
    /// Tools that must be off, or Codex does not start. All other features it lists are switched off too.
    private static let tools: Set<String> = ["shell_tool", "unified_exec", "apps", "plugins", "browser_use", "browser_use_external", "computer_use", "in_app_browser",
                              "image_generation", "view_image", "multi_agent", "multi_agent_v2", "memories", "hooks", "goals", "tool_suggest",
                              "web_search_request", "web_search_cached", "standalone_web_search"]
    private let model: String, effort: String, system: String, folder: URL, chosen: String?, limit: Duration
    private let queue = DispatchQueue(label: "dive.codex")
    private var process: Process?, input: FileHandle?
    private var buffer = Data()
    private var number = 0, ready = false
    private var asked: [Int: ([String: Any]?, String?) -> Void] = [:]
    private var turns: [String: Turn] = [:]
    private var waiting: [(String, Glimpse?, Turn)] = []
    /// Every request that has not ended, also while its thread is still starting. A request in no other list must still end.
    private var open: [ObjectIdentifier: Turn] = [:]

    /// Without a given executable, Codex is looked for at each start, so installing it while OsmoDive runs works.
    /// `stall` is how long a request may go without a word; tests make it short.
    public init(model: String, effort: String, folder: URL, apps: [String] = [], executable: String? = nil, stall: Duration? = nil) {
        self.model = model.trimmingCharacters(in: .whitespacesAndNewlines); self.effort = effort; self.folder = folder; chosen = executable
        limit = stall ?? .seconds(effort == "high" ? 60 : 25)
        system = Prompt.instructions(apps: apps) + Self.note
    }

    /// Newer GPT models read the rules more literally than Claude. These lines keep them on the same steps.
    static let note = """

    More rules:
    - When the turn already lists the windows, use that list. Write windows only when no list is given.
    - Keys go to the front window. To act on another window, write window N first, then its steps.
    - see is the only step that gives you a picture. look never does.
    - Write each step on its own line.
    - You always can act on the screen through these steps. Never say you cannot access an app or control: pick the step that finds it.
    """

    public static func executable() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["\(home)/.local/bin", "\(home)/.codex/packages/standalone/current/bin", "/opt/homebrew/bin", "/usr/local/bin",
                "\(home)/.npm-global/bin", "\(home)/.bun/bin", "\(home)/.volta/bin", "/Applications/Codex.app/Contents/Resources"]
            .map { $0 + "/codex" }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Starts Codex. Uses none of the plan.
    public func warm() { queue.async { try? self.start() } }

    public func stop() { queue.async { self.teardown(CancellationError()) } }

    public func lines(for turn: String, picture: Glimpse?) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { out in
            let t = Turn(out)
            queue.async {
                do { try self.start() } catch { return out.finish(throwing: error) }
                self.open[ObjectIdentifier(t)] = t
                if self.ready { self.begin(turn, picture, t) } else { self.waiting.append((turn, picture, t)) }
                self.watch(t)
            }
            out.onTermination = { [weak self] end in
                guard case .cancelled = end else { return }
                self?.queue.async { self?.drop(t, nil) }
            }
        }
    }

    // MARK: one request

    private func begin(_ text: String, _ picture: Glimpse?, _ t: Turn) {
        let image: [[String: Any]] = picture.map { [["type": "image", "url": $0.link]] } ?? []
        var thread: [String: Any] = ["modelProvider": "openai", "ephemeral": true, "cwd": folder.path, "sandbox": "read-only",
                                     "approvalPolicy": "never", "environments": [], "baseInstructions": system, "config": ["web_search": "disabled"]]
        if !model.isEmpty { thread["model"] = model }
        ask("thread/start", thread) { [weak self] result, error in
            guard let self else { return }
            guard let id = (result?["thread"] as? [String: Any])?["id"] as? String else { return self.drop(t, BrainError(error ?? "ChatGPT did not start.", code: "codex_thread_failed")) }
            let policy = result?["approvalPolicy"] as? String ?? "never", box = (result?["sandbox"] as? [String: Any])?["type"] as? String ?? "readOnly"
            guard policy == "never", box == "readOnly" else { return self.drop(t, BrainError("Codex did not accept the safe settings, so I stopped.", code: "codex_unsafe_settings", canRetry: false)) }
            // Cancelled while the thread started: ask nothing, so none of the plan is used.
            if t.ended { return }
            self.turns[id] = t
            self.ask("turn/start", ["threadId": id, "input": image + [["type": "text", "text": text, "text_elements": []] as [String: Any]], "effort": self.effort]) { result, error in
                guard let turn = (result?["turn"] as? [String: Any])?["id"] as? String else { return self.drop(t, BrainError(error ?? "ChatGPT did not start.", code: "codex_turn_failed")) }
                t.id = turn
                // It was cancelled while it started.
                if self.turns[id] !== t { self.interrupt(id, turn) }
            }
        }
    }

    private func drop(_ t: Turn, _ error: Error?) {
        waiting.removeAll { $0.2 === t }
        for (thread, one) in turns where one === t {
            turns[thread] = nil
            if !t.id.isEmpty { interrupt(thread, t.id) }
        }
        close(t, error ?? CancellationError())
    }

    /// The one place a request ends. Nil is a finished answer.
    private func close(_ t: Turn, _ error: Error?) {
        t.ended = true
        open[ObjectIdentifier(t)] = nil
        if let error { t.reply.finish(throwing: error) } else { t.reply.finish() }
    }

    private func interrupt(_ thread: String, _ turn: String) { ask("turn/interrupt", ["threadId": thread, "turnId": turn]) { _, _ in } }

    /// A stalled reply ends the request. Late steps must never run on a changed screen.
    /// It watches until the request ends, also while its thread starts: a request in neither list used to lose its watch after one second.
    private func watch(_ t: Turn) {
        queue.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, !t.ended else { return }
            if t.last.duration(to: .now) < self.limit { return self.watch(t) }
            self.drop(t, BrainError("ChatGPT took too long, so I stopped. Try again.", code: "codex_stalled"))
        }
    }

    // MARK: the Codex program

    private func start() throws {
        if process?.isRunning == true { return }
        guard let path = chosen ?? Self.executable() else {
            throw BrainError("Codex is not installed. Install it and sign in with ChatGPT, or choose another AI model.", code: "codex_missing", canRetry: false)
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Every feature Codex lists goes off, so a tool added in a later version is off as well.
        // Then Codex is asked again, and it only starts when the known tools really are off.
        let listed = Self.features(path, [])
        guard listed["shell_tool"] != nil else { throw BrainError("This version of Codex is not supported. Update Codex and try again.", code: "codex_unsupported", canRetry: false) }
        let disable = listed.keys.sorted().flatMap { ["--disable", $0] }
        let after = Self.features(path, disable)
        // Codex 0.179 and 0.180 list unified_exec as on even after --disable, yet with shell_tool off a live check found no shell.
        // Only those checked versions get the exception. Any other version must report every tool off.
        let installed = Self.run(path, ["--version"]) ?? ""
        let checked = ["codex-cli 0.179.", "codex-cli 0.180."].contains { installed.hasPrefix($0) }
        let on = after.filter { $0.value && Self.tools.contains($0.key) && !(checked && $0.key == "unified_exec") }
        guard after["shell_tool"] == false, on.isEmpty else {
            let version = (Self.run(path, ["--version"]) ?? "this Codex").trimmingCharacters(in: .whitespacesAndNewlines)
            throw BrainError("I could not switch off the tools in \(version) (\((on.keys.sorted() + (after["shell_tool"] == false ? [] : ["shell_tool"])).joined(separator: ", "))), so I did not start it. OsmoDive is checked with Codex 0.179 and 0.180.", code: "codex_tools_on", canRetry: false)
        }
        guard let list = Self.run(path, disable + ["mcp", "list", "--json"]),
              let servers = try? JSONSerialization.jsonObject(with: Data(list.utf8)) as? [[String: Any]] else { throw BrainError("I could not read the MCP servers in Codex, so I did not start it.", code: "codex_mcp_unreadable") }
        let plain = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")
        let names = servers.compactMap { $0["name"] as? String }.filter { !$0.isEmpty && $0.unicodeScalars.allSatisfy(plain.contains) }
        guard names.count == servers.count else { throw BrainError("I could not switch off an MCP server in Codex, so I did not start it.", code: "codex_mcp_name", canRetry: false) }

        let p = Process(), stdin = Pipe(), stdout = Pipe()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = ["app-server"] + disable + ["-c", "web_search=\"disabled\"", "-c", "model_provider=\"openai\""] + names.flatMap { ["-c", "mcp_servers.\($0).enabled=false"] }
        p.environment = Self.environment(path)
        p.currentDirectoryURL = folder
        p.standardInput = stdin; p.standardOutput = stdout; p.standardError = FileHandle.nullDevice
        _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        stdout.fileHandleForReading.readabilityHandler = { [weak self, weak p] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil }
            self?.queue.async {
                guard let self, let p, p === self.process else { return }
                if data.isEmpty { self.teardown(BrainError("Codex stopped. Update Codex and try again.", code: "codex_exited")) } else { self.read(data) }
            }
        }
        buffer = Data(); ready = false
        do { try p.run() } catch { throw BrainError("Codex could not start. Reinstall it, or choose another AI model.", code: "codex_start_failed") }
        process = p; input = stdin.fileHandleForWriting
        ask("initialize", ["clientInfo": ["name": "osmodive", "title": "OsmoDive", "version": "0.4.0"], "capabilities": ["experimentalApi": true]]) { [weak self] result, error in
            guard let self else { return }
            guard result != nil else { return self.teardown(BrainError(error ?? "Codex did not start.", code: "codex_start_failed")) }
            self.send(["method": "initialized", "params": [String: Any]()])
            self.ask("account/read", ["refreshToken": false]) { result, _ in
                // An API key sign-in would cost money per request, which is not what was chosen.
                guard (result?["account"] as? [String: Any])?["type"] as? String == "chatgpt" else {
                    return self.teardown(BrainError("Codex is not signed in with ChatGPT. Run codex login in Terminal, then try again.", code: "codex_signed_out", canRetry: false))
                }
                self.ready = true
                let next = self.waiting; self.waiting = []
                next.forEach { self.begin($0.0, $0.1, $0.2) }
            }
        }
    }

    private func teardown(_ error: Error) {
        // Also the requests whose thread was still starting: their answer can never come now.
        let old = process, all = Array(open.values)
        process = nil; input = nil; ready = false; asked = [:]; turns = [:]; waiting = []
        if old?.isRunning == true { old?.terminate() }
        all.forEach { close($0, error) }
    }

    private func send(_ message: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: message) else { return }
        data.append(10)
        try? input?.write(contentsOf: data)
    }

    private func ask(_ method: String, _ params: [String: Any], _ then: @escaping ([String: Any]?, String?) -> Void) {
        number += 1
        asked[number] = then
        send(["id": number, "method": method, "params": params])
    }

    private func read(_ data: Data) {
        buffer.append(data)
        while let end = buffer.firstIndex(of: 10) {
            let line = Data(buffer[buffer.startIndex..<end])
            buffer = Data(buffer[buffer.index(after: end)...])
            guard let m = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
            guard let method = m["method"] as? String else {
                guard let id = m["id"] as? Int, let then = asked.removeValue(forKey: id) else { continue }
                let error = (m["error"] as? [String: Any]).map { "ChatGPT: \(($0["message"] as? String ?? "request failed").prefix(160))" }
                then(error == nil ? m["result"] as? [String: Any] ?? [:] : nil, error)
                continue
            }
            let p = m["params"] as? [String: Any] ?? [:]
            let thread = p["threadId"] as? String ?? "", t = turns[thread]
            if let id = m["id"] {
                // Codex asks for permission to use something. The answer is always no.
                send(["id": id, "error": ["code": -32601, "message": "Not supported"] as [String: Any]])
                if let t { drop(t, BrainError("ChatGPT tried to use a tool, so I stopped.", code: "codex_tool_use")) }
                continue
            }
            guard let t else { continue }
            t.last = .now
            switch method {
            case "item/started":
                let kind = (p["item"] as? [String: Any])?["type"] as? String ?? ""
                if !Self.textOnly.contains(kind) { drop(t, BrainError("ChatGPT tried to use a tool, so I stopped.", code: "codex_tool_use")) }
                // A new message is a new line, so "see" and "see" never become "seesee".
                else if kind == "agentMessage" { for line in t.lines.end() { t.said = true; t.reply.yield(line) } }
            case "item/agentMessage/delta":
                for line in t.lines.add(p["delta"] as? String ?? "") { t.said = true; t.reply.yield(line) }
            case "error":
                // Codex may try again by itself. Once a step was given, a second try could repeat it.
                if p["willRetry"] as? Bool == true, !t.said { t.lines = Reply(); continue }
                if let no = Self.rejected(p["error"] as? [String: Any], model: model) { drop(t, no); continue }
                let failed = Self.failure(p["error"] as? [String: Any], or: "request failed")
                drop(t, failed)
                if failed.code == "codex_signed_out" { teardown(failed) }
            case "turn/completed":
                turns[thread] = nil
                let turn = p["turn"] as? [String: Any]
                if turn?["status"] as? String == "completed" {
                    t.lines.end().forEach { t.reply.yield($0) }
                    close(t, nil)
                } else if let no = Self.rejected(turn?["error"] as? [String: Any], model: model) {
                    close(t, no)
                } else {
                    let failed = Self.failure(turn?["error"] as? [String: Any], or: "request stopped")
                    close(t, failed)
                    if failed.code == "codex_signed_out" { teardown(failed) }
                }
            default: break
            }
        }
    }

    /// Codex's own kind of error, from `codexErrorInfo`: a plain name, or an object with one key such as {"httpConnectionFailed": {...}}.
    static func info(_ error: [String: Any]?) -> String? {
        if let name = error?["codexErrorInfo"] as? String { return name }
        return (error?["codexErrorInfo"] as? [String: Any])?.keys.sorted().first
    }

    /// A failed turn. The code comes from Codex's error kind, never from the message.
    /// A signed-out login or a used-up plan fails the same way on every try, so those end the request at once.
    static func failure(_ error: [String: Any]?, or fallback: String) -> BrainError {
        let said = "ChatGPT: \((error?["message"] as? String ?? fallback).prefix(160))"
        switch info(error) {
        case "unauthorized": return BrainError("Codex is signed out of ChatGPT. Run codex login in Terminal, then try again.", code: "codex_signed_out", canRetry: false)
        case "usageLimitExceeded": return BrainError(said + " Wait until it resets, or choose another AI model.", code: "codex_limit", canRetry: false)
        case "contextWindowExceeded": return BrainError(said, code: "codex_context_full")
        case "internalServerError", "httpConnectionFailed", "responseStreamConnectionFailed", "responseStreamDisconnected", "responseTooManyFailedAttempts", "serverOverloaded":
            return BrainError(said, code: "codex_server")
        default: return BrainError(said, code: "codex_error")
        }
    }

    /// The plan does not offer the chosen model, as in "The 'gpt-x' model is not supported when using Codex with a ChatGPT account".
    /// Asking again gives the same answer, so the request ends at once with a plain line.
    static func rejected(_ error: [String: Any]?, model: String) -> ModelRejected? {
        guard let error else { return nil }
        let text = error["message"] as? String ?? ""
        guard error["codexErrorInfo"] as? String == "modelNotFound" || text.contains("not supported when using Codex with a ChatGPT account") else { return nil }
        // The name in the message, else the one OsmoDive asked for.
        let named = text.range(of: #"'[^']{1,60}'"#, options: .regularExpression).map { String(text[$0].dropFirst().dropLast()) }
        return ModelRejected(model: named ?? (model.isEmpty ? nil : model))
    }

    /// No API keys and nothing else Codex does not need.
    private static func environment(_ path: String) -> [String: String] {
        let keep: Set<String> = ["HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "CODEX_HOME", "HTTPS_PROXY", "HTTP_PROXY", "NO_PROXY", "SSL_CERT_FILE", "SSL_CERT_DIR"]
        var env = ProcessInfo.processInfo.environment.filter { keep.contains($0.key) }
        let real = URL(fileURLWithPath: path).resolvingSymlinksInPath().deletingLastPathComponent().path
        env["PATH"] = "\((path as NSString).deletingLastPathComponent):\(real):/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        return env
    }

    /// Each feature this Codex version knows, and whether it is on. Unclear rows count as on.
    private static func features(_ path: String, _ flags: [String]) -> [String: Bool] {
        var found: [String: Bool] = [:]
        for row in (run(path, flags + ["features", "list"]) ?? "").split(separator: "\n") {
            let words = row.split(whereSeparator: \.isWhitespace)
            guard let name = words.first, name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }), !name.hasPrefix("-") else { continue }
            found[String(name)] = words.last != "false"
        }
        return found
    }

    /// The models Codex recommends for this ChatGPT plan. Default first. Uses none of the plan.
    public static func models(executable: String? = CodexSession.executable()) async throws -> [String] {
        try await allModels(executable: executable).main
    }

    /// Every model this ChatGPT plan can use: the recommended ones, then the ones Codex hides from its own menu.
    public static func allModels(executable: String? = CodexSession.executable()) async throws -> ModelList {
        guard let path = executable else { throw BrainError("Codex is not installed. Install it and sign in with ChatGPT.") }
        return try await Task.detached { try listModels(path) }.value
    }

    private static func listModels(_ path: String) throws -> ModelList {
        let p = Process(), stdin = Pipe(), stdout = Pipe()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = ["app-server", "-c", "model_provider=\"openai\""]
        p.environment = environment(path)
        p.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        p.standardInput = stdin; p.standardOutput = stdout; p.standardError = FileHandle.nullDevice
        _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try p.run()
        defer { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 15) { if p.isRunning { p.terminate() } }
        let input = stdin.fileHandleForWriting, output = stdout.fileHandleForReading
        var buffer = Data()
        func send(_ m: [String: Any]) throws {
            var data = try JSONSerialization.data(withJSONObject: m); data.append(10)
            try input.write(contentsOf: data)
        }
        func reply(_ id: Int) throws -> [String: Any] {
            while true {
                if let end = buffer.firstIndex(of: 10) {
                    let line = Data(buffer[buffer.startIndex..<end]); buffer = Data(buffer[buffer.index(after: end)...])
                    guard let m = try? JSONSerialization.jsonObject(with: line) as? [String: Any], m["id"] as? Int == id else { continue }
                    if let e = m["error"] as? [String: Any] { throw BrainError("ChatGPT: \((e["message"] as? String ?? "request failed").prefix(160))") }
                    return m["result"] as? [String: Any] ?? [:]
                }
                let more = output.availableData
                guard !more.isEmpty else { throw BrainError("Codex stopped before it listed the models. Update Codex and try again.") }
                buffer.append(more)
            }
        }
        try send(["id": 1, "method": "initialize", "params": ["clientInfo": ["name": "osmodive", "title": "OsmoDive", "version": "0.4.0"], "capabilities": ["experimentalApi": true]]])
        _ = try reply(1)
        try send(["method": "initialized", "params": [String: Any]()])
        try send(["id": 2, "method": "account/read", "params": ["refreshToken": false]])
        guard (try reply(2)["account"] as? [String: Any])?["type"] as? String == "chatgpt" else {
            throw BrainError("Codex is not signed in with ChatGPT. Run codex login in Terminal.")
        }
        // includeHidden also returns models Codex leaves out of its own menu. Older Codex versions ignore it.
        var rows: [[String: Any]] = [], cursor: String?, id = 2
        repeat {
            id += 1
            var params: [String: Any] = ["includeHidden": true]
            if let cursor { params["cursor"] = cursor }
            try send(["id": id, "method": "model/list", "params": params])
            let page = try reply(id)
            rows += page["data"] as? [[String: Any]] ?? []
            cursor = page["nextCursor"] as? String
        } while cursor != nil && id < 12
        return ModelList.codex(rows)
    }

    /// Runs a short Codex command and returns what it printed, or nil when it failed.
    private static func run(_ path: String, _ arguments: [String]) -> String? {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: path); p.arguments = arguments; p.environment = environment(path)
        p.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        p.standardInput = FileHandle.nullDevice; p.standardOutput = out; p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        DispatchQueue.global().asyncAfter(deadline: .now() + 10) { if p.isRunning { p.terminate() } }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return p.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
    }
}
