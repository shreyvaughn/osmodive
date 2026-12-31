import Foundation
import Testing
@testable import DiveCore

// MARK: settings

@Test func spokenRepliesDefaultToHandsFreeAndTheMacVoice() {
    let d = SpokenReplies.decode(nil)
    #expect(d.when == .handsFree && d.voice == .system(nil) && d.speed == .normal)
    #expect(d.when.speaks(handsFree: true) && !d.when.speaks(handsFree: false))
    #expect(!SpokenReplies.When.off.speaks(handsFree: true))
    #expect(SpokenReplies.When.always.speaks(handsFree: false))
    #expect(SpokenReplies.decode(Data("nonsense".utf8)) == SpokenReplies())
    #expect([SpokenReplies.Speed.slower, .normal, .faster].map(\.factor) == [0.85, 1, 1.2])
}

@Test func spokenRepliesRoundTripEveryVoice() {
    for voice in [SpokenVoice.system(nil), .system("com.apple.voice.premium.en-US.Ava"), .elevenlabs(voice: "abc123"),
                  .server(address: "http://localhost:8880/v1", model: "kokoro", voice: "af_heart")] {
        let s = SpokenReplies(when: .always, voice: voice, speed: .faster)
        #expect(SpokenReplies.decode(s.encoded()) == s)
    }
}

@Test func anUnknownFieldKeepsTheOthers() {
    let json = #"{"when":"always","voice":{"robot":{}},"speed":"slower"}"#
    let s = SpokenReplies.decode(Data(json.utf8))
    #expect(s.when == .always && s.speed == .slower && s.voice == .system(nil))
}

@Test func privateModeKeepsCloudTextOnTheMac() {
    let eleven = SpokenVoice.elevenlabs(voice: "v")
    let here = SpokenVoice.server(address: "http://localhost:8880/v1", model: "kokoro", voice: "af_heart")
    let router = SpokenVoice.server(address: "https://openrouter.ai/api/v1", model: "m", voice: "v")
    #expect(eleven.sendsText && router.sendsText && !here.sendsText && !SpokenVoice.system(nil).sendsText)
    #expect(eleven.effective(privateMode: true) == .system(nil))
    #expect(router.effective(privateMode: true) == .system(nil))
    #expect(here.effective(privateMode: true) == here)
    #expect(eleven.effective(privateMode: false) == eleven)
    #expect(router.company == "openrouter.ai" && eleven.company == "ElevenLabs")
}

// MARK: ranking

private let installed: [SystemVoice] = [
    SystemVoice(id: "com.apple.voice.compact.en-US.Samantha", name: "Samantha", language: "en-US", quality: .compact),
    SystemVoice(id: "com.apple.voice.super-compact.en-US.Samantha", name: "Samantha", language: "en-US", quality: .compact),
    SystemVoice(id: "com.apple.eloquence.en-US.Reed", name: "Reed", language: "en-US", quality: .compact),
    SystemVoice(id: "com.apple.speech.synthesis.voice.Zarvox", name: "Zarvox", language: "en-US", quality: .compact),
    SystemVoice(id: "com.apple.speech.synthesis.voice.Bells", name: "Bells", language: "en-US", quality: .compact, novelty: true),
    SystemVoice(id: "com.apple.siri.natural.Nora", name: "Voice 4", language: "en-US", quality: .enhanced),
    SystemVoice(id: "com.apple.ttsbundle.gryphon-neural_Simone_en-US_premium", name: "Voice 2", language: "en-US", quality: .enhanced),
    SystemVoice(id: "com.apple.speech.synthesis.voice.Fred", name: "Fred", language: "en-US", quality: .compact),
    SystemVoice(id: "com.apple.voice.compact.en-GB.Daniel", name: "Daniel", language: "en-GB", quality: .compact),
    SystemVoice(id: "com.apple.voice.compact.cs-CZ.Zuzana", name: "Zuzana", language: "cs-CZ", quality: .compact),
]

@Test func rankingHidesJokeEloquenceAndSiriVoicesAndDuplicates() {
    let list = VoiceRanking.ranked(installed, language: "en-US").map(\.id)
    #expect(list == ["com.apple.voice.compact.en-US.Samantha", "com.apple.speech.synthesis.voice.Fred", "com.apple.voice.compact.en-GB.Daniel"])
    #expect(VoiceRanking.onlyBasic(installed, language: "en-US"))
    #expect(VoiceRanking.ranked(installed, language: "cs-CZ").map(\.name) == ["Zuzana"])
    #expect(VoiceRanking.automatic(installed, language: "en-US")?.name == "Samantha")
    #expect(VoiceRanking.automatic(installed, language: "en-GB")?.name == "Daniel")
}

@Test func rankingPutsPersonalPremiumEnhancedThenBasic() {
    let voices = installed + [
        SystemVoice(id: "com.apple.voice.enhanced.en-US.Evan", name: "Evan", language: "en-US", quality: .enhanced),
        SystemVoice(id: "com.apple.voice.premium.en-GB.Jamie", name: "Jamie", language: "en-GB", quality: .premium),
        SystemVoice(id: "com.apple.voice.premium.en-US.Ava", name: "Ava", language: "en-US", quality: .premium),
        SystemVoice(id: "personal.1", name: "Shrey", language: "en-US", quality: .premium, personal: true),
        SystemVoice(id: "com.apple.voice.premium.de-DE.Anna", name: "Anna", language: "de-DE", quality: .premium),
    ]
    let list = VoiceRanking.ranked(voices, language: "en-US").map(\.name)
    #expect(list == ["Shrey", "Ava", "Jamie", "Evan", "Samantha", "Fred", "Daniel"])
    // Automatic is the best voice, the exact locale first, and never the owner's own voice by itself.
    #expect(VoiceRanking.automatic(voices, language: "en-US")?.name == "Ava")
    #expect(VoiceRanking.automatic(voices, language: "en-GB")?.name == "Jamie")
    #expect(!VoiceRanking.onlyBasic(voices, language: "en-US"))
    #expect(VoiceRanking.pick("com.apple.voice.enhanced.en-US.Evan", from: voices, language: "en-US")?.name == "Evan")
    // A voice of another language, or one removed, falls back to automatic.
    #expect(VoiceRanking.pick("com.apple.voice.premium.de-DE.Anna", from: voices, language: "en-US")?.name == "Ava")
    #expect(VoiceRanking.pick("gone", from: voices, language: "en-US")?.name == "Ava")
    #expect(voices.last!.label == "Anna (Premium)" && installed[0].label == "Samantha")
}

@Test func theSystemVoiceSpeaksWhenOnlyBasicVoicesAreInstalled() {
    let premium = installed + [SystemVoice(id: "com.apple.voice.premium.en-US.Ava", name: "Ava", language: "en-US", quality: .premium)]
    let samantha = "com.apple.voice.compact.en-US.Samantha"
    // Automatic, and a chosen voice that is gone.
    #expect(VoiceRanking.usesMac(nil, from: installed, language: "en-US", system: "en-BR"))
    #expect(VoiceRanking.usesMac("gone", from: installed, language: "en-US", system: "en-US"))
    #expect(VoiceRanking.usesMac(nil, from: [], language: "pt-BR", system: "pt-BR"))
    #expect(!VoiceRanking.usesMac(nil, from: premium, language: "en-US", system: "en-US"))
    // The owner's pick always wins.
    #expect(!VoiceRanking.usesMac(samantha, from: installed, language: "en-US", system: "en-US"))
    #expect(VoiceRanking.usesMac(VoiceRanking.mac, from: premium, language: "en-US", system: "en-US"))
    // An English system voice must not read Czech.
    #expect(!VoiceRanking.usesMac(nil, from: installed, language: "cs-CZ", system: "en-US"))
    #expect(!VoiceRanking.usesMac(VoiceRanking.mac, from: installed, language: "cs-CZ", system: "en-US"))
}

@Test func automaticNeverPicksANoveltyVoice() {
    let jokes = installed.filter { $0.id.contains("synthesis.voice.Zarvox") || $0.novelty }
    #expect(VoiceRanking.automatic(jokes, language: "en-US") == nil)
}

@Test func everyLanguageHasASample() {
    for l in SpeechLanguage.all { #expect(!VoiceRanking.sample(l.id).isEmpty) }
    #expect(VoiceRanking.sample("de-DE").hasPrefix("Hallo"))
}

// MARK: requests

private func json(_ r: URLRequest) -> [String: Any] { (try? JSONSerialization.jsonObject(with: r.httpBody ?? Data())) as? [String: Any] ?? [:] }

@Test func elevenLabsRequestStreamsPCMWithTheKeyInAHeader() throws {
    let r = try SpokenWire.elevenLabs(text: " Opened Notes. ", voice: "JBFqnCBsd6RMkjVDRZzb", key: " xi-secret ")
    #expect(r.url?.absoluteString == "https://api.elevenlabs.io/v1/text-to-speech/JBFqnCBsd6RMkjVDRZzb/stream?output_format=pcm_24000")
    #expect(r.httpMethod == "POST" && r.value(forHTTPHeaderField: "xi-api-key") == "xi-secret")
    let body = json(r)
    #expect(body["text"] as? String == "Opened Notes." && body["model_id"] as? String == "eleven_flash_v2_5")
    #expect(!(r.url?.absoluteString.contains("secret") ?? true))
    #expect(throws: VoiceError.self) { try SpokenWire.elevenLabs(text: "hi", voice: "../v1/user", key: "k") }
    #expect(throws: VoiceError.self) { try SpokenWire.elevenLabs(text: "hi", voice: "abc", key: " ") }
    let list = try SpokenWire.elevenLabsVoices(key: "xi-secret")
    #expect(list.url?.absoluteString == "https://api.elevenlabs.io/v2/voices?page_size=100" && list.value(forHTTPHeaderField: "xi-api-key") == "xi-secret")
}

@Test func serverRequestUsesTheOpenAISpeechFormat() throws {
    let r = try SpokenWire.serverSpeech(text: "Done", address: "http://localhost:8880/v1", model: "kokoro", voice: "af_heart", speed: 1.2, key: nil)
    #expect(r.url?.absoluteString == "http://localhost:8880/v1/audio/speech" && r.httpMethod == "POST")
    #expect(r.value(forHTTPHeaderField: "Authorization") == nil)
    let body = json(r)
    #expect(body["model"] as? String == "kokoro" && body["input"] as? String == "Done" && body["voice"] as? String == "af_heart")
    #expect(body["response_format"] as? String == "pcm" && body["speed"] as? Double == 1.2)
    let router = try SpokenWire.serverSpeech(text: "Done", address: "https://openrouter.ai/api/v1", model: "m", voice: "v", speed: 1, key: "sk-or-1")
    #expect(router.value(forHTTPHeaderField: "Authorization") == "Bearer sk-or-1")
    #expect(try SpokenWire.serverVoices(address: "http://127.0.0.1:8880/v1", key: nil).url?.absoluteString == "http://127.0.0.1:8880/v1/audio/voices")
    #expect(SpokenWire.keyName("https://openrouter.ai/api/v1") == "openrouter.ai" && SpokenWire.keyName("http://localhost:8880/v1") == "localhost:8880")
}

@Test func plainHTTPOnlyGoesToThisMac() {
    #expect(throws: VoiceError.self) { try SpokenWire.serverSpeech(text: "a", address: "http://192.168.1.4:8880/v1", model: "m", voice: "v", speed: 1, key: nil) }
    #expect(throws: VoiceError.self) { try SpokenWire.serverSpeech(text: "a", address: "http://example.com/v1", model: "m", voice: "v", speed: 1, key: nil) }
    #expect(throws: VoiceError.self) { try SpokenWire.serverSpeech(text: "a", address: "https://user:pw@example.com/v1", model: "m", voice: "v", speed: 1, key: nil) }
    #expect(throws: VoiceError.self) { try SpokenWire.serverSpeech(text: "a", address: "http://localhost:8880/v1", model: "", voice: "v", speed: 1, key: nil) }
    #expect(SpokenWire.isThisMac("http://[::1]:8880/v1") && !SpokenWire.isThisMac("https://localhost.example.com"))
}

@Test func longTextIsCutAtAWord() {
    let long = String(repeating: "word ", count: 400)
    let cut = SpokenWire.cap(long)
    #expect(cut.count <= SpokenWire.most && !cut.hasSuffix(" ") && cut.hasSuffix("word"))
    #expect(SpokenWire.cap(String(repeating: "x", count: 900)).count == SpokenWire.most)
    let r = try? SpokenWire.elevenLabs(text: long, voice: "v1", key: "k")
    #expect(((r.map(json))?["text"] as? String)?.count ?? 0 <= SpokenWire.most)
}

// MARK: answers

@Test func voiceListsAreRead() throws {
    let eleven = #"{"voices":[{"voice_id":"abc","name":"Mine","category":"cloned"},{"voice_id":"bad id/","name":"x"},{"voice_id":"def","name":"George","category":"premade"}],"has_more":false}"#
    let list = try SpokenWire.elevenLabsVoices(from: Data(eleven.utf8))
    #expect(list.map(\.id) == ["abc", "def"] && list[0].label == "Mine (cloned)")
    #expect(throws: VoiceError.self) { try SpokenWire.elevenLabsVoices(from: Data("{}".utf8)) }
    let kokoro = try SpokenWire.serverVoices(from: Data(#"{"voices":["af_heart","am_adam"]}"#.utf8))
    #expect(kokoro.map(\.id) == ["af_heart", "am_adam"] && kokoro[0].label == "af_heart")
    let objects = try SpokenWire.serverVoices(from: Data(#"{"voices":[{"id":"alloy","name":"Alloy"},{"name":"echo"},{}]}"#.utf8))
    #expect(objects.map(\.id) == ["alloy", "echo"])
    #expect(throws: VoiceError.self) { try SpokenWire.serverVoices(from: Data("not json".utf8)) }
}

@Test func failedAnswersSayWhyWithoutTheKey() {
    #expect(SpokenWire.problem(status: 200, contentType: "audio/pcm", body: Data(), company: "ElevenLabs", key: "k") == nil)
    #expect(SpokenWire.problem(status: 200, contentType: "application/octet-stream", body: Data(), company: "X", key: nil) == nil)
    #expect(SpokenWire.problem(status: 200, contentType: "application/json", body: Data(), company: "X", key: nil) == "X sent text instead of sound.")
    #expect(SpokenWire.problem(status: 401, contentType: nil, body: Data(), company: "ElevenLabs", key: nil) == "ElevenLabs did not accept the key.")
    #expect(SpokenWire.problem(status: 429, contentType: nil, body: Data(), company: "X", key: nil)?.contains("quota") == true)
    let key = "sk-or-v1-abcdefghijklmnop"
    let body = Data(#"{"error":{"message":"bad key sk-or-v1-abcdefghijklmnop at https://openrouter.ai/api/v1/audio/speech?key=1"}}"#.utf8)
    let line = SpokenWire.problem(status: 500, contentType: "application/json", body: body, company: "openrouter.ai", key: key) ?? ""
    #expect(line.hasPrefix("openrouter.ai answered 500: bad key"))
    #expect(!line.contains("abcdefgh") && !line.contains("https://"))
    #expect(SpokenWire.problem(status: 503, contentType: nil, body: Data("<html>".utf8), company: "X", key: nil) == "X answered 503.")
}

@Test func pcmStreamJoinsPiecesOfAnySize() {
    var s = PCMStream()
    // 0x7FFF, 0x8000, 0x0000 little-endian, cut in odd places.
    var out = s.push(Data([0xFF, 0x7F, 0x00, 0x80, 0x00]))
    #expect(out.isEmpty || out.count == 2)
    out += s.push(Data([0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]))
    out += s.push(Data([0x00]))
    #expect(out.count == 6 && abs(out[0] - 32767.0 / 32768) < 1e-6 && out[1] == -1 && out[2] == 0)
}

@Test func pcmStreamSkipsAWAVHeader() {
    var header = Data("RIFF".utf8) + Data([0, 0, 0, 0]) + Data("WAVE".utf8)
    header += Data("fmt ".utf8) + Data([16, 0, 0, 0]) + Data(repeating: 1, count: 16)
    header += Data("data".utf8) + Data([4, 0, 0, 0])
    var s = PCMStream()
    var out = s.push(header.prefix(20))
    out += s.push(header.dropFirst(20) + Data([0x00, 0x40, 0x00, 0xC0]))
    #expect(out == [0.5, -0.5])
    var short = PCMStream()
    #expect(short.push(Data([0x00, 0x40])).isEmpty)
    #expect(short.finish() == [0.5])
}

// MARK: through a fake server

private final class FakeSpeech: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var seen: [URLRequest] = []
    nonisolated(unsafe) static var bodies: [Data] = []
    static let lock = NSLock()
    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for r: URLRequest) -> URLRequest { r }
    override func startLoading() {
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable { let n = stream.read(&buffer, maxLength: buffer.count); if n <= 0 { break }; body.append(buffer, count: n) }
        }
        Self.lock.withLock { Self.seen.append(request); Self.bodies.append(body) }
        let ok = request.value(forHTTPHeaderField: "xi-api-key") == "good" || request.value(forHTTPHeaderField: "Authorization") == "Bearer good"
        let answer = HTTPURLResponse(url: request.url!, statusCode: ok ? 200 : 401, httpVersion: nil, headerFields: ["Content-Type": ok ? "audio/pcm" : "application/json"])!
        client?.urlProtocol(self, didReceive: answer, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: ok ? Data([0x00, 0x40, 0x00]) : Data(#"{"detail":{"message":"invalid key good"}}"#.utf8))
        if ok { client?.urlProtocol(self, didLoad: Data([0xC0])) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
    static var config: URLSessionConfiguration { let c = URLSessionConfiguration.ephemeral; c.protocolClasses = [FakeSpeech.self]; return c }
}

@Test func speechRequestsWorkThroughAServer() async throws {
    let net = URLSession(configuration: FakeSpeech.config)
    let r = try SpokenWire.elevenLabs(text: "Hello", voice: "abc", key: "good")
    let (data, response) = try await net.data(for: r)
    let http = response as! HTTPURLResponse
    #expect(SpokenWire.problem(status: http.statusCode, contentType: http.value(forHTTPHeaderField: "Content-Type"), body: data, company: "ElevenLabs", key: "good") == nil)
    var pcm = PCMStream()
    #expect(pcm.push(data) + pcm.finish() == [0.5, -0.5])
    let sent = FakeSpeech.lock.withLock { FakeSpeech.bodies.last.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } }
    #expect(sent?["text"] as? String == "Hello")

    let bad = try SpokenWire.serverSpeech(text: "Hi", address: "https://speech.test/v1", model: "m", voice: "v", speed: 1, key: "wrong")
    let (body, answer) = try await net.data(for: bad)
    let status = (answer as! HTTPURLResponse).statusCode
    #expect(SpokenWire.problem(status: status, contentType: nil, body: body, company: "speech.test", key: "wrong") == "speech.test did not accept the key.")
    #expect(FakeSpeech.lock.withLock { FakeSpeech.seen.last?.url?.path } == "/v1/audio/speech")
}

@Test func progressLinesNeedTheirSwitchAndSpeechOn() {
    #expect(!SpokenReplies().speaksProgress(handsFree: true))
    let on = SpokenReplies(progress: true)
    #expect(on.speaksProgress(handsFree: true))
    #expect(!on.speaksProgress(handsFree: false))
    #expect(!SpokenReplies(when: .off, progress: true).speaksProgress(handsFree: true))
    #expect(SpokenReplies.decode(on.encoded()) == on)
    // Saved before this setting existed.
    #expect(SpokenReplies.decode(Data(#"{"when":"always","speed":"faster"}"#.utf8)) == SpokenReplies(when: .always, speed: .faster))
}

private func talk(_ t: inout ProgressTalk, _ s: Double, acted: Bool = false, sure: Bool = true, own: String? = nil, _ doing: Doing? = nil, _ l: String = "en-US") -> String? {
    t.line(at: s, acted: acted, sure: sure, own: own, doing: doing, request: "find it", language: l)
}

@Test func progressIsQuietWhenARequestIsQuickOrNotForIt() {
    var quick = ProgressTalk()
    #expect(talk(&quick, 1.4, .opening("Notes")) == nil)
    // It acted before the first line was due. The next line needs its own time.
    #expect(talk(&quick, 1.5, acted: true, .opening("Notes")) == nil && talk(&quick, 7, acted: true, .checking("Notes")) == nil)
    #expect(talk(&quick, 8, acted: true, .checking("Notes")) == "Checking Notes.")
    // Talk in the room gets no line until the AI has taken it as a request.
    var room = ProgressTalk()
    #expect(talk(&room, 5, sure: false, .opening("Notes")) == nil)
}

@Test func progressSaysWhatItDoes() {
    var t = ProgressTalk()
    // The app in front is all it knows at first, and the first step often comes a moment later.
    #expect(talk(&t, 1.6, .looking("Safari")) == nil)
    #expect(talk(&t, 1.8, .web(site: "youtube", words: "whale songs")) == "Opening YouTube.")
    #expect(talk(&t, 5, .typing) == nil && talk(&t, 5, own: "Reading the titles", .typing) == nil, "not two lines in a row")
    // The AI's own line says more than the step.
    #expect(talk(&t, 8, own: "Comparing the first two videos", .checking("Safari")) == "Comparing the first two videos.")
    // Never the same line twice.
    #expect(talk(&t, 18, own: "Comparing the first two videos.", .checking("Safari")) == "Checking Safari.")
    #expect(talk(&t, 33, .checking("Safari")) == nil && talk(&t, 39, .checking("Safari")) == "Still on it, in Safari.")
    var often = ProgressTalk()
    #expect(talk(&often, 2, .typing) != nil && talk(&often, 6, .checking("Safari")) == nil && talk(&often, 6, own: "Reading the titles", .checking("Safari")) == "Reading the titles.", "its own lines come sooner")
    #expect(ProgressTalk.gap(3, own: true) < ProgressTalk.gap(3) && ProgressTalk.gap(40, own: true) == 15)
    #expect(ProgressTalk.gap(1) == 6 && ProgressTalk.gap(4) > 20 && ProgressTalk.gap(40) == 60, "a long job is told less and less often")
    var blind = ProgressTalk()
    // With nothing done yet, no line claims a look, a search or an app.
    #expect(talk(&blind, 2.4, .looking("Notas"), "pt-BR") == nil && talk(&blind, 2.5, .looking("Notas"), "pt-BR") == "Deixa eu ver.")
    var none = ProgressTalk()
    #expect(talk(&none, 1.5) == nil && talk(&none, 2.5) == "Let me look.")
}

@Test func progressLinesAreShortAndNotFiller() {
    // One word is not a line, and a long one is no use while listening.
    for bad in ["", "Wait", String(repeating: "word ", count: 15)] { #expect(ProgressTalk.spoken(bad) == nil, "\(bad)") }
    #expect(ProgressTalk.spoken("Lendo as\nduas notas") == "Lendo as duas notas.")
    // Long names from the screen stay out, and braces in one are only text.
    #expect(ProgressTalk.text(.clicking("Subscribe now to our newsletter and win a car"), "en-US") == nil)
    #expect(ProgressTalk.text(.web(site: "google", words: "the best place to see whales near me this winter"), "en-US") == "Opening Google.")
    #expect(ProgressTalk.text(.clicking("Invoice from Bob"), "en-US") == nil, "labels on screen are never read aloud")
    let all: [Doing] = [.opening("Notes"), .web(site: "google", words: "whales"), .web(site: "example.com", words: ""), .typing, .scrolling, .reading("Notes"),
                        .checking("Notes"), .screen, .windows, .notifications, .retrying, .harder]
    for l in SpeechLanguage.all {
        #expect(ProgressTalk.text(.looking("Notes"), l.id) == nil, "a look before any step is no work to tell about")
        for d in all {
            let line = ProgressTalk.text(d, l.id)
            #expect(line != nil && !line!.contains("{"), "\(l.id) \(d)")
        }
        #expect(ProgressTalk.still(true, nil, "open it", l.id) != ProgressTalk.still(false, nil, "open it", l.id))
        #expect(ProgressTalk.still(false, "Notes", "open it", l.id).contains("Notes"), "\(l.id)")
        if l.code != "en" { #expect(ProgressTalk.text(.scrolling, l.id) != ProgressTalk.text(.scrolling, "en-US"), "\(l.id) has its own lines") }
    }
}

@Test func theAITellsWhatItDoesNext() {
    #expect(Step.parse("now \"Comparing the prices\"") == .now("Comparing the prices"))
    #expect(Doing.step(.click(3), label: "Sent", app: "Mail") == .clicking("Sent") && Doing.step(.now("x"), label: nil, app: "Mail") == nil && Doing.step(.read, label: nil, app: "Mail") == .reading("Mail"))
    // Only asked for when the owner wants to hear it, so other turns stay as short as before.
    func turn(_ on: Bool) -> String { Prompt.turn(app: "Mail", targets: [], request: "x", history: [], talks: on) }
    #expect(turn(true).contains("\nTalk: on\n") && !turn(false).contains("Talk:"))
}

@Test func aRedirectMayNotLeaveTheChosenServer() {
    func same(_ a: String, _ b: String) -> Bool { SpokenWire.sameServer(URL(string: a), URL(string: b)) }
    #expect(same("https://api.elevenlabs.io/v1/a", "https://API.elevenlabs.io:443/v2/b"))
    #expect(!same("http://localhost:8880/v1", "https://example.com/v1"))
    #expect(!same("http://localhost:8880/v1", "http://localhost:9000/v1"))
    #expect(!same("https://api.elevenlabs.io/v1", "http://api.elevenlabs.io/v1"))
    #expect(!SpokenWire.sameServer(nil, URL(string: "https://example.com")))
}

@Test func wordsLeftAloneAreAnsweredOnceUntilItDidSomething() {
    var l = LeftAlone()
    // A video or other people go on talking: no second time.
    let room = (0..<3).map { _ in l.speaks(sure: false) }
    #expect(room == [true, false, false])
    // The name first, or the talk key: always an answer.
    let named = [l.speaks(sure: true), l.speaks(sure: true), l.speaks(sure: false)]
    #expect(named == [true, true, false])
    l.didSomething()
    let later = (0..<2).map { _ in l.speaks(sure: false) }
    #expect(later == [true, false])
}
