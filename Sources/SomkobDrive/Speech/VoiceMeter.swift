import Combine
import Foundation

/// A short history of display levels only. Feed it the peak of the RMS
/// windows already computed by SpeechBoundary, never the microphone buffer.
@MainActor
final class VoiceMeter: ObservableObject {
    private static let silence = [CGFloat](repeating: 0, count: 16)
    @Published private(set) var samples: [CGFloat] = VoiceMeter.silence

    private var listening = false
    private var peak: Float = 0
    private var nextUpdate: TimeInterval = 0

    func start() {
        stop()
        listening = true
    }

    func stop() {
        listening = false
        peak = 0
        nextUpdate = 0
        if samples != Self.silence { samples = Self.silence }
    }

    func record(_ rms: Float, at now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard listening, now.isFinite else { return }
        if rms.isFinite { peak = max(peak, rms) }
        // Throttle on delivery time so a delayed batch of audio blocks cannot
        // flood the UI. Keep short peaks until the next display update.
        guard now >= nextUpdate else { return }
        nextUpdate = now + 0.05

        // Map -56...-10 dBFS onto the bar height, independently of endpointing.
        let decibels = 20 * log10(max(peak, 0.0001))
        let height = CGFloat(min(1, max(0, (decibels + 56) / 46)))
        peak = 0
        var next = samples
        next.removeFirst()
        next.append(height)
        if next != samples { samples = next }
    }
}
