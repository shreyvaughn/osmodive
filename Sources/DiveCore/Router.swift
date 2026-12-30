import Foundation

/// Commands that run with no model call. Grammar ported from Freefall
/// (instant.py) and OpenSky (commands.js), both MIT. See NOTICES.md.
public enum Local: Equatable, Sendable {
    case steps([Step])
    case clickLabel(String)
    case pressLabel(String, ClickKind)
    case clickPointer(count: Int, right: Bool)
    case stop
}

public struct Router {
    private var lastScroll: (at: TimeInterval, lines: Int)?
    public init() {}

    static func strip(_ s: String, _ pattern: String) -> String {
        s.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
    }

    public static func clean(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "’", with: "'")
        while let c = s.last, ".!?,".contains(c) { s.removeLast() }
        return strip(strip(s, #"(?i)^(?:(?:please|hey|okay|ok|can you|could you|now)[, ]+)+"#), #"(?i),? please$"#)
    }

    /// Words that mark a longer task, which belongs to the model.
    private static func tasky(_ s: String) -> Bool {
        s.range(of: #"(?i)\b(and|then|in|into|on|onto|to|with|for|from|at|about|after|before|until|so|that|which|if)\b|[,;:!?]"#,
                options: .regularExpression) != nil
    }

    private static let fixed: [String: [String]] = [
        "next tab": ["ctrl", "tab"], "previous tab": ["ctrl", "shift", "tab"], "new tab": ["cmd", "t"],
        "zoom in": ["cmd", "="], "zoom out": ["cmd", "-"], "copy": ["cmd", "c"], "paste": ["cmd", "v"],
        "undo": ["cmd", "z"], "redo": ["cmd", "shift", "z"], "select all": ["cmd", "a"],
        "page down": ["pagedown"], "page up": ["pageup"],
    ]

    /// Tab and window shortcuts that also work with an app: "open a new tab in Safari" opens Safari, then presses Cmd+T.
    private static let shortcuts: [(pattern: String, keys: [String])] = [
        (#"(open )?(a )?new tab"#, ["cmd", "t"]),
        (#"(open )?(a )?new window"#, ["cmd", "n"]),
        (#"close (the |this |that |my )?(current )?tab"#, ["cmd", "w"]),
        (#"(reopen|re-open|bring back) (the )?(last )?closed tab|reopen (the )?last tab"#, ["cmd", "shift", "t"]),
        (#"(go to |switch to )?(the )?next tab"#, ["ctrl", "tab"]),
        (#"(go to |switch to )?(the )?previous tab"#, ["ctrl", "shift", "tab"]),
    ]

    /// Speech can write "Command-W" for Command W.
    static func unhyphen(_ s: String) -> String {
        s.replacingOccurrences(of: #"(?<=[a-z0-9])-(?=[a-z0-9])"#, with: " ", options: .regularExpression)
    }

    /// "Command W" or "Command-W" said alone: at least one modifier and one key.
    static func chord(_ low: String) -> [String]? {
        guard low.range(of: #"^(cmd|command|control|ctrl|option|alt|shift)\b"#, options: .regularExpression) != nil,
              let keys = Keys.parse(unhyphen(low)),
              keys.count >= 2 else { return nil }
        return keys
    }

    /// A shortcut, alone or "in <app>". The app is opened or brought to the front first, so the keys reach it.
    static func shortcut(_ text: String, _ low: String) -> [Step]? {
        for (pattern, keys) in shortcuts {
            if low.range(of: "^(" + pattern + ")$", options: .regularExpression) != nil { return [.key(keys)] }
            guard let m = low.range(of: "^(" + pattern + ") (in|on) ", options: .regularExpression) else { continue }
            let app = strip(String(text.dropFirst(low.distance(from: low.startIndex, to: m.upperBound))), #"(?i)^(the|my) | (app|application|browser)$"#)
            guard !app.isEmpty, app.split(separator: " ").count <= 4, !tasky(app) else { return nil }
            return [.open(app), .key(keys)]
        }
        return nil
    }

    /// Everything that runs with no AI call, with words to say. The README list is made from this, and a test keeps them the same.
    public static let builtIn: [(say: [String], does: String)] = [
        (["Stop", "cancel", "never mind"], "stops every running request"),
        (["Open Safari", "open the Notes app"], "opens or switches to an installed app"),
        (["Open a new tab in Safari", "new window in Chrome", "close the tab in Safari"], "brings that app to the front, then presses the shortcut"),
        (["New tab", "new window", "close this tab", "reopen the closed tab", "next tab", "previous tab"], "presses the shortcut in the app in front"),
        (["Copy", "paste", "undo", "redo", "select all", "zoom in", "zoom out", "page down", "page up"], "presses the shortcut in the app in front"),
        (["Command W", "Command-Shift-T", "press escape", "press command s"], "presses those keys"),
        (["Scroll down", "scroll up a little", "scroll down a lot"], "scrolls the page"),
        (["Again", "a little more"], "repeats the last scroll, within 15 seconds"),
        (["Keep scrolling", "scroll down slowly", "keep scrolling up"], "scrolls slowly until you say stop"),
        (["Scroll to the bottom", "scroll to the top"], "goes to the end or the start of the page"),
        (["Show my notifications"], "opens Notification Center"),
        (["Search YouTube for jazz", "search Coldplay on Spotify", "google weather", "open wikipedia"], "opens the site or its search. Also works for Google, Instagram, Reddit, GitHub, Amazon, LinkedIn, X, TikTok, Facebook, Gmail and Maps"),
        (["Type hello world"], "types the words where the cursor is"),
        (["Click", "double click", "right click"], "clicks where the pointer is"),
        (["Right click Downloads", "double click Projects"], "right-clicks or double-clicks the control with that name, when only one has it. Otherwise the AI picks"),
        (["Click Save", "press Send", "choose Settings"], "clicks the control with that name, when only one has it. Otherwise the AI picks"),
    ]

    /// The README lines for the list above.
    public static var builtInMarkdown: String {
        builtIn.map { row in "- " + row.say.map { "\"\($0)\"" }.joined(separator: ", ") + ": " + row.does + "." }.joined(separator: "\n")
    }

    public mutating func match(_ raw: String, now: TimeInterval) -> Local? {
        let text = Self.clean(raw), low = text.lowercased()
        guard !text.isEmpty else { return nil }
        if ["stop", "cancel", "stop it", "never mind", "nevermind"].contains(low) { return .stop }
        func rest(_ verb: String) -> String? {
            low.hasPrefix(verb + " ") ? String(text.dropFirst(verb.count + 1)).trimmingCharacters(in: .whitespaces) : nil
        }
        if let last = lastScroll, now - last.at < 15 {
            let half = ["a little more", "a bit more", "little more"].contains(low)
            if half || ["again", "more", "scroll more"].contains(low) {
                lastScroll = (now, last.lines)
                return .steps([.scroll(half && abs(last.lines) > 1 ? last.lines / 2 : last.lines)])
            }
        }
        let gliding = ["keep scrolling", "start scrolling", "scroll slowly", "scroll down slowly", "slowly scroll down", "auto scroll", "autoscroll", "scroll continuously", "keep scrolling down", "start scrolling down", "scroll through this", "scroll through the page", "scroll through this page", "continue scrolling"]
        if gliding.contains(low) || (low == "keep going" && lastScroll.map { now - $0.at < 15 } == true) { return .steps([.glide(down: true, toEnd: false)]) }
        if ["keep scrolling up", "start scrolling up", "scroll up slowly"].contains(low) { return .steps([.glide(down: false, toEnd: false)]) }
        if low.range(of: #"^(scroll|go) (all the way )?(down )?to the (very )?(bottom|end)( of (the|this) page)?$|^scroll all the way down$"#, options: .regularExpression) != nil { return .steps([.glide(down: true, toEnd: true)]) }
        if low.range(of: #"^(scroll|go) (all the way )?(back )?(up )?to the (very )?top( of (the|this) page)?$|^scroll all the way up$"#, options: .regularExpression) != nil { return .steps([.glide(down: false, toEnd: true)]) }
        if low.range(of: #"^(open|show)( me)?( the| my)? notifications?( cent(er|re))?$"#, options: .regularExpression) != nil { return .steps([.notifications]) }
        if let what = rest("scroll")?.lowercased() {
            let words = what.split(separator: " ").map(String.init)
            let amounts = ["": 12, "more": 12, "a little": 4, "a bit": 4, "a little bit": 4, "a lot": 40]
            guard let way = words.first, way == "up" || way == "down",
                  let amount = amounts[words.dropFirst().joined(separator: " ")] else { return nil }
            let lines = way == "down" ? amount : -amount
            lastScroll = (now, lines)
            return .steps([.scroll(lines)])
        }
        lastScroll = nil
        if let keys = Self.fixed[low] { return .steps([.key(keys)]) }
        if let steps = Self.shortcut(text, low) { return .steps(steps) }
        if let keys = Self.chord(low) { return .steps([.key(keys)]) }
        if let key = rest("press")?.lowercased(), let keys = Keys.parse(Self.unhyphen(Self.strip(key, #"^the "#))) { return .steps([.key(keys)]) }
        if let web = Sites.match(text) { return .steps([web]) }
        if let name = rest("open") {
            let app = Self.strip(name, #"(?i)^(the|my) | (app|application)$"#)
            guard app.split(separator: " ").count <= 4, !Self.tasky(app),
                  !["it", "this", "tab", "window", "new tab", "a new tab"].contains(app.lowercased()) else { return nil }
            return .steps([.open(app)])
        }
        if let body = rest("type") {
            if let quoted = Step.unquote(body) { return .steps([.type(nil, quoted)]) }
            let article = body.range(of: #"(?i)^(a|an|the|my|some|this|that)\b"#, options: .regularExpression) != nil
            return article || Self.tasky(body) ? nil : .steps([.type(nil, body)])
        }
        switch low {
        case "click", "click here", "click it", "click that", "click this", "click on this", "click on that", "click there": return .clickPointer(count: 1, right: false)
        default: break
        }
        if let m = low.range(of: #"^(right|double)[ -]click\b"#, options: .regularExpression) {
            let right = low.hasPrefix("right")
            let label = Self.strip(String(text.dropFirst(low.distance(from: low.startIndex, to: m.upperBound))).trimmingCharacters(in: .whitespaces), #"(?i)^on\s+"#)
            if ["", "here", "there", "it", "this", "that"].contains(label.lowercased()) { return .clickPointer(count: right ? 1 : 2, right: right) }
            return .pressLabel(label, right ? .right : .double)
        }
        for verb in ["click on", "click", "tap", "press", "hit", "choose", "select"] {
            if let label = rest(verb) { return .clickLabel(label) }
        }
        return nil
    }

    static func key(_ s: String) -> String {
        s.lowercased().unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? String($0) : " " }.joined()
            .split(separator: " ").map { digits[String($0)] ?? String($0) }.joined(separator: " ")
    }
    /// Speech writes "seven" where a button may be named "7".
    private static let digits = ["zero": "0", "one": "1", "two": "2", "three": "3", "four": "4", "five": "5",
                                 "six": "6", "seven": "7", "eight": "8", "nine": "9", "ten": "10"]

    /// Only a single exact match clicks locally. Two matches go to the model.
    public static func find(_ spoken: String, in targets: [Target]) -> Int? {
        let full = key(spoken), noArticle = strip(full, #"^the "#)
        let bare = strip(noArticle, #" (button|link|tab|checkbox|box|icon|menu|field)$"#)
        for wanted in [full, noArticle, bare] where !wanted.isEmpty {
            let hits = targets.indices.filter { key(targets[$0].label) == wanted }
            if hits.count == 1 { return hits[0] }
            if hits.count > 1 { return nil }
        }
        return nil
    }
}
