import CoreText
import AppKit
import SwiftUI

/// Spacing, type and shared pieces for every SomkobDrive screen. Change a value here, not in a view.
enum Space {
    static let xs: CGFloat = 4, s: CGFloat = 8, m: CGFloat = 12, l: CGFloat = 16, xl: CGFloat = 24, xxl: CGFloat = 32
    /// Corner radius of a settings group and of the overlay.
    static let card: CGFloat = 12, tile: CGFloat = 7
}

/// Paper & ink, adapted from the supplied DESIGN.md for a native Mac app.
enum PaperTheme {
    private static var fontsRegistered = false
    static func registerFonts() {
        guard !fontsRegistered else { return }
        fontsRegistered = true
        guard let folder = Bundle.main.resourceURL?.appendingPathComponent("Fonts"),
              let urls = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return }
        for url in urls where url.pathExtension == "ttf" {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }
}

extension Font {
    static func paper(size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
        if design == .monospaced { return .system(size: size, weight: weight, design: design) }
        let face = weight == .bold || weight == .heavy ? "Bold" : weight == .semibold ? "Semibold" : weight == .medium ? "Medium" : "Regular"
        let descriptor = NSFontDescriptor(name: "Uncut-Sans-\(face)", size: size).addingAttributes([
            .cascadeList: [NSFontDescriptor(name: "NotoSansThai-Regular", size: size)]
        ])
        return Font(NSFont(descriptor: descriptor, size: size) ?? NSFont.systemFont(ofSize: size))
    }
    static let pageTitle = Font.paper(size: 36)
    static let rowTitle = Font.paper(size: 14, weight: .medium)
    static let rowDetail = Font.paper(size: 12.5)
    static let sectionTitle = Font.paper(size: 10, weight: .medium)
}

extension Color {
    static let paper = Color(red: 241/255, green: 240/255, blue: 235/255)
    static let paperCanvas = Color(red: 234/255, green: 233/255, blue: 226/255)
    static let ink = Color(red: 27/255, green: 28/255, blue: 26/255)
    static let paperMuted = Color(red: 98/255, green: 100/255, blue: 93/255)
    static let paperLine = Color(red: 207/255, green: 208/255, blue: 198/255)
    static let dive = Color(red: 52/255, green: 60/255, blue: 48/255)
    static let groupFill = Color.paper
    static let groupStroke = Color.paperLine
}

struct PaperButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.paper(size: 12, weight: .medium))
            .foregroundStyle(Color.ink.opacity(enabled ? 1 : 0.35))
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(configuration.isPressed ? Color.paperCanvas : Color.paper, in: RoundedRectangle(cornerRadius: 2))
            .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(Color.paperLine, lineWidth: 1))
            .contentShape(Rectangle())
    }
}

/// A quiet monochrome symbol; colour remains reserved for functional status.
struct IconTile: View {
    let symbol: String, tint: Color
    var size: CGFloat = 26
    var body: some View {
        Image(systemName: symbol)
            .font(.paper(size: size * 0.64, weight: .regular))
            .foregroundStyle(Color.ink)
            .frame(width: size, height: size)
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
                Text(title.uppercased()).font(.sectionTitle).kerning(1.4).foregroundStyle(Color.paperMuted).accessibilityAddTraits(.isHeader)
            }
            VStack(spacing: 0) { content }
            .padding(.vertical, 4)
            .overlay(alignment: .top) { Rectangle().fill(Color.paperLine).frame(height: 1) }
            .overlay(alignment: .bottom) { Rectangle().fill(Color.paperLine).frame(height: 1) }
            if let footer {
                Text(footer).font(.paper(size: 11.5)).foregroundStyle(Color.paperMuted).lineSpacing(3).padding(.top, 5).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// The hairline between two rows of a group, inset past the icon.
struct RowDivider: View {
    var body: some View { Rectangle().fill(Color.paperLine.opacity(0.65)).frame(height: 1).padding(.leading, 40) }
}

/// One line in a settings group: icon, title, a short detail, and a control on the right.
struct SettingRow<Trailing: View>: View {
    let symbol: String, tint: Color, title: String
    var detail: String? = nil
    var badge: String? = nil
    @ViewBuilder var trailing: Trailing

    init(_ title: String, symbol: String, tint: Color, detail: String? = nil, badge: String? = nil, @ViewBuilder trailing: () -> Trailing) {
        self.title = title; self.symbol = symbol; self.tint = tint; self.detail = detail; self.badge = badge; self.trailing = trailing()
    }

    var body: some View {
        HStack(alignment: .center, spacing: Space.m) {
            IconTile(symbol: symbol, tint: tint)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Space.s - 2) {
                    Text(title).font(.rowTitle)
                    if let badge { Badge(badge) }
                }
                if let detail { Text(detail).font(.rowDetail).foregroundStyle(Color.paperMuted).lineSpacing(3).fixedSize(horizontal: false, vertical: true) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            trailing
        }
        .padding(.horizontal, 0).padding(.vertical, 15)
        .frame(minHeight: 60)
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
        SettingRow(title, symbol: symbol, tint: tint, detail: detail, badge: badge) {
            Toggle(title, isOn: $isOn).toggleStyle(.switch).labelsHidden().controlSize(.small)
                .accessibilityLabel(title).accessibilityHint(detail ?? "")
        }
    }
}

/// A small capsule label, such as "Beta".
struct Badge: View {
    let text: String
    var tint: Color = .secondary
    init(_ text: String, tint: Color = .secondary) { self.text = text; self.tint = tint }
    var body: some View {
        Text(text.uppercased()).font(.paper(size: 9, weight: .bold)).kerning(0.4)
            .padding(.horizontal, 5).padding(.vertical, 2)
            .foregroundStyle(tint)
            .background(Color.paperCanvas, in: RoundedRectangle(cornerRadius: 2))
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
            Text(text).font(.rowDetail).frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            if let button { Button(button, action: action).controlSize(.small) }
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
        Text(label).font(.paper(size: 11, weight: .semibold, design: .rounded))
            .padding(.horizontal, wide ? 7 : 5).frame(minWidth: 20, minHeight: 20)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 2))
            .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(Color.paperLine))
            .accessibilityLabel(label == "⌥" ? "Option" : label)
    }
}

extension View {
    /// An opaque paper surface keeps floating status readable over any app.
    @ViewBuilder func glassCard(_ radius: CGFloat, legible: Bool = false) -> some View {
        self.background(Color.paper, in: RoundedRectangle(cornerRadius: min(radius, 8)))
            .overlay(RoundedRectangle(cornerRadius: min(radius, 8)).strokeBorder(Color.paperLine, lineWidth: 1))
            .foregroundStyle(Color.ink)
            .environment(\.colorScheme, .light)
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
