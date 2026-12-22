import Accelerate
import AVFoundation
import SomkobDriveCore
import Foundation

/// One microphone channel at 16 kHz, the form Parakeet reads.
final class Mono16 {
    private let out = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
    private var converter: AVAudioConverter?

    func convert(_ source: AVAudioPCMBuffer) -> [Float]? {
        // Echo cancelling gives several channels. The clean voice is always the first.
        guard let from = source.floatChannelData?[0], source.frameLength > 0,
              let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: source.format.sampleRate, channels: 1, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: source.frameLength), let to = buffer.floatChannelData?[0] else { return nil }
        buffer.frameLength = source.frameLength
        for i in 0..<Int(source.frameLength) { to[i] = from[i * source.stride] }
        if converter?.inputFormat != format { converter = AVAudioConverter(from: format, to: out) }
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * 16000 / format.sampleRate) + 64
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

/// The hands-free microphone. A pause ends each request, and it keeps listening while Dive works.
/// Audio stays in memory on this Mac and is dropped after each pause.
@MainActor final class OpenMic {
    var onSpeech: () -> Void = {}
    /// The words, and the seconds of quiet since the last one.
    var onWords: (String, Double) -> Void = { _, _ in }
    /// The words so far, and whether the owner has paused.
    var onPartial: (String, Bool) -> Void = { _, _ in }
    var onMissed: () -> Void = {}
    /// Talk ended with no words: noise, a click or silence. Parts started from it must stop.
    var onCleared: () -> Void = {}
    var onError: (String) -> Void = { _ in }
    /// Another app started recording (its bundle name) or stopped (nil).
    var onHeld: (String?) -> Void = { _ in }
    private(set) var held = false
    private var aside: Task<Void, Never>?
    private(set) var blocks = 0
    /// Test mode only.
    private(set) var peak: Float = 0, floor: Float = 0, begun = 0
    private(set) var echoCancelled = false
    private(set) var format = ""

    /// Ignore the app's spoken reply when echo cancellation is unavailable.
    var ignoresAudio: () -> Bool = { false }
    private var scribeKey: String?
    private var scribeSession: URLSession?
    private var scribeEndpoint = ScribeEndpoint()
    private var scribeQueue = ScribeTurnQueue()
    private var scribeTask: Task<Void, Never>?
    private var scribeGeneration = UUID()
    private var startGeneration = UUID()
    private let parakeet: Parakeet
    private var engine: AVAudioEngine?
    private var reader: Task<Void, Never>?, watch: Task<Void, Never>?
    private var change: NSObjectProtocol?
    private var lastBlock = 0.0, restarts = 0
    private var resampler = Mono16(), boundary = RoomEar()
    private var samples: [Float] = []
    private var open = false, asked = false, tries = 0, turn = 0
    private var voicedFrom = 0.0, woken = 0.0, peeked = 0.0, peeking = false, talk = 0
    /// Test mode only: how long each read took, in ms, and whether it gave words.
    private(set) var reads: [String] = []
    private var words: String?
    /// The owner is in the middle of saying something.

    init(_ parakeet: Parakeet) { self.parakeet = parakeet }

    func start(cancelEcho: Bool = true) async throws {
        stop()
        let generation = startGeneration
        if ScribeSettings.enabled {
            guard let key = KeyStore.read(ScribeAPI.host), !key.isEmpty else { throw DiveError("Save your ElevenLabs key first.") }
            scribeKey = key
            scribeSession = ScribeClient.session()
        }
        guard await AVCaptureDevice.requestAccess(for: .audio) else { throw DiveError("Enable Microphone for SomkobDrive under Privacy & Security.") }
        guard generation == startGeneration, !Task.isCancelled else { return }
        let other = await OtherMic.recording()
        guard generation == startGeneration, !Task.isCancelled else { return }
        if let other { held = true; onHeld(other) } else { try capture(cancelEcho: cancelEcho) }
        aside = Task { [weak self] in
            var free = 0
            while !Task.isCancelled {
                try? await sleepMS(250)
                let other = await OtherMic.recording()
                guard !Task.isCancelled, let self else { return }
                if let other {
                    free = 0
                    if !self.held { self.held = true; self.release(); self.clear(); self.onHeld(other) }
                } else if self.held {
                    // A short gap is the other app between two takes.
                    free += 1
                    if free >= 3 { self.held = false; self.restarts = 0; try? self.capture(cancelEcho: cancelEcho); self.onHeld(nil) }
                }
            }
        }
        watch = Task { [weak self] in
            while !Task.isCancelled {
                try? await sleepMS(2000)
                guard !Task.isCancelled, let self else { return }
                if self.held { continue }
                // A changed or lost microphone stops the sound without an error.
                if ProcessInfo.processInfo.systemUptime - self.lastBlock < 3 { self.restarts = 0; continue }
                self.restarts += 1
                guard self.restarts <= 5 else { self.stop(); return self.onError("The microphone stopped. Turn hands-free on again.") }
                self.release()
                // Echo cancelling is the part most likely to fail on a new device.
                try? self.capture(cancelEcho: cancelEcho && self.restarts < 3)
            }
        }
    }

    private func capture(cancelEcho: Bool) throws {
        let engine = AVAudioEngine(), node = engine.inputNode
        echoCancelled = false
        if cancelEcho, (try? node.setVoiceProcessingEnabled(true)) != nil {
            // Music and videos from this Mac must not become requests, and must not get quieter.
            if #available(macOS 14, *) {
                node.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: false, duckingLevel: .min)
            }
            echoCancelled = true
        }
        let format = node.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0, format.commonFormat == .pcmFormatFloat32 else { throw DiveError("Connect a microphone to continue.") }
        self.format = "\(format.channelCount) ch \(Int(format.sampleRate)) Hz"
        lastBlock = ProcessInfo.processInfo.systemUptime
        clear(); boundary = RoomEar(); resampler = Mono16()
        let (stream, sink) = AsyncStream<SpeechBlock>.makeStream(bufferingPolicy: .bufferingNewest(400))
        node.installTap(onBus: 0, bufferSize: 1024, format: format, block: Self.tap(sink))
        reader = Task { [weak self] in for await block in stream { guard !Task.isCancelled else { return }; self?.feed(block) } }
        self.engine = engine
        change = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self, self.engine?.isRunning == false { self.lastBlock = 0 } }
        }
        engine.prepare()
        try engine.start()
    }

    private nonisolated static func tap(_ sink: AsyncStream<SpeechBlock>.Continuation) -> AVAudioNodeTapBlock {
        { buffer, _ in if let block = SpeechBlock(buffer, time: ProcessInfo.processInfo.systemUptime) { sink.yield(block) } }
    }

    /// Loudness of each 10 ms of the first channel.
    private static func levels(_ buffer: AVAudioPCMBuffer) -> [Float] {
        guard let samples = buffer.floatChannelData?[0] else { return [] }
        let count = Int(buffer.frameLength), step = max(1, Int(buffer.format.sampleRate / 100))
        return stride(from: 0, to: count, by: step).map { start in
            var level: Float = 0
            vDSP_rmsqv(samples + start * buffer.stride, vDSP_Stride(buffer.stride), &level, vDSP_Length(min(count - start, step)))
            return level.isFinite ? level : 0
        }
    }

    /// Takes microphone sound, or test sound.
    func feed(_ block: SpeechBlock) {
        blocks += 1; lastBlock = ProcessInfo.processInfo.systemUptime
        var edges: [RoomEar.Edge] = []
        let levels = Self.levels(block.buffer), step = Double(block.buffer.frameLength) / block.buffer.format.sampleRate / Double(max(1, levels.count))
        for (i, level) in levels.enumerated() {
            if let edge = boundary.hear(level, seconds: step, end: block.time - Double(levels.count - 1 - i) * step) { edges.append(edge) }
            if testing { peak = max(peak, level); floor = boundary.floor }
        }
        if testing { begun += edges.filter { $0 == .began }.count }
        if let key = scribeKey {
            guard ProcessInfo.processInfo.systemUptime - block.receivedAt < 0.5 else {
                cancelScribe(); scribeEndpoint.reset(); return onError("Audio processing fell behind. Turn hands-free on again.")
            }
            if ignoresAudio() { scribeEndpoint.reset(); return }
            guard let audio = resampler.convert(block.buffer) else { return onError("Could not convert microphone audio.") }
            switch scribeEndpoint.feed(audio, began: edges.contains(.began), voiced: boundary.voiced,
                                      quiet: boundary.quiet, onset: boundary.onset ?? block.time, lastVoice: boundary.lastVoice ?? block.time) {
            case .none: break
            case .began: onSpeech()
            case .discarded, .tooLong: onCleared()
            case .utterance(let audio):
                guard scribeQueue.enqueue(audio, quiet: ScribeEndpoint.pause) else {
                    cancelScribe(); return onError("Too many speech requests waiting. Hands-free stopped; try again after the requests finish.")
                }
                uploadScribe(key: key)
            }
            return
        }
        samples += resampler.convert(block.buffer) ?? []
        if edges.contains(.began) {
            if !open { open = true; voicedFrom = boundary.onset ?? block.time; peeked = voicedFrom + 0.2; parakeet.wake(); woken = block.time; onSpeech() }
            // More speech: what was heard so far is only the first part.
            turn += 1; words = nil; asked = false; tries = 0
        }
        if boundary.voiced, block.time - woken > 1 { woken = block.time; parakeet.wake() }
        guard open else { if samples.count > 8000 { samples.removeFirst(samples.count - 8000) }; return }   // half a second before the first word
        if !asked, !peeking, block.time - peeked > 0.2, samples.count < 15 * 16000 { peeked = block.time; peek() }
        // Steady sound this long is music or a crowd, not a request.
        if samples.count > 40 * 16000 { clear(); return onCleared() }
        guard !boundary.voiced else { return }
        // Clicks and key taps are shorter than any word.
        if boundary.quiet >= 0.35, (boundary.lastVoice ?? 0) - voicedFrom < 0.15 { clear(); return onCleared() }
        if boundary.quiet >= 0.35, !asked { read() }
        if let words, boundary.quiet >= OpenTalk.pause(after: words) {
            clear()
            if !words.isEmpty { onWords(words, boundary.quiet) } else { onCleared() }
        }
    }

    /// Reads the words so far, so Dive can start before the sentence ends.
    private func peek() {
        peeking = true
        let id = talk
        Task { [weak self] in
            guard let self else { return }
            let text = await self.parakeet.hear(self.samples)
            self.peeking = false
            if let text, !text.isEmpty, id == self.talk, self.open { self.onPartial(text, false) }
        }
    }

    /// Reads during the pause, so the words are ready when the pause is long enough.
    private func read() {
        asked = true; tries += 1
        let id = turn
        Task { [weak self] in
            guard let self else { return }
            let from = ContinuousClock.now
            let text = await self.parakeet.hear(self.samples)
            if testing { self.reads.append("\(Int(from.duration(to: .now) / .milliseconds(1))) \(text == nil ? "nothing" : "words")") }
            guard id == self.turn, self.open else { return }
            if let text {
                // Stop must not wait for the full pause.
                if OpenTalk.kind(text) == .stop { self.clear(); return self.onWords(text, self.boundary.quiet) }
                self.words = text
                if !text.isEmpty { self.onPartial(text, true) }
            } else if self.tries < 2 { self.asked = false } else { self.clear(); self.onMissed() }
        }
    }

    private func clear() { talk += 1; open = false; asked = false; words = nil; tries = 0; turn += 1; samples.removeAll(keepingCapacity: true) }

    private func release() {
        cancelScribe()
        scribeEndpoint.reset()
        reader?.cancel(); reader = nil
        if let change { NotificationCenter.default.removeObserver(change) }
        change = nil
        engine?.inputNode.removeTap(onBus: 0); engine?.stop(); engine = nil
    }

    private func uploadScribe(key: String) {
        guard scribeTask == nil, let session = scribeSession else { return }
        let generation = scribeGeneration
        scribeTask = Task { [weak self] in
            guard let self else { return }
            defer { if generation == self.scribeGeneration { self.scribeTask = nil } }
            while !Task.isCancelled, generation == self.scribeGeneration, let turn = self.scribeQueue.next() {
                do {
                    let text = try await ScribeClient.transcribe(turn.samples, key: key, session: session)
                    guard !Task.isCancelled, generation == self.scribeGeneration, self.scribeQueue.complete(turn.id) else { return }
                    if text.isEmpty { self.onCleared() } else { self.onWords(text, turn.quiet) }
                } catch {
                    guard !Task.isCancelled, generation == self.scribeGeneration else { return }
                    self.cancelScribe()
                    self.onError(ScribeClient.message(error))
                    return
                }
            }
        }
    }

    /// Lock, stop, microphone interruptions and restarts must invalidate late transcripts.
    func discardPendingSpeech() {
        cancelScribe()
        scribeEndpoint.reset()
        boundary = RoomEar()
        resampler = Mono16()
    }

    private func cancelScribe() {
        scribeGeneration = UUID()
        scribeTask?.cancel(); scribeTask = nil
        scribeQueue.reset()
    }

    func stop() {
        startGeneration = UUID()
        scribeKey = nil
        scribeSession?.invalidateAndCancel(); scribeSession = nil
        watch?.cancel(); watch = nil; aside?.cancel(); aside = nil; held = false; restarts = 0; release(); clear(); boundary = RoomEar() }
}
