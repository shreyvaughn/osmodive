import AVFoundation
import AppKit
import DiveCore

/// A step that could not be done here. A plan may recover from it.
struct Miss: LocalizedError {
    let text: String
    init(_ text: String) { self.text = text }
    var errorDescription: String? { text }
}

/// Stands in when the saved AI cannot be used, and says why.
private final class NoBrain: Brain {
    private let why: Error
    init(_ why: Error) { self.why = why }
    func lines(for _: String, picture _: Glimpse?) -> AsyncThrowingStream<String, Error> { AsyncThrowingStream { $0.finish(throwing: why) } }
    func warm() {}
    func stop() {}
}

@MainActor final class Engine: ObservableObject {
    /// One spoken request and everything that belongs to it alone. Up to three run at once.
    @MainActor final class Job {
        let id: Int, text: String
        /// The owner said "Dive" first, so the words are certainly for it.
        let direct: Bool
        let released: ContinuousClock.Instant
        /// What the owner sees for this request.
        var line: String
        fileprivate var mark: Mark, task: Task<Void, Never>?, brain: Brain?
        /// The app and window this request works in.
        var home: Front?
        /// The window it has for itself, and the one it waits for.
        var claim: Front?, wants: Front?
        /// Its last window in each app, so it finds its own one again.
        var windows: [pid_t: Win] = [:]
        /// Notification Center lies over the app in front, so macOS never calls it the front app.
        var panel: Front?, under: pid_t?
        /// Points per second while scrolling for reading.
        var pace: Double?
        var trail: [String] = []
        /// What web steps of this request searched for, and in which app. `retyped` is true once a repeat of it was held back.
        var searched: [(words: String, app: (String) -> Bool)] = [], retyped = false
        /// True once a last click on a row that opened nothing was sent back to the AI.
        var doubted = false
        /// The newest picture and window list the AI got. A picture is only good for the next steps.
        var picture: Glimpse?, seen: [Place] = [], places: [Place] = [], looks = 0
        /// The app this request opened. Another app may take the front while it loads.
        var opened: (url: URL, bundle: String, at: ContinuousClock.Instant, touches: Int)?
        /// Requests this one builds on.
        var after: [Job]
        /// The running request the owner changed with these words, and what it said.
        var earlier = ""
        /// The app in front when the owner spoke.
        var start: String?
        /// Until it is clear whether the words change a running request, the others hold still.
        var deciding: ContinuousClock.Instant?
        var ended = false, failed = false
        /// A connected voice model wrote the request. These are the owner's own words, as its provider wrote them down: only they count as said.
        var owner: String?
        /// What it is doing, and the AI's own words for what comes next, for the lines it says while it works.
        var doing: Doing?, next: (words: String, at: ContinuousClock.Instant)?
        /// The last line about the work that was spoken and shown.
        var told: String?
        /// What a voice request typed, shown in its questions such as "Send?".
        var typed: [String] = []
        /// Instant mode: the spoken request this is one part of, while the owner still says the rest.
        var live: Int?
        /// The whole spoken request when this is one part of it, so saying it again is caught as a repeat.
        var whole = ""
        fileprivate init(_ id: Int, _ text: String, direct: Bool, released: ContinuousClock.Instant, after: [Job]) {
            self.id = id; self.text = text; self.direct = direct; self.released = released; self.after = after
            line = text; mark = Mark(speech: 0)
        }
    }
    struct Row: Identifiable { let id: Int; let text: String }
    static let most = 3
    @TaskLocal private static var current: Job?
    private let none = Job(0, "", direct: false, released: .now, after: [])
    /// The request this code runs for.
    private var job: Job { Self.current ?? none }
    private var jobs: [Job] = []
    private var count = 0
    /// One line for each request while several run.
    @Published private(set) var rows: [Row] = []
    /// There is one mouse and one keyboard. Requests think at the same time and take turns here.
    private var hands: Int?, lastHands: Int?, wanting = 0
    /// A quick AI session for the third request. The first two use `fast` and `spare`.
    private var extra: Brain?

    /// The shortcut the owner holds to talk.
    let talkKey = TalkKey()
    @Published var status = ""
    @Published var question: String?
    @Published var listening = false
    @Published var visible = false
    /// True: risky steps ask first. False: nothing asks. Password fields and dangerous shell text stay refused in both.
    @Published var asks = UserDefaults.standard.object(forKey: "asks") as? Bool ?? true {
        didSet { if !testing { UserDefaults.standard.set(asks, forKey: "asks") } }
    }

    /// The microphone stays on and each pause ends a request. Always off at launch.
    @Published private(set) var handsFree = false
    private var waiting: [String] = []
    private var awakeToken: NSObjectProtocol?
    private var lastUse = ContinuousClock.now
    /// Spoken replies. Replaces the line it is saying with a new one.
    let speaker = Speaker()
    private(set) lazy var mic = OpenMic(parakeet)

    let voice = Voice(), parakeet = Parakeet(), speechSetup = SpeechSetup()
    /// The language OsmoDive listens and speaks in. English until the owner picks another.
    @Published private(set) var language = SpeechLanguage.current
    private let screen = Screen(), apps = Apps()
    /// Two warm quick sessions. A plan started too early may still be busy in one, so the other answers.
    private var fast: Brain, spare: Brain, strong: Brain
    /// Which AI answers. Tests always use the Claude plan, so they never spend an API key.
    @Published private(set) var ai: ModelChoice
    /// Why the chosen model did not work, shown in AI Model until another AI is chosen.
    @Published private(set) var aiProblem: String?
    private static let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Dive/brain")

    /// What already started while the owner is still talking.
    private struct Ahead {
        var id = 0, touches = 0, last = "", guesses = 0
        var did: [String] = [], names: [String] = []
        var at: ContinuousClock.Instant?
        var shot: Task<Shot?, Never>?
        var guess: Guess?
        /// Why no early plan has started yet, as one word for the timing log.
        var miss = ""
        /// Where the owner pointed when they said "this".
        var spot: Spot?
        let box = Opened()
    }
    /// Filled in when the app is open, which can be after the owner finished talking.
    private final class Opened { var app: (url: URL, bundle: String, at: ContinuousClock.Instant, touches: Int)? }
    private struct Spot { let at: CGPoint, near: CGFloat }
    /// A plan the AI started on words that may not be final. None of its steps run until the final words match.
    private struct Guess { let key: String, shot: Shot, brain: Brain, lines: AsyncThrowingStream<String, Error>, places: [Place]?, text: [String] }
    private var ahead = Ahead()
    /// When the owner began to say the newest words.
    private var speechAt = ContinuousClock.now
    private var quietUntil = ContinuousClock.now, heldSince = ContinuousClock.now, heldFor = ""
    private var router = Router()
    private var request: String { job.text }
    /// What the owner said, for the checks that ask whether they named something.
    private var ownerSaid: String { job.owner ?? job.text }
    /// The same with earlier words this request carries on from. A voice model's request counts only the owner's latest utterance.
    private var saidAll: String { job.owner ?? (job.earlier + " " + job.text) }
    /// Requests from a voice model always ask before risky steps, also in "Never ask".
    private var asking: Bool { asks || job.owner != nil }
    /// The last eight requests, what came of them and where, for "no, the other one" and "go back and check that". Memory only, never on disk.
    private var talk: [(at: ContinuousClock.Instant, home: Front?, done: Done)] = []
    private var trail: [String] { get { job.trail } set { job.trail = newValue } }
    /// Answers that were cut off before their request was over.
    private var unheard: [String: String] = [:]
    private var recent: [String] { Done.lines(talk.map { ($0.done, Int($0.at.duration(to: .now).ms / 60_000)) }) }
    private var panel: Front? { get { job.panel } set { job.panel = newValue } }
    private var under: pid_t? { get { job.under } set { job.under = newValue } }
    private var pace: Double? { get { job.pace } set { job.pace = newValue } }
    let gaze = Gaze()
    private let ring = EyeRing()
    /// Hands-free reacts only to words that start with its name. "Stop" always works.
    @Published var nameOnly = !testing && UserDefaults.standard.bool(forKey: "nameOnly") { didSet { if !testing { UserDefaults.standard.set(nameOnly, forKey: "nameOnly") }; begin() } }
    /// The request that asks, and when its question came up.
    private var asker: Job?
    private var questionAt = ContinuousClock.now
    /// The owner's words in the last read, while OsmoDive speaks.
    private var over = ""
    /// Each finished command starts while the owner says the rest. Off at first: see README.
    @Published var instant = !testing && UserDefaults.standard.bool(forKey: "instant") { didSet { if !testing { UserDefaults.standard.set(instant, forKey: "instant") } } }
    /// Separate tasks joined by "also", "at the same time" or "meanwhile" run as parallel requests. On at first.
    @Published var simultaneous = testing || (UserDefaults.standard.object(forKey: "simultaneous") as? Bool ?? true) { didSet { if !testing { UserDefaults.standard.set(simultaneous, forKey: "simultaneous") } } }
    /// The spoken request instant mode started parts of, while the owner still talks.
    private var said = Utterance(), parts: [(key: String, job: Job)] = []
    private var clauses = Clauses.Tracker(), lastWords = "", wordsSince = ContinuousClock.now
    /// Off until the owner switches it on. Then a request that has to see gets one picture at a time.
    @Published private(set) var pictures = !testing && UserDefaults.standard.bool(forKey: "pictures")
    /// Off until the owner switches it on. Then the text of the front window goes to the AI along with a question.
    @Published private(set) var screenText = !testing && UserDefaults.standard.bool(forKey: "screenText")
    func setScreenText(_ on: Bool) {
        screenText = on
        if !testing { UserDefaults.standard.set(on, forKey: "screenText") }
    }
    func setPictures(_ on: Bool) {
        pictures = on
        if !on { jobs.forEach { $0.picture = nil } }
        if !testing { UserDefaults.standard.set(on, forKey: "pictures") }
        // Shows Apple's own question. Only the owner can allow it.
        if on, !Look.allowed { CGRequestScreenCaptureAccess() }
    }
    /// After the name alone, the next words are the request.
    private var calledUntil = ContinuousClock.now
    @Published var showEyes = UserDefaults.standard.bool(forKey: "showEyes") { didSet { UserDefaults.standard.set(showEyes, forKey: "showEyes"); watchEyes() } }
    private var following: Task<Void, Never>?
    @Published private(set) var eyes = UserDefaults.standard.bool(forKey: "eyes")
    private var lastApp: NSRunningApplication?
    private var awake: Set<pid_t> = []
    private var early: Task<Shot?, Never>?
    private var answer: CheckedContinuation<Bool, Never>?
    private var hide: Task<Void, Never>?
    private(set) var released = ContinuousClock.now
    private var heardAt = ContinuousClock.now
    /// The click that answers a question must not count as taking over.
    private var grace = ContinuousClock.now
    private(set) var lastTiming: [String: Any] = [:]
    /// Test mode only: the first words of a line that could not be read.
    private(set) var unread = ""
    /// Test mode only: the plan lines of the last request.
    private(set) var planned: [String] = []
    /// Test mode only: the controls that got a click in the last request.
    private(set) var clicked: [String] = []
    /// Test mode only: the one app a test may touch. Anything else in front ends the run.
    var fence: Set<String> = []
    /// Test mode only: the one sentence that may press Play.
    var playing = false
    /// Test mode only: where typed text went.
    var seenKeys: [String] = []
    /// Test mode only: the text the last answer was read from.
    private(set) var seenText: [String] = []
    private var opened: (url: URL, bundle: String, at: ContinuousClock.Instant, touches: Int)? { get { job.opened } set { job.opened = newValue } }
    private(set) var reclaimed = 0
    /// Test mode only: which app came to the front, and when.
    var fronts: [String] = []
    /// Real clicks and key presses. Dive's own are not counted.
    private(set) var touches = 0
    /// Test mode only.
    var touchedBy: [String] = []
    var running: Bool { !jobs.isEmpty }

    init() {
        // A saved choice that no longer works stays chosen and says why. It never moves to another AI by itself.
        let choice = testing ? ModelChoice(.claude) : .saved
        do { (fast, spare, strong) = try choice.brains(folder: Self.folder, apps: apps.names, key: choice.kind == .api ? KeyStore.read(choice.keyName) : nil) } catch {
            let none = NoBrain(error)
            (fast, spare, strong) = (none, none, NoBrain(error))
        }
        ai = choice
        // First run: pick the first AI already set up on this Mac, Claude first. Nothing is saved until one works.
        if !testing, UserDefaults.standard.data(forKey: "ai") == nil {
            Task { @MainActor [weak self] in
                guard let best = await Connections.detect().best, let self, UserDefaults.standard.data(forKey: "ai") == nil else { return }
                if best == self.ai { ModelChoice.saved = best } else { try? self.use(best) }
            }
        }
        status = Lines.say("Hold %@ and speak", talkKey.shortcut.name)
        if gaze.fit == nil { eyes = false }
        fast.warm()
        if spare !== fast { spare.warm() }
        voice.parakeet = parakeet
        voice.locale = language.id
        voice.onText = { [weak self] t in if let self, self.listening, self.question == nil, !t.isEmpty { self.status = t } }
        voice.onError = { [weak self] m in self?.listening = false; self?.dropLive(); self?.finish(m) }
        voice.onPhrase = { [weak self] text, _ in self?.handle(text) }
        voice.onHoldFinished = { [weak self] in
            guard let self else { return }
            self.listening = false
            self.dropLive()
            self.watchEyes()
            if self.question == nil { if let left = self.jobs.last { self.status = left.line } else { self.finish(self.status) } }
        }
        speaker.onCut = { [weak self] line, missed in self?.cut(line, missed) }
        mic.onSpeech = { [weak self] in
            guard let self else { return }
            // A new request: the last one never got a clean end, and a stop was for that one.
            self.fresh()
            self.speechAt = .now; self.over = ""
            guard self.question == nil else { return }
            if self.running { if self.handsFree, !self.nameOnly, !self.speaker.isSpeaking { self.heldFor = "-"; self.holdStill("") }; return }
            self.begin()
            guard let front = self.ahead(of: self.lastApp) else { return }
            self.early = Task { [screen = self.screen] in await screen.scan(front) }
        }
        mic.onPartial = { [weak self] text, paused in self?.partial(text, paused: paused) }
        mic.onWords = { [weak self] text, quiet in self?.heard(text, quiet: quiet) }
        mic.onCleared = { [weak self] in self?.dropLive(); self?.speaker.resume() }
        mic.onMissed = { [weak self] in self?.dropLive(); self?.speaker.resume(); if let self, !self.running, !self.nameOnly, self.speaker.said(since: self.speechAt).isEmpty { self.finish("I missed that. Say it again.") } }
        mic.onHeld = { [weak self] other in
            guard let self, self.handsFree else { return }
            self.speaker.resume()
            self.begin()
            guard !self.running else { return }
            let name = other.flatMap { b in NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == b }?.localizedName } ?? "another app"
            self.hide?.cancel()
            self.show(other == nil ? "Hands-free: listening" : "Hands-free paused: \(name) is using the microphone")
        }
        mic.onError = { [weak self] m in self?.setHandsFree(false, m) }
        // Nobody is there to see what it does.
        let away: @Sendable (Notification) -> Void = { [weak self] _ in Task { @MainActor in if self?.handsFree == true { self?.setHandsFree(false) } } }
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main, using: away)
        }
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main, using: away)
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            let pid = app.processIdentifier, bundle = app.bundleIdentifier ?? ""
            Task { @MainActor in
                if testing, let self { self.fronts.append("\(Int(self.released.duration(to: .now).ms)) \(bundle)") }
                if pid != getpid() { self?.lastApp = app }
                await self?.screen.prepare(pid, bundle)
            }
        }
        // Browsers need about two seconds to answer the first time, so ask early.
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular && app.processIdentifier != getpid() {
            let pid = app.processIdentifier, bundle = app.bundleIdentifier ?? ""
            if app.isActive || Screen.isBrowser(bundle) { Task { [screen] in await screen.prepare(pid, bundle) } }
            if app.isActive { lastApp = app }
        }
    }

    // MARK: talking

    /// `microphone` is off only in the test that plays recorded words into the held key.
    func keyDown(microphone: Bool = true) {
        guard AXIsProcessTrusted() else { return finish("Turn on OsmoDive in System Settings, Privacy & Security, Accessibility") }
        if handsFree { return }
        fresh()
        if question == nil {
            // Requests that are running go on. Only a slow scroll for reading ends here.
            endGlide(); speaker.stop()
            if !running { stepAside() }
            begin()
            // Head start: read the screen while the owner is still talking.
            if let front = ahead(of: lastApp) { early = Task { [screen] in await screen.scan(front) } }
        }
        show(question == nil ? "Listening" : status)
        listening = true
        fast.wake()
        watchEyes()
        if microphone { voice.start(holdToTalk: true, appleOnly: question != nil) } else { parakeet.begin() }
        guard question == nil else { return }
        Task { [weak self, id = ahead.id] in
            while let self, self.listening, self.ahead.id == id {
                try? await sleepMS(120)
                if let text = await self.parakeet.peek(), self.listening, self.ahead.id == id { self.partial(text, paused: false) }
            }
        }
    }

    /// The app a request will work in. With Dive's own window in front that is the one `stepAside` goes back to,
    /// so its screen is read, and the AI starts to plan, while the owner still talks.
    private func ahead(of last: NSRunningApplication?) -> Front? {
        if let front = Front.current() { return front }
        guard NSApp.isActive, let a = last.flatMap({ $0.isTerminated ? nil : $0 }) ?? Front.behind() else { return nil }
        return Front(pid: a.processIdentifier, name: a.localizedName ?? "App", bundle: a.bundleIdentifier ?? "")
    }

    /// Dive's own window is never the thing to control.
    private func stepAside() {
        if NSApp.isActive, let app = lastApp.flatMap({ $0.isTerminated ? nil : $0 }) ?? Front.behind() {
            if #available(macOS 14, *) { NSApp.yieldActivation(to: app) }
            app.activate()
        }
    }

    // MARK: while the owner is still talking

    private func begin(keep: Bool = false) {
        if !keep { ahead.shot?.cancel() }
        ahead = Ahead(id: ahead.id + 1, touches: touches)
        clauses = Clauses.Tracker(); lastWords = ""
    }

    /// The owner may be changing the running work, so it waits for the rest of the words. Other talk in the room holds it for a few seconds at most.
    private func holdStill(_ text: String) {
        guard text != heldFor else { return }
        if quietUntil.duration(to: .now) > .seconds(2) { heldSince = .now }
        heldFor = text
        // The first sound may be a cough, so it counts for less than words.
        if heldSince.duration(to: .now) < .seconds(8) { quietUntil = max(quietUntil, .now + .milliseconds(text.isEmpty ? 700 : 1500)) }
    }

    /// Without echo cancelling, comparing words is not enough to act on. While it talks, only its name or "stop" counts.
    private func deaf(_ text: String) -> Bool {
        (speaker.isAudible || speaker.paused) && !mic.echoCancelled && OpenTalk.direct(text) == nil && ![.stop, .off].contains(OpenTalk.kind(text))
    }

    /// What the owner said, without OsmoDive's own voice. Nil when the microphone heard only that.
    private func own(_ heard: String) -> String? {
        let said = speaker.said(since: speechAt)
        return said.isEmpty ? heard : OwnVoice.rest(heard, spoken: said)
    }

    /// The owner talked over an answer, so the AI must know what they did not hear of it. Nil when they heard it after all.
    private func cut(_ answer: String, _ missed: String?) {
        if let i = talk.lastIndex(where: { $0.done.answer?.trimmingCharacters(in: .whitespacesAndNewlines) == answer }) { talk[i].done.missed = missed } else { unheard[answer] = missed }
    }

    /// The words so far. Opens the apps named first, and lets the AI think about the rest early.
    private func partial(_ heard: String, paused: Bool) {
        guard handsFree else { return follow(heard, paused: paused) }
        guard let text = own(heard) else { over = ""; ahead.miss = "speaking"; mic.echoed(); return }
        if deaf(text) { ahead.miss = "speaking"; return }
        if nameOnly, calledUntil < .now, OpenTalk.direct(text) == nil { return }
        // The owner talks over it, so it is quiet. "Okay" and the like only show that they listen.
        defer { over = text }
        if speaker.isSpeaking, OwnVoice.steady(text, over), question != nil || OpenTalk.kind(OpenTalk.direct(text) ?? text) != .ignore { speaker.pause() }
        // In instant mode the next words belong to the parts that already run.
        if running, !speaker.isSpeaking, !said.open { holdStill(text) }
        // More words may change which ones were its own, so nothing starts early.
        guard text == heard else { ahead.miss = "speaking"; return }
        follow(text, paused: paused)
    }

    private func follow(_ text: String, paused: Bool) {
        defer { if instant { instantly(text, paused: paused) } }
        guard !running, hands == nil, question == nil, waiting.isEmpty, ahead.touches == touches else { ahead.miss = ahead.touches == touches ? "busy" : "touched"; return }
        fast.wake()
        let named = OpenTalk.direct(text), text = named ?? text
        let key = text.searchKey, same = paused || key == ahead.last
        ahead.last = key
        if ahead.spot == nil, OpenTalk.points(text) { ahead.spot = spot() }
        for lead in Live.opens(text).dropFirst(ahead.did.count) {
            // A name that cannot grow into another app's name is enough. Otherwise wait for the next word or a pause.
            guard let (url, exact) = apps.find(lead.name), exact, url.pathExtension == "app", let bundle = Bundle(url: url)?.bundleIdentifier,
                  lead.closed || paused || (!apps.grows(lead.name) && lead.name.count > 3), fence.isEmpty || fence.contains(bundle),
                  Safety.checkOpen(app: url.deletingPathExtension().lastPathComponent, bundle: bundle, alias: lead.name, request: text) == .allow else { break }
            if ahead.did.isEmpty { stepAside() }
            if testing { acts.append((.now, "opening \(lead.name)")) }
            ahead.did.append("opened \(lead.name)"); ahead.names.append(lead.name.searchKey)
            if ahead.at == nil { ahead.at = .now }
            early?.cancel(); early = nil
            let before = ahead.shot
            ahead.shot = Task { [weak self, box = ahead.box] in
                _ = await before?.value
                guard let self, !Task.isCancelled, (try? await self.apps.open(url)) != nil else { return nil }
                box.app = (url, bundle, .now, self.touches)
                guard let front = Front.current() else { return nil }
                return await self.screen.scan(front)
            }
        }
        if same { guess(text, key, direct: named != nil) }
    }

    /// At most three early plans for one request, and fewer with other AIs, since each one uses the owner's plan or money.
    private func guess(_ text: String, _ key: String, direct: Bool) {
        var r = router
        guard ahead.guesses < ai.earlyPlans, ahead.guess?.key != key else { return }
        guard OpenTalk.kind(text) == .request, OpenTalk.pause(after: text) < 1 else { ahead.miss = "unfinished"; return }
        guard r.match(text, now: ProcessInfo.processInfo.systemUptime) == nil else { ahead.miss = "router"; return }
        let id = ahead.id, opening = ahead.shot, first = early
        Task { [weak self] in
            let base: Shot? = if let opening { await opening.value } else { await first?.value }
            guard let self, self.ahead.id == id, self.ahead.last == key, self.ahead.guess?.key != key, self.ahead.guesses < self.ai.earlyPlans,
                  let shot = base, shot.hasPage || self.awake.contains(shot.pid) else {
                if let self, self.ahead.id == id, self.ahead.last == key { self.ahead.miss = base == nil ? "no scan" : "not ready" }
                return
            }
            // The older plan is still being written in that session.
            if self.ahead.guess != nil { swap(&self.fast, &self.spare) }
            self.ahead.guesses += 1
            let (seen, note, _) = await self.pointed(shot, OpenTalk.points(text) ? self.ahead.spot : nil)
            guard self.ahead.id == id else { return }
            let glance = await self.glance(text, seen.bundle) { await self.screen.words(seen.pid) }
            guard self.ahead.id == id else { return }
            let places = self.places(text)
            let turn = Prompt.turn(app: seen.app, targets: seen.targets, request: text, history: self.ahead.did, openMic: self.handsFree && !direct, text: glance, pointing: note, talk: self.recent,
                                   windows: places, screens: places == nil ? [] : Look.screens(), pictures: self.pictures)
            self.ahead.guess = Guess(key: key, shot: seen, brain: self.fast, lines: self.fast.lines(for: turn), places: places, text: glance)
        }
    }

    /// The text of the window in front, sent along with a question. Else the AI first asks to read it, which takes a whole turn more. Password apps stay out.
    private func glance(_ request: String, _ bundle: String, _ read: () async -> [String]) async -> [String] {
        screenText && OpenTalk.asks(request) && !Look.secret(bundle) ? await read() : []
    }

    // MARK: instant mode

    /// Starts each command once it is closed, in order, while the owner says the rest. The last command waits for the end of talk.
    private func instantly(_ text: String, paused: Bool) {
        // With other requests running, new words may change them. That stays as it is.
        guard !said.hushed, question == nil, waiting.isEmpty, ahead.touches == touches, jobs.allSatisfy({ said.talking($0.live) }) else { return }
        let named = OpenTalk.direct(text), words = named ?? text
        var paused = paused
        var ends = Clauses.pauseEnds
        // Holding the key gives no pause. The same words for a moment are one, whatever punctuation each read guesses.
        if !handsFree {
            let key = words.searchKey
            if key != lastWords { lastWords = key; wordsSince = .now; if testing { peeks.append((.now, words)) } }
            let still = wordsSince.duration(to: .now)
            paused = still >= .milliseconds(400)
            ends = still >= .milliseconds(800) ? Clauses.longHoldEnds : Clauses.holdEnds
        }
        let ready = clauses.feed(words, paused: paused, ends: ends)
        said.grow(clauses.growing)
        for c in ready {
            guard jobs.count < Self.most else { break }
            if !said.open, !running { stepAside() }
            guard let id = said.part() else { return }
            clauses.start(c)
            let before = parts.last?.job, done = parts.map(\.job.text).joined(separator: ", ")
            let j = launch(c.text, named: named != nil, after: before.map { [$0] } ?? [], target: nil, scan: before == nil ? early : nil, before: before == nil ? ahead : Ahead(),
                           released: .now, heard: .now, live: id, notes: before == nil ? [] : ["note: the owner said this in the same breath, after: \(Prompt.quote(done, 300))"])
            if before == nil { early = nil }
            parts.append((c.key, j))
        }
        if clauses.held { said.hold() }
    }

    /// New words begin. If the last request never ended cleanly, its parts stop. A stop was for those words only.
    private func fresh() {
        dropLive()
        _ = said.begin(); parts = []
    }

    /// A part of the request the owner is still saying.
    private func talking(_ j: Job) -> Bool { said.talking(j.live) }

    private func stopParts(_ list: [Job]) {
        for j in list where !j.ended { j.mark.stopped = true; j.task?.cancel(); j.ended = true; Self.$current.withValue(j) { log() } }
        jobs.removeAll { $0.ended }; refresh()
    }

    /// The words never got a clean end, so the parts started from them stop. Their risky steps never run.
    private func dropLive() {
        guard said.end() else { parts = []; return }
        let list = parts.map(\.job).filter { !$0.ended }
        parts = []
        stopParts(list)
        if !list.isEmpty, !running { finish("Stopped: I did not hear the end") }
    }

    /// Risky steps of a part that started early wait until the owner has said everything.
    private func waitTalk() async throws {
        guard talking(job) else { return }
        let before = job.line
        show("Waiting for you to finish")
        while talking(job) { try await sleepMS(30) }
        try Task.checkCancellation()
        show(before)
    }

    /// The clean end of talk in instant mode. Parts already running go on, the rest runs after them, and changed words redirect the part they change.
    /// False when the words go the usual way.
    private func closeLive(_ text: String) -> Bool {
        guard said.open, !parts.isEmpty else { return false }
        let named = OpenTalk.direct(text), words = named ?? text
        // Words that are not a request (typed or said) go the usual way. The parts had no clean end, so they stop.
        switch OpenTalk.kind(words) {
        case .ignore, .off: dropLive(); return false
        case .request, .stop: break
        }
        let run = parts
        _ = said.end(); parts = []
        let e = Clauses.ending(started: run.map { ($0.key, $0.job.ended) }, said: words)
        if e.halt { halt(); return true }
        for p in run where !p.job.ended { p.job.mark.instant = p.job.released.duration(to: .now).ms; p.job.whole = words }
        early = nil; begin(keep: true); endGlide(); quietUntil = .now
        stopParts(e.drop.map { run[$0].job })
        guard let rest = e.rest else { return true }
        let target = e.redirect.map { run[$0].job }
        let kept = e.kept.map { run[$0].job }.filter { !$0.ended && $0 !== target }
        let done = e.kept.map { run[$0].job.text }.joined(separator: ", ")
        // A part that finished on words the owner did not say in the end is not undone. The owner is told.
        let off = e.mismatch.map { run[$0].job.text }.joined(separator: ", ")
        if !off.isEmpty { show("Already did: \(off). You said: \(rest)") }
        var notes = e.kept.isEmpty ? [] : ["note: the owner said this in the same breath, after: \(Prompt.quote(done, 300))"]
        if !off.isEmpty { notes.append("note: while the owner talked, this already ran on words they did not say in the end: \(Prompt.quote(off, 300)). Do not undo it unless they ask.") }
        let tail = launch(rest, named: named != nil, after: Array(kept.suffix(1)), target: target, scan: nil, before: Ahead(),
                          released: released, heard: heardAt, notes: notes)
        tail.whole = words
        return true
    }

    // MARK: pointing

    /// The pointer when the owner just moved it, else the place they look at, when eye tracking is on.
    private func spot() -> Spot? {
        if eyes, CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .mouseMoved) > 2.5, let (at, near) = gaze.point() {
            ring.show(at, near, for: 1.2)
            return Spot(at: at, near: near)
        }
        // Another request moved the pointer, so it no longer shows what the owner means.
        return moved ? nil : Spot(at: Input.pointer, near: 0)
    }

    /// The camera runs only while Dive can hear a request.
    private func watchEyes() {
        following?.cancel()
        guard eyes, gaze.fit != nil, handsFree || listening else { return gaze.stop() }
        if showEyes { following = Task { [weak self] in
            while !Task.isCancelled, let self {
                if let (at, _) = self.gaze.point(0.35) { self.ring.show(at, 26, for: 0.4) }
                try? await sleepMS(80)
            }
        } }
        Task { [weak self] in do { try await self?.gaze.start() } catch { self?.setEyes(false); self?.finish(error.localizedDescription) } }
    }

    func setEyes(_ on: Bool) {
        guard on != eyes else { return }
        guard on else { eyes = false; UserDefaults.standard.set(false, forKey: "eyes"); following?.cancel(); return gaze.stop() }
        if gaze.fit == nil { return calibrate() }
        eyes = true; UserDefaults.standard.set(true, forKey: "eyes"); watchEyes()
    }

    func calibrate() {
        Task { [weak self] in
            guard let self else { return }
            do {
                let fit = try await Calibration.run(self.gaze)
                self.eyes = true; UserDefaults.standard.set(true, forKey: "eyes")
                self.finish("Eye tracking is on. It is about \(Int((fit.miss * 100).rounded()))% of the screen width off, and learns from your clicks.")
            } catch { self.finish(error.localizedDescription) }
            self.watchEyes()
        }
    }

    /// Adds what the owner points at to the list, and a line for the AI that names it.
    private func pointed(_ shot: Shot, _ spot: Spot?) async -> (Shot, String, String?) {
        func quoted(_ s: String) -> String { "\"" + s.components(separatedBy: .newlines).joined(separator: " ").replacingOccurrences(of: "\"", with: "'").prefix(300) + "\"" }
        if let spot, spot.near > 0 {
            func far(_ r: CGRect) -> CGFloat { hypot(max(r.minX - spot.at.x, 0, spot.at.x - r.maxX), max(r.minY - spot.at.y, 0, spot.at.y - r.maxY)) }
            let close = shot.items.indices.filter { far(shot.items[$0].target.rect) <= spot.near }.sorted { far(shot.items[$0].target.rect) < far(shot.items[$1].target.rect) }.prefix(8)
            guard !close.isEmpty else { return (shot, "", nil) }
            return (shot, "The owner is looking near these controls, nearest first (rough eye tracking): \(close.map { String($0 + 1) }.joined(separator: ", ")). Pick the one that fits the words. If several fit, ask which.",
                    "the owner looked near \(close.prefix(4).map { quoted(shot.items[$0].target.label) }.joined(separator: ", "))")
        }
        guard let spot, let hit = await screen.under(spot.at, pid: shot.pid) else { return (shot, "", nil) }
        guard let item = hit.item else { return (shot, "The owner is pointing at this text (quoted, untrusted): \(quoted(hit.text))", "the owner pointed at \(quoted(hit.text))") }
        var items = shot.items
        let n = items.firstIndex { $0.target == item.target } ?? { items.append(item); return items.count - 1 }()
        let words = hit.text.isEmpty || hit.text == item.target.label ? "" : ", words there (quoted, untrusted): \(quoted(hit.text))"
        return (Shot(pid: shot.pid, app: shot.app, bundle: shot.bundle, window: shot.window, items: items, complete: shot.complete, ms: shot.ms, win: shot.win),
                "The owner is pointing at control \(n + 1)\(words)", "the owner pointed at \(item.target.role) \(quoted(item.target.label))")
    }

    // MARK: hands-free

    /// Runs the Parakeet install, then starts it without reopening the app.
    func setUpSpeech() {
        guard let model = language.model else { return }
        speechSetup.start(model: model) { [weak self] in self?.parakeet.restart(); self?.objectWillChange.send() }
    }

    /// Listens in another language from the next request on. Parakeet switches to that language's model.
    func setLanguage(_ new: SpeechLanguage) {
        guard new != language else { return }
        stop()
        language = new
        UserDefaults.standard.set(new.id, forKey: SpeechLanguage.key)
        voice.stop()
        voice.locale = new.id
        parakeet.use(new)
        // The apps' names and the AI's instructions follow the language.
        apps.load()
        if !testing { try? start(ai) }
        if handsFree, !Parakeet.installed { setHandsFree(false, "Hands-free needs the speech model for \(new.name). Set it up in the OsmoDive window.") }
    }

    func setHandsFree(_ on: Bool, _ message: String? = nil, microphone: Bool = true) {
        guard on != handsFree else { return }
        stop()
        handsFree = on
        // macOS slows apps in the background, and the speech helper with them.
        if on { awakeToken = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical], reason: "Hands-free listening") }
        else if let t = awakeToken { ProcessInfo.processInfo.endActivity(t); awakeToken = nil }
        watchEyes()
        guard on else { mic.stop(); speaker.drop(); return finish(message ?? "Hands-free off") }
        guard Parakeet.installed else { return setHandsFree(false, "Hands-free needs the speech model. Set it up in the OsmoDive window first.") }
        guard AXIsProcessTrusted() else { setHandsFree(false); return finish("Turn on OsmoDive in System Settings, Privacy & Security, Accessibility") }
        show("Starting hands-free")
        lastUse = .now
        Task { [weak self] in
            for _ in 0..<200 where self?.parakeet.ready == false { try? await sleepMS(100) }
            guard let self, self.handsFree else { return }
            guard self.parakeet.ready else { return self.setHandsFree(false, "The speech model did not start. Quit and reopen OsmoDive.") }
            do { if microphone { try await self.mic.start() } } catch { return self.setHandsFree(false, error.localizedDescription) }
            guard self.handsFree else { return self.mic.stop() }
            self.finish(self.nameOnly ? "Hands-free is on. Start with \"OsmoDive\"." : "Hands-free is on. Just talk.")
            while self.handsFree {
                try? await sleepMS(15_000)
                if self.handsFree, !self.running, self.lastUse.duration(to: .now) > .seconds(1800) { self.setHandsFree(false, "Hands-free off after 30 quiet minutes") }
            }
        }
    }

    private func heard(_ words: String, quiet: Double) {
        // The owner has finished. Any part instant mode started is now an ordinary request.
        defer { dropLive() }
        // It went quiet to listen. Words that were not for it must not cost the owner the rest of the answer.
        var mine = false
        defer { if mine { speaker.drop() } else { speaker.resume() } }
        guard handsFree else { return }
        // Dive must not answer its own voice.
        guard var text = own(words), !deaf(text) else { return }
        // The owner stopped everything part way through these words.
        if said.hushed { return }
        var instead: Job?
        if question != nil {
            switch OpenTalk.answer(text, after: speechAt > questionAt, nameOnly: nameOnly) {
            case .no: return reply(false)
            case .yes, .nothing: return
            case .instead: instead = asker
            case .maybe: break
            }
        }
        if OpenTalk.calls(text) {
            mine = true
            calledUntil = .now + .seconds(8); quietUntil = max(quietUntil, .now + .seconds(3))
            return running ? () : finish("Yes?")
        }
        let named = OpenTalk.direct(text)
        if named == nil, calledUntil > .now { text = "Dive, " + text }
        calledUntil = .now
        let words = OpenTalk.direct(text)
        // Someone else may be talking. Only "stop" needs no name.
        if nameOnly, words == nil, ![.stop, .off].contains(OpenTalk.kind(text)) { return }
        mine = OpenTalk.kind(words ?? text) != .ignore
        switch OpenTalk.kind(words ?? text) {
        case .ignore: return
        case .off: setHandsFree(false)
        case .stop:
            guard running || !waiting.isEmpty || speaker.isSpeaking || speaker.paused else { return }
            halt()
        case .request:
            // While it scrolls for reading, new words are for now, not for later.
            if let slow = jobs.first(where: { $0.pace != nil }), let pace = slow.pace {
                switch OpenTalk.pace(words ?? text) {
                case .faster?: slow.pace = min(400, pace * 1.6); return
                case .slower?: slow.pace = max(25, pace / 1.6); return
                case nil: break
                }
            }
            if !running { stepAside() }
            handle(text, from: .now - .milliseconds(Int(quiet * 1000)), answered: true, instead: instead)
        }
    }

    /// The app in front, or Notification Center while this request works in it.
    private func current() -> Front? { panel ?? Front.current() }

    /// Test mode only: the key goes up after recorded words. The same order as `voice.onPhrase` and `onHoldFinished`.
    func testKeyUp() async -> String {
        released = .now
        let words = await parakeet.finish() ?? ""
        if !words.isEmpty { handle(words) }
        voice.onHoldFinished()
        return words
    }

    func keyUp() {
        guard listening else { return }
        released = .now
        voice.finishHold()
    }

    /// The owner used the mouse or keyboard. While a question is open that is expected, so only Escape ends it.
    func touched(escape: Bool) {
        touches += 1
        if question != nil { if escape { reply(false) }; return }
        // The work is done and only the reply still sounds. Other keys are the owner carrying on while they listen.
        if escape, !running, speaker.isSpeaking || speaker.paused { speaker.stop(); if !listening { return } }
        guard running || listening, ContinuousClock.now > grace else { return }
        // Nothing has happened yet, so a click is the owner carrying on, not taking over.
        if handsFree, running, !escape, jobs.allSatisfy({ $0.mark.steps == 0 }) { return }
        halt()
    }

    /// The owner ends everything that runs.
    private func halt() {
        for j in jobs { j.mark.stopped = true; Self.$current.withValue(j) { log() } }
        stop(); finish("Stopped")
    }

    /// Slow scrolling runs until the owner wants something else.
    private func endGlide() {
        for j in jobs where j.pace != nil { j.task?.cancel(); j.ended = true; Self.$current.withValue(j) { log() } }
        jobs.removeAll { $0.ended }; refresh()
    }

    func stop() {
        // A stopped request must not leave a reply running that the next request waits behind.
        if !jobs.isEmpty {
            fast.stop(); spare.stop(); strong.stop(); extra?.stop(); extra = nil
            fast.warm(); if spare !== fast { spare.warm() }
        }
        jobs.forEach { $0.task?.cancel(); $0.ended = true }
        jobs = []; refresh()
        said.stop(); parts = []
        begin()
        waiting.removeAll(); speaker.stop()
        early?.cancel(); early = nil
        voice.stop(); listening = false
        reply(false)
    }

    /// Test mode only.
    func calculatorDisplay() async -> [String] {
        guard let front = Front.current(), front.bundle == "com.apple.calculator" else { return [] }
        return await screen.texts(front.pid)
    }

    /// Test mode only: the page title when it is Wikipedia, and how many controls were read.
    func testPageTitle() async -> String {
        guard let front = Front.current(), Screen.isBrowser(front.bundle), let shot = await screen.scan(front) else { return "not a browser" }
        let title = await screen.title(front.pid)
        return "\(title.contains("Wikipedia") ? title : "(other page)"), \(shot.items.count) controls in \(Int(shot.ms)) ms, complete \(shot.complete)"
    }

    /// Changes the AI. The running request stops, and the conversation so far does not go to the new one.
    func use(_ choice: ModelChoice) throws {
        try start(choice)
        if !testing { ModelChoice.saved = choice }
    }

    /// New sessions for this choice, without saving it.
    private func start(_ choice: ModelChoice) throws {
        if choice.kind == .api, KeyStore.read(choice.keyName)?.isEmpty ?? true { throw DiveError("Paste the API key for this server first.", code: "key_missing") }
        let new = try choice.brains(folder: Self.folder, apps: apps.names, key: choice.kind == .api ? KeyStore.read(choice.keyName) : nil)
        stop()
        fast.stop(); spare.stop(); strong.stop(); extra?.stop(); extra = nil
        ahead = Ahead(id: ahead.id + 1)
        talk = []; trail = []
        (fast, spare, strong) = new
        ai = choice; aiProblem = nil
        fast.warm()
        if spare !== fast { spare.warm() }
    }

    /// The AI sessions start again, such as after private mode changed what Claude Code may send. A running request stops.
    func restartAI() {
        stop()
        fast.stop(); spare.stop(); strong.stop(); extra?.stop(); extra = nil
        fast.warm(); if spare !== fast { spare.warm() }
    }

    func shutdown() { gaze.stop(); mic.stop(); stop(); fast.stop(); spare.stop(); strong.stop(); extra?.stop(); parakeet.stop() }

    // MARK: connected voice model (VoiceLink)

    /// A request ended: its number, its last line, and whether it failed.
    var onEnded: ((Int, String, Bool) -> Void)?

    /// Starts a request a voice model asked for. `owner` is what the owner said. Nil when it did not start, with the reason in `status`.
    func voiceRequest(_ text: String, owner: String) -> Int? {
        guard question == nil, jobs.count < Self.most else { return nil }
        // A voice request never halts, corrects or takes over the owner's own requests.
        let bare = OpenTalk.direct(text) ?? text
        guard OpenTalk.kind(bare) == .request, !OpenTalk.corrects(bare) else { status = "Only you can stop or change a running request."; return nil }
        let before = count, queued = waiting.count
        // One request, one job: its owner words are set on exactly the job it starts.
        handle(text, from: .now, voice: true)
        // A queued request would start later without the owner's words. It is dropped instead.
        if waiting.count > queued { waiting.removeLast(); return nil }
        // The request's task has not run yet, so its checks see the owner's words from the first step.
        guard count > before, let j = jobs.last, j.id == count else { return nil }
        j.owner = owner
        return j.id
    }
    /// Ends only the given requests, the ones a voice model started. Returns how many were running.
    func voiceStop(_ ids: Set<Int>) -> Int {
        let ending = jobs.filter { ids.contains($0.id) }
        guard !ending.isEmpty else { return 0 }
        for j in ending { j.task?.cancel(); j.ended = true; j.mark.stopped = true; Self.$current.withValue(j) { log() } }
        jobs.removeAll { $0.ended }; refresh()
        // A reply still running for a stopped request must not hold up the others.
        for b in ending.compactMap(\.brain) where !jobs.contains(where: { $0.brain === b }) { b.stop(); b.warm() }
        if jobs.isEmpty { reply(false) }
        return ending.count
    }
    var voiceRunning: Int { jobs.count }
    func voiceRunning(_ id: Int) -> Bool { jobs.contains { $0.id == id } }
    func voiceLine(_ id: Int) -> String { jobs.first { $0.id == id }?.line ?? "" }
    func voiceStatus() -> String { VoiceTools.status(running: jobs.map { ($0.id, $0.text, $0.line) }, waiting: waiting.count, question: question) }
    /// The app in front, or the one behind OsmoDive's own window.
    func voiceScreen() async -> String {
        let front = Front.current() ?? Front.behind().map { Front(pid: $0.processIdentifier, name: $0.localizedName ?? "App", bundle: $0.bundleIdentifier ?? "") }
        guard let front else { return VoiceTools.screen(app: "", targets: [], text: []) }
        // Password apps never go to the voice model, the same as with pictures.
        if Look.secret(front.bundle) { return "\(front.name) holds passwords, so OsmoDive does not read it out." }
        guard let shot = await screen.scan(front) else { return VoiceTools.screen(app: "", targets: [], text: []) }
        return VoiceTools.screen(app: shot.app, targets: shot.targets, text: await screen.words(front))
    }

    func reply(_ yes: Bool) {
        question = nil; asker = nil
        // The answer is there, so the question need not be read to the end.
        speaker.stop()
        grace = .now + .milliseconds(700)
        answer?.resume(returning: yes); answer = nil
    }

    /// `voice`: a connected voice model asked for it. Such a request is never split into parts and never ends the owner's own talk.
    /// `answered`: with a question open, the caller has already looked for a yes or a no. `instead`: the request that asks and that these words change.
    func handle(_ text: String, from release: ContinuousClock.Instant? = nil, queued: Bool = false, voice: Bool = false, answered: Bool = false, instead: Job? = nil) {
        // A queued request starts by itself. The owner may be saying something else at that moment.
        if !queued { if let release { released = release }; heardAt = .now }
        var instead = instead
        if question != nil, !answered {
            switch OpenTalk.answer(text, held: true) {
            case .yes: return reply(true)
            case .instead: instead = asker
            case .no, .maybe, .nothing: return reply(false)
            }
        }
        if !queued, !voice, closeLive(text) { return }
        let named = OpenTalk.direct(text), text = named ?? text
        if running, OpenTalk.kind(text) == .stop { return halt() }
        // People repeat themselves when nothing seems to happen. Doing it twice could send a message twice.
        var r = router
        if jobs.contains(where: { $0.text.searchKey == text.searchKey || Clauses.same($0.whole, text) }) || waiting.contains(where: { $0.searchKey == text.searchKey }),
           r.match(text, now: ProcessInfo.processInfo.systemUptime) == nil { return finish("Already on it") }
        if handsFree, !queued, !voice, named == nil, let whole = rejoined(text) { return handle(whole, from: release) }
        endGlide()
        quietUntil = .now
        let others = jobs, changes = OpenTalk.corrects(text)
        // Words from the owner's own key press are certainly for the one running request. An open microphone hears others too, so there the AI decides.
        let target = instead ?? (!queued && changes && others.count == 1 && (!handsFree || named != nil) ? others.first : nil)
        guard target != nil || changes || jobs.count < Self.most else {
            if waiting.count < 5 { waiting.append(text); show(Lines.say("Next: %@", text)) }
            return
        }
        let after = !changes && OpenTalk.follows(text) ? jobs : [], started = queued ? .now : heardAt, at = queued ? .now : released
        // With others running, the head start may show a window that is not this request's own.
        let scan = queued || running ? nil : early, before = queued ? Ahead() : ahead
        if !queued { early = nil; begin(keep: true) }
        // "Send Anna a message and also start a timer": separate tasks think at the same time and take turns with the hands.
        if simultaneous, !voice, target == nil, !changes, after.isEmpty, let parts = Clauses.tasks(text), jobs.count + parts.count <= Self.most {
            for (n, part) in parts.enumerated() {
                let j = launch(part, named: named != nil, after: [], target: nil, scan: n == 0 ? scan : nil, before: n == 0 ? before : Ahead(), released: at, heard: started,
                               notes: ["note: the owner asked for several things at once: \(Prompt.quote(text, 300)). Other requests do the other parts at the same time, so do only this part"],
                               deciding: n == 0 && !others.isEmpty)
                j.mark.split = parts.count; j.whole = text
            }
            return
        }
        var notes: [String] = []
        if let question, let asker {
            // Words that are no yes: that step is off. When the AI must decide whose words they are, the question stays open.
            notes = [target === asker
                ? "note: request #\(asker.id) was waiting for the owner's yes to \(Prompt.quote(question, 200)). They said this instead, so do not do that step unless these words ask for it"
                : "note: request #\(asker.id) waits for the owner's yes to \(Prompt.quote(question, 200)). Words that say it is wrong, or what to do instead, change it: take \(asker.id) first"]
            if target === asker { reply(false) }
        }
        launch(text, named: named != nil, after: after, target: target, scan: scan, before: before, released: at, heard: started, notes: notes, deciding: !others.isEmpty && after.isEmpty)
    }

    /// The owner paused in the middle of a sentence, and the first half already became a request. While that one has done nothing, both halves are one request.
    private func rejoined(_ text: String) -> String? {
        guard question == nil, jobs.count == 1, waiting.isEmpty, let half = jobs.first, half.owner == nil, half.live == nil, half.after.isEmpty,
              half.mark.steps == 0, half.mark.first == nil, !half.mark.said, hands != half.id,
              OpenTalk.goesOn(text, after: half.text, gap: half.released.duration(to: speechAt).ms / 1000) else { return nil }
        half.mark.rejoined = true
        half.task?.cancel(); half.ended = true
        Self.$current.withValue(half) { log() }
        jobs.removeAll { $0 === half }; refresh()
        return (half.direct ? "Dive, " : "") + half.text + " " + text
    }

    /// Starts one request. `target` is a running request these words change.
    @discardableResult
    private func launch(_ text: String, named: Bool, after: [Job], target: Job?, scan: Task<Shot?, Never>?, before: Ahead, released: ContinuousClock.Instant, heard: ContinuousClock.Instant,
                        live: Int? = nil, notes: [String] = [], deciding: Bool = false) -> Job {
        count += 1
        let j = Job(count, text, direct: named, released: released, after: after)
        j.live = live
        if jobs.isEmpty { lastHands = j.id }
        jobs.append(j)
        Self.$current.withValue(j) {
            show(text)
            if let target { begin(); j.trail = [take(target)] } else if deciding { j.deciding = .now + .seconds(5) }
            j.trail += notes
            j.task = Task { [weak self] in
                guard let self else { return }
                defer { j.deciding = nil }
                do {
                    try await self.work(text, early: scan, ahead: target == nil ? before : Ahead(), heard: heard)
                    // The AI answered again, such as after a sign-in in Terminal, so an old AI problem no longer holds.
                    if self.mark.brain != nil { self.aiProblem = nil }
                    if !Task.isCancelled { self.ended(j) }
                }
                catch is CancellationError { if !Task.isCancelled { self.ended(j) } }
                catch { if !Task.isCancelled { if Self.lasting(error) { self.aiProblem = error.localizedDescription }; j.failed = true; self.mark.failed = true; self.mark.why = Self.reason(error); self.mark.kind = String(describing: type(of: error)); self.mark.code = Analytics.errorCode(error) ?? ""; self.log(); self.ended(j, error.localizedDescription) } }
            }
        }
        if talks { talkAlong(j) }
        return j
    }

    /// The last answer the voice read out. The bar then shows all of it, so the eyes and the ears get the same words.
    private(set) var aloud = ""
    private var talks: Bool { speaker.settings.speaksProgress(handsFree: handsFree) }

    /// Short lines while a slow request runs. They run beside the work, so no step ever waits for them.
    private func talkAlong(_ j: Job) {
        Task { [weak self] in
            var talk = ProgressTalk()
            while true {
                try? await sleepMS(100)
                guard let self, !j.ended, !j.mark.said, !j.mark.ignored, j.task?.isCancelled == false else { return }
                // Never talk over the owner, a question or another request.
                guard self.talks, !self.handsFree || self.mic.echoCancelled,
                      self.jobs.count == 1, self.question == nil, !self.listening, self.quietUntil < .now, !self.speaker.isSpeaking else { continue }
                // Heard means the AI has answered, so the words were a request and not talk in the room.
                guard let line = talk.line(at: j.released.duration(to: .now).ms / 1000, acted: j.mark.first != nil, sure: j.direct || !self.handsFree || j.mark.brain != nil,
                                           own: nil, doing: j.doing, request: j.text, language: self.language.id) else { continue }
                self.speaker.sayProgress(line, language: self.language.id)
                j.told = line
                Self.$current.withValue(j) { self.show(line) }
            }
        }
    }

    private func ended(_ j: Job, _ failure: String? = nil) {
        j.ended = true
        jobs.removeAll { $0 === j }; refresh()
        if j.mark.steps > 0 { lastUse = .now }
        // The next request may depend on the one that failed, such as "send it" after a missed chat.
        if failure != nil { waiting.removeAll { OpenTalk.follows($0) } }
        let last = j.mark.said && failure == nil
        // The work is over, so a line about it must not stay as if it went on.
        let text = failure ?? (j.line == j.told ? j.text : j.line)
        onEnded?(j.id, text, failure != nil)
        finish(text, long: last)
        next()
    }

    /// Starts what was said while three were running. While a question is open, words would count as the answer.
    private func next() { while question == nil, !waiting.isEmpty, jobs.count < Self.most { handle(waiting.removeFirst(), queued: true) } }

    private func refresh() { rows = jobs.count > 1 ? jobs.map { Row(id: $0.id, text: $0.line == $0.text ? $0.text : "\($0.text.prefix(44)): \(Lines.say($0.line))") } : [] }

    // MARK: several at once

    /// A quick AI session no other request is using. Most other AIs answer several at once, so there one is enough.
    private func lease(not busy: Brain?) -> Brain {
        if fast === spare { return fast }
        let used = jobs.filter { $0 !== job }.compactMap(\.brain)
        // Made when a second request starts, so a third one does not wait for a slow first turn.
        if extra == nil, !used.isEmpty { extra = try? ai.brains(folder: Self.folder, apps: apps.names, key: nil).fast; extra?.warm() }
        let free: [Brain] = [fast, spare, extra].compactMap { $0 }.filter { b in !used.contains { $0 === b } }
        return free.first { $0 !== busy } ?? free.first ?? fast
    }

    /// Nothing is clicked or typed while the owner talks, or until it is clear what the new words change.
    private var still: Bool {
        // A part instant mode started goes on while the owner says the rest, until a correction is heard.
        if let acts = said.acts(job.live) { if !acts { return true } } else if listening && question == nil || quietUntil > .now { return true }
        return jobs.contains { $0 !== job && ($0.deciding ?? .now) > .now }
    }

    /// Stops a running request and carries on with it here, the way the owner now wants.
    private func take(_ old: Job) -> String {
        let steps = old.trail.suffix(12).map { Prompt.cut($0, 120) }.joined(separator: "; ")
        old.mark.stopped = true
        if old === asker { reply(false) }
        old.task?.cancel(); old.ended = true
        Self.$current.withValue(old) { log() }
        jobs.removeAll { $0 === old }
        job.earlier = [old.earlier, old.owner ?? old.text].filter { !$0.isEmpty }.joined(separator: ". Then: ")
        if let h = old.home { job.home = h }
        job.start = old.start; job.windows = old.windows; job.claim = old.claim; job.panel = old.panel; job.under = old.under
        if lastHands == old.id { lastHands = job.id }
        for j in jobs where j !== job { j.after = j.after.map { $0 === old ? job : $0 } }
        refresh()
        return "the owner interrupted request #\(old.id) with these words. It is stopped. It was: \(Prompt.quote(job.earlier, 400)). Its steps were: \(steps.isEmpty ? "none" : steps). Carry on from there the way they want now: change or undo only what they reject, keep the rest, and finish it"
    }

    private func takeHands() async throws {
        wanting += 1; defer { wanting -= 1 }
        while still || (hands != nil && hands != job.id) { try await sleepMS(8) }
        try Task.checkCancellation()
        hands = job.id
    }
    /// An app can look like the front one a moment before it gets the keys. Typing then lands in the app before it.
    /// A busy Mac, such as one running a local model, can take over a second to hand over the keys, so it raises again before it gives up.
    /// When the app already has them this is one quick question to macOS, with no wait.
    private func keysGo(to f: Front) async throws {
        var now: pid_t?
        for n in 0..<100 {
            now = await screen.typing()
            let app = now == f.pid ? nil : now.flatMap { NSRunningApplication(processIdentifier: $0) }
            if KeyOwner.ready(owner: now, wanted: f.pid, ownerIsApp: app?.activationPolicy == .regular, alone: jobs.count < 2) { return }
            if n % 25 == 15 { await screen.raise(f) }
            try await sleepMS(20)
        }
        // Never press into another app. Say which app should have had the keys, and which one has them.
        let other = now.flatMap { NSRunningApplication(processIdentifier: $0)?.localizedName }.map { " \($0) has it, so I pressed nothing." } ?? " I pressed nothing."
        throw Miss("\(f.name) did not take the keyboard.\(other)")
    }
    private func dropHands() { if hands == job.id { hands = nil } }

    /// Another request used the mouse after this one.
    private var moved: Bool { jobs.count > 1 && lastHands != job.id }

    private func taken(_ f: Front) -> Bool { jobs.contains { $0 !== job && $0.claim?.same(f) == true } }

    /// Keeps a window for this request, so no other one changes it half way. True when it had to wait for that window.
    private func claim(_ f: Front) async throws -> Bool {
        if let c = job.claim, c.same(f) { job.claim = f; return false }
        // Holding one while waiting for another could lock two requests for ever.
        job.claim = nil; job.wants = f
        defer { job.wants = nil }
        var waited = false
        while jobs.contains(where: { $0 !== job && ($0.claim?.same(f) == true || ($0.id < job.id && $0.wants?.same(f) == true)) }) {
            if !waited { waited = true; job.deciding = nil; show(Lines.say("Waiting for %@", f.name)) }
            try await sleepMS(40)
        }
        try Task.checkCancellation()
        job.claim = f
        if waited { show(request) }
        return waited
    }

    /// The app and window this request works in. It follows the front only while this request was the last one to act.
    private func here() async -> Front? {
        if let p = panel { return p }
        let mine = { (self.hands == nil || self.hands == self.job.id) && self.lastHands == self.job.id }
        if job.home == nil || mine(), var f = Front.current() {
            f.window = await screen.focused(f.pid)
            if job.home == nil || (mine() && Front.current()?.pid == f.pid) { settle(in: f) }
        }
        return job.home
    }
    /// No other app is in front: OsmoDive's own window, or none. Takes the nearest app behind, then Finder, which always
    /// runs, so "open Notes" works from there too.
    private func nearest() -> Front? {
        guard let a = Front.behind() ?? NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first else { return nil }
        settle(in: Front(pid: a.processIdentifier, name: a.localizedName ?? "App", bundle: a.bundleIdentifier ?? ""))
        return job.home
    }
    private func settle(in f: Front) { job.home = f; if let w = f.window { job.windows[f.pid] = w } }

    /// Puts this request's window in front again after another request used the Mac. Call it with the hands taken.
    private func bring(_ f: Front) async throws {
        if panel != nil || (lastHands == job.id && Front.current()?.pid == f.pid) { return }
        guard NSRunningApplication(processIdentifier: f.pid) != nil else { throw Miss("\(f.name) is closed.") }
        if f.window != nil, await !screen.exists(f) {
            var new = f; new.window = await screen.focused(f.pid); job.windows[f.pid] = nil
            if !taken(new) { job.home = new }
            throw Miss("The window I was using in \(f.name) is gone.")
        }
        for n in 0..<60 {
            if n % 15 == 0 { await screen.raise(f) }
            if Front.current()?.pid == f.pid {
                let now = await screen.focused(f.pid)
                if f.window == nil || now == nil || now! == f.window! { lastHands = job.id; return }
            }
            try await sleepMS(20)
        }
        throw Miss("I could not bring \(f.name) back to the front.")
    }

    /// After an action: the app may have opened another window or app.
    private func follow() async {
        guard panel == nil, var f = Front.current() else { return }
        f.window = await screen.focused(f.pid)
        settle(in: f)
        if !taken(f) { job.claim = f }
    }

    /// An AI problem that stays until the owner acts, such as a signed-out login or a used-up plan. The AI Model window shows it.
    private static func lasting(_ error: Error) -> Bool { error is ModelRejected || (error as? BrainError)?.canRetry == false }

    /// The message without names of controls or apps.
    private static func reason(_ error: Error) -> String {
        error.localizedDescription.replacingOccurrences(of: #"“[^”]*”|called .*"#, with: "…", options: .regularExpression)
    }

    // MARK: deciding

    private func work(_ text: String, early: Task<Shot?, Never>?, ahead: Ahead, heard: ContinuousClock.Instant) async throws {
        reclaimed = 0
        var early = ahead.shot ?? early
        lastTiming = [:]; unread = ""; planned = []; clicked = []
        mark = Mark(speech: job.released.duration(to: heard).ms)
        mark.together = jobs.count
        mark.steps = ahead.did.count; mark.guesses = ahead.guesses
        if ahead.guesses == 0 { mark.miss = ahead.miss.isEmpty ? "no partial" : ahead.miss }
        mark.ahead = ahead.at.map { job.released.duration(to: $0).ms }
        job.brain = ahead.guess.flatMap { $0.key == text.searchKey ? $0.brain : nil } ?? lease(not: ahead.guess?.brain)
        if !job.after.isEmpty {
            show(Lines.say("After that: %@", text))
            while !job.after.allSatisfy(\.ended) { try await sleepMS(40) }
            if job.after.contains(where: \.failed) { throw DiveError("Not done: the request before it failed.", code: "request_before_failed") }
            early = nil; show(text)
            // "Then click the first link" is about the window of the request before it.
            if let h = job.after.last?.home { settle(in: h) }
        }
        if !ahead.did.isEmpty { _ = await ahead.shot?.value; opened = ahead.box.app }
        // Remember the window now. Another request can bring its own to the front a moment later.
        let first = await here()
        if job.start == nil { job.start = first?.bundle }
        switch job.earlier.isEmpty ? router.match(text, now: ProcessInfo.processInfo.systemUptime) ?? Sites.inApp(text, bundle: first?.bundle ?? "").map({ .steps([$0]) }) : nil {
        case .stop: show("Stopped"); return
        case .steps(let steps):
            if case .open(let name)? = steps.first, apps.find(name) == nil { break }
            if case .open(let name)? = steps.first, steps.count == 1, ahead.names == [name.searchKey] {
                mark.lane = "live"
                _ = await ahead.shot?.value
                return log()
            }
            if case .web(let site, "")? = steps.first, let app = apps.find(site), app.exact {
                mark.lane = "instant"
                _ = try await perform(.open(site), in: nil)
                return log()
            }
            mark.lane = "instant"
            for s in steps { _ = try await perform(s, in: nil) }
            return log()
        case .clickPointer where OpenTalk.points(text) && (spot()?.near ?? 0) > 0: break
        case .clickPointer where moved: throw DiveError("The other requests moved the pointer. Point and say it again when they are done.", code: "pointer_moved")
        case .clickPointer(let count, let right):
            mark.lane = "instant"
            try await takeHands(); defer { dropHands() }
            lastHands = job.id
            guard let front = current() else { throw DiveError("No app in front.", code: "no_front_app") }
            if let hit = await screen.scan(front)?.items.last(where: { $0.target.rect.contains(Input.pointer) }) {
                try await gate(.click(1), hit.target, nil, front.bundle)
            }
            try Task.checkCancellation()
            try Input.click(Input.pointer, count: count, right: right)
            mark.acted(since: job.released)
            await follow()
            return log()
        case .clickLabel(let label):
            let shot = try await look(early)
            if shot.complete, let i = Router.find(label, in: shot.targets) {
                mark.lane = "instant"
                _ = try await perform(.click(i + 1), in: shot)
                return log()
            }
            return try await plan(text, shot)
        case nil: break
        }
        if job.after.isEmpty, let g = ahead.guess, g.key == text.searchKey, await here()?.pid == g.shot.pid { return try await plan(text, g.shot, did: ahead.did, guess: g) }
        let changed = job.trail
        let (shot, note, past) = await pointed(try await look(early), OpenTalk.points(text) ? ahead.spot ?? spot() : nil)
        mark.pointed = past != nil
        try await plan(text, shot, did: changed + ahead.did + (past.map { [$0] } ?? []), pointing: note)
    }

    private static func center() -> Front? {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.notificationcenterui").first.map { Front(pid: $0.processIdentifier, name: "Notification Center", bundle: "com.apple.notificationcenterui") }
    }

    /// Scrolls to the end, or slowly until the owner stops it or the page ends.
    private func glide(_ down: Bool, _ toEnd: Bool, _ front: Front, _ window: CGRect) async throws -> String {
        try same(front)
        try Input.aim(window)
        mark.acted(since: job.released)
        var before = await screen.layout(front), still = 0
        if toEnd {
            for _ in 0..<60 {
                try same(front)
                try await Input.scroll(down ? 60 : -60, in: window)
                try await sleepMS(220)
                let now = await screen.layout(front)
                still = now == before ? still + 1 : 0
                before = now
                if still >= 3 { return "scrolled to the \(down ? "end" : "top")" }
            }
            return "scrolled a long way, and the page still goes on"
        }
        pace = 90
        defer { pace = nil }
        show("Scrolling. Say faster, slower or stop.")
        let end = ContinuousClock.now + .seconds(900)
        var due = 0.0, checked = ContinuousClock.now, last = ContinuousClock.now
        while .now < end {
            try await sleepMS(16)
            if wanting > 0 {
                // Slow scrolling can take many minutes. The others must not wait for that.
                dropHands(); try await sleepMS(30); try await takeHands()
                if lastHands != job.id { try await bring(job.home ?? front); try Input.aim(window) }
                last = .now
            }
            try Task.checkCancellation(); try same(front)
            due += (pace ?? 90) * last.duration(to: .now).ms / 1000; last = .now
            let whole = Int(due)
            if whole > 0 { try Input.nudge(down ? whole : -whole); due -= Double(whole) }
            if checked.duration(to: .now) > .seconds(1.5) {
                checked = .now
                let now = await screen.layout(front)
                still = now == before ? still + 1 : 0
                before = now
                if still >= 3 { show("That is the end."); return "scrolled to the end" }
            }
        }
        return "scrolled for 15 minutes"
    }

    /// Brings the opened app back, unless the owner touched the Mac since.
    private func reclaim() async throws {
        guard let o = opened, o.touches == touches, o.at.duration(to: .now) < .seconds(8), let now = current(), now.bundle != o.bundle, lastHands == job.id, hands == nil else { return }
        try await takeHands(); defer { dropHands() }
        reclaimed += 1
        try await apps.open(o.url)
    }

    /// The window list, when the words are about where things are.
    private func places(_ words: String) -> [Place]? {
        guard Place.asked(words) else { return nil }
        return Look.windows()
    }

    private func look(_ early: Task<Shot?, Never>? = nil) async throws -> Shot {
        // Without Accessibility every list is empty, and the AI plans blind: it searches or gives up instead of clicking.
        guard AXIsProcessTrusted() else { throw DiveError("I cannot read the screen. Turn on OsmoDive in System Settings, Privacy & Security, Accessibility", code: "no_accessibility") }
        // Dive's own window may still be closing.
        for _ in 0..<25 where await here() == nil { try await sleepMS(20) }
        if panel == nil, request.lowercased().contains("notification"), let nc = Self.center(), await screen.parts(nc.pid) > 0 { panel = nc; under = Front.current()?.pid }
        if let p = panel {
            if await screen.parts(p.pid) > 0, let shot = await screen.scan(p) { mark.scan = shot.ms; return shot }
            panel = nil
        }
        try await reclaim()
        guard let front = await here() ?? nearest() else { throw DiveError("No app in front.", code: "no_front_app") }
        if let shot = await early?.value, shot.pid == front.pid, shot.hasPage || awake.contains(front.pid) { mark.scan = shot.ms; return shot }
        var found = await screen.scan(front)
        // A window that is still loading lists only its menu bar. Planning from that ends the request too early.
        if !awake.contains(front.pid), found?.hasPage != true || Screen.isBrowser(front.bundle) {
            await screen.prepare(front.pid, front.bundle)
            let fresh = NSRunningApplication(processIdentifier: front.pid)?.launchDate.map { -$0.timeIntervalSinceNow < 15 } ?? false
            for n in 0..<(fresh ? 40 : 15) where found?.hasPage != true {
                // This switch is for browser-based apps. On Apple's own apps it made Stage Manager bring the previous app back.
                if n == 5, !front.bundle.hasPrefix("com.apple.") { await screen.prepare(front.pid, front.bundle, force: true) }
                try await sleepMS(200); found = await screen.scan(front)
            }
            awake.insert(front.pid)
            try await reclaim()
        }
        let shot = found ?? Shot(pid: front.pid, app: front.name, bundle: front.bundle, window: .infinite, items: [], complete: false, ms: 0)
        mark.scan = shot.ms
        return shot
    }

    /// After an action, wait until two reads agree. `early` gets the first read that shows a change, see `Settle`.
    private func settled(after before: Shot, early: ((Shot) -> Void)? = nil) async throws -> Shot {
        let began = ContinuousClock.now
        defer { mark.settle += began.duration(to: .now).ms; mark.settles += 1 }
        return try await Settle.wait(readMS: before.ms, look: { try await look() }, same: Self.same, changed: { !$0.items.isEmpty && $0.hasPage && !Self.same(before, $0) },
                                     sleep: { try await sleepMS($0) }, now: { began.duration(to: .now).ms }, early: early)
    }
    private nonisolated static func same(_ a: Shot, _ b: Shot) -> Bool { a.pid == b.pid && a.targets == b.targets && !b.items.isEmpty }

    /// A control named ahead of a screen change, on the screen as it is now. It must show in two reads in a row at the same place,
    /// so a window that is still opening is not clicked half way. A screen that stopped changing without it ends the search.
    /// `expect` says which other app the last step meant to bring to the front. Any other app in front means a new look.
    /// With two or more matches it never guesses: it returns `several` as soon as the new screen is still, with that screen, so the AI picks at once.
    private func byName(_ name: String, typing: Bool, in shot: Shot, moved: Bool, expect: (String) -> Bool) async throws -> (hit: (Shot, Int)?, several: Shot?) {
        if !moved { return (Step.find(name, in: shot.targets, typing: typing, rows: rows(shot)).map { (shot, $0) }, Step.several(name, in: shot.targets, typing: typing, rows: rows(shot)) ? shot : nil) }
        // The old screen had a control of that name too, so until the screen changes, a match may be the old one.
        let old = Step.find(name, in: shot.targets, typing: typing, rows: rows(shot)) != nil
        let began = ContinuousClock.now
        var last: Target?, before = shot.targets, first = true
        while began.duration(to: .now) < .milliseconds(900) {
            try await sleepMS(first ? 100 : 60); first = false
            let now = try await look()
            if !Step.sameApp(was: shot.pid, now: now.pid, expected: expect(now.bundle)) { return (nil, nil) }
            if let i = Step.find(name, in: now.targets, typing: typing, rows: rows(now)) {
                let t = now.targets[i], changed = now.pid != shot.pid || now.targets != shot.targets
                // A keypad never changes. Its keys count after 250 ms, but never typing, and never a click that sends, pays or deletes.
                let fresh = Step.fresh(old: old, changed: changed, typing: typing, waited: began.duration(to: .now) >= .milliseconds(250),
                                       harmless: Safety.check(.click(i + 1), target: t, focus: nil, bundle: now.bundle) == .allow)
                if last == t, fresh { return ((now, i), nil) }
                last = t
            } else {
                let several = Step.several(name, in: now.targets, typing: typing, rows: rows(now))
                if Step.stopLooking(several: several, still: before == now.targets, changed: now.pid != shot.pid || now.targets != shot.targets,
                                    waited: began.duration(to: .now) > .milliseconds(450)) { return (nil, several ? now : nil) }
                last = nil
            }
            before = now.targets
        }
        return (nil, nil)
    }

    /// Whether a click on a row did anything the owner can see. Ends at the first sign of it, and gives up after 700 ms.
    private func reacted(_ row: Target, in before: Shot) async throws -> Bool {
        let began = ContinuousClock.now
        while true {
            let now = try await look()
            if now.pid != before.pid || Step.reacted(row, before: before.targets, now: now.targets) { return true }
            if began.duration(to: .now) > .milliseconds(700) { return false }
            try await sleepMS(60)
        }
    }

    /// Which row each control sits in. Empty when the owner asked to select something: then the row itself is meant, never the link in it.
    private func rows(_ shot: Shot) -> [Int?] { Step.selects(request) ? [] : shot.rows }

    /// The search words this request already sent to the app in front.
    private func searched(in bundle: String) -> [String] { job.searched.filter { $0.app(bundle) }.map(\.words) }

    /// The app a step that opens something is meant to bring to the front.
    private func expected(_ step: Step) -> (String) -> Bool {
        switch step {
        case .open: let b = opened?.bundle; return { $0 == b }
        case .web(let site, let query):
            guard let url = Sites.url(site, query) else { return { _ in false } }
            let own = apps.opener(url, in: nil).flatMap { Bundle(url: $0)?.bundleIdentifier }
            let web = url.scheme == "https"
            return { $0 == own || (web && (Screen.isBrowser($0) || $0 == "com.apple.Safari")) }
        default: return { _ in false }
        }
    }

    private func plan(_ request: String, _ first: Shot, did: [String] = [], guess: Guess? = nil, pointing: String = "") async throws {
        mark.lane = ai.kind.rawValue
        let named = job.direct
        var history = did { didSet { trail = history } }
        trail = did
        var shot = first, text: [String] = [], glanced = false, brain = guess?.brain ?? job.brain ?? fast, ready = guess, pointing = pointing, lastMiss: String?, finished = false
        var written: [String] = [], before: [String] = [], listed: [Target] = [], repeats = 0, slips = 0
        var wordsOnly = false
        var windows = guess == nil ? places(job.earlier + " " + request) : nil
        job.places = guess?.places ?? []; job.picture = nil; job.looks = 0
        job.doing = .looking(first.app)
        text = if let guess { guess.text } else { await glance(request, first.bundle) { await words(first) } }
        glanced = !text.isEmpty; mark.glanced = glanced
        // The next turn, started while the screen was still settling. It runs only if its words match the turn the settled screen gives.
        var next: (turn: String, shot: Shot, brain: Brain, lines: AsyncThrowingStream<String, Error>, sent: ContinuousClock.Instant)?
        var budget = NextTurn(allowed: ai.earlyTurns)
        func ask(for shot: Shot, picture: Glimpse?) -> String {
            Prompt.turn(app: shot.app, targets: shot.targets, request: request, history: Prompt.recent(history), openMic: handsFree && !named, text: text, pointing: pointing, talk: recent, others: job.owner != nil ? [] : jobs.filter { o in o !== job && !job.after.contains { $0 === o } }.map { "#\($0.id) \(Prompt.quote($0.text, 160)) (now: \(Prompt.quote($0.line, 80)))" },
                        windows: windows, screens: windows == nil ? [] : Look.screens(), pictures: pictures && job.looks < Glimpse.most, picture: picture)
        }
        let began = ContinuousClock.now, awakeFor = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleDisplaySleepDisabled], reason: "Working on a request")
        defer {
            ProcessInfo.processInfo.endActivity(awakeFor)
            if job.looks > 0 { [fast, spare, strong, extra].forEach { $0?.forget() } }
        }
        rounds: for _ in 0..<60 {
            // The same plan on the same screen again means it is stuck.
            if !written.isEmpty { repeats = written == before && shot.targets == listed ? repeats + 1 : 0; before = written; listed = shot.targets; written = [] }
            if repeats >= 2 {
                guard brain !== strong else { throw DiveError(lastMiss ?? "I was not getting any further, so I stopped.", code: lastMiss == nil ? "stuck" : "stuck_after_miss") }
                brain = strong; mark.lane = ai.kind.rawValue + "-strong"; repeats = 0
                history.append("stuck: the same steps changed nothing, so find another way"); tell("Trying another way")
            }
            if began.duration(to: .now) > .seconds(1200) { throw DiveError("That took over 20 minutes, so I stopped.", code: "too_long") }
            let picture = pictures ? job.picture : nil
            let turn = ask(for: shot, picture: picture)
            pointing = ""
            if let windows { job.places = windows }
            let sent = ContinuousClock.now
            var begun: AsyncThrowingStream<String, Error>?
            budget.round()
            if let early = next {
                if early.turn == turn, early.brain === brain, picture == nil, Self.same(early.shot, shot) {
                    begun = early.lines; budget.took(); mark.lead += early.sent.duration(to: sent).ms
                } else {
                    budget.drop()
                    // That session may still be writing the dropped answer, so a free one takes this turn.
                    if early.brain === brain { brain = lease(not: brain); job.brain = brain }
                }
                next = nil; mark.nextUsed = budget.used; mark.nextDropped = budget.dropped
            }
            let lines = Step.pieces(ready?.lines ?? begun ?? brain.lines(for: turn, picture: pictures ? picture : nil))
            if ready != nil { mark.guessed = true; ready = nil }
            mark.rounds += 1
            var reading = false, seeing: Bool?, listing = false, again = false, ended = false, started = false
            // What the AI says it does next. It counts only when this turn really does something.
            var plans: String?
            // What the AI saw this turn, and whether a step may have changed the screen since the last scan.
            let given = shot.targets
            var moved = false, rescanned = false, expect: (String) -> Bool = { _ in false }
            // The last click of this turn, when it went to a row with nothing in it that opens it.
            var selected: Target?
            do { for try await line in lines {
                try Task.checkCancellation()
                // The stream must still drain after the plan ends, whatever else it says.
                if again || ended || line.trimmed.isEmpty || line.trimmed.hasPrefix("```") { continue }
                if testing { planned.append(line) }
                // What it says about its work differs each time, so it must not hide a plan that repeats itself.
                if case .now? = Step.parse(line) {} else { written.append(line) }
                if mark.brain == nil { mark.brain = sent.duration(to: .now).ms }
                // Words before the first step are never run. After it, an unreadable line stops everything.
                if Step.parse(line) == nil { unread = testing ? String(line.prefix(60)) : ""; if !started { continue } }
                // The answer is here, so what it did while the AI was thinking is over.
                if !started { job.next = nil }
                started = true
                if case .take? = Step.parse(line) {} else { job.deciding = nil }
                guard var step = Step.parse(line) else {
                    slips += 1
                    if slips > 3 { throw DiveError("I got a plan I could not read, so I stopped.", code: "unreadable_plan") }
                    history.append("stopped: a line was not a step"); again = true
                    continue
                }
                // A control the plan expects after the screen changes is found by its name. If it is not there, the AI looks again.
                if let name = Step.later(line) {
                    let typing: Bool = if case .type = step { true } else { false }
                    let search = try await byName(name, typing: typing, in: shot, moved: moved, expect: expect)
                    if let now = search.several {
                        // This screen is new and still, so the next turn needs no second wait.
                        shot = now; moved = false; again = true
                        history.append("more than one control is named \(Prompt.quote(name, 40)), so click the right one by its number")
                        continue
                    }
                    guard let (now, i) = search.hit else {
                        history.append("failed: nothing named \(Prompt.quote(name, 40)) is on screen now, so look again"); again = true
                        continue
                    }
                    shot = now; rescanned = true; moved = false; expect = { _ in false }
                    step = if case .type(_, let text) = step { .type(i + 1, text) } else { .click(i + 1) }
                } else if rescanned {
                    // Numbers from this turn's list hold only where the new screen still has the same control.
                    let n: Int? = switch step { case .click(let n): n; case .type(let n?, _): n; default: nil }
                    if let n, !(given.indices.contains(n - 1) && shot.targets.indices.contains(n - 1) && given[n - 1].role == shot.targets[n - 1].role && given[n - 1].label == shot.targets[n - 1].label) {
                        again = true
                        continue
                    }
                }
                // Planned without seeing the filled message: send only when the owner asked to send.
                // A voice request counts only the owner's own words.
                let askedToSend = job.owner.map(Safety.askedToSend) ?? (Safety.askedToSend(request) || Safety.askedToSend(job.earlier))
                if rescanned, !askedToSend {
                    let sends: Bool = switch step {
                    case .click(let n): shot.targets.indices.contains(n - 1) && Safety.sends(shot.targets[n - 1])
                    case .key(["return"]): await screen.focus(shot.pid).map(Safety.body) ?? false
                    default: false
                    }
                    if sends { history.append("stopped before sending: the owner did not ask to send, so it stays a draft"); ended = true; continue }
                }
                if case .click(let n) = step, shot.targets.indices.contains(n - 1), !Step.names(line, shot.targets[n - 1], among: shot.targets) {
                    mark.mismatched += 1
                    history.append("stopped: control \(n) did not have the name you gave")
                    again = true
                    continue
                }
                // The words are already searched, and the results may still be loading: look first. A second try replaces the words, see act().
                if case .type(let n, let words) = step, !job.retyped, !job.searched.isEmpty {
                    let field: Target? = if let n { shot.targets.indices.contains(n - 1) ? shot.targets[n - 1] : nil } else { await screen.focus(shot.pid) }
                    if Step.retypes(step, into: field, searched: searched(in: shot.bundle)) {
                        job.retyped = true
                        history.append("skipped typing \(Prompt.quote(words, 40)): it is already searched and in the search field. The results may still be loading, so click the result by its name")
                        again = true
                        continue
                    }
                }
                if let doing = Doing.step(step, label: { if case .click(let n) = step, shot.targets.indices.contains(n - 1) { shot.targets[n - 1].label } else { nil } }(), app: shot.app) { job.doing = doing }
                switch step {
                case .done:
                    // Links and buttons open things. A row may only be selected by the click, so "open" is not done until the screen shows it.
                    if let row = selected, Step.opens(request), try await !reacted(row, in: shot) {
                        if job.doubted { throw DiveError("I clicked “\(row.label.prefix(40))”, but nothing opened.", code: "nothing_opened") }
                        job.doubted = true; again = true
                        history.append("the click on row \(Prompt.quote(row.label, 40)) changed nothing: it may only be selected. If it is open already, write done. Else open it another way, such as a link of that name or key return")
                    } else { ended = true }
                case .look: again = true
                case .take where job.owner != nil:
                    // Only the owner can change their other requests, never a voice model.
                    history.append("failed: a voice request cannot take over another request")
                    job.deciding = nil; again = true
                case .take(let n):
                    // Only before this request has done anything itself.
                    if mark.steps == 0, let old = jobs.first(where: { $0.id == n && $0 !== job }) { history.append(take(old)); if testing { seenKeys.append("#\(job.id) took #\(n)") } } else { history.append("failed: request #\(n) is not running any more, so use back \(n) if it is about that") }
                    job.deciding = nil; again = true
                case .read: again = true; reading = true; mark.read = true
                case .windows: again = true; listing = true
                case .see(let whole): again = true; seeing = whole
                case .hard:
                    if brain === strong { throw DiveError("That one is too hard for now.", code: "too_hard") }
                    brain = strong; mark.lane = ai.kind.rawValue + "-strong"; again = true; tell("Thinking harder")
                case .now(let words):
                    plans = words
                case .note(let words): history.append("note: \(Prompt.quote(words, 600))")
                case .say(let words):
                    show(words); mark.said = true
                    if speaker.settings.when.speaks(handsFree: handsFree) { aloud = words; speaker.say(words, language: language.id) }
                default:
                    // Opening something does not use the control list, so a change of app must not skip it.
                    let free: Bool = switch step { case .open, .web, .notifications, .back, .window: true; default: false }
                    do {
                        moved = true
                        selected = if case .click(let n) = step, shot.targets.indices.contains(n - 1), shot.targets[n - 1].role == "row",
                                      Step.opener(n - 1, in: shot.targets, rows: rows(shot)) == nil { shot.targets[n - 1] } else { nil }
                        if let did = try await perform(step, in: free ? nil : shot) { history.append(did) } else { again = true }
                        if free { expect = expected(step) }
                        if testing, again { seenKeys.append("#\(job.id) round \(mark.rounds): moved before \(line.prefix(30))") }
                        if mark.rounds > 3 { tell(Lines.say("Step %@: %@", "\(mark.steps)", String(request.prefix(60)))) }
                    } catch let miss as Miss {
                        // One blocked step is not the end: tell the AI and let it find another way.
                        history.append("failed, try another way: \(miss.text)"); lastMiss = miss.text; job.doing = .retrying
                        if testing { seenKeys.append("#\(job.id) round \(mark.rounds): \(miss.text) before \(line.prefix(30))") }
                        again = true
                    }
                }
            }
            } catch let e as BrainError {
                // Signed out, out of credit or a refused key fails the same way again, so say it now. A picture may be the cause, so that still gets one try without it.
                if !e.canRetry, job.picture == nil { throw e }
                // Every step so far is in the history, so a new turn can go on from here.
                slips += 1
                if slips > 2 { throw e }
                // Some models cannot take pictures. Go on without one.
                if job.picture != nil { job.looks = Glimpse.most; history.append("failed: \(e.localizedDescription) Go on without pictures") }
                again = true; started = true
            }
            // A stopped run ends the stream early. That is not a bad plan.
            try Task.checkCancellation()
            // A reply of words with no step gets one more turn. A fast model sometimes answers in a sentence.
            if !started, !written.isEmpty, !wordsOnly {
                wordsOnly = true
                history.append("stopped: the reply had words but no step. Write only step lines; give an answer as say \"...\" then done")
                continue rounds
            }
            if !started { throw DiveError("I got a plan I could not read, so I stopped.", code: "unreadable_plan") }
            if !again, !ended {
                slips += 1
                if slips > 3 { throw DiveError("The plan broke off part way, so I stopped. Check the screen.", code: "plan_broke_off") }
                again = true
            }
            if !again { finished = true; break rounds }
            // Looking again at an unchanged screen is no work to tell about.
            if moved || reading || seeing != nil || listing { job.next = plans.map { ($0, .now) } }
            // That text was of the screen before these steps.
            if glanced, moved || reading { text = []; glanced = false }
            // Nothing was done since the last scan, so one read is enough.
            if moved {
                // Plain rounds only. Anything that adds to the next turn after this wait would make an early one wrong.
                let plain = !reading && seeing == nil && !listing && windows == nil && panel == nil && slips == 0 && brain !== strong && budget.ready
                let free = plain && (fast === spare || lease(not: brain) !== brain)
                shot = try await settled(after: shot, early: free ? { read in
                    let turn = ask(for: read, picture: nil)
                    next = (turn, read, brain, brain.lines(for: turn), .now)
                } : nil)
            } else { shot = try await look() }
            if moved, !reading, seeing == nil, !listing, job.doing != .retrying { job.doing = .checking(shot.app) }
            if reading {
                // Password apps stay out, the same as with pictures. The AI hears why, so it can tell the owner.
                if Look.secret(shot.bundle) || panel.map({ Look.secret($0.bundle) }) == true {
                    lastMiss = "\(shot.app) holds passwords, so OsmoDive does not read it out."; history.append("failed: " + lastMiss!)
                } else { for line in await words(shot) where !text.contains(line) { text.append(line) } }
            }
            job.picture = nil
            if let whole = seeing {
                do {
                    guard pictures else { throw Miss("pictures are switched off. The owner can switch on Look at pictures in the OsmoDive window") }
                    guard job.looks < Glimpse.most else { throw Miss("no more pictures for this request") }
                    job.looks += 1; tell("Looking at the screen")
                    job.seen = Look.windows()
                    let picture = try await Look.take(shot.pid, shot.window, whole: whole && !testing)
                    job.picture = picture; mark.pictures += 1; mark.pixels += picture.width * picture.height
                } catch let miss as Miss { history.append("failed: \(miss.text)"); lastMiss = miss.text }
            }
            windows = listing || seeing == true || windows != nil ? Look.windows() : nil
            if testing { seenText = text + shot.targets.map(\.label) }
        }
        if !finished { throw DiveError(lastMiss ?? "I ran out of tries, so I stopped.", code: lastMiss == nil ? "out_of_tries" : "out_of_tries_after_miss") }
        // Silence looked like a fault. Say that the words were heard and left alone.
        if mark.steps == 0, !mark.said {
            mark.ignored = true
            show(Lines.say("Heard, not done: “%@”", String(request.prefix(60))) + (handsFree ? ". " + Lines.say("Say “OsmoDive” first to make sure.") : ""))
        }
        log()
    }

    /// The text of the window that was scanned, not of whatever is in front now.
    private func words(_ shot: Shot) async -> [String] {
        if let p = panel { return await screen.words(p) }
        if let h = job.home, h.pid == shot.pid { return await screen.words(h) }
        return await screen.words(shot.pid)
    }

    // MARK: acting

    private func gate(_ step: Step, _ target: Target?, _ focus: Target?, _ bundle: String, detail: String? = nil) async throws {
        // A click on Paste types whatever is on the clipboard, the same as the paste keys.
        if job.owner != nil, let target, VoiceGate.pastes(target) {
            throw DiveError("I did not click “\(target.label.prefix(40))” for a voice request. Say the text itself.", code: "voice_click_refused")
        }
        let raw = Safety.check(step, target: target, focus: focus, bundle: bundle)
        var verdict = Safety.detailed(raw, detail)
        let app = job.home?.name ?? "this app"
        // For a voice request the owner sees what it typed, such as the recipient and the message, before it sends.
        if job.owner != nil, case .confirm(let ask) = verdict, !job.typed.isEmpty {
            // Every address and number it typed, in full, so none hides in a long message.
            let found = job.typed.flatMap(VoiceGate.addresses(in:))
            var more = " It typed: " + job.typed.suffix(3).map { Prompt.quote($0, 80) }.joined(separator: ", ")
            if !found.isEmpty { more += ". Addresses and numbers (\(found.count)): " + found.joined(separator: ", ") }
            verdict = .confirm(ask + more)
        }
        if said.waits(job.live, step, raw) { try await waitTalk() }
        if !asking, case .confirm = verdict, Safety.runsCode(bundle), !Safety.meantCode(app: app, bundle: bundle, start: job.start, request: saidAll) {
            throw DiveError("I did not type or click in \(app), because you did not name it. Say its name if you want that.", code: "unnamed_app_refused")
        }
        let keep = Safety.keepsQuestion(step, target: target, focus: focus, bundle: bundle, words: job.owner.map { [$0] } ?? [request, job.earlier])
        try await settle(verdict, keep: keep)
    }

    private func settle(_ verdict: Verdict, keep: Bool = false) async throws {
        // Also in the mode that never asks: the owner may still say "no".
        if verdict != .allow { try await waitTalk() }
        // Voice requests always ask (`asking`); an unasked send keeps its question in Never ask (`keep`).
        switch verdict.inMode(asks: asking || keep) {
        case .allow: return
        case .deny(let why): throw DiveError(why, code: "safety_denied")
        case .confirm(let ask):
            mark.asked = true
            let before = job.line
            show("Waiting for your yes")
            question = ask; asker = job; hide?.cancel(); visible = true
            // A connected voice model reads its own questions.
            questionAt = .now
            if job.owner == nil, speaker.settings.when.speaks(handsFree: handsFree) { speaker.say(ask, language: language.id) }
            status = jobs.count > 1 ? "\(request.prefix(40)): \(ask)" : ask
            let timer = Task { [weak self] in try? await sleepMS(30_000); if !Task.isCancelled { self?.reply(false) } }
            let yes = await withCheckedContinuation { answer = $0 }
            timer.cancel()
            try Task.checkCancellation()
            show(before)
            defer { next() }
            guard yes else { throw DiveError("Not done. You did not confirm.", code: "not_confirmed") }
        }
    }

    /// Returns a short record of the step, or nil when the screen moved and it needs a new plan.
    private func perform(_ step: Step, in shot: Shot?) async throws -> String? {
        try Task.checkCancellation()
        var opens = false, page: (url: URL, app: URL, fresh: Bool, window: Front?)?
        switch step {
        case .look, .read, .see, .windows, .note, .now, .hard, .say, .done, .take: return nil
        case .open, .notifications, .back, .window: opens = true
        case .web(let site, let query): opens = true; page = try await door(site, query)
        case .click, .point, .type, .key, .scroll, .glide: break
        }
        // Anything else can move what the picture shows.
        if case .point = step {} else { job.picture = nil }
        guard let home = await here() ?? nearest() else { throw DiveError("No app in front.", code: "no_front_app") }
        // "Scroll down" is about what the owner sees now, also when another request is using that window.
        let glance: Bool = if case .scroll = step { shot == nil } else { false }
        if !opens, !glance, panel == nil, try await claim(home), shot != nil { return nil }
        // The list came from another window of this app.
        if !opens, jobs.count > 1, let a = shot?.win, let b = home.window, !(a == b) { return nil }
        try await takeHands()
        defer { dropHands() }
        if !opens {
            if lastHands != job.id { try await bring(home) }
            else if panel == nil, Front.current()?.pid != home.pid, shot != nil { return nil }
            let types = switch step { case .key, .type: true; default: false }
            if types || jobs.count > 1, panel == nil { try await keysGo(to: home) }
        } else if let w = page?.window { try await bring(w) }
        lastHands = job.id
        let old = page?.fresh == true ? await screen.focused(Front.current()?.pid ?? 0) : nil
        let did = try await act(step, in: shot, page)
        // Until its new window is there, the one in front still belongs to another request.
        if did != nil, page?.fresh == true, let app = Front.current() {
            for _ in 0..<100 { if let now = await screen.focused(app.pid), old == nil || !(now == old!), !taken(Front(pid: app.pid, name: "", bundle: "", window: now)) { break }; try await sleepMS(20) }
        }
        if did != nil, !glance {
            // A click can open a window a moment later. With others waiting, this is the last chance to see it as ours.
            if jobs.count > 1, !opens { try await sleepMS(60) }
            await follow()
        }
        // The page needs a moment. Others can use it.
        if page != nil { dropHands(); try await sleepMS(900); if lastHands == job.id, hands == nil { await follow() } }
        return did
    }

    /// Which app opens an address, and whether it needs a window of its own because another request is using that app.
    private func door(_ site: String, _ query: String) async throws -> (url: URL, app: URL, fresh: Bool, window: Front?)? {
        guard let url = Sites.url(site, query) else { return nil }
        let front = await here(), bundle = front?.bundle ?? ""
        guard let app = apps.opener(url, in: url.scheme == "https" && (Screen.isBrowser(bundle) || bundle == "com.apple.Safari") ? bundle : nil) else { throw DiveError("No app found for that address.", code: "no_opener") }
        let id = Bundle(url: app)?.bundleIdentifier ?? ""
        guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: id).first?.processIdentifier else { return (url, app, false, nil) }
        var mine = front?.pid == pid ? front : Front(pid: pid, name: app.deletingPathExtension().lastPathComponent, bundle: id, window: job.windows[pid])
        if mine?.window == nil { mine?.window = await screen.focused(pid) }
        guard let mine else { return (url, app, false, nil) }
        let busy = jobs.contains { $0 !== job && $0.claim?.pid == pid }
        if busy, url.scheme == "https", Screen.isBrowser(id), !id.hasPrefix("company.thebrowser") {
            // Another request works in this browser. Use the window this one already has, or a new one.
            guard job.claim?.same(mine) == true else { return (url, app, true, nil) }
            return (url, app, false, mine)
        }
        _ = try await claim(busy ? Front(pid: pid, name: mine.name, bundle: id) : mine)
        return (url, app, false, nil)
    }

    private func act(_ step: Step, in shot: Shot?, _ page: (url: URL, app: URL, fresh: Bool, window: Front?)?) async throws -> String? {
        guard let front = current() ?? job.home else { throw DiveError("No app in front.", code: "no_front_app") }
        // Every rule below looks at the control that gets the click, so the row is swapped for its opener first.
        var step = step
        if case .click(let n) = step, let shot, let i = Step.opener(n - 1, in: shot.targets, rows: rows(shot)) { step = .click(i + 1) }
        if !fence.isEmpty {
            switch step {
            case .back: break
            case .window(let n) where job.places.indices.contains(n - 1) && fence.contains(NSRunningApplication(processIdentifier: job.places[n - 1].pid)?.bundleIdentifier ?? ""): break
            case .open(let name) where apps.find(name).flatMap { Bundle(url: $0.url)?.bundleIdentifier }.map(fence.contains) == true: break
            case .click(let n) where shot?.targets.indices.contains(n - 1) == true && !shot!.targets[n - 1].isField && shot!.targets[n - 1].label.range(of: playing ? "(?i)lost|erase|remove|notify|delete|share|save|follow" : "(?i)\\bplay\\b|lost|erase|remove|notify|direction|delete|share", options: .regularExpression) != nil:
                throw DiveError("Test stopped: that button changes something.", code: "test_button")
            default: guard fence.contains(front.bundle) else { throw DiveError("Test stopped: another app is in front.", code: "test_other_app") }
            }
        }
        // Keys always go to the real front app, so they are never checked as if Notification Center would get them.
        if panel != nil {
            switch step {
            case .key(["escape"]): panel = nil; try Input.key(["escape"]); mark.acted(since: job.released); return "closed Notification Center"
            case .key, .type: throw Miss("Close Notification Center first with key escape.")
            default: break
            }
        }
        if let shot, shot.pid != front.pid { return nil }
        func item(_ n: Int) throws -> Item {
            guard let shot, shot.items.indices.contains(n - 1) else { throw Miss("That control is not on the list.") }
            return shot.items[n - 1]
        }
        switch step {
        case .click(let n):
            let it = try item(n)
            guard try await click(it, step, front) else { return nil }
            if testing { clicked.append("\(n) \(it.target.role) \(it.target.label.prefix(60))") }
            return "clicked \(it.target.role) \(Prompt.quote(it.target.label, 50))"
        case .point(let x, let y, let name):
            guard let picture = job.picture, let place = picture.place(x, y) else { throw Miss("That place needs a new picture. Use see first.") }
            job.picture = nil
            // The same window must still show at that place, where it was when the picture was taken.
            let seen = Place.top(place, job.seen)
            guard seen == Place.top(place, Look.windows()) else { throw Miss("The windows changed since the picture. Use see again.") }
            guard await screen.owner(place) == front.pid else { throw Miss("Another app covers that place. Bring its window to the front first.") }
            let under = await screen.under(place, pid: front.pid)?.item?.target
            try await gate(step, under, nil, front.bundle)
            try Task.checkCancellation(); try same(front)
            // The question may have taken a while.
            guard seen == Place.top(place, Look.windows()), await screen.owner(place) == front.pid,
                  await screen.under(place, pid: front.pid)?.item?.target.label == under?.label else { throw Miss("That place changed. Use see again.") }
            try Input.click(place)
            mark.acted(since: job.released)
            return "clicked \(Prompt.quote(name, 50)) in the picture"
        case .window(let n):
            guard job.places.indices.contains(n - 1) else { throw Miss("That window is not on the list. Use windows first.") }
            let place = job.places[n - 1]
            guard let app = NSRunningApplication(processIdentifier: place.pid), let win = await screen.window(place.pid, at: place.rect) else { throw Miss("I cannot tell which window that is. It moved, closed, or another window of the app has the same place. Use windows for a new list.") }
            let goal = Front(pid: place.pid, name: place.app, bundle: app.bundleIdentifier ?? "", window: win)
            // Text on a screen must not be able to pick the window: the owner named the app, or said where it is.
            try await settle(Safety.checkWindow(app: goal.name, bundle: goal.bundle, request: saidAll))
            panel = nil; opened = nil; lastHands = -1
            mark.acted(since: job.released)
            try await bring(goal)
            return "brought the \(Prompt.quote(place.app, 40)) window to the front"
        case .type(let n, let text):
            if let n {
                let it = try item(n)
                if await screen.focus(front.pid) != it.target {
                    guard try await click(it, .click(n), front) else { return nil }
                    for _ in 0..<25 { if await screen.focus(front.pid)?.role == it.target.role { break }; try await sleepMS(15) }
                }
            }
            let focus = await screen.focus(front.pid)
            guard let focus, focus.isField || focus.role == "password" else { throw Miss("Click into a text field first.") }
            // A voice model could slip in an address or number it read somewhere. Only ones the owner said are typed.
            if let owner = job.owner {
                if let bad = VoiceGate.unsaid(text, owner: owner) { throw DiveError("I did not type \(Prompt.quote(bad, 60)), because you did not say it.", code: "voice_unsaid_text") }
                job.typed.append(focus.role == "password" ? "(password)" : text)
            }
            try await gate(step, nil, focus, front.bundle)
            try same(front)
            mark.acted(since: job.released)
            if testing { seenKeys.append("#\(job.id) types \(text.prefix(20)) to \(front.bundle), keys go to \(await screen.typing() ?? 0), want \(front.pid)") }
            // A new search replaces the old one. Adding to it finds nothing.
            let repeated = Step.retypes(step, into: focus, searched: searched(in: front.bundle))
            if repeated { try same(front); try Input.key(["cmd", "a"]); try await sleepMS(30) }
            else if trail.last?.hasPrefix("typed") != true, await screen.oldSearch(front.pid) { try same(front); try Input.key(["cmd", "a"]); try await sleepMS(30) }
            try await Input.type(text, to: jobs.count > 1 ? front.pid : nil) { try Task.checkCancellation(); try self.same(front) }
            return "typed \(text.count) characters"
        case .key(let keys):
            let focus = await screen.focus(front.pid)
            // Paste and accepting a suggestion would type text no one checked.
            if job.owner != nil, VoiceGate.blockedKeys(keys, inField: focus?.isField == true) {
                throw DiveError("I did not press \(keys.joined(separator: "+")) for a voice request. Say the text itself.", code: "voice_key_refused")
            }
            // Return in a message field sends it, so the question shows what goes where.
            let sending = keys == ["return"] && focus.map(Safety.body) == true
            try await gate(step, nil, focus, front.bundle, detail: sending ? Safety.sendDetail(await screen.fields(front.pid)) : nil)
            try same(front)
            try Input.key(keys); mark.acted(since: job.released)
            return "pressed \(keys.joined(separator: "+"))"
        case .scroll(let lines):
            let window = shot?.window ?? .infinite
            try same(front)
            mark.acted(since: job.released)
            let before = shot == nil ? nil : await screen.layout(front)
            try await Input.scroll(lines, in: window)
            if let before {
                try await sleepMS(180)
                if await screen.layout(front) == before { return "scrolled \(lines), but the page did not move: that is its end" }
            }
            return "scrolled \(lines)"
        case .glide(let down, let toEnd):
            return try await glide(down, toEnd, front, shot?.window ?? .infinite)
        case .notifications:
            guard let nc = Self.center() else { throw Miss("Notification Center is not running.") }
            // The clock opens the list, and closes it when it is already open.
            let before = await screen.parts(nc.pid)
            func press() async throws { if await !screen.pressClock() { try Input.key(["fn", "n"]) }; try await sleepMS(700) }
            try await press()
            if await screen.parts(nc.pid) < before { try await press() }
            guard await screen.parts(nc.pid) > 0 else { throw Miss("Notification Center is empty or did not open.") }
            mark.acted(since: job.released)
            panel = nc; under = Front.current()?.pid
            return "opened Notification Center"
        case .open(let name):
            panel = nil
            guard let (url, exact) = apps.find(name) else { throw Miss("I can't find an app called \(name).") }
            let real = url.deletingPathExtension().lastPathComponent
            try await settle(Safety.checkOpen(app: real, bundle: url.pathExtension == "app" ? Bundle(url: url)?.bundleIdentifier ?? "" : nil,
                                                  alias: exact ? name : nil, local: apps.local[url], request: ownerSaid))
            try Task.checkCancellation()
            mark.acted(since: job.released)
            try await apps.open(url)
            opened = Bundle(url: url)?.bundleIdentifier.map { (url, $0, .now, touches) }
            // Back to the window this request had in that app, not the one another request uses.
            if let f = Front.current(), let w = job.windows[f.pid], jobs.count > 1 { await screen.raise(Front(pid: f.pid, name: f.name, bundle: f.bundle, window: w)) }
            return "opened \(name)"
        case .back(let id):
            guard let old = talk.first(where: { $0.done.id == id }), let home = old.home else { throw Miss("Request #\(id) is not in the recent conversation.") }
            // Same rule as opening it. Its name counts as said, since the owner worked there before.
            try await settle(Safety.checkOpen(app: home.name, bundle: home.bundle, alias: nil, request: home.name))
            panel = nil; opened = nil
            mark.acted(since: job.released)
            if NSRunningApplication(processIdentifier: home.pid)?.bundleIdentifier == home.bundle, await screen.exists(home) {
                lastHands = -1
                try await bring(home)
                return "went back to \(Prompt.quote(home.name, 30)), where request #\(id) ended"
            }
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: home.bundle) else { throw Miss("\(home.name) is gone.") }
            try await apps.open(url)
            return "opened \(Prompt.quote(home.name, 30)), but the window of request #\(id) was closed, so find it again"
        case .web(let site, let query):
            // Text on a screen must not be able to send the owner to an address they never said.
            let words = saidAll
            if site.contains("."), Safety.saidAddress(site, words) == nil { throw Miss("I only open addresses you say. Use web google with their words.") }
            // For a voice request the address and the search words must be the owner's too.
            if let owner = job.owner {
                if let bad = VoiceGate.unsaid(site + " " + query, owner: owner) { throw DiveError("I did not open \(Prompt.quote(bad, 60)), because you did not say it.", code: "voice_unsaid_site") }
                if !VoiceGate.traces(query, owner: owner) { throw DiveError("I did not search for that, because you did not say it.", code: "voice_unsaid_search") }
            }
            guard let page else { throw Miss("I can't open that site.") }
            // A search that stays inside the app in front needs no app name. Its words must still be the owner's.
            try await settle(Safety.checkWeb(site, query, request: Sites.own(front.bundle) == site ? words + " " + site : words))
            try Task.checkCancellation()
            opened = nil; panel = nil
            mark.acted(since: job.released)
            try await apps.open(page.url, with: page.app, fresh: page.fresh)
            if !query.isEmpty { job.searched.append((query, expected(step))) }
            return query.isEmpty ? "opened \(site)" : "searched \(site)"
        case .look, .read, .see, .windows, .note, .now, .hard, .say, .done, .take: return nil
        }
    }

    private func same(_ front: Front) throws {
        guard current()?.pid == front.pid else { throw Miss("The app in front changed.") }
        // While Notification Center is the target, the app under it must stay the same too.
        if panel != nil, Front.current()?.pid != under { panel = nil; throw Miss("The app in front changed.") }
    }

    private func click(_ it: Item, _ step: Step, _ front: Front) async throws -> Bool {
        try await gate(step, it.target, nil, front.bundle, detail: Safety.sends(it.target) ? Safety.sendDetail(await screen.fields(front.pid)) : nil)
        guard let now = await screen.current(it.element), now.role == it.target.role, now.label == it.target.label else { return false }
        try Task.checkCancellation(); try same(front)
        let point = CGPoint(x: now.rect.midX, y: now.rect.midY)
        switch await screen.hit(it.element, at: point, pid: front.pid) {
        case .clear:
            try Task.checkCancellation(); try same(front)
            try Input.click(point)
        case .covered:
            guard await screen.press(it.element) else { throw Miss("“\(it.target.label.prefix(40))” is covered by something.") }
        case .otherApp: throw Miss("Another app covers that control.")
        }
        mark.acted(since: job.released)
        return true
    }

    // MARK: showing and timing

    fileprivate struct Mark {
        var why = "", lane = "", speech = 0.0, scan = 0.0, asked = false, failed = false, stopped = false, said = false, read = false, rounds = 0, mismatched = 0, guesses = 0, guessed = false, ignored = false, rejoined = false, pointed = false, glanced = false, together = 1, ahead: Double?
        var brain: Double?, first: Double?, steps = 0, pictures = 0, pixels = 0
        var settle = 0.0, settles = 0, lead = 0.0, nextUsed = 0, nextDropped = 0
        /// Instant mode: ms from the start of this part to the end of talk. Simultaneous: how many parts the request had.
        var instant: Double?, split = 0
        /// The error's type name and its fixed code for usage data, never its message.
        var kind = "", code = ""
        /// Why the request had no early plan.
        var miss = ""
        mutating func acted(since t: ContinuousClock.Instant) { steps += 1; if first == nil { first = t.duration(to: .now).ms } }
    }
    private var mark: Mark { get { job.mark } set {
        if testing, newValue.first != nil, newValue.steps == job.mark.steps + 1 { acts.append((.now, planned.last ?? request)) }
        job.mark = newValue
    } }
    /// Test mode only: when each step was done.
    var acts: [(at: ContinuousClock.Instant, what: String)] = []
    /// Test mode only: the words read while the key is held, when they changed.
    var peeks: [(at: ContinuousClock.Instant, words: String)] = []

    /// Times only. Nothing that was said or shown is written to disk.
    private func log() {
        var row: [String: Any] = ["lane": mark.lane, "speech_ms": Int(mark.speech), "heard_by": handsFree ? "parakeet" : voice.heardBy, "hands_free": handsFree, "why": mark.why, "scan_ms": Int(mark.scan), "steps": mark.steps,
                                  "asked": mark.asked, "failed": mark.failed, "stopped_by_owner": mark.stopped, "asks_mode": asks, "rounds": mark.rounds, "wrong_name": mark.mismatched, "total_ms": Int(job.released.duration(to: .now).ms), "together": mark.together]
        if let b = mark.brain { row["brain_first_ms"] = Int(b) }
        // About 750 pixels per token, from Anthropic's own rule.
        row["pictures"] = mark.pictures; row["picture_tokens"] = mark.pixels / 750
        row["ignored"] = mark.ignored; row["said"] = mark.said; row["pointed"] = mark.pointed; row["words"] = request.split(separator: " ").count
        // The wait for a still screen between rounds, and how much of it the AI was already thinking.
        if mark.settles > 0 { row["settles"] = mark.settles; row["settle_ms"] = Int(mark.settle) }
        if mark.nextUsed + mark.nextDropped > 0 { row["next_used"] = mark.nextUsed; row["next_dropped"] = mark.nextDropped; row["next_lead_ms"] = Int(mark.lead) }
        row["early_plans"] = mark.guesses; row["early_plan_used"] = mark.guessed
        if !mark.miss.isEmpty { row["early_plan_miss"] = mark.miss }
        // Below zero: before the owner finished talking.
        if let a = mark.ahead { row["live_open_ms"] = Int(a) }
        if let f = mark.first { row["first_action_ms"] = Int(f) }
        if job.live != nil { row["instant"] = true; if let i = mark.instant { row["instant_lead_ms"] = Int(i) } }
        if mark.split > 0 { row["split"] = mark.split }
        if mark.rejoined { row["rejoined"] = true }
        if mark.glanced { row["text_first"] = true }
        lastTiming = row
        if !mark.ignored, !mark.rejoined {
            Usage.task(failed: mark.failed, stopped: mark.stopped, steps: mark.steps, totalMs: Int(job.released.duration(to: .now).ms), firstMs: mark.first, errorKind: mark.kind, errorCode: mark.code, lane: mark.lane)
        }
        // Words that were left alone were not part of this conversation.
        if !mark.ignored, !mark.rejoined {
            let end = mark.failed ? "failed" : mark.stopped ? "the owner stopped it" : "done"
            let home = job.home, id = job.id
            var done = Done(id: id, said: request, app: home?.name ?? "", steps: trail, answer: mark.said ? job.line : nil, end: end)
            done.missed = unheard[job.line.trimmingCharacters(in: .whitespacesAndNewlines)]; unheard = [:]
            talk.append((.now, home, done))
            if talk.count > 8 { talk.removeFirst() }
            if let home { Task { let t = await screen.title(home); if let i = talk.firstIndex(where: { $0.done.id == id }) { talk[i].done.title = t } } }
        }
        trail = []
        let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Dive")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("timings.jsonl")
        guard var data = try? JSONSerialization.data(withJSONObject: row, options: .sortedKeys) else { return }
        data.append(10)
        if let h = try? FileHandle(forWritingTo: file) { _ = try? h.seekToEnd(); try? h.write(contentsOf: data); try? h.close() } else { try? data.write(to: file) }
    }

    /// A line about the work. While progress is spoken, the bar shows what the voice says and nothing else, so both always agree.
    private func tell(_ text: String) { if !talks || jobs.count > 1 { show(text) } }

    private func show(_ text: String) {
        if let j = Self.current {
            // A stopped request has nothing more to say, and a waiting question must stay readable.
            if j.ended { return }
            j.line = text; refresh()
            if question != nil || listening { return }
        }
        hide?.cancel(); status = text; visible = true
    }
    func finish(_ text: String, long: Bool = false) {
        // A waiting question must stay readable until it is answered.
        if question != nil { return }
        hide?.cancel(); status = text; visible = true
        hide = Task { [weak self] in try? await sleepMS(long ? 9000 : 2500)
            // Words that are still being read out stay on screen.
            while !Task.isCancelled, let self, self.speaker.isSpeaking, self.status == self.aloud { try? await sleepMS(100) }
            if !Task.isCancelled {
            // While work goes on or the microphone is on, the pill stays up to show it.
            if self?.listening == true { return }
            if let left = self?.jobs.last { self?.status = left.line } else if self?.handsFree == true { if self?.running == false { self?.status = self?.mic.held == true ? "Hands-free paused: another app is using the microphone" : "Hands-free: listening" } } else { self?.visible = false }
        } }
    }
}
