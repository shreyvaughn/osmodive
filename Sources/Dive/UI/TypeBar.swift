import AppKit
import Combine
import DiveCore
import SwiftUI

/// The type bar: a request typed instead of spoken, for when the owner is not at the microphone, such as on a remote screen.
///
/// Its panel takes the keyboard without making OsmoDive the app in front, so the request is about the app behind it.
@MainActor final class TypeBar: NSObject, NSWindowDelegate {
    static let shortcut = TalkShortcut.key(49, [.control, .shift])

    private final class Panel: NSPanel { override var canBecomeKey: Bool { true } }
    final class Draft: ObservableObject { @Published var text = "" }

    private let engine: Engine, draft = Draft(), hot = HotKey()
    /// The overlay's frame while it shows. The bar opens above it.
    private let overlay: () -> NSRect?
    private var bag = Set<AnyCancellable>(), offer: Task<Void, Never>?
    /// Unsent words stay when the bar closes, so a click elsewhere loses nothing. Words of a request never answer a question.
    private var request = "", answer = ""
    /// What the open bar is for: an answer, and one to a yes or no.
    private var answers = false, confirms = false
    private let panel = Panel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)

    init(engine: Engine, overlay: @escaping () -> NSRect?) {
        self.engine = engine; self.overlay = overlay
        super.init()
        let host = NSHostingController(rootView: Live(engine: engine, draft: draft, send: { [weak self] in self?.send() }, stop: { [weak self] in self?.stop() }, close: { [weak self] in self?.close() }))
        host.sizingOptions = .preferredContentSize
        panel.contentViewController = host
        panel.level = .statusBar
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.delegate = self
        hot.onPress = { [weak self] down, _ in if down { self?.toggle() } }
        // If another app has the shortcut, the menu bar item is the way in.
        if hot.set(49, [.control, .shift], Self.shortcut) == nil { engine.typeKey = Self.shortcut.short }
        engine.$asked.removeDuplicates().receive(on: RunLoop.main).sink { [weak self] in if $0 != nil { self?.answer = ""; self?.offerAnswer(); self?.aim() } }.store(in: &bag)
        engine.$question.removeDuplicates().receive(on: RunLoop.main).sink { [weak self] in
            guard let self else { return }
            answer = ""
            if $0 != nil { offerAnswer(); return aim() }
            // It ran out or was answered with a click. A late yes must not go out as a new request.
            if confirms { draft.text = ""; close() }
        }.store(in: &bag)
    }

    /// A typed request that asks something opens the bar for the answer, but not while someone types in another app.
    /// It tries for as long as the question shows, and an open question does not pause other requests for it.
    private func offerAnswer() {
        offer?.cancel()
        offer = Task { [weak self] in
            while let self, !Task.isCancelled, self.engine.byTyping, !self.engine.typing, self.engine.question != nil || self.engine.visible && self.engine.status == self.engine.asked {
                if self.engine.question != nil || !self.engine.running, !self.engine.listening, CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown) > 2 { return await self.open() }
                try? await sleepMS(100)
            }
        }
    }

    func toggle() { if engine.typing { close() } else { Task { await open() } } }

    private func open() async {
        // The same words as when the talk key goes down.
        guard AXIsProcessTrusted() else { return engine.finish("Turn on OsmoDive in System Settings, Privacy & Security, Accessibility") }
        await engine.startTyping()
        guard engine.typing else { return }
        load()
        place()
        panel.makeKeyAndOrderFront(nil)
        engine.barShown()
    }

    private func load() {
        confirms = engine.question != nil
        answers = confirms || engine.asked != nil && !engine.running
        draft.text = answers ? answer : request
    }
    private func keep() { if answers { answer = draft.text } else { request = draft.text } }

    /// A question came while the bar was open. Words typed so far would mean no to a yes or no, so they are set aside.
    /// For an open question they stay: the AI reads them as the next request either way.
    private func aim() {
        guard panel.isVisible, engine.question != nil || draft.text.isEmpty else { return }
        if !answers { keep() }
        load()
    }

    func close() {
        guard engine.typing else { return }
        offer?.cancel()
        if panel.isVisible { keep() }
        confirms = false
        // First, so that losing the keyboard below does not come back here.
        engine.stopTyping()
        panel.orderOut(nil)
    }

    private func send() {
        let text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        draft.text = ""
        // The question ran out a moment ago.
        if confirms, engine.question == nil { return close() }
        close()
        engine.typed(text)
    }

    private func stop() { close(); engine.halt() }

    /// Bottom centre like the overlay, and above it while it shows. Grows upward.
    func place() {
        let area = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
        panel.setFrameOrigin(NSPoint(x: area.midX - panel.frame.width / 2, y: overlay().map { $0.maxY + 8 } ?? area.minY + 28))
    }

    func windowDidResize(_: Notification) { place() }
    func windowDidResignKey(_: Notification) { close() }

    /// The bar, fed by the Engine.
    private struct Live: View {
        @ObservedObject var engine: Engine
        @ObservedObject var draft: Draft
        let send: () -> Void, stop: () -> Void, close: () -> Void
        var body: some View {
            TypeBarView(state: TypeBarState(question: engine.question != nil, running: engine.running, asked: engine.asked != nil), text: $draft.text, send: send, stop: stop, close: close)
        }
    }
}

struct TypeBarView: View {
    let state: TypeBarState
    @Binding var text: String
    var send: () -> Void = {}, stop: () -> Void = {}, close: () -> Void = {}
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: Space.m) {
            ZStack {
                Circle().fill(Color.dive.opacity(0.16))
                Image(systemName: "keyboard").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.dive)
            }
            .frame(width: 30, height: 30).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                TextField("Request", text: $text, prompt: Text(""), axis: .vertical)
                    .textFieldStyle(.plain).font(.system(size: 14)).lineLimit(1...4)
                    .focused($focused).onSubmit(send)
                    // macOS draws a prompt too faint to read on a scaled remote screen.
                    .background(alignment: .leading) { if text.isEmpty { Text(state.placeholder).font(.system(size: 14)).foregroundStyle(.primary.opacity(0.75)).accessibilityHidden(true) } }
                    .accessibilityLabel(state.placeholder)
                Text([state.notice, "Return sends. Escape closes."].compactMap { $0 }.joined(separator: " "))
                    .font(.rowDetail).foregroundStyle(.primary.opacity(0.75))
            }
            if state.stops {
                // Darker than the system red, so the white label reads well at any size.
                Button(action: stop) { Label("Stop", systemImage: "stop.fill") }
                    .buttonStyle(HUDButton(primary: true, tint: Color(red: 0.78, green: 0.09, blue: 0.11)))
                    .accessibilityHint("Ends every running request")
            }
        }
        .padding(.leading, 14).padding(.trailing, state.stops ? 10 : 18).padding(.vertical, 11)
        .frame(width: 520)
        .glassCard(22, legible: true)
        .fixedSize(horizontal: false, vertical: true)
        .onExitCommand(perform: close)
        .onAppear { focused = true }
    }
}
