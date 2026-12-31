import Foundation

/// Spoken replies: when OsmoDive says its short answers out loud, in which voice, and how fast.
/// Pure: no audio and no network, so every rule here has a test.
/// The connected speech-to-speech conversation (VoiceLink) has its own voice and does not use this.
public struct SpokenReplies: Codable, Equatable, Sendable {
    public enum When: String, Codable, CaseIterable, Sendable {
        case off, handsFree, always
        public var title: String {
            switch self {
            case .off: "Off"
            case .handsFree: "In hands-free"
            case .always: "Always"
            }
        }
        public func speaks(handsFree: Bool) -> Bool {
            switch self {
            case .off: false
            case .handsFree: handsFree
            case .always: true
            }
        }
    }

    public enum Speed: String, Codable, CaseIterable, Sendable {
        case slower, normal, faster
        public var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
        /// Times normal speed.
        public var factor: Double {
            switch self {
            case .slower: 0.85
            case .normal: 1
            case .faster: 1.2
            }
        }
    }

    /// In hands-free, as before this setting existed.
    public var when: When = .handsFree
    public var voice: SpokenVoice = .system(nil)
    public var speed: Speed = .normal
    /// Says what it is doing while a slow request runs, see ProgressTalk. Off until the owner switches it on.
    public var progress = false

    public init(when: When = .handsFree, voice: SpokenVoice = .system(nil), speed: Speed = .normal, progress: Bool = false) {
        self.when = when; self.voice = voice; self.speed = speed; self.progress = progress
    }

    /// Off means off: no progress lines either.
    public func speaksProgress(handsFree: Bool) -> Bool { progress && when.speaks(handsFree: handsFree) }

    public static let key = "spokenReplies"

    /// A missing or unreadable value gives the default, so one bad value never silences OsmoDive.
    public static func decode(_ data: Data?) -> SpokenReplies {
        data.flatMap { try? JSONDecoder().decode(SpokenReplies.self, from: $0) } ?? SpokenReplies()
    }
    public func encoded() -> Data? { try? JSONEncoder().encode(self) }

    /// Each field on its own, so one unknown value keeps the others.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        when = (try? c.decode(When.self, forKey: .when)) ?? .handsFree
        voice = (try? c.decode(SpokenVoice.self, forKey: .voice)) ?? .system(nil)
        speed = (try? c.decode(Speed.self, forKey: .speed)) ?? .normal
        progress = (try? c.decode(Bool.self, forKey: .progress)) ?? false
    }
}

/// Whether the voice says that words were heard but left alone. An open microphone also hears other people and videos, so there it
/// says so once, and then stays quiet until a request did something again. Words that were surely for OsmoDive always get an answer.
public struct LeftAlone: Equatable, Sendable {
    private var told = false
    public init() {}
    /// `sure`: the owner said the name first or held the talk key.
    public mutating func speaks(sure: Bool) -> Bool {
        if sure { return true }
        defer { told = true }
        return !told
    }
    public mutating func didSomething() { told = false }
}

/// The voice that speaks the replies.
public enum SpokenVoice: Codable, Equatable, Sendable {
    /// A macOS voice. Nil is automatic, and VoiceRanking.mac is the voice the owner chose for the whole Mac.
    case system(String?)
    /// An ElevenLabs voice, including the owner's own cloned ones. The key is the one the Voice connector uses.
    case elevenlabs(voice: String)
    /// A server with the OpenAI speech format, such as Kokoro on this Mac or OpenRouter.
    case server(address: String, model: String, voice: String)

    public enum Kind: String, CaseIterable, Sendable { case system, elevenlabs, server }
    public var kind: Kind {
        switch self {
        case .system: .system
        case .elevenlabs: .elevenlabs
        case .server: .server
        }
    }

    /// The reply text leaves this Mac. A server at localhost keeps it here.
    public var sendsText: Bool {
        switch self {
        case .system: false
        case .elevenlabs: true
        case .server(let address, _, _): !SpokenWire.isThisMac(address)
        }
    }

    /// Who gets the text, in a sentence such as "The text OsmoDive speaks goes to ElevenLabs."
    public var company: String {
        switch self {
        case .system: ""
        case .elevenlabs: "ElevenLabs"
        case .server(let address, _, _): URL(string: address.trimmingCharacters(in: .whitespaces))?.host ?? "that server"
        }
    }

    /// The voice that really speaks. Private mode keeps the text on this Mac, so a cloud voice gives way to the Mac voice there.
    public func effective(privateMode: Bool) -> SpokenVoice { privateMode && sendsText ? .system(nil) : self }
}

// MARK: - macOS voices

/// One installed macOS voice, as AVSpeechSynthesisVoice describes it.
public struct SystemVoice: Equatable, Sendable, Identifiable {
    public enum Quality: Int, Comparable, Sendable {
        case compact = 1, enhanced = 2, premium = 3
        public static func < (a: Quality, b: Quality) -> Bool { a.rawValue < b.rawValue }
        public var title: String {
            switch self {
            case .compact: "Basic"
            case .enhanced: "Enhanced"
            case .premium: "Premium"
            }
        }
    }
    public let id: String, name: String
    /// A BCP-47 tag, such as en-US.
    public let language: String
    public let quality: Quality
    public let personal: Bool, novelty: Bool
    public init(id: String, name: String, language: String, quality: Quality, personal: Bool = false, novelty: Bool = false) {
        self.id = id; self.name = name; self.language = language; self.quality = quality; self.personal = personal; self.novelty = novelty
    }

    /// The name with its quality, such as "Ava (Premium)".
    public var label: String { personal ? "\(name) (Personal Voice)" : quality == .compact ? name : "\(name) (\(quality.title))" }
}

public enum VoiceRanking {
    /// Old joke voices from macOS. macOS 14 marks them, macOS 13 does not, so they are also known by name.
    static let novelty: Set<String> = ["Albert", "BadNews", "Bahh", "Bells", "Boing", "Bubbles", "Cellos", "Deranged", "GoodNews",
                                       "Hysterical", "Organ", "Princess", "Trinoids", "Whisper", "Zarvox"]

    /// The voice set in System Settings > Accessibility > Read & Speak. That may be a Siri voice: macOS shows those to no other app,
    /// but an app may speak in the system voice, whichever it is.
    public static let mac = "mac"

    /// Speak in the Mac's own voice? Yes when the owner picked it, and in Automatic when only Basic voices are installed for the language:
    /// the owner chose the system voice, or macOS did, and it is never worse than those. A Mac in another language would read with the
    /// wrong accent, so there the voices of the speech language speak. `system` is the language of the Mac.
    public static func usesMac(_ id: String?, from voices: [SystemVoice], language: String, system: String) -> Bool {
        guard code(system) == code(language) else { return false }
        if let id, id == mac { return true }
        if let id, ranked(voices, language: language).contains(where: { $0.id == id }) { return false }
        return (automatic(voices, language: language)?.quality ?? .compact) == .compact
    }

    /// Voices nobody should pick: joke voices, Eloquence (an old robotic engine), and Siri voices, which other apps cannot load by name.
    public static func hidden(_ v: SystemVoice) -> Bool {
        let id = v.id.lowercased()
        if v.novelty || id.contains(".eloquence.") || id.contains(".siri.") { return true }
        // Siri's own voices show as "Voice 1" and similar.
        if v.name.range(of: #"^Voice \d+$"#, options: .regularExpression) != nil { return true }
        if id.hasPrefix("com.apple.speech.synthesis.voice."), novelty.contains(String(v.id.split(separator: ".").last ?? "")) { return true }
        return false
    }

    static func code(_ tag: String) -> String { String(tag.prefix { $0 != "-" && $0 != "_" }).lowercased() }
    static func same(_ a: String, _ b: String) -> Bool { a.replacingOccurrences(of: "_", with: "-").lowercased() == b.replacingOccurrences(of: "_", with: "-").lowercased() }

    /// Within one quality: the current voices, then the old MacinTalk ones, then the smallest copies.
    static func build(_ v: SystemVoice) -> Int {
        let id = v.id.lowercased()
        if id.contains(".super-compact.") { return 0 }
        if id.hasPrefix("com.apple.speech.synthesis.") { return 1 }
        return 2
    }

    /// The voices for this language, best first: Personal Voice, then Premium, Enhanced and Basic. The exact locale comes first
    /// within each, so en-US voices lead for en-US. A voice is listed once, without its smaller copy of the same name.
    public static func ranked(_ voices: [SystemVoice], language: String) -> [SystemVoice] {
        let want = code(language)
        let fit = voices.filter { code($0.language) == want && !hidden($0) }
        let sorted = fit.sorted { a, b in
            if a.personal != b.personal { return a.personal }
            if a.quality != b.quality { return a.quality > b.quality }
            let ea = same(a.language, language), eb = same(b.language, language)
            if ea != eb { return ea }
            if build(a) != build(b) { return build(a) > build(b) }
            if a.language != b.language { return a.language < b.language }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
        var seen = Set<String>()
        return sorted.filter { seen.insert("\($0.name)|\($0.language.lowercased())|\($0.personal)").inserted }
    }

    /// Automatic: the best installed voice for the language. The owner's Personal Voice is never picked by itself.
    public static func automatic(_ voices: [SystemVoice], language: String) -> SystemVoice? {
        ranked(voices, language: language).first { !$0.personal }
    }

    /// The voice to use for a choice. A chosen voice of another language, or one no longer installed, gives automatic.
    public static func pick(_ id: String?, from voices: [SystemVoice], language: String) -> SystemVoice? {
        let list = ranked(voices, language: language)
        if let id, let v = list.first(where: { $0.id == id }) { return v }
        return automatic(voices, language: language)
    }

    /// Only Basic voices for this language: worth a hint that Premium voices are a free download.
    public static func onlyBasic(_ voices: [SystemVoice], language: String) -> Bool {
        !ranked(voices, language: language).contains { $0.quality > .compact || $0.personal }
    }

    /// A short line in the language, for Play Sample.
    public static func sample(_ language: String) -> String {
        switch code(language) {
        case "cs": "Ahoj, takhle zní moje odpovědi."
        case "sk": "Ahoj, takto znejú moje odpovede."
        case "de": "Hallo, so klingen meine Antworten."
        case "es": "Hola, así suenan mis respuestas."
        case "fr": "Bonjour, voici comment je réponds."
        case "it": "Ciao, ecco come suonano le mie risposte."
        case "nl": "Hallo, zo klinken mijn antwoorden."
        case "pl": "Cześć, tak brzmią moje odpowiedzi."
        case "pt": "Olá, é assim que soam as minhas respostas."
        default: "Hi, this is how my replies sound."
        }
    }
}

// MARK: - Cloud voices

/// A voice a cloud or local server offers.
public struct CloudVoice: Equatable, Sendable, Identifiable, Hashable {
    public let id: String, name: String
    /// ElevenLabs: premade, cloned, generated and similar.
    public let category: String
    public init(id: String, name: String, category: String = "") { self.id = id; self.name = name; self.category = category }
    public var label: String { name == id || name.isEmpty ? id : category.isEmpty ? name : "\(name) (\(category))" }
}

/// The requests for both cloud kinds, and the checks on what comes back. Sources are in docs/VOICE.md.
public enum SpokenWire {
    /// Is a redirect still on the server the owner chose?
    public static func sameServer(_ a: URL?, _ b: URL?) -> Bool {
        guard let a, let b, let host = a.host?.lowercased() else { return false }
        func port(_ u: URL) -> Int { u.port ?? (u.scheme?.lowercased() == "https" ? 443 : 80) }
        return host == b.host?.lowercased() && a.scheme?.lowercased() == b.scheme?.lowercased() && port(a) == port(b)
    }

    /// Both kinds send 24 kHz, 16-bit, mono PCM.
    public static let rate = 24000
    public static let elevenModel = "eleven_flash_v2_5"
    /// Replies are short. A longer text is cut at a word, so a runaway answer cannot cost much.
    public static let most = 600
    /// No sound by then: the Mac voice says the line instead.
    public static let firstSound: TimeInterval = 4

    public static func cap(_ text: String) -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count > most else { return t }
        let cut = t.prefix(most)
        if let space = cut.lastIndex(where: { $0 == " " || $0 == "\n" }), cut.distance(from: cut.startIndex, to: space) > most / 2 {
            return String(cut[..<space])
        }
        return String(cut)
    }

    /// Localhost, as ModelChoice counts it.
    public static func isThisMac(_ address: String) -> Bool {
        guard let host = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines))?.host?.lowercased() else { return false }
        return ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host)
    }

    /// The server's base address, checked like the AI Model address: https, or plain http only at localhost.
    public static func server(_ address: String) throws -> URL {
        do { return try ModelChoice(.api, address: address).server() } catch { throw VoiceError("The server address must start with https, or http for this Mac.") }
    }

    /// The keychain name for a server's key, the same one the AI Model page uses, so one OpenRouter key serves both.
    public static func keyName(_ address: String) -> String? { ModelChoice(.api, address: address).keyName }

    static func plain(_ s: String) -> Bool { s.range(of: #"^[A-Za-z0-9._\-]{1,120}$"#, options: .regularExpression) != nil }

    public static func elevenLabs(text: String, voice: String, key: String) throws -> URLRequest {
        let voice = voice.trimmingCharacters(in: .whitespacesAndNewlines), key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard plain(voice) else { throw VoiceError("Choose an ElevenLabs voice or paste its voice ID.") }
        guard !key.isEmpty else { throw VoiceError("Paste your ElevenLabs API key first.") }
        var c = URLComponents(string: "https://api.elevenlabs.io/v1/text-to-speech/\(voice)/stream")!
        c.queryItems = [URLQueryItem(name: "output_format", value: "pcm_\(rate)")]
        var r = URLRequest(url: c.url!)
        r.httpMethod = "POST"
        r.setValue(key, forHTTPHeaderField: "xi-api-key")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: ["text": cap(text), "model_id": elevenModel], options: [.sortedKeys])
        return r
    }

    public static func elevenLabsVoices(key: String) throws -> URLRequest {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw VoiceError("Paste your ElevenLabs API key first.") }
        var r = URLRequest(url: URL(string: "https://api.elevenlabs.io/v2/voices?page_size=100")!)
        r.setValue(key, forHTTPHeaderField: "xi-api-key")
        return r
    }

    public static func serverSpeech(text: String, address: String, model: String, voice: String, speed: Double, key: String?) throws -> URLRequest {
        let base = try server(address)
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines), voice = voice.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty, model.count <= 200 else { throw VoiceError("Type the speech model first, such as kokoro.") }
        guard !voice.isEmpty, voice.count <= 200 else { throw VoiceError("Type a voice first, such as af_heart.") }
        var r = URLRequest(url: base.appendingPathComponent("audio/speech"))
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let key = key?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty { r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        let body: [String: Any] = ["model": model, "input": cap(text), "voice": voice, "response_format": "pcm", "speed": speed]
        r.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return r
    }

    public static func serverVoices(address: String, key: String?) throws -> URLRequest {
        var r = URLRequest(url: try server(address).appendingPathComponent("audio/voices"))
        if let key = key?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty { r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        return r
    }

    /// ElevenLabs' voice list: voices[].voice_id, name, category.
    public static func elevenLabsVoices(from data: Data) throws -> [CloudVoice] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let list = obj["voices"] as? [[String: Any]] else {
            throw VoiceError("ElevenLabs did not send a voice list.")
        }
        return list.compactMap { v in
            guard let id = v["voice_id"] as? String, plain(id) else { return nil }
            return CloudVoice(id: id, name: String((v["name"] as? String ?? id).prefix(60)), category: v["category"] as? String ?? "")
        }
    }

    /// Kokoro-FastAPI sends {"voices": [...]}, with names or objects that have an id. A bare list works too.
    public static func serverVoices(from data: Data) throws -> [CloudVoice] {
        let obj = try? JSONSerialization.jsonObject(with: data)
        let list = (obj as? [String: Any])?["voices"] as? [Any] ?? (obj as? [String: Any])?["data"] as? [Any] ?? obj as? [Any]
        guard let list else { throw VoiceError("The server did not send a voice list. Type the voice name.") }
        return list.compactMap { item in
            if let s = item as? String { return s.isEmpty ? nil : CloudVoice(id: String(s.prefix(120)), name: String(s.prefix(120))) }
            guard let o = item as? [String: Any], let id = (o["id"] ?? o["voice_id"] ?? o["name"]) as? String, !id.isEmpty else { return nil }
            return CloudVoice(id: String(id.prefix(120)), name: String((o["name"] as? String ?? id).prefix(60)))
        }
    }

    /// Why an answer is not sound, in OsmoDive's words, or nil when it is.
    /// The server's own text is shown only scrubbed of the key and addresses, and short.
    public static func problem(status: Int, contentType: String?, body: Data, company: String, key: String?) -> String? {
        let type = (contentType ?? "").lowercased()
        if (200..<300).contains(status) {
            if type.contains("json") || type.hasPrefix("text/") { return "\(company) sent text instead of sound." }
            return nil
        }
        switch status {
        case 401, 403: return "\(company) did not accept the key."
        case 402: return "\(company) says the account has no credit left."
        case 404: return "\(company) does not know that voice or address."
        case 429: return "\(company) is busy or the quota is used up."
        default: break
        }
        let said = message(body).map { VoiceWire.scrub(KeyHelp.scrub($0, key: key), key: key ?? "") }
        return "\(company) answered \(status)" + (said.map { ": \($0)" } ?? ".")
    }

    /// The readable part of an error body: detail.message, error.message, detail or message.
    static func message(_ body: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: body.prefix(4000)) as? [String: Any] else { return nil }
        func text(_ any: Any?) -> String? {
            if let s = any as? String, !s.isEmpty { return s }
            if let o = any as? [String: Any] { return text(o["message"]) ?? text(o["detail"]) }
            return nil
        }
        return text(obj["detail"]) ?? text(obj["error"]) ?? text(obj["message"])
    }
}

/// Turns streamed 16-bit little-endian PCM into samples, whatever size the pieces come in.
/// A WAV header, which some servers send even when asked for raw PCM, is skipped.
public struct PCMStream: Sendable {
    private var held = Data()
    private var started = false
    public init() {}

    /// Samples from -1 to 1. An odd last byte waits for the next piece.
    public mutating func push(_ data: Data) -> [Float] {
        held.append(data)
        if !started {
            if held.count < 12 { return [] }
            let bytes = [UInt8](held.prefix(12))
            if Array(bytes[0..<4]) == [0x52, 0x49, 0x46, 0x46], Array(bytes[8..<12]) == [0x57, 0x41, 0x56, 0x45] {
                guard let start = Self.dataStart(held) else { return held.count > 8192 ? fail() : [] }
                held = Data(held.dropFirst(start))
            }
            started = true
        }
        let whole = held.count & ~1
        guard whole > 0 else { return [] }
        let b = [UInt8](held.prefix(whole))
        var out = [Float](repeating: 0, count: whole / 2)
        for n in 0..<out.count {
            let lo = UInt16(b[2 * n]), hi = UInt16(b[2 * n + 1])
            out[n] = Float(Int16(bitPattern: lo | (hi << 8))) / 32768
        }
        held = Data(held.dropFirst(whole))
        return out
    }

    /// Whatever short piece is left once the stream ends.
    public mutating func finish() -> [Float] {
        if !started { started = true; return push(Data()) }
        return []
    }

    private mutating func fail() -> [Float] { started = true; held = Data(); return [] }

    /// The first byte after the "data" chunk header.
    static func dataStart(_ d: Data) -> Int? {
        let b = [UInt8](d)
        var i = 12
        while i + 8 <= b.count {
            let size = Int(b[i + 4]) | Int(b[i + 5]) << 8 | Int(b[i + 6]) << 16 | Int(b[i + 7]) << 24
            if Array(b[i..<(i + 4)]) == [0x64, 0x61, 0x74, 0x61] { return i + 8 }
            i += 8 + size + (size & 1)
        }
        return nil
    }
}
