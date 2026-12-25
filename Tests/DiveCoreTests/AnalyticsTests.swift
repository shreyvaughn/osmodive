import Foundation
import Testing
@testable import DiveCore

private final class Sent: @unchecked Sendable {
    private let lock = NSLock()
    private var bodies: [Data] = []
    var count: Int { lock.lock(); defer { lock.unlock() }; return bodies.count }
    var all: [Data] { lock.lock(); defer { lock.unlock() }; return bodies }
    func add(_ d: Data) { lock.lock(); bodies.append(d); lock.unlock() }
}

private func recorder(optedIn: Bool = true, env: [String: String] = [:], ok: Bool = true) -> (AnalyticsRecorder, Sent, URL) {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("osmodive-analytics-\(UUID().uuidString)")
    let sent = Sent()
    let r = AnalyticsRecorder(folder: folder, key: "phc_test", platform: "macos", version: "1.0.0", optedIn: optedIn, environment: env) { body, done in
        sent.add(body); done(ok)
    }
    return (r, sent, folder)
}

@Test func analyticsPayloadKeepsOnlyAllowlistedKeys() throws {
    let props: [String: Any] = [
        "outcome": "finished", "steps": 3, "total_ms": 1200, "first_response_ms": 300, "lane": "plan",
        // None of these may leave the Mac.
        "prompt": "open my bank and pay rent", "transcript": "hello", "app_name": "Mail", "window_title": "Inbox", "path": "/Users/someone/file.txt",
        "error_kind": "/Users/someone/secret", "$set": ["email": "a@b.c"],
    ]
    let p = try #require(Analytics.payload("osmodive_task", props, installID: "id-1", platform: "macos", version: "1.0.0"))
    let sent = try #require(p["properties"] as? [String: Any])
    #expect(Set(sent.keys).isSubset(of: Analytics.allKeys))
    #expect(Set(sent.keys).isSubset(of: Analytics.events["osmodive_task"]!.union(Analytics.common).union(["distinct_id", "$ip", "$geoip_disable", "$process_person_profile"])))
    #expect(sent["prompt"] == nil && sent["path"] == nil && sent["error_kind"] == nil && sent["$set"] == nil)
    #expect(sent["outcome"] as? String == "finished" && sent["steps"] as? Int == 3)
    #expect(sent["app"] as? String == "osmodive" && sent["distinct_id"] as? String == "id-1")
    #expect(sent["$ip"] is NSNull && sent["$geoip_disable"] as? Bool == true && sent["$process_person_profile"] as? Bool == false)
    #expect((p["event"] as? String)?.hasPrefix("osmodive_") == true)
    #expect(Analytics.payload("osmodive_prompt", ["text": "x"], installID: "i", platform: "macos", version: "1") == nil)
    // Every event name has the prefix, and every property an event may carry has a rule.
    for (name, keys) in Analytics.events {
        #expect(name.hasPrefix("osmodive_"))
        #expect(keys.union(Analytics.common).isSubset(of: Set(Analytics.rules.keys)), "\(name)")
    }
    // Values that break their rule are dropped.
    #expect(Analytics.clean("outcome", "deleted my files") == nil)
    #expect(Analytics.clean("value", "C:\\Users\\me") == nil)
    #expect(Analytics.clean("error_kind", "signed_out") as? String == "signed_out")
    #expect(Analytics.clean("steps", true) == nil)
    #expect(Platform.os == "macos" && Platform.arch == "arm64")
    #expect(Analytics.clean("platform", "macos") as? String == "macos")
    #expect(Analytics.clean("platform", "windows") == nil)
    #expect(Analytics.clean("os", "windows") == nil)
    #expect(Analytics.clean("arch", "arm64") as? String == "arm64")
    #expect(Analytics.clean("arch", "x86_64") == nil)
    #expect(Analytics.clean("engine", "whisper") == nil)
    #expect(Analytics.clean("setting", "whisper_model") == nil)
}

@Test func analyticsFramesHaveNoPaths() {
    let mac = [
        "3   Dive   0x0000000100a2c3d4 $s4Dive6EngineC4workyyF + 52",
        "4   Dive   0x0000000100a2c400 $s4Dive6EngineC5startyyF + 16",
        "/Users/someone/dev/Dive.swift:12",
    ]
    let f = Analytics.frames(mac)
    #expect(f == "$s4Dive6EngineC4workyyF | $s4Dive6EngineC5startyyF")
    #expect(!f.contains("someone") && !f.contains("/") && !f.contains("\\"))
    #expect(Analytics.clean("frames", f) as? String == f)
}

@Test func analyticsOffSwitchAndEnvironmentStopSending() {
    #expect(Analytics.allowed(optedIn: true, environment: [:]))
    #expect(!Analytics.allowed(optedIn: false, environment: [:]))
    #expect(!Analytics.allowed(optedIn: true, environment: ["OSMODIVE_NO_ANALYTICS": "1"]))
    #expect(!Analytics.allowed(optedIn: true, environment: ["DO_NOT_TRACK": "1"]))
    #expect(!Analytics.allowed(optedIn: true, environment: ["DO_NOT_TRACK": "true"]))
    #expect(Analytics.allowed(optedIn: true, environment: ["DO_NOT_TRACK": "0"]))

    for (optedIn, env) in [(false, [String: String]()), (true, ["OSMODIVE_NO_ANALYTICS": "1"]), (true, ["DO_NOT_TRACK": "1"])] {
        let (r, sent, folder) = recorder(optedIn: optedIn, env: env)
        r.track("osmodive_app_started", ["os": "macos"])
        r.dailyActive()
        r.flush(); r.finish(wait: 1)
        #expect(!r.isEnabled && r.pending == 0 && sent.count == 0)
        #expect(!FileManager.default.fileExists(atPath: folder.path), "nothing is written while off")
    }
}

@Test func analyticsTurningOffDropsTheQueue() {
    let (r, sent, folder) = recorder(ok: false)
    r.track("osmodive_app_started", ["os": "macos"])
    r.track("osmodive_daily_active")
    #expect(r.pending == 2)
    #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("queue.jsonl").path))
    r.setOptedIn(false)
    #expect(r.pending == 0)
    #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("queue.jsonl").path))
    r.track("osmodive_task", ["outcome": "finished"])
    r.flush(); r.finish(wait: 1)
    #expect(r.pending == 0 && sent.count == 0)
}

@Test func analyticsSendsBatchesAndKeepsFailures() throws {
    let (r, sent, folder) = recorder(ok: true)
    for _ in 0..<3 { r.track("osmodive_task", ["outcome": "finished", "steps": 1]) }
    r.finish(wait: 2)
    #expect(sent.count == 1 && r.pending == 0)
    let body = try #require(try JSONSerialization.jsonObject(with: sent.all[0]) as? [String: Any])
    #expect(body["api_key"] as? String == "phc_test")
    #expect((body["batch"] as? [[String: Any]])?.count == 3)
    // A failed send keeps the events, in memory and on disk, for the next try.
    let (r2, _, folder2) = recorder(ok: false)
    r2.track("osmodive_daily_active")
    r2.finish(wait: 2)
    #expect(r2.pending == 1)
    let reopened = AnalyticsRecorder(folder: folder2, key: "phc_test", platform: "macos", version: "1", optedIn: true, environment: [:]) { _, done in done(false) }
    #expect(reopened.pending == 1)
    // The install id is a random UUID kept on disk, nothing from the machine.
    let id = try String(contentsOf: folder.appendingPathComponent("install-id"), encoding: .utf8)
    #expect(UUID(uuidString: id) != nil)
    // Off forgets it: nothing on disk recognizes this Mac any more.
    r.setOptedIn(false)
    #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("install-id").path))
    #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("last-active").path))
}
