import Foundation

/// A conservative end-of-turn gate for paid batch transcription. Brief pauses keep one request intact.
public struct ScribeEndpoint: Sendable {
    public enum Event: Equatable, Sendable {
        case none, began, discarded, tooLong
        case utterance([Float])
    }
    public static let pause = 1.0
    private var samples: [Float] = []
    private var active = false
    private var onset = 0.0
    public init() {}
    public mutating func reset() { samples.removeAll(keepingCapacity: true); active = false; onset = 0 }
    public mutating func feed(_ audio: [Float], began: Bool, voiced: Bool, quiet: Double, onset: Double, lastVoice: Double) -> Event {
        samples += audio
        let starting = began && !active
        if starting { active = true; self.onset = onset }
        guard active else {
            // Preserve the first syllable, but never accumulate or upload a silent room.
            if samples.count > 8000 { samples.removeFirst(samples.count - 8000) }
            return .none
        }
        guard samples.count <= 40 * 16000 else { reset(); return .tooLong }
        if !voiced, quiet >= 0.35, lastVoice - self.onset < 0.15 { reset(); return .discarded }
        if !voiced, quiet >= Self.pause {
            let result = samples
            reset()
            return .utterance(result)
        }
        return starting ? .began : .none
    }
}

/// At most one upload and two waiting turns. Reset invalidates every old response.
public struct ScribeTurnQueue: Sendable {
    public struct Turn: Sendable {
        public let id: UUID
        public let samples: [Float]
        public let quiet: Double
    }
    private var waiting: [Turn] = []
    private var active: UUID?
    public init() {}
    public mutating func enqueue(_ samples: [Float], quiet: Double) -> Bool {
        guard waiting.count + (active == nil ? 0 : 1) < 3 else { return false }
        waiting.append(Turn(id: UUID(), samples: samples, quiet: quiet))
        return true
    }
    public mutating func next() -> Turn? {
        guard active == nil, !waiting.isEmpty else { return nil }
        let turn = waiting.removeFirst(); active = turn.id; return turn
    }
    public mutating func complete(_ id: UUID) -> Bool {
        guard active == id else { return false }
        active = nil; return true
    }
    public mutating func reset() { waiting.removeAll(); active = nil }
}
