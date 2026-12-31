import AppKit
@preconcurrency import AVFoundation
import DiveCore
import SwiftUI
import Vision

/// Where the owner looks, from the Mac's camera and Apple's own face finder. Pictures are measured in memory and
/// dropped at once: none is saved or sent. Rough by nature, so it only suggests controls and never moves the pointer.
final class Gaze: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "dive.gaze", qos: .utility), lock = NSLock()
    private var session: AVCaptureSession?
    private struct Look { let at: Double, features: [Double] }
    /// The last two seconds of measurements. Numbers only.
    private var looks: [Look] = []
    private var last = 0.0
    private(set) var fit: GazeFit?
    /// What the fit was learned from: the setup dots, and the newest clicks.
    private struct Memory: Codable { var fit: GazeFit, aspect: Double, dots: [GazeFit.Sample], clicks: [GazeFit.Sample], misses: [Double] }
    private var memory: Memory?

    /// Fifteen looks a second: enough to average the jitter away.
    private let every = 0.06

    override init() {
        super.init()
        // The first version measured other things, so its setup cannot be used.
        UserDefaults.standard.removeObject(forKey: "gaze")
        memory = UserDefaults.standard.data(forKey: "gaze2").flatMap { try? JSONDecoder().decode(Memory.self, from: $0) }
        if memory?.fit.mean.count != GazeFit.least.count { memory = nil }
        fit = memory?.fit
    }

    func start() async throws {
        guard session == nil else { return }
        guard await AVCaptureDevice.requestAccess(for: .video) else { throw DiveError("Enable Camera for OsmoDive under Privacy & Security.", code: "camera_denied") }
        guard session == nil else { return }
        guard let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .unspecified) ?? AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: camera) else { throw DiveError("No camera found.", code: "no_camera") }
        let s = AVCaptureSession(), out = AVCaptureVideoDataOutput()
        s.sessionPreset = [.hd1920x1080, .hd1280x720].first(where: s.canSetSessionPreset) ?? .high
        out.alwaysDiscardsLateVideoFrames = true
        out.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
        out.setSampleBufferDelegate(self, queue: queue)
        guard s.canAddInput(input), s.canAddOutput(out) else { throw DiveError("The camera is not available.", code: "camera_unavailable") }
        s.addInput(input); s.addOutput(out)
        session = s
        queue.async { s.startRunning() }
    }

    func stop() {
        guard let s = session else { return }
        session = nil
        queue.async { s.stopRunning() }
        lock.withLock { looks = [] }
    }

    func learn(_ f: GazeFit, _ dots: [GazeFit.Sample], aspect: Double) { memory = Memory(fit: f, aspect: aspect, dots: dots, clicks: [], misses: []); save() }

    private func save() { fit = memory?.fit; UserDefaults.standard.set(try? JSONEncoder().encode(memory), forKey: "gaze2") }

    /// Measurements newer than a moment, oldest first.
    func recent(_ seconds: Double) -> [[Double]] {
        let from = ProcessInfo.processInfo.systemUptime - seconds
        return lock.withLock { looks.filter { $0.at >= from }.map(\.features) }
    }

    /// The owner clicked here, so they were very likely looking here. Each click corrects the fit a little.
    func clicked(_ place: CGPoint) {
        guard var m = memory, CGDisplayIsActive(m.fit.display) != 0 else { return }
        let area = CGDisplayBounds(m.fit.display), seen = recent(0.4)
        guard area.contains(place), seen.count >= 3 else { return }
        let features = seen[0].indices.map { i in seen.map { $0[i] }.sorted()[seen.count / 2] }
        let at = SIMD2(Double((place.x - area.minX) / area.width), Double((place.y - area.minY) / area.height))
        let p = m.fit.point(features), off = (pow(p.x - at.x, 2) + pow((p.y - at.y) * m.aspect, 2)).squareRoot()
        // This far off, the owner was probably looking somewhere else.
        guard off < 0.45 else { return }
        m.misses = Array((m.misses + [off]).suffix(15))
        m.clicks = Array((m.clicks + [.init(dot: (m.clicks.last?.dot ?? 0) - 1, at: at, features: features)]).suffix(60))
        if let new = GazeFit.learn(m.dots, clicks: m.clicks, aspect: m.aspect, display: m.fit.display) { m.fit = new }
        memory = m; save()
    }

    /// The typical miss as a share of the screen width, from real clicks when there are enough. Each was measured before it was learned.
    var miss: Double? {
        guard let m = memory else { return nil }
        return m.misses.count >= 5 ? m.misses.sorted()[m.misses.count / 2] : m.fit.miss
    }

    /// The place the eyes rested on in the last second, and how far it can be off, both in points.
    func point(_ seconds: Double = 1) -> (CGPoint, CGFloat)? {
        guard let fit, let miss, CGDisplayIsActive(fit.display) != 0, let p = GazeFit.rest(recent(seconds).map(fit.point)) else { return nil }
        let area = CGDisplayBounds(fit.display)
        return (CGPoint(x: area.minX + p.x * area.width, y: area.minY + p.y * area.height), min(max(50, miss * area.width * 1.3), area.width * 0.2))
    }

    func captureOutput(_: AVCaptureOutput, didOutput buffer: CMSampleBuffer, from _: AVCaptureConnection) {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - last >= every, let image = CMSampleBufferGetImageBuffer(buffer) else { return }
        last = now
        guard let new = autoreleasepool(invoking: { Self.measure(image) }) else { return }
        lock.withLock { looks = looks.filter { now - $0.at < 2 } + [Look(at: now, features: new)] }
    }

    /// Where the iris sits in each eye, how open the eyes are, and where the head is and points. Nil while blinking or without a face.
    static func measure(_ image: CVPixelBuffer) -> [Double]? {
        let handler = VNImageRequestHandler(cvPixelBuffer: image), find = VNDetectFaceRectanglesRequest()
        // Only this version reports the angle of the head in fine steps.
        find.revision = VNDetectFaceRectanglesRequestRevision3
        guard (try? handler.perform([find])) != nil, let found = find.results?.max(by: { $0.boundingBox.width < $1.boundingBox.width }) else { return nil }
        let request = VNDetectFaceLandmarksRequest()
        request.inputFaceObservations = [found]
        guard (try? handler.perform([request])) != nil, let marks = request.results?.first?.landmarks, CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        let size = CGSize(width: CVPixelBufferGetWidth(image), height: CVPixelBufferGetHeight(image))
        guard let l = eye(marks.leftEye, marks.leftPupil, image, size), let r = eye(marks.rightEye, marks.rightPupil, image, size), l.open + r.open > 0.2 else { return nil }
        let middle = (l.middle + r.middle) / 2, between = r.middle - l.middle, apart = (between * between).sum().squareRoot()
        guard apart > 20, let nose = marks.nose?.pointsInImage(imageSize: size), !nose.isEmpty else { return nil }
        // The nose against the eyes shows a turn of the head better than the reported angle does.
        let tip = nose.reduce(SIMD2<Double>.zero) { $0 + SIMD2(Double($1.x), Double($1.y)) } / Double(nose.count) - middle
        let across = (tip * between).sum() / (apart * apart), down = (tip.y * between.x - tip.x * between.y) / (apart * apart)
        return [(l.across + r.across) / 2, (l.up + r.up) / 2, (l.open + r.open) / 2, across, down, found.yaw?.doubleValue ?? 0, found.pitch?.doubleValue ?? 0, found.roll?.doubleValue ?? 0,
                middle.x / size.width, middle.y / size.height, apart / size.width]
    }

    private static func eye(_ shape: VNFaceLandmarkRegion2D?, _ pupil: VNFaceLandmarkRegion2D?, _ image: CVPixelBuffer, _ size: CGSize) -> (across: Double, up: Double, open: Double, middle: SIMD2<Double>)? {
        guard let shape, let pupil, pupil.pointCount > 0 else { return nil }
        let p = shape.pointsInImage(imageSize: size), first = pupil.pointsInImage(imageSize: size)[0]
        guard let a = p.min(by: { $0.x < $1.x }), let b = p.max(by: { $0.x < $1.x }), b.x - a.x > 8 else { return nil }
        let dx = b.x - a.x, dy = b.y - a.y, length = (dx * dx + dy * dy).squareRoot()
        var c = first
        if let base = CVPixelBufferGetBaseAddressOfPlane(image, 0),
           let fine = Iris.center(base.assumingMemoryBound(to: UInt8.self), width: Int(size.width), height: Int(size.height), stride: CVPixelBufferGetBytesPerRowOfPlane(image, 0),
                                  guess: SIMD2(first.x, size.height - first.y), eye: length) { c = CGPoint(x: fine.x, y: size.height - fine.y) }
        func along(_ q: CGPoint) -> Double { ((q.x - (a.x + b.x) / 2) * dx + (q.y - (a.y + b.y) / 2) * dy) / (length * length) }
        func above(_ q: CGPoint) -> Double { ((q.y - (a.y + b.y) / 2) * dx - (q.x - (a.x + b.x) / 2) * dy) / (length * length) }
        let heights = p.map(above)
        return (along(c), above(c), (heights.max() ?? 0) - (heights.min() ?? 0), SIMD2((a.x + b.x) / 2, (a.y + b.y) / 2))
    }
}

/// A soft ring where OsmoDive thinks the owner looks. It never takes clicks.
@MainActor final class EyeRing {
    private let window: NSWindow
    private var hide: Task<Void, Never>?

    init() {
        window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.level = .statusBar; window.isOpaque = false; window.backgroundColor = .clear; window.hasShadow = false
        window.ignoresMouseEvents = true
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        window.contentView = NSHostingView(rootView: Circle().strokeBorder(.white.opacity(0.9), lineWidth: 3).shadow(color: .black.opacity(0.6), radius: 4).padding(6))
    }

    /// `place` counts from the top left of the main screen, as clicks do.
    func show(_ place: CGPoint, _ radius: CGFloat, for seconds: Double) {
        let top = NSScreen.screens.first?.frame.maxY ?? 0, r = max(24, radius)
        window.setFrame(CGRect(x: place.x - r, y: top - place.y - r, width: r * 2, height: r * 2), display: true)
        window.orderFrontRegardless()
        hide?.cancel()
        hide = Task { [window] in try? await sleepMS(Int(seconds * 1000)); if !Task.isCancelled { window.orderOut(nil) } }
    }
}

/// Thirteen dots with a still head, then five while the head moves. About 40 seconds. Escape ends it.
@MainActor final class Calibration {
    private final class Dots: ObservableObject { @Published var at = CGPoint(x: 0.5, y: 0.5); @Published var small = false; @Published var text = "Look at the dot" }
    private struct Board: View {
        @ObservedObject var dots: Dots
        var body: some View {
            GeometryReader { g in
                Color.black.opacity(0.92)
                Text(Interface.say(dots.text)).font(.title3).foregroundStyle(.white.opacity(0.6)).position(x: g.size.width / 2, y: g.size.height * 0.3)
                Circle().fill(.white).frame(width: dots.small ? 12 : 34).position(x: g.size.width * dots.at.x, y: g.size.height * dots.at.y)
            }.ignoresSafeArea()
        }
    }
    private final class Window: NSWindow {
        var onEscape: () -> Void = {}
        override var canBecomeKey: Bool { true }
        override func cancelOperation(_: Any?) { onEscape() }
    }

    static func run(_ gaze: Gaze) async throws -> GazeFit {
        let running = !gaze.recent(0.5).isEmpty
        try await gaze.start()
        defer { if !running { gaze.stop() } }
        guard let screen = NSScreen.main, let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32 else { throw DiveError("No screen found.", code: "no_screen") }
        let dots = Dots(), window = Window(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        var left = false
        window.onEscape = { left = true }
        window.isReleasedWhenClosed = false
        window.level = .screenSaver; window.isOpaque = false; window.backgroundColor = .clear
        window.contentView = NSHostingView(rootView: Board(dots: dots))
        window.setFrame(screen.frame, display: true)
        bringForward(); window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        for _ in 0..<50 where gaze.recent(0.5).isEmpty && !left { try await sleepMS(100) }
        guard !gaze.recent(0.5).isEmpty || left else { throw DiveError("I can't see your face. Check the camera and the light.", code: "no_face") }
        var samples: [GazeFit.Sample] = []
        var places = [0.5, 0.06, 0.94].flatMap { y in [0.5, 0.05, 0.95].map { (x: $0, y: y, moving: false) } }
        places += [(0.27, 0.28, false), (0.73, 0.28, false), (0.73, 0.72, false), (0.27, 0.72, false)]
        places += [(0.5, 0.5, true), (0.12, 0.15, true), (0.88, 0.15, true), (0.88, 0.85, true), (0.12, 0.85, true)]
        for (n, p) in places.enumerated() {
            if p.moving, !places[n - 1].moving {
                dots.text = "Now keep looking at the dot while you slowly turn and nod your head"
                try await sleepMS(2500)
            }
            withAnimation(.easeInOut(duration: 0.45)) { dots.at = CGPoint(x: p.x, y: p.y); dots.small = false }
            try await sleepMS(550)
            withAnimation(.easeIn(duration: 0.4)) { dots.small = true }
            try await sleepMS(450)
            let time = p.moving ? 2.6 : 0.9
            for _ in 0..<Int(time * 20) { if left { throw DiveError("Eye tracking setup stopped.", code: "gaze_stopped") }; try await sleepMS(50) }
            samples += gaze.recent(min(time, 1.9)).map { .init(dot: n, at: [p.x, p.y], features: $0) }
        }
        let aspect = screen.frame.height / screen.frame.width
        guard let fit = GazeFit.learn(samples, aspect: aspect, display: id) else { throw DiveError("I could not see your eyes well enough. Try with more light.", code: "gaze_poor") }
        guard fit.miss < 0.3 else { throw DiveError("That was too rough to use. Sit closer, add light, and try again.", code: "gaze_rough") }
        gaze.learn(fit, samples, aspect: aspect)
        return fit
    }
}
