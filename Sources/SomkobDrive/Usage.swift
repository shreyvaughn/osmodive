import AVFoundation
import AppKit
import Combine
import SomkobDriveCore
import SwiftUI

/// Anonymous usage data for the Mac app: what it sends and when. The rules and the allowlist live in DiveCore/Analytics.swift.
/// Every call returns at once. Nothing here reads what the owner said, typed or saw.
@MainActor enum Usage {
    private static let defaults = UserDefaults.standard
    /// The settings switch. On unless the owner turns it off.
    static var optedIn: Bool { defaults.object(forKey: "analytics") as? Bool ?? true }
    /// OSMODIVE_NO_ANALYTICS or DO_NOT_TRACK is set, so the switch has no effect.
    static let blockedByEnvironment = !Analytics.allowed(optedIn: true)
    nonisolated static let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Dive/analytics")
    nonisolated static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    /// A build can set its own key in Info.plist. Otherwise the one constant in DiveCore.
    nonisolated static let key = (Bundle.main.object(forInfoDictionaryKey: "OsmoDivePostHogKey") as? String).flatMap { $0.isEmpty ? nil : $0 } ?? Analytics.projectKey
    nonisolated static let recorder = AnalyticsRecorder(folder: folder, key: key, platform: "macos", version: version,
                                                        optedIn: !testing && (UserDefaults.standard.object(forKey: "analytics") as? Bool ?? true))
    /// The first-launch line shows until the window has been seen once.
    static var showNotice = false
    private static var bag = Set<AnyCancellable>()
    private static var running: URL { folder.appendingPathComponent("running") }

    static func start(_ engine: Engine) {
        showNotice = !defaults.bool(forKey: "analyticsNoticed") && recorder.isEnabled
        defaults.set(true, forKey: "analyticsNoticed")
        guard recorder.isEnabled else { return }
        // Swift traps cannot be caught. A start after a run that never reached quit counts as one unclean exit.
        if FileManager.default.fileExists(atPath: running.path) {
            recorder.track("osmodive_error", ["error_type": "unclean_exit", "source": "unclean_exit", "fatal": true])
        }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: running.path, contents: nil)
        NSSetUncaughtExceptionHandler { e in
            Usage.recorder.record(now: "osmodive_error", ["error_type": e.name.rawValue, "frames": Analytics.frames(e.callStackSymbols), "source": "exception", "fatal": true])
        }
        let os = ProcessInfo.processInfo.operatingSystemVersion
        #if arch(arm64)
        let arch = "arm64"
        #else
        let arch = "x86_64"
        #endif
        recorder.track("osmodive_app_started", ["os": "macos", "os_version": "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)", "arch": arch,
                                                "engine": Parakeet.installed ? "parakeet" : "apple", "ai_provider": engine.ai.kind.rawValue,
                                                "language": Locale.current.language.languageCode?.identifier ?? ""])
        if !Parakeet.installed { recorder.track("osmodive_speech_engine", ["engine": "apple"]) }
        recorder.dailyActive()
        recorder.start()
        watch(engine)
        checkSetup()
    }

    static func finish() {
        try? FileManager.default.removeItem(at: running)
        recorder.finish()
    }

    static func setOptedIn(_ on: Bool) {
        defaults.set(on, forKey: "analytics")
        recorder.setOptedIn(on)
        if on { recorder.track("osmodive_settings_changed", ["setting": "analytics", "value": "on"]) }
    }

    static func task(failed: Bool, stopped: Bool, steps: Int, totalMs: Int, firstMs: Double?, errorKind: String, lane: String) {
        var p: [String: Any] = ["outcome": failed ? "failed" : stopped ? "cancelled" : "finished", "steps": steps, "total_ms": totalMs, "lane": Analytics.lane(lane)]
        if let firstMs { p["first_response_ms"] = Int(firstMs) }
        if failed, !errorKind.isEmpty { p["error_kind"] = errorKind }
        recorder.track("osmodive_task", p)
    }

    static func setup(_ step: String, _ status: String, kind: String? = nil, seconds: Double? = nil) {
        var p: [String: Any] = ["step": step, "status": status]
        if let kind { p["error_kind"] = kind }
        if let seconds { p["seconds"] = Int(seconds.rounded()) }
        recorder.track("osmodive_setup_step", p)
    }

    static func speech(_ engine: String, installSeconds: Double? = nil, loadMs: Double? = nil) {
        var p: [String: Any] = ["engine": engine]
        if let installSeconds { p["install_seconds"] = Int(installSeconds.rounded()) }
        if let loadMs { p["load_ms"] = Int(loadMs) }
        recorder.track("osmodive_speech_engine", p)
    }

    private static func changed(_ setting: String, _ value: String) {
        recorder.track("osmodive_settings_changed", ["setting": setting, "value": value])
    }

    /// Settings changes: the name and, for switches and choices, the new value.
    private static func watch(_ engine: Engine) {
        func onOff(_ b: Bool) -> String { b ? "on" : "off" }
        // Only the kind, such as "combination". Never which keys.
        engine.talkKey.$chosen.dropFirst().removeDuplicates().sink { changed("talk_key", $0.kind) }.store(in: &bag)
        engine.$asks.dropFirst().removeDuplicates().sink { changed("asks", $0 ? "ask" : "never") }.store(in: &bag)
        engine.$handsFree.dropFirst().removeDuplicates().sink { changed("hands_free", onOff($0)) }.store(in: &bag)
        engine.$nameOnly.dropFirst().removeDuplicates().sink { changed("name_only", onOff($0)) }.store(in: &bag)
        engine.$pictures.dropFirst().removeDuplicates().sink { changed("pictures", onOff($0)) }.store(in: &bag)
        engine.$eyes.dropFirst().removeDuplicates().sink { changed("eyes", onOff($0)) }.store(in: &bag)
        engine.$showEyes.dropFirst().removeDuplicates().sink { changed("show_eyes", onOff($0)) }.store(in: &bag)
        engine.$ai.dropFirst().map(\.kind.rawValue).removeDuplicates().sink { changed("ai_provider", $0) }.store(in: &bag)
    }

    /// Accessibility, the microphone and Claude Code, from what macOS and the command line already say.
    private static func checkSetup() {
        let mic = AVCaptureDevice.authorizationStatus(for: .audio)
        if mic == .denied || mic == .restricted { setup("mic", "failed", kind: "denied") }
        if !AXIsProcessTrusted() {
            setup("permissions", "started")
            let asked = Date()
            Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { timer in
                guard AXIsProcessTrusted() else { return }
                timer.invalidate()
                MainActor.assumeIsolated { setup("permissions", "done", seconds: Date().timeIntervalSince(asked)) }
            }
        }
        // Claude Code until it is found ready once. It runs the same checks as the AI model picker.
        guard !defaults.bool(forKey: "analyticsClaudeDone") else { return }
        Task.detached(priority: .utility) {
            let state = await Connections.detect().claude
            await MainActor.run {
                switch state {
                case .ready: setup("claude_code", "done"); defaults.set(true, forKey: "analyticsClaudeDone")
                case .signedOut: setup("claude_code", "failed", kind: "signed_out")
                case .missing: setup("claude_code", "failed", kind: "not_installed")
                }
            }
        }
    }
}

/// The settings switch, with one plain line under it and a link to the README.
struct UsageToggle: View {
    @State private var on = Usage.optedIn
    private var unavailable: Bool { Usage.blockedByEnvironment || Usage.key.isEmpty }
    var body: some View {
        SettingRow(Analytics.toggleTitle, symbol: "chart.bar.fill", tint: .blue,
                   detail: Usage.key.isEmpty ? "Off: no analytics service is configured in this build." : Usage.blockedByEnvironment ? "Off: OSMODIVE_NO_ANALYTICS or DO_NOT_TRACK is set." : Analytics.toggleNote) {
            Toggle(Analytics.toggleTitle, isOn: Binding(get: { !unavailable && on }, set: { on = $0; Usage.setOptedIn($0) }))
                .toggleStyle(.switch).labelsHidden().controlSize(.small).disabled(unavailable)
        }
        RowDivider()
        HStack {
            Link("What is sent", destination: Analytics.privacyLink).font(.rowDetail)
            Spacer()
        }
        .padding(.horizontal, Space.m).padding(.vertical, 9).padding(.leading, 38)
    }
}

/// One line on the first launch. No dialog.
struct UsageNotice: View {
    var body: some View {
        if Usage.showNotice {
            Label { Text(Analytics.notice).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "info.circle") }
                .font(.rowDetail).foregroundStyle(.secondary)
        }
    }
}
