import Foundation

/// A speech-to-speech model from another company. The owner connects it with their own key.
/// It hears the owner, talks back, and drives SomkobDrive only through the tools in `VoiceTools`.
/// `local` is SomkobDrive's own speech on this Mac, the default.
public enum VoiceProvider: String, Codable, CaseIterable, Sendable {
    case local, gemini, elevenlabs, openai

    public var title: String {
        switch self {
        case .local: "SomkobDrive (on this Mac)"
        case .gemini: "Gemini Live"
        case .elevenlabs: "ElevenLabs Agents"
        case .openai: "OpenAI Realtime"
        }
    }

    /// Who hears the owner's voice and bills them.
    public var company: String {
        switch self {
        case .local: ""
        case .gemini: "Google"
        case .elevenlabs: "ElevenLabs"
        case .openai: "OpenAI"
        }
    }

    /// The server the key belongs to. Keys are saved per server, like the API keys for text models, so a key never goes anywhere else.
    public var host: String? {
        switch self {
        case .local: nil
        case .gemini: "generativelanguage.googleapis.com"
        case .elevenlabs: "api.elevenlabs.io"
        case .openai: "api.openai.com"
        }
    }

    public var defaultModel: String {
        switch self {
        case .gemini: "gemini-live-1"
        case .openai: "gpt-realtime-2.1"
        case .local, .elevenlabs: ""
        }
    }

    /// Sample rate of the microphone sound it takes, until the server says otherwise.
    public var inputRate: Int { self == .openai ? 24000 : 16000 }
    /// Sample rate of the speech it sends, until the server says otherwise.
    public var outputRate: Int { self == .elevenlabs ? 16000 : 24000 }
}

public struct VoiceError: LocalizedError, Equatable, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// The voice the owner picked, saved without the key. The key stays in the keychain.
public struct VoiceChoice: Codable, Equatable, Sendable {
    public var provider: VoiceProvider
    /// Gemini and OpenAI: the model. Empty means the default.
    public var model: String
    /// ElevenLabs: the agent the owner made with SomkobDrive's tools.
    public var agent: String

    public init(_ provider: VoiceProvider = .local, model: String = "", agent: String = "") {
        self.provider = provider; self.model = model; self.agent = agent
    }

    public var resolvedModel: String {
        let m = model.trimmingCharacters(in: .whitespacesAndNewlines)
        return m.isEmpty ? provider.defaultModel : m
    }

    /// Names go into a web address, so only plain ones get in.
    public func check() throws {
        func plain(_ s: String) -> Bool { s.range(of: #"^[A-Za-z0-9._\-]{1,120}$"#, options: .regularExpression) != nil }
        switch provider {
        case .local: return
        case .gemini, .openai:
            guard plain(resolvedModel) else { throw VoiceError("That model name is not valid.") }
        case .elevenlabs:
            guard plain(agent.trimmingCharacters(in: .whitespacesAndNewlines)) else { throw VoiceError("Paste the ID of your ElevenLabs agent first.") }
        }
    }
}

/// How SomkobDrive reaches each provider. Sources are in docs/VOICE.md.
public enum VoiceWire {
    /// The request that opens the conversation. ElevenLabs with a key needs `signed` from `signedURLRequest` first.
    public static func socket(_ choice: VoiceChoice, key: String, signed: URL? = nil) throws -> URLRequest {
        try choice.check()
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        switch choice.provider {
        case .local: throw VoiceError("SomkobDrive's own speech needs no connection.")
        case .openai:
            guard !key.isEmpty else { throw VoiceError("Paste your OpenAI API key first.") }
            var c = URLComponents(string: "wss://api.openai.com/v1/realtime")!
            c.queryItems = [URLQueryItem(name: "model", value: choice.resolvedModel)]
            var r = URLRequest(url: c.url!)
            r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            return r
        case .gemini:
            guard !key.isEmpty else { throw VoiceError("Paste your Gemini API key first.") }
            // Google's WebSocket guide passes the key as the `key` query parameter. The connection is encrypted.
            var c = URLComponents(string: "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent")!
            c.queryItems = [URLQueryItem(name: "key", value: key)]
            return URLRequest(url: c.url!)
        case .elevenlabs:
            if let signed {
                guard signed.scheme == "wss", let host = signed.host?.lowercased(), host == "elevenlabs.io" || host.hasSuffix(".elevenlabs.io") else {
                    throw VoiceError("ElevenLabs sent an address that is not its own.")
                }
                return URLRequest(url: signed)
            }
            // A public agent needs no key.
            var c = URLComponents(string: "wss://api.elevenlabs.io/v1/convai/conversation")!
            c.queryItems = [URLQueryItem(name: "agent_id", value: choice.agent.trimmingCharacters(in: .whitespacesAndNewlines))]
            return URLRequest(url: c.url!)
        }
    }

    /// A private ElevenLabs agent: ask for a signed address with the key. It is good for 15 minutes.
    public static func signedURLRequest(agent: String, key: String) throws -> URLRequest {
        try VoiceChoice(.elevenlabs, agent: agent).check()
        var c = URLComponents(string: "https://api.elevenlabs.io/v1/convai/conversation/get-signed-url")!
        c.queryItems = [URLQueryItem(name: "agent_id", value: agent.trimmingCharacters(in: .whitespacesAndNewlines))]
        var r = URLRequest(url: c.url!)
        r.setValue(key.trimmingCharacters(in: .whitespacesAndNewlines), forHTTPHeaderField: "xi-api-key")
        return r
    }

    /// Text from a failed connection, safe to show: the key and any address are taken out.
    public static func scrub(_ text: String, key: String) -> String {
        var t = text
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if k.count >= 4 { t = t.replacingOccurrences(of: k, with: "…") }
        t = t.replacingOccurrences(of: #"(?i)(wss?|https?)://\S+"#, with: "…", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(?i)(key|token|signature|access_token)=[^&\s]+"#, with: "$1=…", options: .regularExpression)
        return String(t.prefix(160))
    }

    public static func signedURL(from data: Data) throws -> URL {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let s = obj["signed_url"] as? String, let url = URL(string: s) else {
            throw VoiceError("ElevenLabs did not send a conversation address.")
        }
        return url
    }
}

/// A tool the voice model asked SomkobDrive to run.
public struct VoiceCall: Equatable, Sendable {
    public let id: String, name: String
    /// Text arguments only. Anything else is dropped.
    public let arguments: [String: String]
    public init(id: String, name: String, arguments: [String: String] = [:]) { self.id = id; self.name = name; self.arguments = arguments }

    static func strings(_ any: Any?) -> [String: String] {
        let obj: [String: Any]? = if let s = any as? String { (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any] } else { any as? [String: Any] }
        return (obj ?? [:]).compactMapValues { $0 as? String }
    }
}

public enum VoiceEvent: Equatable, Sendable {
    /// The conversation is set up. Start the microphone.
    case ready
    /// Speech to play: 16-bit little-endian mono PCM.
    case audio(Data, rate: Int)
    /// The owner talked over it. Stop playing at once.
    case interrupted
    /// The owner started speaking. Their transcript follows.
    case speechStarted
    /// The owner's words, as the provider wrote them down. `final`: a whole utterance. Otherwise a part, until `boundary`.
    /// Empty and final: the provider could not write it down.
    case heard(String, final: Bool)
    /// The provider's turn ended. Later parts of a transcript belong to a new utterance.
    case boundary
    case call(VoiceCall)
    /// Calls the model no longer wants an answer for.
    case cancelled([String])
    /// Something the provider reported. The conversation goes on.
    case problem(String)
    /// The provider will close the conversation soon.
    case closing
}

/// The messages of one provider's realtime WebSocket API. Pure: no network, no audio.
public struct VoiceCodec: Sendable {
    public let provider: VoiceProvider
    public private(set) var inputRate: Int
    public private(set) var outputRate: Int
    private var calls = Set<String>()
    /// OpenAI: one answer at a time. A result that arrives while it talks asks for the next answer when it ends.
    private var responding = false, wantsResponse = false

    public init(_ provider: VoiceProvider) {
        self.provider = provider; inputRate = provider.inputRate; outputRate = provider.outputRate
    }

    /// Messages to send as soon as the socket is open.
    public func opening(model: String, instructions: String = VoiceTools.instructions) -> [String] {
        switch provider {
        case .local: return []
        case .openai:
            let tools: [[String: Any]] = VoiceTools.specs.map { s in
                ["type": "function", "name": s.name, "description": s.description, "parameters": s.schema(upper: false)]
            }
            return [json(["type": "session.update", "session": [
                "type": "realtime", "instructions": instructions, "output_modalities": ["audio"], "tools": tools, "tool_choice": "auto",
                "audio": [
                    // The owner's words written down, so SomkobDrive can check what they said against what the model asks for.
                    "input": ["format": ["type": "audio/pcm", "rate": 24000], "transcription": ["model": "gpt-realtime-whisper"],
                              "turn_detection": ["type": "semantic_vad", "create_response": true, "interrupt_response": true]],
                    "output": ["format": ["type": "audio/pcm", "rate": 24000]],
                ],
            ] as [String: Any]])]
        case .gemini:
            let decls: [[String: Any]] = VoiceTools.specs.map { s in
                var d: [String: Any] = ["name": s.name, "description": s.description]
                if s.parameter != nil { d["parameters"] = s.schema(upper: true) }
                return d
            }
            return [json(["setup": [
                "model": "models/" + model, "generationConfig": ["responseModalities": ["AUDIO"]],
                "systemInstruction": ["parts": [["text": instructions]]], "tools": [["functionDeclarations": decls]],
                "inputAudioTranscription": [String: Any](),
            ] as [String: Any]])]
        case .elevenlabs:
            // The agent's prompt and tools are set in the ElevenLabs dashboard. Overrides would need extra agent settings.
            return [json(["type": "conversation_initiation_client_data"])]
        }
    }

    /// 100 ms or so of microphone sound, 16-bit little-endian mono PCM at `inputRate`.
    public func audio(_ pcm: Data) -> String {
        let b64 = pcm.base64EncodedString()
        switch provider {
        case .local: return ""
        case .openai: return json(["type": "input_audio_buffer.append", "audio": b64])
        case .gemini: return json(["realtimeInput": ["audio": ["data": b64, "mimeType": "audio/pcm;rate=\(inputRate)"]]])
        case .elevenlabs: return json(["user_audio_chunk": b64])
        }
    }

    /// The answer to one tool call.
    public mutating func result(_ call: VoiceCall, _ text: String, failed: Bool = false) -> [String] {
        switch provider {
        case .local: return []
        case .openai:
            return [json(["type": "conversation.item.create", "item": ["type": "function_call_output", "call_id": call.id, "output": text]])] + respond()
        case .gemini:
            let response: [String: Any] = failed ? ["error": text] : ["result": text]
            return [json(["toolResponse": ["functionResponses": [["id": call.id, "name": call.name, "response": response]]]])]
        case .elevenlabs:
            return [json(["type": "client_tool_result", "tool_call_id": call.id, "result": text, "is_error": failed])]
        }
    }

    /// News the model did not ask for: a request that ended after its call returned. Only its number and outcome, never screen text.
    public mutating func note(_ id: Int, failed: Bool) -> [String] {
        let text = "SomkobDrive update: " + VoiceTools.update(id, failed: failed)
        switch provider {
        case .local: return []
        case .openai:
            return [json(["type": "conversation.item.create", "item": ["type": "message", "role": "user", "content": [["type": "input_text", "text": text]]]])] + respond()
        case .gemini: return [json(["realtimeInput": ["text": text]])]
        case .elevenlabs: return [json(["type": "contextual_update", "text": text])]
        }
    }

    private mutating func respond() -> [String] {
        if responding { wantsResponse = true; return [] }
        responding = true
        return [json(["type": "response.create"])]
    }

    /// One message from the server: what happened, and any messages to send straight back.
    public mutating func decode(_ text: String) -> (events: [VoiceEvent], send: [String]) {
        guard let obj = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else { return ([], []) }
        switch provider {
        case .local: return ([], [])
        case .openai: return openAI(obj)
        case .gemini: return (gemini(obj), [])
        case .elevenlabs: return elevenLabs(obj)
        }
    }

    private mutating func fresh(_ call: VoiceCall) -> [VoiceEvent] {
        guard !call.id.isEmpty, calls.insert(call.id).inserted else { return [] }
        return [.call(call)]
    }

    private mutating func openAI(_ o: [String: Any]) -> ([VoiceEvent], [String]) {
        func item(_ i: [String: Any]) -> VoiceCall? {
            guard i["type"] as? String == "function_call", let id = i["call_id"] as? String, let name = i["name"] as? String else { return nil }
            return VoiceCall(id: id, name: name, arguments: VoiceCall.strings(i["arguments"]))
        }
        switch o["type"] as? String ?? "" {
        case "session.updated": return ([.ready], [])
        case "response.output_audio.delta":
            guard let d = (o["delta"] as? String).flatMap({ Data(base64Encoded: $0) }) else { return ([], []) }
            return ([.audio(d, rate: outputRate)], [])
        case "input_audio_buffer.speech_started": return ([.interrupted, .speechStarted], [])
        case "conversation.item.input_audio_transcription.completed":
            return ([.heard((o["transcript"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines), final: true)], [])
        case "conversation.item.input_audio_transcription.failed": return ([.heard("", final: true)], [])
        case "response.created": responding = true; return ([], [])
        case "response.output_item.done":
            guard let call = (o["item"] as? [String: Any]).flatMap(item) else { return ([], []) }
            return (fresh(call), [])
        case "response.done":
            responding = false
            var out: [VoiceEvent] = [.boundary]
            for call in ((o["response"] as? [String: Any])?["output"] as? [[String: Any]] ?? []).compactMap(item) { out += fresh(call) }
            var send: [String] = []
            if wantsResponse { wantsResponse = false; responding = true; send.append(json(["type": "response.create"])) }
            return (out, send)
        case "error":
            let e = o["error"] as? [String: Any]
            return ([.problem(e?["message"] as? String ?? "OpenAI reported an error.")], [])
        default: return ([], [])
        }
    }

    private mutating func gemini(_ o: [String: Any]) -> [VoiceEvent] {
        var out: [VoiceEvent] = []
        if o["setupComplete"] != nil { out.append(.ready) }
        if let content = o["serverContent"] as? [String: Any] {
            if content["interrupted"] as? Bool == true { out += [.interrupted, .boundary] }
            if let t = (content["inputTranscription"] as? [String: Any])?["text"] as? String, !t.trimmingCharacters(in: .whitespaces).isEmpty { out.append(.heard(t, final: false)) }
            for part in (content["modelTurn"] as? [String: Any])?["parts"] as? [[String: Any]] ?? [] {
                guard let inline = part["inlineData"] as? [String: Any], let data = (inline["data"] as? String).flatMap({ Data(base64Encoded: $0) }) else { continue }
                let mime = inline["mimeType"] as? String ?? ""
                if let r = mime.range(of: #"rate=(\d+)"#, options: .regularExpression), let rate = Int(mime[r].dropFirst(5)) { outputRate = rate }
                out.append(.audio(data, rate: outputRate))
            }
            if content["turnComplete"] as? Bool == true { out.append(.boundary) }
        }
        for c in (o["toolCall"] as? [String: Any])?["functionCalls"] as? [[String: Any]] ?? [] {
            guard let id = c["id"] as? String, let name = c["name"] as? String else { continue }
            out += fresh(VoiceCall(id: id, name: name, arguments: VoiceCall.strings(c["args"])))
        }
        if let ids = (o["toolCallCancellation"] as? [String: Any])?["ids"] as? [String] { out.append(.cancelled(ids)) }
        if o["goAway"] != nil { out.append(.closing) }
        return out
    }

    private mutating func elevenLabs(_ o: [String: Any]) -> ([VoiceEvent], [String]) {
        func rate(_ format: Any?) -> Int? {
            guard let f = format as? String, f.hasPrefix("pcm_") else { return nil }
            return Int(f.dropFirst(4))
        }
        switch o["type"] as? String ?? "" {
        case "conversation_initiation_metadata":
            let m = o["conversation_initiation_metadata_event"] as? [String: Any] ?? [:]
            let output = m["agent_output_audio_format"], input = m["user_input_audio_format"]
            // u-law would need another converter. PCM is the default.
            if output != nil && rate(output) == nil || input != nil && rate(input) == nil {
                return ([.problem("Set the agent's audio to PCM in ElevenLabs. SomkobDrive cannot play u-law.")], [])
            }
            outputRate = rate(output) ?? outputRate; inputRate = rate(input) ?? inputRate
            return ([.ready], [json(["type": "contextual_update", "text": VoiceTools.instructions])])
        case "audio":
            guard let d = ((o["audio_event"] as? [String: Any])?["audio_base_64"] as? String).flatMap({ Data(base64Encoded: $0) }) else { return ([], []) }
            return ([.audio(d, rate: outputRate)], [])
        case "user_transcript":
            let t = ((o["user_transcription_event"] as? [String: Any])?["user_transcript"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return (t.isEmpty ? [] : [.heard(t, final: true)], [])
        // The owner started speaking over the agent, or the agent finished its answer.
        case "interruption": return ([.interrupted, .speechStarted], [])
        case "agent_response": return ([.boundary], [])
        case "vad_score":
            let score = (o["vad_score_event"] as? [String: Any])?["vad_score"] as? Double ?? 0
            return (score >= 0.9 ? [.speechStarted] : [], [])
        case "ping":
            let id = (o["ping_event"] as? [String: Any])?["event_id"] ?? 0
            return ([], [json(["type": "pong", "event_id": id])])
        case "client_tool_call":
            guard let c = o["client_tool_call"] as? [String: Any], let id = c["tool_call_id"] as? String, let name = c["tool_name"] as? String else { return ([], []) }
            return (fresh(VoiceCall(id: id, name: name, arguments: VoiceCall.strings(c["parameters"]))), [])
        default: return ([], [])
        }
    }
}

func json(_ obj: Any) -> String {
    guard let d = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .withoutEscapingSlashes]) else { return "{}" }
    return String(decoding: d, as: UTF8.self)
}

/// Sound as 16-bit little-endian PCM, the form all three providers use.
public enum PCM {
    public static func int16(_ samples: [Float]) -> Data {
        var d = Data(capacity: samples.count * 2)
        for s in samples {
            let v = Int16(max(-1, min(1, s.isFinite ? s : 0)) * 32767)
            withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) }
        }
        return d
    }

    public static func floats(_ data: Data) -> [Float] {
        let n = data.count / 2
        var out = [Float](repeating: 0, count: n)
        data.withUnsafeBytes { raw in
            for i in 0..<n {
                let v = Int16(littleEndian: raw.loadUnaligned(fromByteOffset: i * 2, as: Int16.self))
                out[i] = Float(v) / 32768
            }
        }
        return out
    }
}
