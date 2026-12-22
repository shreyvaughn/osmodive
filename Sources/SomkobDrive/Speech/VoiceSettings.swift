import SomkobDriveCore
import SwiftUI

/// The "Voice" setting on the Listening page: SomkobDrive's own speech (default), or a speech-to-speech model
/// the owner connects with their own key.
struct VoiceSettings<M: DiveModel>: View {
    @ObservedObject var engine: M
    @ObservedObject private var link = VoiceLink.shared
    @State private var draft = VoiceChoice.saved
    @State private var saved = VoiceChoice.saved
    @State private var key = ""
    @State private var message = ""

    /// Read from the keychain only when the provider changes or a key is saved.
    @State private var hasKey = false
    private func checkKey() { hasKey = engine.voiceKeySaved(draft.provider) }

    private var footer: String {
        var lines = [VoiceTools.privacyNote(draft.provider)]
        if draft.provider != .local { lines.append("Holding right ⌥ still uses SomkobDrive's own speech. Voice requests always ask before risky steps.") }
        if draft.provider == .elevenlabs { lines.append("The agent needs SomkobDrive's four client tools. See docs/VOICE.md.") }
        return lines.joined(separator: " ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            SettingsSection("Voice", footer: footer) {
                SettingRow("Voice", symbol: "person.wave.2.fill", tint: .pink,
                           detail: draft.provider == .local ? "SomkobDrive hears you and answers on this Mac." : "Talk with a voice model that uses SomkobDrive for you.",
                           badge: draft.provider == .local ? nil : "Beta") {
                    Picker("Voice", selection: $draft.provider) {
                        ForEach(VoiceProvider.allCases, id: \.self) { p in Text(p == .local ? "SomkobDrive (default)" : p.title).tag(p) }
                    }
                    .labelsHidden().fixedSize()
                }
                if draft.provider != .local {
                    RowDivider()
                    field(draft.provider == .elevenlabs ? "Agent ID" : "Model") {
                        if draft.provider == .elevenlabs {
                            TextField("Agent ID", text: $draft.agent, prompt: Text("Your ElevenLabs agent"))
                        } else {
                            TextField("Model", text: $draft.model, prompt: Text(draft.provider.defaultModel))
                        }
                    }
                    RowDivider()
                    field("API key") { SecureField(keyLabel, text: $key, prompt: Text(keyPrompt)) }
                }
            }
            HStack(spacing: Space.m) {
                if let line = [link.state, message].first(where: { !$0.isEmpty }) {
                    Text(line).font(.rowDetail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if draft != saved || !key.isEmpty {
                    Button("Save") { save() }.buttonStyle(.borderedProminent).tint(.dive)
                } else if draft.provider != .local {
                    Button(link.live ? "End Conversation" : "Start Talking") { engine.toggleVoice() }
                        .buttonStyle(.borderedProminent).tint(link.live ? .red : .dive)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textFieldStyle(.roundedBorder)
        .onChange(of: draft.provider) { _ in key = ""; message = ""; checkKey() }
        .onAppear { checkKey() }
    }

    /// A labelled line inside the group.
    private func field<Content: View>(_ label: String, @ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: Space.m) {
            Text(label).font(.rowTitle).frame(width: 104, alignment: .leading)
            content()
        }
        .padding(.horizontal, Space.m).padding(.vertical, 9)
    }

    private var keyLabel: String { draft.provider == .elevenlabs ? "ElevenLabs API key" : "\(draft.provider.company) API key" }
    private var keyPrompt: String {
        if hasKey { return "Saved. Empty keeps it" }
        return draft.provider == .elevenlabs ? "Empty for a public agent" : "\(draft.provider.company) API key"
    }

    private func save() {
        do {
            try draft.check()
            if !key.isEmpty, let host = draft.provider.host { try KeyStore.save(key.trimmed, for: host); key = ""; checkKey() }
            if link.live { link.stop("Voice conversation ended: the setting changed.") }
            VoiceChoice.saved = draft; saved = draft
            message = draft.provider == .local ? "SomkobDrive's own speech is on." : "Saved. Press Start Talking or double-tap right ⌥."
        } catch { message = error.localizedDescription }
    }
}
