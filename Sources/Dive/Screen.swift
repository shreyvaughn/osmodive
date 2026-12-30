import AppKit
import ApplicationServices
import DiveCore

struct Item: @unchecked Sendable {
    let target: Target
    let element: AXUIElement
    /// The place in the same list of the row it sits in.
    var row: Int?
}

struct Shot: @unchecked Sendable {
    let pid: pid_t
    let app, bundle: String
    let window: CGRect
    let items: [Item]
    let complete: Bool
    let ms: Double
    /// The window it was read from.
    var win: Win?
    var targets: [Target] { items.map(\.target) }
    var rows: [Int?] { items.map(\.row) }
    /// False when only the menu bar and the window's own buttons answered.
    var hasPage: Bool { items.contains { $0.target.role != "menu" && $0.target.role != "window button" } }
}

/// One window of an app, so two requests can work in two windows of the same browser.
struct Win: @unchecked Sendable {
    let element: AXUIElement
    static func == (a: Win, b: Win) -> Bool { CFEqual(a.element, b.element) }
}

struct Front: Sendable {
    let pid: pid_t
    let name, bundle: String
    var window: Win?
    /// Without a known window, the whole app counts.
    func same(_ o: Front) -> Bool { pid == o.pid && (window == nil || o.window == nil || window! == o.window!) }
    @MainActor static func current() -> Front? {
        guard let a = NSWorkspace.shared.frontmostApplication, a.processIdentifier != getpid() else { return nil }
        return Front(pid: a.processIdentifier, name: a.localizedName ?? "App", bundle: a.bundleIdentifier ?? "")
    }
}

extension Front {
    /// The app whose window is nearest the top, apart from Dive. Window owners only, no titles.
    @MainActor static func behind() -> NSRunningApplication? {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.lazy.filter { $0[kCGWindowLayer as String] as? Int == 0 }
            .compactMap { ($0[kCGWindowOwnerPID as String] as? pid_t).flatMap(NSRunningApplication.init(processIdentifier:)) }
            .first { $0.processIdentifier != getpid() && $0.activationPolicy == .regular }
    }
}

/// Reads the front window through Accessibility. All calls leave the main thread.
actor Screen {
    private static let keys = [kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXEnabledAttribute,
                               kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute, kAXPlaceholderValueAttribute, kAXHelpAttribute]
    private static let kinds: [String: String] = [
        kAXButtonRole: "button", kAXCheckBoxRole: "checkbox", kAXRadioButtonRole: "radio", "AXLink": "link",
        kAXPopUpButtonRole: "popup", kAXMenuButtonRole: "menu", kAXMenuItemRole: "menuitem", kAXMenuBarItemRole: "menu",
        kAXTextFieldRole: "field", kAXTextAreaRole: "textarea", kAXComboBoxRole: "field", kAXRowRole: "row",
        kAXDisclosureTriangleRole: "disclosure",
    ]
    private let system = AXUIElementCreateSystemWide()

    /// The menu a right click opened, as long as it shows. Long lists are read by their rows only, so a scan would miss it there.
    private var menu: (pid: pid_t, node: AXUIElement)?

    init() { AXUIElementSetMessagingTimeout(system, 0.25) }

    /// A control's kind in the list. Files on the desktop and in Finder's icon view are pictures with a name.
    private static func kind(_ role: String, _ v: [AnyObject?], finder: Bool) -> String? {
        if let known = kinds[role] { return known }
        if (v[1] as? String)?.hasPrefix("AXNotificationCenter") == true { return "notification" }
        let named = [v[2], v[3]].contains { ($0 as? String)?.trimmed.isEmpty == false }
        return finder && role == kAXImageRole && named ? "file" : nil
    }

    /// Finds the menu that just opened at a click, whichever way it hangs. True once it is there.
    func openMenu(by point: CGPoint, pid: pid_t) -> Bool {
        for (x, y) in [(14.0, 14.0), (14.0, -14.0), (-14.0, 14.0), (-14.0, -14.0)] {
            if let found = menuNode(at: CGPoint(x: point.x + x, y: point.y + y), pid) { menu = (pid, found); return true }
        }
        return false
    }

    /// Whether the menu of the last right click still shows.
    func menuOpen(_ pid: pid_t) -> Bool {
        guard let m = menu, m.pid == pid else { return false }
        if let box = rect(read(m.node, [kAXPositionAttribute, kAXSizeAttribute]), 0), box.width > 2, box.height > 2 {
            for y in [box.minY + 12, box.midY, box.maxY - 12] {
                if let found = menuNode(at: CGPoint(x: box.minX + 14, y: y), pid), CFEqual(found, m.node) { return true }
            }
        }
        menu = nil
        return false
    }

    /// Whether a control sits in that menu or in one that opened from it.
    func inMenu(_ node: AXUIElement, _ pid: pid_t) -> Bool {
        guard menuOpen(pid), let m = menu else { return false }
        var walk = node
        for _ in 0..<8 {
            if CFEqual(walk, m.node) { return true }
            guard let up = element(walk, kAXParentAttribute) else { return false }
            walk = up
        }
        return false
    }

    private func menuNode(at point: CGPoint, _ pid: pid_t) -> AXUIElement? {
        var found: AXUIElement?, owner: pid_t = 0
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &found) == .success, var walk = found,
              AXUIElementGetPid(walk, &owner) == .success, owner == pid else { return nil }
        for _ in 0..<6 {
            if copy(walk, kAXRoleAttribute) as? String == kAXMenuRole { return walk }
            guard let up = element(walk, kAXParentAttribute) else { return nil }
            walk = up
        }
        return nil
    }

    /// Where to hold a control. The empty part of a list row selects instead of dragging, so a row is held by its icon or its name.
    func grip(_ node: AXUIElement, _ target: Target) -> CGPoint {
        let box = target.rect, middle = CGPoint(x: box.midX, y: box.midY)
        // The name of a file stands below its picture.
        if target.role == "file" { return CGPoint(x: box.midX, y: box.minY + box.height * 0.4) }
        guard target.role == "row" else { return middle }
        // A button or link in the row would do something of its own.
        let own: Set<String> = [kAXButtonRole, kAXCheckBoxRole, kAXMenuButtonRole, kAXPopUpButtonRole, kAXDisclosureTriangleRole, "AXLink"]
        var queue = children(node), i = 0, name: CGPoint?
        while i < queue.count, i < 40 {
            let v = read(queue[i], [kAXRoleAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute])
            i += 1
            guard let role = v[0] as? String, !own.contains(role) else { continue }
            if let r = rect(v, 1), r.width > 2, r.height > 2, box.contains(CGPoint(x: r.midX, y: r.midY)) {
                if role == kAXImageRole { return CGPoint(x: r.midX, y: r.midY) }
                if name == nil, role == kAXStaticTextRole || role == kAXTextFieldRole { name = CGPoint(x: r.minX + min(r.width / 2, 14), y: r.midY) }
            }
            queue += (v[3] as? [AXUIElement] ?? []).prefix(20)
        }
        return name ?? middle
    }

    static func isBrowser(_ bundle: String) -> Bool {
        bundle.range(of: #"^(com\.brave\.Browser|com\.google\.Chrome|org\.chromium|com\.microsoft\.edgemac|com\.vivaldi|com\.operasoftware|company\.thebrowser|ai\.perplexity\.comet)"#, options: .regularExpression) != nil
    }

    /// Browsers and Electron apps build their control list only when asked, each with its own switch.
    func prepare(_ pid: pid_t, _ bundle: String, force: Bool = false) {
        if force || Self.isBrowser(bundle) || bundle == "com.spotify.client" {
            AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
            return
        }
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), "AXManualAccessibility" as CFString, kCFBooleanTrue)
    }

    /// The window the owner would type into.
    func focused(_ pid: pid_t) -> Win? { element(AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute).map(Win.init) }

    /// The ordinary windows of an app, without the helper windows macOS lists beside them.
    func windows(_ pid: pid_t) -> [Win] {
        (copy(AXUIElementCreateApplication(pid), kAXWindowsAttribute) as? [AXUIElement] ?? [])
            .filter { copy($0, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole }.map(Win.init)
    }

    /// Test mode only: presses the close button of a window the test opened.
    func close(_ w: Win) { if let b = element(w.element, kAXCloseButtonAttribute) { AXUIElementPerformAction(b, kAXPressAction as CFString) } }

    func exists(_ front: Front) -> Bool { front.window.map { copy($0.element, kAXRoleAttribute) != nil } ?? false }

    /// Brings one window to the front, also over another window of the same app.
    func raise(_ front: Front) {
        if let w = front.window?.element {
            AXUIElementSetAttributeValue(w, kAXMainAttribute as CFString, kCFBooleanTrue)
            AXUIElementPerformAction(w, kAXRaiseAction as CFString)
        }
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(front.pid), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    }

    /// The window this request works in, or the app's own choice when that window is gone.
    private func window(_ front: Front) -> AXUIElement? {
        if let w = front.window?.element, copy(w, kAXRoleAttribute) != nil { return w }
        return Self.main(of: AXUIElementCreateApplication(front.pid), self)
    }

    /// Notification Center has windows but never a main one.
    /// The window of an app at a place the window list gave. Nil when two windows share that place.
    func window(_ pid: pid_t, at place: CGRect) -> Win? {
        let found = (copy(AXUIElementCreateApplication(pid), kAXWindowsAttribute) as? [AXUIElement] ?? []).filter { w in
            guard let r = rect(read(w, [kAXPositionAttribute, kAXSizeAttribute]), 0) else { return false }
            return abs(r.minX - place.minX) < 4 && abs(r.minY - place.minY) < 4 && abs(r.width - place.width) < 4 && abs(r.height - place.height) < 4
        }
        return found.count == 1 ? Win(element: found[0]) : nil
    }

    /// Test mode only.
    func move(_ w: Win, to point: CGPoint) { var p = point; if let v = AXValueCreate(.cgPoint, &p) { AXUIElementSetAttributeValue(w.element, kAXPositionAttribute as CFString, v) } }

    func place(_ w: Win) -> CGRect? { rect(read(w.element, [kAXPositionAttribute, kAXSizeAttribute]), 0) }

    /// The program that would get a click here.
    func owner(_ point: CGPoint) -> pid_t? {
        var found: AXUIElement?, pid: pid_t = 0
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &found) == .success, let found, AXUIElementGetPid(found, &pid) == .success else { return nil }
        return pid
    }

    private static func main(of app: AXUIElement, _ s: isolated Screen) -> AXUIElement? {
        s.element(app, kAXFocusedWindowAttribute) ?? s.element(app, kAXMainWindowAttribute) ?? s.center(app)
    }

    /// The notifications window. Desktop widgets belong to the same program.
    private func center(_ app: AXUIElement) -> AXUIElement? {
        let all = copy(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
        return all.first { copy($0, kAXTitleAttribute) as? String == "Notification Center" } ?? all.first
    }

    /// How many parts the notifications window has. A banner has few, the open list has more.
    func parts(_ pid: pid_t) -> Int {
        guard let window = center(AXUIElementCreateApplication(pid)) else { return 0 }
        var queue = [window], i = 0
        while i < queue.count, i < 400 { queue += children(queue[i]).prefix(60); i += 1 }
        return i
    }

    /// Presses the clock in the menu bar, which opens Notification Center.
    func pressClock() -> Bool {
        for app in NSWorkspace.shared.runningApplications where ["com.apple.controlcenter", "com.apple.systemuiserver", "com.apple.notificationcenterui"].contains(app.bundleIdentifier ?? "") {
            guard let bar = element(AXUIElementCreateApplication(app.processIdentifier), "AXExtrasMenuBar") else { continue }
            if let clock = children(bar).first(where: { (copy($0, kAXIdentifierAttribute) as? String)?.lowercased().contains("clock") == true }) { return press(clock) }
        }
        return false
    }

    /// Where things are in the window. It changes when the page moves, and says nothing about the content.
    func layout(_ pid: pid_t) -> Int? { layout(Front(pid: pid, name: "", bundle: "")) }
    func layout(_ front: Front) -> Int? {
        guard let window = window(front) else { return nil }
        let deadline = ContinuousClock.now + .milliseconds(120)
        var queue = [window], i = 0, hash = Hasher()
        while i < queue.count, i < 500, .now < deadline {
            let v = read(queue[i], [kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute])
            i += 1
            if let r = rect(v, 0) { hash.combine(Int(r.minX)); hash.combine(Int(r.minY)) }
            queue += (v[2] as? [AXUIElement] ?? []).prefix(60)
        }
        return i > 3 ? hash.finalize() : nil
    }

    func scan(_ front: Front, budget: Duration = .milliseconds(300)) -> Shot? {
        let began = ContinuousClock.now, deadline = began + budget
        let app = AXUIElementCreateApplication(front.pid)
        guard let window = window(front) else { return nil }
        let frame = rect(read(window, [kAXPositionAttribute, kAXSizeAttribute]), 0) ?? .infinite
        var queue: [(AXUIElement, Bool, Int?)] = [(window, true, nil)]
        // An open context menu comes first: it is what the next step is about.
        let hanging = menuOpen(front.pid) ? menu?.node : nil
        if let hanging { queue.insert((hanging, false, nil), at: 0) }
        let finder = front.bundle == "com.apple.finder"
        if let bar = element(app, kAXMenuBarAttribute) {
            for item in children(bar).dropFirst() {
                queue.append((item, false, nil))
                // An open menu hangs below its selected title.
                if (copy(item, kAXSelectedAttribute) as? Bool) == true { queue += children(item).map { ($0, false, nil) } }
            }
        }
        var items: [Item] = [], index = 0
        while index < queue.count, index < 3000, items.count < 260, .now < deadline {
            let (node, inWindow, outer) = queue[index]
            var row = outer
            index += 1
            let v = read(node, Self.keys)
            guard let role = v[0] as? String else { continue }
            if let hanging, index > 1, role == kAXMenuRole, CFEqual(node, hanging) { continue }
            let box = rect(v, 5)
            if inWindow, index > 1, let box, box.width > 0, box.height > 0, !box.intersects(frame), role != kAXMenuRole, role != kAXSheetRole { continue }
            // The picture in a list row is part of that row, and the one in a button is part of the button.
            var kind = Self.kind(role, v, finder: finder)
            if kind == "file" {
                let parent = element(node, kAXParentAttribute)
                if row != nil || parent.flatMap({ copy($0, kAXRoleAttribute) as? String }) == kAXButtonRole { kind = nil }
            }
            if let kind, let box, box.width > 2, box.height > 2, (v[4] as? Bool) != false {
                items.append(Item(target: target(node, role: role, kind: kind, values: v, box: box), element: node, row: row))
                if kind == "row" { row = items.count - 1 }
            }
            if role == kAXMenuBarItemRole || role == kAXStaticTextRole || role == kAXTextFieldRole || role == kAXTextAreaRole { continue }
            if role == kAXTableRole || role == kAXOutlineRole, let rows = copy(node, kAXVisibleRowsAttribute) as? [AXUIElement], !rows.isEmpty {
                queue += rows.prefix(200).map { ($0, inWindow, row) }
            } else if let kids = v[7] as? [AXUIElement] {
                queue += kids.prefix(400).map { ($0, inWindow && role != kAXMenuRole, row) }
            }
        }
        let took = began.duration(to: .now)
        return Shot(pid: front.pid, app: front.name, bundle: front.bundle, window: frame, items: items,
                    complete: index == queue.count, ms: took.ms, win: Win(element: window))
    }

    /// The app that gets the keys right now, straight from macOS. The usual list of running apps can be a moment behind.
    func typing() -> pid_t? {
        guard let app = element(system, kAXFocusedApplicationAttribute) else { return nil }
        var pid: pid_t = 0
        return AXUIElementGetPid(app, &pid) == .success ? pid : nil
    }

    func focus(_ pid: pid_t) -> Target? {
        guard let node = element(AXUIElementCreateApplication(pid), kAXFocusedUIElementAttribute) else { return nil }
        return current(node)
    }

    /// The same control read again, so a stale or renamed control never gets a click.
    func current(_ node: AXUIElement) -> Target? {
        let v = read(node, Self.keys)
        guard let role = v[0] as? String else { return nil }
        var pid: pid_t = 0
        let finder = role == kAXImageRole && AXUIElementGetPid(node, &pid) == .success && NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.apple.finder"
        return target(node, role: role, kind: Self.kind(role, v, finder: finder) ?? role, values: v, box: rect(v, 5) ?? .zero)
    }

    enum Hit { case clear, covered, otherApp }
    func hit(_ node: AXUIElement, at point: CGPoint, pid: pid_t) -> Hit {
        var found: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &found) == .success, var walk = found else { return .covered }
        var owner: pid_t = 0
        AXUIElementGetPid(walk, &owner)
        if owner == getpid() { return .covered }
        guard owner == pid else { return .otherApp }
        for _ in 0..<12 {
            if CFEqual(walk, node) { return .clear }
            guard let up = element(walk, kAXParentAttribute) else { break }
            walk = up
        }
        return .covered
    }

    /// What is under a point: a control the owner can use, and the words there. Never what is inside a text field.
    func under(_ point: CGPoint, pid: pid_t) -> (item: Item?, text: String)? {
        var found: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &found) == .success, var walk = found else { return nil }
        var owner: pid_t = 0
        AXUIElementGetPid(walk, &owner)
        guard owner == pid else { return nil }
        var text = "", item: Item?
        for _ in 0..<6 {
            let v = read(walk, Self.keys)
            guard let role = v[0] as? String, role != kAXWindowRole, role != "AXWebArea" else { break }
            let typed = [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role)
            if text.isEmpty, !typed {
                let own = role == kAXStaticTextRole ? copy(walk, kAXValueAttribute) as? String : nil
                text = [own, v[2] as? String, v[3] as? String].lazy.compactMap { $0?.trimmed }.first { !$0.isEmpty } ?? ""
            }
            if let kind = Self.kinds[role], let box = rect(v, 5), box.width > 2, box.height > 2 {
                item = Item(target: target(walk, role: role, kind: kind, values: v, box: box), element: walk); break
            }
            guard let up = element(walk, kAXParentAttribute) else { break }
            walk = up
        }
        return item == nil && text.isEmpty ? nil : (item, String(text.prefix(300)))
    }

    func title(_ pid: pid_t) -> String {
        element(AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute).flatMap { copy($0, kAXTitleAttribute) as? String } ?? ""
    }

    func title(_ front: Front) -> String { window(front).flatMap { copy($0, kAXTitleAttribute) as? String } ?? "" }

    /// The cursor is in a search field that still holds an earlier search.
    func oldSearch(_ pid: pid_t) -> Bool {
        guard let node = element(AXUIElementCreateApplication(pid), kAXFocusedUIElementAttribute), copy(node, kAXSubroleAttribute) as? String == kAXSearchFieldSubrole else { return false }
        return (copy(node, kAXValueAttribute) as? String)?.isEmpty == false
    }

    /// The text fields of the front window with what they hold, for the question before a send.
    func fields(_ pid: pid_t) -> [(Target, String)] {
        guard let shot = scan(Front(pid: pid, name: "", bundle: "")) else { return [] }
        return shot.items.filter(\.target.isField).map { ($0.target, copy($0.element, kAXValueAttribute) as? String ?? "") }
    }

    /// Test mode only: what stands in the text fields of a window.
    func typed(_ pid: pid_t) -> [String] {
        guard let shot = scan(Front(pid: pid, name: "", bundle: "")) else { return [] }
        return shot.items.filter(\.target.isField).map { copy($0.element, kAXValueAttribute) as? String ?? "" }
    }

    /// Plain text shown in a window. Only the Calculator test uses it.
    func texts(_ pid: pid_t) -> [String] {
        guard let window = element(AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute) else { return [] }
        var queue = [window], out: [String] = [], i = 0
        while i < queue.count, i < 300 {
            if copy(queue[i], kAXRoleAttribute) as? String == kAXStaticTextRole, let t = copy(queue[i], kAXValueAttribute) as? String { out.append(t) }
            queue += children(queue[i]); i += 1
        }
        return out
    }

    /// What the window says, in reading order, for a request that needs an answer. Never text fields.
    func words(_ pid: pid_t) -> [String] { words(Front(pid: pid, name: "", bundle: "")) }
    func words(_ front: Front) -> [String] {
        let deadline = ContinuousClock.now + .milliseconds(500)
        guard let window = window(front) else { return [] }
        let frame = rect(read(window, [kAXPositionAttribute, kAXSizeAttribute]), 0) ?? .infinite
        var stack = [window], out: [String] = [], seen = Set<String>(), count = 0
        while let node = stack.popLast(), count < 2500, out.count < 90, .now < deadline {
            count += 1
            let v = read(node, [kAXRoleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute])
            guard let role = v[0] as? String, ![kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole, kAXMenuRole].contains(role) else { continue }
            if count > 1, let box = rect(v, 3), box.width > 0, box.height > 0, !box.intersects(frame) { continue }
            let value = role == kAXStaticTextRole || role == kAXValueIndicatorRole ? copy(node, kAXValueAttribute) as? String : nil
            for s in [value, v[1] as? String, v[2] as? String] { if let s = s?.trimmed, s.count > 1, seen.insert(s).inserted { out.append(s) } }
            stack += (v[5] as? [AXUIElement] ?? []).prefix(300).reversed()
        }
        return out
    }

    /// Test mode: the window's structure. Roles, text lengths and whether a fixed word is there, never the text.
    func outline(_ pid: pid_t) -> [String] {
        let app = AXUIElementCreateApplication(pid)
        guard let window = Self.main(of: app, self) else { return ["no window"] }
        var stack = [(window, 0)], out: [String] = []
        while let (node, depth) = stack.popLast(), out.count < 220 {
            let texts = [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXHelpAttribute].map { k in
                (copy(node, k) as? String).map { "\(k.dropFirst(2).prefix(1))\($0.count)\($0.lowercased().contains("airpods") ? "!" : "")\(["people", "devices", "items", "me", "no location found"].contains($0.lowercased()) ? "=" + $0 : "")" } ?? "" }.filter { !$0.isEmpty }
            let kids = children(node)
            out.append("\(String(repeating: " ", count: depth))\(copy(node, kAXRoleAttribute) as? String ?? "?") \(texts.joined(separator: " ")) kids\(kids.count) sel\(copy(node, kAXSelectedAttribute) as? Bool == true ? 1 : 0)")
            stack += kids.prefix(40).reversed().map { ($0, depth + 1) }
        }
        return out
    }

    /// Inspect mode: sets one flag and reports the answer plus the window's shape.
    func probe(_ pid: pid_t, flag: String?, on: Bool = true) -> [String: Any] {
        let app = AXUIElementCreateApplication(pid)
        var out: [String: Any] = [:]
        if let flag { out["set"] = AXUIElementSetAttributeValue(app, flag as CFString, on ? kCFBooleanTrue : kCFBooleanFalse).rawValue }
        out["focused"] = element(app, kAXFocusedWindowAttribute).map { "\(copy($0, kAXRoleAttribute) as? String ?? "?") \(copy($0, kAXSubroleAttribute) as? String ?? "?") kids \(children($0).count)" } ?? "none"
        out["appkids"] = children(app).map { "\(copy($0, kAXRoleAttribute) as? String ?? "?") kids \(children($0).count)" }
        for flag in ["AXManualAccessibility", "AXEnhancedUserInterface"] { out[flag] = (copy(app, flag) as? Bool).map { $0 ? "on" : "off" } ?? "none" }
        let windows = copy(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
        out["windows"] = windows.map { w in "\(copy(w, kAXSubroleAttribute) as? String ?? "?") kids \(children(w).count) \(children(w).map { copy($0, kAXRoleAttribute) as? String ?? "?" })" }
        return out
    }

    /// Inspect mode: where controls whose names hold these words sit, in the usual scan and in a walk with no limits.
    /// Writes only those names, cut to 40 characters, never the rest of the window. Reads only: it clicks and sets nothing.
    func find(_ words: String, _ front: Front) -> [String: Any] {
        let want = words.lowercased()
        var out: [String: Any] = ["words": String(words.prefix(40))]
        if let shot = scan(front) {
            out["scan"] = ["items": shot.items.count, "complete": shot.complete, "ms": Int(shot.ms),
                           "hits": shot.targets.enumerated().filter { $0.element.label.lowercased().contains(want) }.map { "\($0.offset + 1) \($0.element.role) \($0.element.label.prefix(40))" }] as [String: Any]
        }
        guard let window = window(front) else { out["deep"] = "no window"; return out }
        let frame = rect(read(window, [kAXPositionAttribute, kAXSizeAttribute]), 0) ?? .infinite
        let deadline = ContinuousClock.now + .seconds(5)
        var queue: [(AXUIElement, Int)] = [(window, 0)], i = 0, hits: [String] = []
        while i < queue.count, i < 50000, .now < deadline {
            let (node, depth) = queue[i]
            i += 1
            let v = read(node, Self.keys)
            let role = v[0] as? String ?? "?"
            let own = role == kAXStaticTextRole ? copy(node, kAXValueAttribute) as? String : nil
            if let name = [own, v[2] as? String, v[3] as? String, v[9] as? String].compactMap({ $0 }).first(where: { $0.lowercased().contains(want) }) {
                let seen = rect(v, 5).map { $0.intersects(frame) } ?? false
                hits.append("walk \(i) depth \(depth) \(role) \(v[1] as? String ?? "") kind \(Self.kinds[role] ?? "not listed") on screen \(seen): \(name.prefix(40))")
            }
            queue += (v[7] as? [AXUIElement] ?? []).map { ($0, depth + 1) }
        }
        out["deep"] = ["nodes": i, "complete": i == queue.count, "hits": Array(hits.prefix(40))] as [String: Any]
        return out
    }

    func press(_ node: AXUIElement) -> Bool { AXUIElementPerformAction(node, kAXPressAction as CFString) == .success }

    // MARK: reading

    private func target(_ node: AXUIElement, role: String, kind: String, values v: [AnyObject?], box: CGRect) -> Target {
        var kind = kind
        switch v[1] as? String {
        case kAXSecureTextFieldSubrole: kind = "password"
        case kAXSearchFieldSubrole: kind = "search"
        case "AXTabButton": kind = "tab"
        case kAXCloseButtonSubrole, kAXMinimizeButtonSubrole, kAXZoomButtonSubrole, "AXFullScreenButton": kind = "window button"
        default: break
        }
        let order = kind == "field" || kind == "textarea" || kind == "search" ? [2, 3, 8, 9] : [2, 3, 9]
        var label = order.lazy.compactMap { (v[$0] as? String)?.trimmed }.first { !$0.isEmpty } ?? ""
        // Never read what is written inside a text field.
        if label.isEmpty, !["field", "textarea", "search", "password"].contains(kind) {
            var left = 8
            label = text(inside: v[7] as? [AXUIElement] ?? [], left: &left)
        }
        let checked = kind == "checkbox" || kind == "radio" ? (copy(node, kAXValueAttribute) as? NSNumber).map { $0 != 0 } : nil
        return Target(role: kind, label: String(label.prefix(120)), checked: checked, rect: box)
    }

    private func text(inside nodes: [AXUIElement], left: inout Int) -> String {
        for node in nodes where left > 0 {
            left -= 1
            let v = read(node, [kAXRoleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXChildrenAttribute])
            let own = v[0] as? String == kAXStaticTextRole ? copy(node, kAXValueAttribute) as? String : nil
            for s in [own, v[1] as? String, v[2] as? String] { if let s = s?.trimmed, !s.isEmpty { return s } }
            let deeper = text(inside: v[3] as? [AXUIElement] ?? [], left: &left)
            if !deeper.isEmpty { return deeper }
        }
        return ""
    }

    private func read(_ node: AXUIElement, _ keys: [String]) -> [AnyObject?] {
        var out: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(node, keys as CFArray, [], &out) == .success,
              let values = out as? [AnyObject], values.count == keys.count else { return Array(repeating: nil, count: keys.count) }
        return values
    }
    private func copy(_ node: AXUIElement, _ key: String) -> AnyObject? {
        var out: CFTypeRef?
        return AXUIElementCopyAttributeValue(node, key as CFString, &out) == .success ? out : nil
    }
    private func element(_ node: AXUIElement, _ key: String) -> AXUIElement? {
        guard let v = copy(node, key), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }
    private func children(_ node: AXUIElement) -> [AXUIElement] { copy(node, kAXChildrenAttribute) as? [AXUIElement] ?? [] }
    private func rect(_ v: [AnyObject?], _ i: Int) -> CGRect? {
        guard let a = v[i], let b = v[i + 1], CFGetTypeID(a) == AXValueGetTypeID(), CFGetTypeID(b) == AXValueGetTypeID() else { return nil }
        var p = CGPoint.zero, s = CGSize.zero
        guard AXValueGetValue(a as! AXValue, .cgPoint, &p), AXValueGetValue(b as! AXValue, .cgSize, &s) else { return nil }
        return CGRect(origin: p, size: s)
    }
}

extension Duration {
    var ms: Double { Double(components.seconds) * 1000 + Double(components.attoseconds) / 1e15 }
}
