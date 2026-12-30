import AVFoundation
import Foundation
import Speech

/// A final recognition range can be just part of a longer instruction.
/// The caller owns endpointing. Only an explicit hold release ends the stream.
enum SpeechUpdate {
    case words(String, final: Bool)
    case drained
    case failed(String)
}

@MainActor
protocol SpeechSource: AnyObject {
    var name: String { get }
    func append(_ block: SpeechBlock) throws
    func finalizeRange()
    func clearTurn()
    func finish()
    func cancel()
}

/// No live words: macOS cannot dictate this language on this Mac yet. The audio still goes to Parakeet,
/// which writes the whole request when right Option is let go.
@MainActor
final class HeardLater: SpeechSource {
    let name = "Parakeet only"
    private let report: (SpeechUpdate) -> Void
    init(report: @escaping (SpeechUpdate) -> Void) { self.report = report }
    func append(_ block: SpeechBlock) throws {}
    func finalizeRange() {}
    func clearTurn() {}
    /// Nothing of its own to confirm, so Parakeet's words decide.
    func finish() { report(.drained) }
    func cancel() {}
}

/// SFSpeechRecognizer emits a cumulative transcript for a request. Rotate
/// requests when they end, with one continuous audio tap above the recognizer.
@MainActor
final class LocalDictation: SpeechSource {
    let name = "On-device speech"
    private let recognizer: SFSpeechRecognizer
    private let report: (SpeechUpdate) -> Void
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var recognition: SFSpeechRecognitionTask?
    private var ticket = UUID()
    private var prefix = ""
    private var interim = ""
    private var ending = false
    private var backlog: [AVAudioPCMBuffer] = []

    init(locale: Locale, report: @escaping (SpeechUpdate) -> Void) throws {
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.isAvailable,
            recognizer.supportsOnDeviceRecognition
        else { throw DiveError("macOS cannot hear this language on this Mac yet. Set up Parakeet speech in the OsmoDive window, or add the language under Keyboard > Dictation.", code: "speech_language") }
        self.recognizer = recognizer
        self.report = report
        begin()
    }

    private func begin() {
        let buffer = SFSpeechAudioBufferRecognitionRequest()
        buffer.shouldReportPartialResults = true
        buffer.requiresOnDeviceRecognition = true
        buffer.taskHint = .dictation
        buffer.contextualStrings = ["click", "double click", "right click", "drag", "scroll down", "scroll up", "press command", "next tab"]
        request = buffer
        let id = UUID()
        ticket = id
        recognition = recognizer.recognitionTask(with: buffer) { [weak self] result, error in
            let words = result?.bestTranscription.formattedString
            let final = result?.isFinal == true
            let noSpeech = (error as NSError?)?.code == 1110
            let failed = error != nil
            Task { @MainActor in
                guard let self, id == self.ticket else { return }
                if final || (failed && noSpeech && self.interim.isEmpty) {
                    self.complete(words ?? "")
                } else if failed {
                    self.report(.failed("On-device transcription ended. Start listening again."))
                } else if let words {
                    self.interim = words.trimmed
                    self.report(.words(self.combined(self.interim), final: false))
                }
            }
        }
        for item in backlog { buffer.append(item) }
        backlog.removeAll(keepingCapacity: true)
    }

    private func combined(_ value: String) -> String {
        [prefix, value.trimmed].filter { !$0.isEmpty }.joined(separator: " ")
    }

    private func complete(_ words: String) {
        let lost = words.trimmed.isEmpty && !interim.isEmpty
        ticket = UUID()
        request = nil
        recognition = nil
        interim = ""
        if lost {
            report(.failed("The last words were unclear. Repeat the instruction."))
            return
        }
        prefix = combined(words)
        if ending && backlog.isEmpty {
            report(.words(prefix, final: true))
            report(.drained)
        } else {
            begin()
            if ending { finalizeRange() }
            report(.words(prefix, final: true))
        }
    }

    func append(_ block: SpeechBlock) throws {
        let buffer = block.buffer
        if let request {
            request.append(buffer)
        } else {
            guard backlog.count < 64 else { throw DiveError("Speech recognition fell behind. Please try again.", code: "speech_behind") }
            backlog.append(buffer)
        }
    }

    func clearTurn() { prefix = "" }
    func finalizeRange() {
        request?.endAudio()
        request = nil
    }
    func finish() {
        ending = true
        finalizeRange()
    }
    func cancel() {
        ticket = UUID()
        request?.endAudio()
        request = nil
        recognition?.cancel()
        recognition = nil
        backlog.removeAll()
    }
}

/// Keep time ranges, not a string of every interim hypothesis. An update
/// replaces any overlapping hypothesis. Cleared audio must never replay.
struct SpeechRanges {
    private struct Piece {
        var start: TimeInterval
        var end: TimeInterval
        var text: String
        var final: Bool
    }
    private var pieces: [Piece] = []
    private var through = 0.0

    mutating func clear() {
        through = max(through, pieces.last?.end ?? 0)
        pieces.removeAll()
    }
    mutating func replace(
        start: Double, end: Double, text: String, final: Bool, finalizedThrough: Double = 0
    ) -> (String, Bool)? {
        guard start.isFinite, end.isFinite, end > start, start >= through else { return nil }
        guard !pieces.contains(where: { $0.final && $0.start < end && $0.end > start }) else { return nil }
        pieces.removeAll { $0.start < end && $0.end > start }
        pieces.append(Piece(start: start, end: end, text: text, final: final))
        // SpeechModuleResult.isFinal can be false even for the last result
        // covering a range. A later result can finalize those earlier words.
        for i in pieces.indices where pieces[i].end <= finalizedThrough {
            pieces[i].final = true
        }
        pieces.sort { $0.start < $1.start }
        return (pieces.map(\.text).joined().trimmed, pieces.allSatisfy(\.final))
    }
}

@available(macOS 26, *)
@MainActor
final class StreamingTranscription: SpeechSource {
    let name = "SpeechAnalyzer"
    private let analyzer: SpeechAnalyzer
    private let converter: AVAudioConverter
    private let report: (SpeechUpdate) -> Void
    private var resultTask: Task<Void, Never>?
    private var flushTask: Task<Void, Never>?
    private var continuation: AsyncStream<AnalyzerInput>.Continuation?
    private var ranges = SpeechRanges()
    private var ending = false
    private var cancelled = false

    private init(analyzer: SpeechAnalyzer, converter: AVAudioConverter, report: @escaping (SpeechUpdate) -> Void) {
        self.analyzer = analyzer
        self.converter = converter
        self.report = report
    }

    /// Probe installed assets only. No installation or reservation is requested.
    static func make(locale: Locale, format: AVAudioFormat, report: @escaping (SpeechUpdate) -> Void) async throws
        -> StreamingTranscription?
    {
        // Apple WWDC25 session 277 checks the installed locales by BCP-47 tag.
        // A shared locale can be installed even when this app has no reservation.
        guard SpeechTranscriber.isAvailable,
            let match = await SpeechTranscriber.supportedLocale(equivalentTo: locale),
            await SpeechTranscriber.installedLocales.contains(where: {
                $0.identifier(.bcp47) == match.identifier(.bcp47)
            })
        else { return nil }
        let transcriber = SpeechTranscriber(
            locale: match, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults],
            attributeOptions: [])
        guard let target = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]),
            let converter = AVAudioConverter(from: format, to: target)
        else { return nil }
        try Task.checkCancellation()
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let source = StreamingTranscription(analyzer: analyzer, converter: converter, report: report)
        let (input, continuation) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingOldest(24))
        source.continuation = continuation
        do {
            try await analyzer.prepareToAnalyze(in: target)
            try Task.checkCancellation()
            try await analyzer.start(inputSequence: input)
        } catch {
            source.cancel()
            throw error
        }
        source.resultTask = Task { [weak source] in
            do {
                for try await result in transcriber.results {
                    guard let source, !source.cancelled, !Task.isCancelled else { return }
                    if let (text, final) = source.ranges.replace(
                        start: result.range.start.seconds, end: result.range.end.seconds,
                        text: String(result.text.characters), final: result.isFinal,
                        finalizedThrough: result.resultsFinalizationTime.seconds)
                    {
                        source.report(.words(text, final: final))
                    }
                }
                guard let source, !source.cancelled else { return }
                source.report(source.ending ? .drained : .failed("Speech recognition ended. Start listening again."))
            } catch {
                source?.fail()
            }
        }
        return source
    }

    func append(_ block: SpeechBlock) throws {
        let buffer = block.buffer
        guard buffer.format == converter.inputFormat else { throw DiveError("The microphone changed. Restart voice.", code: "mic_changed") }
        let rate = converter.outputFormat.sampleRate / converter.inputFormat.sampleRate
        let capacity = AVAudioFrameCount(ceil(Double(buffer.frameLength) * rate)) + 32
        guard let output = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: capacity) else {
            throw DiveError("Couldn’t allocate a speech buffer.", code: "speech_buffer")
        }
        var error: NSError?
        var sent = false
        let status = converter.convert(to: output, error: &error) { _, flag in
            if sent {
                flag.pointee = .noDataNow
                return nil
            }
            sent = true
            flag.pointee = .haveData
            return block.buffer
        }
        guard status != .error, error == nil else { throw DiveError("Couldn’t convert microphone audio.", code: "audio_convert") }
        guard output.frameLength > 0 else { return }
        guard case .enqueued = continuation?.yield(AnalyzerInput(buffer: output)) else {
            throw DiveError("Speech recognition fell behind. Please repeat your request.", code: "speech_behind")
        }
    }

    func clearTurn() { ranges.clear() }

    func finalizeRange() {
        guard flushTask == nil, !ending else { return }
        flushTask = Task { [weak self, analyzer] in
            do { try await analyzer.finalize(through: nil) } catch {
                if self?.ending == false { self?.fail() }
            }
            self?.flushTask = nil
        }
    }

    func finish() {
        ending = true
        continuation?.finish()
        continuation = nil
        let previous = flushTask
        flushTask = Task { [weak self, analyzer] in
            await previous?.value
            do { try await analyzer.finalizeAndFinishThroughEndOfInput() } catch { self?.fail() }
        }
    }

    private func fail() {
        if !cancelled { report(.failed("On-device streaming failed. Please repeat your request.")) }
    }

    func cancel() {
        cancelled = true
        continuation?.finish()
        continuation = nil
        resultTask?.cancel()
        flushTask?.cancel()
        Task { [analyzer] in await analyzer.cancelAndFinishNow() }
    }
}
