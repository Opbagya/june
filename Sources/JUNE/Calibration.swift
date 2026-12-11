import AppKit

/// Three-test calibration:
///   Test 1 of 3: Center settle + slow 360° deep eye-socket revolution (near screen edge)
///   Test 2 of 3: 9 compass circles — each circle turns green ONLY when your gaze reaches it
///   Test 3 of 3: Slow corner-to-corner perimeter rectangle trace (almost touching edges)
enum CalibrationPath {
    struct Target {
        let name: String
        let point: CGPoint
    }

    static let center = Target(name: "Center", point: CGPoint(x: 0.50, y: 0.50))

    /// 9 compass targets for Test 2.
    static let targets: [Target] = [
        Target(name: "Top Center · North",        point: CGPoint(x: 0.50, y: 0.04)),
        Target(name: "Top Right · North-East",    point: CGPoint(x: 0.96, y: 0.04)),
        Target(name: "Right · East",              point: CGPoint(x: 0.96, y: 0.50)),
        Target(name: "Bottom Right · South-East", point: CGPoint(x: 0.96, y: 0.96)),
        Target(name: "Bottom Center · South",     point: CGPoint(x: 0.50, y: 0.96)),
        Target(name: "Bottom Left · South-West",  point: CGPoint(x: 0.04, y: 0.96)),
        Target(name: "Left · West",               point: CGPoint(x: 0.04, y: 0.50)),
        Target(name: "Top Left · North-West",     point: CGPoint(x: 0.04, y: 0.04)),
        Target(name: "Center",                    point: CGPoint(x: 0.50, y: 0.50))
    ]

    /// Large outer ring almost touching the screen edges (Test 1 deep eye roll).
    static func ringPoint(atProgress p: Double) -> CGPoint {
        let clamped = min(1, max(0, p))
        let angle = -Double.pi / 2 + clamped * 2 * Double.pi
        let c = cos(angle)
        let s = sin(angle)
        let exp = 0.66
        let ux = (c >= 0 ? 1.0 : -1.0) * pow(abs(c), exp)
        let uy = (s >= 0 ? 1.0 : -1.0) * pow(abs(s), exp)
        return CGPoint(x: 0.50 + 0.475 * ux, y: 0.50 + 0.475 * uy)
    }

    /// Corner-to-corner perimeter rectangle almost touching screen borders (Test 3).
    /// Four corners, brief pause at each corner, slow steady glide along each side.
    static func rectanglePoint(at elapsed: TimeInterval, duration: TimeInterval) -> CGPoint {
        let m: CGFloat = 0.03
        let corners = [
            CGPoint(x: m, y: m),
            CGPoint(x: 1 - m, y: m),
            CGPoint(x: 1 - m, y: 1 - m),
            CGPoint(x: m, y: 1 - m)
        ]
        let pause: TimeInterval = 0.35
        let sideDuration = max(0.2, (duration - pause * 4) / 4.0)
        var t = max(0, min(duration, elapsed))

        for i in 0..<4 {
            let from = corners[i]
            let to = corners[(i + 1) % 4]
            if t <= pause { return from }
            t -= pause
            if t <= sideDuration {
                let u = CGFloat(t / sideDuration)
                return CGPoint(x: from.x + (to.x - from.x) * u,
                               y: from.y + (to.y - from.y) * u)
            }
            t -= sideDuration
        }
        return corners[0]
    }
}

final class CalibrationCanvas: NSView {

    var showRing = false
    var showTargets = false
    var showRectangle = false
    var targets: [CalibrationPath.Target] = CalibrationPath.targets
    var activeIndex: Int?
    var completedCount = 0
    var dwellFraction: Double = 0
    var targetReached = false

    var guide: CGPoint?
    var gaze: CGPoint?
    var faceFound = true
    var testLabel: String?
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
        showRing = false
        showTargets = false
        showRectangle = false
        targets = CalibrationPath.targets
        activeIndex = nil
        completedCount = 0
        dwellFraction = 0
        targetReached = false
        guide = nil
        gaze = nil
        faceFound = true
        testLabel = nil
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

        drawPerimeterRing()
        drawRectangleTrack()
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

    private func drawPerimeterRing() {
        guard showRing else { return }
        let path = NSBezierPath()
        path.lineWidth = 1.5
        let steps = 180
        for i in 0...steps {
            let p = place(CalibrationPath.ringPoint(atProgress: Double(i) / Double(steps)))
            if i == 0 { path.move(to: p) } else { path.line(to: p) }
        }
        path.close()
        NSColor(calibratedWhite: 0.80, alpha: 1).setStroke()
        path.stroke()
    }

    private func drawRectangleTrack() {
        guard showRectangle else { return }
        let m: CGFloat = 0.03
        let tl = place(CGPoint(x: m, y: m))
        let br = place(CGPoint(x: 1 - m, y: 1 - m))
        let rect = NSRect(x: tl.x, y: tl.y, width: br.x - tl.x, height: br.y - tl.y)
        let path = NSBezierPath(rect: rect)
        path.lineWidth = 1.5
        NSColor(calibratedWhite: 0.78, alpha: 1).setStroke()
        path.stroke()

        // Corner markers so corners are unmistakable.
        for corner in [CGPoint(x: m, y: m), CGPoint(x: 1 - m, y: m),
                       CGPoint(x: 1 - m, y: 1 - m), CGPoint(x: m, y: 1 - m)] {
            let c = place(corner)
            NSColor(calibratedWhite: 0.78, alpha: 1).setFill()
            NSBezierPath(ovalIn: NSRect(x: c.x - 3.5, y: c.y - 3.5, width: 7, height: 7)).fill()
        }
    }

    private func drawCompassTargets() {
        guard showTargets else { return }
        let accent = NSColor(calibratedRed: 0.18, green: 0.37, blue: 0.31, alpha: 1)
        for (idx, t) in targets.enumerated() {
            if idx == activeIndex { continue }
            let c = place(t.point)
            let isDone = idx < completedCount
            let ring = NSBezierPath(ovalIn: NSRect(x: c.x - 14, y: c.y - 14, width: 28, height: 28))
            ring.lineWidth = isDone ? 1.5 : 1
            (isDone ? accent.withAlphaComponent(0.65) : NSColor(calibratedWhite: 0.88, alpha: 1)).setStroke()
            ring.stroke()

            if isDone {
                accent.withAlphaComponent(0.18).setFill()
                ring.fill()
                accent.setFill()
                NSBezierPath(ovalIn: NSRect(x: c.x - 3.5, y: c.y - 3.5, width: 7, height: 7)).fill()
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
        guard let p = guide else { return }
        let center = place(p)
        let accent = NSColor(calibratedRed: 0.18, green: 0.37, blue: 0.31, alpha: 1)

        let r: CGFloat = targetReached ? 21 : 18
        let outer = NSBezierPath(ovalIn: NSRect(x: center.x - r, y: center.y - r,
                                                width: r * 2, height: r * 2))
        outer.lineWidth = targetReached ? 2.5 : 1.2
        (targetReached ? accent : NSColor(calibratedWhite: 0.76, alpha: 1)).setStroke()
        outer.stroke()

        if targetReached {
            accent.withAlphaComponent(0.20).setFill()
            outer.fill()
        } else if dwellFraction > 0.01 {
            let arc = NSBezierPath()
            arc.lineWidth = 2.6
            arc.lineCapStyle = .round
            let startDeg: CGFloat = -90
            let endDeg = startDeg + CGFloat(min(1, dwellFraction)) * 360
            arc.appendArc(withCenter: center, radius: r, startAngle: startDeg, endAngle: endDeg, clockwise: false)
            accent.setStroke()
            arc.stroke()
        }

        (targetReached || dwellFraction > 0.01 ? accent : NSColor(calibratedWhite: 0.10, alpha: 1)).setFill()
        NSBezierPath(ovalIn: NSRect(x: center.x - 4.5, y: center.y - 4.5, width: 9, height: 9)).fill()
    }

    /// Build-time live camera & landmark view (press P to toggle), tucked into
    /// the empty lower-left quadrant away from outer edges & center.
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

        let labelAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 11.5, weight: .medium),
            .foregroundColor: NSColor(calibratedWhite: 0.14, alpha: 0.36),
            .paragraphStyle: paragraph
        ]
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
            let y = guide != nil ? bounds.height * 0.25 : bounds.midY - 54
            if let testLabel {
                let badgeRect = NSRect(x: 0, y: y - 24, width: bounds.width, height: 18)
                (testLabel as NSString).draw(in: badgeRect, withAttributes: labelAttrs)
            }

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
    var onTogglePreview: (() -> Void)?
    var onConfirm: (() -> Void)?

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

    private enum Stage {
        case waitingForEyes
        case centerSettle
        case eyeRoll
        case compassReach(Int)
        case rectangleTrace
    }

    private let window: CalibrationWindow
    private let canvas: CalibrationCanvas
    private let tracker = GazeTracker()

    private var stage: Stage = .waitingForEyes
    private var timer: Timer?
    private var stageStartedAt = Date()
    private var lastTickAt = Date()

    private let centerDuration: TimeInterval = 1.6
    private let rollDuration: TimeInterval = 10.0
    private let reachHoldRequired: TimeInterval = 0.55
    private let rectangleDuration: TimeInterval = 16.0

    private var centerLocked = false
    private var reachHold: TimeInterval = 0
    private var confirmingCircle = false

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
        window.onConfirm = { [weak self] in self?.manualReachFallback() }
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

        stage = .waitingForEyes
        stageStartedAt = Date()
        lastTickAt = Date()
        centerLocked = false
        reachHold = 0
        confirmingCircle = false
        finished = false
        eyesSeen = false
        seenTotal = 0
        timer?.invalidate()
        timer = nil

        canvas.frame = screen.frame
        canvas.reset()
        canvas.provisional = true
        canvas.testLabel = "Test 1 of 3"
        canvas.guide = CalibrationPath.center.point
        canvas.message = "Look at the Center circle"
        canvas.submessage = "Finding your eyes \u{00B7} starts automatically"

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

        let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func tick() {
        guard !finished else { return }
        let now = Date()
        let dt = min(0.1, max(0, now.timeIntervalSince(lastTickAt)))
        lastTickAt = now
        let elapsed = now.timeIntervalSince(stageStartedAt)

        switch stage {
        case .waitingForEyes:
            if eyesSeen {
                stage = .centerSettle
                stageStartedAt = now
                canvas.testLabel = "Test 1 of 3"
                canvas.guide = CalibrationPath.center.point
                canvas.message = "Look straight at the Center circle"
                canvas.submessage = "Keep your head facing the screen \u{00B7} starts automatically"
                canvas.note = nil
            } else {
                canvas.note = elapsed > 4.5
                    ? "Sit in front of the camera with good light"
                    : "Looking for your eyes\u{2026}"
            }

        case .centerSettle:
            let p = min(1, elapsed / centerDuration)
            canvas.dwellFraction = p
            canvas.progress = 0.03 * p
            if elapsed >= centerDuration * 0.70, !centerLocked {
                centerLocked = true
                tracker.lockCenterFromRecent()
            }
            if elapsed >= centerDuration {
                canvas.dwellFraction = 0
                stage = .eyeRoll
                stageStartedAt = now
                canvas.showRing = true
                canvas.testLabel = "Test 1 of 3"
                canvas.message = "Slowly roll your eyes all the way around"
                canvas.submessage = "Keep your head still \u{00B7} push your pupils deeply to every edge"
                tracker.setRollingEnvelope(true)
            }

        case .eyeRoll:
            let p = min(1, elapsed / rollDuration)
            let pt = CalibrationPath.ringPoint(atProgress: p)
            canvas.guide = pt
            canvas.progress = 0.03 + 0.30 * p
            tracker.setGuide(pt)
            if p >= 1.0 {
                tracker.setRollingEnvelope(false)
                canvas.showRing = false
                canvas.showTargets = true
                enterCompassStep(0)
            }

        case .compassReach(let idx):
            let targets = CalibrationPath.targets
            guard idx < targets.count else { startRectangleTest(); return }
            guard !confirmingCircle else { break }

            let target = targets[idx]
            let reachedNow = isGazeInTargetZone(target.point, elapsed: elapsed)
            if reachedNow {
                reachHold = min(reachHoldRequired, reachHold + dt)
                canvas.note = "Hold steady\u{2026}"
            } else {
                reachHold = max(0, reachHold - dt * 0.6)
                canvas.note = elapsed > 4.5
                    ? "Look directly at \(target.name) (or press Space to record)"
                    : nil
            }

            let frac = reachHold / reachHoldRequired
            canvas.dwellFraction = frac
            canvas.progress = 0.33 + 0.34 * ((Double(idx) + frac) / Double(targets.count))

            if reachHold >= reachHoldRequired {
                commitCompassTarget(idx)
            }

        case .rectangleTrace:
            let p = min(1, elapsed / rectangleDuration)
            let pt = CalibrationPath.rectanglePoint(at: elapsed, duration: rectangleDuration)
            canvas.guide = pt
            canvas.progress = 0.67 + 0.33 * p
            tracker.setGuide(pt)
            if p >= 1.0 {
                tracker.setStreaming(false)
                finish()
            }
        }

        canvas.needsDisplay = true
    }

    private func isGazeInTargetZone(_ target: CGPoint, elapsed: TimeInterval) -> Bool {
        guard canvas.faceFound, let gaze = canvas.gaze else { return false }
        let dx = Double(gaze.x - target.x)
        let dy = Double(gaze.y - target.y)
        let dist = hypot(dx, dy)
        let radius = elapsed > 4.0 ? 0.30 : 0.24
        guard dist <= radius else { return false }

        // Ensure gaze actually crossed onto the target's side of the screen
        // so Center gaze never accidentally ticks off an edge circle.
        if target.x > 0.75 && gaze.x < 0.58 { return false }
        if target.x < 0.25 && gaze.x > 0.42 { return false }
        if target.y > 0.75 && gaze.y < 0.58 { return false }
        if target.y < 0.25 && gaze.y > 0.42 { return false }
        return true
    }

    private func commitCompassTarget(_ idx: Int) {
        let targets = CalibrationPath.targets
        guard idx < targets.count, !confirmingCircle else { return }
        confirmingCircle = true
        canvas.targetReached = true
        canvas.dwellFraction = 1
        canvas.note = "Reached"
        canvas.needsDisplay = true

        let target = targets[idx]
        tracker.captureTarget(target.point, isCenter: target.name == "Center") { [weak self] _ in
            guard let self, !self.finished else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { [weak self] in
                guard let self, !self.finished else { return }
                self.confirmingCircle = false
                self.canvas.targetReached = false
                if idx + 1 < targets.count {
                    self.enterCompassStep(idx + 1)
                } else {
                    self.startRectangleTest()
                }
            }
        }
    }

    private func manualReachFallback() {
        guard !finished, case .compassReach(let idx) = stage, !confirmingCircle else { return }
        commitCompassTarget(idx)
    }

    private func enterCompassStep(_ idx: Int) {
        let targets = CalibrationPath.targets
        let target = targets[idx]
        stage = .compassReach(idx)
        stageStartedAt = Date()
        reachHold = 0
        confirmingCircle = false
        canvas.targetReached = false
        canvas.activeIndex = idx
        canvas.completedCount = idx
        canvas.dwellFraction = 0
        canvas.guide = target.point
        canvas.testLabel = "Test 2 of 3"
        canvas.message = "Look at \(target.name)"
        canvas.submessage = "Circle \(idx + 1) of \(targets.count) \u{00B7} turns green when your gaze reaches it"
        canvas.note = nil
    }

    private func startRectangleTest() {
        stage = .rectangleTrace
        stageStartedAt = Date()
        canvas.showTargets = false
        canvas.activeIndex = nil
        canvas.completedCount = CalibrationPath.targets.count
        canvas.showRectangle = true
        canvas.dwellFraction = 0
        canvas.targetReached = false
        canvas.testLabel = "Test 3 of 3"
        canvas.message = "Follow the dot slowly along the rectangle"
        canvas.submessage = "Corner to corner \u{00B7} keep your head still \u{00B7} esc to cancel"
        canvas.note = nil
        canvas.guide = CalibrationPath.rectanglePoint(at: 0, duration: rectangleDuration)
        tracker.setGuide(canvas.guide ?? CGPoint(x: 0.03, y: 0.03))
        tracker.setStreaming(true)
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

        let percent = Int((result.rms * 100).rounded())

        canvas.showRing = false
        canvas.showTargets = false
        canvas.showRectangle = false
        canvas.activeIndex = nil
        canvas.completedCount = CalibrationPath.targets.count
        canvas.dwellFraction = 0
        canvas.targetReached = false
        canvas.guide = nil
        canvas.note = nil
        canvas.debugFrame = nil
        canvas.provisional = false
        canvas.progress = 1
        canvas.testLabel = nil
        canvas.submessage = nil
        if result.ok {
            canvas.message = "Calibrated locally \u{00B7} \(percent)% average error"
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
        timer?.invalidate()
        timer = nil
        tracker.stop()
        tracker.onGaze = nil
        tracker.onDebug = nil
        canvas.debugFrame = nil
        window.orderOut(nil)
        onCancel?()
        if let parent = self.parentWindow {
            parent.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}
