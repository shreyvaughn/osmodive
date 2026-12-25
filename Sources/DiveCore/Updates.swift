import Foundation

/// A version such as 0.6.0. Build data after "+" is ignored, and a pre-release ("-beta.1") is older than its release.
public struct SemVer: Comparable, CustomStringConvertible, Sendable {
    public let major: Int, minor: Int, patch: Int
    public let pre: [String]

    public init?(_ text: String) {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("v") || s.hasPrefix("V") { s.removeFirst() }
        if let plus = s.firstIndex(of: "+") { s = String(s[..<plus]) }
        var pre: [String] = []
        if let dash = s.firstIndex(of: "-") {
            pre = s[s.index(after: dash)...].split(separator: ".", omittingEmptySubsequences: false).map(String.init)
            guard !pre.contains(where: \.isEmpty) else { return nil }
            s = String(s[..<dash])
        }
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return nil }
        var n: [Int] = []
        for p in parts {
            guard !p.isEmpty, p.allSatisfy(\.isASCII), p.allSatisfy(\.isNumber), let v = Int(p) else { return nil }
            n.append(v)
        }
        while n.count < 3 { n.append(0) }
        (major, minor, patch, self.pre) = (n[0], n[1], n[2], pre)
    }

    public var description: String { "\(major).\(minor).\(patch)" + (pre.isEmpty ? "" : "-" + pre.joined(separator: ".")) }

    public static func < (a: SemVer, b: SemVer) -> Bool {
        if (a.major, a.minor, a.patch) != (b.major, b.minor, b.patch) { return (a.major, a.minor, a.patch) < (b.major, b.minor, b.patch) }
        if a.pre.isEmpty || b.pre.isEmpty { return !a.pre.isEmpty && b.pre.isEmpty }
        for (x, y) in zip(a.pre, b.pre) where x != y {
            switch (Int(x), Int(y)) {
            case let (i?, j?): return i < j
            case (_?, nil): return true
            case (nil, _?): return false
            default: return x < y
            }
        }
        return a.pre.count < b.pre.count
    }

    public static func == (a: SemVer, b: SemVer) -> Bool { !(a < b) && !(b < a) }
}

/// The newest GitHub Release, as far as an update needs it.
public struct Release: Decodable, Sendable {
    public struct Asset: Decodable, Sendable, Equatable {
        public let name: String
        public let size: Int
        public let url: String
        /// "sha256:..." when GitHub has it.
        public let digest: String?
        enum CodingKeys: String, CodingKey { case name, size, digest, url = "browser_download_url" }
        public init(name: String, size: Int, url: String, digest: String? = nil) { (self.name, self.size, self.url, self.digest) = (name, size, url, digest) }
    }
    public let tag: String
    public let page: String
    public let assets: [Asset]
    enum CodingKeys: String, CodingKey { case tag = "tag_name", page = "html_url", assets }

    public var version: SemVer? { SemVer(tag) }

    /// The asset with this exact name, downloaded from this repository's releases.
    public func asset(named name: String) -> Asset? {
        assets.first { $0.name == name && $0.size > 0 && $0.url.hasPrefix(Updates.downloads) }
    }
}

public enum Updates {
    public static let repository = "shreyvaughn/osmodive"
    public static let latest = URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!
    public static let releases = URL(string: "https://github.com/\(repository)/releases")!
    public static let downloads = "https://github.com/\(repository)/releases/download/"
    public static let interval: TimeInterval = 24 * 60 * 60

    /// The release when it is newer than this copy. Nil when it is not, or when either version cannot be read.
    public static func newer(_ release: Release, than current: String) -> Release? {
        guard let mine = SemVer(current), let theirs = release.version, mine < theirs else { return nil }
        return release
    }

    /// Asks GitHub for the newest release. No sign-in, 5 seconds at most, and any failure is nil.
    public static func fetch(configuration: URLSessionConfiguration = .ephemeral) async -> Release? {
        configuration.timeoutIntervalForRequest = 5
        configuration.timeoutIntervalForResource = 5
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        var r = URLRequest(url: latest, timeoutInterval: 5)
        r.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        r.setValue("OsmoDive-update-check", forHTTPHeaderField: "User-Agent")
        guard let (data, answer) = try? await session.data(for: r), (answer as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONDecoder().decode(Release.self, from: data)
    }

    /// The clone's folder when a plain `git pull --ff-only` can update it: a git clone on main with Support/install
    /// and no changes to tracked files. Nil otherwise, and the releases page opens instead.
    public static func readyClone(_ clone: String) -> String? {
        let fm = FileManager.default
        guard !clone.isEmpty, fm.fileExists(atPath: clone + "/.git"), fm.isExecutableFile(atPath: clone + "/Support/install") else { return nil }
        guard git(clone, ["rev-parse", "--abbrev-ref", "HEAD"]) == "main" else { return nil }
        guard let changes = git(clone, ["status", "--porcelain", "--untracked-files=no"]), changes.isEmpty else { return nil }
        return clone
    }

    private static func git(_ clone: String, _ args: [String]) -> String? {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-C", clone] + args
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { return nil }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The Terminal script for Update: pull the clone, build and install. On a failure it opens the releases page.
    public static func terminalScript(clone: String, page: URL) -> String {
        let c = quoted(clone), p = quoted(page.absoluteString)
        return """
        #!/bin/zsh
        cd \(c) || { open \(p); exit 1; }
        echo "Updating OsmoDive from $PWD"
        if git pull --ff-only && Support/install; then
          echo; echo "OsmoDive is up to date. You can close this window."
        else
          echo; echo "The update did not finish. The releases page has the steps."; open \(p)
        fi

        """
    }

    /// The permissions to ask macOS for again. A build signed with another certificate than the one before is a new app to
    /// macOS: its old row stays in System Settings, switched on, and does nothing until someone removes it by hand.
    /// With the same certificate nothing is ever cleared, also when macOS answers "not allowed" for a moment after an update.
    /// Only the installed app does this, and only once per change, so a switch the owner turned off is not asked about twice.
    public static func stalePermissions(path: String, signerChanged: Bool, trusted: Bool, pictures: Bool, sees: Bool) -> [String] {
        guard path == "/Applications/OsmoDive.app", signerChanged else { return [] }
        return (trusted ? [] : ["Accessibility"]) + (pictures && !sees ? ["ScreenCapture"] : [])
    }

    /// Text for a zsh script: one argument in single quotes.
    public static func quoted(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
}
