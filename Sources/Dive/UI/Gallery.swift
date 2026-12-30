import DiveCore
import SwiftUI

/// Every screen and state that --render-ui draws. Values are made up; nothing is read from the owner's setup.
@MainActor enum Gallery {
    static func screens() -> [(String, AnyView)] {
        func model(_ change: (PreviewModel) -> Void = { _ in }) -> PreviewModel { let m = PreviewModel(); change(m); return m }
        let ready = Permissions(trusted: true, sees: true, hears: nil)
        let fresh = Permissions(trusted: false, sees: false, hears: ("The microphone is off for OsmoDive.", "Privacy_Microphone"))
        let found = Connections(claude: .ready, chatgpt: .signedOut, local: nil)
        func window(_ m: PreviewModel, _ page: Page, _ p: Permissions = ready, height: CGFloat = 660, connections: Connections = found) -> AnyView {
            AnyView(HomeWindow(engine: m, page: page, permissions: p, connections: connections).frame(width: 780, height: height))
        }
        let speaking = VoiceMeter()
        speaking.start()
        for (n, rms) in [0.002, 0.004, 0.01, 0.03, 0.012, 0.05, 0.02, 0.006, 0.025, 0.08, 0.015, 0.04, 0.009, 0.06, 0.02, 0.007].enumerated() {
            speaking.record(Float(rms), at: Double(n))
        }
        let silent = VoiceMeter()
        func hud(_ s: HUDState, meter: VoiceMeter? = nil) -> AnyView {
            AnyView(Overlay(state: s, meter: meter ?? silent).padding(.horizontal, 40).padding(.vertical, 32).frame(minWidth: 560).background(backdrop))
        }
        func bar(_ s: TypeBarState, _ text: String = "") -> AnyView {
            AnyView(TypeBarView(state: s, text: .constant(text)).padding(.horizontal, 40).padding(.vertical, 32).background(backdrop))
        }
        let working = HUDState(status: "Opening Notes", running: true)
        func ai(_ choice: ModelChoice, _ c: Connections, height: CGFloat, _ fill: (PickerForm) -> Void) -> AnyView {
            let m = model { $0.ai = choice }, f = PickerForm(draft: choice, connections: c)
            fill(f)
            return AnyView(HomeWindow(engine: m, page: .ai, permissions: ready, connections: c, form: f).frame(width: 780, height: height))
        }
        let codex = ModelList(main: ["gpt-6-luna", "gpt-5.6-luna"], other: ["gpt-reserve", "gpt-5.6-terra"])
        let chatReady = Connections(claude: .ready, chatgpt: .ready, local: nil)
        let router = ModelChoice(.api, address: "https://openrouter.ai/api/v1", model: "anthropic/claude-sonnet-5.5")
        return [
            ("icon-marks", AnyView(Marks())),
            ("window-ai-chatgpt-other-models", ai(ModelChoice(.chatgpt, model: "gpt-5.6-terra"), chatReady, height: 820) { $0.found = codex }),
            ("window-ai-chatgpt-recommended", ai(ModelChoice(.chatgpt, model: "gpt-6-luna"), chatReady, height: 820) { $0.found = codex }),
            ("window-ai-copied-prompt", ai(ModelChoice(.claude), found, height: 660) { $0.copied = true }),
            ("window-ai-key-test-ok", ai(router, found, height: 900) { $0.key = "sk-or-v1-0000000000000000000000"; $0.check = KeyCheck(ok: true, line: "The key works and the model is there.") }),
            ("window-ai-key-test-failed", ai(router, found, height: 900) { $0.key = "sk-or-v1-0000000000000000000000"; $0.check = KeyCheck(ok: false, line: "The server did not accept this key.") }),
            ("window-ai-key-testing", ai(ModelChoice(.api, address: "https://api.openai.com/v1", model: "gpt-6-luna"), found, height: 900) { $0.key = "sk-proj-000000000000000000000"; $0.checking = true }),
            ("window-home-ready", window(model(), .home)),
            ("window-home-first-run", window(model { $0.speechInstalled = false; $0.speechReady = false }, .home, fresh, height: 720)),
            ("window-home-speech-installing", window(model { $0.speechInstalled = false; $0.speechSetup.preview(.running("Step 2 of 3: downloading the speech model")) }, .home)),
            ("window-home-speech-failed", window(model { $0.speechInstalled = false; $0.speechSetup.preview(.failed("The download stopped. Check your internet connection and try again.")) }, .home)),
            ("window-listening", window(model(), .listening, height: 800)),
            ("window-listening-all-on", window(model { $0.handsFree = true; $0.nameOnly = true; $0.eyes = true; $0.showEyes = true; $0.instant = true }, .listening, height: 900)),
            ("window-listening-czech", window(model { $0.language = SpeechLanguage.saved("cs-CZ") }, .listening, height: 760)),
            ("window-listening-no-speech", window(model { $0.speechInstalled = false; $0.speechReady = false }, .listening)),
            ("window-spoken-basic-voices", window(model(), .listening, height: 1500)),
            ("window-spoken-premium-voices", window(model { $0.speaker = Speaker(preview: SpokenReplies(when: .always, voice: .system("com.apple.voice.premium.en-US.Ava")), voices: [
                SystemVoice(id: "personal.1", name: "My Voice", language: "en-US", quality: .premium, personal: true),
                SystemVoice(id: "com.apple.voice.premium.en-US.Ava", name: "Ava", language: "en-US", quality: .premium),
                SystemVoice(id: "com.apple.voice.enhanced.en-US.Evan", name: "Evan", language: "en-US", quality: .enhanced),
                SystemVoice(id: "com.apple.voice.compact.en-US.Samantha", name: "Samantha", language: "en-US", quality: .compact),
            ], personal: .allowed) }, .listening, height: 1500)),
            ("window-spoken-elevenlabs", window(model {
                $0.speaker = Speaker(preview: SpokenReplies(voice: .elevenlabs(voice: "abc123"), speed: .faster), voices: [], problem: "No sound from ElevenLabs within 4 seconds.")
                $0.speaker.setPreview(cloudVoices: [CloudVoice(id: "abc123", name: "My clone", category: "cloned"), CloudVoice(id: "def456", name: "George", category: "premade")], listLine: "2 voices")
            }, .listening, height: 1600)),
            ("window-spoken-kokoro", window(model { $0.speaker = Speaker(preview: SpokenReplies(voice: SpokenSettingsLinks.kokoro), voices: [], privateMode: true) }, .listening, height: 1600)),
            ("window-spoken-server-private", window(model { $0.speaker = Speaker(preview: SpokenReplies(voice: .server(address: "https://openrouter.ai/api/v1", model: "openai/gpt-speech", voice: "alloy")), voices: [], privateMode: true) }, .listening, height: 1600)),
            ("window-spoken-off", window(model { $0.speaker = Speaker(preview: SpokenReplies(when: .off), voices: []) }, .listening, height: 1400)),
            ("window-ai-claude", window(model(), .ai)),
            ("window-ai-claude-key", ai(.claudeKey(), found, height: 1000) { $0.key = "sk-ant-api03-000000000000000000"; $0.check = KeyCheck(ok: true, line: "The key works and the model is there.") }),
            ("window-ai-chatgpt-rejected", window(model { $0.ai = ModelChoice(.chatgpt, model: "gpt-4.1-nano"); $0.aiProblem = ModelRejected(model: "gpt-4.1-nano").localizedDescription }, .ai, height: 860, connections: Connections(claude: .ready, chatgpt: .ready, local: nil))),
            ("window-ai-chatgpt-signed-out", window(model { $0.ai = ModelChoice(.chatgpt) }, .ai, height: 760)),
            ("window-ai-api-key", window(model { $0.ai = ModelChoice(.api, address: "https://openrouter.ai/api/v1", model: "anthropic/claude-sonnet-5.5") }, .ai, height: 840)),
            ("window-ai-local-none", window(model { $0.ai = ModelChoice(.local, address: "http://localhost:11434/v1") }, .ai, height: 840, connections: Connections(claude: .ready, chatgpt: .missing, local: nil))),
            ("window-actions", window(model(), .actions, height: 720)),
            ("window-actions-simultaneous-off", window(model { $0.simultaneous = false }, .actions, height: 720)),
            ("window-actions-never-ask-no-screen", window(model { $0.asks = false; $0.pictures = true }, .actions, Permissions(trusted: true, sees: false, hears: nil))),
            ("window-general", window(model(), .general)),
            ("window-general-no-accessibility", window(model(), .general, Permissions(trusted: false, sees: true, hears: nil))),
            ("window-shortcut-1-default", window(model(), .listening, height: 760)),
            ("window-shortcut-2-recording", window(model { $0.talkKey.preview(.standard, recording: true) }, .listening, height: 760)),
            ("window-shortcut-3-recording-held", window(model { $0.talkKey.preview(.standard, recording: true, held: "⌃⌥") }, .listening, height: 760)),
            ("window-shortcut-4-custom", window(model { $0.talkKey.preview(.key(49, .control)) }, .listening, height: 760)),
            ("window-shortcut-4b-globe", window(model { $0.talkKey.preview(.single(.globe)) }, .listening, height: 760)),
            ("window-shortcut-5-refused", window(model { $0.talkKey.preview(.standard, recording: true, problem: TalkShortcut.key(8, .command).refusal) }, .listening, height: 760)),
            ("window-shortcut-6-taken", window(model { $0.talkKey.preview(.standard, problem: "Another app already uses Control+Space. Your shortcut is still right Option.") }, .listening, height: 760)),
            ("window-shortcut-7-home", window(model { $0.talkKey.preview(.key(49, [.control, .option, .shift])) }, .home)),
            ("overlay-1b-listening-custom", hud(HUDState(status: "Listening", listening: true, talkKey: TalkShortcut.key(49, .control).short), meter: speaking)),
            ("part-update-card", AnyView(UpdateCard(tag: "v0.9.0", working: false) {}.frame(width: 556).padding(Space.xl).background(Color(nsColor: .windowBackgroundColor)))),
            ("overlay-1-listening", hud(HUDState(status: "Listening", listening: true), meter: speaking)),
            ("overlay-2-transcript", hud(HUDState(status: "open Notes and make a new note called groceries", listening: true), meter: speaking)),
            ("overlay-3-working", hud(working)),
            ("overlay-3b-working-type-bar-open", hud(HUDState(status: "Opening Notes", running: true, typing: true))),
            ("overlay-3c-working-typed", hud(HUDState(status: "Opening Notes", running: true, stopKey: TypeBar.shortcut.short))),
            ("bar-1-empty", bar(TypeBarState())),
            ("bar-2-typed", bar(TypeBarState(), "open Notes and make a note called groceries")),
            ("bar-3-long", bar(TypeBarState(), "find the last email from Sam about the garden plan, copy the three dates in it, then make a calendar event for each one called Garden visit, set a reminder one day before every visit, and add the address of the garden to each event so it shows on the map, then open the first one")),
            ("bar-4-running", bar(TypeBarState(running: true))),
            ("bar-5-question", bar(TypeBarState(question: true, running: true))),
            ("bar-6-answer", bar(TypeBarState(asked: true))),
            ("bar-6b-answer-typed", bar(TypeBarState(asked: true), "the one from work")),
            ("overlay-6d-asked", hud(HUDState(status: "Which Sam: Sam Lee or Sam Ortiz?", typing: true))),
            ("window-home-type-shortcut-taken", window(model { $0.typeKey = nil }, .home)),
            ("overlay-4-together", hud(HUDState(status: "search Wikipedia for Saturn", running: true, rows: [.init(id: 1, text: "open Notes: Typing the title"), .init(id: 2, text: "search Wikipedia for Saturn: Reading the page")]))),
            ("overlay-5-question", hud(HUDState(status: "Send this email to Sam now?", question: "Send this email to Sam now?", running: true))),
            ("overlay-6-done", hud(HUDState(status: "Done. The note is called groceries."))),
            ("overlay-6b-long-answer", hud(HUDState(status: "Your next meeting is the design review with Sam and Priya at 3 PM in the Lisbon room, and it runs for one hour. Should I join it now?"))),
            ("overlay-6c-long-done", hud(HUDState(status: "Opened Spotify, searched for your Liked Songs playlist, started it on shuffle and turned the volume up to seventy percent as asked."))),
            ("overlay-7-stopped", hud(HUDState(status: "Stopped"))),
            ("overlay-8-hands-free", hud(HUDState(status: "Hands-free: listening", handsFree: true))),
            ("overlay-9-hands-free-paused", hud(HUDState(status: "Hands-free paused: Zoom is using the microphone", handsFree: true))),
        ]
    }

    /// The app icon at three sizes, and the menu bar glyph in each state, on a strip like the menu bar.
    struct Marks: View {
        var body: some View {
            VStack(alignment: .leading, spacing: Space.xl) {
                HStack(alignment: .bottom, spacing: Space.xl) {
                    ForEach([30, 52, 128] as [CGFloat], id: \.self) { size in
                        VStack(spacing: Space.s) { AppMark(size: size); Text("\(Int(size)) pt").font(.rowDetail).foregroundStyle(.secondary) }
                    }
                    VStack(spacing: Space.s) {
                        ZStack { Circle().fill(Color.dive.opacity(0.16)); MarkGlyph(tint: .dive).frame(width: 16, height: 16) }.frame(width: 30, height: 30)
                        Text("Pill").font(.rowDetail).foregroundStyle(.secondary)
                    }
                }
                HStack(spacing: Space.xl) {
                    ForEach(Array(states.enumerated()), id: \.offset) { _, s in
                        VStack(spacing: Space.s) {
                            Image(nsImage: Mark.menuBar(bars: s.lit, dot: s.dot, label: s.name)).renderingMode(.template).foregroundStyle(.primary)
                                .frame(width: 18, height: 22)
                            Text(s.name).font(.rowDetail).foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.horizontal, Space.l).padding(.vertical, Space.s)
                .background(.bar, in: RoundedRectangle(cornerRadius: 8))
                HStack(spacing: Space.xl) {
                    ForEach(Array(states.enumerated()), id: \.offset) { _, s in
                        Image(nsImage: Mark.menuBar(bars: s.lit, dot: s.dot, label: s.name)).resizable().renderingMode(.template).foregroundStyle(.primary)
                            .frame(width: 72, height: 72)
                    }
                }
            }
            .padding(Space.xl).background(Color(nsColor: .windowBackgroundColor))
        }
        private let states: [(name: String, lit: Bool, dot: Mark.Dot)] = [("Idle", false, .solid), ("Holding key", true, .solid), ("Hands-free", true, .ring), ("Working", false, .three)]
    }

    /// A busy desktop behind the overlay, so glass shows.
    static var backdrop: some View {
        LinearGradient(colors: [Color(red: 0.16, green: 0.32, blue: 0.62), Color(red: 0.78, green: 0.42, blue: 0.36), Color(red: 0.95, green: 0.8, blue: 0.55)], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}
