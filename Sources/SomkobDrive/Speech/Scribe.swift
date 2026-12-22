import AVFoundation
import SomkobDriveCore
import Foundation
import SwiftUI

@MainActor enum ScribeSettings {
    static let enabledKey = "elevenLabsScribe"
    static var enabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }
}

/// Hold-to-talk: audio stays in memory until release. Cancelling drops late responses.
@MainActor final class ScribeSource: SpeechSource {
    let name = "ElevenLabs Scribe"
    private let report: (SpeechUpdate) -> Void
    private let key: String
    private var converter = Mono16()
    private var samples: [Float] = []
    private var boundary = SpeechBoundary()
    private var task: Task<Void, Never>?
    private var cancelled = false
    private var ending = false
    private let session: URLSession

    init(key: String, report: @escaping (SpeechUpdate) -> Void) {
        self.key = key; self.report = report
        session = ScribeClient.session()
    }
    func append(_ block: SpeechBlock) throws {
        guard !ending, !cancelled else { return }
        _ = boundary.inspect(block.buffer, end: block.time)
        guard let more = converter.convert(block.buffer) else { throw DiveError("Could not convert microphone audio. Please try again.") }
        guard samples.count + more.count <= ScribeAPI.maximumSamples else { throw DiveError("Scribe commands can be at most 45 seconds. Please use a shorter request.") }
        samples += more
    }
    func clearTurn() {}
    func finalizeRange() {}
    func finish() {
        guard !ending, !cancelled else { return }
        ending = true
        guard boundary.onset != nil, samples.count >= 3200 else {
            samples.removeAll(); report(.drained); return
        }
        let audio = samples
        samples.removeAll()
        task = Task { [weak self, session, key] in
            do {
                let words = try await ScribeClient.transcribe(audio, key: key, session: session)
                try Task.checkCancellation()
                guard let self, !self.cancelled else { return }
                self.report(.words(words, final: true))
                guard !self.cancelled else { return }
                self.report(.drained)
            } catch is CancellationError {
            } catch {
                guard let self, !self.cancelled else { return }
                self.report(.failed(ScribeClient.message(error)))
            }
        }
    }
    func cancel() {
        cancelled = true
        task?.cancel(); task = nil
        samples.removeAll()
        session.invalidateAndCancel()
    }
}

/// Shared by hold-to-talk and hands-free. Each caller owns cancellation of its upload.
@MainActor enum ScribeClient {
    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 30
        config.urlCache = nil
        config.httpCookieStorage = nil
        return URLSession(configuration: config, delegate: ScribeNoRedirect(), delegateQueue: nil)
    }
    static func transcribe(_ samples: [Float], key: String, session: URLSession) async throws -> String {
        try Task.checkCancellation()
        guard samples.count >= 3200, samples.count <= ScribeAPI.maximumSamples else {
            throw ScribeAPI.Failure("Please use a spoken request between 0.2 and 45 seconds.")
        }
        var pcm = Data(capacity: samples.count * 2)
        for value in samples {
            var sample = Int16(Int(max(-1, min(1, value.isFinite ? value : 0)) * 32767)).littleEndian
            withUnsafeBytes(of: &sample) { pcm.append(contentsOf: $0) }
        }
        let request = ScribeAPI.request(pcm: pcm, key: key)
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        return try ScribeAPI.transcript(data, status: (response as? HTTPURLResponse)?.statusCode ?? 0)
    }
    static func message(_ error: Error) -> String {
        (error as? ScribeAPI.Failure)?.message ?? "Could not reach ElevenLabs. Check your connection and try again."
    }
}

struct ScribeSettingsRow<M: DiveModel>: View {
    @ObservedObject var engine: M
    @AppStorage(ScribeSettings.enabledKey) private var enabled = false
    @State private var key = ""
    @State private var message = ""
    @State private var saved = false
    @State private var savedKeySuffix = ""

    private func refreshSavedKey() {
        let stored = KeyStore.read(ScribeAPI.host) ?? ""
        saved = !stored.isEmpty
        // Keep only the display suffix in view state, never the stored credential.
        savedKeySuffix = stored.count > 4 ? String(stored.suffix(4)) : ""
    }

    var body: some View {
        SettingsSection("Speech to Text", footer: "Thai + English speech is sent to ElevenLabs and uses your credits. Hands-free sends each phrase after a pause and may hear background voices. Audio is not saved on this Mac; ElevenLabs retention follows your account settings.") {
            SettingRow("ElevenLabs Scribe", symbol: "waveform", tint: .blue, detail: "ถอดเสียงไทยปนอังกฤษ แล้วใช้ AI เดิมควบคุม Mac") {
                Toggle("ElevenLabs Scribe", isOn: Binding(get: { enabled }, set: { on in
                    if on && !saved { message = "Paste an ElevenLabs key below and save it first."; return }
                    engine.switchHandsFree(false)
                    enabled = on
                    if on {
                        engine.setLanguage(SpeechLanguage("th-TH", "ไทย"))
                        engine.instant = false
                        VoiceLink.shared.stop("Using Scribe transcription")
                        VoiceChoice.saved = VoiceChoice(.local)
                    }
                })).labelsHidden().toggleStyle(.switch)
            }
            RowDivider()
            if saved {
                SettingRow("Saved API key", symbol: "key.fill", tint: .green, detail: "ElevenLabs") {
                    Text(savedKeySuffix.isEmpty ? "••••" : "•••• \(savedKeySuffix)")
                        .font(.system(.body, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(savedKeySuffix.isEmpty ? "API key saved" : "Saved API key ending in \(savedKeySuffix)")
                }
                RowDivider()
            }
            HStack(spacing: Space.m) {
                SecureField(saved ? "Paste a new API key to replace it" : "ElevenLabs API key", text: $key)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel(saved ? "New ElevenLabs API key" : "ElevenLabs API key")
                Button(saved ? "Replace Key" : "Save Key") {
                    do {
                        let clean = key.trimmed
                        guard !clean.isEmpty else { return }
                        engine.switchHandsFree(false)
                        try KeyStore.save(clean, for: ScribeAPI.host)
                        key = ""
                        refreshSavedKey()
                        message = enabled ? "API key saved." : "API key saved. Turn on ElevenLabs Scribe above."
                    } catch { message = "Could not save the key in Keychain." }
                }
                .buttonStyle(.bordered)
                .disabled(key.trimmed.isEmpty)
            }
            .padding(.horizontal, Space.m)
            .padding(.vertical, 12)
            if !message.isEmpty { Text(message).font(.caption).padding(.horizontal) }
        }.onAppear { if engine is Engine { refreshSavedKey() } }
    }
}

/// Never forward an API key or audio to a redirect destination.
private final class ScribeNoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
