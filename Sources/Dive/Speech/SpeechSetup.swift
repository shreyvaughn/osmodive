import DiveCore
import Foundation

/// Installs the Parakeet speech model from inside the app by running Support/setup-speech.
/// Apple Speech keeps working while it runs, and on Macs without Apple silicon.
@MainActor final class SpeechSetup: ObservableObject {
    enum State: Equatable { case idle, running(String), done, failed(String) }
    @Published private(set) var state = State.idle
    private var process: Process?
    private var began = Date()

    /// Parakeet MLX runs only on Apple silicon.
    static var supported: Bool {
        #if arch(arm64)
        true
        #else
        false
        #endif
    }
    /// The installer's own line, without the tool's version.
    static func shown(_ step: String) -> String { Interface.say(step.replacingOccurrences(of: #" \(uv .*\)$"#, with: "", options: .regularExpression)) }
    /// Show the offer: Apple silicon, nothing installed yet.
    var needed: Bool { Self.supported && SpeechLanguage.current.model != nil && !Parakeet.installed }
    static let intel = "This Mac has an Intel chip, so OsmoDive uses Apple's speech recognition. The better speech model needs Apple silicon."

    /// `done` runs on the main actor after a good install.
    func start(model: SpeechLanguage.Model, script: String? = Bundle.main.path(forResource: "setup-speech", ofType: nil), done: @escaping () -> Void) {
        guard Self.supported, process == nil else { return }
        guard let script else { Usage.setup("speech", "failed", kind: "installer_missing"); return state = .failed("The installer is missing from this copy of OsmoDive. Reinstall the app.") }
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = [script, model.rawValue]
        p.environment = ["HOME": FileManager.default.homeDirectoryForCurrentUser.path, "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"]
        p.standardOutput = out; p.standardError = out; p.standardInput = FileHandle.nullDevice
        let tail = Tail()
        out.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            let line = tail.add(data)   // the latest "Step n of 3" line
            DispatchQueue.main.async { MainActor.assumeIsolated {
                if let self, self.process != nil, !line.isEmpty { self.state = .running(line) }
            } }
        }
        p.terminationHandler = { [weak self] finished in
            let code = finished.terminationStatus
            DispatchQueue.main.async { MainActor.assumeIsolated {
                guard let self else { return }
                self.process = nil
                let seconds = Date().timeIntervalSince(self.began)
                if code == 0, Parakeet.installed(model) { self.state = .done; Usage.setup("speech", "done", seconds: seconds); Usage.speech("parakeet", installSeconds: seconds); done() }
                else { Usage.setup("speech", "failed", kind: "install_exit_\(code)", seconds: seconds); self.state = .failed(tail.last.isEmpty ? "The install stopped. Check your internet connection and try again." : tail.last) }
            } }
        }
        do { try p.run() } catch { Usage.setup("speech", "failed", kind: "launch_failed"); return state = .failed("The install could not start.") }
        began = Date()
        Usage.setup("speech", "started")
        process = p
        state = .running("Starting the install")
    }

    func stop() { if process?.isRunning == true { process?.terminate() } }
}

/// Keeps the last full line of the installer's output. Used from the read handler and the exit handler.
private final class Tail: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = "", lastLine = "", step = ""
    var last: String { lock.lock(); defer { lock.unlock() }; return lastLine }
    /// Returns the latest "Step" line, or "" before the first one.
    func add(_ data: Data) -> String {
        lock.lock(); defer { lock.unlock() }
        buffer += String(decoding: data, as: UTF8.self)
        let rows = buffer.split(omittingEmptySubsequences: true, whereSeparator: { $0 == "\n" || $0 == "\r" }).map(String.init)
        buffer = (buffer.hasSuffix("\n") || buffer.hasSuffix("\r")) ? "" : (rows.last ?? "")
        if let row = rows.last { lastLine = String(row.prefix(160)) }
        if let found = rows.last(where: { $0.hasPrefix("Step ") }) { step = found }
        return step
    }
}

extension SpeechSetup {
    /// For the --render-ui pictures only.
    func preview(_ s: State) { state = s }
}
