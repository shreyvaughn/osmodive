import Foundation

/// The texts of the window and the menus, in the language of the Mac. macOS picks the folder in Support/Languages that suits the
/// owner's language list, and English when none does. The English text is the key, so a text that is missing there shows in English.
///
/// SwiftUI looks up a literal such as Text("Home") by itself. Every other text comes through here at the moment it is shown.
/// Logs, usage data and error codes keep the English one. What the owner says and hears follows the language they speak, see `Lines`.
public enum Interface {
    /// `parts` fill the "%@" places in order.
    public static func say(_ english: String, _ parts: String...) -> String {
        Lines.fill(own(english), parts)
    }

    /// The text in the language of the Mac, with its "%@" places still open.
    private static func own(_ english: String) -> String {
        english.isEmpty ? "" : Bundle.main.localizedString(forKey: english, value: english, table: nil)
    }

    /// A finished English text, such as an error message. A name or number inside it is found with `templates` and kept.
    public static func line(_ english: String) -> String { line(english, look: own) }

    static func line(_ english: String, look: (String) -> String) -> String {
        let own = look(english)
        if own != english { return own }
        for t in templates {
            if let names = names(in: english, t) { return Lines.fill(look(t), names) }
        }
        return english
    }

    /// What stands in the "%@" places when `text` was made from `template`.
    static func names(in text: String, _ template: String) -> [String]? {
        let fixed = template.components(separatedBy: "%@")
        guard text.hasPrefix(fixed[0]), text.hasSuffix(fixed[fixed.count - 1]) else { return nil }
        var rest = text.dropFirst(fixed[0].count), names: [String] = []
        for piece in fixed.dropFirst().dropLast() {
            guard let next = rest.range(of: piece) else { return nil }
            names.append(String(rest[..<next.lowerBound])); rest = rest[next.upperBound...]
        }
        let last = fixed[fixed.count - 1]
        return rest.count >= last.count ? names + [String(rest.dropLast(last.count))] : nil
    }

    /// Lines that carry a name or a number. They are made in English, because the log keeps that text.
    static let templates = [
        "I clicked “%@”, but nothing opened.",
        "I did not click “%@” for a voice request. Say the text itself.",
        "I did not type or click in %@, because you did not name it. Say its name if you want that.",
        "I did not type %@, because you did not say it.",
        "I did not press %@ for a voice request. Say the text itself.",
        "I did not open %@, because you did not say it.",
        "I can't find an app called %@.",
        "The window I was using in %@ is gone.",
        "I could not bring %@ back to the front.",
        "“%@” is covered by something.",
        "Already did: %@. You said: %@",
        "Eye tracking is on. It is about %@% of the screen width off, and learns from your clicks.",
        "Hands-free needs the speech model for %@. Set it up in the OsmoDive window.",
        "No sound from %@ within %@ seconds.",
        "Claude: %@ Wait until it resets, or choose another AI model in the OsmoDive window.",
        "Paste your %@ API key first.",
        "ElevenLabs did not accept the key or the agent ID (HTTP %@).",
        "Anthropic does not have the model %@. Pick another one in AI Model.",
        "Anthropic answered with error %@.",
        "The AI server does not have the model %@. Pick another one in AI Model.",
        "The AI server answered with error %@.",
        "Your ChatGPT plan does not offer the model %@. Pick another one in AI Model.",
        "The server answered with error %@.",
        "The key works, but this server has no model %@.",
    ]
}
