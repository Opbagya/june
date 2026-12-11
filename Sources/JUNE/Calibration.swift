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
    var debugFrame: GazeDebugFrame?
    var showDebugPreview = GazeDebugFrame.enabled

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
        debugFrame = nil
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
        drawDebugPreview()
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

    /// Build-time live camera & landmark view (press P to toggle).
    private func drawDebugPreview() {
        guard showDebugPreview, let frame = debugFrame,
              frame.size.width > 0, frame.size.height > 0 else { return }

        let cardW: CGFloat = 264
        let videoH = cardW * (frame.size.height / frame.size.width)
        let footerH: CGFloat = 46
        let cardRect = NSRect(x: bounds.width - cardW - 20,
                              y: bounds.height - (videoH + footerH) - 38,
                              width: cardW,
                              height: videoH + footerH)
        let videoRect = NSRect(x: cardRect.minX, y: cardRect.minY,
                               width: cardW, height: videoH)

        // Card backdrop
        NSColor(calibratedWhite: 0.10, alpha: 0.96).setFill()
        let bg = NSBezierPath(roundedRect: cardRect, xRadius: 8, yRadius: 8)
        bg.fill()

        // Mirrored camera frame inside videoRect
        if let ctx = NSGraphicsContext.current?.cgContext {
            ctx.saveGState()
            let clip = NSBezierPath(roundedRect: videoRect, xRadius: 8, yRadius: 8)
            clip.addClip()
            ctx.translateBy(x: videoRect.maxX, y: videoRect.maxY)
            ctx.scaleBy(x: -1, y: -1)
            ctx.draw(frame.image, in: CGRect(origin: .zero, size: videoRect.size))
            ctx.restoreGState()
        }

        // Convert Vision pixel coords (bottom-left origin) -> mirrored videoRect (top-left origin)
        func mapPoint(_ p: CGPoint) -> CGPoint {
            let x = videoRect.minX + (1.0 - p.x / frame.size.width) * videoRect.width
            let y = videoRect.minY + (1.0 - p.y / frame.size.height) * videoRect.height
            return CGPoint(x: x, y: y)
        }

        func mapRect(_ r: CGRect) -> NSRect {
            let p1 = mapPoint(CGPoint(x: r.minX, y: r.minY))
            let p2 = mapPoint(CGPoint(x: r.maxX, y: r.maxY))
            return NSRect(x: min(p1.x, p2.x), y: min(p1.y, p2.y),
                          width: abs(p2.x - p1.x), height: abs(p2.y - p1.y))
        }

        func strokePoints(_ pts: [CGPoint], color: NSColor, width: CGFloat, closed: Bool) {
            guard pts.count > 1 else { return }
            let path = NSBezierPath()
            path.lineWidth = width
            path.lineJoinStyle = .round
            for (i, pt) in pts.enumerated() {
                let m = mapPoint(pt)
                if i == 0 { path.move(to: m) } else { path.line(to: m) }
            }
            if closed { path.close() }
            color.setStroke()
            path.stroke()
        }

        // Face bounding box (normalised -> pixel)
        if let fb = frame.faceBox {
            let pix = CGRect(x: fb.minX * frame.size.width,
                             y: fb.minY * frame.size.height,
                             width: fb.width * frame.size.width,
                             height: fb.height * frame.size.height)
            let rectPath = NSBezierPath(rect: mapRect(pix))
            rectPath.lineWidth = 1
            NSColor.white.withAlphaComponent(0.35).setStroke()
            rectPath.stroke()
        }

        // Face outline & nose
        strokePoints(frame.faceContour, color: NSColor.white.withAlphaComponent(0.45), width: 1, closed: false)
        strokePoints(frame.nose, color: NSColor(calibratedRed: 0.96, green: 0.72, blue: 0.25, alpha: 0.92), width: 1.3, closed: true)
        strokePoints(frame.noseCrest, color: NSColor(calibratedRed: 0.96, green: 0.72, blue: 0.25, alpha: 0.92), width: 1.3, closed: false)

        // 12×6 eye crop rectangles
        if let lc = frame.leftCrop {
            let p = NSBezierPath(rect: mapRect(lc))
            p.lineWidth = 1
            NSColor(calibratedRed: 0.35, green: 0.78, blue: 0.98, alpha: 0.85).setStroke()
            p.stroke()
        }
        if let rc = frame.rightCrop {
            let p = NSBezierPath(rect: mapRect(rc))
            p.lineWidth = 1
            NSColor(calibratedRed: 0.35, green: 0.78, blue: 0.98, alpha: 0.85).setStroke()
            p.stroke()
        }

        // Eye contours
        let eyeColor = NSColor(calibratedRed: 0.30, green: 0.88, blue: 0.52, alpha: 0.95)
        strokePoints(frame.leftEye, color: eyeColor, width: 1.2, closed: true)
        strokePoints(frame.rightEye, color: eyeColor, width: 1.2, closed: true)

        // Pupil dots + crosshairs
        for pupil in [frame.leftPupil, frame.rightPupil].compactMap({ $0 }) {
            let m = mapPoint(pupil)
            let cross = NSBezierPath()
            cross.lineWidth = 1
            cross.move(to: NSPoint(x: m.x - 6, y: m.y))
            cross.line(to: NSPoint(x: m.x + 6, y: m.y))
            cross.move(to: NSPoint(x: m.x, y: m.y - 6))
            cross.line(to: NSPoint(x: m.x, y: m.y + 6))
            NSColor.white.withAlphaComponent(0.85).setStroke()
            cross.stroke()

            NSColor(calibratedRed: 0.95, green: 0.36, blue: 0.28, alpha: 1).setFill()
            NSBezierPath(ovalIn: NSRect(x: m.x - 2.5, y: m.y - 2.5, width: 5, height: 5)).fill()
        }

        // Bottom strip: zoomed 12×6 eye patches + pose readout (mirror order: right eye on left)
        let stripY = videoRect.maxY + 8
        drawMiniPatch(frame.rightPatch, at: NSPoint(x: cardRect.minX + 8, y: stripY), label: "R")
        drawMiniPatch(frame.leftPatch, at: NSPoint(x: cardRect.minX + 68, y: stripY), label: "L")

        let deg = 180.0 / Double.pi
        let info = String(format: "y %+.0f° p %+.0f° r %+.0f°\nopen %.2f · P hide",
                          frame.yaw * deg, frame.pitch * deg, frame.roll * deg, frame.openness)
        let infoAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 9.5, weight: .regular),
            .foregroundColor: NSColor.white.withAlphaComponent(0.75)
        ]
        (info as NSString).draw(at: NSPoint(x: cardRect.minX + 128, y: stripY + 2),
                                withAttributes: infoAttrs)

        // Outer border
        NSColor.black.withAlphaComponent(0.22).setStroke()
        bg.lineWidth = 1
        bg.stroke()
    }

    private func drawMiniPatch(_ patch: [Double]?, at origin: NSPoint, label: String) {
        let cellW: CGFloat = 4.2
        let cellH: CGFloat = 4.2
        let cols = GazeFeatures.patchWidth
        let rows = GazeFeatures.patchHeight
        let box = NSRect(x: origin.x, y: origin.y,
                         width: CGFloat(cols) * cellW, height: CGFloat(rows) * cellH)

        NSColor(calibratedWhite: 0.20, alpha: 1).setFill()
        box.fill()

        if let patch, patch.count == cols * rows {
            for r in 0..<rows {
                for c in 0..<cols {
                    let v = patch[r * cols + (cols - 1 - c)] // mirrored horizontally
                    let g = CGFloat(min(1, max(0, (v + 2.0) / 4.0)))
                    NSColor(calibratedWhite: g, alpha: 1).setFill()
                    NSRect(x: origin.x + CGFloat(c) * cellW,
                           y: origin.y + CGFloat(r) * cellH,
                           width: cellW + 0.3, height: cellH + 0.3).fill()
                }
            }
        }

        NSColor.white.withAlphaComponent(0.25).setStroke()
        NSBezierPath(rect: box).stroke()

        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 8.5, weight: .medium),
            .foregroundColor: NSColor.white.withAlphaComponent(0.65)
        ]
        (label as NSString).draw(at: NSPoint(x: origin.x + 2, y: origin.y + 1), withAttributes: attrs)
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
    var onTogglePreview: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            onEscape?()
            return
        }
        if event.charactersIgnoringModifiers?.lowercased() == "p" {
            onTogglePreview?()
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
        window.onTogglePreview = { [weak self] in
            guard let self else { return }
            self.canvas.showDebugPreview.toggle()
            self.canvas.needsDisplay = true
        }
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

        tracker.onDebug = { [weak self] snapshot in
            guard let self else { return }
            self.canvas.debugFrame = snapshot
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
        tracker.onDebug = nil

        lastFitError = result.rms
        let percent = Int((result.rms * 100).rounded())

        canvas.guide = nil
        canvas.note = nil
        canvas.debugFrame = nil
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
        tracker.onDebug = nil
        canvas.debugFrame = nil
        window.orderOut(nil)
        onCancel?()
        if let parent = parentWindow {
            parent.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}
