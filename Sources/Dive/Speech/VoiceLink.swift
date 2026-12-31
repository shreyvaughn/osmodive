import AVFoundation
import Combine
import DiveCore
import Foundation

extension VoiceChoice {
    /// The key is never here. It stays in the keychain, saved for the provider's server.
    static var saved: VoiceChoice {
        get { UserDefaults.standard.data(forKey: "voice").flatMap { try? JSONDecoder().decode(VoiceChoice.self, from: $0) } ?? VoiceChoice() }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "voice") }
    }
}

/// One microphone channel at any rate. Like `Mono16`, it keeps the first channel, which is the clean voice when echo cancelling is on.
final class MonoAt {
    private let out: AVAudioFormat
    private var converter: AVAudioConverter?
    init(_ rate: Int) { out = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(rate), channels: 1, interleaved: false)! }

    func convert(_ source: AVAudioPCMBuffer) -> [Float]? {
        guard let from = source.floatChannelData?[0], source.frameLength > 0,
              let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: source.format.sampleRate, channels: 1, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: source.frameLength), let to = buffer.floatChannelData?[0] else { return nil }
        buffer.frameLength = source.frameLength
        for i in 0..<Int(source.frameLength) { to[i] = from[i * source.stride] }
        if converter?.inputFormat != format { converter = AVAudioConverter(from: format, to: out) }
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * out.sampleRate / format.sampleRate) + 64
        guard let converter, let result = AVAudioPCMBuffer(pcmFormat: out, frameCapacity: capacity) else { return nil }
        var sent = false, error: NSError?
        let status = converter.convert(to: result, error: &error) { _, flag in
            if sent { flag.pointee = .noDataNow; return nil }
            sent = true; flag.pointee = .haveData
            return buffer
        }
        guard status != .error, let data = result.floatChannelData?[0] else { return nil }
        return Array(UnsafeBufferPointer(start: data, count: Int(result.frameLength)))
    }
}

/// A conversation with a connected speech-to-speech model: Gemini Live, ElevenLabs Agents or OpenAI Realtime.
/// The model hears the owner and talks back. It acts only through `VoiceTools`, which hand requests to the Engine,
/// so every step gets the same plan, safety checks and questions as a spoken request.
/// Audio goes to the provider while the conversation is on, and nowhere else. Nothing is written to disk.
@MainActor final class VoiceLink: ObservableObject {
    static let shared = VoiceLink()

    @Published private(set) var live = false
    /// One line for the settings: connecting, talking, or why it ended.
    @Published private(set) var state = ""

    private weak var engine: Engine?
    private var provider = VoiceProvider.local
    private var generation = 0
    private var session: URLSession?
    private var socket: URLSessionWebSocketTask?
    private var codec: VoiceCodec?
    private var gate = VoiceGate()
    private var reader: Task<Void, Never>?, micReader: Task<Void, Never>?
    private var audio: AVAudioEngine?, player: AVAudioPlayerNode?, playRate = 0
    private var resampler: MonoAt?
    private var echoCancelled = false
    /// Without echo cancelling the microphone would send the model its own voice, so it is muted until playing ends.
    private var playingUntil: TimeInterval = 0
    private var outgoing = Data()
    private var change: NSObjectProtocol?
    /// Tool calls not yet answered. Their words are not used up at a turn boundary.
    private var deciding = 0
    private var audioStarted: TimeInterval = 0
    private var bag = Set<AnyCancellable>()
    /// Requests the model started, how they ended, and the ones whose call already returned.
    private var mine = Set<Int>(), results: [Int: (line: String, failed: Bool)] = [:], handedOff = Set<Int>()
    private var cancelled = Set<String>()
    /// The owner holds right Option: that request uses OsmoDive's own speech, so the model does not hear it.
    private var holding = false

    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    func toggle(_ engine: Engine) { live ? stop("Voice conversation ended") : start(engine) }

    func start(_ engine: Engine) {
        let choice = VoiceChoice.saved
        guard choice.provider != .local else { return }
        stop(nil)
        self.engine = engine; provider = choice.provider
        // One microphone user at a time. Hands-free is OsmoDive's own speech.
        if engine.handsFree { engine.setHandsFree(false) }
        live = true
        show(Interface.say("Connecting to %@", choice.provider.title))
        generation += 1
        let gen = generation
        engine.onEnded = { [weak self] id, line, failed in self?.ended(id, line, failed) }
        engine.$listening.sink { [weak self] on in self?.holding = on }.store(in: &bag)
        engine.$handsFree.dropFirst().sink { [weak self] on in if on, self?.live == true { self?.stop("Voice conversation ended. Hands-free uses OsmoDive's own speech.") } }.store(in: &bag)
        Task { [weak self] in
            do {
                let key = KeyStore.read(choice.provider.host)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if key.isEmpty, choice.provider != .elevenlabs { throw VoiceError("Paste your \(choice.provider.company) API key first.") }
                guard await AVCaptureDevice.requestAccess(for: .audio) else { throw DiveError("Enable Microphone for OsmoDive under Privacy & Security.", code: "mic_denied") }
                var request: URLRequest
                if choice.provider == .elevenlabs, !key.isEmpty {
                    let (data, response) = try await URLSession(configuration: .ephemeral).data(for: VoiceWire.signedURLRequest(agent: choice.agent, key: key))
                    let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                    guard code == 200 else { throw VoiceError("ElevenLabs did not accept the key or the agent ID (HTTP \(code)).") }
                    request = try VoiceWire.socket(choice, key: key, signed: VoiceWire.signedURL(from: data))
                } else {
                    request = try VoiceWire.socket(choice, key: key)
                }
                guard let self, gen == self.generation else { return }
                self.connect(request, choice, gen)
            } catch {
                guard let self, gen == self.generation else { return }
                // Network errors can carry the address, and Gemini's address holds the key. Show only a safe line.
                let why = error is URLError ? "the connection failed (\((error as! URLError).code.rawValue))." : VoiceWire.scrub(error.localizedDescription, key: KeyStore.read(choice.provider.host) ?? "")
                self.stop("\(choice.provider.title): \(why)")
            }
        }
    }

    /// Ends the conversation. `message` shows in the settings and the pill.
    func stop(_ message: String?) {
        generation += 1
        reader?.cancel(); reader = nil; micReader?.cancel(); micReader = nil
        socket?.cancel(with: .normalClosure, reason: nil); socket = nil
        session?.invalidateAndCancel(); session = nil
        if let change { NotificationCenter.default.removeObserver(change) }
        change = nil
        if let audio { audio.inputNode.removeTap(onBus: 0); audio.stop() }
        audio = nil; player = nil; playRate = 0; resampler = nil; outgoing = Data(); playingUntil = 0
        codec = nil; gate = VoiceGate()
        mine = []; results = [:]; handedOff = []; cancelled = []
        bag.removeAll()
        if live { engine?.onEnded = nil }
        live = false
        if let message { show(message) } else { state = "" }
    }

    private func show(_ text: String) {
        state = text
        engine?.finish(text)
    }

    // MARK: the socket

    private func connect(_ request: URLRequest, _ choice: VoiceChoice, _ gen: Int) {
        let session = URLSession(configuration: .ephemeral)
        let socket = session.webSocketTask(with: request)
        socket.maximumMessageSize = 16 << 20
        self.session = session; self.socket = socket
        socket.resume()
        let codec = VoiceCodec(choice.provider)
        let opening = codec.opening(model: choice.resolvedModel)
        self.codec = codec
        opening.forEach(send)
        Task { [weak self] in
            try? await sleepMS(15_000)
            guard let self, gen == self.generation, self.audio == nil else { return }
            self.stop(Interface.say("%@ did not answer. Check the key, the model and the network.", choice.provider.title))
        }
        reader = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    let text: String
                    switch try await socket.receive() {
                    case .string(let s): text = s
                    case .data(let d): text = String(decoding: d, as: UTF8.self)
                    @unknown default: continue
                    }
                    guard let self, gen == self.generation else { return }
                    self.received(text)
                } catch {
                    guard let self, gen == self.generation else { return }
                    // The provider's reason, such as a wrong key or a session limit. It never holds the key.
                    let key = KeyStore.read(choice.provider.host) ?? ""
                    let why = socket.closeReason.map { VoiceWire.scrub(String(decoding: $0, as: UTF8.self), key: key) }.flatMap { $0.isEmpty ? nil : $0 }
                    return self.stop(Interface.say("%@ ended the conversation", choice.provider.title) + (why.map { ": \($0)" } ?? "."))
                }
            }
        }
    }

    private func send(_ text: String) {
        guard !text.isEmpty, let socket else { return }
        socket.send(.string(text)) { _ in }
    }

    private func received(_ text: String) {
        guard var codec else { return }
        let (events, replies) = codec.decode(text)
        self.codec = codec
        replies.forEach(send)
        for event in events {
            switch event {
            case .ready:
                guard audio == nil else { continue }
                do { try startAudio(); show(Interface.say("%@ is listening. Double-tap %@ to end.", provider.title, engine?.talkKey.shortcut.shownName ?? TalkShortcut.standard.shownName)) }
                catch { stop("\(provider.title): \(Interface.line(error.localizedDescription))") }
            case .audio(let data, let rate): gate.responded(); play(data, rate)
            case .interrupted: hush()
            case .speechStarted: gate.began(at: Self.now)
            case .heard(let words, let final): gate.heard(words, final: final, at: Self.now)
            case .boundary: gate.boundary(busy: deciding > 0)
            case .call(let call): deciding += 1; Task { await run(call); deciding -= 1 }
            case .cancelled(let ids): cancelled.formUnion(ids)
            // Before it is set up, a problem means the setup was refused, such as a wrong model name.
            case .problem(let why):
                let safe = VoiceWire.scrub(why, key: KeyStore.read(provider.host) ?? "")
                if audio == nil { stop("\(provider.title): \(safe)") } else { state = "\(provider.title): \(safe)" }
            case .closing: state = Interface.say("%@ will end the conversation soon.", provider.title)
            }
        }
    }

    // MARK: tools

    private func run(_ call: VoiceCall) async {
        guard let engine, live else { return }
        let gen = generation
        // The provider may write the owner's words down a moment after the call. Wait for this turn's transcript, briefly.
        if call.name == "do" || call.name == "read_screen" {
            let until = Self.now + VoiceGate.transcriptWait
            while gate.waiting(at: Self.now), Self.now < until { try? await sleepMS(50) }
        }
        guard gen == generation else { return }
        var reply: String, failed = false
        // Deciding and starting happen in one go on the main thread, so no question can open in between.
        switch gate.decide(call, question: engine.question, running: engine.voiceRunning, most: Engine.most, at: Self.now) {
        case .refuse(let why): reply = why; failed = true
        case .stop:
            let n = engine.voiceStop(mine)
            mine.removeAll(); handedOff.removeAll()
            if n > 0 { engine.finish("Stopped") }
            reply = n > 0 ? "Stopped \(n) of your requests." : "None of your requests were running. The owner's own requests are theirs to stop."
        case .status: reply = engine.voiceStatus()
        case .readScreen:
            // The owner sees each time their screen goes to the provider.
            engine.finish("Read the screen for \(provider.title)")
            reply = await engine.voiceScreen()
        case .start(let request, let owner):
            if let id = engine.voiceRequest(request, owner: owner) {
                mine.insert(id)
                reply = await wait(id)
            } else {
                reply = "It did not start: \(Prompt.quote(engine.status, 160))"; failed = true
            }
            // The reply can quote the screen. Nothing it says may start more work from the same words.
            gate.spend(owner: owner)
        }
        guard gen == generation, live, !cancelled.contains(call.id), var codec else { return }
        let out = codec.result(call, reply, failed: failed)
        self.codec = codec
        out.forEach(send)
    }

    /// Waits a few seconds for the request, so short ones answer in the same turn. Longer ones report when they end.
    private func wait(_ id: Int) async -> String {
        let until = Self.now + 12
        while Self.now < until {
            if let r = results.removeValue(forKey: id) { mine.remove(id); return VoiceTools.ended(id, r.line, failed: r.failed) }
            guard let engine else { break }
            if let q = engine.question { handedOff.insert(id); return VoiceTools.asking(id, q) }
            if !engine.voiceRunning(id) {
                try? await sleepMS(150)
                if let r = results.removeValue(forKey: id) { mine.remove(id); return VoiceTools.ended(id, r.line, failed: r.failed) }
                mine.remove(id); return "Request #\(id) stopped."
            }
            try? await sleepMS(100)
        }
        handedOff.insert(id)
        return VoiceTools.working(id, engine?.voiceLine(id) ?? "")
    }

    private func ended(_ id: Int, _ line: String, _ failed: Bool) {
        guard live, mine.contains(id) else { return }
        guard handedOff.remove(id) != nil else { results[id] = (line, failed); return }
        mine.remove(id)
        guard var codec else { return }
        // Only the number and outcome. Whatever the model says next cannot use earlier words to start something.
        gate.forget()
        let out = codec.note(id, failed: failed)
        self.codec = codec
        out.forEach(send)
    }

    // MARK: sound

    private func startAudio() throws {
        guard let codec else { return }
        let engine = AVAudioEngine(), input = engine.inputNode
        // The same echo cancelling as hands-free: the model must not hear its own voice from the speakers.
        echoCancelled = (try? input.setVoiceProcessingEnabled(true)) != nil
        if echoCancelled, #available(macOS 14, *) {
            input.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: false, duckingLevel: .min)
        }
        let format = input.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0, format.commonFormat == .pcmFormatFloat32 else { throw DiveError("Connect a microphone to continue.", code: "no_mic") }
        let player = AVAudioPlayerNode()
        engine.attach(player)
        playRate = codec.outputRate
        engine.connect(player, to: engine.mainMixerNode, format: Self.mono(playRate))
        resampler = MonoAt(codec.inputRate)
        let (stream, sink) = AsyncStream<SpeechBlock>.makeStream(bufferingPolicy: .bufferingNewest(200))
        input.installTap(onBus: 0, bufferSize: 1024, format: format, block: Self.tap(sink))
        micReader = Task { [weak self] in for await block in stream { guard !Task.isCancelled else { return }; self?.heard(block) } }
        // A new microphone or speaker stops the sound without an error. End clearly instead.
        change = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            // Switching on echo cancelling can send one change at the start. That one is not a new device.
            MainActor.assumeIsolated { if let self, self.live, Self.now - self.audioStarted > 2 { self.stop("The microphone or speakers changed. Start talking again.") } }
        }
        audioStarted = Self.now
        engine.prepare()
        try engine.start()
        player.play()
        self.audio = engine; self.player = player
    }

    private nonisolated static func tap(_ sink: AsyncStream<SpeechBlock>.Continuation) -> AVAudioNodeTapBlock {
        { buffer, _ in if let block = SpeechBlock(buffer, time: ProcessInfo.processInfo.systemUptime) { sink.yield(block) } }
    }

    private static func mono(_ rate: Int) -> AVAudioFormat { AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(rate), channels: 1, interleaved: false)! }

    /// Microphone sound to the provider, in pieces of about 100 ms.
    private func heard(_ block: SpeechBlock) {
        guard let codec, let resampler else { return }
        if holding { outgoing = Data(); return }
        if !echoCancelled, Self.now < playingUntil + 0.3 { outgoing = Data(); return }
        guard let samples = resampler.convert(block.buffer) else { return }
        outgoing.append(PCM.int16(samples))
        let piece = codec.inputRate / 10 * 2
        while outgoing.count >= piece {
            send(codec.audio(outgoing.prefix(piece)))
            outgoing.removeFirst(piece)
        }
    }

    private func play(_ data: Data, _ rate: Int) {
        guard let audio, let player, rate > 0 else { return }
        if rate != playRate {
            player.stop()
            audio.disconnectNodeOutput(player)
            audio.connect(player, to: audio.mainMixerNode, format: Self.mono(rate))
            playRate = rate
        }
        let samples = PCM.floats(data)
        guard !samples.isEmpty, let buffer = AVAudioPCMBuffer(pcmFormat: Self.mono(rate), frameCapacity: AVAudioFrameCount(samples.count)), let to = buffer.floatChannelData?[0] else { return }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { to.update(from: $0.baseAddress!, count: samples.count) }
        player.scheduleBuffer(buffer)
        if !player.isPlaying { player.play() }
        playingUntil = max(Self.now, playingUntil) + Double(samples.count) / Double(rate)
    }

    /// The owner talked over the model. What it was saying stops at once.
    private func hush() {
        player?.stop(); player?.play()
        playingUntil = 0
    }
}
