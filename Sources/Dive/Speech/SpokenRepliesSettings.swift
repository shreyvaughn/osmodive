import AppKit
import DiveCore
import SwiftUI

enum SpokenSettingsLinks {
    /// Accessibility > Read & Speak (Spoken Content on older macOS), with the system voice and the free Premium voices.
    static let spokenContent = URL(string: "x-apple.systempreferences:com.apple.preference.universalaccess?SpokenContent")!
    /// Kokoro-FastAPI's defaults, filled in when the owner picks "Own server".
    static let kokoro = SpokenVoice.server(address: "http://localhost:8880/v1", model: "kokoro", voice: "af_heart")
}

/// "Spoken replies" on the Listening page: when OsmoDive speaks its answers, the voice, and the speed.
/// The connected voice conversation above it keeps its own voice.
struct SpokenRepliesSettings<M: DiveModel>: View {
    @ObservedObject var engine: M
    @ObservedObject var speaker: Speaker
    @State private var key = ""
    @State private var hasKey = false
    @State private var keyLine: String?

    init(engine: M) { self.engine = engine; speaker = engine.speaker }


    private enum Pick: Hashable { case auto, system(String), elevenlabs, server }

    private var settings: SpokenReplies { speaker.settings }
    private var language: String { engine.language.id }
    private var ranked: [SystemVoice] { VoiceRanking.ranked(speaker.systemVoices, language: language) }
    private var automatic: SystemVoice? { VoiceRanking.automatic(speaker.systemVoices, language: language) }
    /// The Mac's own voice can speak this language, and does so now.
    private var hasMac: Bool { VoiceRanking.usesMac(VoiceRanking.mac, from: speaker.systemVoices, language: language, system: Speaker.macLanguage) }
    private var usesMac: Bool { if case .system(let id) = settings.voice { VoiceRanking.usesMac(id, from: speaker.systemVoices, language: language, system: Speaker.macLanguage) } else { false } }
    private var automaticName: String? {
        VoiceRanking.usesMac(nil, from: speaker.systemVoices, language: language, system: Speaker.macLanguage) ? "System voice" : automatic?.name
    }
    private var blocked: Bool { speaker.privateMode && settings.voice.sendsText }

    private var pick: Binding<Pick> {
        Binding(get: {
            switch settings.voice {
            case .system(let id): if let id, id == VoiceRanking.mac ? hasMac : ranked.contains(where: { $0.id == id }) { .system(id) } else { .auto }
            case .elevenlabs: .elevenlabs
            case .server: .server
            }
        }, set: { p in
            let before = settings.voice.kind
            switch p {
            case .auto: speaker.settings.voice = .system(nil)
            case .system(let id): speaker.settings.voice = .system(id)
            case .elevenlabs: if before != .elevenlabs { speaker.settings.voice = .elevenlabs(voice: "") }
            case .server: if before != .server { speaker.settings.voice = SpokenSettingsLinks.kokoro }
            }
            if settings.voice.kind != before { key = ""; keyLine = nil; speaker.cloudVoices = []; speaker.listLine = nil; checkKey() }
        })
    }

    private var footer: String? {
        var lines: [String] = []
        if settings.voice.sendsText { lines.append(Interface.say("The text OsmoDive speaks goes to %@.", settings.voice.company)) }
        if blocked { lines.append(Interface.say("Private mode is on, so the Mac voice speaks instead.")) }
        if settings.voice.kind == .server, !settings.voice.sendsText { lines.append(Interface.say("A server at localhost keeps the text on this Mac.")) }
        return lines.isEmpty ? nil : lines.joined(separator: " ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            SettingsSection("Spoken replies", footer: settings.when == .off ? nil : footer) {
                SettingRow("Speak replies", symbol: "speaker.wave.2.fill", tint: .green, detail: whenDetail) {
                    Picker("Speak replies", selection: $speaker.settings.when) {
                        ForEach(SpokenReplies.When.allCases, id: \.self) { Text(Interface.say($0.title)).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                if settings.when != .off {
                    RowDivider()
                    SettingRow("Voice", symbol: "person.wave.2.fill", tint: .mint, detail: voiceDetail) {
                        Picker("Voice", selection: pick) {
                            Text(automaticName.map { Interface.say("Automatic (%@)", Interface.say($0)) } ?? Interface.say("Automatic")).tag(Pick.auto)
                            if hasMac { Text("System voice").tag(Pick.system(VoiceRanking.mac)) }
                            Divider()
                            ForEach(ranked) { Text($0.label).tag(Pick.system($0.id)) }
                            Divider()
                            Text("ElevenLabs").tag(Pick.elevenlabs)
                            Text("Own server").tag(Pick.server)
                        }
                        .labelsHidden().fixedSize()
                    }
                    cloudFields
                    RowDivider()
                    SettingRow("Speed", symbol: "gauge.with.dots.needle.67percent", tint: .blue) {
                        Picker("Speed", selection: $speaker.settings.speed) {
                            ForEach(SpokenReplies.Speed.allCases, id: \.self) { Text(Interface.say($0.title)).tag($0) }
                        }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                    }
                    RowDivider()
                    SettingRow("Sample", symbol: "play.fill", tint: .gray, detail: "One short line in this voice.") {
                        Button(speaker.isSpeaking ? "Stop" : "Play Sample") { speaker.isSpeaking ? speaker.stop() : speaker.preview() }
                    }
                    RowDivider()
                    SettingRow("Talk while it works", symbol: "ellipsis.bubble.fill", tint: .orange, detail: "Says what it is doing, such as “Searching Google for whales”, when a request takes longer.") {
                        Toggle("Talk while it works", isOn: $speaker.settings.progress).toggleStyle(.switch).labelsHidden()
                    }
                    if settings.voice.kind == .system { systemExtras }
                }
            }
            if settings.when != .off, let problem = speaker.problem {
                Notice(text: Interface.say("The last reply used the Mac voice. %@", Interface.line(problem)))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textFieldStyle(.roundedBorder)
        .onAppear { checkKey() }
    }

    private var whenDetail: String {
        switch settings.when {
        case .off: "Shows answers without speaking."
        case .handsFree: "Out loud in hands-free."
        case .always: "Out loud every time."
        }
    }

    private var voiceDetail: String {
        switch settings.voice {
        case .system: return "A voice on this Mac."
        case .elevenlabs: return blocked ? "Private mode: the Mac voice speaks." : "Your ElevenLabs voices, including cloned ones."
        case .server(let address, _, _):
            if blocked { return "Private mode: the Mac voice speaks." }
            return SpokenWire.isThisMac(address) ? "A speech server on this Mac, such as Kokoro." : "A server with the OpenAI speech format."
        }
    }

    // MARK: macOS voices

    @ViewBuilder private var systemExtras: some View {
        if speaker.personal == .ask {
            RowDivider()
            SettingRow("Personal Voice", symbol: "person.crop.circle.fill", tint: .indigo, detail: "Let OsmoDive speak in the voice you made on this Mac.") {
                Button("Allow") { speaker.allowPersonalVoice() }
            }
        }
        if usesMac {
            RowDivider()
            SettingRow("System voice", symbol: "waveform", tint: .orange,
                       detail: "The voice your whole Mac speaks with. For the most natural sound, choose a Siri voice under Read & Speak > System voice.") {
                Button("Change Voice") { NSWorkspace.shared.open(SpokenSettingsLinks.spokenContent) }
            }
        } else if VoiceRanking.onlyBasic(speaker.systemVoices, language: language) {
            RowDivider()
            SettingRow("Better voices", symbol: "arrow.down.circle.fill", tint: .orange,
                       detail: "Basic voices sound robotic. Premium ones sound like a person and are free: Read & Speak > System voice > Manage Voices. OsmoDive then uses one by itself.") {
                Button("Get a Voice") { NSWorkspace.shared.open(SpokenSettingsLinks.spokenContent) }
            }
        }
    }

    // MARK: cloud voices

    @ViewBuilder private var cloudFields: some View {
        switch settings.voice {
        case .elevenlabs(let id):
            RowDivider()
            field("Voice") {
                if !speaker.cloudVoices.isEmpty {
                    Picker("Voice", selection: Binding(get: { id }, set: { speaker.settings.voice = .elevenlabs(voice: $0) })) {
                        if !speaker.cloudVoices.contains(where: { $0.id == id }) { Text(id.isEmpty ? Interface.say("Choose") : id).tag(id) }
                        ForEach(speaker.cloudVoices) { Text($0.label).tag($0.id) }
                    }
                    .labelsHidden()
                }
                TextField("Voice ID", text: Binding(get: { id }, set: { speaker.settings.voice = .elevenlabs(voice: $0.trimmed) }), prompt: Text("Paste a voice ID"))
                Button("Load") { speaker.loadCloudVoices() }
            }
            listLine
            RowDivider()
            keyField(Interface.say("%@ API key", "ElevenLabs"), prompt: hasKey ? "Saved, also used by Voice" : Interface.say("%@ API key", "ElevenLabs"), host: VoiceProvider.elevenlabs.host)
        case let .server(address, model, name):
            RowDivider()
            field("Address") {
                TextField("Address", text: Binding(get: { address }, set: { speaker.settings.voice = .server(address: $0.trimmed, model: model, voice: name) }), prompt: Text("http://localhost:8880/v1"))
            }
            RowDivider()
            field("Model") {
                TextField("Model", text: Binding(get: { model }, set: { speaker.settings.voice = .server(address: address, model: $0.trimmed, voice: name) }), prompt: Text("kokoro"))
            }
            RowDivider()
            field("Voice") {
                TextField("Voice", text: Binding(get: { name }, set: { speaker.settings.voice = .server(address: address, model: model, voice: $0.trimmed) }), prompt: Text("af_heart"))
                if !speaker.cloudVoices.isEmpty {
                    Menu("Choose") {
                        ForEach(speaker.cloudVoices) { v in Button(v.label) { speaker.settings.voice = .server(address: address, model: model, voice: v.id) } }
                    }
                    .fixedSize()
                }
                Button("Load") { speaker.loadCloudVoices() }
            }
            listLine
            RowDivider()
            keyField("API key", prompt: hasKey ? "Saved. Empty keeps it" : "Optional", host: SpokenWire.keyName(address))
        case .system:
            EmptyView()
        }
    }

    @ViewBuilder private var listLine: some View {
        if let line = speaker.listLine {
            Text(Interface.line(line)).font(.rowDetail).foregroundStyle(.secondary).padding(.leading, 116 + Space.m).padding(.trailing, Space.m).padding(.bottom, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func keyField(_ label: String, prompt: String, host: String?) -> some View {
        field("API key") {
            SecureField(Interface.say(label), text: $key, prompt: Text(Interface.say(prompt)))
            if !key.isEmpty {
                Button("Save") {
                    guard let host else { keyLine = "Type a valid address first."; return }
                    do { try KeyStore.save(key.trimmed, for: host); key = ""; keyLine = "Saved in the keychain."; checkKey() } catch { keyLine = error.localizedDescription }
                }
            } else if let keyLine {
                Text(Interface.line(keyLine)).font(.rowDetail).foregroundStyle(.secondary).fixedSize()
            }
        }
    }

    /// Read from the keychain only when the kind changes or a key is saved. --render-ui pictures never read it.
    private func checkKey() {
        guard !speaker.previewOnly else { hasKey = false; return }
        switch settings.voice {
        case .elevenlabs: hasKey = engine.voiceKeySaved(.elevenlabs)
        case .server(let address, _, _): hasKey = SpokenWire.keyName(address).flatMap { KeyStore.read($0) }.map { !$0.isEmpty } ?? false
        case .system: hasKey = false
        }
    }

    /// A labelled line inside the group, like the Voice connector's fields.
    private func field<Content: View>(_ label: String, @ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: Space.m) {
            Text(Interface.say(label)).font(.rowTitle).fixedSize(horizontal: false, vertical: true).frame(width: 104, alignment: .leading)
            content()
        }
        .padding(.horizontal, Space.m).padding(.vertical, 9)
    }
}
