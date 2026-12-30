import Foundation

/// What the type bar says, read from the Engine.
public struct TypeBarState: Equatable, Sendable {
    /// A question waits for a yes. It wins over running work, as in the overlay.
    public var question: Bool
    public var running: Bool
    /// The last request ended with a question, and the next words are the answer.
    public var asked: Bool

    public init(question: Bool = false, running: Bool = false, asked: Bool = false) { self.question = question; self.running = running; self.asked = asked }

    public var placeholder: String {
        question ? "Type yes or no" : running ? "Type a change or another request" : asked ? "Type your answer" : "Type a request"
    }
    /// Whether a reply needs an answer. The AI ends a reply with a question mark only then.
    public static func asks(_ reply: String) -> Bool {
        guard let end = reply.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'”’»)!"))).last else { return false }
        return "?？؟".contains(end)
    }
    /// The first part of the small line, in full strength: what is different right now.
    public var notice: String? { question ? "Anything but yes means no." : running ? "Paused while you type." : asked ? "Answers the question below." : nil }
    /// Stop ends every running request, also from a remote screen, whose clicks do not count as the owner's.
    public var stops: Bool { question || running }
}
