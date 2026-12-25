#if !os(macOS) || !arch(arm64)
#error("OsmoDive requires macOS on Apple silicon (arm64).")
#endif

import AppKit

/// Brings Dive forward. macOS 14 replaced `activate(ignoringOtherApps:)` with `activate()`.
@MainActor
func bringForward() {
    if #available(macOS 14, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
}
