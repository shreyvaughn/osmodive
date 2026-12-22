import Foundation

/// Help for the API key step: where to get a key, whether copied text looks like one, and a check that costs nothing.
public enum KeyHelp {
    public struct Provider: Equatable, Sendable {
        public let name: String
        /// The provider's page where the owner makes a key.
        public let page: URL
        /// How its keys start, when that is known.
        let prefix: String
    }

    public static let providers: [String: Provider] = [
        "api.openai.com": Provider(name: "OpenAI", page: URL(string: "https://platform.openai.com/api-keys")!, prefix: "sk-"),
        "openrouter.ai": Provider(name: "OpenRouter", page: URL(string: "https://openrouter.ai/settings/keys")!, prefix: "sk-or-"),
        "generativelanguage.googleapis.com": Provider(name: "Gemini", page: URL(string: "https://aistudio.google.com/apikey")!, prefix: "AIza"),
        "api.anthropic.com": Provider(name: "Anthropic", page: URL(string: "https://platform.claude.com/settings/keys")!, prefix: "sk-ant-"),
    ]

    /// The provider behind a server address, when SomkobDrive knows it.
    public static func provider(for server: URL?) -> Provider? { server?.host.flatMap { providers[$0.lowercased()] } }

    /// The key in copied text, or nil when the text does not look like a key for this server.
    /// One word of 20 to 512 plain characters, with the provider's start when it is known.
    public static func key(in text: String, for server: URL?) -> String? {
        let key = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (20...512).contains(key.count), key.unicodeScalars.allSatisfy({ $0.isASCII && $0.value > 32 && $0.value < 127 }) else { return nil }
        guard let p = provider(for: server) else { return key }
        guard key.hasPrefix(p.prefix) else { return nil }
        // An OpenRouter or Anthropic key also starts with "sk-", but it is not an OpenAI key.
        if p.name == "OpenAI", key.hasPrefix("sk-or-") || key.hasPrefix("sk-ant-") { return nil }
        return key
    }

    /// Text with every copy of the key, and of its longer pieces, taken out.
    public static func scrub(_ text: String, key: String?) -> String {
        guard let key, key.count >= 8 else { return text }
        var out = text.replacingOccurrences(of: key, with: "[key]")
        // A server may echo part of a key, such as its last characters.
        for size in stride(from: key.count - 1, through: 8, by: -1) {
            for start in stride(from: 0, through: key.count - size, by: 1) {
                let piece = String(key.dropFirst(start).prefix(size))
                if out.contains(piece) { out = out.replacingOccurrences(of: piece, with: "[key]") }
            }
        }
        return out
    }
}

/// What a key check found.
public struct KeyCheck: Equatable, Sendable {
    /// True when the key works and the chosen model is there, or no model is chosen yet.
    public let ok: Bool
    public let line: String
    public init(ok: Bool, line: String) { self.ok = ok; self.line = line }
}

extension ServerSession {
    /// Checks a key with calls that cost nothing: the model list, or OpenRouter's key page. Never asks the model anything.
    /// Lines are SomkobDrive's own words, never the server's, so no part of the key can show.
    public static func check(_ server: URL, key: String?, model: String, timeout: TimeInterval = 10,
                             configuration: URLSessionConfiguration = .ephemeral) async -> KeyCheck {
        guard let key = key?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else { return KeyCheck(ok: false, line: "Type or paste a key first.") }
        configuration.timeoutIntervalForRequest = timeout
        configuration.urlCache = nil; configuration.httpShouldSetCookies = false
        let net = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
        defer { net.finishTasksAndInvalidate() }
        func get(_ path: String) async throws -> (Int, Data) {
            var r = URLRequest(url: server.appendingPathComponent(path))
            // Anthropic's own format, for a Claude API key. Its model list is free too.
            if server.host?.lowercased() == "api.anthropic.com" {
                r.setValue(key, forHTTPHeaderField: "x-api-key"); r.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            } else { r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
            let (data, answer) = try await net.data(for: r)
            return ((answer as? HTTPURLResponse)?.statusCode ?? 0, data)
        }
        do {
            // OpenRouter lists its models to anyone, so the key is checked on its own page.
            let openRouter = server.host?.lowercased() == "openrouter.ai"
            if openRouter {
                let (code, _) = try await get("key")
                if let bad = refusal(code) { return KeyCheck(ok: false, line: bad) }
            }
            let (code, data) = try await get("models")
            if let bad = refusal(code) { return KeyCheck(ok: false, line: openRouter ? "The key works, but the model list did not load." : bad) }
            let rows = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["data"] as? [[String: Any]] ?? []
            let names = rows.compactMap { $0["id"] as? String }
            let wanted = model.trimmingCharacters(in: .whitespacesAndNewlines)
            // Gemini lists names as "models/gemini-...", and both forms work.
            if !wanted.isEmpty, !names.isEmpty, !names.contains(wanted), !names.contains("models/" + wanted) {
                return KeyCheck(ok: false, line: "The key works, but this server has no model \(wanted.prefix(60)).")
            }
            return KeyCheck(ok: true, line: wanted.isEmpty || names.isEmpty ? "The key works." : "The key works and the model is there.")
        } catch {
            return KeyCheck(ok: false, line: KeyHelp.scrub(plain(error).localizedDescription, key: key))
        }
    }

    private static func refusal(_ code: Int) -> String? {
        switch code {
        case 200: nil
        case 401, 403: "The server did not accept this key."
        case 402: "The key works, but the account has no credit left."
        case 429: "The account reached its limit. Wait a little and test again."
        case 404: "The address is wrong. Check it ends in /v1 or the provider's path."
        default: "The server answered with error \(code)."
        }
    }
}
