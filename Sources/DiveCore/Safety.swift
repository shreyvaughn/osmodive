import Foundation

public enum Verdict: Equatable, Sendable {
    case allow, confirm(String), deny(String)
    /// The "Never ask" mode runs what would have been asked. It never unlocks a refusal.
    public func inMode(asks: Bool) -> Verdict {
        if !asks, case .confirm = self { return .allow }
        return self
    }
}

/// Every step from every lane passes here right before it runs.
/// Rules follow Freefall's gate.py (MIT), with label checks added.
public enum Safety {
    private static let risky = PolicySpec.riskyEnPattern
    private static let shell = PolicySpec.shellCommonPattern
    private static let runs = PolicySpec.runsEnPattern
    /// Apps where typed or pasted text can run as code. Matched broadly: a wrong match only costs a question.
    private static let codeApps = PolicySpec.codeAppsMacPattern
    /// The same in the other languages, matched on folded text (Words.fold).
    private static let riskyAbroad = Words.pattern(Words.risky)
    private static let runsAbroad = Words.pattern(Words.runs)
    private static let sendsAbroad = #"^\s*"# + Words.pattern(Words.sendButtons)
    private static let secretField = Words.pattern(PolicySpec.secretFieldLabels)
    private static let passwordApps = "(?i)(" + PolicySpec.secretApps.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|") + ")"
    private static let sendVerbs = Set(Words.sendVerbs.map(Words.fold)), sendNo = Set(Words.sendNo.map(Words.fold))
    private static let sendLater = Set(Words.sendLater.map(Words.fold)), sendToMe = Set(Words.sendToMe.map(Words.fold))
    private static let sendNoAfter = Set(Words.sendNoAfter.map(Words.fold))
    private static let guardedApps = #"(?i)\b(terminal|iterm|warp|kitty|ghostty|alacritty|wezterm|hyper|console|script editor|automator|shortcuts|system settings|keychain access|passwords|disk utility|migration assistant)"#

    /// Apps that hold passwords or 2FA secrets. A picture of one is never taken.
    public static func isPasswordApp(_ nameOrBundle: String) -> Bool { hit(passwordApps, nameOrBundle) }

    /// Typed text reaches a shell in these apps, so every entry is shown and asked.
    public static func runsCode(_ bundle: String) -> Bool { bundle.isEmpty || hit(codeApps, bundle) }

    /// True if target is a password role or a text field whose label indicates a secret or credential.
    public static func isSensitiveField(_ target: Target?) -> Bool {
        guard let target else { return false }
        return target.role == "password" || (target.isField && hitFolded(secretField, target.label))
    }

    /// Normalizes text before shell inspection: NFKC fold, strip hidden/format chars, collapse IFS/quotes/carets.
    static func normalizeForShell(_ text: String) -> String {
        let nfkc = text.precomposedStringWithCompatibilityMapping
        var scalars = String.UnicodeScalarView()
        for u in nfkc.unicodeScalars {
            if u == "\r" || u == "\n" { scalars.append(" "); continue }
            if hidden(u) { continue }
            scalars.append(u)
        }
        return String(scalars)
            .replacingOccurrences(of: #"\$\{?IFS\}?"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"[\\'"`]"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "^", with: "")
    }

    /// Characters that a question cannot show truthfully: line breaks, controls, invisible and text-direction marks.
    private static func hidden(_ c: Unicode.Scalar) -> Bool {
        switch c.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .surrogate, .unassigned: true
        default: false
        }
    }
    private static func shown(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.map { hidden($0) ? "·" : $0 }))
    }

    /// `app` and `bundle` describe what was found on disk; `bundle` is nil for a folder.
    /// `alias` is set only for an exact match in the fixed name table, never for a guess from part of a name.
    public static func checkOpen(app: String, bundle: String?, alias: String?, request: String) -> Verdict {
        let label = shown(app)
        if hit(guardedApps, app) || bundle.map(runsCode) == true { return .confirm("Open \(label)?") }
        let said = " " + Router.key(request) + " "
        let named = [app, alias ?? ""].map(Router.key).contains { !$0.isEmpty && said.contains(" " + $0 + " ") }
        return named ? .allow : .confirm("Open \(label)? You did not name it.")
    }

    /// Going to an open window. Words that point at one window count as naming it, since the AI works out which one that is.
    public static func checkWindow(app: String, bundle: String, request: String) -> Verdict {
        checkOpen(app: app, bundle: bundle, alias: nil, request: Place.pointed(request) ? app : request)
    }

    /// Text on a screen must not be able to pick an address. The owner said it exactly, or asked to go to its name: "open example" for example.com.
    /// Other words never count, and only .com is guessed. `nil` means not said, `false` means only the name was said.
    public static func saidAddress(_ site: String, _ request: String) -> Bool? {
        func bare(_ w: String) -> String { w.hasPrefix("www.") ? String(w.dropFirst(4)) : w }
        let site = bare(site.lowercased()), edge = CharacterSet(charactersIn: ".,!?;:\"'()“”‘’")
        let words = request.lowercased().replacingOccurrences(of: " dot ", with: ".").components(separatedBy: .whitespacesAndNewlines)
            .map { bare($0.trimmingCharacters(in: edge)) }.filter { !$0.isEmpty }
        if words.contains(site) { return true }
        let parts = site.split(separator: ".").map(String.init)
        guard parts.count == 2, parts[1] == "com" else { return nil }
        for start in words.indices.dropFirst() where ["open", "visit", "to", "launch"].contains(words[start - 1]) {
            var joined = ""
            for w in words[start...].prefix(4) { joined += w; if joined == parts[0] { return false } }
        }
        return nil
    }

    /// Without questions, code apps get keys only when the owner's words or the app in front at the start point there.
    public static func meantCode(app: String, bundle: String, start: String?, request: String) -> Bool {
        if bundle == start { return true }
        let said = Set(Router.key(request).split(separator: " "))
        return !said.isDisjoint(with: ["terminal", "shell", "command", "code", "script"]) || Router.key(app).split(separator: " ").contains { $0.count > 2 && said.contains($0) }
    }

    /// A web address can carry text off this Mac, so words the owner did not say are shown first.
    public static func checkWeb(_ site: String, _ query: String, request: String) -> Verdict {
        if site.unicodeScalars.contains(where: hidden) || VoiceGate.mixedScripts(site) {
            return .deny("That web address contains unsafe characters.")
        }
        var targetSite = site
        if let range = targetSite.range(of: #"^\s*([a-zA-Z][a-zA-Z0-9+.\-]*):"#, options: .regularExpression) {
            let scheme = String(targetSite[range]).trimmingCharacters(in: .whitespaces).dropLast().lowercased()
            guard PolicySpec.allowedWebSchemes.contains(scheme) else {
                return .deny("That web address scheme is not allowed.")
            }
            guard let parsed = URL(string: targetSite.trimmingCharacters(in: .whitespaces)), let host = parsed.host, !host.isEmpty else {
                return .deny("That web address is invalid.")
            }
            targetSite = host
        }
        let said = Set(Router.key(request.lowercased().replacingOccurrences(of: " dot ", with: ".")).split(separator: " "))
        let named: Bool
        if targetSite.contains(".") {
            guard let exact = saidAddress(targetSite, request) else { return .deny("I only open addresses you say.") }
            named = exact
        } else {
            named = said.contains(Substring(targetSite)) || (targetSite == "google" && !query.isEmpty) || (targetSite == "x" && said.contains("twitter"))
        }
        let spoken = Router.key(query).split(separator: " ").allSatisfy(said.contains)
        if named, spoken { return .allow }
        return .confirm(query.isEmpty ? "Open \(targetSite)?" : "Search \(targetSite) for “\(shown(query))”?")
    }

    private static let safeCombos: Set<String> = ["cmd+l", "cmd+t", "cmd+f", "cmd+c", "cmd+a", "cmd+z", "cmd+shift+z", "cmd+s", "cmd+n", "cmd+r", "cmd+[", "cmd+]", "cmd+=", "cmd+-", "ctrl+tab", "ctrl+shift+tab", "shift+tab", "cmd+tab"]
    private static let safeKeys: Set<String> = ["up", "down", "left", "right", "tab", "escape", "pageup", "pagedown", "home", "end"]

    private static func hit(_ pattern: String, _ text: String) -> Bool { text.range(of: pattern, options: .regularExpression) != nil }
    /// For the Words patterns: no case, no accents, one kind of apostrophe.
    private static func hitFolded(_ pattern: String, _ text: String) -> Bool { hit(pattern, Words.fold(text).replacingOccurrences(of: "’", with: "'")) }
    /// A label that asks first in any language.
    static func risky(_ label: String) -> Bool { hit(risky, label) || hitFolded(riskyAbroad, label) }
    /// A label that runs or pastes something in a code app, in any language.
    static func runs(_ label: String) -> Bool { hit(runs, label) || hitFolded(runsAbroad, label) }

    /// A click that sends a message or mail.
    public static func sends(_ target: Target) -> Bool { hit(#"(?i)^\s*send\b"#, target.label) || hitFolded(sendsAbroad, target.label) }

    /// The owner's own words ask to send: "send", "reply", "forward", or a request that starts with "text", "message" or "tell".
    /// "Write an email to Bob saying hi" does not: that ends at the filled draft. A send verb with "don't", "not", "never" or "no"
    /// up to four words before it, or "yet", "later", "tomorrow", "when" or "after" up to three words after it, does not count,
    /// and neither does "send me a summary", which asks for something to come to the owner.
    public static func askedToSend(_ words: String) -> Bool {
        let w = Router.key(Router.clean(words)).split(separator: " ").map { Words.fold(String($0)) }
        if let first = w.first, ["text", "message", "dm", "tell", "imessage", "whatsapp"].contains(first) { return true }
        let verbs = sendVerbs, no = sendNo, wait = sendLater
        for (i, word) in w.enumerated() where verbs.contains(word) {
            // "can" only counts as a no in "can't", which splits into "can t".
            // "No" counts only right before the verb and not as the first word: "no, send it" is a correction that wants it sent.
            // Spanish and Italian put it first: "no envíes", "no inviare".
            let noFirst = i >= 1 && w[i - 1] == "no" && (i >= 2 || !["send", "reply", "respond", "forward"].contains(word))
            let before = w[max(0, i - 4)..<i].enumerated().contains { j, b in no.contains(b) && (b != "can" || w[max(0, i - 4) + j + 1] == "t") } || noFirst
            let after = w[(i + 1)..<min(w.count, i + 4)]
            // "Write a reply" names a thing, not the act of sending.
            let noun = i > 0 && ["a", "an", "the", "my", "your", "this", "that", "his", "her", "their"].contains(w[i - 1])
            if before || noun || after.contains(where: wait.contains) || after.contains(where: sendNoAfter.contains) { continue }
            if let next = w[(i + 1)...].first, sendToMe.contains(next) { continue }
            return true
        }
        return false
    }

    /// In Never ask mode a Send the owner did not ask for still asks, with who and what it goes to.
    public static func keepsQuestion(_ step: Step, target: Target?, focus: Target?, words: [String]) -> Bool {
        let sending: Bool = switch step {
        case .click: target.map(sends) ?? false
        case .key(let keys): keys == ["return"] && focus.map(body) == true
        default: false
        }
        return sending && !words.contains(where: askedToSend)
    }

    /// A field that can hold a message, not its address line, subject or a search. Return there can send it.
    public static func body(_ field: Target) -> Bool {
        let k = Router.key(field.label)
        return field.isField && field.role != "search" && !["to", "cc", "bcc", "from", "subject"].contains { k == $0 || k.hasPrefix($0 + " ") }
    }

    /// Who a message goes to and how it starts, from the fields of the window, so a yes is never blind.
    /// `fields` are field targets with what they hold. Nil when neither can be read.
    public static func sendDetail(_ fields: [(Target, String)]) -> String? {
        func plain(_ s: String, _ n: Int) -> String {
            let one = shown(s.components(separatedBy: .newlines).joined(separator: " ")).trimmingCharacters(in: .whitespaces)
            return one.count > n ? String(one.prefix(n)) + "…" : one
        }
        let to = fields.first { Router.key($0.0.label).hasPrefix("to") && !$0.1.trimmingCharacters(in: .whitespaces).isEmpty }.map { plain($0.1, 60) }
        let text = fields.filter { body($0.0) }.map(\.1).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.max { $0.count < $1.count }.map { plain($0, 60) }
        switch (to, text) {
        case let (t?, b?): return "To \(t): “\(b)”"
        case let (t?, nil): return "To \(t)"
        case let (nil, b?): return "“\(b)”"
        default: return nil
        }
    }

    /// A question about sending also shows who gets it and what it says.
    public static func detailed(_ verdict: Verdict, _ detail: String?) -> Verdict {
        guard let detail, case .confirm(let ask) = verdict else { return verdict }
        return .confirm(ask + " " + detail)
    }

    /// `focus` is the field that has the keyboard, when known.
    public static func check(_ step: Step, target: Target?, focus: Target?, bundle: String) -> Verdict {
        switch step {
        case .click:
            guard let target else { return .deny("That control is gone.") }
            if target.label.isEmpty { return .confirm("Click a \(target.role) with no name?") }
            let ask = risky(target.label) || (runsCode(bundle) && runs(target.label))
            return ask ? .confirm("Click “\(shown(String(target.label.prefix(60))))”?") : .allow
        case .point(_, _, let name):
            // The AI chose the name from a picture, so what macOS knows about that place counts as well.
            let names = [name, target?.label ?? ""]
            if names.contains(where: { risky($0) || (runsCode(bundle) && runs($0)) }) { return .confirm("Click “\(shown(String(name.prefix(60))))”?") }
            // A real name that shares no word with the AI's name belongs to something around the place.
            let words = Set(Router.key(name).split(separator: " "))
            if words.isDisjoint(with: Router.key(target?.label ?? "").split(separator: " ")) { return .confirm("Click “\(shown(String(name.prefix(60))))”? Only the AI can name it, from the picture.") }
            return .allow
        case .type(_, let text):
            if isSensitiveField(target ?? focus) { return .deny("I never type into password fields.") }
            if hit(shell, normalizeForShell(text)) { return .deny("That text is a dangerous shell command.") }
            if runsCode(bundle) {
                if text.count > 300 { return .deny("That is too much text to check for this app.") }
                if text.unicodeScalars.contains(where: hidden) { return .deny("I only type one plain line at a time in this app.") }
                return .confirm("Type this here? \(text)")
            }
            if text.contains(where: \.isNewline) { return .confirm("Type several lines? Line breaks can send a message.") }
            return .allow
        case .key(let keys):
            let combo = (Keys.modifiers.filter(keys.contains) + keys.filter { !Keys.modifiers.contains($0) }).joined(separator: "+")
            if combo == "cmd+v" {
                return !runsCode(bundle) && focus?.isField == true ? .allow : .confirm("Paste here? It can run or send something.")
            }
            // Cmd+R runs the program in code apps.
            if safeCombos.contains(combo) && !(combo == "cmd+r" && runsCode(bundle)) || keys.allSatisfy(safeKeys.contains) { return .allow }
            if combo == "return" {
                // The role comes from the search subrole. Labels are app text and never decide.
                if !runsCode(bundle), focus?.role == "search" { return .allow }
                return .confirm("Press Return? It can send or submit.")
            }
            // Outside a text field a single key can be an app shortcut.
            if keys.count == 1, combo != "forwarddelete", !runsCode(bundle), focus?.isField == true { return .allow }
            return .confirm("Press \(combo)?")
        case .open(let name): return checkOpen(app: name, bundle: "", alias: nil, request: "")
        case .web(let site, let query): return checkWeb(site, query, request: "")
        case .scroll, .glide, .notifications, .back, .take, .look, .read, .see, .windows, .window, .note, .hard, .say, .done: return .allow
        }
    }
}
