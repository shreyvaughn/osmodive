import SomkobDriveCore
import SwiftUI

/// The floating overlay at the bottom of the screen: what SomkobDrive hears, the step it is on, and how to stop it.
struct Overlay: View {
    let state: HUDState
    /// Not observed here: only the indicator redraws on each meter tick.
    let meter: VoiceMeter
    var reply: (Bool) -> Void = { _ in }
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        HStack(alignment: state.rows.isEmpty ? .center : .top, spacing: Space.m) {
            Indicator(phase: state.phase, meter: meter, handsFreePaused: state.status.hasPrefix("Hands-free paused"))
            VStack(alignment: .leading, spacing: 3) {
                Text(state.shown)
                    .font(.paper(size: 14, weight: .semibold))
                    .lineLimit(state.phase == .question ? nil : 3)
                    // Live words keep the newest end in view; anything else loses its middle, never its end.
                    .truncationMode(state.phase == .listening ? .head : .middle)
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(state.phase == .listening && state.status == "Listening" ? .secondary : .primary)
                if let hint = state.hint {
                    Text(hint).font(.paper(size: 11.5)).foregroundStyle(.secondary)
                }
                if !state.rows.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(state.rows) { row in
                            HStack(spacing: 6) {
                                Circle().fill(Color.dive).frame(width: 5, height: 5).accessibilityHidden(true)
                                Text(row.text).font(.paper(size: 12)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            }
                        }
                    }.padding(.top, 2)
                }
            }
            .frame(maxWidth: 400, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(accessibleText)
            .accessibilityAddTraits(.updatesFrequently)
            trailing
        }
        .padding(.leading, 14).padding(.trailing, state.phase == .question || state.phase == .working ? 10 : 18).padding(.vertical, 11)
        .frame(minHeight: 52)
        .glassCard(8, legible: true)
        .animation(still ? nil : .spring(response: 0.32, dampingFraction: 0.86), value: state)
        .fixedSize()
    }

    @ViewBuilder private var trailing: some View {
        switch state.phase {
        case .question:
            HStack(spacing: 6) {
                Button("No") { reply(false) }.buttonStyle(HUDButton(primary: false)).accessibilityHint("Escape also says no")
                Button("Yes") { reply(true) }.buttonStyle(HUDButton(primary: true))
            }
        case .working:
            // Not a button: while work runs the overlay lets clicks through, so SomkobDrive's own clicks reach the app
            // under it. A click here still lands on the Mac and stops the work, as any click or key press does.
            HStack(spacing: 6) {
                Text("Stop").font(.paper(size: 12, weight: .medium)).foregroundStyle(.secondary)
                Keycap("esc")
            }
            .padding(.leading, 10).padding(.trailing, 4).padding(.vertical, 4)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 2))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Press Escape, any key or click to stop")
        default: EmptyView()
        }
    }

    private var accessibleText: String {
        var parts = ["SomkobDrive", state.title]
        if let hint = state.hint { parts.append(hint) }
        parts += state.rows.map(\.text)
        return parts.joined(separator: ". ")
    }
}

/// The mark on the left: sound bars while it hears you, a spinner while it works.
private struct Indicator: View {
    let phase: HUDState.Phase
    @ObservedObject var meter: VoiceMeter
    let handsFreePaused: Bool
    @Environment(\.accessibilityReduceMotion) private var still
    private let waveformHeights: [CGFloat] = [5, 8, 12, 16, 21, 16, 12, 18, 24, 15, 20, 27, 17, 22, 14, 19, 24, 14, 11, 16, 8, 5]

    var body: some View {
        ZStack {
            if phase == .handsFree {
                content
                    .padding(.horizontal, 10)
                    .frame(width: 124, height: 30)
                    .background(Color.ink.opacity(0.9), in: Capsule())
            } else {
                Circle().fill(tint.opacity(0.16))
                content
            }
        }
        .frame(width: phase == .handsFree ? 124 : 30, height: 30)
        .accessibilityHidden(true)
    }

    private var tint: Color {
        switch phase {
        case .listening, .working, .message: .ink
        case .handsFree: .paper
        case .stopped: .red
        case .question: .orange
        }
    }

    @ViewBuilder private var content: some View {
        switch phase {
        case .listening:
            HStack(spacing: 1.5) {
                ForEach(Array(meter.samples.suffix(7).enumerated()), id: \.offset) { _, level in
                    Capsule().fill(tint).frame(width: 2, height: 3 + 15 * level)
                }
            }
            .animation(still ? nil : .linear(duration: 0.08), value: meter.samples)
        case .working:
            if still { Image(systemName: "ellipsis").font(.paper(size: 13, weight: .bold)).foregroundStyle(tint) }
            else { Spinner(tint: tint) }
        case .question:
            Image(systemName: "hand.raised.fill").font(.paper(size: 13, weight: .semibold)).foregroundStyle(tint)
        case .stopped:
            Image(systemName: "stop.fill").font(.paper(size: 11, weight: .bold)).foregroundStyle(tint)
        case .handsFree:
            TimelineView(.animation(minimumInterval: 0.1, paused: still || handsFreePaused)) { context in
                let time = (still || handsFreePaused) ? 0 : context.date.timeIntervalSinceReferenceDate * 2.4
                HStack(spacing: 1.5) {
                    Circle().fill(.red).frame(width: 6, height: 6)
                        .padding(.trailing, 4)
                    ForEach(Array(waveformHeights.enumerated()), id: \.offset) { index, height in
                        let movement = 0.55 + 0.45 * abs(sin(time + Double(index) * 0.48))
                        Capsule().fill(tint).frame(width: 2, height: height * movement)
                    }
                }
            }
        case .message:
            AppMark(size: 24)
        }
    }
}

/// A short arc that turns, drawn in the accent colour.
private struct Spinner: View {
    let tint: Color
    @State private var turn = false
    var body: some View {
        Circle().trim(from: 0, to: 0.7)
            .stroke(tint, style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
            .frame(width: 15, height: 15)
            .rotationEffect(.degrees(turn ? 360 : 0))
            .onAppear { withAnimation(.linear(duration: 0.9).repeatForever(autoreverses: false)) { turn = true } }
    }
}

/// The overlay never becomes the key window, so system button styles would look switched off. These look the same always.
private struct HUDButton: ButtonStyle {
    let primary: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.paper(size: 13, weight: .semibold))
            .foregroundStyle(primary ? Color.white : Color.primary)
            .frame(minWidth: 52).padding(.horizontal, 12).padding(.vertical, 7)
            .background(primary ? AnyShapeStyle(Color.dive) : AnyShapeStyle(Color.primary.opacity(0.1)), in: RoundedRectangle(cornerRadius: 2))
            .opacity(configuration.isPressed ? 0.75 : 1)
            .contentShape(Rectangle())
    }
}
