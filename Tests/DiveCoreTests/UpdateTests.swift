import Foundation
import Testing
@testable import DiveCore

@Test func comparesVersions() {
    func v(_ s: String) -> SemVer { SemVer(s)! }
    #expect(v("0.6.0") < v("0.6.1"))
    #expect(v("0.6.9") < v("0.10.0"))
    #expect(v("v1.2.3") == v("1.2.3"))
    #expect(v("1.2") == v("1.2.0"))
    #expect(v("1.2.3+abc123") == v("1.2.3"))
    #expect(v("1.0.0-beta.2") < v("1.0.0-beta.10"))
    #expect(v("1.0.0-beta") < v("1.0.0"))
    #expect(v("1.0.0-alpha") < v("1.0.0-alpha.1"))
    #expect(v("1.0.0-1") < v("1.0.0-alpha"))
    #expect(!(v("2.0.0") < v("1.9.9")))
    for bad in ["", "v", "1.2.3.4", "1..2", "a.b.c", "1.2.x", "1.2.3-", "-1.2.3", "1.2.3-a..b"] {
        #expect(SemVer(bad) == nil, "\(bad)")
    }
}

private let sample = """
{"tag_name": "v0.7.0", "html_url": "https://github.com/shreyvaughn/osmodive/releases/tag/v0.7.0", "assets": [
 {"name": "OsmoDive-mac-arm64.zip", "size": 1000, "browser_download_url": "https://github.com/shreyvaughn/osmodive/releases/download/v0.7.0/OsmoDive-mac-arm64.zip", "digest": "sha256:00"},
 {"name": "OsmoDive-mac-arm64-empty.zip", "size": 0, "browser_download_url": "https://github.com/shreyvaughn/osmodive/releases/download/v0.7.0/OsmoDive-mac-arm64-empty.zip"},
 {"name": "OsmoDive-mac-arm64.zip.bak", "size": 5, "browser_download_url": "https://github.com/shreyvaughn/osmodive/releases/download/v0.7.0/OsmoDive-mac-arm64.zip.bak"},
 {"name": "OsmoDive-mac-arm64-evil.zip", "size": 5, "browser_download_url": "https://evil.example/OsmoDive-mac-arm64-evil.zip"}
]}
"""

@Test func readsTheLatestRelease() throws {
    let r = try JSONDecoder().decode(Release.self, from: Data(sample.utf8))
    #expect(r.version == SemVer("0.7.0"))
    #expect(Updates.newer(r, than: "0.6.0") != nil)
    #expect(Updates.newer(r, than: "0.7.0") == nil)
    #expect(Updates.newer(r, than: "0.8.0") == nil)
    #expect(Updates.newer(r, than: "not a version") == nil)
}

@Test func picksOnlyTheExpectedAsset() throws {
    let r = try JSONDecoder().decode(Release.self, from: Data(sample.utf8))
    #expect(r.asset(named: "OsmoDive-mac-arm64.zip")?.size == 1000)
    #expect(r.asset(named: "OsmoDive-mac-arm64.zip")?.digest == "sha256:00")
    // Empty, near-miss names and other hosts are refused.
    #expect(r.asset(named: "OsmoDive-mac-arm64-empty.zip") == nil)
    #expect(r.asset(named: "OsmoDive-mac-arm64.zip.bak")?.size == 5)
    #expect(r.asset(named: "OsmoDive-mac-arm64-missing.zip") == nil)
    #expect(r.asset(named: "OsmoDive-mac-arm64-evil.zip") == nil)
}

@Test func quotesPathsForTheShell() {
    #expect(Updates.quoted("/Users/a b/osmodive") == "'/Users/a b/osmodive'")
    #expect(Updates.quoted("/tmp/it's") == "'/tmp/it'\\''s'")
}

/// Runs a program and returns its output, or nil when it fails.
@discardableResult private func run(_ tool: String, _ args: [String], in dir: String? = nil) -> String? {
    let p = Process(), out = Pipe()
    p.executableURL = URL(fileURLWithPath: tool)
    p.arguments = args
    if let dir { p.currentDirectoryURL = URL(fileURLWithPath: dir) }
    p.standardOutput = out; p.standardError = out
    p.environment = ["PATH": "/usr/bin:/bin", "HOME": NSTemporaryDirectory(), "GIT_CONFIG_NOSYSTEM": "1",
                     "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@example.com", "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@example.com"]
    guard (try? p.run()) != nil else { return nil }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return p.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
}

@Test func updatesAPlainCloneOnly() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("osmodive-update-\(UUID().uuidString)").path
    let origin = root + "/origin.git", clone = root + "/my clone", other = root + "/other"
    defer { try? FileManager.default.removeItem(atPath: root) }
    try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
    #expect(run("/usr/bin/git", ["init", "-q", "--bare", "-b", "main", origin]) != nil)
    #expect(run("/usr/bin/git", ["clone", "-q", origin, other]) != nil)
    try FileManager.default.createDirectory(atPath: other + "/Support", withIntermediateDirectories: true)
    try "#!/bin/zsh\necho installed $(cat VERSION)\n".write(toFile: other + "/Support/install", atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: other + "/Support/install")
    try "0.6.0\n".write(toFile: other + "/VERSION", atomically: true, encoding: .utf8)
    #expect(run("/usr/bin/git", ["-C", other, "checkout", "-q", "-b", "main"]) != nil)
    #expect(run("/usr/bin/git", ["-C", other, "add", "."]) != nil)
    #expect(run("/usr/bin/git", ["-C", other, "commit", "-q", "-m", "one"]) != nil)
    #expect(run("/usr/bin/git", ["-C", other, "push", "-q", "origin", "main"]) != nil)
    #expect(run("/usr/bin/git", ["clone", "-q", origin, clone]) != nil)

    #expect(Updates.readyClone(clone) == clone)
    #expect(Updates.readyClone(root + "/missing") == nil)
    #expect(Updates.readyClone("") == nil)
    // Untracked files are fine; a changed tracked file or another branch is not.
    try "x".write(toFile: clone + "/notes.txt", atomically: true, encoding: .utf8)
    #expect(Updates.readyClone(clone) == clone)
    try "0.5.0\n".write(toFile: clone + "/VERSION", atomically: true, encoding: .utf8)
    #expect(Updates.readyClone(clone) == nil)
    #expect(run("/usr/bin/git", ["-C", clone, "checkout", "-q", "VERSION"]) != nil)
    #expect(run("/usr/bin/git", ["-C", clone, "checkout", "-q", "-b", "mine"]) != nil)
    #expect(Updates.readyClone(clone) == nil)
    #expect(run("/usr/bin/git", ["-C", clone, "checkout", "-q", "main"]) != nil)

    // A new version lands on GitHub; the Terminal script pulls it and runs Support/install.
    try "0.7.0\n".write(toFile: other + "/VERSION", atomically: true, encoding: .utf8)
    #expect(run("/usr/bin/git", ["-C", other, "commit", "-q", "-am", "two"]) != nil)
    #expect(run("/usr/bin/git", ["-C", other, "push", "-q", "origin", "main"]) != nil)
    let script = root + "/Update OsmoDive.command"
    try Updates.terminalScript(clone: clone, page: Updates.releases).write(toFile: script, atomically: true, encoding: .utf8)
    let out = run("/bin/zsh", [script]) ?? ""
    #expect(out.contains("installed 0.7.0"), "\(out)")
    #expect(out.contains("OsmoDive is up to date"))
    #expect(Updates.terminalScript(clone: "/a/it's", page: Updates.releases).contains("cd '/a/it'\\''s' ||"))
}

@Test func permissionRowsAreClearedOnlyWhenTheSignatureChanged() {
    func stale(_ path: String = "/Applications/OsmoDive.app", changed: Bool = true, trusted: Bool = false, pictures: Bool = true, sees: Bool = false) -> [String] {
        Updates.stalePermissions(path: path, signerChanged: changed, trusted: trusted, pictures: pictures, sees: sees)
    }
    // An update with the same certificate touches nothing, whatever macOS answers at the start.
    for trusted in [true, false] { for sees in [true, false] { #expect(stale(changed: false, trusted: trusted, sees: sees).isEmpty) } }
    #expect(stale() == ["Accessibility", "ScreenCapture"])
    // Working permissions are never touched.
    #expect(stale(trusted: true, sees: true).isEmpty)
    #expect(stale(trusted: true) == ["ScreenCapture"])
    #expect(stale(pictures: false) == ["Accessibility"])
    // A test copy never touches the installed app's permissions.
    #expect(stale("/Users/me/osmodive/.build/OsmoDive.app").isEmpty)
}
