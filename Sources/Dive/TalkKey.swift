import AppKit
import Carbon.HIToolbox
import DiveCore

/// The talk shortcut: which one it is, recording a new one, and when it goes down and up.
///
/// A modifier alone (right Option) is seen by the event monitor in main.swift, as always. A key with modifiers is
/// registered with macOS through RegisterEventHotKey: macOS then tells only that press and that release, keeps the key
/// away from the app in front, and needs no permission. An event tap could do the same but would see every key typed.
@MainActor final class TalkKey: ObservableObject {
    /// The one that works now.
    @Published private(set) var shortcut: TalkShortcut
    /// The one the owner picked. It differs from `shortcut` only while macOS refuses to register it.
    @Published private(set) var chosen: TalkShortcut
    @Published private(set) var recording = false
    /// The modifiers held while recording, such as "⌃⌥".
    @Published private(set) var held = ""
    /// Why the last choice was not taken.
    @Published private(set) var problem: String?

    var onAction: (TalkPress.Action) -> Void = { _ in }
    private var press = TalkPress(), recorder = ShortcutRecorder()
    private let hot = HotKey()
    private var watchdog: Timer?, keys: Any?, leaving: [NSObjectProtocol] = []
    /// False in --render-ui pictures, which never listen for keys.
    private var live = false

    init() {
        let saved = testing ? nil : UserDefaults.standard.string(forKey: "talkShortcut").flatMap(TalkShortcut.init(saved:))
        shortcut = saved ?? .standard; chosen = saved ?? .standard
    }

    /// Fixed values for the pictures made by --render-ui.
    func preview(_ s: TalkShortcut, recording: Bool = false, held: String = "", problem: String? = nil) {
        shortcut = s; chosen = s; self.recording = recording; self.held = held; self.problem = problem
    }

    func start(_ action: @escaping (TalkPress.Action) -> Void) {
        live = true; onAction = action
        hot.onPress = { [weak self] down, at in
            guard let self, !self.recording else { return }
            self.act(down ? self.press.down(at: at) : self.press.up(at: at))
        }
        Input.willPress = { [weak self] code, flags in self?.makeWay(code, flags) }
        arm()
    }

    // MARK: presses

    /// Looks at one event. True when it belongs to the talk shortcut or is only a modifier, so it does not count as taking over.
    func saw(_ e: NSEvent) -> Bool {
        if e.type == .flagsChanged {
            guard !recording else { return true }
            let flags = e.modifierFlags.rawValue
            switch shortcut {
            case .single(let s):
                if e.keyCode == s.code { act(TalkShortcut.isDown(s.code, flags: flags) ? press.down(at: e.timestamp) : press.up(at: e.timestamp)) }
            case .key(_, let m, _):
                // macOS reports the key's release. A modifier that comes up first ends the talk too.
                if press.isDown, !TalkShortcut.Modifiers(flags: flags).isSuperset(of: m) { act(press.up(at: e.timestamp)) }
            }
            return true
        }
        // The key itself, or its repeats after a modifier came up first.
        if e.type == .keyDown, case .key(let code, let m, _) = shortcut, e.keyCode == code {
            return e.isARepeat || TalkShortcut.Modifiers(flags: e.modifierFlags.rawValue) == m
        }
        return false
    }

    private func act(_ a: TalkPress.Action) {
        if a != .none { onAction(a) }
        if press.isDown { watch() } else { watchdog?.invalidate(); watchdog = nil }
    }

    /// Looks four times a second while the shortcut is held, in case macOS never reports the release (a password field, a remote screen).
    private func watch() {
        guard watchdog == nil else { return }
        let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.act(self.press.look(held: self.isHeld, at: ProcessInfo.processInfo.systemUptime))
            }
        }
        RunLoop.main.add(t, forMode: .common)
        watchdog = t
    }

    /// Held when either the keyboard or the login session says so.
    private var isHeld: Bool {
        let sources: [CGEventSourceStateID] = [.hidSystemState, .combinedSessionState]
        func down(_ code: UInt16) -> Bool { sources.contains { CGEventSource.keyState($0, key: code) } }
        let flags = sources.map { UInt(CGEventSource.flagsState($0).rawValue) }
        switch shortcut {
        case .single(let s): return down(s.code) || flags.contains { $0 & s.flag != 0 }
        case .key(let code, let m, _): return down(code) && flags.contains { TalkShortcut.Modifiers(flags: $0).isSuperset(of: m) }
        }
    }

    /// OsmoDive is about to press this shortcut itself for a request. The app in front gets it, and no talk starts.
    private func makeWay(_ code: UInt16, _ flags: UInt) {
        guard case .key(let mine, let m, _) = shortcut, mine == code, TalkShortcut.Modifiers(flags: flags) == m, !recording else { return }
        press.ourOwnPress(at: ProcessInfo.processInfo.systemUptime)
        // Letting go of the registration while the owner holds the keys would type them into the app.
        guard !press.isDown else { return }
        hot.remove()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            MainActor.assumeIsolated { if let self, !self.recording, !self.hot.active { self.arm() } }
        }
    }

    // MARK: choosing

    /// Registers the current shortcut. If another app has it, right Option works until the owner picks a new one.
    private func arm() {
        guard live, case .key(let code, let m, _) = shortcut, let why = hot.set(code, m, shortcut) else { return }
        problem = "\(why) OsmoDive uses \(TalkShortcut.standard.name) for now."
        shortcut = .standard
    }

    /// Takes a new shortcut, or keeps the old one and says why in `problem`.
    func choose(_ new: TalkShortcut, justPressed: Bool = false) {
        stopRecording(rearm: false)
        if let why = new.refusal ?? SystemKeys.refusal(new) { arm(); problem = why; return }
        // A talk with the old shortcut ends as if the owner let go.
        act(press.reset())
        if live, case .key(let code, let m, _) = new {
            if let why = hot.set(code, m, new) {
                let old = shortcut
                problem = nil; arm()
                if problem == nil { problem = "\(why) Your shortcut is still \(old.name)." }
                return
            }
            if justPressed { press.ignoreUntilUp(); watch() }
        } else { hot.remove() }
        problem = nil
        shortcut = new; chosen = new
        if live, !testing { UserDefaults.standard.set(new.saved, forKey: "talkShortcut") }
    }

    func record() {
        guard !recording else { return }
        act(press.reset())
        // The old shortcut must reach the recorder, not start a talk.
        hot.remove()
        recorder = ShortcutRecorder(); held = ""; problem = nil; recording = true
        guard live else { return }
        keys = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] e in
            MainActor.assumeIsolated { self?.recorded(e) }
            return nil
        }
        for name in [NSApplication.didResignActiveNotification, NSWindow.didResignKeyNotification] {
            leaving.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.cancel() } })
        }
    }

    /// Ends recording and keeps the old shortcut.
    func cancel() { if recording { problem = nil; stopRecording(rearm: true) } }

    private func stopRecording(rearm: Bool) {
        guard recording else { return }
        keys.map(NSEvent.removeMonitor); keys = nil
        leaving.forEach(NotificationCenter.default.removeObserver); leaving = []
        recording = false; held = ""
        if rearm { arm() }
    }

    private func recorded(_ e: NSEvent) {
        guard recording else { return }
        if e.type == .keyDown, e.isARepeat { return }
        let flags = e.modifierFlags.rawValue
        let result = e.type == .keyDown ? recorder.key(e.keyCode, flags: flags, typed: e.characters(byApplyingModifiers: [])) : recorder.modifier(e.keyCode, flags: flags)
        switch result {
        case .holding(let now): held = now; if !now.isEmpty { problem = nil }
        case .refused(let why): held = ""; problem = why
        case .cancel: cancel()
        case .done(let new):
            // Keep recording after a shortcut macOS uses, so the owner can try the next one at once.
            if let why = SystemKeys.refusal(new) { held = ""; problem = why } else { choose(new, justPressed: e.type == .keyDown) }
        }
    }
}

/// One shortcut registered with macOS.
@MainActor final class HotKey {
    /// Down or up, and when.
    var onPress: (Bool, Double) -> Void = { _, _ in }
    private var ref: EventHotKeyRef?, handler: EventHandlerRef?, id: UInt32 = 0
    /// One count for every HotKey: macOS hands each press to all of them, and the number says whose it is.
    private static var last: UInt32 = 0
    var active: Bool { ref != nil }

    /// Registers the new keys, then lets go of the old ones. If macOS refuses, the old ones stay and the reason comes back.
    /// Exclusive: macOS refuses it if another app holds the same keys the same way. An app that shares its keys, as most do,
    /// cannot be noticed: macOS has no way to ask.
    func set(_ code: UInt16, _ m: TalkShortcut.Modifiers, _ shortcut: TalkShortcut) -> String? {
        listen()
        var new: EventHotKeyRef?
        let carbon = [(TalkShortcut.Modifiers.command, cmdKey), (.shift, shiftKey), (.option, optionKey), (.control, controlKey)].reduce(0) { $0 | (m.contains($1.0) ? $1.1 : 0) }
        // The same keys cannot be registered twice.
        if registered.map({ $0 == (code, m) }) == true { return nil }
        let status = RegisterEventHotKey(UInt32(code), UInt32(carbon), EventHotKeyID(signature: 0x4F534D4F, id: Self.last + 1), GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &new)
        guard status == noErr, let new else {
            return status == eventHotKeyExistsErr ? "Another app already uses \(shortcut.name)." : "macOS did not accept \(shortcut.name) (error \(status))."
        }
        remove()
        Self.last += 1
        ref = new; id = Self.last; registered = (code, m)
        return nil
    }
    private var registered: (UInt16, TalkShortcut.Modifiers)?

    func remove() {
        if let ref { UnregisterEventHotKey(ref) }
        ref = nil; registered = nil
    }

    private func listen() {
        guard handler == nil else { return }
        let kinds = [kEventHotKeyPressed, kEventHotKeyReleased].map { EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0)) }
        InstallEventHandler(GetApplicationEventTarget(), { _, event, me in
            guard let event, let me else { return OSStatus(eventNotHandledErr) }
            var which = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &which)
            let down = GetEventKind(event) == UInt32(kEventHotKeyPressed), at = GetEventTime(event), number = which.id
            let key = Unmanaged<HotKey>.fromOpaque(me).takeUnretainedValue()
            // macOS calls this on the main thread. An event of a shortcut that was just replaced is dropped, and one of
            // another HotKey is passed on to it.
            return MainActor.assumeIsolated {
                guard key.active, number == key.id else { return OSStatus(eventNotHandledErr) }
                key.onPress(down, at)
                return noErr
            }
        }, kinds.count, kinds, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }
}

/// The shortcuts macOS itself uses now, from System Settings, Keyboard, Keyboard Shortcuts.
@MainActor enum SystemKeys {
    static func refusal(_ s: TalkShortcut) -> String? {
        guard case .key(let code, let m, _) = s, uses(code, m) else { return nil }
        return "macOS uses \(s.name). Turn that off in System Settings, Keyboard, Keyboard Shortcuts, or pick another."
    }

    private static func uses(_ code: UInt16, _ m: TalkShortcut.Modifiers) -> Bool {
        // Control+Space changes the input source. With only one, macOS leaves it alone.
        if code == 49, m == .control || m == [.control, .option], inputSources < 2 { return false }
        var list: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&list) == noErr, let all = list?.takeRetainedValue() as? [[String: Any]] else { return false }
        let fn = Int(kEventKeyModifierFnMask), function = TalkShortcut.functionKeys[code] != nil || (123...126).contains(code)
        return all.contains { k in
            guard k[kHISymbolicHotKeyEnabled] as? Bool == true, k[kHISymbolicHotKeyCode] as? Int == Int(code), let mods = k[kHISymbolicHotKeyModifiers] as? Int else { return false }
            // F-keys and arrows always carry fn. For other keys fn is a real extra modifier.
            if mods & fn != 0, !function { return false }
            var theirs: TalkShortcut.Modifiers = []
            for (bit, one) in [(cmdKey, TalkShortcut.Modifiers.command), (shiftKey, .shift), (optionKey, .option), (controlKey, .control)] where mods & bit != 0 { theirs.insert(one) }
            return theirs == m
        }
    }

    private static var inputSources: Int {
        let filter = [kTISPropertyInputSourceCategory as String: kTISCategoryKeyboardInputSource as String, kTISPropertyInputSourceIsSelectCapable as String: true] as [String: Any]
        return (TISCreateInputSourceList(filter as CFDictionary, false)?.takeRetainedValue() as NSArray?)?.count ?? 1
    }
}
