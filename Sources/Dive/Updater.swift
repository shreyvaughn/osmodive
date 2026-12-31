import AppKit
import Combine
import DiveCore
import SwiftUI

/// Checks GitHub for a newer OsmoDive at launch and once a day, and updates the clone it was built from.
/// The clone's folder is written by Support/install to ~/Library/Application Support/OsmoDive/source.
@MainActor final class Updater: ObservableObject {
    static let shared = Updater()

    /// The version in this app's Info.plist, set from the VERSION file by Support/build-app. Nil outside an app bundle.
    nonisolated static let current = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
    nonisolated static let sourceFile = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/OsmoDive/source")

    @Published private(set) var available: Release?
    @Published private(set) var working = false
    @Published var enabled = UserDefaults.standard.object(forKey: "checkUpdates") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(enabled, forKey: "checkUpdates")
            if enabled { check() } else { available = nil }
        }
    }
    /// The switch, and private mode: no request to GitHub while it is on.
    var allowed: Bool { enabled && !Privacy.current }
    private var lastCheck: Date?
    private var timer: Timer?
    private var bag = Set<AnyCancellable>()

    func start() {
        guard Self.current != nil, timer == nil else { return }
        check()
        // Hourly ticks, so a Mac that slept through the 24 hours still checks soon after it wakes.
        timer = Timer.scheduledTimer(withTimeInterval: 60 * 60, repeats: true) { _ in
            MainActor.assumeIsolated {
                let shared = Updater.shared
                if Date().timeIntervalSince(shared.lastCheck ?? .distantPast) >= Updates.interval { shared.check() }
            }
        }
    }

    /// Private mode changed: hides the update when private, and checks only if the last check is old, so switching back
    /// and forth does not call GitHub each time.
    func refresh() {
        guard allowed else { available = nil; return }
        if Date().timeIntervalSince(lastCheck ?? .distantPast) >= Updates.interval { check() }
    }

    func check() {
        guard allowed, let current = Self.current else { available = nil; return }
        lastCheck = Date()
        Task {
            guard let release = await Updates.fetch() else { return }
            if allowed { available = Updates.newer(release, than: current) }
        }
    }

    /// The menu bar item: hidden until a newer version is out.
    func attach(_ menu: NSMenu) {
        let item = NSMenuItem(title: "", action: #selector(UpdateTarget.update), keyEquivalent: "")
        item.target = UpdateTarget.shared
        item.isHidden = true
        menu.insertItem(item, at: 0)
        let gap = NSMenuItem.separator(); gap.isHidden = true
        menu.insertItem(gap, at: 1)
        $available.sink { release in
            item.isHidden = release == nil; gap.isHidden = release == nil
            item.title = release.map { Interface.say("Update available: %@", $0.tag) } ?? ""
        }.store(in: &bag)
    }

    /// Pulls the clone and runs Support/install in Terminal, so the owner sees it work. When the clone is missing,
    /// has local changes or is on another branch, the releases page opens instead.
    func update() {
        guard !working else { return }
        working = true
        let page = available.flatMap { $0.page.hasPrefix("https://github.com/\(Updates.repository)/") ? URL(string: $0.page) : nil } ?? Updates.releases
        Task {
            let clone = await Task.detached { Self.readyClone() }.value
            working = false
            guard let clone, let script = Self.script(clone: clone, page: page) else { NSWorkspace.shared.open(page); return }
            if !NSWorkspace.shared.open(script) { NSWorkspace.shared.open(page) }
        }
    }

    nonisolated static func readyClone() -> String? {
        guard let raw = try? String(contentsOf: sourceFile, encoding: .utf8) else { return nil }
        return Updates.readyClone(raw.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// A .command file opens in Terminal with no extra permission.
    private static func script(clone: String, page: URL) -> URL? {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("OsmoDive-update-\(UUID().uuidString)")
        let file = dir.appendingPathComponent("Update OsmoDive.command")
        let text = Updates.terminalScript(clone: clone, page: page)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
            return file
        } catch { return nil }
    }
}

/// NSMenuItem needs an Objective-C target.
@MainActor final class UpdateTarget: NSObject {
    static let shared = UpdateTarget()
    @objc func update() { Updater.shared.update() }
}

/// "Update available" with an Update button, at the top of the OsmoDive window.
struct UpdateBanner: View {
    @ObservedObject var updater = Updater.shared
    var body: some View {
        if let release = updater.available { UpdateCard(tag: release.tag, working: updater.working) { updater.update() } }
    }
}

/// The banner itself, so --render-ui can draw it without a release.
struct UpdateCard: View {
    let tag: String, working: Bool
    let update: () -> Void
    var body: some View {
        SettingRow("Update available", symbol: "arrow.down.circle.fill", tint: .dive, detail: Interface.say("OsmoDive %@ is out.", tag)) {
            Button("Update") { update() }.buttonStyle(.borderedProminent).tint(.dive).disabled(working)
        }
        .background(Color.dive.opacity(0.08), in: RoundedRectangle(cornerRadius: Space.card, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Space.card, style: .continuous).strokeBorder(Color.dive.opacity(0.25)))
    }
}

/// The switch for update checks, with this copy's version.
struct UpdateToggle: View {
    @ObservedObject var updater = Updater.shared
    @ObservedObject private var privacy = PrivacyMode.shared
    var body: some View {
        ToggleRow(title: "Check for updates", symbol: "arrow.triangle.2.circlepath", tint: .green,
                  detail: privacy.isOn ? "Off in private mode. Update by hand: git pull && Support/install."
                                       : "Once a day, OsmoDive asks GitHub for the newest version.",
                  isOn: Binding(get: { updater.enabled && !privacy.isOn }, set: { updater.enabled = $0 }))
            .disabled(privacy.isOn)
    }
}
