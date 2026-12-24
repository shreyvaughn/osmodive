import DiveCore
import SwiftUI

/// The floating overlay at the bottom of the screen: what OsmoDive hears, the step it is on, and how to stop it.
struct Overlay: View {
    let state: HUDState
    /// Not observed here: only the indicator redraws on each meter tick.
    let meter: VoiceMeter
    var reply: (Bool) -> Void = { _ in }
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        HStack(alignment: state.rows.isEmpty ? .center : .top, spacing: Space.m) {
            Indicator(phase: state.phase, meter: meter)
            VStack(alignment: .leading, spacing: 3) {
                Text(state.shown)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(state.phase == .question ? nil : 3)
                    // Live words keep the newest end in view; anything else loses its middle, never its end.
                    .truncationMode(state.phase == .listening ? .head : .middle)
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(state.phase == .listening && state.status == "Listening" ? .secondary : .primary)
                if let hint = state.hint {
                    Text(hint).font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
                if !state.rows.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(state.rows) { row in
                            HStack(spacing: 6) {
                                Circle().fill(Color.dive).frame(width: 5, height: 5).accessibilityHidden(true)
                                Text(row.text).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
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
        .padding(.leading, 14).padding(.trailing, state.phase == .question || (state.phase == .working && !state.typing) ? 10 : 18).padding(.vertical, 11)
        .frame(minHeight: 52)
        .glassCard(22, legible: true)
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
        case .working where !state.typing:
            // Not a button: while work runs the overlay lets clicks through, so OsmoDive's own clicks reach the app
            // under it. A click here still lands on the Mac and stops the work, as any click or key press does.
            HStack(spacing: 6) {
                Text("Stop").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                Keycap(state.stopKey)
            }
            .padding(.leading, 10).padding(.trailing, 4).padding(.vertical, 4)
            .background(Color.primary.opacity(0.06), in: Capsule())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(state.stopKey == "esc" ? "Press Escape, any key or click to stop" : "To stop, open the type bar: \(state.stopKey)")
        default: EmptyView()
        }
    }

    private var accessibleText: String {
        var parts = ["OsmoDive", state.title]
        if let hint = state.hint { parts.append(hint) }
        parts += state.rows.map(\.text)
        return parts.joined(separator: ". ")
    }
}

/// The round mark on the left: sound bars while it hears you, a spinner while it works.
private struct Indicator: View {
    let phase: HUDState.Phase
    @ObservedObject var meter: VoiceMeter
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        ZStack {
            Circle().fill(tint.opacity(0.16))
            content
        }
        .frame(width: 30, height: 30)
        .accessibilityHidden(true)
    }

    private var tint: Color {
        switch phase {
        case .listening, .working, .message: .dive
        case .handsFree, .stopped: .red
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
        case .handsFree:
            if still { Circle().fill(tint).frame(width: 10, height: 10) } else { Pulse(tint: tint) }
        case .working:
            if still { Image(systemName: "ellipsis").font(.system(size: 13, weight: .bold)).foregroundStyle(tint) }
            else { Spinner(tint: tint) }
        case .question:
            Image(systemName: "hand.raised.fill").font(.system(size: 13, weight: .semibold)).foregroundStyle(tint)
        case .stopped:
            Image(systemName: "stop.fill").font(.system(size: 11, weight: .bold)).foregroundStyle(tint)
        case .message:
            MarkGlyph(tint: tint).frame(width: 16, height: 16)
        }
    }
}

/// A dot that breathes. Its own view, so it starts fresh each time hands-free shows.
private struct Pulse: View {
    let tint: Color
    @State private var big = false
    var body: some View {
        Circle().fill(tint).frame(width: 10, height: 10)
            .scaleEffect(big ? 1.25 : 0.85)
            .opacity(big ? 1 : 0.7)
            .onAppear { withAnimation(.easeInOut(duration: 0.9).repeatForever()) { big = true } }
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
struct HUDButton: ButtonStyle {
    let primary: Bool
    var tint = Color.dive
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(primary ? Color.white : Color.primary)
            .frame(minWidth: 52).padding(.horizontal, 12).padding(.vertical, 7)
            .background(primary ? AnyShapeStyle(tint) : AnyShapeStyle(Color.primary.opacity(0.1)), in: Capsule())
            .opacity(configuration.isPressed ? 0.75 : 1)
            .contentShape(Capsule())
    }
}
