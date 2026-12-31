import AVFoundation
import AppKit
import Combine
import DiveCore
import SwiftUI

/// Anonymous usage data for the Mac app: what it sends and when. The rules and the allowlist live in DiveCore/Analytics.swift.
/// Every call returns at once. Nothing here reads what the owner said, typed or saw.
@MainActor enum Usage {
    private static let defaults = UserDefaults.standard
    /// The settings switch. On unless the owner turns it off.
    static var optedIn: Bool { defaults.object(forKey: "analytics") as? Bool ?? true }
    /// Private mode stops usage data whatever this switch says.
    static var sharing: Bool { optedIn && !Privacy.current }
    /// OSMODIVE_NO_ANALYTICS or DO_NOT_TRACK is set, so the switch has no effect.
    static let blockedByEnvironment = !Analytics.allowed(optedIn: true)
    nonisolated static let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Dive/analytics")
    nonisolated static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    /// A build can set its own key in Info.plist. Otherwise the one constant in DiveCore.
    nonisolated static let key = (Bundle.main.object(forInfoDictionaryKey: "OsmoDivePostHogKey") as? String).flatMap { $0.isEmpty ? nil : $0 } ?? Analytics.projectKey
    nonisolated static let recorder = AnalyticsRecorder(folder: folder, key: key, platform: "macos", version: version,
                                                        optedIn: !testing && (UserDefaults.standard.object(forKey: "analytics") as? Bool ?? true)
                                                            && !Privacy.current)
    /// The first-launch line shows until the window has been seen once.
    static var showNotice = false
    private static var bag = Set<AnyCancellable>()
    /// The crash marker: it holds this run's process id and goes only on a normal end (DiveCore/CrashMarker.swift).
    private nonisolated static let marker = CrashMarker(url: folder.appendingPathComponent("running"))
    private static var signals: [DispatchSourceSignal] = []
    private(set) static weak var engine: Engine?
    private static var begun = false

    static func start(_ engine: Engine) {
        self.engine = engine
        // A crash marker from a run that shared must not count as an unclean exit after a private run.
        if !recorder.isEnabled { marker.discard() }
        showNotice = !defaults.bool(forKey: "analyticsNoticed") && recorder.isEnabled
        if recorder.isEnabled { defaults.set(true, forKey: "analyticsNoticed") }
        begin()
    }

    /// Private mode or the switch changed: sends nothing more when off, and starts when sharing is allowed again.
    static func refresh() {
        recorder.setOptedIn(!testing && sharing)
        if !recorder.isEnabled { marker.discard() }
        begin()
    }

    /// The first events and the send timer. Runs once, and only while sending is allowed.
    private static func begin() {
        guard !begun, recorder.isEnabled, let engine else { return }
        begun = true
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Swift traps cannot be caught. A start after a run that never reached quit counts as one unclean exit.
        // A copy that is still running owns its file: that is a second start, not a crash.
        if marker.begin() == .unclean {
            recorder.track("osmodive_error", ["error_type": "unclean_exit", "source": "unclean_exit", "fatal": true])
        }
        endOnSignals()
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
        marker.end()
        recorder.finish()
    }

    /// Exits that are the owner's or the system's choice, not crashes: Support/install and the updater stop the old copy with
    /// SIGTERM, a closed terminal sends SIGHUP, and a log out or shut down can end the process before it quits.
    /// Each one removes the marker and asks the main thread to quit the usual way. The handler runs off the main queue, so a
    /// hung main thread cannot hold the signal: after 3 seconds the process exits anyway.
    private static func endOnSignals() {
        guard signals.isEmpty else { return }
        for number in [SIGTERM, SIGHUP, SIGINT] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global(qos: .userInitiated))
            source.setEventHandler {
                marker.end()
                DispatchQueue.main.async { NSApp.terminate(nil) }
                DispatchQueue.global().asyncAfter(deadline: .now() + 3) { exit(0) }
            }
            source.resume()
            signals.append(source)
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { marker.end() }
        }
    }

    static func setOptedIn(_ on: Bool) {
        defaults.set(on, forKey: "analytics")
        refresh()
        if on { recorder.track("osmodive_settings_changed", ["setting": "analytics", "value": "on"]) }
    }

    /// `errorCode` is the fixed code from the throw site (`Analytics.errorCodes`), never an error message.
    static func task(failed: Bool, stopped: Bool, steps: Int, totalMs: Int, firstMs: Double?, errorKind: String, errorCode: String = "", lane: String) {
        var p: [String: Any] = ["outcome": failed ? "failed" : stopped ? "cancelled" : "finished", "steps": steps, "total_ms": totalMs, "lane": Analytics.lane(lane)]
        if let firstMs { p["first_response_ms"] = Int(firstMs) }
        if failed, !errorKind.isEmpty { p["error_kind"] = errorKind }
        if failed, !errorCode.isEmpty { p["error_code"] = errorCode }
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
    @ObservedObject private var privacy = PrivacyMode.shared
    var body: some View {
        let locked = Usage.blockedByEnvironment || privacy.isOn
        SettingRow(Analytics.toggleTitle, symbol: "chart.bar.fill", tint: .blue,
                   detail: Usage.blockedByEnvironment ? "Off: OSMODIVE_NO_ANALYTICS or DO_NOT_TRACK is set."
                         : privacy.isOn ? "Off in private mode." : Analytics.toggleNote) {
            Toggle(Interface.say(Analytics.toggleTitle), isOn: Binding(get: { on && !locked }, set: { on = $0; Usage.setOptedIn($0) }))
                .toggleStyle(.switch).labelsHidden().controlSize(.small).disabled(locked)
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
            Label { Text(Interface.say(Analytics.notice)).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "info.circle") }
                .font(.rowDetail).foregroundStyle(.secondary)
        }
    }
}
