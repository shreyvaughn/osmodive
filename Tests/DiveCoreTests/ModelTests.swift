import Foundation
import Testing
@testable import DiveCore

/// Answers HTTP requests inside the test. Nothing goes to the network.
private final class FakeServer: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var replies: [String: (status: Int, headers: [String: String], body: String)] = [:]
    nonisolated(unsafe) static var seen: [String: URLRequest] = [:]
    nonisolated(unsafe) static var bodies: [String: Data] = [:]
    static let lock = NSLock()
    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for r: URLRequest) -> URLRequest { r }
    override func startLoading() {
        let host = request.url!.host!, both = host + request.url!.path
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable { let n = stream.read(&buffer, maxLength: buffer.count); if n <= 0 { break }; body.append(buffer, count: n) }
        }
        // A reply for host plus path wins over one for the whole host.
        Self.lock.lock(); Self.seen[host] = request; Self.seen[both] = request; Self.bodies[both] = body
        let reply = Self.replies[both] ?? Self.replies[host]!; Self.lock.unlock()
        let answer = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: nil, headerFields: reply.headers)!
        if let to = reply.headers["Location"] { client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: URL(string: to)!), redirectResponse: answer) }
        client?.urlProtocol(self, didReceive: answer, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}

    static func session(_ host: String, _ status: Int = 200, _ headers: [String: String] = [:], _ body: String, key: String? = nil) -> ServerSession {
        lock.lock(); replies[host] = (status, headers, body); lock.unlock()
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [FakeServer.self]
        return ServerSession(URL(string: "https://\(host)/v1")!, model: "m", key: key, local: false, configuration: c)
    }
    static func request(_ host: String) -> URLRequest? { lock.lock(); defer { lock.unlock() }; return seen[host] }
    static func body(_ hostAndPath: String) -> [String: Any]? {
        lock.lock(); defer { lock.unlock() }
        return bodies[hostAndPath].flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }
    /// A server on this Mac, such as Ollama or LM Studio.
    static func local(_ host: String, _ replies: [String: (Int, String)]) -> ServerSession {
        lock.lock(); for (path, r) in replies { self.replies[host + path] = (r.0, [:], r.1) }; lock.unlock()
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [FakeServer.self]
        return ServerSession(URL(string: "http://\(host)/v1")!, model: "qwen3:4b", key: nil, local: true, configuration: c)
    }
}

private func chunk(_ text: String, _ finish: String? = nil) -> String {
    let row: [String: Any] = ["choices": [["delta": ["content": text], "finish_reason": finish as Any? ?? NSNull()] as [String: Any]]]
    return "data: " + String(decoding: try! JSONSerialization.data(withJSONObject: row), as: UTF8.self) + "\n\n"
}

private func collect(_ brain: Brain, _ turn: String = "hi") async -> (lines: [String], error: String?) {
    var lines: [String] = []
    do { for try await l in brain.lines(for: turn) { lines.append(l) }; return (lines, nil) } catch { return (lines, error.localizedDescription) }
}

@Test func serverRepliesBecomeSteps() async {
    let s = FakeServer.session("good.test", 200, [:], chunk("cli") + chunk("ck 8\nlo") + chunk("ok", "stop") + "data: [DONE]\n\n", key: "k1")
    let r = await collect(s)
    #expect(r.lines == ["click 8", "look"]); #expect(r.error == nil)
    #expect(FakeServer.request("good.test")?.url?.path == "/v1/chat/completions")
    #expect(FakeServer.request("good.test")?.value(forHTTPHeaderField: "Authorization") == "Bearer k1")
}

@Test func brokenServerRepliesNeverRunHalfALine() async {
    var r = await collect(FakeServer.session("cut.test", 200, [:], chunk("click 8\nclick 1")))
    #expect(r.lines == ["click 8"]); #expect(r.error != nil)
    r = await collect(FakeServer.session("long.test", 200, [:], chunk("click 8\nclick 1", "length")))
    #expect(r.lines == ["click 8"]); #expect(r.error != nil)
}

@Test func serverErrorsDoNotShowTheServersWords() async {
    let r = await collect(FakeServer.session("denied.test", 401, [:], "bad key k2", key: "k2"))
    #expect(r.lines.isEmpty); #expect(r.error?.contains("key") == true); #expect(r.error?.contains("k2") == false)
}

@Test func redirectsAreNotFollowed() async {
    let r = await collect(FakeServer.session("moved.test", 307, ["Location": "https://other.test/v1/chat/completions"], "", key: "k3"))
    #expect(r.lines.isEmpty); #expect(r.error != nil); #expect(FakeServer.request("other.test") == nil)
}

@Test func thinkingIsLeftOut() {
    var r = Reply()
    #expect(r.add("<think>I could click 4\nclick 5\n</think>\nclick 8\n") == ["click 8"])
    #expect(r.add("<think>x</think>look") == []); #expect(r.end() == ["look"])
    #expect(r.add("I think</think>\nlook\n") == ["look"])
}

private func ndjson(_ rows: [[String: Any]]) -> String {
    rows.map { String(decoding: try! JSONSerialization.data(withJSONObject: $0), as: UTF8.self) + "\n" }.joined()
}

@Test func ollamaGetsItsOwnChatWithThinkingOffAndRoomForTheRules() async {
    // What Qwen3 sends with thinking on: hidden thinking first, sometimes a <think> block in the text too.
    let stream = ndjson([
        ["message": ["role": "assistant", "content": "", "thinking": "The owner wants a new tab. Maybe I should open Safari"], "done": false],
        ["message": ["role": "assistant", "content": "<think>open Safari\n</think>\nkey cmd"], "done": false],
        ["message": ["role": "assistant", "content": "+t\nlo"], "done": false],
        ["message": ["role": "assistant", "content": "ok"], "done": false],
        ["message": ["role": "assistant", "content": ""], "done": true, "done_reason": "stop"],
    ])
    let s = FakeServer.local("ollama.test", ["/api/version": (200, #"{"version":"0.40.25"}"#),
                                               "/api/show": (200, #"{"thinking":{"values":[true,false],"default":true}}"#), "/api/chat": (200, stream)])
    let r = await collect(s)
    #expect(r.lines == ["key cmd+t", "look"]); #expect(r.error == nil)
    #expect(FakeServer.request("ollama.test/api/chat") != nil)
    #expect(FakeServer.request("ollama.test/v1/chat/completions") == nil)
    let body = FakeServer.body("ollama.test/api/chat")
    #expect(body?["think"] as? Bool == false)
    #expect(body?["shift"] as? Bool == false); #expect(body?["truncate"] as? Bool == false)
    #expect(body?["keep_alive"] as? String == "30m")
    let options = body?["options"] as? [String: Any]
    #expect(options?["num_ctx"] as? Int == ServerSession.context); #expect(options?["num_predict"] as? Int == ServerSession.answer)
    let messages = body?["messages"] as? [[String: Any]]
    #expect(messages?.first?["role"] as? String == "system"); #expect((messages?.first?["content"] as? String)?.contains("Output only step lines") == true)
}

@Test func theRulesAndAppsFitTheLocalContext() {
    // About 4 characters a token in English. A busy turn is the rest; the answer gets its own room.
    let apps = (1...150).map { "Some App Name \($0)" }
    let prompt = Prompt.instructions(apps: apps)
    #expect(prompt.count / 4 + ServerSession.answer < ServerSession.context / 2, "\(prompt.count) characters")
}

@Test func aLocalModelThatOnlyThinksSaysSo() async {
    let stream = ndjson([["message": ["role": "assistant", "content": "", "thinking": "Hmm, let me think"], "done": false],
                         ["message": ["role": "assistant", "content": ""], "done": true, "done_reason": "length"]])
    let s = FakeServer.local("thinker.test", ["/api/version": (200, #"{"version":"0.40.25"}"#),
                                                 "/api/show": (200, #"{"thinking":{"values":[true],"default":true}}"#), "/api/chat": (200, stream)])
    let r = await collect(s)
    #expect(r.lines.isEmpty); #expect(r.error?.contains("thinking") == true)
    // Told not to think, qwen3:4b writes its thoughts into the answer, where a line could run as a step.
    #expect(FakeServer.body("thinker.test/api/chat")?["think"] as? Bool == true)
}

@Test func ollamaSaysHowAModelThinks() {
    func kind(_ json: String) -> ServerSession.Ollama { .from(try! JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String: Any]) }
    #expect(kind(#"{"thinking":{"values":[true]}}"#) == .always(nil))
    #expect(kind(#"{"thinking":{"values":["high","low","medium"]}}"#) == .always("low"))
    #expect(kind(#"{"thinking":{"values":[false,true]}}"#) == .quiet)
    #expect(kind(#"{"thinking":{"values":[false]}}"#) == .quiet)
    #expect(kind("{}") == .quiet)
}

@Test func warmingUpTakesOneToken() async throws {
    let s = FakeServer.local("warm.test", ["/api/version": (200, #"{"version":"0.40.25"}"#), "/api/show": (200, "{}"),
                                           "/api/chat": (200, ndjson([["message": ["content": "d"], "done": true, "done_reason": "length"]]))])
    s.warm()
    for _ in 0..<100 where FakeServer.body("warm.test/api/chat") == nil { try await Task.sleep(for: .milliseconds(20)) }
    let options = FakeServer.body("warm.test/api/chat")?["options"] as? [String: Any]
    #expect(options?["num_predict"] as? Int == 1); #expect(options?["num_ctx"] as? Int == ServerSession.context)
}

@Test func otherLocalServersKeepTheOpenAIFormatAndDropReasoning() async {
    func reasoning(_ text: String) -> String {
        let row: [String: Any] = ["choices": [["delta": ["reasoning_content": text], "finish_reason": NSNull()] as [String: Any]]]
        return "data: " + String(decoding: try! JSONSerialization.data(withJSONObject: row), as: UTF8.self) + "\n\n"
    }
    let s = FakeServer.local("lmstudio.test", ["/api/version": (404, "not found"),
                                                "/v1/chat/completions": (200, reasoning("click 3 maybe") + chunk("click 8\n") + chunk("done", "stop") + "data: [DONE]\n\n")])
    let r = await collect(s)
    #expect(r.lines == ["click 8", "done"]); #expect(r.error == nil)
    let body = FakeServer.body("lmstudio.test/v1/chat/completions")
    #expect(body?["max_tokens"] as? Int == ServerSession.localAnswer); #expect(body?["think"] == nil)
}

@Test func paidServersGetNoLocalSettings() async {
    let s = FakeServer.session("paid.test", 200, [:], chunk("done", "stop") + "data: [DONE]\n\n", key: "k4")
    _ = await collect(s)
    let body = FakeServer.body("paid.test/v1/chat/completions")
    #expect(body != nil); #expect(body?["max_tokens"] == nil); #expect(body?["think"] == nil)
    #expect(FakeServer.request("paid.test/api/version") == nil)
}

@Test func serverAddressesAreChecked() throws {
    #expect(try ModelChoice(.local, address: "http://localhost:11434/v1").server().port == 11434)
    #expect(try ModelChoice(.api, address: "https://api.openai.com/v1").server().host == "api.openai.com")
    for bad in ["http://api.example.com/v1", "ftp://x.com", "https://me:pw@x.com/v1", "https://x.com/v1?key=1", "", "x.com"] {
        #expect(throws: BrainError.self) { try ModelChoice(.api, address: bad).server() }
    }
    #expect(throws: BrainError.self) { try ModelChoice(.local, address: "https://example.com/v1").server() }
    #expect(ModelChoice(.api, address: "https://a.com/v1").keyName != ModelChoice(.api, address: "https://b.com/v1").keyName)
}

/// A stand-in for the Codex program. No account and no network.
func fakeCodex(_ mode: String) throws -> (path: String, folder: URL) {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("codex-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let path = folder.appendingPathComponent("codex").path
    let script = """
    #!/usr/bin/python3
    import sys, json, os
    mode, args = "\(mode)", sys.argv[1:]
    if args == ["--version"]: print("codex-cli " + {"newer": "0.181.0", "next": "0.180.0"}.get(mode, "0.179.0")); sys.exit()
    if args[-2:] == ["features", "list"]:
        for f in (["shell_tool", "plugins", "brand_new_tool", "unified_exec"] if mode != "old" else ["other"]):
            # Codex 0.179 reports unified_exec as on even when it is switched off.
            stuck = (mode == "stuck" and f == "plugins") or (mode in ("unified", "next", "shell", "newer") and f == "unified_exec") or (mode == "shell" and f == "shell_tool")
            print(f, "stable", "true" if f not in args or stuck else "false")
        sys.exit()
    if "mcp" in args: print(json.dumps([{"name": "notes"}] if mode != "odd" else [{"name": "a.b"}])); sys.exit()
    open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "args"), "w").write(json.dumps([args, sorted(os.environ)]))
    def send(**m): print(json.dumps(m), flush=True)
    def event(name, **p): send(method=name, params=dict(p, threadId="t1"))
    for line in sys.stdin:
        m = json.loads(line); i, name = m.get("id"), m.get("method")
        if name == "initialize": send(id=i, result={})
        elif name == "account/read": send(id=i, result={"account": {"type": "apiKey" if mode == "key" else "chatgpt"}})
        elif name == "thread/start":
            if mode == "die": sys.exit()   # Codex ends while the thread starts
            if mode == "slow":   # the test says when the thread is ready, so a busy computer changes nothing
                import time
                go = os.path.join(os.path.dirname(os.path.abspath(__file__)), "go")
                for _ in range(1000):
                    if os.path.exists(go): break
                    time.sleep(0.01)
            send(id=i, result={"thread": {"id": "t1"}, "approvalPolicy": "never", "sandbox": {"type": "dangerFullAccess" if mode == "open" else "readOnly"}})
        elif name == "turn/start":
            open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "asked"), "w").close()
            send(id=i, result={"turn": {"id": "u1"}})
            if mode == "retry": event("error", willRetry=True, error={"message": "reconnecting"})
            if mode == "unauth": event("error", willRetry=False, error={"message": "401 Unauthorized", "codexErrorInfo": "unauthorized"}); continue
            if mode == "used":
                event("turn/completed", turn={"id": "u1", "status": "failed", "error": {"message": "You've hit your usage limit.", "codexErrorInfo": "usageLimitExceeded"}}); continue
            if mode == "busy":
                event("turn/completed", turn={"id": "u1", "status": "failed", "error": {"message": "stream lost", "codexErrorInfo": {"responseStreamDisconnected": {"httpStatusCode": None}}}}); continue
            if mode == "parts":
                for part in ["see", "see"]:
                    event("item/started", item={"type": "agentMessage"}); event("item/agentMessage/delta", delta=part)
                event("turn/completed", turn={"id": "u1", "status": "completed"}); continue
            event("item/agentMessage/delta", delta="click 8\\nlo")
            if mode == "tool": event("item/started", item={"type": "commandExecution"})
            event("item/agentMessage/delta", delta="ok")
            event("turn/completed", turn={"id": "u1", "status": "failed" if mode == "fail" else "completed", "error": {"message": "limit"}})
    """
    try script.write(toFile: path, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
    return (path, folder)
}

private func ask(_ mode: String) async throws -> (lines: [String], error: String?, args: String) {
    let fake = try fakeCodex(mode)
    defer { try? FileManager.default.removeItem(at: fake.folder) }
    let s = CodexSession(model: "", effort: "low", folder: fake.folder, executable: fake.path)
    let r = await collect(s)
    s.stop()
    return (r.lines, r.error, (try? String(contentsOf: fake.folder.appendingPathComponent("args"), encoding: .utf8)) ?? "")
}

@Test func chatGPTRepliesBecomeSteps() async throws {
    let r = try await ask("good")
    #expect(r.lines == ["click 8", "look"]); #expect(r.error == nil)
    for part in ["\"--disable\", \"shell_tool\"", "\"--disable\", \"brand_new_tool\"", "mcp_servers.notes.enabled=false", "web_search="] { #expect(r.args.contains(part), "\(part)") }
    #expect(!r.args.contains("_API_KEY"))
    // unified_exec only runs commands for the shell tool, so with the shell tool off Codex still starts.
    // Two messages are two lines.
    #expect(try await ask("parts").lines == ["see", "see"])
    let u = try await ask("unified")
    #expect(u.lines == ["click 8", "look"]); #expect(u.error == nil)
    let n = try await ask("next")
    #expect(n.lines == ["click 8", "look"]); #expect(n.error == nil)
}

@Test func chatGPTStopsWhenItShouldNotGoOn() async throws {
    for (mode, word) in [("tool", "tool"), ("fail", "limit")] {
        let r = try await ask(mode)
        #expect(r.lines == ["click 8"]); #expect(r.error?.contains(word) == true, "\(mode)")
    }
    for mode in ["old", "odd", "key", "stuck", "open", "shell", "newer"] {
        let r = try await ask(mode)
        #expect(r.lines.isEmpty); #expect(r.error != nil, "\(mode)")
    }
}

@Test func chatGPTWaitsForItsOwnRetry() async throws {
    let r = try await ask("retry")
    #expect(r.lines == ["click 8", "look"]); #expect(r.error == nil)
}

@Test func cancelledEarlyPlansUseNothing() async throws {
    let fake = try fakeCodex("slow")
    defer { try? FileManager.default.removeItem(at: fake.folder) }
    let s = CodexSession(model: "", effort: "low", folder: fake.folder, executable: fake.path)
    let started = fake.folder.appendingPathComponent("args").path, asked = fake.folder.appendingPathComponent("asked").path
    let plan = Task { await collect(s) }
    for _ in 0..<100 where !FileManager.default.fileExists(atPath: started) { try await Task.sleep(for: .milliseconds(50)) }
    #expect(FileManager.default.fileExists(atPath: started))
    try await Task.sleep(for: .milliseconds(200))
    plan.cancel()
    _ = await plan.value
    try Data().write(to: fake.folder.appendingPathComponent("go"))
    try await Task.sleep(for: .milliseconds(900))
    #expect(!FileManager.default.fileExists(atPath: asked))
    s.stop()
}

@Test func picturesGoToTheServerOnlyWhenTaken() async throws {
    let s = FakeServer.session("eyes.test", 200, [:], chunk("done", "stop") + "data: [DONE]\n\n")
    for try await _ in s.lines(for: "hi", picture: Glimpse(jpeg: Data([1, 2, 3]), width: 10, height: 10, area: .zero, whole: false)) {}
    let r = try #require(FakeServer.request("eyes.test")), stream = try #require(r.httpBodyStream)
    stream.open(); defer { stream.close() }
    var bytes = [UInt8](repeating: 0, count: 200_000); let n = stream.read(&bytes, maxLength: bytes.count)
    let body = String(decoding: bytes[0..<max(0, n)], as: UTF8.self).replacingOccurrences(of: "\\/", with: "/")
    #expect(body.contains("data:image/jpeg;base64,AQID"))
}

/// Uses the real Claude plan, so it runs only when asked: DIVE_LIVE=/path/to/picture.jpg swift test --filter liveClaudeSees
@Test(.enabled(if: ProcessInfo.processInfo.environment["DIVE_LIVE"] != nil)) func liveClaudeSees() async throws {
    let s = ClaudeSession(model: "claude-sonnet-5-5", quick: true, folder: FileManager.default.temporaryDirectory, apps: ["Notes", "Claude"])
    defer { s.stop() }
    _ = await collect(s, "App: none\nTargets:\n(none)\nRequest: reply done")
    try await liveSees(s, "claude", remembers: true)
}

/// The same requests for every AI: pick a window by place, click by name, ask for a picture only when allowed, point inside one.
private func liveSees(_ s: Brain, _ name: String, remembers: Bool) async throws {
    let jpeg = try Data(contentsOf: URL(fileURLWithPath: ProcessInfo.processInfo.environment["DIVE_LIVE"]!))
    func ask(_ request: String, _ windows: [Place]? = nil, _ pictures: Bool = true, _ g: Glimpse? = nil, _ did: [String] = []) async throws -> [String] {
        let t = Prompt.turn(app: "Canvas", targets: [Target(role: "window button", label: "close"), Target(role: "button", label: "Settings")], request: request, history: did,
                            windows: windows, screens: [CGRect(x: 0, y: 0, width: 1728, height: 1117)], pictures: pictures, picture: g)
        let began = ContinuousClock.now; var out: [String] = []
        for try await l in s.lines(for: t, picture: g) { out.append(l) }
        print("LIVE \(name) \(request) | pictures \(pictures) | \(out) | \(began.duration(to: .now))")
        return out
    }
    let places = [Place(app: "Claude", rect: CGRect(x: 0, y: 600, width: 900, height: 500), pid: 1), Place(app: "Canvas", rect: CGRect(x: 900, y: 600, width: 800, height: 500), pid: 3), Place(app: "Notes", rect: CGRect(x: 0, y: 40, width: 900, height: 540), pid: 2)]
    #expect(try await ask("close the app above Claude", places).first == "window 3", "\(name)")
    #expect(try await ask("click Settings").first?.hasPrefix("click 2") == true, "\(name)")
    #expect(try await ask("click the red box in the drawing").contains("see"), "\(name)")
    #expect(try await ask("click the red box in the drawing", nil, false).allSatisfy { !$0.hasPrefix("see") }, "\(name)")
    let g = Glimpse(jpeg: jpeg, width: 1280, height: 800, area: CGRect(x: 0, y: 0, width: 1280, height: 800), whole: false)
    let last = try await ask("click the red box in the drawing", nil, true, g)
    if case .point(let x, let y, _)? = last.first.flatMap(Step.parse) { #expect((900..<1060).contains(x) && (500..<560).contains(y), "\(name)") } else { Issue.record("\(name) no point: \(last)") }
    guard remembers else { return }
    // Within the request it still knows the picture. After forget() it does not.
    func recall() async throws -> String { try await ask("Say the exact x and y of the red box in the picture you got earlier in this conversation. If you never got a picture, say none.", nil, false).joined(separator: " ") }
    #expect(try await recall().contains("980"))
    s.forget()
    #expect(try await !recall().contains("980"))
}

/// Uses the real ChatGPT plan through Codex, so it runs only when asked: DIVE_LIVE_CHATGPT=1 swift test --filter liveChatGPTModels
@Test(.enabled(if: ProcessInfo.processInfo.environment["DIVE_LIVE_CHATGPT"] != nil)) func liveChatGPTModels() async throws {
    let models = try await CodexSession.models()
    print("LIVE ChatGPT models: \(models)")
    #expect(!models.isEmpty)
    for model in models {
        let s = CodexSession(model: model, effort: "medium", folder: FileManager.default.temporaryDirectory, apps: ["Notes"])
        defer { s.stop() }
        let t = Prompt.turn(app: "Notes", targets: [Target(role: "button", label: "New Note"), Target(role: "button", label: "Settings")], request: "click Settings", history: [],
                            windows: nil, screens: [CGRect(x: 0, y: 0, width: 1728, height: 1117)], pictures: false, picture: nil)
        let began = ContinuousClock.now; var out: [String] = []
        for try await l in s.lines(for: t, picture: nil) { out.append(l) }
        print("LIVE \(model) | \(out) | \(began.duration(to: .now))")
        #expect(out.first?.hasPrefix("click 2") == true)
    }
}

/// ChatGPT gets the same live requests as Claude, on every model the plan offers, quick and strong.
/// The engine sends the picture again each round, so ChatGPT needs no memory of it: DIVE_LIVE=/path/to/picture.jpg DIVE_LIVE_CHATGPT=1 swift test --filter liveChatGPTSees
@Test(.enabled(if: ProcessInfo.processInfo.environment["DIVE_LIVE"] != nil && ProcessInfo.processInfo.environment["DIVE_LIVE_CHATGPT"] != nil)) func liveChatGPTSees() async throws {
    for model in try await CodexSession.models() {
        for effort in ["medium", "high"] {
            let s = CodexSession(model: model, effort: effort, folder: FileManager.default.temporaryDirectory, apps: ["Notes", "Claude"])
            defer { s.stop() }
            try await liveSees(s, "\(model)/\(effort)", remembers: false)
        }
    }
}

/// A fake command that prints the given text, whatever it is asked.
private func fakeTool(_ printed: String) throws -> String {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dive-tool-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let path = folder.appendingPathComponent("tool").path
    try "#!/bin/sh\ncat <<'END'\n\(printed)\nEND\nexit 1\n".write(toFile: path, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
    return path
}

@Test func connectionsAreFound() async throws {
    #expect(Connections.claudeState(nil) == .missing)
    #expect(Connections.claudeState(try fakeTool("{\n  \"loggedIn\": true,\n  \"authMethod\": \"claude.ai\"\n}")) == .ready)
    #expect(Connections.claudeState(try fakeTool("{\"loggedIn\": false}")) == .signedOut)
    // An older Claude Code without auth status works as before.
    #expect(Connections.claudeState(try fakeTool("error: unknown command 'auth'")) == .ready)
    // The JSON is read as JSON: spacing, a warning line before it and a false value in any layout.
    #expect(Connections.claudeState(try fakeTool("{\"loggedIn\" : false, \"x\": 1}")) == .signedOut)
    #expect(Connections.claudeState(try fakeTool("update available\n{\"loggedIn\":true}")) == .ready)
    #expect(Connections.loggedIn("{\"loggedIn\": false}") == false)
    #expect(Connections.loggedIn("{\"other\": 1}") == nil)
    #expect(Connections.loggedIn("") == nil)
    #expect(Connections.setupScript(.claude)?.contains("did not install") == true)
    #expect(Connections.codexState(nil) == .missing)
    #expect(Connections.codexState(try fakeTool("Logged in using ChatGPT")) == .ready)
    #expect(Connections.codexState(try fakeTool("Logged in using an API key - sk-proj-***")) == .signedOut)
    #expect(Connections.codexState(try fakeTool("Not logged in")) == .signedOut)
    let none = await Connections.detect(claude: nil, codex: nil, servers: [])
    #expect(none.best == nil && none.state(.local) == .missing && none.state(.api) == nil)
    #expect(Connections(claude: .signedOut, chatgpt: .ready).best == ModelChoice(.chatgpt))
    #expect(Connections(claude: .ready, chatgpt: .ready).best == ModelChoice(.claude))
    #expect(Connections(claude: .missing, chatgpt: .signedOut, local: .init(address: "http://localhost:11434/v1", model: "qwen")).best == nil)
    #expect(Connections.setupScript(.claude)?.contains("claude auth login") == true)
    #expect(Connections.setupScript(.chatgpt)?.contains("codex login") == true)
    #expect(Connections.setupScript(.api) == nil)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["DIVE_LIVE"] != nil)) func liveConnectionsOnThisMac() async {
    let c = await Connections.detect()
    print("LIVE connections:", c.claude, c.chatgpt, c.local.map(\.address) ?? "no local server", "best:", c.best?.kind.rawValue ?? "none")
    #expect(c.best != nil)
}

// MARK: - Model list, setup prompt and key help

private func fakeConfig(_ host: String, _ status: Int, _ body: String) -> URLSessionConfiguration {
    FakeServer.lock.lock(); FakeServer.replies[host] = (status, [:], body); FakeServer.lock.unlock()
    let c = URLSessionConfiguration.ephemeral
    c.protocolClasses = [FakeServer.self]
    return c
}

@Test func codexListPutsHiddenModelsUnderOther() {
    let rows: [[String: Any]] = [
        ["model": "gpt-reserve", "hidden": true], ["model": "gpt-6-luna", "hidden": false, "isDefault": true],
        ["model": "gpt-5.6-terra", "hidden": true], ["model": "gpt-5.6-luna", "hidden": false], ["model": "codex-auto-review", "hidden": true],
        ["id": "gpt-6-luna", "hidden": true],
    ]
    let list = ModelList.codex(rows)
    #expect(list.main == ["gpt-6-luna", "gpt-5.6-luna"])
    #expect(list.other == ["gpt-reserve", "gpt-5.6-terra"])
    #expect(list.note(for: "gpt-5.6-terra")?.contains("slower") == true)
    #expect(list.note(for: "gpt-6-luna") == nil)
    #expect(list.note(for: "") == nil)
}

@Test func setupPromptNamesTheRealFieldsAndKeepsTheKeyOutOfChat() {
    let t = SetupPrompt.text
    for name in ["\"AI Model\"", "\"Provider\"", "\"API key\"", "\"Local model\"", "\"Address\"", "\"Model\"", "\"Hard requests\"",
                 "\"Presets\"", "\"Models\"", "\"Use This AI\"", "\"Show OsmoDive\"", "\"Get a Key\"", "\"Paste\"", "\"Test\""] {
        #expect(t.contains(name), "\(name)")
    }
    #expect(t.contains("never ask me to paste my API key into this chat"))
    #expect(!t.contains("\u{2014}"))
    for preset in ModelChoice.presets { #expect(t.contains(preset.address), "\(preset.name)") }
}

@Test func pastedTextMustLookLikeAKeyForThatServer() {
    let openai = URL(string: "https://api.openai.com/v1"), router = URL(string: "https://openrouter.ai/api/v1")
    let gemini = URL(string: "https://generativelanguage.googleapis.com/v1beta/openai"), other = URL(string: "https://llm.example.com/v1")
    #expect(KeyHelp.key(in: "  sk-proj-abcdefghijklmnopqrstuvwxyz\n", for: openai) == "sk-proj-abcdefghijklmnopqrstuvwxyz")
    #expect(KeyHelp.key(in: "sk-or-v1-abcdefghijklmnopqrstuvwxyz", for: openai) == nil)
    #expect(KeyHelp.key(in: "sk-or-v1-abcdefghijklmnopqrstuvwxyz", for: router) != nil)
    #expect(KeyHelp.key(in: "sk-proj-abcdefghijklmnopqrstuvwxyz", for: router) == nil)
    #expect(KeyHelp.key(in: "AIzaSyAbcdefghijklmnopqrstuvwxyz012345", for: gemini) != nil)
    #expect(KeyHelp.key(in: "hello there this is a sentence", for: other) == nil)
    #expect(KeyHelp.key(in: "short", for: other) == nil)
    #expect(KeyHelp.key(in: "any-server-token-1234567890", for: other) != nil)
    #expect(KeyHelp.provider(for: router)?.page.host == "openrouter.ai")
    #expect(KeyHelp.provider(for: URL(string: "https://api.anthropic.com/v1"))?.page.absoluteString == "https://platform.claude.com/settings/keys")
    #expect(KeyHelp.provider(for: other) == nil)
}

@Test func scrubTakesOutTheKeyAndItsPieces() {
    let key = "sk-or-v1-SECRETSECRET1234"
    let s = KeyHelp.scrub("bad key \(key) and ...SECRET1234 end", key: key)
    #expect(!s.contains(key)); #expect(!s.contains("SECRET1234")); #expect(s.contains("[key]"))
}

@Test func keyCheckIsFreeAndPlain() async {
    let list = #"{"data":[{"id":"gpt-6-luna"},{"id":"other"}]}"#
    var r = await ServerSession.check(URL(string: "https://ok.test/v1")!, key: "k-123456789", model: "gpt-6-luna", configuration: fakeConfig("ok.test", 200, list))
    #expect(r.ok); #expect(r.line.contains("model is there"))
    #expect(FakeServer.request("ok.test")?.url?.path == "/v1/models")
    #expect(FakeServer.request("ok.test")?.httpMethod ?? "GET" == "GET")
    #expect(FakeServer.request("ok.test")?.value(forHTTPHeaderField: "Authorization") == "Bearer k-123456789")
    r = await ServerSession.check(URL(string: "https://nomodel.test/v1")!, key: "k-123456789", model: "missing", configuration: fakeConfig("nomodel.test", 200, list))
    #expect(!r.ok); #expect(r.line.contains("no model missing"))
    r = await ServerSession.check(URL(string: "https://denied.test/v1")!, key: "k-SECRET-99", model: "", configuration: fakeConfig("denied.test", 401, "bad key k-SECRET-99"))
    #expect(!r.ok); #expect(r.line == "The server did not accept this key.")
    r = await ServerSession.check(URL(string: "https://empty.test/v1")!, key: "  ", model: "", configuration: fakeConfig("empty.test", 200, list))
    #expect(!r.ok); #expect(FakeServer.request("empty.test") == nil)
}

/// Lists the real plan's models through Codex, which uses none of the plan: DIVE_LIVE_CODEX_LIST=1 swift test --filter liveCodexModelList
@Test(.enabled(if: ProcessInfo.processInfo.environment["DIVE_LIVE_CODEX_LIST"] != nil)) func liveCodexModelList() async throws {
    let list = try await CodexSession.allModels()
    print("LIVE Codex models: main \(list.main) other \(list.other)")
    #expect(!list.main.isEmpty)
}

@Test func claudeKeyCheckUsesAnthropicHeaders() async {
    let r = await ServerSession.check(URL(string: "https://api.anthropic.com/v1")!, key: "sk-ant-test-123456789", model: "claude-haiku-5-5",
                                      configuration: fakeConfig("api.anthropic.com", 200, #"{"data":[{"id":"claude-haiku-5-5"}]}"#))
    #expect(r.ok)
    let sent = FakeServer.request("api.anthropic.com")
    #expect(sent?.url?.path == "/v1/models")
    #expect(sent?.value(forHTTPHeaderField: "x-api-key") == "sk-ant-test-123456789")
    #expect(sent?.value(forHTTPHeaderField: "anthropic-version") == "2023-06-01")
    #expect(sent?.value(forHTTPHeaderField: "Authorization") == nil)
}

/// DIVE_LIVE_OLLAMA=qwen3:8b swift test --filter liveOllama. Needs a running Ollama that has the model. Nothing leaves this Mac.
@Test(.enabled(if: ProcessInfo.processInfo.environment["DIVE_LIVE_OLLAMA"] != nil)) func liveOllama() async {
    let model = ProcessInfo.processInfo.environment["DIVE_LIVE_OLLAMA"]!
    let s = ServerSession(URL(string: "http://localhost:11434/v1")!, model: model, key: nil, local: true, apps: ["Mail", "Notes", "Safari"])
    let targets = ["Get Mail", "New Message", "Reply"].map { Target(role: "button", label: $0) } + [Target(role: "row", label: "Anna Lee, Dinner Friday")]
    for request in ["open the email from Anna", "what is the capital of France"] {
        let start = ContinuousClock.now
        let r = await collect(s, Prompt.turn(app: "Mail", targets: targets, request: request, history: []))
        print("LIVE Ollama \(model): \(request) -> \(r.lines) in \(ContinuousClock.now - start) \(r.error ?? "")")
        #expect(r.error == nil); #expect(!r.lines.isEmpty)
    }
}

@Test func codexModelRejectionIsPlainAndFinal() {
    // The shape Codex 0.179 app-server sends for a model the ChatGPT plan does not offer.
    let error: [String: Any] = ["message": "The 'gpt-4.1-nano' model is not supported when using Codex with a ChatGPT account.", "codexErrorInfo": "modelNotFound"]
    let no = CodexSession.rejected(error, model: "gpt-4.1-nano")
    #expect(no == ModelRejected(model: "gpt-4.1-nano"))
    #expect(no?.localizedDescription == "Your ChatGPT plan does not offer the model gpt-4.1-nano. Pick another one in AI Model.")
    #expect(CodexSession.rejected(["message": "The model is not supported when using Codex with a ChatGPT account."], model: "x-1")?.model == "x-1")
    #expect(CodexSession.rejected(["message": "rate limit reached"], model: "gpt-5") == nil)
    #expect(CodexSession.rejected(nil, model: "gpt-5") == nil)
    #expect(!(ModelRejected(model: nil) as Error is BrainError))
}
