import Foundation

/// What can already start while the owner is still talking. Only opening an app they name first:
/// it is easy to undo, and no later word can turn it into something else.
public enum Live {
    public struct Lead: Equatable, Sendable {
        public let name: String
        /// More words follow the name, so it cannot grow any longer.
        public let closed: Bool
        public init(_ name: String, closed: Bool) { self.name = name; self.closed = closed }
    }
    private static let verbs: Set<String> = ["play", "search", "find", "look", "click", "type", "make", "create", "show", "tell", "write", "send", "open", "work", "go", "start", "check"]

    /// The apps to open, in order, from the start of the sentence up to the first other kind of request.
    public static func opens(_ text: String, words spoken: Spoken = .current) -> [Lead] {
        let opens = spoken.opens, joins = spoken.joins, articles = spoken.articles
        let joined = Router.clean(text).replacingOccurrences(of: #"[,.;!?]+(\s|$)"#, with: " and ", options: .regularExpression)
        // Punctuation at the very end of a partial sentence is a guess, not a pause.
        let words = OpenTalk.key(joined).split(separator: " ").map(String.init)
        // The words are compared without accents, and the app name keeps them: "otevři Kalendář".
        let plain = words.map { Words.fold($0) }
        var leads: [Lead] = [], i = 0
        while i < words.count {
            while i < words.count, joins.contains(plain[i]) { i += 1 }
            if i < words.count, opens.contains(plain[i]) { i += 1 } else { return leads }
            if i < words.count, words[i] == "up" { i += 1 }
            if i < words.count, articles.contains(plain[i]) { i += 1 }
            let from = i
            while i < words.count, !joins.contains(plain[i]), i == from || !verbs.contains(words[i]) { i += 1 }
            var name = Array(words[from..<i])
            if name.last == "app" { name.removeLast() }
            if name.isEmpty || name.count > 4 { return leads }
            leads.append(Lead(name.joined(separator: " "), closed: i < words.count))
        }
        return leads
    }
}
