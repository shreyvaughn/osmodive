import Foundation
import Testing
@testable import SomkobDriveCore

@Test func scribeSendsOnlyAudioWithThaiEnglishHints() throws {
    let request = ScribeAPI.request(pcm: Data([0, 1, 2, 3]), key: "test-key", boundary: "boundary")
    #expect(request.url?.absoluteString == "https://api.elevenlabs.io/v1/speech-to-text")
    #expect(request.value(forHTTPHeaderField: "xi-api-key") == "test-key")
    let body = try #require(request.httpBody)
    let text = String(decoding: body, as: UTF8.self)
    #expect(text.contains("name=\"model_id\"\r\n\r\nscribe_v3\r\n"))
    #expect(text.contains("name=\"language_code\"\r\n\r\nth\r\n"))
    #expect(text.contains("name=\"secondary_language_codes\"\r\n\r\nen\r\n"))
    #expect(text.contains("pcm_s16le_16"))
    #expect(body.range(of: Data([0, 1, 2, 3])) != nil)
    #expect(!text.contains("test-key"))
    #expect(!text.contains("agent_id"))
    #expect(text.hasSuffix("--boundary--\r\n"))
}

@Test func scribePreservesThaiAndEnglishWithoutRewriting() throws {
    let words = "เปิด Safari แล้วเสิร์ชร้านกาแฟ"
    let data = try JSONSerialization.data(withJSONObject: ["text": words])
    #expect(try ScribeAPI.transcript(data, status: 200) == words)
    #expect(try ScribeAPI.transcript(Data("{\"text\":\"\"}".utf8), status: 200) == "")
    #expect(throws: ScribeAPI.Failure.self) { try ScribeAPI.transcript(Data("{}".utf8), status: 200) }
    let long = try JSONSerialization.data(withJSONObject: ["text": String(repeating: "ก", count: 1401)])
    #expect(throws: ScribeAPI.Failure.self) { try ScribeAPI.transcript(long, status: 200) }
}

@Test func scribeErrorsNeverExposeProviderResponse() {
    for status in [301, 401, 403, 402, 429, 500] {
        do { _ = try ScribeAPI.transcript(Data("secret-key private speech".utf8), status: status); Issue.record("Expected rejection") }
        catch { #expect(!error.localizedDescription.contains("secret-key")); #expect(!error.localizedDescription.contains("private speech")) }
    }
}

@Test func thaiRiskyCompoundLabelsStillAsk() {
    for label in ["ส่งข้อความ", "ลบทั้งหมด", "ชำระเงินตอนนี้", "อนุญาตการเข้าถึง", "ติดตั้งแอป", "ยืนยันคำสั่งซื้อ"] {
        let verdict = Safety.check(.click(0), target: Target(role: "button", label: label), focus: nil, bundle: "com.apple.Notes")
        guard case .confirm = verdict else { Issue.record("Must ask before \(label)"); continue }
    }
    #expect(OpenTalk.kind("หยุด", words: .language("th")) == .stop)
    #expect(OpenTalk.kind("เปิด Notes", words: .language("th")) == .request)
}

@Test func scribeHandsFreeKeepsShortPausesInOneTurn() {
    var gate = ScribeEndpoint()
    #expect(gate.feed([Float](repeating: 0, count: 16000), began: false, voiced: false, quiet: 1, onset: 0, lastVoice: 0) == .none)
    #expect(gate.feed([Float](repeating: 0.1, count: 3200), began: true, voiced: true, quiet: 0, onset: 1, lastVoice: 1.2) == .began)
    #expect(gate.feed([0], began: false, voiced: false, quiet: 0.6, onset: 1, lastVoice: 1.2) == .none)
    #expect(gate.feed([0.2], began: true, voiced: true, quiet: 0, onset: 2, lastVoice: 2.2) == .none)
    guard case .utterance(let audio) = gate.feed([0], began: false, voiced: false, quiet: 1, onset: 2, lastVoice: 2.2) else { Issue.record("Expected one complete turn"); return }
    #expect(audio.contains(0.1)); #expect(audio.contains(0.2))
    #expect(audio.count == 11203) // bounded half-second pre-roll and the whole spoken turn
    #expect(gate.feed([0], began: false, voiced: false, quiet: 2, onset: 2, lastVoice: 2.2) == .none)
}

@Test func scribeHandsFreeDiscardsClicksLongNoiseAndCancelledAudio() {
    var gate = ScribeEndpoint()
    _ = gate.feed([0.1], began: true, voiced: true, quiet: 0, onset: 1, lastVoice: 1.05)
    #expect(gate.feed([0], began: false, voiced: false, quiet: 0.4, onset: 1, lastVoice: 1.05) == .discarded)
    _ = gate.feed([0.1], began: true, voiced: true, quiet: 0, onset: 2, lastVoice: 2.5)
    gate.reset()
    #expect(gate.feed([0], began: false, voiced: false, quiet: 1, onset: 2, lastVoice: 2.5) == .none)
    #expect(gate.feed([Float](repeating: 0.1, count: 40 * 16000 + 1), began: true, voiced: true, quiet: 0, onset: 3, lastVoice: 43) == .tooLong)
}

@Test func scribeHandsFreeQueueIsOrderedBoundedAndRejectsLateReplies() throws {
    var queue = ScribeTurnQueue()
    let enqueuedFirst = queue.enqueue([1], quiet: 1)
    #expect(enqueuedFirst)
    let nextFirst = queue.next()
    let first = try #require(nextFirst)
    #expect(first.samples == [1])
    let blocked = queue.next()
    #expect(blocked == nil)
    let enqueuedSecond = queue.enqueue([2], quiet: 1)
    let enqueuedThird = queue.enqueue([3], quiet: 1)
    let overloaded = queue.enqueue([4], quiet: 1)
    #expect(enqueuedSecond && enqueuedThird && !overloaded)
    let completedFirst = queue.complete(first.id)
    #expect(completedFirst)
    let nextSecond = queue.next()
    let second = try #require(nextSecond)
    #expect(second.samples == [2])
    let duplicate = queue.complete(first.id)
    #expect(!duplicate)
    queue.reset()
    let stale = queue.complete(second.id)
    let afterReset = queue.next()
    #expect(!stale && afterReset == nil)
    let enqueuedNew = queue.enqueue([5], quiet: 1)
    #expect(enqueuedNew)
    let nextNew = queue.next()
    let new = try #require(nextNew)
    #expect(new.samples == [5])
}
