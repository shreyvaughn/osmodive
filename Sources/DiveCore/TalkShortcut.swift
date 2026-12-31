import Foundation

/// The shortcut the owner holds to talk: one modifier alone, or a key with modifiers.
public enum TalkShortcut: Equatable, Hashable, Sendable {
    /// Modifiers that work alone. The left ones and Shift are part of normal typing, so they are not here.
    public enum Single: String, CaseIterable, Sendable { case rightOption, rightCommand, rightControl, globe }

    public struct Modifiers: OptionSet, Hashable, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let control = Modifiers(rawValue: 1), option = Modifiers(rawValue: 2), shift = Modifiers(rawValue: 4), command = Modifiers(rawValue: 8)

        /// From the raw flags of an NSEvent or a CGEvent, which use the same bits.
        public init(flags: UInt) {
            self = []
            for (bit, m) in [(18, Modifiers.control), (19, .option), (17, .shift), (20, .command)] where flags & 1 << UInt(bit) != 0 { insert(m) }
        }
        fileprivate var parts: [(symbol: String, word: String)] {
            [(Modifiers.control, "⌃", "Control"), (.option, "⌥", "Option"), (.shift, "⇧", "Shift"), (.command, "⌘", "Command")].filter { contains($0.0) }.map { ($0.1, $0.2) }
        }
        public var symbols: String { parts.map(\.symbol).joined() }
        public var words: String { parts.map(\.word).joined(separator: "+") }
        /// `words` in the language of the Mac.
        public var shownWords: String { parts.map { Interface.say($0.word) }.joined(separator: "+") }
    }

    case single(Single)
    /// `label` is what the key types on the owner's keyboard, or its name, such as "Space" or "F5".
    case key(UInt16, Modifiers, label: String)

    public static let standard = TalkShortcut.single(.rightOption)

    /// Same keys. The label can differ after the owner changes the keyboard layout.
    public func matches(_ other: TalkShortcut) -> Bool {
        if case .key(let a, let m, _) = self, case .key(let b, let n, _) = other { return a == b && m == n }
        return self == other
    }

    // MARK: names

    /// For sentences: "right Option", "Control+Space".
    public var name: String {
        switch self {
        case .single(.rightOption): "right Option"
        case .single(.rightCommand): "right Command"
        case .single(.rightControl): "right Control"
        case .single(.globe): "the Globe key"
        case .key(_, let m, let label): m.isEmpty ? label : "\(m.words)+\(label)"
        }
    }

    /// For key caps and small hints: "right ⌥", "⌃Space".
    public var short: String {
        switch self {
        case .single(.rightOption): "right ⌥"
        case .single(.rightCommand): "right ⌘"
        case .single(.rightControl): "right ⌃"
        case .single(.globe): "fn 🌐"
        case .key(_, let m, let label): m.symbols + label
        }
    }

    /// `name` and `short` in the language of the Mac.
    public var shownName: String {
        if case .key(_, let m, let label) = self { return m.isEmpty ? Self.shown(label) : "\(m.shownWords)+\(Self.shown(label))" }
        return Interface.say(name)
    }
    public var shown: String { if case .key(_, let m, let label) = self { m.symbols + Self.shown(label) } else { Interface.say(short) } }
    /// The Home key keeps its name, because "Home" in the window is a page.
    private static func shown(_ label: String) -> String { label == "Home" ? label : Interface.say(label) }

    /// Anonymous usage data gets this, never the keys.
    public var kind: String {
        switch self {
        case .single(let s): s.rawValue.lowercased()
        case .key(_, let m, _): m.isEmpty ? "functionkey" : "combination"
        }
    }

    /// One thing worth knowing about this choice.
    public var note: String? {
        switch self {
        case .single(.globe): "macOS may also open emoji or change the keyboard language for this key. To stop that, set “Press 🌐 key to” to “Do Nothing” in Keyboard settings."
        case .key(let code, let m, _) where m.isEmpty && Self.functionKeys[code] != nil: "On a Mac laptop, hold fn with it, unless the F-keys are set to work as standard function keys."
        default: nil
        }
    }

    // MARK: saving

    public var saved: String {
        switch self {
        case .single(let s): s.rawValue
        case .key(let code, let m, let label): "key:\(code):\(m.rawValue):\(label)"
        }
    }

    /// Nil when the text is damaged or names a shortcut that is not allowed.
    public init?(saved: String) {
        if let s = Single(rawValue: saved) { self = .single(s); return }
        let p = saved.split(separator: ":", maxSplits: 3, omittingEmptySubsequences: false)
        guard p.count == 4, p[0] == "key", let code = UInt16(p[1]), let m = Int(p[2]), (0...15).contains(m), (1...20).contains(p[3].count) else { return nil }
        self = .key(code, Modifiers(rawValue: m), label: String(p[3]))
        if refusal != nil { return nil }
    }

    // MARK: keys

    public static let functionKeys: [UInt16: String] = [
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
        105: "F13", 107: "F14", 113: "F15", 106: "F16", 64: "F17", 79: "F18", 80: "F19", 90: "F20",
    ]
    private static let named: [UInt16: String] = [
        49: "Space", 36: "Return", 76: "Enter", 48: "Tab", 51: "Delete", 53: "Escape", 117: "Forward Delete", 115: "Home", 119: "End", 116: "Page Up", 121: "Page Down",
        123: "←", 124: "→", 125: "↓", 126: "↑", 114: "Help", 71: "Clear",
    ]
    /// Names on a US keyboard, for a key whose character is not known.
    private static let us: [UInt16: String] = Keys.codes.reduce(into: [10: "§", 42: "\\", 50: "`"]) { if $1.key.count == 1 { $0[$1.value] = $1.key } }

    /// What to call a key. `typed` is the character it gives with no modifier on the owner's keyboard.
    public static func label(_ code: UInt16, typed: String?) -> String {
        if let fixed = functionKeys[code] ?? named[code] { return fixed }
        let t = (typed ?? "").trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters)).uppercased()
        // Function-key characters live in a private Unicode range and have no picture.
        if !t.isEmpty, t.count <= 2, !t.unicodeScalars.contains(where: { (0xE000...0xF8FF).contains($0.value) }) { return t }
        return us[code]?.uppercased() ?? "Key \(code)"
    }

    public static func key(_ code: UInt16, _ modifiers: Modifiers, typed: String? = nil) -> TalkShortcut { .key(code, modifiers, label: label(code, typed: typed)) }

    /// The ready-made choices.
    public static let singles = Single.allCases.map(TalkShortcut.single)
    public static let combinations: [TalkShortcut] = [key(49, .control), key(49, [.control, .option]), key(49, [.control, .shift]), key(49, .option)]
    public static let functions: [TalkShortcut] = functionKeys.sorted { Int($0.value.dropFirst())! < Int($1.value.dropFirst())! }.map { .key($0.key, [], label: $0.value) }

    // MARK: rules

    private static let common: [String: String] = [
        "⌃Tab": "switches tabs", "⌃⇧Tab": "switches tabs", "⇧⌘Tab": "switches apps", "⌥Return": "starts a new line",
        "⇧⌘Z": "is Redo", "⇧⌘T": "opens a closed tab again", "⇧⌘N": "makes a new folder or window", "⇧⌘S": "is Save As", "⇧⌘Q": "logs you out", "⇧⌘G": "finds the previous match",
        "⇧⌘V": "pastes plain text", "⇧⌘P": "is a menu shortcut in many apps", "⇧⌘3": "takes a screenshot", "⇧⌘4": "takes a screenshot", "⇧⌘5": "takes a screenshot", "⇧⌘6": "takes a screenshot",
        "⇧⌘[": "switches tabs", "⇧⌘]": "switches tabs", "⇧⌘/": "opens Help", "⇧⌘A": "opens Applications", "⇧⌘D": "opens the Desktop or sends mail", "⇧⌘.": "shows hidden files",
        "⌥⌘D": "hides the Dock", "⌥⌘H": "hides other apps", "⌥⌘M": "puts all windows in the Dock", "⌥⌘W": "closes all windows", "⌥⌘V": "moves files", "⌥⌘I": "opens developer tools",
        "⌥⌘Space": "opens a Finder search", "⌃⌘Q": "locks the screen", "⌃⌘F": "switches full screen", "⌃⌘Space": "opens emoji", "⌃⌘D": "looks up a word",
    ]
    private static let commandOnly: [String: String] = [
        "C": "copies", "V": "pastes", "X": "cuts", "Z": "undoes", "A": "selects everything", "Q": "quits the app", "W": "closes the window", "S": "saves", "Tab": "switches apps", "Space": "opens Spotlight",
        "N": "opens a new window", "T": "opens a new tab", "O": "opens a file", "P": "prints", "F": "finds text", "H": "hides the app", "M": "puts the window in the Dock", "R": "reloads", ",": "opens settings", "`": "switches windows",
    ]

    /// Why this shortcut cannot be used, in one line. Nil when it can.
    public var refusal: String? {
        guard case .key(let code, let m, let label) = self else { return nil }
        if code == 53 { return Interface.say("Escape stops OsmoDive and answers No, so it cannot be the talk shortcut.") }
        if Self.functionKeys[code] != nil { return nil }
        let key = Self.shown(label)
        // The owner's label, and the same key on a US keyboard, so a Cyrillic or French layout gets the same answer.
        let labels = [label, Self.label(code, typed: nil)]
        let arrow = (123...126).contains(code), delete = code == 51 || code == 117
        if m.isEmpty { return Interface.say("%@ alone is for typing and moving around. Add Control, Option or Command.", key) }
        if m == .shift, code != 48, code != 36 { return Interface.say("%@ is for typing. Add Control or Option.", shownName) }
        if m == .shift { return Interface.say(code == 48 ? "Shift+Tab moves to the field before. Add Control or Option." : "Shift+Return starts a new line. Add Control or Option.") }
        if m == .command {
            let does = labels.lazy.compactMap { Self.commandOnly[$0] }.first
            return Interface.say("%@ %@. Add Control or Option.", shownName, Interface.say(does ?? "is a shortcut in many apps"))
        }
        if m == .control {
            if arrow { return Interface.say("%@ switches between spaces. Add Option.", shownName) }
            if labels.contains(where: { $0.count == 1 && $0.first!.isLetter }) { return Interface.say("%@ works in terminals and text fields. Add Option.", shownName) }
        }
        if arrow, m.isSubset(of: [.option, .shift, .command]) { return Interface.say("%@ moves the cursor or selects text. Add Control.", shownName) }
        if delete, m == .option || m == .control || m == [.command, .option] { return Interface.say("%@ deletes. Pick another key.", shownName) }
        return labels.lazy.compactMap { Self.common[m.symbols + $0] }.first.map { Interface.say("%@ %@. Pick another one.", shownName, Interface.say($0)) }
    }

    // MARK: reading events

    /// The bit each modifier key has of its own, and the bit it shares with the key on the other side.
    private static let bits: [UInt16: (own: UInt, other: UInt, shared: UInt)] = [
        61: (0x40, 0x20, 1 << 19), 58: (0x20, 0x40, 1 << 19), 54: (0x10, 0x08, 1 << 20), 55: (0x08, 0x10, 1 << 20),
        62: (0x2000, 0x01, 1 << 18), 59: (0x01, 0x2000, 1 << 18), 60: (0x04, 0x02, 1 << 17), 56: (0x02, 0x04, 1 << 17), 63: (0, 0, 1 << 23),
    ]

    /// Is the modifier key with this code down, going by an event's raw flags? Some keyboards and remote
    /// screens leave the side out. Then the shared bit decides.
    public static func isDown(_ code: UInt16, flags: UInt) -> Bool {
        guard let b = bits[code], flags & b.shared != 0 else { return false }
        return flags & (b.own | b.other) == 0 || flags & b.own != 0
    }
}

extension TalkShortcut.Single {
    public var code: UInt16 { switch self { case .rightOption: 61; case .rightCommand: 54; case .rightControl: 62; case .globe: 63 } }
    /// The flag this key sets, the same bit in NSEvent and CGEvent.
    public var flag: UInt { switch self { case .rightOption: 1 << 19; case .rightCommand: 1 << 20; case .rightControl: 1 << 18; case .globe: 1 << 23 } }
}

/// Turns presses and releases of the talk shortcut into what to do. Times are seconds since the Mac started.
public struct TalkPress: Sendable {
    public enum Action: Equatable, Sendable { case none, start, stop, toggleHandsFree }
    /// `spent`: still held, but this press has done its work.
    enum State { case idle, talking, spent }
    private(set) var state = State.idle
    private var pressedAt = -1.0, tappedAt = -1.0, deafUntil = -1.0, misses = 0
    public static let tap = 0.25, doubleTap = 0.4

    public init() {}
    public var isDown: Bool { state != .idle }

    /// A second "down" without an "up" is key repeat and does nothing.
    public mutating func down(at now: Double) -> Action {
        guard now >= deafUntil, state == .idle else { return .none }
        misses = 0
        // Two quick taps switch hands-free.
        if tappedAt >= 0, now - tappedAt < Self.doubleTap { tappedAt = -1; state = .spent; return .toggleHandsFree }
        state = .talking; pressedAt = now
        return .start
    }

    /// The key came up, or a modifier it needs did, whichever is first. The second one does nothing.
    public mutating func up(at now: Double) -> Action {
        guard now >= deafUntil else { return .none }
        return end(at: now)
    }

    /// Called a few times a second while held. Two looks in a row that find the keys up mean the release was lost.
    public mutating func look(held: Bool, at now: Double) -> Action {
        guard isDown else { return .none }
        misses = held ? 0 : misses + 1
        // Counted as a long press: when it really ended is not known, so it is never half of a double tap.
        guard misses >= 2 else { return .none }
        pressedAt = -1
        return end(at: now)
    }

    /// The shortcut changes or is being recorded.
    public mutating func reset() -> Action {
        let was = state
        self = TalkPress()
        return was == .talking ? .stop : .none
    }

    /// The keys are down from recording them. They start nothing until they were up once.
    public mutating func ignoreUntilUp() { state = .spent }

    /// OsmoDive is about to press these same keys for a request.
    public mutating func ourOwnPress(at now: Double) { deafUntil = now + 0.3 }

    private mutating func end(at now: Double) -> Action {
        let was = state
        state = .idle; misses = 0
        guard was == .talking else { return .none }
        if pressedAt >= 0, now - pressedAt < Self.tap { tappedAt = now }
        return .stop
    }
}

/// Follows the keys the owner presses while recording a shortcut.
public struct ShortcutRecorder: Sendable {
    public enum Result: Equatable, Sendable {
        /// The modifiers held so far, such as "⌃⌥". Empty when none.
        case holding(String)
        case refused(String)
        case done(TalkShortcut)
        case cancel
    }
    private var pressed: Set<UInt16> = [], used = false
    public init() {}

    /// A modifier key went down or up.
    public mutating func modifier(_ code: UInt16, flags: UInt) -> Result {
        // It has no "all keys up" of its own, so it must not spoil the next try.
        if code == 57 { used = !TalkShortcut.Modifiers(flags: flags).isEmpty; return .refused("Caps Lock does not tell apps when you let go. Pick another key.") }
        let held = TalkShortcut.Modifiers(flags: flags), globe = flags & (1 << 23) != 0
        if TalkShortcut.isDown(code, flags: flags) { pressed.insert(code) }
        guard held.isEmpty, !globe else { return .holding((globe ? "fn " : "") + held.symbols) }
        defer { pressed = []; used = false }
        if used || pressed.isEmpty { return .holding("") }
        if pressed.count > 1 { return .refused("Hold the modifiers and press one more key, such as Control+Option+Space.") }
        if let single = TalkShortcut.Single.allCases.first(where: { pressed.contains($0.code) }) { return .done(.single(single)) }
        return .refused([56, 60].contains(pressed.first!) ? "Shift alone is for capital letters. Add another key." : "The left modifiers are part of too many shortcuts. Use the one on the right, or add a key.")
    }

    /// Any other key went down. `typed` is its character with no modifier.
    public mutating func key(_ code: UInt16, flags: UInt, typed: String?) -> Result {
        let m = TalkShortcut.Modifiers(flags: flags)
        if code == 53, m.isEmpty { return .cancel }
        used = true
        let shortcut = TalkShortcut.key(code, m, typed: typed)
        return shortcut.refusal.map(Result.refused) ?? .done(shortcut)
    }
}
