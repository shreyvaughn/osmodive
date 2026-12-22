import AppKit
import SomkobDriveCore
import Speech
import SwiftUI

/// Whether macOS can dictate a language on this Mac, without a server.
/// macOS has on-device dictation for many languages, but only English comes installed.
/// The others arrive once they are added under System Settings > Keyboard > Dictation.
enum AppleSpeech {
    static func hearsOnDevice(_ language: SpeechLanguage) -> Bool { hearsOnDevice(language.id) }
    static func hearsOnDevice(_ id: String) -> Bool {
        SFSpeechRecognizer(locale: Locale(identifier: id))?.supportsOnDeviceRecognition ?? false
    }
    static let dictationSettings = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!
}

/// The language picker, with what the chosen language still needs on this Mac.
struct LanguageRow<M: DiveModel>: View {
    @ObservedObject var engine: M
    var body: some View {
        let language = engine.language
        let apple = AppleSpeech.hearsOnDevice(language)
        let cloud = ScribeSettings.enabled
        SettingRow("Language", symbol: "globe", tint: .blue, detail: cloud ? "Scribe listens in Thai + English through ElevenLabs." : "SomkobDrive listens in \(language.name). Its own speech runs on this Mac.") {
            Picker("Language", selection: Binding(get: { engine.language }, set: { engine.setLanguage($0) })) {
                ForEach(SpeechLanguage.all) { Text($0.name).tag($0) }
            }
            .labelsHidden().fixedSize().disabled(cloud)
        }
        if !apple && !cloud {
            RowDivider()
            SettingRow("Dictation language", symbol: "keyboard", tint: .orange,
                       detail: "Add \(language.name) under System Settings > Keyboard > Dictation for live words while you talk. Until then, Parakeet writes your request when you let go of right ⌥.") {
                Button("Open Settings") { NSWorkspace.shared.open(AppleSpeech.dictationSettings) }
            }
        }
    }
}
