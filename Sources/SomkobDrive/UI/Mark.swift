import AppKit
import SwiftUI

/// The SomkobDrive mark from Support/Dive.icns: five rounded sound bars, the middle one tallest and raised, and a dot under it.
/// Numbers are the icon's own, in its 1024-point square, so every size draws the same shape.
enum Mark {
    /// The dark tile in the icon.
    static let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    /// The bars and the dot together.
    static let glyph = CGRect(x: 216, y: 228, width: 592, height: 561)
    static let barWidth: CGFloat = 77
    static let bars: [(x: CGFloat, top: CGFloat, bottom: CGFloat)] = [(216, 447, 576), (345, 370, 653), (473, 228, 512), (603, 370, 653), (731, 447, 576)]
    static let dot = (x: CGFloat(512), y: CGFloat(705), r: CGFloat(84))

    /// How the dot looks in a state.
    enum Dot { case solid, ring, three }

    /// Maps icon points into `rect`, fitting `from` inside it and centring it.
    static func map(_ from: CGRect, into rect: CGRect) -> (CGRect) -> CGRect {
        let s = min(rect.width / from.width, rect.height / from.height)
        let ox = rect.midX - from.width * s / 2, oy = rect.midY - from.height * s / 2
        return { r in CGRect(x: ox + (r.minX - from.minX) * s, y: oy + (r.minY - from.minY) * s, width: r.width * s, height: r.height * s) }
    }

    static func barRects(_ f: (CGRect) -> CGRect) -> [CGRect] { bars.map { f(CGRect(x: $0.x, y: $0.top, width: barWidth, height: $0.bottom - $0.top)) } }
    static func dotRect(_ f: (CGRect) -> CGRect) -> CGRect { f(CGRect(x: dot.x - dot.r, y: dot.y - dot.r, width: dot.r * 2, height: dot.r * 2)) }

    /// The menu bar picture: a template image, so macOS colours it for a light or dark bar.
    /// Idle shows dim bars and a dot, like the app icon. Bars light up while SomkobDrive hears you, the dot opens to a ring
    /// in hands-free, and three dots show while it works.
    static func menuBar(bars lit: Bool, dot: Dot, label: String) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: true) { bounds in
            let f = map(glyph, into: bounds.insetBy(dx: 0.5, dy: 0.5))
            NSColor.black.withAlphaComponent(lit ? 1 : 0.5).setFill()
            // Bars a little wider than the icon's, to match the weight of other menu bar symbols.
            for bar in barRects(f) {
                let r = bar.insetBy(dx: -bar.width * 0.12, dy: 0)
                NSBezierPath(roundedRect: r, xRadius: r.width / 2, yRadius: r.width / 2).fill()
            }
            NSColor.black.setFill()
            let d = dotRect(f)
            switch dot {
            case .solid: NSBezierPath(ovalIn: d).fill()
            case .ring:
                let ring = NSBezierPath(ovalIn: d.insetBy(dx: 0.6, dy: 0.6)); ring.lineWidth = 1.2
                NSColor.black.setStroke(); ring.stroke()
            case .three:
                let r = d.width * 0.36, gap = d.width * 0.95
                for n in -1...1 { NSBezierPath(ovalIn: CGRect(x: d.midX + CGFloat(n) * gap - r, y: d.midY - r, width: r * 2, height: r * 2)).fill() }
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = label
        return image
    }
}

/// The bars and dot in one colour, for the overlay and other small places.
struct MarkGlyph: View {
    var tint: Color
    var bars: Double = 0.55
    var dot: Mark.Dot = .solid
    var body: some View {
        Canvas { ctx, size in
            let f = Mark.map(Mark.glyph, into: CGRect(origin: .zero, size: size))
            for r in Mark.barRects(f) { ctx.fill(Path(roundedRect: r, cornerRadius: r.width / 2), with: .color(tint.opacity(bars))) }
            let d = Mark.dotRect(f)
            switch dot {
            case .solid: ctx.fill(Path(ellipseIn: d), with: .color(tint))
            case .ring: ctx.stroke(Path(ellipseIn: d.insetBy(dx: 0.6, dy: 0.6)), with: .color(tint), lineWidth: 1.2)
            case .three:
                let r = d.width * 0.36, gap = d.width * 0.95
                for n in -1...1 { ctx.fill(Path(ellipseIn: CGRect(x: d.midX + CGFloat(n) * gap - r, y: d.midY - r, width: r * 2, height: r * 2)), with: .color(tint)) }
            }
        }
        .accessibilityHidden(true)
    }
}

/// The user-provided frog, framed in Liquid Glass, shared with the Finder and Dock icon.
struct AppMark: View {
    var size: CGFloat = 52
    private static let image: NSImage? = {
        guard let url = Bundle.main.url(forResource: "SomkobDriveIcon", withExtension: "icns") else { return nil }
        return NSImage(contentsOf: url)
    }()
    var body: some View {
        Group {
            if let image = Self.image {
                Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
            } else {
                MarkGlyph(tint: .primary)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
