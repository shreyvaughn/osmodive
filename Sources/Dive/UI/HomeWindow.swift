import AppKit
import DiveCore
import SwiftUI

/// The pages of the OsmoDive window, in sidebar order.
enum Page: String, CaseIterable, Identifiable {
    case home, listening, ai, actions, general
    var id: String { rawValue }
    var title: String {
        switch self {
        case .home: "Home"
        case .listening: "Listening"
        case .ai: "AI Model"
        case .actions: "Actions & Safety"
        case .general: "General"
        }
    }
    var symbol: String {
        switch self {
        case .home: "house.fill"
        case .listening: "waveform"
        case .ai: "sparkles"
        case .actions: "hand.raised.fill"
        case .general: "gearshape.fill"
        }
    }
    var tint: Color {
        switch self {
        case .home: .dive
        case .listening: .red
        case .ai: .purple
        case .actions: .orange
        case .general: .gray
        }
    }
}

/// The OsmoDive window: a sidebar of pages, with setup on Home until everything is ready.
struct HomeWindow<M: DiveModel>: View {
    @ObservedObject var engine: M
    @State private var page: Page
    @State private var permissions: Permissions
    /// Pictures made by --render-ui keep the given permissions and connections.
    private let frozen: Bool
    @StateObject private var form: PickerForm

    /// `form` is only given by --render-ui pictures, to show a filled-in AI Model page.
    init(engine: M, page: Page = .home, permissions: Permissions? = nil, connections: Connections? = nil, form: PickerForm? = nil) {
        self.engine = engine
        _page = State(initialValue: page)
        _permissions = State(initialValue: permissions ?? .now())
        frozen = permissions != nil
        _form = StateObject(wrappedValue: form ?? PickerForm(draft: connections == nil ? .saved : engine.ai, connections: connections))
    }

    /// Steps left before OsmoDive can work.
    private var missing: Int {
        (permissions.trusted ? 0 : 1) + (permissions.hears == nil ? 0 : 1) + (SpeechSetup.supported && !engine.speechInstalled ? 1 : 0)
    }

    var body: some View {
        HStack(spacing: 0) {
            Sidebar(page: $page, missing: missing)
            Divider().ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: Space.xl) {
                    content
                }
                .padding(.horizontal, Space.xxl).padding(.top, 36).padding(.bottom, Space.xxl)
                .frame(maxWidth: 620, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .background(Color(nsColor: .windowBackgroundColor))
        }
        // The title bar is see-through: the sidebar's own top space clears the window buttons.
        .ignoresSafeArea(.container, edges: .top)
        .frame(minWidth: 720, idealWidth: 780, minHeight: 540, idealHeight: 620)
        // First run can switch the AI by itself. Show what is in use.
        .onChange(of: engine.ai) { now in form.draft = now }
        // Reads the macOS switches once a second while the window shows, and stops when it closes.
        .task {
            guard !frozen else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return }
                permissions = .now(lookingAtPictures: engine.pictures, before: permissions)
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch page {
        case .home: HomePage(engine: engine, permissions: permissions, open: { page = $0 })
        case .listening: ListeningPage(engine: engine)
        case .ai: AIPage(engine: engine, form: form)
        case .actions: ActionsPage(engine: engine, permissions: permissions)
        case .general: GeneralPage(trusted: permissions.trusted)
        }
    }
}

/// The page list on the left, with the app's state at the bottom.
private struct Sidebar: View {
    @Binding var page: Page
    let missing: Int
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: Space.s + 2) {
                AppMark(size: 30)
                VStack(alignment: .leading, spacing: 0) {
                    Text("OsmoDive").font(.system(size: 14, weight: .semibold))
                    Text("Voice control for your Mac").font(.system(size: 10.5)).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, Space.s).padding(.top, 38).padding(.bottom, Space.l)
            .accessibilityElement(children: .combine)
            ForEach(Page.allCases) { p in
                Button { page = p } label: {
                    HStack(spacing: Space.s + 2) {
                        IconTile(symbol: p.symbol, tint: p.tint, size: 22)
                        Text(Interface.say(p.title)).font(.system(size: 13, weight: page == p ? .semibold : .regular))
                        Spacer(minLength: 0)
                        if p == .home, missing > 0 {
                            Text("\(missing)").font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                                .frame(minWidth: 18, minHeight: 18).background(Color.orange, in: Capsule())
                                .accessibilityLabel(Interface.say("Setup steps left: %@", "\(missing)"))
                        }
                    }
                    .padding(.horizontal, Space.s).padding(.vertical, 6)
                    .contentShape(Rectangle())
                    .background(page == p ? Color.primary.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(page == p ? [.isButton, .isSelected] : .isButton)
            }
            Spacer()
            HStack(spacing: 6) {
                Circle().fill(missing == 0 ? Color.green : .orange).frame(width: 7, height: 7)
                Text(missing == 0 ? "Ready" : "Setup needed").font(.system(size: 11.5, weight: .medium)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, Space.s).padding(.bottom, Space.l)
            .accessibilityElement(children: .combine)
        }
        .padding(.horizontal, Space.s)
        .frame(width: 208)
        .frame(maxHeight: .infinity)
        .background(.thinMaterial)
    }
}

/// A page title with one short line under it.
private struct PageHeader: View {
    let title: String, line: String
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(Interface.say(title)).font(.pageTitle).accessibilityAddTraits(.isHeader)
            Text(Interface.say(line)).font(.system(size: 13)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Home

private struct HomePage<M: DiveModel>: View {
    @ObservedObject var engine: M
    let permissions: Permissions
    let open: (Page) -> Void
    /// The words to say are in the language the owner speaks, which can be another one than the window's.
    private var tips: [(symbol: String, label: String, say: [String])] {
        [("app.badge", "Open", ["open Notes"]), ("magnifyingglass", "Search", ["search Wikipedia for Saturn"]),
         ("cursorarrow.click.2", "Click", ["click Save"]), ("arrow.up.and.down", "Move", ["scroll down", "next tab"])]
    }

    private var aiName: String {
        let ai = engine.ai
        let name = switch ai.kind { case .claude: "Claude plan"; case .chatgpt: "ChatGPT plan"; case .local: "Local model"; case .api: "API key" }
        let model = ai.model.trimmingCharacters(in: .whitespaces)
        return model.isEmpty ? name : "\(Interface.say(name)), \(model)"
    }
    private var shortcut: TalkShortcut { engine.talkKey.shortcut }
    private var needsSpeech: Bool { SpeechSetup.supported && !engine.speechInstalled }
    private var ready: Bool { permissions.trusted && permissions.hears == nil && !needsSpeech }

    var body: some View {
        UpdateBanner()
        VStack(alignment: .leading, spacing: Space.l) {
            VStack(alignment: .leading, spacing: Space.s) {
                HStack(spacing: Space.s) {
                    Text("Hold")
                    // The cap grows by a quarter without taking more room, so a long name needs more space around it.
                    Keycap(shortcut.shown, wide: true).scaleEffect(1.25).padding(.horizontal, shortcut.shown.count > 7 ? CGFloat(shortcut.shown.count) + 2 : 6)
                    Text("and speak")
                }
                .font(.system(size: 26, weight: .semibold))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Interface.say("Hold %@ and speak", shortcut.shownName))
                Text("Let go to send. Click anything or press a key to stop.").font(.system(size: 13)).foregroundStyle(.secondary)
            }
        }
        UsageNotice()
        if !ready {
            SettingsSection("Finish setup") {
                SettingRow("Accessibility", symbol: "accessibility", tint: .blue,
                           detail: permissions.trusted ? "On" : "Lets OsmoDive click, type and scroll for you.") {
                    if permissions.trusted { Done() } else {
                        Button("Turn On") { openAccessibilitySettings() }.buttonStyle(.borderedProminent).tint(.dive)
                    }
                }
                if let hears = permissions.hears {
                    RowDivider()
                    SettingRow("Microphone", symbol: "mic.fill", tint: .red, detail: hears.note) {
                        Button("Open Settings") { openPrivacy(hears.pane) }
                    }
                }
                if SpeechSetup.supported, !engine.speechInstalled || engine.speechSetup.state == .done {
                    RowDivider()
                    SpeechRow(engine: engine, setup: engine.speechSetup)
                }
            }
        }
        VStack(alignment: .leading, spacing: Space.s) {
            Text("Try saying").font(.sectionTitle).foregroundStyle(.secondary).padding(.leading, Space.xs).accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: Space.s), GridItem(.flexible(), spacing: Space.s)], spacing: Space.s) {
                ForEach(tips, id: \.label) { tip in
                    HStack(spacing: Space.s + 2) {
                        Image(systemName: tip.symbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.dive).frame(width: 20).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(Interface.say(tip.label)).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                            Text(tip.say.map { "“\(Lines.say($0, code: engine.language.code))”" }.joined(separator: ", ")).font(.system(size: 13)).lineLimit(1).minimumScaleFactor(0.85)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, Space.m).padding(.vertical, 10)
                    .background(Color.groupFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.groupStroke))
                    .accessibilityElement(children: .combine)
                }
            }
            HStack(spacing: 6) {
                Image(systemName: "square.stack.3d.up.fill").foregroundStyle(Color.dive).accessibilityHidden(true)
                Text("Keep talking: up to three requests run at once.")
            }
            .font(.rowDetail).foregroundStyle(.secondary).padding(.leading, Space.xs).padding(.top, 2)
        }
        SettingsSection("Status") {
            SettingRow("AI model", symbol: "sparkles", tint: .purple, detail: aiName) {
                Button("Change") { open(.ai) }
            }
            RowDivider()
            ToggleRow(title: "Hands-free", symbol: "mic.fill", tint: .red,
                      detail: engine.speechInstalled ? engine.doubleTapHint : "Needs Parakeet speech first.",
                      isOn: Binding(get: { engine.handsFree }, set: { engine.switchHandsFree($0) }))
                .disabled(!engine.speechInstalled && !engine.handsFree)
            RowDivider()
            SettingRow("Risky steps", symbol: "hand.raised.fill", tint: .orange, detail: engine.asks ? "Asks you first" : "Never asks") {
                Button("Change") { open(.actions) }
            }
        }
    }
}

/// A green tick for a finished step.
private struct Done: View {
    var body: some View {
        Image(systemName: "checkmark.circle.fill").font(.system(size: 17)).foregroundStyle(.green).accessibilityLabel("Done")
    }
}

/// Parakeet speech: offer, progress, failure and done. Apple's speech recognition keeps working meanwhile.
struct SpeechRow<M: DiveModel>: View {
    @ObservedObject var engine: M
    @ObservedObject var setup: SpeechSetup
    var body: some View {
        if !SpeechSetup.supported {
            SettingRow("Apple speech", symbol: "waveform", tint: .gray, detail: SpeechSetup.intel)
        } else {
            switch setup.state {
            case .running(let step):
                SettingRow("Installing Parakeet speech", symbol: "arrow.down", tint: .blue, detail: Interface.say("%@. Keep OsmoDive open; holding %@ still works meanwhile.", SpeechSetup.shown(step), engine.talkKey.shortcut.shown)) {
                    ProgressView().controlSize(.small)
                }
            case .failed(let why):
                SettingRow("Speech setup failed", symbol: "exclamationmark.triangle.fill", tint: .orange, detail: why) {
                    Button("Try Again") { engine.setUpSpeech() }
                }
            case .idle where !engine.speechInstalled:
                SettingRow("Parakeet speech", symbol: "waveform", tint: .blue, detail: "Understands you far better than Apple speech. Runs on this Mac. About 2.5 GB.", badge: "Recommended") {
                    Button("Set Up") { engine.setUpSpeech() }.buttonStyle(.borderedProminent).tint(.dive)
                }
            case .idle, .done:
                SettingRow("Parakeet speech", symbol: "waveform", tint: .green,
                           detail: engine.speechReady || setup.state != .done ? "Runs on this Mac and understands you far better than Apple speech." : "Installed. If it does not start, reopen OsmoDive.") {
                    Done()
                }
            }
        }
    }
}

// MARK: - Listening

/// Speech, hands-free, Instant mode, the Voice connector (Gemini Live, ElevenLabs, OpenAI Realtime), spoken replies and eye tracking.
private struct ListeningPage<M: DiveModel>: View {
    @ObservedObject var engine: M
    /// Words to say, in the language the owner speaks.
    private func said(_ words: String) -> String { Lines.say(words, code: engine.language.code) }
    var body: some View {
        PageHeader(title: "Listening", line: "How OsmoDive hears you.")
        SettingsSection("Language") { LanguageRow(engine: engine) }
        TalkShortcutSection(talk: engine.talkKey)
        SettingsSection("Speech") { SpeechRow(engine: engine, setup: engine.speechSetup) }
        SettingsSection("Hands-free", footer: engine.doubleTapHint) {
            ToggleRow(title: "Hands-free", symbol: "mic.fill", tint: .red,
                      detail: engine.speechInstalled ? Interface.say("Just talk. Say “%@” to end.", said("stop listening")) : "Needs Parakeet speech first.",
                      isOn: Binding(get: { engine.handsFree }, set: { engine.switchHandsFree($0) }))
                .disabled(!engine.speechInstalled && !engine.handsFree)
            RowDivider()
            ToggleRow(title: "Only listen after “OsmoDive”", symbol: "text.bubble.fill", tint: .indigo,
                      detail: Interface.say("Ignores talk that does not start with its name. “%@” always works.", said("stop")), isOn: $engine.nameOnly)
        }
        SettingsSection("While you talk", footer: Interface.say("Works when you hold %@ and in hands-free.", engine.talkKey.shortcut.shown)) {
            ToggleRow(title: "Instant mode", symbol: "bolt.fill", tint: .yellow,
                      detail: "It acts while you still talk. Sending, deleting and paying wait until you finish.",
                      badge: "Beta", isOn: $engine.instant)
        }
        VoiceSettings(engine: engine)
        SpokenRepliesSettings(engine: engine)
        SettingsSection("Eye tracking") {
            SettingRow("Eye tracking", symbol: "eye.fill", tint: .teal, detail: Interface.say("Say “%@” and look at it. Uses the camera while OsmoDive listens. Camera pictures stay on this Mac.", said("open this")), badge: "Experimental") {
                Toggle("Eye tracking", isOn: Binding(get: { engine.eyes }, set: { engine.setEyes($0) })).toggleStyle(.switch).labelsHidden().controlSize(.small)
            }
            if engine.eyes {
                RowDivider()
                ToggleRow(title: "Show where I look", symbol: "scope", tint: .teal, detail: "A soft ring follows your eyes.", isOn: $engine.showEyes)
                RowDivider()
                SettingRow("Calibration", symbol: "target", tint: .teal, detail: "About 40 seconds of dots. Escape ends it.") {
                    Button("Set Up Again") { engine.calibrate() }
                }
            }
        }
    }
}

// MARK: - AI

/// Open slot: the fast API model choice goes in a `SettingsSection` under the picker.
private struct AIPage<M: DiveModel>: View {
    @ObservedObject var engine: M
    let form: PickerForm
    var body: some View {
        PageHeader(title: "AI Model", line: "The AI that plans what to click and type. Names and text on screen go to it.")
        ModelPicker(engine: engine, form: form)
    }
}

// MARK: - Actions

private struct ActionsPage<M: DiveModel>: View {
    @ObservedObject var engine: M
    let permissions: Permissions
    private let newEnough: Bool = { if #available(macOS 14, *) { true } else { false } }()
    var body: some View {
        PageHeader(title: "Actions & Safety", line: "What OsmoDive may do on its own.")
        SettingsSection("Risky steps", footer: "Password fields and dangerous commands are refused either way.") {
            SettingRow("Before risky steps", symbol: "hand.raised.fill", tint: .orange,
                       detail: engine.asks ? "Asks before sending, deleting, paying and similar steps." : "Runs them without asking.") {
                Picker("Before risky steps", selection: $engine.asks) {
                    Text("Ask first").tag(true)
                    Text("Never ask").tag(false)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
        }
        SettingsSection("Screen") {
            ToggleRow(title: "Look at pictures", symbol: "photo.fill", tint: .indigo,
                      detail: newEnough ? "When a request needs it, your AI gets one picture of the window or screen." : "Needs macOS 14 or later.",
                      isOn: Binding(get: { engine.pictures }, set: { engine.setPictures($0) }))
                .disabled(!newEnough && !engine.pictures)
            ToggleRow(title: "Faster answers about the screen", symbol: "text.viewfinder", tint: .indigo,
                      detail: "With a question, the text of the front window goes to your AI at once. Password apps stay out.",
                      isOn: Binding(get: { engine.screenText }, set: { engine.setScreenText($0) }))
        }
        if engine.pictures, !permissions.sees {
            Notice(text: "Allow OsmoDive under Screen & System Audio Recording, then reopen it.", button: "Open Settings") { openPrivacy("Privacy_ScreenCapture") }
        }
        SettingsSection("Requests") {
            SettingRow("Stop any time", symbol: "stop.fill", tint: .red, detail: "Click anything or press any key. Escape also answers No.") {
                Keycap("esc")
            }
            RowDivider()
            ToggleRow(title: "Simultaneous tasks", symbol: "square.stack.3d.up.fill", tint: .dive,
                      detail: "Tasks joined by “also”, “at the same time” or “meanwhile” run at once, up to three.",
                      isOn: $engine.simultaneous)
        }
    }
}

// MARK: - General

private struct LoginToggle: View {
    @State private var on = LoginItem.isOn
    @State private var blocked = LoginItem.blocked
    var body: some View {
        ToggleRow(title: StartAtLogin.title, symbol: "power", tint: .green, detail: blocked ? StartAtLogin.blockedNote : StartAtLogin.note,
                  isOn: Binding(get: { on }, set: { LoginItem.set($0); refresh() }))
            // The owner can change it in System Settings while this page is open.
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
            .onAppear { refresh() }
    }
    private func refresh() { on = LoginItem.isOn; blocked = LoginItem.blocked }
}

private struct GeneralPage: View {
    let trusted: Bool
    @AppStorage(MenuBarOnly.key) private var menuBarOnly = false
    var body: some View {
        PageHeader(title: "General", line: "Startup, menu bar, updates, privacy and permissions.")
        if LoginItem.available { SettingsSection("Startup") { LoginToggle() } }
        SettingsSection("Menu bar") {
            ToggleRow(title: MenuBarOnly.title, symbol: "menubar.rectangle", tint: .dive, detail: MenuBarOnly.note, isOn: $menuBarOnly)
        }
        SettingsSection("Updates") { UpdateToggle() }
        SettingsSection("Privacy") { PrivacyToggle(); UsageToggle() }
        SettingsSection("Permissions") {
            SettingRow("Accessibility", symbol: "accessibility", tint: .blue, detail: trusted ? "On. OsmoDive can click and type." : "Off. OsmoDive cannot click or type yet.") {
                Button("Open Settings") { openAccessibilitySettings() }
            }
        }
        HStack {
            Text(Updater.current.map { Interface.say("OsmoDive version %@", $0) } ?? Interface.say("OsmoDive development build")).font(.rowDetail).foregroundStyle(.secondary)
            Spacer()
            Button("Quit OsmoDive") { NSApp.terminate(nil) }
        }
    }
}

/// The OsmoDive window: content under a see-through title bar, free to resize.
@MainActor func makeHomeWindow<V: View>(_ root: V) -> NSWindow {
    let controller = NSHostingController(rootView: root)
    // SwiftUI sets the smallest size only.
    controller.sizingOptions = [.minSize]
    let window = NSWindow(contentViewController: controller)
    window.title = "OsmoDive"
    window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
    window.titlebarAppearsTransparent = true
    window.titleVisibility = .hidden
    window.isReleasedWhenClosed = false
    window.setContentSize(NSSize(width: 780, height: 620))
    return window
}

@MainActor func openPrivacy(_ pane: String) {
    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
}
