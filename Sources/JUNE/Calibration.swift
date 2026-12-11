import AppKit

/// Ten compass targets covering the center, all four edges, and all four
/// corners. Discrete Enter/Space capture gives clean stationary fixations at
/// the true edges instead of lagging behind a moving dot.
enum CalibrationPath {
    struct Target {
        let name: String
        let point: CGPoint
    }

    static let targets: [Target] = [
        Target(name: "Center",                   point: CGPoint(x: 0.50, y: 0.50)),
        Target(name: "Top Center · North",       point: CGPoint(x: 0.50, y: 0.06)),
        Target(name: "Top Right · North-East",   point: CGPoint(x: 0.94, y: 0.06)),
        Target(name: "Right · East",             point: CGPoint(x: 0.94, y: 0.50)),
        Target(name: "Bottom Right · South-East",point: CGPoint(x: 0.94, y: 0.94)),
        Target(name: "Bottom Center · South",    point: CGPoint(x: 0.50, y: 0.94)),
        Target(name: "Bottom Left · South-West", point: CGPoint(x: 0.06, y: 0.94)),
        Target(name: "Left · West",              point: CGPoint(x: 0.06, y: 0.50)),
        Target(name: "Top Left · North-West",    point: CGPoint(x: 0.06, y: 0.06)),
        Target(name: "Center · Confirm",         point: CGPoint(x: 0.50, y: 0.50))
    ]
}

final class CalibrationCanvas: NSView {

    var targets: [CalibrationPath.Target] = CalibrationPath.targets
    var activeIndex: Int?
    var completedCount = 0
    var capturingTarget = false

    var guide: CGPoint?
    var gaze: CGPoint?
    var faceFound = true
    var message: String?
    var submessage: String?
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
        activeIndex = nil
        completedCount = 0
        capturingTarget = false
        guide = nil
        gaze = nil
        faceFound = true
        message = nil
        submessage = nil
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

        drawCompassTargets()
        drawDebugPreview()
        drawTrail()
        drawGaze()
        drawGuideDot()
        drawChrome()
    }

    private func place(_ p: CGPoint) -> CGPoint {
        CGPoint(x: p.x * bounds.width, y: p.y * bounds.height)
    }

    private func drawCompassTargets() {
        let accent = NSColor(calibratedRed: 0.18, green: 0.37, blue: 0.31, alpha: 1)

        // Draw faint guide circles for all 9 unique positions.
        for (idx, t) in targets.enumerated() {
            if idx == targets.count - 1 && idx == 9 { continue } // final center overlaps idx 0
            let c = place(t.point)
            let isDone = idx < completedCount
            let isActive = idx == activeIndex || (activeIndex == targets.count - 1 && idx == 0)

            if isActive { continue }

            let ring = NSBezierPath(ovalIn: NSRect(x: c.x - 14, y: c.y - 14, width: 28, height: 28))
            ring.lineWidth = 1
            (isDone ? accent.withAlphaComponent(0.35) : NSColor(calibratedWhite: 0.88, alpha: 1)).setStroke()
            ring.stroke()

            if isDone {
                accent.withAlphaComponent(0.55).setFill()
                NSBezierPath(ovalIn: NSRect(x: c.x - 3, y: c.y - 3, width: 6, height: 6)).fill()
            }
        }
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
        let targetPoint: CGPoint?
        if let idx = activeIndex, idx < targets.count {
            targetPoint = targets[idx].point
        } else {
            targetPoint = guide
        }
        guard let p = targetPoint else { return }

        let center = place(p)
        let accent = NSColor(calibratedRed: 0.18, green: 0.37, blue: 0.31, alpha: 1)

        // Outer circle on the active target so eyes have a clear anchor.
        let r: CGFloat = capturingTarget ? 22 : 18
        let outer = NSBezierPath(ovalIn: NSRect(x: center.x - r, y: center.y - r,
                                                width: r * 2, height: r * 2))
        outer.lineWidth = capturingTarget ? 2.5 : 1.5
        (capturingTarget ? accent : NSColor(calibratedWhite: 0.16, alpha: 0.85)).setStroke()
        outer.stroke()

        if capturingTarget {
            accent.withAlphaComponent(0.12).setFill()
            outer.fill()
        }

        // Crisp center dot.
        (capturingTarget ? accent : NSColor(calibratedWhite: 0.10, alpha: 1)).setFill()
        NSBezierPath(ovalIn: NSRect(x: center.x - 4.5, y: center.y - 4.5, width: 9, height: 9)).fill()
    }

    /// Build-time live camera & landmark view (press P to toggle), tucked into
    /// the empty lower-left quadrant so none of the 9 outer/center circles are covered.
    private func drawDebugPreview() {
        guard showDebugPreview, let frame = debugFrame,
              frame.size.width > 0, frame.size.height > 0 else { return }

        let cardW: CGFloat = 248
        let videoH = cardW * (frame.size.height / frame.size.width)
        let footerH: CGFloat = 44
        let cardH = videoH + footerH
        let cardX = max(24, min(bounds.width - cardW - 24, bounds.width * 0.27 - cardW / 2))
        let cardY = max(48, min(bounds.height - cardH - 42, bounds.height * 0.72 - cardH / 2))
        let cardRect = NSRect(x: cardX, y: cardY, width: cardW, height: cardH)
        let videoRect = NSRect(x: cardRect.minX, y: cardRect.minY, width: cardW, height: videoH)

        NSColor(calibratedWhite: 0.10, alpha: 0.96).setFill()
        let bg = NSBezierPath(roundedRect: cardRect, xRadius: 8, yRadius: 8)
        bg.fill()

        if let ctx = NSGraphicsContext.current?.cgContext {
            ctx.saveGState()
            let clip = NSBezierPath(roundedRect: videoRect, xRadius: 8, yRadius: 8)
            clip.addClip()
            ctx.translateBy(x: videoRect.maxX, y: videoRect.maxY)
            ctx.scaleBy(x: -1, y: -1)
            ctx.draw(frame.image, in: CGRect(origin: .zero, size: videoRect.size))
            ctx.restoreGState()
        }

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

        strokePoints(frame.faceContour, color: NSColor.white.withAlphaComponent(0.45), width: 1, closed: false)
        strokePoints(frame.nose, color: NSColor(calibratedRed: 0.96, green: 0.72, blue: 0.25, alpha: 0.92), width: 1.3, closed: true)
        strokePoints(frame.noseCrest, color: NSColor(calibratedRed: 0.96, green: 0.72, blue: 0.25, alpha: 0.92), width: 1.3, closed: false)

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

        let eyeColor = NSColor(calibratedRed: 0.30, green: 0.88, blue: 0.52, alpha: 0.95)
        strokePoints(frame.leftEye, color: eyeColor, width: 1.2, closed: true)
        strokePoints(frame.rightEye, color: eyeColor, width: 1.2, closed: true)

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

        let stripY = videoRect.maxY + 8
        drawMiniPatch(frame.rightPatch, at: NSPoint(x: cardRect.minX + 8, y: stripY), label: "R")
        drawMiniPatch(frame.leftPatch, at: NSPoint(x: cardRect.minX + 66, y: stripY), label: "L")

        let deg = 180.0 / Double.pi
        let info = String(format: "y %+.0f° p %+.0f° r %+.0f°\nopen %.2f · P hide",
                          frame.yaw * deg, frame.pitch * deg, frame.roll * deg, frame.openness)
        let infoAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 9.5, weight: .regular),
            .foregroundColor: NSColor.white.withAlphaComponent(0.75)
        ]
        (info as NSString).draw(at: NSPoint(x: cardRect.minX + 124, y: stripY + 2),
                                withAttributes: infoAttrs)

        NSColor.black.withAlphaComponent(0.22).setStroke()
        bg.lineWidth = 1
        bg.stroke()
    }

    private func drawMiniPatch(_ patch: [Double]?, at origin: NSPoint, label: String) {
        let cellW: CGFloat = 8.4
        let cellH: CGFloat = 6.3
        let cols = GazeFeatures.patchWidth
        let rows = GazeFeatures.patchHeight
        let box = NSRect(x: origin.x, y: origin.y,
                         width: CGFloat(cols) * cellW, height: CGFloat(rows) * cellH)

        NSColor(calibratedWhite: 0.20, alpha: 1).setFill()
        box.fill()

        if let patch, patch.count == cols * rows {
            for r in 0..<rows {
                for c in 0..<cols {
                    let v = patch[r * cols + (cols - 1 - c)]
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
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center

        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 22, weight: .regular),
            .foregroundColor: NSColor(calibratedWhite: 0.14, alpha: 1),
            .paragraphStyle: paragraph
        ]
        let subtitleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular),
            .foregroundColor: NSColor(calibratedWhite: 0.45, alpha: 1),
            .paragraphStyle: paragraph
        ]

        if let message {
            // Sit cleanly in the upper-middle band (between North y=0.06 and Center y=0.50).
            let y = activeIndex != nil ? bounds.height * 0.26 : bounds.midY - 54
            let titleRect = NSRect(x: 0, y: y, width: bounds.width, height: 32)
            (message as NSString).draw(in: titleRect, withAttributes: titleAttrs)

            let sub = submessage ?? "esc to cancel"
            let hintRect = NSRect(x: 0, y: y + 32, width: bounds.width, height: 20)
            (sub as NSString).draw(in: hintRect, withAttributes: subtitleAttrs)
        }

        let hint = note ?? (!faceFound ? "Looking for your eyes\u{2026}"
                          : (provisional ? "Hollow ring = live estimate  \u{00B7}  solid dot = calibrated" : nil))
        if let hint {
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular),
                .foregroundColor: NSColor(calibratedWhite: 0.55, alpha: 1)
            ]
            (hint as NSString).draw(at: NSPoint(x: 24, y: bounds.height - 34),
                                    withAttributes: attributes)
        }

        if let stats {
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedSystemFont(ofSize: 10, weight: .regular),
                .foregroundColor: NSColor(calibratedWhite: 0.62, alpha: 1)
            ]
            (stats as NSString).draw(at: NSPoint(x: 24, y: 20), withAttributes: attributes)
        }

        let barY = bounds.height - 12
        NSColor(calibratedWhite: 0.93, alpha: 1).setFill()
        NSRect(x: 0, y: barY, width: bounds.width, height: 2).fill()

        let accent = NSColor(calibratedRed: 0.18, green: 0.37, blue: 0.31, alpha: 1)
        accent.setFill()
        NSRect(x: 0, y: barY, width: bounds.width * CGFloat(progress), height: 2).fill()
    }
}

final class CalibrationWindow: NSWindow {
    var onEscape: (() -> Void)?
    var onConfirm: (() -> Void)?
    var onTogglePreview: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            onEscape?()
            return
        }
        if event.keyCode == 36 || event.keyCode == 76 || event.keyCode == 49 {
            onConfirm?()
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

    private var currentIndex = 0
    private var capturing = false
    private var finished = false

    private var onFinish: ((Int, Double) -> Void)?
    private var onCancel: (() -> Void)?
    private var onError: ((String) -> Void)?
    private var parentWindow: NSWindow?
    private var eyesSeen = false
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
        window.onConfirm = { [weak self] in self?.confirmCurrent() }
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

        parent?.orderOut(nil)

        currentIndex = 0
        capturing = false
        finished = false
        eyesSeen = false
        seenTotal = 0

        canvas.frame = screen.frame
        canvas.reset()
        canvas.provisional = true
        updatePrompt()

        window.setFrame(screen.frame, display: true)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        tracker.beginCollecting()

        tracker.onGaze = { [weak self] point, found, provisional in
            guard let self, !self.finished else { return }
            if found { self.eyesSeen = true }
            self.canvas.gaze = point
            self.canvas.faceFound = found
            self.canvas.provisional = provisional
            if let point { self.canvas.addTrail(point) }
            self.canvas.needsDisplay = true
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
    }

    private func updatePrompt() {
        let targets = CalibrationPath.targets
        guard currentIndex < targets.count else { return }
        let target = targets[currentIndex]
        canvas.activeIndex = currentIndex
        canvas.completedCount = currentIndex
        canvas.guide = target.point
        canvas.progress = Double(currentIndex) / Double(targets.count)
        canvas.message = "Look at \(target.name)"
        canvas.submessage = "Press Enter or Space (\(currentIndex + 1) / \(targets.count))  \u{00B7}  esc to cancel"
        canvas.note = nil
        canvas.needsDisplay = true
    }

    private func confirmCurrent() {
        guard !finished, !capturing else { return }
        let targets = CalibrationPath.targets
        guard currentIndex < targets.count else { return }

        guard eyesSeen else {
            canvas.note = "No eyes detected yet \u{2014} face the camera with good light"
            canvas.needsDisplay = true
            return
        }

        capturing = true
        canvas.capturingTarget = true
        canvas.note = "Recording gaze\u{2026}"
        canvas.needsDisplay = true

        let target = targets[currentIndex]
        tracker.captureTarget(target.point) { [weak self] _ in
            guard let self, !self.finished else { return }
            self.capturing = false
            self.canvas.capturingTarget = false
            self.currentIndex += 1
            if self.currentIndex >= targets.count {
                self.finish()
            } else {
                self.updatePrompt()
            }
        }
    }

    private func finish() {
        guard !finished else { return }
        finished = true

        let result = tracker.finishCollecting()
        tracker.stop()
        tracker.onGaze = nil
        tracker.onFit = nil
        tracker.onCounters = nil
        tracker.onDebug = nil

        let percent = Int((result.rms * 100).rounded())

        canvas.activeIndex = nil
        canvas.completedCount = CalibrationPath.targets.count
        canvas.guide = nil
        canvas.note = nil
        canvas.debugFrame = nil
        canvas.provisional = false
        canvas.progress = 1
        canvas.submessage = nil
        if result.ok {
            canvas.message = "Calibrated \u{00B7} \(percent)% average error"
        } else if result.frames < GazeFeatures.minimumSamples {
            canvas.message = "Not enough eye frames \u{2014} try again"
        } else {
            canvas.message = "That didn\u{2019}t line up (\(percent)%) \u{2014} try again"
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
