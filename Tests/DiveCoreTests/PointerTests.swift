import CoreGraphics
import Foundation
import Testing
@testable import DiveCore

private let report = Target(role: "row", label: "report.pdf"), projects = Target(role: "row", label: "Projects"), unnamed = Target(role: "button", label: "")
private let finder = "com.apple.finder"

@Test func readsRightAndDoubleClicks() {
    #expect(Step.parse("rightclick 3 \"report.pdf\"") == .press(3, .right) && Step.parse("doubleclick 3") == .press(3, .double))
    #expect(Step.parse("rightclick 0 \"report.pdf\"") == .press(0, .right) && Step.later("rightclick 0 \"report.pdf\"") == "report.pdf" && Step.later("doubleclick 0 \"Projects\"") == "Projects")
    for bad in ["rightclick", "rightclick 0", "doubleclick three", "rightclick 3 report", "tripleclick 3"] { #expect(Step.parse(bad) == nil, "\(bad)") }
}

@Test func readsDrags() {
    #expect(Step.parse("drag 1 \"report.pdf\" to 2 \"Projects\"") == .drag(1, 2))
    #expect(Step.parse("drag 1 \"a \\\"b\\\" to 9 c\" to 2 \"Projects\"") == .drag(1, 2))
    for bad in ["drag 1 to 2", "drag 1 \"a\"", "drag 1 \"a\" to 1 \"a\"", "drag 0 \"a\" to 2 \"b\"", "drag 1 \"a\" to 0 \"b\"", "drag 1 \"a\" 2 \"b\"", "drag \"a\" to \"b\"", "drag 1 \"a\" to 2 \"b\" now"] {
        #expect(Step.parse(bad) == nil, "\(bad)")
    }
}

@Test func bothEndsOfADragNeedTheirNames() {
    let list = [report, projects, unnamed]
    func wrong(_ line: String) -> Int? { Step.parse(line).flatMap { Step.misnamed(line, $0, among: list) } }
    #expect(wrong("drag 1 \"report.pdf\" to 2 \"Projects\"") == nil && wrong("drag 1 \"row report.pdf\" to 3 \"\"") == nil)
    #expect(wrong("drag 1 \"Projects\" to 2 \"Projects\"") == 1 && wrong("drag 1 \"report.pdf\" to 2 \"Trash\"") == 2)
    #expect(wrong("rightclick 1 \"report.pdf\"") == nil && wrong("rightclick 1 \"Projects\"") == 1 && wrong("doubleclick 2") == 2 && wrong("click 1 \"Projects\"") == 1)
}

@Test func aDragAlwaysAsksAndShowsBothEnds() {
    #expect(Safety.checkDrag(report, to: projects) == .confirm("Drag “report.pdf” to “Projects”?"))
    #expect(Safety.checkDrag(report, to: unnamed) == .confirm("Drag “report.pdf” to a button with no name?"))
    #expect(Safety.check(.drag(1, 2), target: report, focus: nil, bundle: finder) != .allow)
    #expect(Safety.drags(report) && !Safety.drags(Target(role: "password", label: "Password")) && !Safety.drags(Target(role: "menuitem", label: "Copy")))
}

@Test func aRightClickOnlyOpensAMenu() {
    func go(_ t: Target?, _ bundle: String = finder) -> Verdict { Safety.check(.press(1, .right), target: t, focus: nil, bundle: bundle) }
    #expect(go(report) == .allow && go(Target(role: "button", label: "Delete")) == .allow)
    #expect(go(unnamed) != .allow && go(nil) != .allow && go(report, "com.apple.Terminal") != .allow)
    // The items of that menu are ordinary clicks, with the ordinary rules.
    func item(_ name: String) -> Verdict { Safety.check(.click(1), target: Target(role: "menuitem", label: name), focus: nil, bundle: finder) }
    #expect(item("Move to Trash") != .allow && item("Rename") == .allow)
}

@Test func aDoubleClickInFinderOpensOnlyWhatTheOwnerNamed() {
    func go(_ name: String, _ words: String, _ bundle: String = finder) -> Verdict { Safety.checkDouble(Target(role: "row", label: name), bundle: bundle, request: words) }
    #expect(go("Projects", "double click Projects") == .allow && go("report.pdf", "double click the report") == .allow)
    #expect(go("Projects", "open the newest thing here") != .allow)
    for name in ["setup.pkg", "run.command", "Terminal", "deploy.sh", "Tool.app"] { #expect(go(name, "double click \(name)") != .allow, "\(name)") }
    #expect(go("Anna Lee", "open that chat", "com.apple.MobileSMS") == .allow && go("Send", "double click Send", "com.apple.mail") != .allow)
}

@Test func routesPointerCommands() {
    var r = Router()
    #expect(r.match("Right click Downloads.", now: 0) == .pressLabel("Downloads", .right) && r.match("double-click on Projects", now: 0) == .pressLabel("Projects", .double))
    for said in ["right click", "right-click here", "Right click on this"] { #expect(r.match(said, now: 0) == .clickPointer(count: 1, right: true), "\(said)") }
    #expect(r.match("double click that", now: 0) == .clickPointer(count: 2, right: false))
    #expect(r.match("click Save", now: 0) == .clickLabel("Save") && r.match("drag report.pdf into Projects", now: 0) == nil)
}

@Test func aDragMovesLikeAHand() {
    let from = CGPoint(x: 100, y: 100), to = CGPoint(x: 700, y: 400), path = DragPath.points(from, to)
    #expect(path.last == to && (18...60).contains(path.count) && path[0] != from)
    let steps = zip([from] + path, path).map { hypot($1.x - $0.x, $1.y - $0.y) }
    #expect(steps[0] < steps[path.count / 2] && zip(path, path.dropFirst()).allSatisfy { $0.x < $1.x })
    #expect(DragPath.points(from, from).allSatisfy { $0 == from })
}
