import AppKit

/// Two-test calibration (Eye Tracking v2):
///   Test 1 of 2: Center settle + 5 slow free eye revolutions (no dot to chase;
///                measures your eyes' true outmost range)
///   Test 2 of 2: 20 gaze-verified circles (9 edges/corners/center + 11 random
///                points across all 4 screen quarters). Each circle turns green
///                when your gaze reaches it.
enum CalibrationPath {
    struct Target {
        let name: String
        let point: CGPoint
    }

    static let center = Target(name: "Center", point: CGPoint(x: 0.50, y: 0.50))

    /// 9 outer compass & center anchors (first half of Test 2).
    static let targets: [Target] = [
        Target(name: "Top Center · North",        point: CGPoint(x: 0.50, y: 0.05)),
        Target(name: "Top Right · North-East",    point: CGPoint(x: 0.95, y: 0.05)),
        Target(name: "Right · East",              point: CGPoint(x: 0.95, y: 0.50)),
        Target(name: "Bottom Right · South-East", point: CGPoint(x: 0.95, y: 0.95)),
        Target(name: "Bottom Center · South",     point: CGPoint(x: 0.50, y: 0.95)),
        Target(name: "Bottom Left · South-West",  point: CGPoint(x: 0.05, y: 0.95)),
        Target(name: "Left · West",               point: CGPoint(x: 0.05, y: 0.50)),
        Target(name: "Top Left · North-West",     point: CGPoint(x: 0.05, y: 0.05)),
        Target(name: "Center",                    point: CGPoint(x: 0.50, y: 0.50))
    ]

    /// Builds 20 targets for Test 2: the 9 compass targets first, followed by
    /// 11 random positions distributed across all four quarters of the screen.
    static func buildTwentyTargets() -> [Target] {
        func rand(_ lo: CGFloat, _ hi: CGFloat) -> CGFloat {
            CGFloat.random(in: lo...hi)
        }

        // 3 in Top-Left, 3 in Top-Right, 3 in Bottom-Right, 2 in Bottom-Left = 11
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
            Target(name: "Lower-Left Zone",  point: CGPoint(x: rand(0.18, 0.45), y: rand(0.55, 0.82))),
            Target(name: "Lower-Left Zone",  point: CGPoint(x: rand(0.18, 0.45), y: rand(0.55, 0.82)))
        ]
        quadrantPoints.shuffle()
        return targets + quadrantPoints
    }
}

final class CalibrationCanvas: NSView {

    var showRollCounter = false
    var rollProgress: Double = 0
    var rollRoundsDone = 0
    var rollVisitedCorners: Set<Int> = []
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
        showRollCounter = false
        rollProgress = 0
        rollRoundsDone = 0
        rollVisitedCorners = []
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
        // targets in Test 2.
        if trail.count > 20 { trail.removeFirst(trail.count - 20) }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.white.setFill()
        bounds.fill()

        drawCenterRollDial()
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

    /// Test 1 visual: outer bezel rectangle connecting the 4 screen corners
    /// (which turn green as your eyes visit them) plus the center round counter
    /// (`0/5` → `5/5`) driven by actual completed 4-corner rounds, not a timer.
    private func drawCenterRollDial() {
        guard showRollCounter else { return }
        let accent = NSColor(calibratedRed: 0.18, green: 0.37, blue: 0.31, alpha: 1)

        // Outer screen-bezel track along the 4 corners.
        let m: CGFloat = 0.025
        let corners = [
            CGPoint(x: m, y: m),
            CGPoint(x: 1 - m, y: m),
            CGPoint(x: 1 - m, y: 1 - m),
            CGPoint(x: m, y: 1 - m)
        ]
        let tl = place(corners[0])
        let br = place(corners[2])
        let bezel = NSBezierPath(rect: NSRect(x: tl.x, y: tl.y,
                                              width: br.x - tl.x, height: br.y - tl.y))
        bezel.lineWidth = 1.2
        NSColor(calibratedWhite: 0.88, alpha: 1).setStroke()
        bezel.stroke()

        for (idx, pt) in corners.enumerated() {
            let p = place(pt)
            let visited = rollVisitedCorners.contains(idx)
            let r: CGFloat = visited ? 14 : 11
            let ring = NSBezierPath(ovalIn: NSRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
            ring.lineWidth = visited ? 2.0 : 1.2
            (visited ? accent : NSColor(calibratedWhite: 0.72, alpha: 1)).setStroke()
            if visited {
                accent.withAlphaComponent(0.20).setFill()
                ring.fill()
            }
            ring.stroke()
            (visited ? accent : NSColor(calibratedWhite: 0.72, alpha: 1)).setFill()
            NSBezierPath(ovalIn: NSRect(x: p.x - 3.5, y: p.y - 3.5, width: 7, height: 7)).fill()
        }

        // Center round counter (0/5 .. 5/5).
        let c = place(CGPoint(x: 0.5, y: 0.5))
        let r: CGFloat = 34
        let track = NSBezierPath(ovalIn: NSRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
        track.lineWidth = 1.5
        NSColor(calibratedWhite: 0.88, alpha: 1).setStroke()
        track.stroke()

        let frac = min(1.0, (Double(rollRoundsDone) + Double(rollVisitedCorners.count) * 0.25) / 5.0)
        if frac > 0.01 {
            let arc = NSBezierPath()
            arc.lineWidth = 2.6
            arc.lineCapStyle = .round
            let startDeg: CGFloat = -90
            let endDeg = startDeg + CGFloat(frac) * 360
            arc.appendArc(withCenter: c, radius: r, startAngle: startDeg, endAngle: endDeg, clockwise: false)
            accent.withAlphaComponent(0.85).setStroke()
            arc.stroke()
        }

        let pStyle = NSMutableParagraphStyle()
        pStyle.alignment = .center
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor(calibratedWhite: 0.30, alpha: 1),
            .paragraphStyle: pStyle
        ]
        ("\(rollRoundsDone)/5" as NSString).draw(in: NSRect(x: c.x - r, y: c.y - 8, width: r * 2, height: 18),
                                                 withAttributes: attrs)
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
        let footerH: CGFloat = 42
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

        let stripY = videoRect.maxY + 7
        drawMiniPatch(frame.rightPatch, at: NSPoint(x: cardRect.minX + 8, y: stripY), label: "R")
        drawMiniPatch(frame.leftPatch, at: NSPoint(x: cardRect.minX + 64, y: stripY), label: "L")

        let info = String(format: "open %.2f\nP hide", frame.openness)
        let infoAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 9.5, weight: .regular),
            .foregroundColor: NSColor.white.withAlphaComponent(0.75)
        ]
        (info as NSString).draw(at: NSPoint(x: cardRect.minX + 122, y: stripY + 2),
                                withAttributes: infoAttrs)

        NSColor.black.withAlphaComponent(0.22).setStroke()
        bg.lineWidth = 1
        bg.stroke()
    }

    private func drawMiniPatch(_ patch: [Double]?, at origin: NSPoint, label: String) {
        let cellW: CGFloat = 8.0
        let cellH: CGFloat = 6.0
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
            let y = showRollCounter ? bounds.height * 0.27 : (guide != nil ? bounds.height * 0.23 : bounds.midY - 72)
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
        case waitingEnterTest1
        case centerSettle
        case freeEyeRoll
        case waitingEnterTest2
        case targetReach(Int)
    }

    private let window: CalibrationWindow
    private let canvas: CalibrationCanvas
    private let tracker = GazeTracker()

    private var stage: Stage = .waitingEnterTest1
    private var timer: Timer?
    private var stageStartedAt = Date()
    private var lastTickAt = Date()

    private let centerDuration: TimeInterval = 1.2
    private let requiredCornerRounds = 5
    private let reachHoldRequired: TimeInterval = 0.45

    private var test2Targets: [CalibrationPath.Target] = []
    private var centerLocked = false
    private var cornerRoundsDone = 0
    private var visitedCorners: Set<Int> = []
    private var roundStartedAt = Date()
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
        stage = .waitingEnterTest1
        stageStartedAt = Date()
        lastTickAt = Date()
        centerLocked = false
        cornerRoundsDone = 0
        visitedCorners = []
        roundStartedAt = Date()
        reachHold = 0
        confirmingCircle = false
        finished = false
        eyesSeen = false
        seenTotal = 0
        timer?.invalidate()
        timer = nil

        canvas.frame = screen.frame
        canvas.reset()
        canvas.showDebugPreview = GazeDebugFrame.defaultVisible
        tracker.captureDebugFrames = canvas.showDebugPreview
        canvas.targets = test2Targets
        canvas.provisional = true
        canvas.testLabel = "Test 1 of 2"
        canvas.guide = CalibrationPath.center.point
        canvas.message = "Trace all 4 corners of your screen \u{00B7} 5 times"
        canvas.submessage = "Keep your head still, facing the camera. Look along all 4 corners of the MacBook screen (Top-Left \u{2192} Top-Right \u{2192} Bottom-Right \u{2192} Bottom-Left). A round only counts when your eyes visit all 4 corners."
        canvas.actionHint = "Look at the Center dot and press Enter to start"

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

        tracker.onRawCorner = { [weak self] corner in
            guard let self, !self.finished, case .freeEyeRoll = self.stage,
                  let corner else { return }
            if !self.visitedCorners.contains(corner) {
                self.visitedCorners.insert(corner)
                self.canvas.rollVisitedCorners = self.visitedCorners
                if self.visitedCorners.count == 4 {
                    self.cornerRoundsDone += 1
                    self.canvas.rollRoundsDone = self.cornerRoundsDone
                    self.visitedCorners.removeAll()
                    self.canvas.rollVisitedCorners = []
                    self.roundStartedAt = Date()
                    self.canvas.progress = 0.04 + 0.36 * (Double(self.cornerRoundsDone) / Double(self.requiredCornerRounds))
                    if self.cornerRoundsDone >= self.requiredCornerRounds {
                        self.finishTest1()
                    }
                }
                self.canvas.needsDisplay = true
            }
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
        case .waitingEnterTest1:
            if eyesSeen {
                canvas.note = nil
            } else {
                canvas.note = elapsed > 4.5
                    ? "Sit in front of the camera with good light"
                    : "Looking for your eyes\u{2026}"
            }

        case .centerSettle:
            let p = min(1, elapsed / centerDuration)
            canvas.dwellFraction = p
            canvas.progress = 0.04 * p
            if elapsed >= centerDuration * 0.65, !centerLocked {
                centerLocked = true
                tracker.lockCenterFromRecent()
            }
            if elapsed >= centerDuration {
                canvas.dwellFraction = 0
                canvas.guide = nil
                canvas.actionHint = nil
                canvas.showRollCounter = true
                canvas.rollRoundsDone = 0
                canvas.rollVisitedCorners = []
                cornerRoundsDone = 0
                visitedCorners = []
                roundStartedAt = now
                stage = .freeEyeRoll
                stageStartedAt = now
                canvas.testLabel = "Test 1 of 2"
                canvas.message = "Look at all 4 corners of the screen \u{00B7} 5 rounds"
                canvas.submessage = "Keep your head still. Visit Top-Left, Top-Right, Bottom-Right, and Bottom-Left along the screen edges \u{2014} each full round counts once."
                tracker.setRollingEnvelope(true)
            }

        case .freeEyeRoll:
            let roundElapsed = now.timeIntervalSince(roundStartedAt)
            if roundElapsed > 10.0 {
                canvas.note = "Look at all 4 corners (\(visitedCorners.count)/4) \u{2014} or press Space to count round"
            } else {
                canvas.note = "Round \(min(requiredCornerRounds, cornerRoundsDone + 1)) of \(requiredCornerRounds) \u{00B7} \(visitedCorners.count)/4 corners hit"
            }

        case .waitingEnterTest2:
            break

        case .targetReach(let idx):
            guard idx < test2Targets.count else { finish(); return }
            guard !confirmingCircle else { break }

            let target = test2Targets[idx]
            let reachedNow = isGazeInTargetZone(target.point, elapsed: elapsed)
            if reachedNow {
                reachHold = min(reachHoldRequired, reachHold + dt)
                canvas.note = "Hold steady\u{2026}"
            } else {
                reachHold = max(0, reachHold - dt * 0.6)
                canvas.note = elapsed > 4.5
                    ? "Look at \(target.name) (or press Space if stuck)"
                    : nil
            }

            let frac = reachHold / reachHoldRequired
            canvas.dwellFraction = frac
            canvas.progress = 0.40 + 0.60 * ((Double(idx) + frac) / Double(test2Targets.count))

            if reachHold >= reachHoldRequired {
                commitTarget(idx)
            }
        }

        canvas.needsDisplay = true
    }

    private func isGazeInTargetZone(_ target: CGPoint, elapsed: TimeInterval) -> Bool {
        guard canvas.faceFound, let gaze = canvas.gaze else { return false }
        let dx = Double(gaze.x - target.x)
        let dy = Double(gaze.y - target.y)
        let dist = hypot(dx, dy)
        let isCorner = abs(Double(target.x) - 0.5) > 0.3 && abs(Double(target.y) - 0.5) > 0.3
        let baseRadius = isCorner ? 0.27 : 0.21
        let radius = elapsed > 3.5 ? baseRadius + 0.06 : baseRadius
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
        canvas.targetReached = true
        canvas.dwellFraction = 1
        canvas.note = "Reached"
        canvas.needsDisplay = true

        let target = test2Targets[idx]
        tracker.captureTarget(target.point, isCenter: target.name == "Center") { [weak self] _ in
            guard let self, !self.finished else { return }
            // Once all 9 outer compass + center targets are collected, refit so
            // the 11 random quadrant targets run with the calibrated edge fit.
            if idx == 8 {
                self.tracker.refitFromCollected()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.20) { [weak self] in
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
        case .waitingEnterTest1:
            guard eyesSeen else {
                canvas.note = "No eyes detected yet \u{2014} face the camera with good light"
                canvas.needsDisplay = true
                return
            }
            stage = .centerSettle
            stageStartedAt = Date()
            canvas.testLabel = "Test 1 of 2"
            canvas.guide = CalibrationPath.center.point
            canvas.message = "Hold steady on the Center dot"
            canvas.submessage = "Locking straight-ahead baseline\u{2026}"
            canvas.actionHint = nil
            canvas.note = nil

        case .freeEyeRoll:
            cornerRoundsDone += 1
            canvas.rollRoundsDone = cornerRoundsDone
            visitedCorners.removeAll()
            canvas.rollVisitedCorners = []
            roundStartedAt = Date()
            canvas.progress = 0.04 + 0.36 * (Double(cornerRoundsDone) / Double(requiredCornerRounds))
            if cornerRoundsDone >= requiredCornerRounds {
                finishTest1()
            }

        case .waitingEnterTest2:
            canvas.trail.removeAll()
            canvas.showTargets = true
            canvas.actionHint = nil
            enterTargetStep(0)

        case .targetReach(let idx) where !confirmingCircle:
            commitTarget(idx)

        default:
            break
        }
    }

    private func finishTest1() {
        tracker.setRollingEnvelope(false)
        canvas.showRollCounter = false
        canvas.rollVisitedCorners = []
        canvas.trail.removeAll()
        canvas.note = nil
        stage = .waitingEnterTest2
        stageStartedAt = Date()
        canvas.testLabel = "Done (5/5) \u{00B7} Test 2 of 2"
        canvas.guide = nil
        canvas.message = "Test 1 done \u{00B7} Ready to try the targets"
        canvas.submessage = "Next, 20 circles will appear around the edges and across the screen. Just look at each circle with your eyes until it turns green."
        canvas.actionHint = "Press Enter to start Test 2"
        canvas.needsDisplay = true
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
        canvas.testLabel = "Test 2 of 2"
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
        tracker.onRawCorner = nil

        let percent = Int((result.rms * 100).rounded())

        canvas.showRollCounter = false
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
        tracker.onRawCorner = nil
        canvas.debugFrame = nil
        window.orderOut(nil)
        onCancel?()
        if let parent = self.parentWindow {
            parent.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}
