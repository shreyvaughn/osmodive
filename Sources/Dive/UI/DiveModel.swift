import AVFoundation
import DiveCore
import Speech
import SwiftUI

/// What the window and settings read and change. The Engine is the real one; `PreviewModel` feeds
/// the --render-ui pictures, so no AI session, microphone or speech helper starts to draw them.
@MainActor protocol DiveModel: ObservableObject {
    var handsFree: Bool { get }
    func switchHandsFree(_ on: Bool)
    var nameOnly: Bool { get set }
    var asks: Bool { get set }
    var eyes: Bool { get }
    func setEyes(_ on: Bool)
    func calibrate()
    var showEyes: Bool { get set }
    var pictures: Bool { get }
    func setPictures(_ on: Bool)
    var screenText: Bool { get }
    func setScreenText(_ on: Bool)
    var speechSetup: SpeechSetup { get }
    /// The shortcut the owner holds to talk.
    var talkKey: TalkKey { get }
    /// The Parakeet model is on disk.
    var speechInstalled: Bool { get }
    /// The Parakeet helper answered.
    var speechReady: Bool { get }
    func setUpSpeech()
    /// The language OsmoDive listens in.
    var language: SpeechLanguage { get }
    func setLanguage(_ language: SpeechLanguage)
    var ai: ModelChoice { get }
    func use(_ choice: ModelChoice) throws
    /// Why the chosen model did not work, such as a model the ChatGPT plan does not offer.
    var aiProblem: String? { get }
    /// What a double tap of right Option does, shown under Hands-free. A voice provider can change it
    /// (for example to start a voice conversation) by giving Engine its own `doubleTapHint`.
    var doubleTapHint: String { get }
    /// Instant mode: each finished part starts while the owner says the rest. Off at first.
    var instant: Bool { get set }
    /// Separate tasks joined by "also" run at the same time. On at first.
    var simultaneous: Bool { get set }
    /// A connected voice model (VoiceLink): start or end the conversation.
    func toggleVoice()
    /// A key for this voice provider is in the keychain.
    func voiceKeySaved(_ provider: VoiceProvider) -> Bool
    /// Spoken replies: when, which voice, how fast.
    var speaker: Speaker { get }
}

extension DiveModel {
    var doubleTapHint: String { Interface.say("Double-tap %@ to switch hands-free on or off from anywhere.", talkKey.shortcut.shown) }
}

extension Engine: DiveModel {
    func switchHandsFree(_ on: Bool) { setHandsFree(on) }
    var speechInstalled: Bool { Parakeet.installed }
    var speechReady: Bool { parakeet.ready }
    /// With a voice model connected, the double tap starts a conversation with it (see toggleHands in main.swift).
    var doubleTapHint: String {
        let p = VoiceChoice.saved.provider
        return p == .local ? Interface.say("Double-tap %@ to switch hands-free on or off from anywhere.", talkKey.shortcut.shown)
            : Interface.say("Double-tap %@ to start or end a conversation with %@. Hands-free here stays OsmoDive's own speech.", talkKey.shortcut.shown, p.title)
    }
    func toggleVoice() { VoiceLink.shared.toggle(self) }
    func voiceKeySaved(_ provider: VoiceProvider) -> Bool { provider.host.flatMap { KeyStore.read($0) }.map { !$0.isEmpty } ?? false }
}

/// Fixed values for the pictures made by --render-ui.
@MainActor final class PreviewModel: DiveModel {
    let talkKey = TalkKey()
    @Published var handsFree = false
    @Published var nameOnly = false
    @Published var asks = true
    @Published var eyes = false
    @Published var showEyes = false
    @Published var pictures = false
    @Published var screenText = false
    @Published var speechInstalled = true
    @Published var speechReady = true
    @Published var ai = ModelChoice(.claude)
    @Published var language = SpeechLanguage.english
    func setLanguage(_ language: SpeechLanguage) { self.language = language }
    @Published var aiProblem: String?
    @Published var instant = false
    @Published var simultaneous = true
    let speechSetup = SpeechSetup()
    /// Basic voices only, as on a Mac where no Premium voice was downloaded.
    var speaker = Speaker(preview: SpokenReplies(), voices: [
        SystemVoice(id: "com.apple.voice.compact.en-US.Samantha", name: "Samantha", language: "en-US", quality: .compact),
        SystemVoice(id: "com.apple.voice.compact.en-GB.Daniel", name: "Daniel", language: "en-GB", quality: .compact),
        SystemVoice(id: "com.apple.voice.compact.cs-CZ.Zuzana", name: "Zuzana", language: "cs-CZ", quality: .compact),
    ])
    func toggleVoice() {}
    func voiceKeySaved(_ provider: VoiceProvider) -> Bool { false }
    func switchHandsFree(_ on: Bool) { handsFree = on }
    func setEyes(_ on: Bool) { eyes = on }
    func calibrate() {}
    func setPictures(_ on: Bool) { pictures = on }
    func setScreenText(_ on: Bool) { screenText = on }
    func setUpSpeech() {}
    func use(_ choice: ModelChoice) throws { ai = choice; aiProblem = nil }
}

/// The macOS switches OsmoDive needs. Read every second while the window is open.
struct Permissions {
    var trusted: Bool
    var sees: Bool
    var hears: (note: String, pane: String)?

    @MainActor static func now() -> Permissions { Permissions(trusted: AXIsProcessTrusted(), sees: Look.allowed, hears: hearing()) }

    /// The once-a-second check. Screen Recording is asked only while "Look at pictures" is on.
    @MainActor static func now(lookingAtPictures: Bool, before: Permissions) -> Permissions {
        Permissions(trusted: AXIsProcessTrusted(), sees: lookingAtPictures ? Look.allowed : before.sees, hears: hearing())
    }

    /// Microphone and Speech Recognition. Nil when both are allowed or not asked yet.
    static func hearing() -> (note: String, pane: String)? {
        let mic = AVCaptureDevice.authorizationStatus(for: .audio), speech = SFSpeechRecognizer.authorizationStatus()
        if mic == .denied || mic == .restricted { return ("The microphone is off for OsmoDive.", "Privacy_Microphone") }
        if speech == .denied || speech == .restricted { return ("Speech Recognition is off for OsmoDive.", "Privacy_SpeechRecognition") }
        return nil
    }
}
