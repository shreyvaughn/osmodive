import AppKit

/// Brings Dive forward. macOS 14 replaced `activate(ignoringOtherApps:)` with `activate()`.
@MainActor
func bringForward() {
    if #available(macOS 14, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
}
