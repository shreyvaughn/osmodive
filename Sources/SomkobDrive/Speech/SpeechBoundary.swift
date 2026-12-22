import AVFoundation
import Accelerate
import Foundation

/// A microphone tap can return a much larger block than was requested.
/// Inspect it in short windows so a single loud click cannot open a turn.
struct SpeechBoundary {
    enum Edge: Equatable { case began, ended }
    private var noise: Float = 0.001
    private var above = 0.0
    private(set) var voiced = false
    private(set) var onset: TimeInterval?
    private(set) var lastVoice: TimeInterval?
    private(set) var quiet = 0.0

    mutating func observe(rms: Float, seconds: TimeInterval, end: TimeInterval) -> Edge? {
        // Require roughly 12 dB above the room floor to start. Hysteresis helps
        // quiet syllables keep an active utterance open.
        let threshold = voiced ? max(0.0025, noise * 2) : max(0.006, noise * 4)
        if rms >= threshold {
            above += seconds
            quiet = 0
            lastVoice = end
            if !voiced && above >= 0.039 {
                voiced = true
                onset = end - above
                return .began
            }
        } else {
            if !voiced { noise += (min(rms, 0.008) - noise) * 0.04 }
            above = 0
            quiet += seconds
            if voiced && quiet >= 0.119 {
                voiced = false
                return .ended
            }
        }
        return nil
    }

    /// The caller checks for an endpoint once after processing the entire block.
    mutating func inspect(_ buffer: AVAudioPCMBuffer, end: TimeInterval) -> (edges: [Edge], peak: Float) {
        guard let samples = buffer.floatChannelData?[0] else { return ([], 0) }
        var peak: Float = 0
        let rate = buffer.format.sampleRate
        let count = Int(buffer.frameLength)
        let step = max(1, Int(rate / 100))
        var edges = [Edge]()
        for start in stride(from: 0, to: count, by: step) {
            let n = min(count - start, step)
            var rms: Float = 0
            vDSP_rmsqv(samples + start * buffer.stride, vDSP_Stride(buffer.stride), &rms, vDSP_Length(n))
            if rms.isFinite { peak = max(peak, rms) }
            let timestamp = end - Double(count - start - n) / rate
            if let edge = observe(rms: rms, seconds: Double(n) / rate, end: timestamp) { edges.append(edge) }
        }
        return (edges, peak)
    }

    static func stops(_ value: String) -> Bool {
        ["stop", "stop now", "cancel", "stop openskydive", "stop open skydive", "please stop"]
            .contains(value.searchKey)
    }

    /// Dive only uses hold to talk, so silence never ends a request.
    static func delay(for raw: String) -> TimeInterval? { nil }

    func ready(delay: TimeInterval?, stableFor: TimeInterval, holding: Bool) -> Bool {
        guard let delay, !holding, !voiced, lastVoice != nil else { return false }
        return quiet >= delay && stableFor >= 0.10
    }
}

/// AVAudioEngine reuses tap memory. Every accepted block has one private copy
/// that remains immutable while the consumer and the recognizer read it.
struct SpeechBlock: @unchecked Sendable {
    let buffer: AVAudioPCMBuffer
    let time: TimeInterval
    let receivedAt: TimeInterval

    init?(_ source: AVAudioPCMBuffer, time: TimeInterval) {
        guard source.frameLength > 0, source.format.commonFormat == .pcmFormatFloat32,
            let copy = AVAudioPCMBuffer(pcmFormat: source.format, frameCapacity: source.frameLength)
        else { return nil }
        copy.frameLength = source.frameLength
        let origin = UnsafeMutableAudioBufferListPointer(source.mutableAudioBufferList)
        let target = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        guard origin.count == target.count else { return nil }
        for i in origin.indices {
            guard let src = origin[i].mData, let dst = target[i].mData,
                origin[i].mDataByteSize == target[i].mDataByteSize
            else { return nil }
            memcpy(dst, src, Int(origin[i].mDataByteSize))
        }
        buffer = copy
        self.time = time
        receivedAt = ProcessInfo.processInfo.systemUptime
    }
}
