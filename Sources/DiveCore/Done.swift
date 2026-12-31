import Foundation

/// One finished request: what the owner asked, where it ended and how. Enough to go back to it later.
public struct Done: Sendable {
    public let id: Int, said, app, end: String, steps: [String]
    public var title = ""
    /// What the owner was told at the end.
    public let answer: String?
    /// The end of the answer that the owner did not hear, because they talked over it.
    public var missed: String?

    /// What was not heard of a line when the voice stopped at `place`, counted as the voice counts it. The word it was saying is not heard. Nil when that was only the last word.
    public static func missed(_ line: String, from place: Int) -> String? {
        let all = line as NSString
        guard place < all.length else { return nil }
        let rest = all.substring(from: max(0, place)).trimmingCharacters(in: .whitespacesAndNewlines)
        return rest.split(separator: " ").count > 1 || place <= 0 ? rest : nil
    }

    public init(id: Int, said: String, app: String, steps: [String], answer: String?, end: String) {
        self.id = id; self.said = said; self.app = app; self.steps = steps; self.answer = answer; self.end = end
    }

    /// The newest three keep their steps. Older ones are one short line, so eight of them cost little.
    public static func lines(_ all: [(done: Done, minutes: Int)]) -> [String] {
        all.enumerated().map { n, x in
            let d = x.done, new = n >= all.count - 3
            let age = x.minutes < 1 ? "just now" : x.minutes < 60 ? "\(x.minutes) min ago" : "\(x.minutes / 60) h ago"
            let place = d.app.isEmpty ? "" : " in \(Prompt.quote(d.app, 30))" + (d.title.isEmpty ? "" : ", window \(Prompt.quote(d.title, new ? 60 : 40))")
            if let missed = d.missed, let answer = d.answer {
                let heard = answer.hasSuffix(missed) ? String(answer.dropLast(missed.count)).trimmingCharacters(in: .whitespaces) : ""
                let said = heard.isEmpty ? "The owner talked before you could say" : "You said: \(Prompt.quote(String(heard.suffix(80)), 80)), then the owner talked over you and did not hear"
                return "#\(d.id) \(age)\(place) | Owner: \(d.said.prefix(110)) | \(said): \(Prompt.quote(missed, 160)) (\(d.end))"
            }
            let did = new && !d.steps.isEmpty ? " | You: " + d.steps.suffix(6).map { Prompt.cut($0, 90) }.joined(separator: "; ") : ""
            return "#\(d.id) \(age)\(place) | Owner: \(d.said.prefix(new ? 200 : 110))\(did)\(d.answer.map { " | You said: \(Prompt.quote($0, new ? 160 : 100))" } ?? "") (\(d.end))"
        }
    }
}
