import AVFoundation
import AppKit
import Combine
import Speech
import DiveCore
import SwiftUI

/// The floating overlay, fed by the Engine.
struct Pill: View {
    @ObservedObject var engine: Engine
    var body: some View {
        Overlay(state: HUDState(engine), meter: engine.voice.meter, reply: engine.reply)
    }
}

extension HUDState {
    @MainActor init(_ engine: Engine) {
        self.init(status: engine.status, question: engine.question, listening: engine.listening, handsFree: engine.handsFree,
                  running: engine.running, rows: engine.rows.map { HUDState.Line(id: $0.id, text: $0.text) }, talkKey: engine.talkKey.shortcut.short, typing: engine.typing, stopKey: engine.byTyping ? engine.typeKey ?? "menu bar" : "esc")
    }
}

/// Shows or hides the Dock icon for "Menu bar only". Test runs never have one.
@MainActor func showDockIcon(windowOpen: Bool) {
    let wanted: NSApplication.ActivationPolicy = !testing && MenuBarOnly.dockIcon(on: MenuBarOnly.isOn(), windowOpen: windowOpen) ? .regular : .accessory
    if NSApp.activationPolicy() != wanted { NSApp.setActivationPolicy(wanted) }
}

@MainActor func openAccessibilitySettings() {
    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    private var engine: Engine!
    private var panel: NSPanel!
    private var bar: TypeBar!
    private var item: NSStatusItem!
    private let modes = [NSMenuItem(title: "Never ask", action: #selector(setMode), keyEquivalent: ""), NSMenuItem(title: "Ask before risky steps", action: #selector(setMode), keyEquivalent: "")]
    private var watch: [Any] = []
    private var bag = Set<AnyCancellable>()
    private let hands = NSMenuItem(title: "Hands-free", action: #selector(toggleHands), keyEquivalent: "")
    private let name = NSMenuItem(title: "Only listen after \"OsmoDive\"", action: #selector(toggleName), keyEquivalent: "")
    private var home: NSWindow!

    func applicationDidFinishLaunching(_: Notification) {
        // Read first: macOS says why it opened the app only during this call.
        let atLogin = LoginItem.launchedAtLogin
        if !testing { LoginItem.applyDefault() }
        engine = Engine()
        Usage.start(engine)
        let host = NSHostingController(rootView: Pill(engine: engine))
        host.sizingOptions = .preferredContentSize
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentViewController = host
        panel.level = .statusBar
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        engine.objectWillChange.receive(on: RunLoop.main).sink { [weak self] in self?.place() }.store(in: &bag)

        bar = TypeBar(engine: engine) { [weak self] in self?.panel.isVisible == true ? self?.panel.frame : nil }
        // The new width can arrive after the change that caused it, and the overlay stays centred.
        NotificationCenter.default.publisher(for: NSWindow.didResizeNotification, object: panel).sink { [weak self] _ in self?.place() }.store(in: &bag)
        home = makeHomeWindow(HomeWindow(engine: engine))
        if !home.setFrameUsingName("OsmoDive") { home.center() }
        home.setFrameAutosaveName("OsmoDive")
        // Menu bar only: the Dock icon leaves with the window. A minimized window is not closed and keeps it.
        NotificationCenter.default.publisher(for: NSWindow.willCloseNotification, object: home)
            .sink { _ in MainActor.assumeIsolated { showDockIcon(windowOpen: false) } }.store(in: &bag)
        let menus = NSMenu(), appItem = NSMenuItem(), appMenu = NSMenu()
        appMenu.addItem(withTitle: "Settings…", action: #selector(showHome), keyEquivalent: ",").target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        appMenu.addItem(withTitle: "Quit OsmoDive", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        menus.addItem(appItem)
        // Without this menu, paste does not work in the key and address fields.
        let editItem = NSMenuItem(), edit = NSMenu(title: "Edit")
        for (name, action, key) in [("Cut", #selector(NSText.cut(_:)), "x"), ("Copy", #selector(NSText.copy(_:)), "c"), ("Paste", #selector(NSText.paste(_:)), "v"), ("Select All", #selector(NSText.selectAll(_:)), "a")] {
            edit.addItem(withTitle: name, action: action, keyEquivalent: key)
        }
        editItem.submenu = edit
        menus.addItem(editItem)
        NSApp.mainMenu = menus

        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        refreshIcon()
        let menu = NSMenu()
        let hold = Self.header("", symbol: "option"); menu.addItem(hold)
        engine.talkKey.$shortcut.sink { [weak self] s in
            hold.title = "Hold \(s.name) and speak"
            hold.image = NSImage(systemSymbolName: s == .standard ? "option" : "keyboard", accessibilityDescription: nil)
            // The window and the overlay name the shortcut too.
            DispatchQueue.main.async { self?.engine.objectWillChange.send() }
        }.store(in: &bag)
        menu.addItem(Self.header("Any click or key press stops it", symbol: "stop.circle"))
        menu.addItem(.separator())
        // Shown beside the item only. The shortcut itself is the TypeBar's.
        let type = NSMenuItem(title: "Type a Request…", action: #selector(typeRequest), keyEquivalent: engine.typeKey == nil ? "" : " ")
        type.keyEquivalentModifierMask = [.control, .shift]
        type.target = self; type.image = NSImage(systemSymbolName: "keyboard", accessibilityDescription: nil); menu.addItem(type)
        hands.target = self; hands.image = NSImage(systemSymbolName: "mic", accessibilityDescription: nil); menu.addItem(hands)
        name.target = self; name.image = NSImage(systemSymbolName: "text.bubble", accessibilityDescription: nil); menu.addItem(name)
        engine.$nameOnly.sink { [name] on in name.state = on ? .on : .off }.store(in: &bag)
        engine.$handsFree.sink { [weak self] on in
            self?.hands.state = on ? .on : .off
            DispatchQueue.main.async { self?.refreshIcon() }
        }.store(in: &bag)
        menu.addItem(.separator())
        if #available(macOS 14, *) { menu.addItem(.sectionHeader(title: "Risky steps")) }
        for (n, m) in modes.enumerated() { m.target = self; m.tag = n; menu.addItem(m) }
        engine.$asks.sink { [modes] on in modes[0].state = on ? .off : .on; modes[1].state = on ? .on : .off }.store(in: &bag)
        menu.addItem(.separator())
        let show = NSMenuItem(title: "Show OsmoDive", action: #selector(showHome), keyEquivalent: ",")
        show.target = self; show.image = NSImage(systemSymbolName: "macwindow", accessibilityDescription: nil); menu.addItem(show)
        let access = NSMenuItem(title: "Accessibility Settings…", action: #selector(settings), keyEquivalent: "")
        access.target = self; access.image = NSImage(systemSymbolName: "accessibility", accessibilityDescription: nil); menu.addItem(access)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit OsmoDive", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu
        if !testing { Updater.shared.attach(menu); Updater.shared.start() }

        StalePermissions.clear(pictures: engine.pictures)
        // Shows Apple's own prompt. Only the owner can turn the switch on.
        let trusted = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        monitor()
        engine.talkKey.start { [weak self] in self?.talk($0) }
        if !trusted { waitForTrust() }
        if !testing, MenuBarOnly.windowAtStart(on: MenuBarOnly.isOn(), trusted: trusted, atLogin: atLogin) { showHome() }
        if CommandLine.arguments.contains(where: { $0.hasPrefix("--inspect") }) { Task { await Inspect.run() } }
        if CommandLine.arguments.contains(where: { $0.hasPrefix("--bench") }) { Task { await Bench.run(engine) } }
    }

    private func waitForTrust() {
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] timer in
            guard AXIsProcessTrusted() else { return }
            timer.invalidate()
            MainActor.assumeIsolated { self?.monitor() }
        }
    }

    private func monitor() {
        watch.forEach(NSEvent.removeMonitor)
        let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        let handler: (NSEvent) -> Void = { [weak self] e in MainActor.assumeIsolated { self?.saw(e) } }
        watch = [NSEvent.addGlobalMonitorForEvents(matching: mask, handler: handler) as Any,
                 NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { e in handler(e); return e } as Any]
    }

    private func saw(_ e: NSEvent) {
        if Input.isOurs(e) { return }
        if engine.talkKey.saw(e) { return }
        // The owner touched the Mac: they are in charge.
        if testing {
            // Which kind of event and which program sent it. Never which key.
            let from = e.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) ?? -1
            engine.touchedBy.append("type \(e.type.rawValue) from \(from == 0 ? "hardware" : NSRunningApplication(processIdentifier: pid_t(from))?.bundleIdentifier ?? "pid \(from)"), front \(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "none")")
        }
        // Keys typed by another program, such as dictation, are not the owner taking over.
        if e.cgEvent.map({ $0.getIntegerValueField(.eventSourceUnixProcessID) != 0 }) == true { return }
        if engine.eyes, e.type == .leftMouseDown, let place = e.cgEvent?.location { engine.gaze.clicked(place) }
        engine.touched(escape: e.type == .keyDown && e.keyCode == 53)
    }

    private func talk(_ a: TalkPress.Action) {
        switch a {
        case .start: engine.keyDown()
        case .stop: engine.keyUp()
        case .toggleHandsFree: toggleHands()
        case .none: break
        }
    }

    /// A line in the menu that explains and does nothing.
    private static func header(_ title: String, symbol: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        item.isEnabled = false
        return item
    }

    /// The menu bar mark, the app icon's bars and dot: bars light up while you hold the key, the dot opens to a ring
    /// in hands-free, and three dots show while it works.
    private func refreshIcon() {
        let (lit, dot, label): (Bool, Mark.Dot, String) = engine.listening ? (true, .solid, "OsmoDive, listening") : engine.running ? (false, .three, "OsmoDive, working")
            : engine.handsFree ? (true, .ring, "OsmoDive, hands-free") : (false, .solid, "OsmoDive")
        guard item.button?.image?.accessibilityDescription != label else { return }
        item.button?.image = Mark.menuBar(bars: lit, dot: dot, label: label)
    }

    private var asked: String?

    private func place() {
        refreshIcon()
        // VoiceOver reads a new question out loud, since the overlay never takes focus.
        if let q = engine.question, q != asked {
            NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [.announcement: "OsmoDive asks: \(q)", .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
        asked = engine.question
        panel.ignoresMouseEvents = engine.question == nil
        // Last, so the type bar sees where the overlay is now.
        defer { bar.place() }
        guard engine.visible else { return panel.orderOut(nil) }
        panel.layoutIfNeeded()
        let area = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
        panel.setFrameOrigin(NSPoint(x: area.midX - panel.frame.width / 2, y: area.minY + 28))
        panel.orderFrontRegardless()
    }

    @objc private func toggleHands() {
        // A connected voice model takes the double tap. Hands-free in the window stays OsmoDive's own speech.
        if VoiceChoice.saved.provider != .local, !engine.handsFree { return VoiceLink.shared.toggle(engine) }
        engine.setHandsFree(!engine.handsFree)
    }
    @objc private func typeRequest() { bar.toggle() }
    @objc private func toggleName() { engine.nameOnly.toggle() }
    @objc private func setMode(_ m: NSMenuItem) { engine.asks = m.tag == 1 }
    @objc private func settings() { openAccessibilitySettings() }
    @objc private func showHome() { showDockIcon(windowOpen: true); bringForward(); home.makeKeyAndOrderFront(nil) }
    /// The Dock icon, Spotlight or Launchpad, while Dive is already open.
    func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows _: Bool) -> Bool { showHome(); return false }
    func applicationWillTerminate(_: Notification) { VoiceLink.shared.stop(nil); engine.shutdown(); Usage.finish() }
}

/// Reads Brave's control list and clicks nothing. Saves roles and timings, and
/// names only for text fields, so tab and page titles stay out of the file.
/// --inspect-find also saves the names that hold the words asked for, cut to 40 characters, in a file only this user can read.
@MainActor enum Inspect {
    static func run() async {
        let target = CommandLine.arguments.contains("--inspect-spotify") ? "com.spotify.client" : "com.brave.Browser"
        var out: [String: Any] = ["trusted": AXIsProcessTrusted()]
        // --inspect-find=words: is a named control in the list the AI gets? Never switches flags or apps, never clicks.
        if let words = CommandLine.arguments.first(where: { $0.hasPrefix("--inspect-find=") })?.dropFirst(15) {
            // Short words match almost every name, and the file would hold most of the window.
            guard words.trimmingCharacters(in: .whitespaces).count >= 3 else {
                FileHandle.standardError.write(Data("--inspect-find needs at least 3 characters.\n".utf8))
                return NSApp.terminate(nil)
            }
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: target).first {
                out["find"] = await Screen().find(String(words), Front(pid: app.processIdentifier, name: "App", bundle: target))
            } else { out["app"] = "not running" }
            let file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Dive/inspect-find.json")
            do {
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                let data = try JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys])
                // Made private before any name is in it.
                if !FileManager.default.fileExists(atPath: file.path) { FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) }
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
                try data.write(to: file)
                print("Wrote \(file.path)")
            } catch {
                FileHandle.standardError.write(Data("Could not write \(file.path): \(error.localizedDescription)\n".utf8))
            }
            return NSApp.terminate(nil)
        }
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: target).first {
            let screen = Screen(), front = Front(pid: app.processIdentifier, name: "App", bundle: target)
            let back = NSWorkspace.shared.frontmostApplication
            let pid = app.processIdentifier
            func shape(_ name: String) async {
                guard let shot = await screen.scan(front) else { out[name] = "no window"; return }
                out[name] = ["items": shot.items.count, "ms": Int(shot.ms), "fields": shot.targets.filter(\.isField).map { "\($0.role): \($0.label)" }]
            }
            _ = await screen.probe(pid, flag: "AXEnhancedUserInterface", on: false)
            if let url = app.bundleURL { _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: .init()) }
            try? await sleepMS(2000)
            out["0_before"] = await screen.probe(pid, flag: nil); await shape("0_scan")
            out["1_enhanced"] = await screen.probe(pid, flag: "AXEnhancedUserInterface")
            if target == "com.spotify.client" { out["1_manual"] = await screen.probe(pid, flag: "AXManualAccessibility") }
            for n in 1...6 { try? await sleepMS(400); await shape("2_after_\(n * 400)ms") }
            out["3_later"] = await screen.probe(pid, flag: nil)
            for (name, ms) in [("app_300ms", 300), ("again_300ms", 300), ("long_5s", 5000)] {
                guard let shot = await screen.scan(front, budget: .milliseconds(ms)) else { out[name] = "no window"; continue }
                var roles: [String: Int] = [:]
                shot.targets.forEach { roles[$0.role, default: 0] += 1 }
                out[name] = ["ms": Int(shot.ms), "complete": shot.complete, "items": shot.items.count, "roles": roles,
                             "fields": shot.targets.enumerated().filter { $0.element.isField }.map { "\($0.offset + 1) \($0.element.role): \($0.element.label)" }]
            }
            if let url = back?.bundleURL { _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: .init()) }
        } else { out["app"] = "not running" }
        let file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Dive/inspect.json")
        try? JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys]).write(to: file)
        NSApp.terminate(nil)
    }
}

/// A fixed check on Calculator. It takes no outside input, so no other
/// program can use it to drive the Mac.
@MainActor enum Bench {
    /// Seconds since a real key, click or mouse move. Dive's own events do not count.
    private static func idle() -> Double {
        [CGEventType.keyDown, .leftMouseDown, .mouseMoved].map { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) }.min() ?? 0
    }

    static func run(_ engine: Engine) async {
        // Drawing the window needs no Accessibility, so it does not wait for it.
        if !CommandLine.arguments.contains(where: { ["--bench-window", "--bench-voice"].contains($0) }) { for _ in 0..<600 where !AXIsProcessTrusted() { try? await sleepMS(500) } }
        if CommandLine.arguments.contains("--bench-window") {
            // Draws the window to a file without showing it.
            let v = NSHostingView(rootView: HomeWindow(engine: engine, page: .ai))
            v.frame.size = NSSize(width: 780, height: 620); v.layoutSubtreeIfNeeded()
            // Give the AI check a moment, so the picture shows what it found.
            try? await sleepMS(3000); v.layoutSubtreeIfNeeded()
            if let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) { v.cacheDisplay(in: v.bounds, to: r); try? r.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "/tmp/osmodive-window.png")) }
            return save([["mode": "window"]])
        }
        if CommandLine.arguments.contains("--bench-ears") { return save(await ears(engine)) }
        if CommandLine.arguments.contains("--bench-voice") { return save(await voice(engine.speaker)) }
        try? await sleepMS(5000)
        // Wait for a quiet moment, so the test does not fight the owner.
        for _ in 0..<1000 where idle() < 20 { try? await sleepMS(500) }
        guard idle() >= 20 else { NSApp.terminate(nil); return }
        var rows: [[String: Any]] = []
        if CommandLine.arguments.contains("--bench-hands") { rows = await hands(engine); return save(rows) }
        if CommandLine.arguments.contains("--bench-hold") { rows = await hold(engine); return save(rows) }
        if CommandLine.arguments.contains("--bench-live") { rows = await live(engine); return save(rows) }
        if CommandLine.arguments.contains("--bench-outline") {
            engine.fence = ["com.apple.findmy"]; engine.asks = false
            let screen = Screen()
            engine.handle("open Find My", from: .now)
            for _ in 0..<400 where engine.running { try? await sleepMS(25) }
            guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.findmy").first?.processIdentifier else { return save(rows) }
            let find = Front(pid: pid, name: "Find My", bundle: "com.apple.findmy")
            for _ in 0..<12 {
                rows.append(["mode": "front \(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "none")", "words": await screen.words(pid).count, "controls": await screen.scan(find)?.items.count ?? -1, "touches": engine.touches, "idle": Int(idle())])
                try? await sleepMS(400)
            }
            rows.append(["mode": "first", "tree": await screen.outline(pid)])
            if Front.current()?.pid == pid {
                engine.handle("click Devices", from: .now)
                for _ in 0..<800 where engine.running { try? await sleepMS(25) }
                try? await sleepMS(2500)
                rows.append(["mode": "devices", "lane": engine.lastTiming["lane"] ?? "", "words": await screen.words(pid).count, "tree": await screen.outline(pid)])
            }
            return save(rows)
        }
        if CommandLine.arguments.contains("--bench-scroll") {
            // Notification Center first: only its structure is saved, and nothing in it goes to the AI.
            let nc = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.notificationcenterui").first?.processIdentifier ?? 0, screen = Screen()
            let nf = Front(pid: nc, name: "Notification Center", bundle: "com.apple.notificationcenterui")
            for round in 1...2 {
                let before = await screen.parts(nc)
                engine.handle("open my notifications", from: .now)
                for _ in 0..<300 where engine.running { try? await sleepMS(25) }
                var roles: [String: Int] = [:]
                await screen.scan(nf)?.targets.forEach { roles[$0.role, default: 0] += 1 }
                rows.append(["mode": "notifications \(round)", "parts_before": before, "parts": await screen.parts(nc), "status": engine.status, "ms": engine.lastTiming["total_ms"] ?? -1, "lines": await screen.words(nc).count, "roles": roles])
            }
            _ = await screen.pressClock(); try? await sleepMS(900)
            rows.append(["mode": "closed again", "parts": await screen.parts(nc)])
            if CommandLine.arguments.contains("--notes-only") { return save(rows) }
            for text in ["open the Wikipedia article about Saturn", "scroll to the bottom", "scroll to the top", "keep scrolling", "scroll through this article until you find out who discovered Titan, and tell me"] {
                guard await calm() else { rows.append(["mode": "gave up, Mac in use"]); break }
                let base = engine.touches, from = ContinuousClock.now
                var places: [Int?] = []
                func place() async { if let f = Front.current() { places.append(await screen.layout(f.pid)) } }
                await place()
                engine.handle(text, from: .now)
                if text == "keep scrolling" { for _ in 0..<4 { try? await sleepMS(1000); await place() }; engine.touched(escape: true) }
                for _ in 0..<2400 where engine.running { try? await sleepMS(25) }
                await place()
                rows.append(["mode": text, "status": engine.status, "plan": engine.planned, "rounds": engine.lastTiming["rounds"] ?? 0, "steps": engine.lastTiming["steps"] ?? 0, "failed": engine.lastTiming["failed"] ?? false,
                             "seconds": from.duration(to: .now).ms / 1000, "different_places": "\(Set(places).count) of \(places.count)", "page": await engine.testPageTitle(), "owner_touched": engine.touches - base])
                try? await sleepMS(800)
            }
            return save(rows)
        }
        if CommandLine.arguments.contains("--bench-find") { rows = await find(engine); return save(rows) }
        if CommandLine.arguments.contains("--bench-together") { rows = await together(engine); return save(rows) }
        if CommandLine.arguments.contains("--bench-places") { rows = await places(engine); return save(rows) }
        if CommandLine.arguments.contains("--bench-keys") { rows = await tabKeys(engine); return save(rows) }
        if CommandLine.arguments.contains("--bench-modes") { rows = await modes(engine); return save(rows) }
        let web = CommandLine.arguments.contains("--bench-web"), music = CommandLine.arguments.contains("--bench-spotify")
        let script = music ? ["search Coldplay on Spotify", "open Spotify and search for Daft Punk", "open Calculator", "open Spotify, search for Radiohead and open the artist page", "open Calculator", "open Spotify and show me my Liked Songs", "in Spotify type Coldplay in the search box"]
                   : web ? ["open Brave Browser", "search Wikipedia for Saturn", "scroll down", "look for the planet Jupiter over on Wikipedia", "open Brave Browser", "open the talk page for this article"]
                   : ["open Calculator", "click 7", "click 8", "click 9", "scroll down", "press escape",
                      "clear it then work out 12 times 3", "clear it then work out 45 plus 6", "clear it then work out 100 divided by 4"]
        for phrase in script {
            let spoken = engine.speaker.began.count
            engine.handle(phrase, from: .now)
            // No one answers in a bench. A question left open would hold up every phrase after it, so it gets a no after 2 seconds.
            var open = 0, declined: String?
            for _ in 0..<600 where engine.running {
                open = engine.question == nil ? 0 : open + 1
                if open >= 80 { declined = engine.question; open = 0; engine.reply(false) }
                try? await sleepMS(25)
            }
            if let q = engine.question { declined = q; engine.reply(false); for _ in 0..<200 where engine.running { try? await sleepMS(25) } }
            var row = engine.lastTiming
            row["spoken"] = Array(engine.speaker.began.dropFirst(spoken))
            row["declined"] = declined
            row["title"] = web ? await engine.testPageTitle() : nil
            row["front"] = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "none"
            row["owner_idle_s"] = Int(idle())
            row["unread"] = engine.unread
            row["microphone_allowed"] = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
            row["plan"] = engine.planned
            // What got the click. A click on a row goes to the link or button in it that opens the thing.
            row["clicked"] = engine.clicked
            row["phrase"] = phrase; row["status"] = engine.status
            // "Done" is only what the engine says. These two requests are judged by the page that is there at the end.
            // The page may still be loading, so it gets 5 seconds, which total_ms does not count.
            if music, let name = phrase.contains("artist page") ? "Radiohead" : phrase.contains("Liked Songs") ? "Liked Songs" : nil {
                let done = ContinuousClock.now
                var there = false
                while !there, done.duration(to: .now) < .seconds(5) {
                    if let front = Front.current(), front.bundle == "com.spotify.client", let shot = await Screen().scan(front) { there = Proof.opened(name, in: shot.targets) }
                    if !there { try? await sleepMS(100) }
                }
                row["reached"] = there
                row["reached_ms_after_done"] = there ? Int(done.duration(to: .now).ms) : nil
                if !there { row["failed"] = true; row["why"] = "the \(name) page did not open" }
            }
            try? await sleepMS(250)
            row["display"] = await engine.calculatorDisplay()
            if music, let front = Front.current(), front.bundle == "com.spotify.client", let shot = await Screen().scan(front) {
                var roles: [String: Int] = [:]
                shot.targets.forEach { roles[$0.role, default: 0] += 1 }
                row["roles"] = roles; row["items"] = shot.items.count; row["complete"] = shot.complete
                row["hits"] = shot.targets.enumerated().filter { $0.element.label.range(of: "coldplay|daft punk|radiohead|liked songs", options: [.regularExpression, .caseInsensitive]) != nil }.prefix(12).map { "\($0.offset + 1) \($0.element.role) \($0.element.label.prefix(60))" }
                row["window"] = await Screen().title(front.pid)
            }
            rows.append(row)
            try? await sleepMS(700)
        }
        save(rows)
    }

    private static let giveUp = ContinuousClock.now + .seconds(560)
    /// Waits until the owner has left the Mac alone for 20 seconds.
    private static func calm() async -> Bool {
        while idle() < 20 { if ContinuousClock.now > giveUp { return false }; try? await sleepMS(250) }
        return true
    }

    private static func speak(_ text: String, to file: URL?) async {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        p.arguments = (file.map { ["-o", $0.path, "--data-format=LEF32@16000"] } ?? []) + [text]
        await withCheckedContinuation { done in p.terminationHandler = { _ in done.resume() }; do { try p.run() } catch { p.terminationHandler = nil; done.resume() } }
    }

    /// Plays spoken replies out loud and times them. It needs no screen and no microphone, and saves no setting.
    /// A test server at localhost gives three addresses: /v1 plays, /slow/v1 is silent for 8 seconds and /cut/v1 ends in the middle.
    private static func voice(_ speaker: Speaker) async -> [[String: Any]] {
        var rows: [[String: Any]] = []
        func run(_ name: String, _ voice: SpokenVoice, _ body: () async -> Void) async {
            speaker.settings = SpokenReplies(when: .always, voice: voice)
            let from = ContinuousClock.now, before = speaker.began.count
            var first: Int?, end = 0
            let watch = Task { @MainActor in
                while !Task.isCancelled { if first == nil, speaker.isAudible { first = Int(from.duration(to: .now).ms) }; try? await sleepMS(5) }
            }
            await body()
            for _ in 0..<2400 where speaker.isSpeaking { try? await sleepMS(5) }
            end = Int(from.duration(to: .now).ms); watch.cancel()
            rows.append(["mode": name, "first_sound_ms": first ?? -1, "end_ms": end, "began": Array(speaker.began.dropFirst(before)), "problem": speaker.problem ?? "", "still_speaking": speaker.isSpeaking])
            try? await sleepMS(400)
        }
        let auto = SpokenVoice.system(nil), answer = "Done. The calculator shows eighty four."
        func server(_ path: String) -> SpokenVoice { .server(address: "http://127.0.0.1:8765\(path)/v1", model: "kokoro", voice: "af_heart") }
        await run("Mac voice, one answer", auto) { speaker.say(answer, language: "en-US") }
        await run("two answers, one after the other", auto) { speaker.say(answer, language: "en-US"); speaker.say("Spotify is open.", language: "en-US") }
        await run("progress, then the answer replaces it", auto) { speaker.sayProgress("Still working on it.", language: "en-US"); try? await sleepMS(300); speaker.say(answer, language: "en-US") }
        await run("stop after half a second", auto) { speaker.say(answer, language: "en-US"); try? await sleepMS(500); speaker.stop() }
        await run("server voice", server("")) { speaker.say(answer, language: "en-US") }
        await run("server voice, stop after a second", server("")) { speaker.say(answer, language: "en-US"); try? await sleepMS(1000); speaker.stop() }
        await run("server cut in the middle", server("/cut")) { speaker.say(answer, language: "en-US") }
        await run("server silent, Mac voice instead", server("/slow")) { speaker.say(answer, language: "en-US") }
        await run("server gone, Mac voice instead", .server(address: "http://127.0.0.1:8766/v1", model: "kokoro", voice: "af_heart")) { speaker.say(answer, language: "en-US") }
        return rows
    }

    /// Opens the real microphone while this Mac speaks, to see if it hears itself.
    private static func ears(_ engine: Engine) async -> [[String: Any]] {
        var rows: [[String: Any]] = []
        for _ in 0..<200 where !engine.speechReady { try? await sleepMS(100) }
        for echo in [false, true] {
            let mic = OpenMic(engine.parakeet)
            var missed = 0, heard = false, count = 0, problem = ""
            mic.onWords = { t, _ in count += 1; if t.lowercased().contains("elephant") { heard = true } }
            mic.onMissed = { missed += 1 }
            do { try await mic.start(cancelEcho: echo) } catch { problem = error.localizedDescription }
            try? await sleepMS(2000)
            await speak("The purple elephant is dancing.", to: nil)
            try? await sleepMS(1800)
            rows.append(["mode": "real microphone, echo cancelling \(echo)", "format": mic.format, "echo_on": mic.echoCancelled, "blocks": mic.blocks, "peak": Double(mic.peak), "floor": Double(mic.floor), "begun": mic.begun, "reads": mic.reads, "missed": missed,
                         "heard_this_mac_speak": heard, "phrases": count, "problem": problem, "owner_idle_s": Int(idle())])
            mic.stop(); try? await sleepMS(800)
        }
        return rows
    }

    /// Fixed spoken phrases go through the same path as the microphone. Then the real microphone is
    /// opened while this Mac speaks, to see if it hears itself. Only yes or no and counts are saved.
    private static func hands(_ engine: Engine) async -> [[String: Any]] {
        var rows: [[String: Any]] = []
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("dive-say.wav")
        engine.fence = ["com.apple.calculator"]
        var left = false, first = true, base = 0
        func play(_ text: String, gap: Double) async {
            // The owner is back, or another app is in front: do nothing more.
            if !first, engine.touches > base || Front.current()?.bundle != "com.apple.calculator" { left = true }
            first = false
            if left { return }
            await speak(text, to: file)
            guard let audio = try? AVAudioFile(forReading: file) else { return }
            var quiet = gap
            while true {
                guard let b = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: 512) else { return }
                if audio.framePosition < audio.length { try? audio.read(into: b, frameCount: 512) } else {
                    if quiet <= 0 { break }
                    quiet -= 0.032; b.frameLength = 512
                    for i in 0..<512 { b.floatChannelData![0][i] = Float.random(in: -0.0005...0.0005) }
                }
                if let block = SpeechBlock(b, time: ProcessInfo.processInfo.systemUptime) { engine.mic.feed(block) }
                try? await sleepMS(30)
            }
        }
        func wait() async { for _ in 0..<800 where engine.running { try? await sleepMS(25) } }
        func row(_ name: String) async {
            rows.append(["mode": left ? "SKIPPED, owner back: \(name)" : name, "status": engine.status, "display": await engine.calculatorDisplay(), "steps": engine.lastTiming["steps"] ?? -1,
                         "first_action_ms": engine.lastTiming["first_action_ms"] ?? -1, "total_ms": engine.lastTiming["total_ms"] ?? -1,
                         "pause_ms": engine.lastTiming["speech_ms"] ?? -1, "reads": engine.mic.reads, "plan": engine.planned, "touches": engine.touches, "hands_free": engine.handsFree, "stopped": engine.lastTiming["stopped_by_owner"] ?? false, "early_plan_used": engine.lastTiming["early_plan_used"] ?? false, "live_open_ms": engine.lastTiming["live_open_ms"] ?? 0, "owner_idle_s": Int(idle())])
        }
        engine.setHandsFree(true, microphone: false)
        for _ in 0..<250 where engine.status.hasPrefix("Starting") { try? await sleepMS(100) }
        func part(_ name: String, _ body: () async -> Void) async {
            for attempt in 1...4 {
                guard await calm() else { rows.append(["mode": "gave up, Mac in use: \(name)"]); return }
                left = false; first = true; base = engine.touches
                await play(engine.nameOnly ? "Osmo Dive, open Calculator." : "Open Calculator.", gap: 1.6); await wait(); try? await sleepMS(600)
                await body(); await wait(); try? await sleepMS(400)
                if !left, engine.touches == base { return await row(name) }
                if attempt == 4 { await row("interrupted: \(name)") }
                engine.stop()
            }
        }
        await part("pause in the middle, expect 36") { await play("Clear it and [[slnc 600]] work out twelve times three.", gap: 1.6) }
        await part("second spoken during first, expect 14") {
            await play("Clear it and work out six times seven.", gap: 1)
            await play("Then clear it and work out nine plus five.", gap: 1.6); await wait(); try? await sleepMS(300)
        }
        await part("chatter, expect no steps") { await play("Yeah, I told him the meeting moved to Thursday and he was fine with it.", gap: 2) }
        await part("stop during work") {
            await play("Clear it and work out one plus two plus three plus four plus five plus six plus seven plus eight plus nine plus one plus two plus three plus four plus five plus six plus seven plus eight plus nine.", gap: 1.0)
            await play("Stop.", gap: 1.2)
        }
        engine.nameOnly = true
        await part("name only: no name, expect no steps") { await play("Clear it and work out two times two.", gap: 2) }
        await part("name only: with name, expect 27") { await play("Osmo Dive, clear it and work out three times nine.", gap: 1.6) }
        await part("name only: name, then the request, expect 33") { await play("Osmo Dive.", gap: 1.5); await play("Clear it and work out three times eleven.", gap: 1.6) }
        await part("name only: stop needs no name") {
            await play("Osmo Dive, clear it and work out one plus two plus three plus four plus five plus six plus seven plus eight plus nine plus one plus two plus three plus four plus five plus six plus seven.", gap: 1.0)
            await play("Stop.", gap: 1.2)
        }
        engine.nameOnly = false
        await part("stop listening") { await play("Stop listening.", gap: 2) }
        try? await sleepMS(500)
        rows += await ears(engine)
        try? FileManager.default.removeItem(at: file)
        return rows
    }

    /// Long spoken requests through the microphone path. Times are counted from the first word.
    private static func live(_ engine: Engine) async -> [[String: Any]] {
        var rows: [[String: Any]] = []
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("dive-live.wav")
        engine.fence = ["com.apple.calculator", "com.spotify.client"]; engine.asks = false
        engine.setHandsFree(true, microphone: false)
        for _ in 0..<250 where engine.status.hasPrefix("Starting") { try? await sleepMS(100) }
        for text in ["Open Spotify and search for Russian songs.", "Open Calculator and work out twelve times seven.", "Open Spotify and show me my liked songs.", "Clear it and work out ninety plus six.", "Open Spotify and play a Russian song."] {
          for attempt in 1...4 {
            guard await calm() else { return rows + [["mode": "gave up, Mac in use"]] }
            let touched = engine.touches
            // This one may press Play, as the owner asked. It is paused again below.
            engine.playing = text.contains("play a")
            if text.hasPrefix("Clear") { engine.handle("open Calculator", from: .now); for _ in 0..<200 where engine.running { try? await sleepMS(25) }; try? await sleepMS(500) }
            await speak(text, to: file)
            guard let audio = try? AVAudioFile(forReading: file) else { return rows }
            let length = Int(Double(audio.length) / audio.processingFormat.sampleRate * 1000), reads = engine.mic.reads.count
            engine.fronts = []
            let start = ContinuousClock.now, before = engine.released
            var n = 0
            // Real time, however late each sleep ends.
            while n < 400, n * 512 < Int(audio.length) + 16000 * 2, let b = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: 512) {
                if audio.framePosition < audio.length { try? audio.read(into: b, frameCount: 512) } else {
                    b.frameLength = 512
                    for i in 0..<512 { b.floatChannelData![0][i] = Float.random(in: -0.0005...0.0005) }
                }
                if let block = SpeechBlock(b, time: ProcessInfo.processInfo.systemUptime) { engine.mic.feed(block) }
                n += 1
                let wait = Double(n) * 32 - start.duration(to: .now).ms
                if wait > 1 { try? await sleepMS(Int(wait)) }
            }
            for _ in 0..<800 where engine.running { try? await sleepMS(25) }
            try? await sleepMS(400)
            let t = engine.lastTiming, spoke = engine.released > before ? Int(start.duration(to: engine.released).ms) : -1
            var row: [String: Any] = ["mode": text, "audio_ms": length, "last_word_ms": spoke, "display": await engine.calculatorDisplay(), "plan": engine.planned, "new_reads": engine.mic.reads.count - reads,
                                      "front": NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "none", "touches": engine.touches - touched]
            if engine.touches != touched, attempt < 4 { continue }
            for k in ["live_open_ms", "first_action_ms", "brain_first_ms", "total_ms", "early_plans", "early_plan_used", "lane", "steps", "rounds", "failed", "why"] { row[k] = t[k] }
            if engine.playing {
                try? await sleepMS(3000)
                var pause = false
                if let front = Front.current(), front.bundle == "com.spotify.client", let shot = await Screen().scan(front) { pause = shot.targets.contains { $0.label == "Pause" } }
                row["is_playing"] = pause
                if pause { engine.handle("click pause", from: .now); for _ in 0..<400 where engine.running { try? await sleepMS(25) }; row["paused_after"] = engine.lastTiming["failed"] as? Bool == false }
            }
            rows.append(row)
            break
          }
        }
        engine.setHandsFree(false)
        try? FileManager.default.removeItem(at: file)
        return rows
    }

    /// Requests said while the talk key is held, without a microphone: recorded words go to the same speech model in real time.
    /// `acts_ms` are the steps, counted from letting go of the key, so a step below zero ran while the owner still talked.
    private static func hold(_ engine: Engine) async -> [[String: Any]] {
        var rows: [[String: Any]] = []
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("dive-hold.wav")
        engine.fence = ["com.apple.calculator", "com.spotify.client"]; engine.asks = false
        engine.instant = !CommandLine.arguments.contains("--slow")
        for _ in 0..<200 where !engine.parakeet.ready { try? await sleepMS(100) }
        // A pause is said as silence. The key stays down 300 ms after the last word, as people do.
        for text in ["Open Calculator, clear it, then work out twelve times seven.",
                     "Open Calculator [[slnc 700]] and click seven [[slnc 1300]] and click eight.",
                     "Open Spotify, show me my liked songs, then open Calculator.",
                     "Open Spotify, search for Daft Punk, then open Calculator.",
                     "Open Spotify and search for Pink [[slnc 1300]] Floyd.",
                     "Open Calculator and click nine [[slnc 1300]] actually, click six."] {
            guard await calm() else { return rows + [["mode": "gave up, Mac in use"]] }
            await speak(text, to: file)
            guard let audio = try? AVAudioFile(forReading: file) else { return rows }
            let touched = engine.touches, start = ContinuousClock.now
            engine.acts = []; engine.peeks = []
            engine.keyDown(microphone: false)
            var n = 0
            while audio.framePosition < audio.length || n * 512 < Int(audio.length) + 4800, let b = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: 512) {
                if audio.framePosition < audio.length { try? audio.read(into: b, frameCount: 512) } else {
                    b.frameLength = 512
                    for i in 0..<512 { b.floatChannelData![0][i] = Float.random(in: -0.0005...0.0005) }
                }
                engine.parakeet.append(b)
                n += 1
                let wait = Double(n) * 32 - start.duration(to: .now).ms
                if wait > 1 { try? await sleepMS(Int(wait)) }
            }
            let heard = await engine.testKeyUp(), up = engine.released
            for _ in 0..<480 where engine.running && !engine.status.hasSuffix("”") { try? await sleepMS(25) }
            let status = engine.status
            if engine.running { engine.stop() }
            try? await sleepMS(400)
            let t = engine.lastTiming
            var row: [String: Any] = ["mode": text, "heard": heard, "held_ms": Int(start.duration(to: up).ms), "acts_ms": engine.acts.map { "\(Int(up.duration(to: $0.at).ms)) \($0.what)" },
                                      "peeks_ms": engine.peeks.map { "\(Int(up.duration(to: $0.at).ms)) \($0.words)" }, "end_ms": Int(up.duration(to: engine.acts.last?.at ?? up).ms), "display": await engine.calculatorDisplay(), "status": status,
                                      "front": NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "none", "touches": engine.touches - touched]
            for k in ["live_open_ms", "instant_lead_ms", "early_plan_used", "rounds", "failed", "why"] { row[k] = t[k] }
            rows.append(row)
            try? await sleepMS(700)
        }
        try? FileManager.default.removeItem(at: file)
        return rows
    }

    /// Questions about the owner's things. The answer itself is never saved, only whether its words were on screen.
    private static func find(_ engine: Engine) async -> [[String: Any]] {
        var rows: [[String: Any]] = []
        engine.fence = ["com.apple.findmy", "com.apple.iCal"]
        engine.asks = false
        for (phrase, word) in [("where is my airports", "airpods"), ("what is the next thing on my calendar", "")] {
            if engine.touches > 0 { rows.append(["mode": "SKIPPED, owner back"]); break }
            engine.fronts = ["start \(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "none")"]
            engine.handle(phrase, from: .now)
            for _ in 0..<1600 where engine.running { try? await sleepMS(25) }
            let seen = engine.seenText.joined(separator: " ").searchKey, said = engine.status.searchKey.split(separator: " ").filter { $0.count > 3 }
            rows.append(["mode": phrase, "verbs": engine.planned.map { $0.hasPrefix("open") ? $0 : String($0.split(separator: " ").first ?? "") }, "failed": engine.lastTiming["failed"] ?? true, "why": engine.lastTiming["why"] ?? "",
                         "steps": engine.lastTiming["steps"] ?? -1, "total_ms": engine.lastTiming["total_ms"] ?? -1, "rounds": engine.lastTiming["rounds"] ?? -1, "lines_read": engine.seenText.count,
                         "answer_words": said.count, "answer_words_on_screen": said.filter { seen.contains($0) }.count, "reclaimed": engine.reclaimed, "fronts": engine.fronts, "names_it": engine.status.lowercased().contains(word), "touches": engine.touches])
            try? await sleepMS(500)
        }
        return rows
    }

    /// Tab and window commands with one request and with two. It closes only Finder windows it opened itself.
    /// It follows the exact window that had the focus, so other windows that were opened cannot change the answer.
    private static func tabKeys(_ engine: Engine) async -> [[String: Any]] {
        var rows: [[String: Any]] = []
        let finder = "com.apple.finder", screen = Screen()
        engine.fence = [finder, "com.apple.calculator"]; engine.asks = false
        func pid() -> pid_t { NSRunningApplication.runningApplications(withBundleIdentifier: finder).first?.processIdentifier ?? 0 }
        func wait() async { for _ in 0..<800 where engine.running { try? await sleepMS(25) } }
        func say(_ t: String) async { engine.handle(t, from: .now); await wait(); try? await sleepMS(900) }
        func has(_ list: [Win], _ w: Win) -> Bool { list.contains { $0 == w } }
        let before = await screen.windows(pid())
        for together in [false, true] {
            let start = await screen.windows(pid())
            await say("new window in Finder")
            let now = await screen.windows(pid()), mine = await screen.focused(pid())
            // More than one means that opening Finder made a window before the key did.
            var row: [String: Any] = ["mode": together ? "two requests, close the tab in Finder" : "one request, Command-W", "opened": now.filter { !has(start, $0) }.count]
            guard let mine, has(now, mine), !has(start, mine), Front.current()?.bundle == finder else {
                row["skipped"] = "The front window is not one this test opened."; rows.append(row); continue
            }
            var most = 0
            if together { engine.handle("open Calculator, clear it and work out 45 plus 6", from: .now) }
            engine.handle(together ? "close the tab in Finder" : "Command-W", from: .now)
            for _ in 0..<800 where engine.running { most = max(most, engine.rows.count); try? await sleepMS(25) }
            row["status"] = engine.status; row["failed"] = engine.lastTiming["failed"]; row["total_ms"] = engine.lastTiming["total_ms"]
            var left = await screen.windows(pid())
            for _ in 0..<60 where has(left, mine) { try? await sleepMS(25); left = await screen.windows(pid()) }
            row["closed_the_window_in_front"] = !has(left, mine)
            row["others_kept"] = now.allSatisfy { $0 == mine || has(left, $0) }
            if together { row["most_at_once"] = most; await say("open Calculator"); row["display"] = await engine.calculatorDisplay() }
            rows.append(row)
        }
        for w in await screen.windows(pid()) where !has(before, w) { await screen.close(w) }
        return rows
    }

    /// Calculator only. "Press return" counts as risky, so it asks in one mode and runs in the other.
    private static func modes(_ engine: Engine) async -> [[String: Any]] {
        var rows: [[String: Any]] = []
        func wait() async { for _ in 0..<800 where engine.running { try? await sleepMS(25) } }
        func say(_ t: String) async { engine.handle(t, from: .now); await wait(); try? await sleepMS(400) }
        for name in ["never ask", "ask, touch, click Yes", "ask, Escape", "never ask, several steps"] {
            engine.asks = name.hasPrefix("ask")
            await say("open Calculator"); await say("press escape")
            if name.hasSuffix("steps") { await say("clear it, work out 6 times 7, then press return, then clear it and work out 9 plus 5") }
            else {
                for key in ["click 8", "click Add", "click 4"] { await say(key) }
                engine.handle("press return", from: .now)
                for _ in 0..<40 where engine.question == nil && engine.running { try? await sleepMS(25) }
            }
            var row: [String: Any] = ["mode": name, "question": engine.question ?? "none"]
            if engine.question != nil {
                engine.touched(escape: false)
                row["open_after_touch"] = engine.question != nil
                if name.hasSuffix("Escape") { engine.touched(escape: true) } else if let f = NSApp.windows.first(where: { $0 is NSPanel && $0.isVisible })?.frame {
                    try? await sleepMS(300)
                    try? Input.click(CGPoint(x: f.maxX - 40, y: (NSScreen.screens.first?.frame.maxY ?? 0) - f.midY))
                    try? await sleepMS(200)
                    engine.touched(escape: false)
                    row["open_after_yes"] = engine.question != nil
                    if engine.question != nil { engine.reply(false) }
                }
            }
            await wait(); try? await sleepMS(400)
            row["status"] = engine.status; row["display"] = await engine.calculatorDisplay(); row["plan"] = engine.planned
            row["failed"] = engine.lastTiming["failed"]; row["steps"] = engine.lastTiming["steps"]; row["owner_idle_s"] = Int(idle())
            rows.append(row)
        }
        return rows
    }

    /// Two harmless apps, one above the other: go to a window by its place, look at one picture when that is allowed, then close by place.
    private static func places(_ engine: Engine) async -> [[String: Any]] {
        var rows: [[String: Any]] = []
        let screen = Screen(), low = "com.apple.calculator", high = "com.apple.Dictionary"
        engine.fence = [low, high]; engine.asks = false
        func pid(_ b: String) -> pid_t? { NSRunningApplication.runningApplications(withBundleIdentifier: b).first?.processIdentifier }
        func say(_ t: String) async {
            engine.handle(t, from: .now)
            for _ in 0..<1600 where engine.running { try? await sleepMS(25) }
            try? await sleepMS(700)
            rows.append(["mode": t, "front": NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "", "plan": engine.planned, "status": engine.status, "dictionary_open": pid(high) != nil, "last": engine.lastTiming, "owner_idle_s": Int(idle())])
        }
        await say("open Dictionary"); await say("open Calculator")
        guard let a = pid(low), let b = pid(high), let lower = await screen.focused(a), let upper = await screen.focused(b) else { return rows }
        await screen.move(upper, to: CGPoint(x: 60, y: 40)); try? await sleepMS(200)
        let end = await screen.place(upper)?.maxY ?? 500
        await screen.move(lower, to: CGPoint(x: 60, y: min(end + 10, CGDisplayBounds(CGMainDisplayID()).maxY - 420))); try? await sleepMS(400)
        rows.append(["mode": "windows", "list": Look.windows().filter { $0.pid == a || $0.pid == b }.map { "\($0.app) \(Int($0.rect.minX)) \(Int($0.rect.minY)) \(Int($0.rect.width))x\(Int($0.rect.height))" }, "pictures_allowed": Look.allowed])
        await say("go to the window above Calculator"); await say("go to the window below Dictionary")
        await say("what colour is the equals button")
        if Look.allowed { engine.setPictures(true); await say("what colour is the equals button, look at it") }
        await say("close the app above Calculator")
        return rows
    }

    /// Three requests in three harmless apps, first one after another, then all at once, then a follow-up.
    private static func together(_ engine: Engine) async -> [[String: Any]] {
        var rows: [[String: Any]] = []
        engine.fence = ["com.apple.calculator", "com.apple.Dictionary", "com.apple.FontBook"]
        engine.asks = false
        try? await sleepMS(6000)
        let calculator = ["open Calculator, clear it and work out 12 times 3", "open Calculator, clear it and work out 45 plus 6"]
        let words = ["serendipity", "gratitude", "harmony"].map { "open Dictionary and look up \($0)" }, fonts = ["Helvetica", "Georgia", "Courier"].map { "open Font Book and search for \($0)" }
        func fields(_ bundle: String) async -> [String] {
            guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first?.processIdentifier else { return [] }
            let screen = Screen()
            return bundle.hasSuffix("calculator") ? await screen.texts(pid) : Array(await screen.words(pid).prefix(4)) + ["fields:"] + (await screen.typed(pid))
        }
        func run(_ name: String, _ texts: [String], gap: Int?) async {
            guard await calm() else { rows.append(["mode": "gave up, Mac in use"]); return }
            let from = ContinuousClock.now, base = engine.touches
            var most = 0, ends: [String] = []
            for t in texts {
                engine.handle(t, from: .now)
                if let gap { try? await sleepMS(gap) } else { for _ in 0..<2400 where engine.running { try? await sleepMS(25) }; ends.append(engine.status) }
            }
            for _ in 0..<3600 where engine.running { most = max(most, engine.rows.count); try? await sleepMS(25) }
            var row: [String: Any] = ["mode": name, "seconds": from.duration(to: .now).ms / 1000, "most_at_once": most, "ends": ends + [engine.status], "touches": engine.touches - base, "last": engine.lastTiming, "keys": engine.seenKeys, "front": NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""]
            engine.seenKeys = []
            for b in engine.fence { row[b] = await fields(b) }
            rows.append(row)
            try? await sleepMS(800)
        }
        await run("one by one", [calculator[0], words[0], fonts[0]], gap: nil)
        await run("one by one again", [words[1], fonts[1]], gap: nil)
        await run("together", [calculator[1], words[2], fonts[2]], gap: 700)
        await run("go back", ["Go back to the word I looked up and tell me which word it is", "What was the result of the sum you did before?"], gap: nil)
        await run("interrupt with no, expect 72", ["open Calculator, clear it and work out 6 times 7", "no, work out 8 times 9 instead"], gap: 1500)
        await run("change it, expect patience", ["open Dictionary and look up courage", "make it patience"], gap: 1200)
        await run("separate wish, expect 40 and Menlo", ["open Calculator, clear it and work out 8 times 5", "open Font Book and search for Menlo"], gap: 1200)
        await run("stop, then say what was wrong, expect 30", ["open Calculator, clear it and work out 5 times 5", "stop", "I meant 5 times 6"], gap: 1500)
        await run("same app and follow-up", ["open Calculator, clear it and work out 6 times 7", "then clear it and work out 9 plus 5"], gap: 400)
        return rows
    }

    private static func save(_ rows: [[String: Any]]) {
        let file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Dive/bench.json")
        try? JSONSerialization.data(withJSONObject: rows, options: [.prettyPrinted, .sortedKeys]).write(to: file)
        NSApp.terminate(nil)
    }
}

let testing = CommandLine.arguments.contains { $0.hasPrefix("--bench") || $0.hasPrefix("--inspect") }
let app = NSApplication.shared
if CommandLine.arguments.contains(where: { $0.hasPrefix("--render-ui") }) {
    app.setActivationPolicy(.prohibited)
    DispatchQueue.main.async { MainActor.assumeIsolated { UIRender.run() } }
    app.run()
}
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
MainActor.assumeIsolated { showDockIcon(windowOpen: false) }
app.run()
