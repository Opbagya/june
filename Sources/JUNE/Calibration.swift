import AppKit

/// Four horizontal sweeps with a short pause at each turn: the boustrophedon
/// from the design brief, kept deliberately simple.
enum CalibrationPath {
    static let rows = 4
    static let marginX: CGFloat = 0.08
    static let pause: TimeInterval = 0.40

    /// One sweep. Calibration runs it twice: head still, then head moving.
    static let phase: TimeInterval = 15
    static let phases = 2

    static func point(at elapsed: TimeInterval, duration: TimeInterval) -> (CGPoint, Double) {
        let sweep = max(0.1, (duration - pause * Double(rows - 1)) / Double(rows))
        var t = max(0, min(duration, elapsed))
        let progress = min(1, max(0, elapsed / duration))

        for row in 0..<rows {
            // Deliberately wide: the middle of the range is interpolated, so
            // the ends have to be honest.
            let y = 0.16 + CGFloat(row) * 0.2267
            let leftToRight = row % 2 == 0

            if t <= sweep {
                let p = t / sweep
                let eased = p * p * (3 - 2 * p)
                let x = leftToRight
                    ? marginX + (1 - 2 * marginX) * CGFloat(eased)
                    : (1 - marginX) - (1 - 2 * marginX) * CGFloat(eased)
                return (CGPoint(x: x, y: y), progress)
            }
            t -= sweep

            if row < rows - 1, t <= pause {
                let x = leftToRight ? 1 - marginX : marginX
                return (CGPoint(x: x, y: y), progress)
            }
            t -= pause
        }
        return (CGPoint(x: 1 - marginX, y: 0.16 + CGFloat(rows - 1) * 0.2267), 1)
    }
}

final class CalibrationCanvas: NSView {

    var guide: CGPoint?
    var gaze: CGPoint?
    var faceFound = true
    var message: String?
    var note: String?
    var stats: String?
    var provisional = false
    var progress: Double = 0
    var trail: [CGPoint] = []

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }

    func reset() {
        guide = nil
        gaze = nil
        faceFound = true
        message = nil
        note = nil
        stats = nil
        provisional = false
        progress = 0
        trail.removeAll()
        needsDisplay = true
    }

    func addTrail(_ point: CGPoint) {
        trail.append(point)
        if trail.count > 200 { trail.removeFirst(trail.count - 200) }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.white.setFill()
        bounds.fill()

        drawGuidePath()
        drawTrail()
        drawGaze()
        drawGuideDot()
        drawChrome()
    }

    private func place(_ p: CGPoint) -> CGPoint {
        CGPoint(x: p.x * bounds.width, y: p.y * bounds.height)
    }

    private func drawGuidePath() {
        let path = NSBezierPath()
        path.lineWidth = 1
        path.lineJoinStyle = .round
        let steps = 320
        for i in 0...steps {
            let t = Double(i) / Double(steps) * CalibrationPath.phase
            let p = place(CalibrationPath.point(at: t, duration: CalibrationPath.phase).0)
            if i == 0 { path.move(to: p) } else { path.line(to: p) }
        }
        NSColor(calibratedWhite: 0.93, alpha: 1).setStroke()
        path.stroke()
    }

    private func drawTrail() {
        guard trail.count > 1 else { return }
        let path = NSBezierPath()
        path.lineWidth = 1.5
        path.lineJoinStyle = .round
        path.lineCapStyle = .round
        for (i, point) in trail.enumerated() {
            let p = place(point)
            if i == 0 { path.move(to: p) } else { path.line(to: p) }
        }
        NSColor(calibratedRed: 0.18, green: 0.37, blue: 0.31, alpha: 0.28).setStroke()
        path.stroke()
    }

    private func drawGaze() {
        guard let gaze, faceFound else { return }
        let center = place(gaze)
        let accent = NSColor(calibratedRed: 0.18, green: 0.37, blue: 0.31, alpha: 1)

        // Hollow while the mapping is still a guess, solid once it is the
        // fitted model. The shape says which one you are looking at.
        if provisional {
            let ring = NSBezierPath(ovalIn: NSRect(x: center.x - 11, y: center.y - 11,
                                                   width: 22, height: 22))
            ring.lineWidth = 2
            accent.withAlphaComponent(0.60).setStroke()
            ring.stroke()

            accent.withAlphaComponent(0.85).setFill()
            NSBezierPath(ovalIn: NSRect(x: center.x - 2, y: center.y - 2,
                                        width: 4, height: 4)).fill()
            return
        }

        accent.withAlphaComponent(0.12).setFill()
        NSBezierPath(ovalIn: NSRect(x: center.x - 14, y: center.y - 14, width: 28, height: 28)).fill()

        accent.withAlphaComponent(0.30).setFill()
        NSBezierPath(ovalIn: NSRect(x: center.x - 7, y: center.y - 7, width: 14, height: 14)).fill()

        accent.setFill()
        NSBezierPath(ovalIn: NSRect(x: center.x - 3, y: center.y - 3, width: 6, height: 6)).fill()
    }

    private func drawGuideDot() {
        guard let guide else { return }
        let center = place(guide)
        NSColor(calibratedWhite: 0.10, alpha: 1).setFill()
        NSBezierPath(ovalIn: NSRect(x: center.x - 5, y: center.y - 5, width: 10, height: 10)).fill()
    }

    private func drawChrome() {
        if let message {
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center

            let title: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 24, weight: .regular),
                .foregroundColor: NSColor(calibratedWhite: 0.12, alpha: 1),
                .paragraphStyle: paragraph
            ]
            let subtitle: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular),
                .foregroundColor: NSColor(calibratedWhite: 0.48, alpha: 1),
                .paragraphStyle: paragraph
            ]

            let titleRect = NSRect(x: 0, y: bounds.midY - 54, width: bounds.width, height: 34)
            (message as NSString).draw(in: titleRect, withAttributes: title)

            let hintRect = NSRect(x: 0, y: bounds.midY - 20, width: bounds.width, height: 18)
            ("Follow it with your eyes  \u{00B7}  esc to cancel" as NSString)
                .draw(in: hintRect, withAttributes: subtitle)
        } else {
            let hint = note ?? (!faceFound ? "Looking for your eyes\u{2026}"
                              : (provisional ? "Estimating \u{00B7} calibration in progress" : nil))
            if let hint {
                let attributes: [NSAttributedString.Key: Any] = [
                    .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular),
                    .foregroundColor: NSColor(calibratedWhite: 0.55, alpha: 1)
                ]
                (hint as NSString).draw(at: NSPoint(x: 24, y: bounds.height - 34),
                                        withAttributes: attributes)
            }
        }

        if let stats {
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedSystemFont(ofSize: 10, weight: .regular),
                .foregroundColor: NSColor(calibratedWhite: 0.62, alpha: 1)
            ]
            (stats as NSString).draw(at: NSPoint(x: 24, y: 20), withAttributes: attributes)
        }

        let barY = bounds.height - 26
        NSColor(calibratedWhite: 0.93, alpha: 1).setFill()
        NSRect(x: 0, y: barY, width: bounds.width, height: 2).fill()

        let accent = NSColor(calibratedRed: 0.18, green: 0.37, blue: 0.31, alpha: 1)
        accent.setFill()
        NSRect(x: 0, y: barY, width: bounds.width * CGFloat(progress), height: 2).fill()
    }
}

final class CalibrationWindow: NSWindow {
    var onEscape: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            onEscape?()
            return
        }
        super.keyDown(with: event)
    }
}

final class CalibrationController {

    private let window: CalibrationWindow
    private let canvas: CalibrationCanvas
    private let tracker = GazeTracker()
    private var timer: Timer?
    private var startedAt = Date()
    private var collectingStarted = false
    private var finished = false

    private let lead: TimeInterval = 2.6
    private var total: TimeInterval {
        CalibrationPath.phase * Double(CalibrationPath.phases)
    }

    private var onFinish: ((Int, Double) -> Void)?
    private var onCancel: (() -> Void)?
    private var onError: ((String) -> Void)?
    private var parentWindow: NSWindow?
    private var eyesSeenAt: Date?
    private var lastFitError: Double = 1
    private var seenTotal = 0

    init() {
        let screen = NSScreen.main ?? NSScreen.screens[0]
        canvas = CalibrationCanvas(frame: screen.frame)
        window = CalibrationWindow(contentRect: screen.frame,
                                   styleMask: [.borderless],
                                   backing: .buffered,
                                   defer: false)
        window.level = .screenSaver
        window.isOpaque = true
        window.backgroundColor = .white
        window.hasShadow = false
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        window.isReleasedWhenClosed = false
        window.contentView = canvas
        window.onEscape = { [weak self] in self?.cancel() }
    }

    func present(parent: NSWindow?,
                 onFinish: @escaping (Int, Double) -> Void,
                 onCancel: @escaping () -> Void,
                 onError: @escaping (String) -> Void) {
        self.onFinish = onFinish
        self.onCancel = onCancel
        self.onError = onError
        self.parentWindow = parent

        guard let screen = NSScreen.main ?? NSScreen.screens.first else {
            onError("No screen to calibrate on")
            return
        }

        tracker.onGaze = nil
        tracker.onStatus = nil

        guard tracker.start() else {
            onError("JUNE needs the camera to calibrate")
            return
        }

        // Keep the setup window hidden but alive while the white canvas is up.
        parent?.orderOut(nil)

        canvas.frame = screen.frame
        canvas.reset()
        canvas.message = "Follow the dot with your eyes"
        window.setFrame(screen.frame, display: true)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        tracker.onGaze = { [weak self] point, found, provisional in
            guard let self else { return }
            if found { self.eyesSeenAt = Date() }
            self.canvas.gaze = point
            self.canvas.faceFound = found
            self.canvas.provisional = provisional
            if let point { self.canvas.addTrail(point) }
            self.canvas.needsDisplay = true
        }

        tracker.onFit = { [weak self] rms in
            self?.lastFitError = rms
        }

        tracker.onCounters = { [weak self] faces, eyes, total in
            guard let self else { return }
            self.seenTotal += eyes
            self.canvas.stats = String(
                format: "camera %.0f/s  \u{00B7}  face %.0f/s  \u{00B7}  eyes %.0f/s  \u{00B7}  %d frames",
                Double(total) * 2, Double(faces) * 2, Double(eyes) * 2, self.seenTotal)
            self.canvas.needsDisplay = true
        }

        startedAt = Date()
        collectingStarted = false
        finished = false
        eyesSeenAt = nil
        seenTotal = 0
        canvas.provisional = true

        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        guard !finished else { return }
        let elapsed = Date().timeIntervalSince(startedAt)

        if eyesSeenAt == nil {
            canvas.note = elapsed > 5.5
                ? "No eyes yet \u{2014} sit in front of the camera, face lit"
                : "Looking for your eyes\u{2026}"
        } else {
            let t = max(0, elapsed - lead)
            let phase = min(CalibrationPath.phases - 1,
                            Int(t / CalibrationPath.phase))
            let local = t - Double(phase) * CalibrationPath.phase
            if phase == 0 {
                canvas.note = local < 4 ? "Keep your head still" : nil
            } else {
                canvas.note = local < 3
                    ? "Now turn your head slowly with the dot"
                    : "Keep looking at the dot while your head moves"
            }
        }

        if elapsed < lead {
            canvas.message = "Follow the dot with your eyes"
            canvas.progress = 0
            canvas.needsDisplay = true
            return
        }

        let t = elapsed - lead
        if t >= total {
            finish()
            return
        }

        canvas.message = nil
        let phase = min(CalibrationPath.phases - 1,
                        Int(t / CalibrationPath.phase))
        let local = t - Double(phase) * CalibrationPath.phase
        let (point, _) = CalibrationPath.point(at: local, duration: CalibrationPath.phase)
        canvas.guide = point
        canvas.progress = t / total
        tracker.setGuide(point)

        if !collectingStarted {
            collectingStarted = true
            tracker.beginCollecting()
        }
        canvas.needsDisplay = true
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        timer?.invalidate()
        timer = nil

        let result = tracker.finishCollecting()
        tracker.stop()
        tracker.onGaze = nil
        tracker.onFit = nil
        tracker.onCounters = nil

        lastFitError = result.rms
        let percent = Int((result.rms * 100).rounded())

        canvas.guide = nil
        canvas.note = nil
        canvas.provisional = false
        canvas.progress = 1
        if result.ok {
            canvas.message = "Calibrated \u{00B7} \(percent)% average error"
        } else if result.frames < GazeFeatures.minimumSamples + 60 {
            canvas.message = "Not enough data \u{2014} try again"
        } else {
            canvas.message = "That didn\u{2019}t line up \u{2014} try again"
        }
        canvas.needsDisplay = true

        let success = result.ok
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in
            guard let self else { return }
            self.window.orderOut(nil)
            if success {
                self.onFinish?(result.frames, result.rms)
            } else {
                self.onCancel?()
            }
            if let parent = self.parentWindow {
                parent.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }

    private func cancel() {
        guard !finished else { return }
        finished = true
        timer?.invalidate()
        timer = nil
        tracker.stop()
        tracker.onGaze = nil
        window.orderOut(nil)
        onCancel?()
        if let parent = parentWindow {
            parent.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}
