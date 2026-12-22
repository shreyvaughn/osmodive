import SomkobDriveCore
import Foundation
import Testing

private let option: UInt = 1 << 19, command: UInt = 1 << 20, control: UInt = 1 << 18, shift: UInt = 1 << 17, fn: UInt = 1 << 23
private let rightOption = option | 0x40, leftOption = option | 0x20

// MARK: names and saving

@Test func theDefaultShortcutIsRightOption() {
    #expect(TalkShortcut.standard == .single(.rightOption))
    #expect(TalkShortcut.standard.name == "right Option")
    #expect(TalkShortcut.standard.short == "right ⌥")
    #expect(HUDState(status: "Listening", listening: true).hint == "Release right ⌥ to send")
}

@Test func shortcutsAreNamedInMacOrder() {
    let s = TalkShortcut.key(49, [.command, .shift, .option, .control])
    #expect(s.name == "Control+Option+Shift+Command+Space")
    #expect(s.short == "⌃⌥⇧⌘Space")
    #expect(TalkShortcut.key(96, []).name == "F5")
    #expect(TalkShortcut.single(.globe).short == "fn 🌐")
    #expect(HUDState(status: "Listening", listening: true, talkKey: TalkShortcut.key(49, .control).short).hint == "Release ⌃Space to send")
}

@Test func keysAreNamedAsOnTheOwnersKeyboard() {
    #expect(TalkShortcut.label(12, typed: "a") == "A")          // French layout
    #expect(TalkShortcut.label(12, typed: nil) == "Q")
    #expect(TalkShortcut.label(12, typed: "") == "Q")           // a dead key types nothing
    #expect(TalkShortcut.label(49, typed: " ") == "Space")
    #expect(TalkShortcut.label(96, typed: "\u{F708}") == "F5")
    #expect(TalkShortcut.label(200, typed: "\u{F739}") == "Key 200")
    #expect(TalkShortcut.label(41, typed: ":") == ":")
}

@Test func shortcutsSurviveSaving() {
    let all = TalkShortcut.singles + TalkShortcut.combinations + TalkShortcut.functions + [.key(41, [.control, .option], typed: ":")]
    for s in all { #expect(TalkShortcut(saved: s.saved) == s) }
    #expect(Set(all.map(\.saved)).count == all.count)
}

@Test func damagedOrForbiddenSavedShortcutsAreDropped() {
    for text in ["", "leftOption", "key", "key:49", "key:x:1:Space", "key:49:99:Space", "key:49:-1:Space", "key:49:1:", "key:99999:1:A", "key:8:8:C", "key:0:0:A"] {
        #expect(TalkShortcut(saved: text) == nil, "\(text)")
    }
}

@Test func usageDataNeverHoldsTheKeys() {
    #expect(TalkShortcut.standard.kind == "rightoption")
    #expect(TalkShortcut.key(40, [.control, .option]).kind == "combination")
    #expect(TalkShortcut.key(96, []).kind == "functionkey")
}

@Test func aNewLayoutKeepsTheSameKeys() {
    #expect(TalkShortcut.key(12, .control, typed: "a").matches(.key(12, .control, typed: "q")))
    #expect(!TalkShortcut.key(12, .control).matches(.key(12, .option)))
    #expect(!TalkShortcut.key(12, .control).matches(.standard))
}

// MARK: what is refused

@Test func readyMadeShortcutsAreAllAllowed() {
    for s in TalkShortcut.singles + TalkShortcut.combinations + TalkShortcut.functions { #expect(s.refusal == nil, "\(s.name)") }
    #expect(TalkShortcut.functions.map(\.name) == (1...20).map { "F\($0)" })
}

@Test func plainKeysAreRefused() {
    // letter, digit, Space, Return, Tab, Escape, Delete, Forward Delete, arrows
    for code: UInt16 in [0, 18, 49, 36, 48, 53, 51, 117, 123, 124, 125, 126] {
        #expect(TalkShortcut.key(code, []).refusal != nil, "\(code)")
        #expect(TalkShortcut.key(code, .shift).refusal != nil, "shift \(code)")
    }
}

@Test func commonShortcutsAreRefusedWithOneLine() {
    let refused: [(UInt16, TalkShortcut.Modifiers)] = [
        (8, .command), (9, .command), (7, .command), (6, .command), (0, .command), (12, .command), (13, .command), (1, .command), (48, .command), (49, .command), (38, .command), (18, .command),
        (6, [.command, .shift]), (48, [.command, .shift]), (20, [.command, .shift]), (12, [.command, .shift]), (48, .control), (48, [.control, .shift]), (8, .control), (124, .control),
        (123, .option), (123, [.command, .shift]), (51, .option), (53, [.command, .option]), (12, [.control, .command]), (49, [.control, .command]), (36, .option), (2, [.option, .command]),
    ]
    for (code, m) in refused {
        let s = TalkShortcut.key(code, m)
        #expect(s.refusal != nil, "\(s.name)")
        #expect(s.refusal?.contains("\n") == false && (s.refusal?.count ?? 0) < 90, "\(s.refusal ?? "")")
    }
    #expect(TalkShortcut.key(8, .command).refusal == "Command+C copies. Add Control or Option.")
}

@Test func otherLayoutsGetTheSameRefusals() {
    #expect(TalkShortcut.key(8, .command, typed: "с").refusal == "Command+С copies. Add Control or Option.")   // Cyrillic
    #expect(TalkShortcut.key(6, [.command, .shift], typed: "y").refusal != nil)                                 // German: the US Z key
}

@Test func usefulCombinationsAreAllowed() {
    for (code, m) in [(49, .control), (49, .option), (40, [.control, .option]), (124, [.control, .option]), (8, [.command, .control]), (96, .command), (50, .control)] as [(UInt16, TalkShortcut.Modifiers)] {
        #expect(TalkShortcut.key(code, m).refusal == nil, "\(TalkShortcut.key(code, m).name)")
    }
}

// MARK: reading modifier flags

@Test func rightAndLeftModifiersAreToldApart() {
    #expect(TalkShortcut.isDown(61, flags: rightOption))
    #expect(!TalkShortcut.isDown(61, flags: leftOption))              // right came up, left is still held
    #expect(TalkShortcut.isDown(61, flags: rightOption | leftOption))
    #expect(TalkShortcut.isDown(61, flags: option))                   // a remote screen that leaves the side out
    #expect(!TalkShortcut.isDown(61, flags: 0x100))
    #expect(TalkShortcut.isDown(54, flags: command | 0x10) && !TalkShortcut.isDown(54, flags: command | 0x08))
    #expect(TalkShortcut.isDown(62, flags: control | 0x2000) && !TalkShortcut.isDown(62, flags: control | 0x01))
    #expect(TalkShortcut.isDown(63, flags: fn) && !TalkShortcut.isDown(63, flags: 0))
}

// MARK: press and release

@Test func holdingTalksAndLettingGoSends() {
    var p = TalkPress()
    #expect(p.down(at: 10) == .start)
    #expect(p.up(at: 12) == .stop)
    // A long hold is no tap, so a quick press after it starts a new talk.
    #expect(p.down(at: 12.1) == .start)
}

@Test func twoQuickTapsSwitchHandsFree() {
    var p = TalkPress()
    #expect([p.down(at: 10), p.up(at: 10.1), p.down(at: 10.3), p.up(at: 10.4)] == [.start, .stop, .toggleHandsFree, .none])
    // The third tap is a new talk, not another switch.
    #expect(p.down(at: 10.5) == .start)
    var slow = TalkPress()
    #expect([slow.down(at: 10), slow.up(at: 10.1), slow.down(at: 10.6)] == [.start, .stop, .start])
}

@Test func aPressRightAfterTheMacStartedIsNoDoubleTap() {
    var p = TalkPress()
    #expect(p.down(at: 0.2) == .start)
}

@Test func keyRepeatDoesNothing() {
    var p = TalkPress()
    #expect(p.down(at: 10) == .start)
    for n in 1...50 { #expect(p.down(at: 10 + Double(n) * 0.03) == .none) }
    #expect(p.up(at: 12) == .stop)
    // The second tap held down keeps repeating. It must not start a talk.
    var q = TalkPress()
    #expect([q.down(at: 10), q.up(at: 10.1), q.down(at: 10.2), q.down(at: 10.7), q.down(at: 10.75), q.up(at: 11)] == [.start, .stop, .toggleHandsFree, .none, .none, .none])
}

@Test func eitherKeyMayComeUpFirst() {
    var p = TalkPress()
    // Control comes up, then Space. Only the first ends the talk, and it still counts as a tap.
    #expect([p.down(at: 10), p.up(at: 10.1), p.up(at: 10.15), p.down(at: 10.3)] == [.start, .stop, .none, .toggleHandsFree])
}

@Test func aLostReleaseEndsTheTalk() {
    var p = TalkPress()
    #expect(p.down(at: 10) == .start)
    #expect(p.look(held: true, at: 10.25) == .none)
    #expect(p.look(held: false, at: 10.5) == .none)      // one odd look is not enough
    #expect(p.look(held: true, at: 10.75) == .none)
    #expect(p.look(held: false, at: 11) == .none)
    #expect(p.look(held: false, at: 11.25) == .stop)
    #expect(p.look(held: false, at: 11.5) == .none)
    #expect(p.up(at: 11.6) == .none)                     // a late release
    #expect(p.down(at: 11.7) == .start)
}

@Test func aLostReleaseIsNeverHalfADoubleTap() {
    var p = TalkPress()
    #expect([p.down(at: 10), p.look(held: false, at: 10.1), p.look(held: false, at: 10.2), p.down(at: 10.3)] == [.start, .none, .stop, .start])
}

@Test func changingTheShortcutEndsTheTalkOnce() {
    var p = TalkPress()
    #expect(p.reset() == .none)
    #expect(p.down(at: 10) == .start)
    #expect(p.reset() == .stop)
    #expect(p.up(at: 10.1) == .none)
    #expect(p.down(at: 10.2) == .start)
}

@Test func theKeysJustRecordedDoNotStartATalk() {
    var p = TalkPress()
    p.ignoreUntilUp()
    #expect([p.down(at: 10), p.down(at: 10.5), p.up(at: 11), p.down(at: 11.1)] == [.none, .none, .none, .start])
}

@Test func osmoDivesOwnPressStartsNothing() {
    var p = TalkPress()
    p.ourOwnPress(at: 10)
    #expect([p.down(at: 10.01), p.up(at: 10.02), p.down(at: 10.4)] == [.none, .none, .start])
    // While the owner holds the same keys, its release does not end their talk.
    p.ourOwnPress(at: 11)
    #expect(p.down(at: 11.01) == .none)
    #expect(p.up(at: 11.02) == .none)
    #expect(p.up(at: 12) == .stop)
}

// MARK: recording

@Test func recordingTakesAKeyWithModifiers() {
    var r = ShortcutRecorder()
    #expect(r.modifier(59, flags: control | 0x01) == .holding("⌃"))
    #expect(r.modifier(58, flags: control | leftOption | 0x01) == .holding("⌃⌥"))
    #expect(r.key(49, flags: control | leftOption, typed: " ") == .done(.key(49, [.control, .option])))
}

@Test func recordingTakesOneModifierWhenItComesUp() {
    for (code, flags, want) in [(61, rightOption, .rightOption), (54, command | 0x10, .rightCommand), (62, control | 0x2000, .rightControl), (63, fn, .globe)] as [(UInt16, UInt, TalkShortcut.Single)] {
        var r = ShortcutRecorder()
        guard case .holding = r.modifier(code, flags: flags) else { Issue.record("\(want) was not held"); continue }
        #expect(r.modifier(code, flags: 0) == .done(.single(want)))
    }
}

@Test func recordingRefusesAndGoesOn() {
    var r = ShortcutRecorder()
    _ = r.modifier(55, flags: command | 0x08)
    #expect(r.key(8, flags: command | 0x08, typed: "c") == .refused("Command+C copies. Add Control or Option."))
    // Letting go of Command after that is not a choice of its own.
    #expect(r.modifier(55, flags: 0) == .holding(""))
    guard case .refused = r.key(0, flags: 0, typed: "a") else { Issue.record("a plain letter was taken"); return }
    guard case .refused = r.modifier(57, flags: 1 << 16) else { Issue.record("Caps Lock was taken"); return }
    _ = r.modifier(57, flags: 0)
    for left in [(58, leftOption), (56, shift | 0x02)] as [(UInt16, UInt)] {
        _ = r.modifier(left.0, flags: left.1)
        guard case .refused = r.modifier(left.0, flags: 0) else { Issue.record("\(left.0) was taken"); return }
    }
    _ = r.modifier(61, flags: rightOption); _ = r.modifier(62, flags: rightOption | control | 0x2000); _ = r.modifier(61, flags: control | 0x2000)
    guard case .refused = r.modifier(62, flags: 0) else { Issue.record("two modifiers were taken"); return }
    #expect(r.key(96, flags: fn, typed: "\u{F708}") == .done(.key(96, [])))
}

@Test func escapeCancelsRecording() {
    var r = ShortcutRecorder()
    #expect(r.key(53, flags: 0, typed: "\u{1B}") == .cancel)
    guard case .refused = r.key(53, flags: control, typed: "\u{1B}") else { Issue.record("Control+Escape was taken"); return }
}
