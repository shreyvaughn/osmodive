#if !os(macOS) || !arch(arm64)
#error("OsmoDive requires macOS on Apple silicon (arm64).")
#endif

/// Compile-time platform identity for OsmoDive (exclusive to macOS on Apple silicon).
public enum Platform {
    public static let os = "macos"
    public static let arch = "arm64"
}
