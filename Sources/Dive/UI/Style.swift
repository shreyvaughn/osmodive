import AppKit
import DiveCore
import SwiftUI

/// Spacing, type and shared pieces for every OsmoDive screen. Change a value here, not in a view.
enum Space {
    static let xs: CGFloat = 4, s: CGFloat = 8, m: CGFloat = 12, l: CGFloat = 16, xl: CGFloat = 24, xxl: CGFloat = 32
    /// Corner radius of a settings group and of the overlay.
    static let card: CGFloat = 12, tile: CGFloat = 7
}

extension Font {
    static let pageTitle = Font.system(size: 22, weight: .semibold)
    static let rowTitle = Font.system(size: 13, weight: .medium)
    static let rowDetail = Font.system(size: 12)
    static let sectionTitle = Font.system(size: 12, weight: .semibold)
}

extension Color {
    /// The OsmoDive accent, a deep sky blue that reads on light and dark.
    static let dive = Color(nsColor: NSColor(name: "dive") { a in
        a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(red: 0.36, green: 0.62, blue: 1, alpha: 1) : NSColor(red: 0.04, green: 0.42, blue: 0.95, alpha: 1)
    })
    /// A settings group on the window background.
    static let groupFill = Color(nsColor: NSColor(name: "groupFill") { a in
        a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor.white.withAlphaComponent(0.055) : NSColor.white.withAlphaComponent(0.75)
    })
    static let groupStroke = Color(nsColor: NSColor(name: "groupStroke") { a in
        a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor.white.withAlphaComponent(0.08) : NSColor.black.withAlphaComponent(0.07)
    })
}

/// A coloured square with a white symbol, as in System Settings.
struct IconTile: View {
    let symbol: String, tint: Color
    var size: CGFloat = 26
    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
            .fill(tint.gradient)
            .frame(width: size, height: size)
            .overlay(Image(systemName: symbol).font(.system(size: size * 0.5, weight: .semibold)).foregroundStyle(.white))
            .accessibilityHidden(true)
    }
}

/// A titled group of rows. Put a `RowDivider()` between rows.
///
/// To add a setting: put a `SettingRow` (or `ToggleRow`) inside the right `SettingsSection` of a page in
/// HomeWindow.swift. Each page lists its open slots in a comment.
struct SettingsSection<Content: View>: View {
    let title: String?
    var footer: String? = nil
    @ViewBuilder var content: Content

    init(_ title: String? = nil, footer: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title; self.footer = footer; self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            if let title {
                Text(Interface.say(title)).font(.sectionTitle).foregroundStyle(.secondary).padding(.leading, Space.xs).accessibilityAddTraits(.isHeader)
            }
            VStack(spacing: 0) { content }
            .clipShape(RoundedRectangle(cornerRadius: Space.card, style: .continuous))
            .background(Color.groupFill, in: RoundedRectangle(cornerRadius: Space.card, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Space.card, style: .continuous).strokeBorder(Color.groupStroke, lineWidth: 1))
            if let footer {
                Text(Interface.say(footer)).font(.rowDetail).foregroundStyle(.secondary).padding(.horizontal, Space.xs).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// The hairline between two rows of a group, inset past the icon.
struct RowDivider: View {
    var body: some View { Divider().padding(.leading, 50) }
}

/// One line in a settings group: icon, title, a short detail, and a control on the right.
struct SettingRow<Trailing: View>: View {
    let symbol: String, tint: Color, title: String
    var detail: String? = nil
    var badge: String? = nil
    @ViewBuilder var trailing: Trailing

    init(_ title: String, symbol: String, tint: Color, detail: String? = nil, badge: String? = nil, @ViewBuilder trailing: () -> Trailing) {
        self.title = Interface.line(title); self.symbol = symbol; self.tint = tint; self.detail = detail.map { Interface.line($0) }; self.badge = badge; self.trailing = trailing()
    }

    var body: some View {
        HStack(alignment: .center, spacing: Space.m) {
            IconTile(symbol: symbol, tint: tint)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Space.s - 2) {
                    Text(title).font(.rowTitle)
                    if let badge { Badge(badge) }
                }
                if let detail { Text(detail).font(.rowDetail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            trailing
        }
        .padding(.horizontal, Space.m).padding(.vertical, 10)
        .frame(minHeight: 48)
    }
}

extension SettingRow where Trailing == EmptyView {
    init(_ title: String, symbol: String, tint: Color, detail: String? = nil, badge: String? = nil) {
        self.init(title, symbol: symbol, tint: tint, detail: detail, badge: badge) { EmptyView() }
    }
}

/// A setting that is on or off.
struct ToggleRow: View {
    let title: String, symbol: String, tint: Color
    var detail: String? = nil
    var badge: String? = nil
    @Binding var isOn: Bool
    var body: some View {
        let title = Interface.say(title)
        SettingRow(title, symbol: symbol, tint: tint, detail: detail, badge: badge) {
            Toggle(title, isOn: $isOn).toggleStyle(.switch).labelsHidden().controlSize(.small)
                .accessibilityLabel(title).accessibilityHint(detail.map { Interface.line($0) } ?? "")
        }
    }
}

/// A small capsule label, such as "Beta".
struct Badge: View {
    let text: String
    var tint: Color = .secondary
    init(_ text: String, tint: Color = .secondary) { self.text = Interface.say(text); self.tint = tint }
    var body: some View {
        Text(text.uppercased()).font(.system(size: 9, weight: .bold)).kerning(0.4)
            .padding(.horizontal, 5).padding(.vertical, 2)
            .foregroundStyle(tint)
            .background(tint.opacity(0.12), in: Capsule())
    }
}

/// Something needs the owner: a line with an orange mark and one button.
struct Notice: View {
    let text: String
    var button: String? = nil
    var action: () -> Void = {}
    var body: some View {
        HStack(spacing: Space.s) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityHidden(true)
            Text(Interface.line(text)).font(.rowDetail).frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            if let button { Button(Interface.say(button), action: action).controlSize(.small) }
        }
        .padding(.horizontal, Space.m).padding(.vertical, Space.s + 2)
        .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: Space.card - 2, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// A drawn keyboard key.
struct Keycap: View {
    let label: String
    var wide = false
    init(_ label: String, wide: Bool = false) { self.label = label; self.wide = wide }
    var body: some View {
        Text(label).font(.system(size: 11, weight: .semibold, design: .rounded))
            .padding(.horizontal, wide ? 7 : 5).frame(minWidth: 20, minHeight: 20)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)).shadow(color: .black.opacity(0.18), radius: 0, y: 1))
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.primary.opacity(0.14)))
            .accessibilityLabel(label == "⌥" ? "Option" : label)
    }
}

extension View {
    /// Liquid Glass on macOS 26 and later, a material before that. `legible` tints the glass with the window colour,
    /// for text that floats over any app.
    @ViewBuilder func glassCard(_ radius: CGFloat, legible: Bool = false) -> some View {
        if #available(macOS 26, *) {
            background(legible ? Color(nsColor: .windowBackgroundColor).opacity(0.62) : .clear, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
        } else {
            background(.regularMaterial, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
        }
    }
}

/// Lays out small items left to right and wraps them onto new lines, like words.
struct Flow: Layout {
    var spacing: CGFloat = 6
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        let rows = arrange(proposal.width ?? .infinity, subviews)
        return CGSize(width: rows.map(\.width).max() ?? 0, height: rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0)))
    }
    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        var y = bounds.minY
        for row in arrange(bounds.width, subviews) {
            var x = bounds.minX
            for n in row.items {
                let size = subviews[n].sizeThatFits(.unspecified)
                subviews[n].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }
    private func arrange(_ width: CGFloat, _ subviews: Subviews) -> [(items: [Int], width: CGFloat, height: CGFloat)] {
        var rows: [(items: [Int], width: CGFloat, height: CGFloat)] = []
        for (n, view) in subviews.enumerated() {
            let size = view.sizeThatFits(.unspecified)
            if let last = rows.indices.last, rows[last].width + spacing + size.width <= width {
                rows[last].items.append(n); rows[last].width += spacing + size.width; rows[last].height = max(rows[last].height, size.height)
            } else { rows.append(([n], size.width, size.height)) }
        }
        return rows
    }
}
