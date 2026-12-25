import Foundation

/// Anonymous usage data, sent to PostHog so we can see what breaks and what is slow.
/// It never holds what the owner said, typed or saw. Only the keys and values in `Analytics.rules` leave the Mac,
/// and only while the owner allows it. The README lists every event ("Privacy and analytics").
public enum Analytics {
    /// The PostHog project key. It is a public ingestion key by PostHog's design: it can only add events, never read them.
    /// A build can set its own with the `OsmoDivePostHogKey` entry in Info.plist.
    public static let projectKey = "phc_DoNxPSLsPmXtzX4HbZ7Z4LE4P37P7AKyo6HbkRoKbcz8"
    public static let endpoint = URL(string: "https://us.i.posthog.com/batch/")!
    public static let privacyLink = URL(string: "https://github.com/shreyvaughn/osmodive#privacy-and-analytics")!
    /// The settings switch and the one plain line under it.
    public static let toggleTitle = "Share anonymous usage data"
    public static let toggleNote = "Sends timings, errors and which features you use. Never your words, speech, screen, app names or files."
    public static let notice = "OsmoDive sends anonymous usage data to help us improve it. No prompts, speech or screen content. Turn off in Settings."
    /// Most events kept while offline. Older ones are dropped first.
    public static let mostQueued = 500
    public static let batchSize = 100

    public enum Rule: Sendable {
        case int, bool
        case oneOf(Set<String>)
        /// A short string of ASCII letters, digits and . _ + - only. Slashes, backslashes, spaces and anything long are refused.
        case token(Int)
        /// Stack frames: type and function names only.
        case frames
    }

    /// Every property any event may carry, and what its value may look like.
    public static let rules: [String: Rule] = [
        "app": .oneOf(["osmodive"]),
        "platform": .oneOf(["macos", "windows"]),
        "version": .token(32),
        "os": .oneOf(["macos", "windows"]),
        "os_version": .token(24),
        "arch": .oneOf(["arm64", "x86_64", "x64", "x86", "arm"]),
        "engine": .oneOf(["parakeet", "whisper", "apple", "none"]),
        "ai_provider": .oneOf(["claude", "chatgpt", "local", "api"]),
        "language": .token(3),
        "step": .oneOf(["claude_code", "speech", "mic", "permissions"]),
        "status": .oneOf(["started", "done", "failed"]),
        "error_kind": .token(64),
        "seconds": .int,
        "install_seconds": .int,
        "load_ms": .int,
        "outcome": .oneOf(["finished", "failed", "cancelled"]),
        "steps": .int,
        "total_ms": .int,
        "first_response_ms": .int,
        "lane": .oneOf(["instant", "live", "plan", "strong"]),
        "error_type": .token(80),
        "frames": .frames,
        "source": .oneOf(["crash", "ui", "task", "unclean_exit", "exception"]),
        "fatal": .bool,
        "setting": .oneOf(["asks", "hands_free", "name_only", "pictures", "eyes", "show_eyes", "ai_provider", "talk_key", "type_hotkey",
                           "engine", "whisper_model", "microphone", "analytics"]),
        "value": .token(32),
    ]

    /// Sent with every event.
    public static let common: Set<String> = ["app", "platform", "version"]

    /// The events and the properties each may carry besides `common`.
    public static let events: [String: Set<String>] = [
        "osmodive_app_started": ["os", "os_version", "arch", "engine", "ai_provider", "language"],
        "osmodive_setup_step": ["step", "status", "error_kind", "seconds"],
        "osmodive_speech_engine": ["engine", "install_seconds", "load_ms"],
        "osmodive_task": ["outcome", "steps", "total_ms", "first_response_ms", "error_kind", "lane"],
        "osmodive_error": ["error_type", "frames", "source", "fatal"],
        "osmodive_settings_changed": ["setting", "value"],
        "osmodive_daily_active": [],
    ]

    /// PostHog's own keys: no person profile, no IP address, no place from the IP.
    static let fixed: [String: Any] = ["$ip": NSNull(), "$geoip_disable": true, "$process_person_profile": false]

    /// False when the owner switched it off, or OSMODIVE_NO_ANALYTICS or DO_NOT_TRACK is set.
    public static func allowed(optedIn: Bool, environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        guard optedIn else { return false }
        for name in ["OSMODIVE_NO_ANALYTICS", "DO_NOT_TRACK"] {
            if let v = environment[name]?.trimmingCharacters(in: .whitespaces).lowercased(), ["1", "true", "yes", "on"].contains(v) { return false }
        }
        return true
    }

    /// The value if the rule allows it, else nil.
    public static func clean(_ key: String, _ value: Any) -> Any? {
        guard let rule = rules[key] else { return nil }
        switch rule {
        case .int:
            if value is Bool { return nil }
            let upper = key == "steps" ? 10_000 : Int.max
            if let i = value as? Int { return min(max(i, 0), upper) }
            if let d = value as? Double, d.isFinite {
                if d <= 0 { return 0 }
                if d >= Double(upper) { return upper }
                return Int(d)
            }
            return nil
        case .bool: return value as? Bool
        case .oneOf(let set): return (value as? String).flatMap { set.contains($0) ? $0 : nil }
        case .token(let most):
            guard let s = value as? String, !s.isEmpty, s.count <= most,
                  s.unicodeScalars.allSatisfy({ ($0.isASCII && CharacterSet.alphanumerics.contains($0)) || "_.+-".unicodeScalars.contains($0) }) else { return nil }
            return s
        case .frames:
            guard let s = value as? String, !s.isEmpty, s.count <= 600,
                  s.unicodeScalars.allSatisfy({ ($0.isASCII && CharacterSet.alphanumerics.contains($0)) || "._$<>| ".unicodeScalars.contains($0) }) else { return nil }
            return s
        }
    }

    /// One PostHog event, or nil for an unknown event. Keys outside the allowlist and values that break their rule are left out.
    public static func payload(_ event: String, _ properties: [String: Any], installID: String, platform: String, version: String,
                               at date: Date = Date(), uuid: UUID = UUID()) -> [String: Any]? {
        guard let keys = events[event] else { return nil }
        var props: [String: Any] = fixed
        props["distinct_id"] = installID
        var all = properties
        all["app"] = "osmodive"; all["platform"] = platform; all["version"] = version
        for (k, v) in all where keys.contains(k) || common.contains(k) {
            if let ok = clean(k, v) { props[k] = ok }
        }
        let time = ISO8601DateFormatter()
        time.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return ["event": event, "uuid": uuid.uuidString.lowercased(), "timestamp": time.string(from: date), "properties": props]
    }

    /// How a request was handled, without the AI's name: instant (no AI), live, plan, or strong (the slower AI).
    public static func lane(_ raw: String) -> String {
        raw == "instant" || raw == "live" ? raw : raw.hasSuffix("-strong") ? "strong" : "plan"
    }

    /// Every property key a payload may hold.
    public static var allKeys: Set<String> { Set(rules.keys).union(fixed.keys).union(["distinct_id"]) }

    /// Type and function names from stack lines, without file paths, addresses or line numbers. Top `most` frames.
    public static func frames(_ lines: [String], most: Int = 6) -> String {
        var out: [String] = []
        for line in lines {
            var s = line
            // Windows: "   at Name.Space.Type.Method(Args) in C:\path\file.cs:line 12"
            if let r = s.range(of: " in ") { s = String(s[..<r.lowerBound]) }
            s = s.trimmingCharacters(in: .whitespaces)
            if s.hasPrefix("at ") { s.removeFirst(3) }
            if let p = s.firstIndex(of: "(") { s = String(s[..<p]) }
            // Mac: "3   Dive   0x0000000100a2c3d4 $s4Dive6EngineC4workyyF + 52"
            let parts = s.split(separator: " ", omittingEmptySubsequences: true)
            if parts.count >= 4, parts[2].hasPrefix("0x") {
                s = String(parts[3])
            } else if let last = parts.last { s = parts.count == 1 ? String(last) : String(parts.first!) }
            // A frame that still holds a path could hold a user name. Leave it out.
            if s.contains("/") || s.contains("\\") || s.contains(":") { continue }
            s = String(s.unicodeScalars.filter { ($0.isASCII && CharacterSet.alphanumerics.contains($0)) || "._$<>".unicodeScalars.contains($0) }.map(Character.init))
            if s.isEmpty || s.hasPrefix("0x") { continue }
            out.append(String(s.prefix(90)))
            if out.count == most { break }
        }
        return String(out.joined(separator: " | ").prefix(600))
    }
}

/// Queues events in memory and in a small file, and sends them in batches. Every call returns at once:
/// the work runs on its own queue, so the UI and the input threads never wait for it. Failures are silent.
public final class AnalyticsRecorder: @unchecked Sendable {
    public typealias Transport = @Sendable (_ body: Data, _ done: @escaping @Sendable (Bool) -> Void) -> Void

    private let work = DispatchQueue(label: "osmodive.analytics")
    private let folder: URL
    private let key: String, platform: String, version: String
    private let environment: [String: String]
    private let transport: Transport
    private var optedIn: Bool
    private var queue: [[String: Any]] = []
    private var sending = false
    private var timer: DispatchSourceTimer?
    private var id: String?

    private var queueFile: URL { folder.appendingPathComponent("queue.jsonl") }
    private var idFile: URL { folder.appendingPathComponent("install-id") }
    private var dayFile: URL { folder.appendingPathComponent("last-active") }

    public init(folder: URL, key: String = Analytics.projectKey, platform: String, version: String, optedIn: Bool,
                environment: [String: String] = ProcessInfo.processInfo.environment, transport: Transport? = nil) {
        self.folder = folder; self.key = key; self.platform = platform; self.version = version
        self.optedIn = optedIn; self.environment = environment
        self.transport = transport ?? AnalyticsRecorder.post
        work.sync {
            if enabled { load() } else { drop() }
        }
    }

    /// Allowed by the owner and the environment, with a project key.
    public var isEnabled: Bool { work.sync { enabled } }
    private var enabled: Bool { !key.isEmpty && !key.hasPrefix("__") && Analytics.allowed(optedIn: optedIn, environment: environment) }

    /// Events waiting to be sent. For tests.
    public var pending: Int { work.sync { queue.count } }

    /// The settings switch. Off drops everything queued, forgets the install id and sends nothing more.
    public func setOptedIn(_ on: Bool) {
        work.sync {
            optedIn = on
            if !enabled { drop() }
        }
    }

    public func track(_ event: String, _ properties: [String: Any] = [:]) {
        let now = Date()
        work.async { [self] in
            guard enabled, let p = Analytics.payload(event, properties, installID: installID(), platform: platform, version: version, at: now) else { return }
            queue.append(p)
            if queue.count > Analytics.mostQueued { queue.removeFirst(queue.count - Analytics.mostQueued) }
            save()
        }
    }

    /// `osmodive_daily_active`, at most once per local calendar day.
    public func dailyActive(now: Date = Date()) {
        work.async { [self] in
            guard enabled else { return }
            let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX")
            let today = f.string(from: now)
            if (try? String(contentsOf: dayFile, encoding: .utf8)) == today { return }
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? today.write(to: dayFile, atomically: true, encoding: .utf8)
            if let p = Analytics.payload("osmodive_daily_active", [:], installID: installID(), platform: platform, version: version, at: now) {
                queue.append(p); save()
            }
        }
    }

    /// Sends every `seconds`, and checks the daily event at the same time.
    public func start(every seconds: Double = 60) {
        work.async { [self] in
            guard timer == nil else { return }
            let t = DispatchSource.makeTimerSource(queue: work)
            t.schedule(deadline: .now() + seconds, repeating: seconds, leeway: .seconds(5))
            t.setEventHandler { [weak self] in self?.dailyActive(); self?.flushNow() }
            t.resume()
            timer = t
        }
    }

    public func flush() { work.async { [self] in flushNow() } }

    /// At exit: saves the queue, then tries one send and waits at most `wait` seconds. What is not sent goes next time.
    public func finish(wait: Double = 2) {
        let sent = DispatchSemaphore(value: 0)
        work.async { [self] in
            timer?.cancel(); timer = nil
            guard enabled, !queue.isEmpty, !sending else { sent.signal(); return }
            send(Array(queue.prefix(Analytics.batchSize))) { sent.signal() }
        }
        _ = sent.wait(timeout: .now() + wait)
    }

    /// For a crash: writes the event to the file at once, from any thread, so the next start sends it.
    public func record(now event: String, _ properties: [String: Any]) {
        work.sync {
            guard enabled, let p = Analytics.payload(event, properties, installID: installID(), platform: platform, version: version) else { return }
            queue.append(p); save()
        }
    }

    // MARK: on the work queue

    private func installID() -> String {
        if let id { return id }
        if let saved = try? String(contentsOf: idFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines), !saved.isEmpty, Analytics.clean("version", saved) != nil || UUID(uuidString: saved) != nil {
            id = saved; return saved
        }
        let new = UUID().uuidString.lowercased()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? new.write(to: idFile, atomically: true, encoding: .utf8)
        id = new
        return new
    }

    private func flushNow() {
        guard enabled, !sending, !queue.isEmpty else { return }
        send(Array(queue.prefix(Analytics.batchSize))) {}
    }

    private func send(_ batch: [[String: Any]], then: @escaping @Sendable () -> Void) {
        guard let body = try? JSONSerialization.data(withJSONObject: ["api_key": key, "batch": batch]) else { return then() }
        sending = true
        let ids = Set(batch.compactMap { $0["uuid"] as? String })
        transport(body) { [weak self] ok in
            guard let self else { return then() }
            self.work.async {
                self.sending = false
                if ok {
                    self.queue.removeAll { ($0["uuid"] as? String).map(ids.contains) ?? true }
                    self.save()
                }
                then()
            }
        }
    }

    private func load() {
        guard let text = try? String(contentsOf: queueFile, encoding: .utf8) else { return }
        queue = text.split(separator: "\n").compactMap { line in
            (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any]
        }.suffix(Analytics.mostQueued).map { $0 }
    }

    private func save() {
        if queue.isEmpty { try? FileManager.default.removeItem(at: queueFile); return }
        let lines = queue.compactMap { try? JSONSerialization.data(withJSONObject: $0) }.map { String(decoding: $0, as: UTF8.self) }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? (lines.joined(separator: "\n") + "\n").write(to: queueFile, atomically: true, encoding: .utf8)
    }

    /// Off: nothing queued and nothing that recognizes this Mac stays behind. Sharing again starts with a new id.
    private func drop() {
        queue = []
        id = nil
        for file in [queueFile, idFile, dayFile] { try? FileManager.default.removeItem(at: file) }
    }

    /// POST to PostHog with a 5 second limit. Any failure is false and the batch stays queued.
    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 5; c.timeoutIntervalForResource = 5
        c.httpCookieStorage = nil; c.urlCache = nil
        return URLSession(configuration: c)
    }()

    public static let post: Transport = { body, done in
        var r = URLRequest(url: Analytics.endpoint, timeoutInterval: 5)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = body
        session.dataTask(with: r) { _, response, error in
            done(error == nil && (response as? HTTPURLResponse)?.statusCode == 200)
        }.resume()
    }
}
