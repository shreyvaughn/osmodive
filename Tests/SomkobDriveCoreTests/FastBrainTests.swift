import Foundation
import Testing
@testable import SomkobDriveCore

/// Answers Anthropic requests inside the test, by API key, so tests can run side by side. Nothing goes to the network.
private final class FakeAnthropic: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var replies: [String: [(status: Int, body: String)]] = [:]
    nonisolated(unsafe) static var count: [String: Int] = [:]
    nonisolated(unsafe) static var seen: [String: (request: URLRequest, body: [String: Any])] = [:]
    static let lock = NSLock()
    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for r: URLRequest) -> URLRequest { r }
    override func startLoading() {
        let key = request.value(forHTTPHeaderField: "x-api-key") ?? ""
        var data = request.httpBody ?? Data()
        if data.isEmpty, let s = request.httpBodyStream {
            s.open(); defer { s.close() }
            var buf = [UInt8](repeating: 0, count: 65536)
            while s.hasBytesAvailable { let n = s.read(&buf, maxLength: buf.count); if n <= 0 { break }; data.append(buf, count: n) }
        }
        let body = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        Self.lock.lock(); Self.seen[key] = (request, body); Self.count[key, default: 0] += 1
        var list = Self.replies[key] ?? [(500, "")]; let reply = list.count > 1 ? list.removeFirst() : list[0]; Self.replies[key] = list; Self.lock.unlock()
        let answer = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: nil, headerFields: ["Content-Type": "text/event-stream"])!
        client?.urlProtocol(self, didReceive: answer, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}

    static func session(key: String, _ status: Int = 200, _ body: String, then more: [(Int, String)] = [], model: String = "claude-haiku-5-5", strong: Bool = false) -> AnthropicSession {
        lock.lock(); replies[key] = [(status, body)] + more.map { (status: $0.0, body: $0.1) }; lock.unlock()
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [FakeAnthropic.self]
        return AnthropicSession(model: model, key: key, strong: strong, apps: ["Notes"], configuration: c)
    }
    static func requests(_ key: String) -> Int { lock.lock(); defer { lock.unlock() }; return count[key] ?? 0 }
    static func request(_ key: String) -> (request: URLRequest, body: [String: Any])? { lock.lock(); defer { lock.unlock() }; return seen[key] }
}

private func event(_ type: String, _ fields: [String: Any] = [:]) -> String {
    var row = fields; row["type"] = type
    return "event: \(type)\ndata: " + String(decoding: try! JSONSerialization.data(withJSONObject: row), as: UTF8.self) + "\n\n"
}
private func text(_ t: String) -> String { event("content_block_delta", ["index": 1, "delta": ["type": "text_delta", "text": t]]) }
private func stop(_ why: String = "end_turn") -> String { event("message_delta", ["delta": ["stop_reason": why], "usage": ["output_tokens": 9]]) }
private let start = event("message_start", ["message": ["id": "m", "usage": ["cache_read_input_tokens": 3000]]])
    + event("content_block_start", ["index": 0, "content_block": ["type": "thinking", "thinking": ""]])
    + event("content_block_delta", ["index": 0, "delta": ["type": "thinking_delta", "thinking": "click 4 would be wrong\n"]])
    + event("content_block_stop", ["index": 0]) + event("ping")

private func collect(_ brain: Brain, _ turn: String = "hi") async -> (lines: [String], error: String?) {
    var lines: [String] = []
    do { for try await l in brain.lines(for: turn) { lines.append(l) }; return (lines, nil) } catch { return (lines, error.localizedDescription) }
}

@Test func anthropicStreamBecomesSteps() async throws {
    let s = FakeAnthropic.session(key: "ka1", 200, start + text("click 7 \"An") + text("na Lee\"\ncli") + text("ck 3 \"Reply\"\nlo") + text("ok") + stop() + event("message_stop"))
    let r = await collect(s)
    #expect(r.lines == ["click 7 \"Anna Lee\"", "click 3 \"Reply\"", "look"]); #expect(r.error == nil)
    let seen = try #require(FakeAnthropic.request("ka1"))
    #expect(seen.request.url?.absoluteString == "https://api.anthropic.com/v1/messages")
    #expect(seen.request.value(forHTTPHeaderField: "anthropic-version") == "2023-06-01")
    #expect(seen.request.value(forHTTPHeaderField: "Authorization") == nil)
    #expect(seen.body["stream"] as? Bool == true)
    #expect((seen.body["thinking"] as? [String: String])?["type"] == "disabled")
    let system = try #require((seen.body["system"] as? [[String: Any]])?.first)
    #expect((system["cache_control"] as? [String: String])?["type"] == "ephemeral")
    #expect((system["text"] as? String)?.hasPrefix("You control a Mac") == true)
    #expect((system["text"] as? String)?.hasSuffix("Notes") == true)
}

@Test func anthropicStepsArriveBeforeTheAnswerEnds() {
    var e = MessageEvents()
    for line in start.split(separator: "\n") { #expect(e.take(String(line)).isEmpty) }
    #expect(e.take("data: " + #"{"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"click 3 \"Re"}}"#).isEmpty)
    #expect(e.take("data: " + #"{"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"ply\"\nlo"}}"#) == ["click 3 \"Reply\""])
    #expect(!e.ended)
    #expect(e.end().isEmpty)
    _ = e.take("data: " + #"{"type":"message_delta","delta":{"stop_reason":"end_turn"}}"#)
    _ = e.take("data: " + #"{"type":"message_stop"}"#)
    #expect(e.ended); #expect(e.end() == ["lo"])
}

@Test func anthropicCutAnswersNeverRunHalfALine() async {
    var r = await collect(FakeAnthropic.session(key: "ka2", 200, start + text("click 8 \"Get\"\nclick 1")))
    #expect(r.lines == ["click 8 \"Get\""]); #expect(r.error != nil)
    r = await collect(FakeAnthropic.session(key: "ka3", 200, start + text("click 8 \"Get\"\nclick 1") + stop("max_tokens") + event("message_stop")))
    #expect(r.lines == ["click 8 \"Get\""]); #expect(r.error?.contains("cut off") == true)
    r = await collect(FakeAnthropic.session(key: "ka4", 200, start + text("say \"no\"") + stop("refusal") + event("message_stop")))
    #expect(r.lines.isEmpty); #expect(r.error?.contains("declined") == true)
    r = await collect(FakeAnthropic.session(key: "ka5", 200, start + text("click 2 \"A\"\nclick") + event("error", ["error": ["type": "overloaded_error", "message": "Overloaded"]])))
    #expect(r.lines == ["click 2 \"A\""]); #expect(r.error?.contains("busy") == true)
    // A stop without its reason is not a proper end.
    r = await collect(FakeAnthropic.session(key: "ka6", 200, start + text("look") + event("message_stop")))
    #expect(r.lines.isEmpty); #expect(r.error != nil)
}

@Test func anthropicErrorsDoNotShowTheServersWords() async {
    let r = await collect(FakeAnthropic.session(key: "ka7-secret", 401, #"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key ka7-secret"}}"#))
    #expect(r.lines.isEmpty); #expect(r.error?.contains("key") == true); #expect(r.error?.contains("ka7") == false)
    AnthropicSession.retryAfter = 0.01
    let busy = await collect(FakeAnthropic.session(key: "ka8", 529, ""))
    #expect(busy.error?.contains("busy") == true); #expect(FakeAnthropic.requests("ka8") == 2)
}

@Test func anthropicRequestShapes() throws {
    let haiku = AnthropicSession.body(model: "claude-haiku-5-5", system: "rules", turn: "t", picture: nil, strong: false, stream: true)
    #expect(haiku["max_tokens"] as? Int == 4096); #expect(haiku["output_config"] == nil)
    let sonnet = AnthropicSession.body(model: "claude-sonnet-5-5", system: "rules", turn: "t", picture: nil, strong: false, stream: true)
    #expect((sonnet["thinking"] as? [String: String])?["type"] == "between_tools")
    let opus = AnthropicSession.body(model: "claude-opus-5-5", system: "rules", turn: "t", picture: nil, strong: true, stream: true)
    #expect(opus["thinking"] == nil); #expect((opus["output_config"] as? [String: String])?["effort"] == "low")
    // The warm request matches real ones, writes the cache, and asks for no answer.
    let warm = AnthropicSession.body(model: "claude-haiku-5-5", system: "rules", turn: "t", picture: nil, strong: false, stream: false)
    #expect(warm["max_tokens"] as? Int == 0); #expect(warm["stream"] == nil)
    #expect((warm["thinking"] as? [String: String]) == (haiku["thinking"] as? [String: String]))
    #expect(NSDictionary(dictionary: (warm["system"] as! [[String: Any]])[0]) == NSDictionary(dictionary: (haiku["system"] as! [[String: Any]])[0]))
    let shot = Glimpse(jpeg: Data([1, 2, 3]), width: 2, height: 2, area: .zero, whole: false)
    let pictured = AnthropicSession.body(model: "claude-haiku-5-5", system: "rules", turn: "t", picture: shot, strong: false, stream: true)
    let content = try #require(((pictured["messages"] as? [[String: Any]])?.first?["content"]) as? [[String: Any]])
    #expect(content.first?["type"] as? String == "image"); #expect(content.last?["text"] as? String == "t")
}

@Test func claudeKeyChoiceUsesAnthropicsOwnFormat() throws {
    let choice = ModelChoice.claudeKey()
    #expect(choice.isClaudeKey); #expect(choice.keyName == "api.anthropic.com")
    // Sonnet first, as on the Claude plan. Haiku stays a choice.
    #expect(choice.model == "claude-sonnet-5-5"); #expect(AnthropicSession.quickModels == ["claude-sonnet-5-5", "claude-haiku-5-5"])
    #expect(ModelChoice.claudeKey(model: "claude-haiku-5-5").model == "claude-haiku-5-5")
    #expect(!ModelChoice(.api, address: "https://api.openai.com/v1", model: "m").isClaudeKey)
    #expect(!ModelChoice(.claude).isClaudeKey)
    let b = try choice.brains(folder: FileManager.default.temporaryDirectory, apps: [], key: "k")
    #expect(b.fast is AnthropicSession); #expect(b.fast === b.spare); #expect(b.strong is AnthropicSession); #expect(b.strong !== b.fast)
    #expect(throws: BrainError.self) { try choice.brains(folder: FileManager.default.temporaryDirectory, apps: [], key: nil) }
    // An empty model field falls back to the quick and strong defaults instead of failing.
    #expect(try ModelChoice(.api, address: AnthropicSession.address).brains(folder: FileManager.default.temporaryDirectory, apps: [], key: "k").fast is AnthropicSession)
}

@Test func claudePlanQuickLanesDefaultToSonnet() throws {
    let folder = FileManager.default.temporaryDirectory
    let b = try ModelChoice(.claude).brains(folder: folder, apps: [], key: nil)
    #expect((b.fast as? ClaudeSession)?.model == "claude-sonnet-5-5"); #expect((b.spare as? ClaudeSession)?.model == "claude-sonnet-5-5")
    #expect((b.strong as? ClaudeSession)?.model == "claude-opus-5-5")
    let haiku = try ModelChoice(.claude, model: "claude-haiku-5-5").brains(folder: folder, apps: [], key: nil)
    #expect((haiku.fast as? ClaudeSession)?.model == "claude-haiku-5-5"); #expect((haiku.strong as? ClaudeSession)?.model == "claude-opus-5-5")
    // Choices saved before this change have an empty model and get the default.
    let old = try JSONDecoder().decode(ModelChoice.self, from: Data(#"{"kind":"claude","address":"","model":"","strong":""}"#.utf8))
    #expect((try old.brains(folder: folder, apps: [], key: nil).fast as? ClaudeSession)?.model == "claude-sonnet-5-5")
}

@Test func promptAsksForAnEndAndNoBlindTyping() {
    #expect(Prompt.system.contains("End every reply with done, look, read, see, windows or hard."))
    #expect(Prompt.system.contains("end with done: the screen will show it. Write all steps on separate lines."))
    #expect(Prompt.system.contains("Never type into a window, sheet, pane or chat that an earlier step in the same reply opened"))
}

@Test func anthropicRetriesOnceWhenBusyBeforeAnyStep() async {
    AnthropicSession.retryAfter = 0.01
    let ok = start + text("click 3 \"Reply\"\nlook") + stop() + event("message_stop")
    var r = await collect(FakeAnthropic.session(key: "kb1", 529, "", then: [(200, ok)]))
    #expect(r.lines == ["click 3 \"Reply\"", "look"]); #expect(r.error == nil); #expect(FakeAnthropic.requests("kb1") == 2)
    r = await collect(FakeAnthropic.session(key: "kb2", 200, start + event("error", ["error": ["type": "overloaded_error"]]), then: [(200, ok)]))
    #expect(r.lines == ["click 3 \"Reply\"", "look"]); #expect(FakeAnthropic.requests("kb2") == 2)
    // Once a step ran, a retry could run it twice. Stop instead.
    r = await collect(FakeAnthropic.session(key: "kb3", 200, start + text("click 2 \"A\"\n") + event("error", ["error": ["type": "overloaded_error"]]), then: [(200, ok)]))
    #expect(r.lines == ["click 2 \"A\""]); #expect(r.error?.contains("busy") == true); #expect(FakeAnthropic.requests("kb3") == 1)
}

@Test func anthropicWarmsOnceAndNotesAFailure() async throws {
    let lines = NSLock(); nonisolated(unsafe) var noted: [String] = []
    AnthropicSession.note = { line in lines.lock(); noted.append(line); lines.unlock() }
    let s = FakeAnthropic.session(key: "kc1-secret", 400, #"{"error":{"message":"bad kc1-secret"}}"#)
    s.warm(); s.warm(); s.warm()
    for _ in 0..<100 where FakeAnthropic.requests("kc1-secret") == 0 || noted.isEmpty { try await Task.sleep(nanoseconds: 20_000_000) }
    try await Task.sleep(nanoseconds: 100_000_000)
    #expect(FakeAnthropic.requests("kc1-secret") == 1)
    let body = try #require(FakeAnthropic.request("kc1-secret")?.body)
    #expect(body["max_tokens"] as? Int == 0); #expect(body["stream"] == nil)
    lines.lock(); let seen = noted; lines.unlock()
    #expect(seen.count == 1); #expect(seen.first?.contains("400") == true); #expect(seen.first?.contains("kc1") == false); #expect(seen.first?.contains("bad") == false)
}

// Real Haiku replies from the Calculator bench on the integration build (2026-12-21). Each came as one line and none ran.
let pipedPlans = [
    #"click 11 "All Clear" | click 0 "1" | click 0 "2" | click 17 "Multiply" | click 0 "3" | click 29 "Equals" | read"#,
    #"click 11 "All Clear" | click 18 "4" | click 19 "5" | click 25 "Add" | click 20 "6" | click 29 "Equals" | done"#,
    #"click 11 "All Clear" | click 22 "1" | click 27 "0" | click 27 "0" | click 13 "Divide" | click 18 "4" | click 29 "Equals" | done"#,
]

@Test func onePipedLineBecomesItsSteps() {
    let second = Step.pieces(pipedPlans[1])
    #expect(second == [#"click 11 "All Clear""#, #"click 18 "4""#, #"click 19 "5""#, #"click 25 "Add""#, #"click 20 "6""#, #"click 29 "Equals""#, "done"])
    #expect(second.map { Step.parse($0) } == [.click(11), .click(18), .click(19), .click(25), .click(20), .click(29), .done])
    #expect(Step.pieces(pipedPlans[2]).count == 8)
    #expect(Step.pieces(pipedPlans[2]).last.flatMap { Step.parse($0) } == .done)
    // Every piece must be a step that runs. click 0 with a name runs only where the parser knows the 0 form; otherwise the line stays whole.
    let first = Step.pieces(pipedPlans[0])
    #expect(first.count == 1 || first.count == 7)
    #expect(first.count == 1 || first.allSatisfy { Step.parse($0) != nil })
}

@Test func pipesInsideAStepOrWordsStayWhole() {
    let typed = #"type 3 "rock | pop""#
    #expect(Step.pieces(typed) == [typed])
    let words = "Clear it | then add the numbers"
    #expect(Step.pieces(words) == [words])
    let half = #"click 11 "All Clear" | then the sum"#
    #expect(Step.pieces(half) == [half])
    #expect(Step.pieces("done") == ["done"])
}

@Test func streamSplitsPipedPlans() async throws {
    let source = AsyncThrowingStream<String, Error> { go in
        go.yield("Clearing first.")
        go.yield(pipedPlans[1])
        go.finish()
    }
    var got: [String] = []
    for try await line in Step.pieces(source) { got.append(line) }
    #expect(got.count == 8)
    #expect(got.first == "Clearing first.")
    #expect(got.last == "done")
}
