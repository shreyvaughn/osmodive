import AVFoundation
import DiveCore
import Foundation

/// OsmoDive's spoken replies: a macOS voice, or a cloud or local server voice played as it streams.
/// Answers wait for each other. Anything else that is being spoken is replaced by the new line. Any cloud failure, or no sound within four seconds, says the line with the Mac voice
/// and keeps the reason in `problem` for the settings, so a reply is never lost in silence.
/// Never logs the text or a key.
@MainActor final class Speaker: NSObject, ObservableObject {
    /// One line to say. A progress line goes the same way as an answer, and the answer replaces it.
    struct Line {
        enum Kind { case answer, progress, sample }
        let id: Int, text: String, language: String, kind: Kind
    }

    enum PersonalVoice: Equatable { case unsupported, ask, denied, allowed }

    /// True from the moment a line is queued, also while a cloud voice is still loading, until its sound ends or fails.
    @Published private(set) var isSpeaking = false
    /// Sound is really coming out. While a cloud voice still loads, the microphone can hear the owner, also "stop".
    var isAudible: Bool { isSpeaking && (spoken != nil || sounded) }
    @Published var settings: SpokenReplies {
        didSet { if !previewOnly, !testing, settings != oldValue { UserDefaults.standard.set(settings.encoded(), forKey: SpokenReplies.key) } }
    }
    /// Why the last cloud line was said by the Mac voice instead. Cleared by the next line that plays.
    @Published private(set) var problem: String?
    @Published private(set) var systemVoices: [SystemVoice] = []
    @Published private(set) var personal: PersonalVoice = .unsupported
    /// Voices the chosen cloud kind offers, once loaded, and the line about loading them.
    @Published var cloudVoices: [CloudVoice] = []
    @Published var listLine: String?

    /// The kinds of line that began, in order, for a bench. Never the words.
    private(set) var began: [String] = []

    /// --render-ui pictures: fixed values, nothing saved, nothing played.
    let previewOnly: Bool
    private let fixedPrivate: Bool?
    var privateMode: Bool { fixedPrivate ?? Privacy.current }

    private let synth = AVSpeechSynthesizer()
    private var line: Line?, count = 0
    /// The last lines, and when each one ended.
    private var lately: [(text: String, until: ContinuousClock.Instant?)] = []
    /// Answers that wait until the current one has been said.
    private var next: [Line] = []
    /// The system utterance that belongs to the current line.
    private var spoken: ObjectIdentifier?
    private var task: Task<Void, Never>?, watchdog: Task<Void, Never>?
    private var audio: AVAudioEngine?, player: AVAudioPlayerNode?, pitch: AVAudioUnitTimePitch?
    private var change: NSObjectProtocol?
    private var pending = 0, streamEnded = false, sounded = false
    private let net: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 15
        c.urlCache = nil
        return URLSession(configuration: c, delegate: SameServer(), delegateQueue: nil)
    }()
    private static let format = AVAudioFormat(standardFormatWithSampleRate: Double(SpokenWire.rate), channels: 1)!

    override init() {
        settings = SpokenReplies.decode(UserDefaults.standard.data(forKey: SpokenReplies.key))
        previewOnly = false; fixedPrivate = nil
        super.init()
        synth.delegate = self
        reloadVoices()
    }

    /// For --render-ui pictures.
    init(preview settings: SpokenReplies, voices: [SystemVoice], personal: PersonalVoice = .ask, privateMode: Bool = false, problem: String? = nil) {
        self.settings = settings; previewOnly = true; fixedPrivate = privateMode
        super.init()
        systemVoices = voices; self.personal = personal; self.problem = problem
    }

    // MARK: speaking

    func say(_ text: String, language: String) { start(text, language: language, kind: .answer) }

    /// What it is doing, while it works. The answer replaces it.
    func sayProgress(_ text: String, language: String) { start(text, language: language, kind: .progress) }

    /// A short line in the speech language, in the chosen voice. Runs whatever `when` says.
    func preview() { start(VoiceRanking.sample(SpeechLanguage.current.id), language: SpeechLanguage.current.id, kind: .sample) }

    /// What was said out loud since `start`, which the microphone may have heard. A wireless microphone brings the end of a line up to a second late.
    func said(since start: ContinuousClock.Instant) -> String {
        lately.filter { $0.until.map { $0 > start - .milliseconds(1500) } ?? true }.map(\.text).joined(separator: " ")
    }

    /// An answer stopped before its end: the whole line and what was not heard of it. Nil when it goes on after all.
    var onCut: (String, String?) -> Void = { _, _ in }
    /// How far the voice is in the line: where the word it says now begins.
    private var place = 0
    /// Samples of the cloud voice that were handed to the player for this line.
    private var given = 0

    /// A cloud voice does not say which word it is at, so its place is a guess from the time.
    private func reach(_ line: Line) -> Int {
        guard spoken == nil else { return place }
        guard sounded, let player, let now = player.lastRenderTime, let time = player.playerTime(forNodeTime: now), time.sampleRate > 0 else { return place }
        let seconds = Double(time.sampleTime) / time.sampleRate, length = Double((line.text as NSString).length)
        return Int(streamEnded && given > 0 ? length * min(1, seconds * Double(SpokenWire.rate) / Double(given)) : min(length, seconds * 14))
    }

    private func cut() {
        if let line, line.kind == .answer {
            if !paused { place = reach(line) }
            onCut(line.text, Done.missed(line.text, from: place))
        }
        for l in next where l.kind == .answer { onCut(l.text, l.text) }
    }

    /// It went quiet because someone talks over it. `isSpeaking` is false until it goes on.
    private(set) var paused = false

    /// Quiet at once. `resume` says the rest and `drop` forgets it.
    func pause() {
        guard isSpeaking, let line else { return }
        // A line about the work is old by the time it could go on, and a cloud voice that has not sounded yet has nothing to pause.
        guard line.kind != .progress, isAudible else { return stop() }
        cut()
        paused = true; isSpeaking = false
        hush()
        if spoken != nil { synth.pauseSpeaking(at: .immediate) } else { player?.pause() }
    }

    /// The words over it were not for OsmoDive, so the owner gets the rest.
    func resume() {
        guard paused, line != nil else { return }
        paused = false; isSpeaking = true
        for l in [line].compactMap({ $0 }) + next { onCut(l.text, nil) }
        if let i = lately.indices.last { lately[i].until = nil }
        if spoken != nil { synth.continueSpeaking() } else { player?.play() }
    }

    func drop() { if paused { stop() } }

    private func hush() { if let i = lately.indices.last, lately[i].until == nil { lately[i].until = .now } }

    func stop() {
        if !paused { cut() }
        count += 1; line = nil; next.removeAll()
        hush()
        endCloud()
        if spoken != nil || synth.isSpeaking { synth.stopSpeaking(at: .immediate) }
        spoken = nil
        isSpeaking = false; paused = false
    }

    private func start(_ text: String, language: String, kind: Line.Kind) {
        guard !previewOnly else { return }
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Something new to say replaces a line that waits, or both would wait.
        drop()
        if kind == .answer, line?.kind == .answer {
            guard !words.isEmpty else { return }
            count += 1
            next.append(Line(id: count, text: words, language: language, kind: kind))
            return
        }
        stop()
        guard !words.isEmpty else { return }
        count += 1
        begin(Line(id: count, text: words, language: language, kind: kind))
    }

    private func begin(_ now: Line) {
        line = now; place = 0; given = 0
        isSpeaking = true
        lately = lately.suffix(7) + [(now.text, nil)]
        if testing { began.append("\(now.kind)") }
        switch settings.voice.effective(privateMode: privateMode) {
        case .system(let id): system(now, voice: id)
        case let voice: cloud(now, voice)
        }
    }

    /// The language of the Mac, and so of its system voice.
    static var macLanguage: String { Locale.preferredLanguages.first ?? "en-US" }

    private func system(_ l: Line, voice id: String?) {
        let u = AVSpeechUtterance(string: l.text)
        if VoiceRanking.usesMac(id, from: systemVoices, language: l.language, system: Self.macLanguage) {
            // With no voice of its own, the line is spoken in the system voice. This is the only way to a Siri voice.
            u.prefersAssistiveTechnologySettings = true
        } else if let v = VoiceRanking.pick(id, from: systemVoices, language: l.language), let voice = AVSpeechSynthesisVoice(identifier: v.id) {
            u.voice = voice
        } else {
            u.voice = AVSpeechSynthesisVoice(language: l.language)
        }
        u.rate = min(AVSpeechUtteranceMaximumSpeechRate, max(AVSpeechUtteranceMinimumSpeechRate, AVSpeechUtteranceDefaultSpeechRate * Float(settings.speed.factor)))
        spoken = ObjectIdentifier(u)
        synth.speak(u)
    }

    private func finished(_ id: Int) {
        guard line?.id == id else { return }
        line = nil; spoken = nil; paused = false
        hush()
        endCloud()
        if !next.isEmpty { return begin(next.removeFirst()) }
        isSpeaking = false
        stopEngine()
    }

    // MARK: cloud

    private func cloud(_ l: Line, _ voice: SpokenVoice) {
        let request: URLRequest, company = voice.company, key: String?
        do {
            switch voice {
            case .elevenlabs(let id):
                key = KeyStore.read(VoiceProvider.elevenlabs.host)
                request = try SpokenWire.elevenLabs(text: l.text, voice: id, key: key ?? "")
            case let .server(address, model, name):
                key = SpokenWire.keyName(address).flatMap { KeyStore.read($0) }
                request = try SpokenWire.serverSpeech(text: l.text, address: address, model: model, voice: name, speed: settings.speed.factor, key: key)
            case .system: return
            }
            // ElevenLabs gets no speed setting, so its own voice settings stay as the owner made them. It plays faster or slower here.
            try prepareEngine(rate: voice.kind == .elevenlabs ? settings.speed.factor : 1)
        } catch {
            return fallBack(l.id, error.localizedDescription)
        }
        pending = 0; streamEnded = false; sounded = false
        let id = l.id, net = net
        watchdog = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(SpokenWire.firstSound * 1_000_000_000))
            guard let self, !Task.isCancelled, self.line?.id == id, !self.sounded else { return }
            self.fallBack(id, "No sound from \(company) within \(Int(SpokenWire.firstSound)) seconds.")
        }
        task = Task.detached { [weak self] in
            do {
                let (bytes, response) = try await net.bytes(for: request)
                let http = response as? HTTPURLResponse
                let status = http?.statusCode ?? 0, type = http?.value(forHTTPHeaderField: "Content-Type")
                if !(200..<300).contains(status) || SpokenWire.problem(status: status, contentType: type, body: Data(), company: company, key: key) != nil {
                    var body = Data()
                    for try await b in bytes { body.append(b); if body.count >= 4000 { break } }
                    let why = SpokenWire.problem(status: status, contentType: type, body: body, company: company, key: key) ?? Interface.say("%@ sent no sound.", company)
                    await self?.fallBack(id, why)
                    return
                }
                var pcm = PCMStream(), chunk = Data(), size = 2400
                chunk.reserveCapacity(9600)
                for try await b in bytes {
                    chunk.append(b)
                    if chunk.count >= size {
                        // The first piece is short, so sound starts early.
                        let samples = pcm.push(chunk)
                        chunk.removeAll(keepingCapacity: true); size = 9600
                        guard await self?.play(samples, id) == true else { return }
                    }
                }
                let rest = pcm.push(chunk) + pcm.finish()
                guard await self?.play(rest, id) == true else { return }
                await self?.ended(id)
            } catch is CancellationError {
            } catch let e as URLError where e.code == .cancelled {
            } catch {
                let why = error is URLError ? "\(company) could not be reached (\((error as! URLError).code.rawValue))." : VoiceWire.scrub(KeyHelp.scrub(error.localizedDescription, key: key), key: key ?? "")
                await self?.broke(id, why)
            }
        }
    }

    /// Plays samples for the current line. False once the line is gone, so the stream stops.
    private func play(_ samples: [Float], _ id: Int) -> Bool {
        guard line?.id == id, spoken == nil, let player else { return false }
        guard !samples.isEmpty else { return true }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: AVAudioFrameCount(samples.count)), let to = buffer.floatChannelData?[0] else { return true }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { to.update(from: $0.baseAddress!, count: samples.count) }
        pending += 1; given += samples.count
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in self?.played(id) }
        }
        if !paused, !player.isPlaying { player.play() }
        if !sounded { sounded = true; problem = nil; watchdog?.cancel() }
        return true
    }

    private func played(_ id: Int) {
        guard line?.id == id, spoken == nil else { return }
        pending -= 1
        if streamEnded, pending <= 0 { finished(id) }
    }

    private func ended(_ id: Int) {
        guard line?.id == id, spoken == nil else { return }
        streamEnded = true
        if !sounded { return fallBack(id, Interface.say("%@ sent no sound.", settings.voice.company)) }
        if pending <= 0 { finished(id) }
    }

    /// The stream failed. Words that already sounded are not said again.
    private func broke(_ id: Int, _ why: String) {
        guard line?.id == id, spoken == nil else { return }
        guard sounded else { return fallBack(id, why) }
        problem = why
        streamEnded = true
        if pending <= 0 { finished(id) }
    }

    /// The cloud voice failed: say the same line with the Mac voice and keep the reason.
    private func fallBack(_ id: Int, _ why: String) {
        guard let l = line, l.id == id, spoken == nil else { return }
        if paused { problem = why; return stop() }
        problem = why
        endCloud()
        system(l, voice: nil)
    }

    private func endCloud() {
        task?.cancel(); task = nil
        watchdog?.cancel(); watchdog = nil
        player?.stop()
        pending = 0; streamEnded = false; sounded = false
    }

    private func prepareEngine(rate: Double) throws {
        if audio == nil {
            let engine = AVAudioEngine(), player = AVAudioPlayerNode(), pitch = AVAudioUnitTimePitch()
            engine.attach(player); engine.attach(pitch)
            engine.connect(player, to: pitch, format: Self.format)
            engine.connect(pitch, to: engine.mainMixerNode, format: Self.format)
            // New speakers stop the engine without an error. Start again on the next line; the current one is said by the Mac voice.
            change = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let id = self.line?.id
                    self.dropEngine()
                    if let id, self.spoken == nil { self.fallBack(id, "The speakers changed.") }
                }
            }
            audio = engine; self.player = player; self.pitch = pitch
        }
        pitch?.rate = Float(rate)
        guard let audio else { return }
        if !audio.isRunning {
            audio.prepare()
            do { try audio.start() } catch { dropEngine(); throw VoiceError("The speakers could not start.") }
        }
    }

    private func stopEngine() { if audio?.isRunning == true { player?.stop(); audio?.stop() } }

    private func dropEngine() {
        if let change { NotificationCenter.default.removeObserver(change) }
        change = nil
        player?.stop(); audio?.stop()
        audio = nil; player = nil; pitch = nil
    }

    // MARK: voices

    func reloadVoices() {
        guard !previewOnly else { return }
        systemVoices = AVSpeechSynthesisVoice.speechVoices().map { v in
            var personal = false, novelty = false
            if #available(macOS 14, *) { personal = v.voiceTraits.contains(.isPersonalVoice); novelty = v.voiceTraits.contains(.isNoveltyVoice) }
            let quality: SystemVoice.Quality = switch v.quality { case .premium: .premium; case .enhanced: .enhanced; default: .compact }
            return SystemVoice(id: v.identifier, name: v.name, language: v.language, quality: quality, personal: personal, novelty: novelty)
        }
        refreshPersonal()
    }

    private func refreshPersonal() {
        guard #available(macOS 14, *) else { personal = .unsupported; return }
        personal = switch AVSpeechSynthesizer.personalVoiceAuthorizationStatus {
        case .authorized: .allowed
        case .denied: .denied
        case .notDetermined: .ask
        default: .unsupported
        }
    }

    /// Only on the owner's click. macOS asks them, then their Personal Voice joins the list.
    func allowPersonalVoice() {
        guard !previewOnly, #available(macOS 14, *) else { return }
        AVSpeechSynthesizer.requestPersonalVoiceAuthorization { [weak self] _ in
            Task { @MainActor in self?.reloadVoices() }
        }
    }

    /// Loads the voices of the chosen cloud kind: the owner's ElevenLabs voices, or the server's list.
    func loadCloudVoices() {
        guard !previewOnly else { return }
        let voice = settings.voice
        guard voice.effective(privateMode: privateMode) == voice else { listLine = "Private mode is on, so this voice service is not asked."; return }
        let request: URLRequest, key: String?
        do {
            switch voice {
            case .elevenlabs:
                key = KeyStore.read(VoiceProvider.elevenlabs.host)
                request = try SpokenWire.elevenLabsVoices(key: key ?? "")
            case .server(let address, _, _):
                key = SpokenWire.keyName(address).flatMap { KeyStore.read($0) }
                request = try SpokenWire.serverVoices(address: address, key: key)
            case .system: return
            }
        } catch { listLine = error.localizedDescription; return }
        listLine = "Loading voices"
        let company = voice.company, net = net
        Task { [weak self] in
            let line: String, found: [CloudVoice]
            do {
                let (data, response) = try await net.data(for: request)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                if !(200..<300).contains(status) {
                    found = []; line = SpokenWire.problem(status: status, contentType: nil, body: data, company: company, key: key) ?? Interface.say("%@ sent no list.", company)
                } else {
                    found = try voice.kind == .elevenlabs ? SpokenWire.elevenLabsVoices(from: data) : SpokenWire.serverVoices(from: data)
                    line = found.isEmpty ? "No voices found. Paste a voice ID." : Interface.say("%@ voices", "\(found.count)")
                }
            } catch {
                found = []
                line = error is URLError ? Interface.say("%@ could not be reached.", company) : VoiceWire.scrub(KeyHelp.scrub(error.localizedDescription, key: key), key: key ?? "")
            }
            guard let self, self.settings.voice.kind == voice.kind else { return }
            self.cloudVoices = found; self.listLine = line
        }
    }

    func setPreview(cloudVoices: [CloudVoice], listLine: String?) { self.cloudVoices = cloudVoices; self.listLine = listLine }
}

extension Speaker: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) { done(ObjectIdentifier(utterance)) }
    nonisolated func speechSynthesizer(_: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) { done(ObjectIdentifier(utterance)) }

    nonisolated func speechSynthesizer(_: AVSpeechSynthesizer, willSpeakRangeOfSpeechString range: NSRange, utterance: AVSpeechUtterance) {
        let u = ObjectIdentifier(utterance), at = range.location
        Task { @MainActor [weak self] in if let self, self.spoken == u, !self.paused { self.place = at } }
    }

    private nonisolated func done(_ u: ObjectIdentifier) {
        Task { @MainActor [weak self] in
            guard let self, self.spoken == u, let id = self.line?.id else { return }
            self.finished(id)
        }
    }
}

/// The text and the key go only to the server the owner chose. A redirect to another one is refused, so the reply is said by the Mac voice.
private final class SameServer: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_: URLSession, task: URLSessionTask, willPerformHTTPRedirection _: HTTPURLResponse, newRequest: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(SpokenWire.sameServer(task.originalRequest?.url, newRequest.url) ? newRequest : nil)
    }
}
