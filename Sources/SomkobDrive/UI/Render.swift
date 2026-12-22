import AppKit
import SomkobDriveCore
import SwiftUI

/// `Dive --render-ui[=name]` draws every screen and state, light and dark, to <per-user temp>/osmodive-ui/<name>/ and quits.
/// It starts no AI session, microphone or speech helper, shows nothing on screen and never touches the mouse.
@MainActor enum UIRender {
    /// The per-user temporary folder ($TMPDIR), never shared /tmp, so another user cannot plant the base.
    static let base = FileManager.default.temporaryDirectory.appendingPathComponent("osmodive-ui", isDirectory: true).standardizedFileURL

    /// The folder name after `=`. Letters, digits, dot, dash and underscore only, and never "." or "..".
    static func name(_ arguments: [String] = CommandLine.arguments) -> String? {
        let given = arguments.first { $0.hasPrefix("--render-ui") }?.split(separator: "=", maxSplits: 1).dropFirst().first.map(String.init) ?? "after"
        return RenderName.valid(given) ? given : nil
    }

    static func refuse(_ why: String) -> Never { print(why); exit(2) }

    static func run() {
        PaperTheme.registerFonts()
        guard let name = name() else { refuse("Use --render-ui=<name> with letters, digits, dot, dash or underscore.") }
        let folder: URL
        do { folder = try RenderName.prepare(base: base, name: name) } catch { refuse("\(error)") }
        for dark in [false, true] {
            for (title, view) in Gallery.screens() {
                shot(view, to: folder.appendingPathComponent("\(title)-\(dark ? "dark" : "light").png"), dark: dark)
            }
        }
        for dark in [false, true] {
            let window = makeHomeWindow(HomeWindow(engine: PreviewModel(), permissions: Permissions(trusted: true, sees: true, hears: nil), connections: Connections(claude: .ready, chatgpt: .signedOut)))
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.setFrameOrigin(NSPoint(x: -30000, y: -30000))
            window.orderFrontRegardless()
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
            if let image = composited(window), let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) {
                try? png.write(to: folder.appendingPathComponent("window-real-chrome-\(dark ? "dark" : "light").png"))
            }
            window.orderOut(nil); window.close()
        }
        print("Wrote \((try? FileManager.default.contentsOfDirectory(atPath: folder.path).count) ?? 0) pictures to \(folder.path)")
        exit(0)
    }

    /// Draws in a window far off every screen, so the owner never sees it.
    private static func shot(_ view: AnyView, to file: URL, dark: Bool) {
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: view.environment(\.colorScheme, dark ? .dark : .light))
        host.appearance = appearance
        let size = host.fittingSize
        let window = NSWindow(contentRect: NSRect(x: -30000, y: -30000, width: size.width, height: size.height), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = appearance
        window.backgroundColor = .clear
        window.isOpaque = false
        window.contentView = host
        window.setFrame(NSRect(x: -30000, y: -30000, width: size.width, height: size.height), display: true)
        window.orderFrontRegardless()
        RunLoop.current.run(until: Date().addingTimeInterval(0.35))
        host.layoutSubtreeIfNeeded()
        // The window server draws Liquid Glass, so ask it for the window first. Our own window needs no permission.
        if let image = composited(window), let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) {
            try? png.write(to: file)
        } else if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: file)
        }
        window.orderOut(nil)
        window.close()
    }

    /// CGWindowListCreateImage is hidden from Swift on new SDKs, so it is looked up by name.
    private static func composited(_ window: NSWindow) -> CGImage? {
        typealias Grab = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let handle = dlopen(nil, RTLD_NOW), let symbol = dlsym(handle, "CGWindowListCreateImage") else { return nil }
        let grab = unsafeBitCast(symbol, to: Grab.self)
        // .optionIncludingWindow, .boundsIgnoreFraming | .bestResolution
        return grab(.null, 1 << 3, UInt32(window.windowNumber), 1 << 0 | 1 << 3)?.takeRetainedValue()
    }
}
