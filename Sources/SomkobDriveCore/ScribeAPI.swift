import Foundation

/// Speech transcription only. No agent, screen, or computer tools are sent here.
public enum ScribeAPI {
    public static let host = "api.elevenlabs.io"
    public static let maximumSamples = 45 * 16000
    public static func request(pcm: Data, key: String, boundary: String = UUID().uuidString) -> URLRequest {
        var request = URLRequest(url: URL(string: "https://api.elevenlabs.io/v1/speech-to-text")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue(key, forHTTPHeaderField: "xi-api-key")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        var data = Data()
        func field(_ name: String, _ value: String) {
            data.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        field("model_id", "scribe_v3")
        field("language_code", "th")
        field("secondary_language_codes", "en")
        field("file_format", "pcm_s16le_16")
        field("tag_audio_events", "false")
        field("diarize", "false")
        field("timestamps_granularity", "none")
        data.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"speech.pcm\"\r\nContent-Type: application/octet-stream\r\n\r\n".utf8))
        data.append(pcm)
        data.append(Data("\r\n--\(boundary)--\r\n".utf8))
        request.httpBody = data
        return request
    }

    public struct Failure: LocalizedError {
        public let message: String
        public var errorDescription: String? { message }
        public init(_ message: String) { self.message = message }
    }
    public static func transcript(_ data: Data, status: Int) throws -> String {
        // Do not display the provider's error body: it can contain credentials or speech.
        guard (200..<300).contains(status) else {
            switch status {
            case 401, 403: throw Failure("ElevenLabs rejected the key. Check its Speech to Text permission in ElevenLabs.")
            case 402: throw Failure("ElevenLabs needs credits. Check your account balance.")
            case 429: throw Failure("ElevenLabs is busy or out of quota. Wait before trying again.")
            default: throw Failure("ElevenLabs transcription failed (HTTP \(status)). Please try again.")
            }
        }
        guard let row = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let text = row["text"] as? String else { throw Failure("ElevenLabs returned no transcript. Please repeat your request.") }
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count <= 1400 else { throw Failure("The spoken request is too long. Try a shorter instruction.") }
        return clean
    }
}
