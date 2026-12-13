import AppKit

/// Single-test calibration (Eye Tracking v3):
///   20 gaze-verified circles — the centre first, then the 8 compass edges and
///   corners, then 11 random points across all 4 screen quarters. Each circle
///   turns green when your gaze reaches it.
enum CalibrationPath {
    struct Target {
        let name: String
        let point: CGPoint
    }

    static let center = Target(name: "Center", point: CGPoint(x: 0.50, y: 0.50))

    /// 9 anchors (first half of the test): the centre straight ahead, then the
    /// 8 compass edges and corners.
    static let targets: [Target] = [
        Target(name: "Center",                    point: CGPoint(x: 0.50, y: 0.50)),
        Target(name: "Top Center \u{00B7} North",        point: CGPoint(x: 0.50, y: 0.05)),
        Target(name: "Top Right \u{00B7} North-East",    point: CGPoint(x: 0.95, y: 0.05)),
        Target(name: "Right \u{00B7} East",              point: CGPoint(x: 0.95, y: 0.50)),
        Target(name: "Bottom Right \u{00B7} South-East", point: CGPoint(x: 0.95, y: 0.95)),
        Target(name: "Bottom Center \u{00B7} South",     point: CGPoint(x: 0.50, y: 0.95)),
        Target(name: "Bottom Left \u{00B7} South-West",  point: CGPoint(x: 0.05, y: 0.95)),
        Target(name: "Left \u{00B7} West",               point: CGPoint(x: 0.05, y: 0.50)),
        Target(name: "Top Left \u{00B7} North-West",     point: CGPoint(x: 0.05, y: 0.05))
    ]

    /// Builds the 20 targets for the test: centre + 8 compass targets first,
    /// followed by 11 random positions across all four screen quarters.
    static func buildTwentyTargets() -> [Target] {
        func rand(_ lo: CGFloat, _ hi: CGFloat) -> CGFloat {
            CGFloat.random(in: lo...hi)
        }

        // 3 in Top-Left, 3 in Top-Right, 3 in Bottom-Right, 2 in Bottom-Left = 11.
        // Every quarter uses the same distance from the centre: a ring right
        // next to the centre moves the pupil so little that the tracker
        // cannot tell where the user is looking.
        var quadrantPoints: [Target] = [
            Target(name: "Upper-Left Zone",  point: CGPoint(x: rand(0.14, 0.43), y: rand(0.14, 0.43))),
            Target(name: "Upper-Left Zone",  point: CGPoint(x: rand(0.14, 0.43), y: rand(0.14, 0.43))),
            Target(name: "Upper-Left Zone",  point: CGPoint(x: rand(0.14, 0.43), y: rand(0.14, 0.43))),
            Target(name: "Upper-Right Zone", point: CGPoint(x: rand(0.57, 0.86), y: rand(0.14, 0.43))),
            Target(name: "Upper-Right Zone", point: CGPoint(x: rand(0.57, 0.86), y: rand(0.14, 0.43))),
            Target(name: "Upper-Right Zone", point: CGPoint(x: rand(0.57, 0.86), y: rand(0.14, 0.43))),
            Target(name: "Lower-Right Zone", point: CGPoint(x: rand(0.57, 0.86), y: rand(0.57, 0.86))),
            Target(name: "Lower-Right Zone", point: CGPoint(x: rand(0.57, 0.86), y: rand(0.57, 0.86))),
            Target(name: "Lower-Right Zone", point: CGPoint(x: rand(0.57, 0.86), y: rand(0.57, 0.86))),
            Target(name: "Lower-Left Zone",  point: CGPoint(x: rand(0.14, 0.43), y: rand(0.57, 0.86))),
            Target(name: "Lower-Left Zone",  point: CGPoint(x: rand(0.14, 0.43), y: rand(0.57, 0.86)))
        ]
        quadrantPoints.shuffle()
        return targets + quadrantPoints
    }
}

final class CalibrationCanvas: NSView {

    var showTargets = false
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
    var actionHint: String?
    var note: String?
    var stats: String?
    var provisional = false
    var progress: Double = 0
    var trail: [CGPoint] = []
    var debugFrame: GazeDebugFrame?
    var showDebugPreview = GazeDebugFrame.defaultVisible

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }

    func reset() {
        showTargets = false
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
        actionHint = nil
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
        // Short comet tail (~1 s) so it helps verify motion without cluttering
        // targets on screen.
        if trail.count > 20 { trail.removeFirst(trail.count - 20) }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.white.setFill()
        bounds.fill()

        drawTargets()
        drawDebugPreview()
        drawTrail()
        drawGaze()
        drawGuideDot()
        drawChrome()
    }

    private func place(_ p: CGPoint) -> CGPoint {
        CGPoint(x: p.x * bounds.width, y: p.y * bounds.height)
    }

    private func drawTargets() {
        guard showTargets else { return }
        let accent = NSColor(calibratedRed: 0.18, green: 0.37, blue: 0.31, alpha: 1)
        // Show the 9 compass anchors while in 0..<9; during 9..<20 show completed
        // pins quietly so the screen stays calm.
        let showUpcoming = (activeIndex ?? 0) < 9
        for (idx, t) in targets.enumerated() {
            if idx == activeIndex { continue }
            let isDone = idx < completedCount
            if !isDone && (!showUpcoming || idx >= 9) { continue }

            let c = place(t.point)
            let radius: CGFloat = isDone ? 10 : 14
            let ring = NSBezierPath(ovalIn: NSRect(x: c.x - radius, y: c.y - radius,
                                                   width: radius * 2, height: radius * 2))
            ring.lineWidth = isDone ? 1.4 : 1
            (isDone ? accent.withAlphaComponent(0.55) : NSColor(calibratedWhite: 0.88, alpha: 1)).setStroke()
            ring.stroke()

            if isDone {
                accent.withAlphaComponent(0.16).setFill()
                ring.fill()
                accent.withAlphaComponent(0.85).setFill()
                NSBezierPath(ovalIn: NSRect(x: c.x - 3, y: c.y - 3, width: 6, height: 6)).fill()
            }
        }
    }

    private func drawTrail() {
        guard trail.count > 1 else { return }
        let accent = NSColor(calibratedRed: 0.18, green: 0.37, blue: 0.31, alpha: 1)
        let n = trail.count
        for i in 1..<n {
            let t = Double(i) / Double(n - 1)
            let seg = NSBezierPath()
            seg.lineWidth = 1.4
            seg.lineCapStyle = .round
            seg.move(to: place(trail[i - 1]))
            seg.line(to: place(trail[i]))
            accent.withAlphaComponent(0.03 + 0.27 * t * t).setStroke()
            seg.stroke()
        }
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

    /// Build-time live camera & landmark view (press P to toggle), tucked at the
    /// bottom-left corner so it stays clear of targets.
    private func drawDebugPreview() {
        guard showDebugPreview, let frame = debugFrame,
              frame.size.width > 0, frame.size.height > 0 else { return }

        let cardW: CGFloat = 204
        let videoH = cardW * (frame.size.height / frame.size.width)
        let footerH: CGFloat = 66
        let cardH = videoH + footerH
        let cardX: CGFloat = 22
        let cardY = bounds.height - cardH - 54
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

        // Where the eyes are pointing right now, from each pupil.
        if let gaze {
            for pupil in [frame.leftPupil, frame.rightPupil].compactMap({ $0 }) {
                PreviewRay.strokeRay(from: mapPoint(pupil), gaze: gaze)
            }
        }

        for (pupil, ring) in [(frame.leftPupil, frame.leftIris),
                              (frame.rightPupil, frame.rightIris)] {
            guard let pupil, let ring else { continue }
            let oval = NSBezierPath(ovalIn: mapRect(
                CGRect(x: pupil.x - ring.rx, y: pupil.y - ring.ry,
                       width: ring.rx * 2, height: ring.ry * 2)))
            oval.lineWidth = 1
            oval.setLineDash([3, 2], count: 2, phase: 0)
            NSColor.white.withAlphaComponent(0.55).setStroke()
            oval.stroke()
        }

        let stripY = videoRect.maxY + 6
        drawEyeCrop(frame.rightCropImage, at: NSPoint(x: cardRect.minX + 8, y: stripY), label: "R")
        drawEyeCrop(frame.leftCropImage, at: NSPoint(x: cardRect.minX + 92, y: stripY), label: "L")

        let info = String(format: "open %.2f\nP hide", frame.openness)
        let infoAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 9.5, weight: .regular),
            .foregroundColor: NSColor.white.withAlphaComponent(0.75)
        ]
        (info as NSString).draw(at: NSPoint(x: cardRect.minX + 168, y: stripY + 10),
                                withAttributes: infoAttrs)

        NSColor.black.withAlphaComponent(0.22).setStroke()
        bg.lineWidth = 1
        bg.stroke()
    }

    /// One eye at real camera resolution, larger than the 6×4 model summary.
    /// If the crop is missing the box stays as a dark placeholder, so the
    /// layout does not jump.
    private func drawEyeCrop(_ image: CGImage?, at origin: NSPoint, label: String) {
        let height: CGFloat = 54
        let width: CGFloat = 74
        let box = NSRect(x: origin.x, y: origin.y, width: width, height: height)

        NSColor(calibratedWhite: 0.16, alpha: 1).setFill()
        NSBezierPath(roundedRect: box, xRadius: 5, yRadius: 5).fill()

        if let image, let ctx = NSGraphicsContext.current?.cgContext {
            // Mirror it like the video beside it, and keep the eye's aspect.
            let fit = min(box.width / CGFloat(image.width), box.height / CGFloat(image.height))
            let w = CGFloat(image.width) * fit
            let h = CGFloat(image.height) * fit
            let target = NSRect(x: box.midX - w / 2, y: box.midY - h / 2, width: w, height: h)
            ctx.saveGState()
            NSBezierPath(roundedRect: box, xRadius: 5, yRadius: 5).addClip()
            ctx.translateBy(x: target.maxX, y: target.maxY)
            ctx.scaleBy(x: -1, y: -1)
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(origin: .zero, size: target.size))
            ctx.restoreGState()
        }

        NSColor.white.withAlphaComponent(0.25).setStroke()
        NSBezierPath(roundedRect: box, xRadius: 5, yRadius: 5).stroke()

        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 8.5, weight: .medium),
            .foregroundColor: NSColor.white.withAlphaComponent(0.75)
        ]
        (label as NSString).draw(at: NSPoint(x: origin.x + 4, y: origin.y + 2),
                                 withAttributes: attrs)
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
            .font: NSFont.systemFont(ofSize: 13.5, weight: .regular),
            .foregroundColor: NSColor(calibratedWhite: 0.42, alpha: 1),
            .paragraphStyle: paragraph
        ]
        let actionAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor(calibratedRed: 0.18, green: 0.37, blue: 0.31, alpha: 1),
            .paragraphStyle: paragraph
        ]

        if let message {
            let y = guide != nil ? bounds.height * 0.23 : bounds.midY - 72
            if let testLabel {
                let badgeRect = NSRect(x: 0, y: y - 24, width: bounds.width, height: 18)
                (testLabel as NSString).draw(in: badgeRect, withAttributes: labelAttrs)
            }

            let titleRect = NSRect(x: 40, y: y, width: bounds.width - 80, height: 32)
            (message as NSString).draw(in: titleRect, withAttributes: titleAttrs)

            let sub = submessage ?? "esc to cancel"
            let boxW = min(640, bounds.width - 120)
            let hintRect = NSRect(x: (bounds.width - boxW) / 2, y: y + 36, width: boxW, height: 52)
            (sub as NSString).draw(in: hintRect, withAttributes: subtitleAttrs)

            if let actionHint {
                let actRect = NSRect(x: 40, y: y + 92, width: bounds.width - 80, height: 22)
                (actionHint as NSString).draw(in: actRect, withAttributes: actionAttrs)
            }
        }

        let hint = note ?? (!faceFound ? "Looking for your eyes\u{2026}"
                          : (provisional ? "Hollow ring = live estimate  \u{00B7}  solid dot = calibrated" : nil))
        if let hint {
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular),
                .foregroundColor: NSColor(calibratedWhite: 0.55, alpha: 1)
            ]
            (hint as NSString).draw(at: NSPoint(x: 64, y: bounds.height - 34),
                                    withAttributes: attributes)
        }

        if let stats {
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedSystemFont(ofSize: 10, weight: .regular),
                .foregroundColor: NSColor(calibratedWhite: 0.62, alpha: 1)
            ]
            (stats as NSString).draw(at: NSPoint(x: 64, y: 20), withAttributes: attributes)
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
        case waitingEnter
        case targetReach(Int)
    }

    private let window: CalibrationWindow
    private let canvas: CalibrationCanvas
    private let tracker = GazeTracker()

    private var stage: Stage = .waitingEnter
    private var timer: Timer?
    private var stageStartedAt = Date()
    private var lastTickAt = Date()

    private let reachHoldRequired: TimeInterval = 0.45

    private var test2Targets: [CalibrationPath.Target] = []
    private var reachHold: TimeInterval = 0
    private var confirmingCircle = false

    private var finished = false
    private var onFinish: ((Int, Double) -> Void)?
    private var onCancel: (() -> Void)?
    private var onError: ((String) -> Void)?
    /// Mirrors what the camera is reading to the floating preview panel, so a
    /// second capture session never fights the calibration one for the camera.
    var onPreviewFrame: ((GazeDebugFrame) -> Void)?
    var onPreviewGaze: ((CGPoint?, Bool) -> Void)?
    var onPreviewStats: ((String) -> Void)?
    private var parentWindow: NSWindow?
    private var eyesSeen = false
    private var seenTotal = 0
    private var lastPupil: CGPoint?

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
        window.onConfirm = { [weak self] in self?.handleEnterOrSpace() }
        window.onTogglePreview = { [weak self] in
            guard let self else { return }
            self.canvas.showDebugPreview.toggle()
            self.tracker.captureDebugFrames = self.canvas.showDebugPreview
            if !self.canvas.showDebugPreview { self.canvas.debugFrame = nil }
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

        test2Targets = CalibrationPath.buildTwentyTargets()
        stage = .waitingEnter
        stageStartedAt = Date()
        lastTickAt = Date()
        reachHold = 0
        confirmingCircle = false
        finished = false
        eyesSeen = false
        seenTotal = 0
        timer?.invalidate()
        timer = nil

        canvas.frame = screen.frame
        canvas.reset()
        canvas.showDebugPreview = true
        tracker.captureDebugFrames = true
        canvas.targets = test2Targets
        canvas.provisional = true
        canvas.testLabel = "Calibration"
        canvas.guide = CalibrationPath.center.point
        canvas.message = "Look straight at the centre of the screen"
        canvas.submessage = "Keep your head still, facing the camera. 20 dots will appear on the edges, corners and across the screen \u{2014} just look at each one until it turns green. Press P to hide or show the camera view."
        canvas.actionHint = "Press Enter to start"

        window.setFrame(screen.frame, display: true)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        tracker.beginCollecting()

        tracker.onGaze = { [weak self] point, found, provisional in
            guard let self, !self.finished else { return }
            self.onPreviewGaze?(point, found)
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
            self.onPreviewStats?(String(format: "%.0f/s", Double(total) * 2))
            self.canvas.needsDisplay = true
        }

        // Raw pupil travel, so a short-travel user can see how far the eyes
        // actually moved on the last ring.
        tracker.onRawPupil = { [weak self] pupil in
            guard let self else { return }
            self.lastPupil = pupil
        }

        tracker.onDebug = { [weak self] snapshot in
            guard let self else { return }
            self.canvas.debugFrame = snapshot
            self.onPreviewFrame?(snapshot)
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
        case .waitingEnter:
            if eyesSeen {
                canvas.note = nil
            } else {
                canvas.note = elapsed > 4.5
                    ? "Sit in front of the camera with good light"
                    : "Looking for your eyes\u{2026}"
            }

        case .targetReach(let idx):
            guard idx < test2Targets.count else { finish(); return }
            guard !confirmingCircle else { break }

            let target = test2Targets[idx]
            let reachedNow = isGazeInTargetZone(target.point, elapsed: elapsed)
            if reachedNow {
                reachHold = min(reachHoldRequired, reachHold + dt)
                canvas.note = tracker.isSaturated(toward: target.point)
                    ? "As far as I can see — hold still"
                    : "Hold steady\u{2026}"
            } else {
                reachHold = max(0, reachHold - dt * 0.6)
                canvas.note = elapsed > 4.5
                    ? "Look at \(target.name) (or press Space if stuck)"
                    : nil
            }

            let frac = reachHold / reachHoldRequired
            canvas.dwellFraction = frac
            canvas.progress = ((Double(idx) + frac) / Double(test2Targets.count))
            if let pupil = lastPupil {
                canvas.stats = String(format: "pupil %+.3f, %+.3f  \u{00B7}  ring %d of %d",
                                      pupil.x - 0.5, pupil.y - 0.5, idx + 1, test2Targets.count)
            }

            if reachHold >= reachHoldRequired {
                commitTarget(idx)
            }
        }

        canvas.needsDisplay = true
    }

    private func isGazeInTargetZone(_ target: CGPoint, elapsed: TimeInterval) -> Bool {
        guard canvas.faceFound, let gaze = canvas.gaze else { return false }

        // The eye can only travel so far. When the eyes are already at their
        // physical limit toward this target, the ring counts as reached even
        // though the mapped dot cannot get there — otherwise an unreachable
        // corner would trap the whole test.
        if tracker.isSaturated(toward: target) { return true }

        let dx = Double(gaze.x - target.x)
        let dy = Double(gaze.y - target.y)
        let dist = hypot(dx, dy)
        let isCorner = abs(Double(target.x) - 0.5) > 0.3 && abs(Double(target.y) - 0.5) > 0.3
        let baseRadius = isCorner ? 0.31 : 0.24
        let radius = elapsed > 3.5 ? baseRadius + 0.07 : baseRadius
        guard dist <= radius else { return false }

        if target.x > 0.75 && gaze.x < 0.54 { return false }
        if target.x < 0.25 && gaze.x > 0.46 { return false }
        if target.y > 0.75 && gaze.y < 0.54 { return false }
        if target.y < 0.25 && gaze.y > 0.46 { return false }
        return true
    }

    private func commitTarget(_ idx: Int) {
        guard idx < test2Targets.count, !confirmingCircle else { return }
        confirmingCircle = true
        // Hit confirmation for whoever is watching the screen.
        Chime.shared.strike()
        canvas.targetReached = true
        canvas.dwellFraction = 1
        canvas.note = "Reached"
        canvas.needsDisplay = true

        let target = test2Targets[idx]
        tracker.captureTarget(target.point, isCenter: target.name == "Center") { [weak self] _, recorded in
            guard let self, !self.finished else { return }
            if !recorded {
                // The eyes were not pointing at this target, so the samples are
                // dropped rather than labelled with a target they never saw.
                self.canvas.note = "Skipped — eyes were not on that one"
                self.canvas.needsDisplay = true
            }
            // Once all 9 outer compass + center targets are collected, refit so
            // the 11 random quadrant targets run with the calibrated edge fit.
            if idx == 8 {
                self.tracker.refitFromCollected()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + (recorded ? 0.20 : 1.30)) { [weak self] in
                guard let self, !self.finished else { return }
                self.confirmingCircle = false
                self.canvas.targetReached = false
                if idx + 1 < self.test2Targets.count {
                    self.enterTargetStep(idx + 1)
                } else {
                    self.finish()
                }
            }
        }
    }

    private func handleEnterOrSpace() {
        guard !finished else { return }
        switch stage {
        case .waitingEnter:
            guard eyesSeen else {
                canvas.note = "No eyes detected yet \u{2014} face the camera with good light"
                canvas.needsDisplay = true
                return
            }
            canvas.trail.removeAll()
            canvas.showTargets = true
            canvas.actionHint = nil
            canvas.testLabel = "Calibration"
            enterTargetStep(0)

        case .targetReach(let idx) where !confirmingCircle:
            commitTarget(idx)

        default:
            break
        }
    }

    private func enterTargetStep(_ idx: Int) {
        let target = test2Targets[idx]
        stage = .targetReach(idx)
        stageStartedAt = Date()
        reachHold = 0
        confirmingCircle = false
        canvas.targetReached = false
        canvas.activeIndex = idx
        canvas.completedCount = idx
        canvas.dwellFraction = 0
        canvas.guide = target.point
        canvas.testLabel = "Calibration"
        canvas.message = "Look at \(target.name)"
        canvas.submessage = "Target \(idx + 1) of \(test2Targets.count) \u{00B7} turns green when your gaze reaches it"
        canvas.actionHint = nil
        canvas.note = nil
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
        tracker.onRawPupil = nil

        let percent = Int((result.rms * 100).rounded())

        canvas.showTargets = false
        canvas.activeIndex = nil
        canvas.completedCount = test2Targets.count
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
        tracker.onRawPupil = nil
        canvas.debugFrame = nil
        window.orderOut(nil)
        onCancel?()
        if let parent = self.parentWindow {
            parent.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}
