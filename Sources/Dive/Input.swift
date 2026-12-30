import AppKit
import DiveCore

/// The only place that creates mouse and keyboard events.
enum Input {
    /// Marks our own events so they are never mistaken for the owner taking over.
    static let tag = Int64.random(in: 1...Int64.max)
    static func isOurs(_ e: NSEvent) -> Bool { e.cgEvent?.getIntegerValueField(.eventSourceUserData) == tag }

    /// Told before each key press, so the talk shortcut can make way for the same keys.
    static var willPress: (UInt16, UInt) -> Void = { _, _ in }

    static var pointer: CGPoint { CGEvent(source: nil)?.location ?? .zero }

    /// With a process, only that app can get the keys, whatever comes to the front meanwhile.
    private static func post(_ events: CGEvent?..., to pid: pid_t? = nil) throws {
        let ready = events.compactMap { $0 }
        guard ready.count == events.count else { throw DiveError("macOS refused the input event.", code: "input_refused") }
        for e in ready {
            e.setIntegerValueField(.eventSourceUserData, value: tag)
            if let pid { e.postToPid(pid) } else { e.post(tap: .cghidEventTap) }
        }
    }

    static func click(_ p: CGPoint, count: Int = 1, right: Bool = false) throws {
        let button: CGMouseButton = right ? .right : .left
        for n in 1...count {
            let down = CGEvent(mouseEventSource: nil, mouseType: right ? .rightMouseDown : .leftMouseDown, mouseCursorPosition: p, mouseButton: button)
            let up = CGEvent(mouseEventSource: nil, mouseType: right ? .rightMouseUp : .leftMouseUp, mouseCursorPosition: p, mouseButton: button)
            for e in [down, up] { e?.flags = []; e?.setIntegerValueField(.mouseEventClickState, value: Int64(n)) }
            try post(down, up)
        }
    }

    /// Holds the left button at `from`, moves to `to` like a hand and lets go there. `stillOK` runs before the button goes down and again before it comes up.
    /// Whatever stops it on the way, the button never stays down: Escape ends the drag, and the button comes up where it started.
    @MainActor static func drag(_ from: CGPoint, _ to: CGPoint, stillOK: @MainActor () async throws -> Void) async throws {
        var last = from
        func mouse(_ type: CGEventType, _ p: CGPoint) throws {
            let e = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: .left)
            e?.flags = []
            if type != .mouseMoved { e?.setIntegerValueField(.mouseEventClickState, value: 1) }
            e?.setIntegerValueField(.mouseEventDeltaX, value: Int64((p.x - last.x).rounded()))
            e?.setIntegerValueField(.mouseEventDeltaY, value: Int64((p.y - last.y).rounded()))
            try post(e)
            last = p
        }
        try mouse(.mouseMoved, from)
        try await sleepMS(40)
        try await stillOK()
        try mouse(.leftMouseDown, from)
        do {
            // Some lists pick a thing up only after a short hold.
            try await sleepMS(180)
            for p in DragPath.points(from, to) {
                try Task.checkCancellation()
                try mouse(.leftMouseDragged, p)
                try await sleepMS(12)
            }
            // The place under the pointer needs a moment, and small moves, to see what is coming.
            for x in [1.0, 0, 1, 0] {
                try mouse(.leftMouseDragged, CGPoint(x: to.x + x, y: to.y))
                try await sleepMS(80)
            }
            try await stillOK()
            try Task.checkCancellation()
            try mouse(.leftMouseUp, to)
        } catch {
            try? key(["escape"])
            await pause(60)
            try? mouse(.leftMouseDragged, from)
            await pause(30)
            try? mouse(.leftMouseUp, from)
            throw error
        }
    }

    /// A wait that a stopped request does not cut short.
    private static func pause(_ milliseconds: Int) async {
        await Task.detached { _ = try? await Task.sleep(for: .milliseconds(milliseconds)) }.value
    }

    @MainActor static func key(_ keys: [String]) throws {
        guard let last = keys.last, let code = Keys.codes[last] else { throw DiveError("Unknown key.", code: "unknown_key") }
        let map: [String: CGEventFlags] = ["cmd": .maskCommand, "ctrl": .maskControl, "option": .maskAlternate, "shift": .maskShift, "fn": .maskSecondaryFn]
        let flags = keys.dropLast().reduce(into: CGEventFlags()) { $0.formUnion(map[$1] ?? []) }
        let down = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true), up = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false)
        down?.flags = flags; up?.flags = flags
        willPress(code, UInt(flags.rawValue))
        try post(down, up)
    }

    /// Small groups keep typing fast and let a stop land between them.
    static func type(_ text: String, to pid: pid_t? = nil, stillOK: () throws -> Void) async throws {
        var group: [UInt16] = []
        func flush() throws {
            guard !group.isEmpty else { return }
            let down = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true), up = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false)
            for e in [down, up] { e?.flags = []; e?.keyboardSetUnicodeString(stringLength: group.count, unicodeString: group) }
            try post(down, up, to: pid)
            group = []
        }
        for c in text {
            let units = Array(String(c).utf16)
            if group.count + units.count > 16 { try stillOK(); try flush(); try await sleepMS(4) }
            group += units
        }
        try stillOK()
        try flush()
    }

    /// A few pixels, for smooth reading.
    static func nudge(_ pixels: Int) throws {
        try post(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: Int32(-pixels), wheel2: 0, wheel3: 0))
    }

    static func aim(_ window: CGRect) throws {
        if !window.isInfinite, !window.contains(pointer) {
            try post(CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: CGPoint(x: window.midX, y: window.midY), mouseButton: .left))
        }
    }

    static func scroll(_ lines: Int, in window: CGRect) async throws {
        try aim(window)
        var left = lines
        while left != 0 {
            try Task.checkCancellation()
            let part = max(-6, min(6, left))
            try post(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: Int32(-part), wheel2: 0, wheel3: 0))
            left -= part
            if left != 0 { try await sleepMS(8) }
        }
    }
}

/// Finds an installed app or a home folder by spoken name.
@MainActor final class Apps {
    private var index: [String: URL] = [:]
    private(set) var names: [String] = []
    private let alias = ["settings": "system settings", "files": "finder", "chrome": "google chrome", "code": "visual studio code",
                         "vs code": "visual studio code", "brave": "brave browser", "edge": "microsoft edge", "word": "microsoft word", "excel": "microsoft excel"]

    init() {
        let fm = FileManager.default, home = fm.homeDirectoryForCurrentUser
        let roots = ["/System/Applications", "/System/Applications/Utilities", "/Applications", "/Applications/Utilities", home.path + "/Applications"]
        for root in roots {
            for name in (try? fm.contentsOfDirectory(atPath: root)) ?? [] where name.hasSuffix(".app") {
                let url = URL(fileURLWithPath: root).appendingPathComponent(name)
                // The file FindMy.app is called "Find My" everywhere else.
                var shown = fm.displayName(atPath: url.path)
                if shown.hasSuffix(".app") { shown.removeLast(4) }
                index[String(name.dropLast(4)).searchKey] = url; index[shown.searchKey] = url
                names.append(shown)
            }
        }
        index["finder"] = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")
        index["safari"] = index["safari"] ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Safari")
        for f in ["Desktop", "Downloads", "Documents", "Pictures", "Movies"] { index[f.lowercased()] = home.appendingPathComponent(f) }
        if let browser = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com")!) { index["browser"] = browser }
    }

    /// "Find" may still become "Find My".
    func grows(_ spoken: String) -> Bool { let key = spoken.searchKey; return index.keys.contains { $0.hasPrefix(key + " ") } }

    /// `exact` is false when only the start of the name matched.
    func find(_ spoken: String) -> (url: URL, exact: Bool)? {
        let key = spoken.searchKey.replacingOccurrences(of: " folder", with: "")
        if let url = index[alias[key] ?? key] { return (url, true) }
        let close = Set(index.filter { $0.key.hasPrefix(key + " ") }.values)
        return close.count == 1 ? close.first.map { ($0, false) } : nil
    }

    /// The browser in front, else the default one. An address such as spotify: belongs to its own app.
    func opener(_ page: URL, in browser: String?) -> URL? {
        browser.flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) } ?? NSWorkspace.shared.urlForApplication(toOpen: page)
    }

    /// `fresh` opens a new window, because another request is using the one that is there.
    func open(_ page: URL, with app: URL, fresh: Bool = false) async throws {
        let ws = NSWorkspace.shared, config = NSWorkspace.OpenConfiguration()
        config.activates = true
        if fresh, let bundle = Bundle(url: app)?.bundleIdentifier {
            // Chromium browsers hand this to the copy that is already running.
            config.createsNewApplicationInstance = true
            config.arguments = ["--new-window", page.absoluteString]
            _ = try await ws.openApplication(at: app, configuration: config)
            for _ in 0..<100 where ws.frontmostApplication?.bundleIdentifier != bundle { try await sleepMS(20) }
            return
        }
        let running = try await ws.open([page], withApplicationAt: app, configuration: config)
        for _ in 0..<100 where !running.isActive { try await sleepMS(20) }
    }

    /// Returns once the app is in front, so the next scan reads the right window.
    func open(_ url: URL) async throws {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        if url.pathExtension == "app" {
            let app = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
            for _ in 0..<150 where !app.isActive { try await sleepMS(20) }
        } else { NSWorkspace.shared.open(url); try await sleepMS(250) }
    }
}
