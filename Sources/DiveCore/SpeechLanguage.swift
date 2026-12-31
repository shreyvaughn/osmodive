import Foundation

/// The language OsmoDive listens in. Apple's on-device dictation hears it while the owner talks,
/// and Parakeet, when installed for it, writes the final words. Either way the audio stays on this Mac.
public struct SpeechLanguage: Hashable, Sendable, Identifiable {
    /// A BCP-47 tag, such as cs-CZ.
    public let id: String
    /// The language's name in that language.
    public let name: String
    public init(_ id: String, _ name: String) { self.id = id; self.name = name }

    /// The Parakeet model that hears this language, if any. v2 hears English only, v3 hears 25 European languages.
    public enum Model: String, Sendable, CaseIterable {
        case v2, v3
        public var repository: String { "mlx-community/parakeet-tdt-0.6b-\(rawValue)" }
        /// Pinned like Support/setup-speech, so the files on disk are the ones that were checked.
        public var revision: String {
            switch self {
            case .v2: "8ae155301e23d820d82aa60d24817c900e69e487"
            case .v3: "ed2b7e8c15f9aaa0b5772e2efb986255eaef7e15"
            }
        }
        /// The model's folder in the Hugging Face cache.
        public var cacheFolder: String { "models--" + repository.replacingOccurrences(of: "/", with: "--") }
    }

    /// The languages of Parakeet v3, from its model card.
    static let v3: Set<String> = ["bg", "hr", "cs", "da", "nl", "en", "et", "fi", "fr", "de", "el", "hu", "it", "lv", "lt", "mt", "pl", "pt", "ro", "sk", "sl", "es", "sv", "ru", "uk"]

    /// The two-letter code, such as cs.
    public var code: String { String(id.prefix { $0 != "-" }).lowercased() }
    /// English keeps v2, which every English test of OsmoDive ran on.
    public var model: Model? { code == "en" ? .v2 : Self.v3.contains(code) ? .v3 : nil }

    public static let key = "speechLanguage"
    public static let english = SpeechLanguage("en-US", "English (US)")
    /// Languages that macOS can dictate on the Mac, Parakeet v3 hears, and Words has safety and spoken words for.
    /// Parakeet v3 hears more (Danish, Greek, Swedish, Ukrainian…): a language joins this list with its words in Words.
    public static let all: [SpeechLanguage] = [
        english, SpeechLanguage("en-GB", "English (UK)"),
        SpeechLanguage("cs-CZ", "Čeština"), SpeechLanguage("de-DE", "Deutsch"), SpeechLanguage("es-ES", "Español"),
        SpeechLanguage("fr-FR", "Français"), SpeechLanguage("it-IT", "Italiano"), SpeechLanguage("nl-NL", "Nederlands"),
        SpeechLanguage("pl-PL", "Polski"), SpeechLanguage("pt-BR", "Português (Brasil)"), SpeechLanguage("pt-PT", "Português (Portugal)"),
        SpeechLanguage("sk-SK", "Slovenčina"),
    ]
    /// The two-letter codes of `all`.
    public static let codes = Set(all.map(\.code))

    /// The saved language. English until the owner picks another, so an update never changes how OsmoDive hears.
    public static func saved(_ stored: String?) -> SpeechLanguage { all.first { $0.id == stored } ?? english }
    public static var current: SpeechLanguage { saved(UserDefaults.standard.string(forKey: key)) }

    /// The language a new install starts to listen in: the first one on the Mac's own list that OsmoDive hears, else English.
    public static func first(for preferred: [String]) -> SpeechLanguage {
        for tag in preferred {
            let code = SpeechLanguage(tag, "").code
            if let own = all.first(where: { $0.id == tag }) ?? all.first(where: { $0.code == code }) { return own }
        }
        return english
    }
}
