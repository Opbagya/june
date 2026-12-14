import AppKit

/// The amber ray drawn from each pupil toward what JUNE currently believes the
/// eye is looking at. It is a readout, not an input: nothing here feeds the
/// model, and the math is a pure function so the direction can be tested.
///
/// The preview is mirrored (it reads like a mirror), and a mirrored reflection
/// looks toward the same side of the room as the person, so a look at the right
/// of the screen points right in the view. Screen y already runs down, which is
/// the view's direction too, because the view is flipped.
enum PreviewRay {

    static let colour = NSColor(calibratedRed: 0.99, green: 0.80, blue: 0.36, alpha: 0.95)

    /// Where the ray ends. Length grows with how far from the centre the gaze
    /// is, so a small look does not draw a line across the whole face, and a
    /// look past the edge does not draw one out of the window.
    static func rayEnd(from origin: CGPoint, gaze: CGPoint) -> CGPoint {
        let dx = gaze.x - 0.5
        let dy = gaze.y - 0.5
        let magnitude = hypot(dx, dy)
        guard magnitude > 0.0001 else { return origin }
        let length = min(38, max(9, 10 + magnitude * 120))
        return CGPoint(x: origin.x + dx / magnitude * length,
                       y: origin.y + dy / magnitude * length)
    }

    static func strokeRay(from origin: CGPoint, gaze: CGPoint) {
        let end = rayEnd(from: origin, gaze: gaze)
        guard end != origin else { return }

        let shaft = NSBezierPath()
        shaft.lineWidth = 1.6
        shaft.lineCapStyle = .round
        shaft.move(to: origin)
        shaft.line(to: end)
        colour.setStroke()
        shaft.stroke()

        let angle = atan2(end.y - origin.y, end.x - origin.x)
        let head: CGFloat = 5.5
        let wings = NSBezierPath()
        wings.lineWidth = 1.6
        wings.lineCapStyle = .round
        for turn in [CGFloat.pi * 0.82, -CGFloat.pi * 0.82] {
            let a = angle + turn
            wings.move(to: end)
            wings.line(to: CGPoint(x: end.x + cos(a) * head,
                                   y: end.y + sin(a) * head))
        }
        wings.stroke()

        colour.setFill()
        NSBezierPath(ovalIn: NSRect(x: end.x - 1.6, y: end.y - 1.6,
                                    width: 3.2, height: 3.2)).fill()
    }
}

/// Shared Light-Mode Blueprint Optical Lab renderer used by both the floating
/// `CameraPreviewPanel` and the calibration canvas preview card.
enum OpticalLabPreview {

    struct Buttons {
        let minimizeRect: NSRect
        let closeRect: NSRect
    }

    private static let shellBg = NSColor(calibratedRed: 0.969, green: 0.976, blue: 0.988, alpha: 0.98)
    private static let panelBg = NSColor(calibratedRed: 0.894, green: 0.918, blue: 0.953, alpha: 1)
    private static let slate = NSColor(calibratedRed: 0.075, green: 0.106, blue: 0.180, alpha: 1)
    private static let muted = NSColor(calibratedRed: 0.392, green: 0.455, blue: 0.545, alpha: 1)
    private static let cobalt = NSColor(calibratedRed: 0.145, green: 0.388, blue: 0.922, alpha: 1) // #2563EB
    private static let sky = NSColor(calibratedRed: 0.231, green: 0.510, blue: 0.965, alpha: 1)    // #3B82F6
    private static let amber = NSColor(calibratedRed: 0.851, green: 0.467, blue: 0.024, alpha: 1)  // #D97706
    private static let rayGold = NSColor(calibratedRed: 0.961, green: 0.725, blue: 0.318, alpha: 1)

    @discardableResult
    static func draw(in card: NSRect,
                     frame: GazeDebugFrame?,
                     gaze: CGPoint?,
                     faceFound: Bool,
                     stats: String,
                     collapsed: Bool,
                     showClose: Bool,
                     footerAction: String? = nil) -> Buttons {
        let shell = NSBezierPath(roundedRect: card, xRadius: 12, yRadius: 12)
        shellBg.setFill()
        shell.fill()
        slate.withAlphaComponent(0.14).setStroke()
        shell.lineWidth = 1
        shell.stroke()

        let dotCol = faceFound ? cobalt : amber
        dotCol.setFill()
        NSBezierPath(ovalIn: NSRect(x: card.minX + 13, y: card.minY + 12, width: 6.5, height: 6.5)).fill()

        let title = collapsed ? "OPTICAL PIPELINE \u{00B7} MINIMISED" : "OPTICAL PIPELINE \u{00B7} 0.9 MP"
        (title as NSString).draw(at: NSPoint(x: card.minX + 25, y: card.minY + 8),
            withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 9.5, weight: .semibold),
                             .foregroundColor: slate])

        let closeRect = showClose
            ? NSRect(x: card.maxX - 30, y: card.minY + 6, width: 20, height: 17)
            : .zero
        let minRect = showClose
            ? NSRect(x: card.maxX - 54, y: card.minY + 6, width: 20, height: 17)
            : NSRect(x: card.maxX - 30, y: card.minY + 6, width: 20, height: 17)

        drawButton(minRect, glyph: collapsed ? "\u{25A2}" : "\u{2013}")
        if showClose { drawButton(closeRect, glyph: "\u{00D7}") }

        guard !collapsed else {
            return Buttons(minimizeRect: minRect, closeRect: closeRect)
        }

        let leftW = floor((card.width - 28) * 0.54)
        let videoH = card.height - 58
        let videoRect = NSRect(x: card.minX + 10, y: card.minY + 30, width: leftW, height: videoH)

        if let frame, frame.size.width > 0, frame.size.height > 0 {
            drawTrackedFeed(frame, gaze: gaze, in: videoRect)
        } else {
            drawPlaceholder(in: videoRect)
        }

        // Right column: MODEL INPUT (stacked R // IRIS & L // IRIS scopes, 6x4 patches, openness text)
        let rx = videoRect.maxX + 10
        let rightW = card.maxX - rx - 10
        ("MODEL INPUT" as NSString).draw(at: NSPoint(x: rx, y: card.minY + 29),
            withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 8.5, weight: .semibold),
                             .foregroundColor: cobalt])

        let eyeY = card.minY + 42
        let footerTop = card.maxY - 21
        let openLineH: CGFloat = 14
        let avail = max(84, footerTop - openLineH - eyeY)
        let scopeGap: CGFloat = 5
        let scopeH = max(24, min(58, floor(avail * 0.245)))
        let rRect = NSRect(x: rx, y: eyeY, width: rightW, height: scopeH)
        let lRect = NSRect(x: rx, y: rRect.maxY + scopeGap, width: rightW, height: scopeH)
        drawEyeBox(frame?.rightCropImage, in: rRect, label: "R // IRIS")
        drawEyeBox(frame?.leftCropImage, in: lRect, label: "L // IRIS")

        let patchLabelY = lRect.maxY + 6
        ("6\u{00D7}4 PATCHES" as NSString).draw(at: NSPoint(x: rx, y: patchLabelY),
            withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 8.0, weight: .semibold),
                             .foregroundColor: muted])

        let gapCols: CGFloat = 6
        let boxW = (rightW - gapCols) / 2
        let gridY = patchLabelY + 11
        let maxGridH = max(20, footerTop - openLineH - 4 - gridY)
        let cell = max(4.5, min(14.0, min((boxW - 5) / 6, (maxGridH - 3) / 4)))
        drawPatchGrid(frame?.rightPatch, origin: NSPoint(x: rx, y: gridY), cell: cell, gap: 1)
        drawPatchGrid(frame?.leftPatch, origin: NSPoint(x: rx + boxW + gapCols, y: gridY), cell: cell, gap: 1)

        let open = frame?.openness ?? 0
        let openY = gridY + cell * 4 + 4
        if openY + 10 <= footerTop {
            let openFont: CGFloat = rightW < 130 ? 8.0 : 8.5
            let openText = rightW < 118
                ? String(format: "open %.2f \u{00B7} 57f", open)
                : String(format: "open %.2f \u{00B7} 57 features", open)
            (openText as NSString).draw(
                at: NSPoint(x: rx, y: openY),
                withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: openFont, weight: .medium),
                                 .foregroundColor: slate])
        }

        // Footer: raw -> eye-only on left, gaze (x, y) on right
        let footerFont: CGFloat = rightW < 130 ? 8.5 : 9.0
        let leftFooter = (frame != nil && frame!.size.width > 0)
            ? "\(Int(frame!.size.width))\u{00D7}\(Int(frame!.size.height)) raw \u{2192} eye-only"
            : "1280\u{00D7}720 raw \u{2192} eye-only"
        (leftFooter as NSString).draw(at: NSPoint(x: card.minX + 10, y: card.maxY - 20),
            withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: footerFont, weight: .regular),
                             .foregroundColor: muted])

        let gazeStr: String
        if let gaze {
            gazeStr = String(format: "gaze (%.2f, %.2f)", gaze.x, gaze.y)
        } else if let footerAction, !footerAction.isEmpty {
            gazeStr = footerAction
        } else if !stats.isEmpty {
            gazeStr = stats
        } else {
            gazeStr = "gaze (\u{2014})"
        }
        (gazeStr as NSString).draw(at: NSPoint(x: rx, y: card.maxY - 20),
            withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: footerFont, weight: .semibold),
                             .foregroundColor: amber])

        // Subtle corner resize grip in bottom-right corner
        let grip = NSBezierPath()
        grip.lineWidth = 1
        grip.move(to: NSPoint(x: card.maxX - 9, y: card.maxY - 4))
        grip.line(to: NSPoint(x: card.maxX - 4, y: card.maxY - 9))
        grip.move(to: NSPoint(x: card.maxX - 6, y: card.maxY - 4))
        grip.line(to: NSPoint(x: card.maxX - 4, y: card.maxY - 6))
        slate.withAlphaComponent(0.28).setStroke()
        grip.stroke()

        return Buttons(minimizeRect: minRect, closeRect: closeRect)
    }

    private static func drawButton(_ rect: NSRect, glyph: String) {
        slate.withAlphaComponent(0.08).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5).fill()
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        (glyph as NSString).draw(
            in: NSRect(x: rect.minX, y: rect.minY + (rect.height - 15) / 2, width: rect.width, height: 15),
            withAttributes: [.font: NSFont.systemFont(ofSize: 11.5, weight: .medium),
                             .foregroundColor: slate.withAlphaComponent(0.82),
                             .paragraphStyle: style]
        )
    }

    private static func drawPlaceholder(in rect: NSRect) {
        let clip = NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7)
        panelBg.setFill()
        clip.fill()
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        ("Waiting for camera" as NSString).draw(
            in: NSRect(x: rect.minX, y: rect.midY - 7, width: rect.width, height: 16),
            withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 9.5, weight: .medium),
                             .foregroundColor: muted,
                             .paragraphStyle: style]
        )
    }

    private static func drawTrackedFeed(_ frame: GazeDebugFrame, gaze: CGPoint?, in area: NSRect) {
        let clip = NSBezierPath(roundedRect: area, xRadius: 7, yRadius: 7)
        let scale = max(area.width / frame.size.width, area.height / frame.size.height)
        let w = frame.size.width * scale
        let h = frame.size.height * scale
        let video = NSRect(x: area.midX - w / 2, y: area.midY - h / 2, width: w, height: h)

        if let ctx = NSGraphicsContext.current?.cgContext {
            ctx.saveGState()
            clip.addClip()
            ctx.translateBy(x: video.maxX, y: video.maxY)
            ctx.scaleBy(x: -1, y: -1)
            ctx.draw(frame.image, in: CGRect(origin: .zero, size: video.size))
            ctx.restoreGState()
        }

        func map(_ p: CGPoint) -> CGPoint {
            CGPoint(x: video.minX + (1 - p.x / frame.size.width) * video.width,
                    y: video.minY + (1 - p.y / frame.size.height) * video.height)
        }
        func mapRect(_ r: CGRect) -> NSRect {
            let a = map(CGPoint(x: r.minX, y: r.minY))
            let b = map(CGPoint(x: r.maxX, y: r.maxY))
            return NSRect(x: min(a.x, b.x), y: min(a.y, b.y),
                          width: abs(b.x - a.x), height: abs(b.y - a.y))
        }

        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        clip.addClip()

        // Expanded 3D biometric ROI covering forehead, temples, cheeks, and chin,
        // with 4 outer brackets + ruler ticks and 3D depth-projected Face-ID dots.
        if let fb = frame.faceBox {
            let pix = CGRect(x: fb.minX * frame.size.width, y: fb.minY * frame.size.height,
                             width: fb.width * frame.size.width, height: fb.height * frame.size.height)
            let baseFace = mapRect(pix)
            let faceR = NSRect(x: baseFace.minX - baseFace.width * 0.24,
                               y: baseFace.minY - baseFace.height * 0.28,
                               width: baseFace.width * 1.48,
                               height: baseFace.height * 1.46)

            NSColor.black.withAlphaComponent(0.18).setFill()
            let outer = NSBezierPath(rect: area)
            outer.append(NSBezierPath(roundedRect: faceR, xRadius: 12, yRadius: 12).reversed)
            outer.fill()

            let arm: CGFloat = 13
            let b = NSBezierPath()
            b.lineWidth = 1.4
            b.lineCapStyle = .round
            b.move(to: NSPoint(x: faceR.minX, y: faceR.minY + arm)); b.line(to: NSPoint(x: faceR.minX, y: faceR.minY)); b.line(to: NSPoint(x: faceR.minX + arm, y: faceR.minY))
            b.move(to: NSPoint(x: faceR.maxX - arm, y: faceR.minY)); b.line(to: NSPoint(x: faceR.maxX, y: faceR.minY)); b.line(to: NSPoint(x: faceR.maxX, y: faceR.minY + arm))
            b.move(to: NSPoint(x: faceR.minX, y: faceR.maxY - arm)); b.line(to: NSPoint(x: faceR.minX, y: faceR.maxY)); b.line(to: NSPoint(x: faceR.minX + arm, y: faceR.maxY))
            b.move(to: NSPoint(x: faceR.maxX - arm, y: faceR.maxY)); b.line(to: NSPoint(x: faceR.maxX, y: faceR.maxY)); b.line(to: NSPoint(x: faceR.maxX, y: faceR.maxY - arm))
            sky.withAlphaComponent(0.92).setStroke()
            b.stroke()

            let ticks = NSBezierPath()
            ticks.lineWidth = 0.85
            for i in 1...5 {
                let ty = faceR.minY + 18 + CGFloat(i) * ((faceR.height - 36) / 6)
                let len: CGFloat = (i == 3) ? 6.5 : 3.5
                ticks.move(to: NSPoint(x: faceR.minX, y: ty)); ticks.line(to: NSPoint(x: faceR.minX + len, y: ty))
                ticks.move(to: NSPoint(x: faceR.maxX - len, y: ty)); ticks.line(to: NSPoint(x: faceR.maxX, y: ty))
            }
            sky.withAlphaComponent(0.65).setStroke()
            ticks.stroke()

            draw3DBiometricDome(frame: frame, baseFace: baseFace, mapRect: mapRect)
        }

        ctx.restoreGState()
    }

    /// Projects a 3D ellipsoidal Face-ID biometric dot dome across the full
    /// face (rotated live by head yaw/pitch/roll), keeping the eyes themselves
    /// completely clean and unoutlined.
    private static func draw3DBiometricDome(frame: GazeDebugFrame,
                                            baseFace: NSRect,
                                            mapRect: (CGRect) -> NSRect) {
        let clearL = frame.leftCrop.map { mapRect($0).insetBy(dx: -3, dy: -3) } ?? .zero
        let clearR = frame.rightCrop.map { mapRect($0).insetBy(dx: -3, dy: -3) } ?? .zero
        func nearEye(_ p: CGPoint) -> Bool {
            (!clearL.isEmpty && clearL.contains(p)) || (!clearR.isEmpty && clearR.contains(p))
        }

        let cx = baseFace.midX
        let cy = baseFace.midY - baseFace.height * 0.04
        let radX = baseFace.width * 0.62
        let radY = baseFace.height * 0.68

        // Rotate 3D unit dome points subtly by live head yaw/pitch/roll
        let yaw = CGFloat(frame.yaw) * -0.55
        let pitch = CGFloat(frame.pitch) * 0.55
        let roll = CGFloat(frame.roll) * -0.55
        let cyaw = cos(yaw), syaw = sin(yaw)
        let cpitch = cos(pitch), spitch = sin(pitch)
        let croll = cos(roll), sroll = sin(roll)

        func project(_ x0: CGFloat, _ y0: CGFloat, _ z0: CGFloat) -> (point: CGPoint, z: CGFloat) {
            let x1 = x0 * cyaw + z0 * syaw
            let z1 = -x0 * syaw + z0 * cyaw
            let y2 = y0 * cpitch - z1 * spitch
            let z2 = y0 * spitch + z1 * cpitch
            let x3 = x1 * croll - y2 * sroll
            let y3 = x1 * sroll + y2 * croll
            let persp = 0.88 + 0.16 * z2
            return (CGPoint(x: cx + x3 * radX * persp, y: cy + y3 * radY * persp), z2)
        }

        let gridArcs = NSBezierPath()
        gridArcs.lineWidth = 0.55
        for j in 1..<7 {
            let phi = (CGFloat(j) / 7.0 - 0.5) * .pi * 0.82
            var first = true
            for s in -12...12 {
                let theta = CGFloat(s) / 12.0 * .pi * 0.44
                let proj = project(cos(phi) * sin(theta), sin(phi), cos(phi) * cos(theta))
                if proj.z <= 0.08 || nearEye(proj.point) {
                    first = true
                    continue
                }
                if first { gridArcs.move(to: proj.point); first = false } else { gridArcs.line(to: proj.point) }
            }
        }
        for i in 1..<7 {
            let theta = (CGFloat(i) / 7.0 - 0.5) * .pi * 0.82
            var first = true
            for s in -12...12 {
                let phi = CGFloat(s) / 12.0 * .pi * 0.46
                let proj = project(cos(phi) * sin(theta), sin(phi), cos(phi) * cos(theta))
                if proj.z <= 0.08 || nearEye(proj.point) {
                    first = true
                    continue
                }
                if first { gridArcs.move(to: proj.point); first = false } else { gridArcs.line(to: proj.point) }
            }
        }
        NSColor.white.withAlphaComponent(0.14).setStroke()
        gridArcs.stroke()

        let whiteDots = NSBezierPath()
        let skyDots = NSBezierPath()
        for j in 0...10 {
            let phi = (CGFloat(j) / 10.0 - 0.5) * .pi * 0.88
            let cols = max(5, Int(round(cos(phi) * 11)))
            for i in 0..<cols {
                let theta = cols == 1 ? 0 : (CGFloat(i) / CGFloat(cols - 1) - 0.5) * .pi * 0.88
                let x0 = cos(phi) * sin(theta)
                let y0 = sin(phi)
                let z0 = cos(phi) * cos(theta) + 0.12 * exp(-((x0 * x0 * 6) + (y0 * y0 * 4)))
                let proj = project(x0, y0, z0)
                guard proj.z > 0.10, !nearEye(proj.point) else { continue }

                let dotR = 0.65 + 1.05 * proj.z
                let targetPath = ((i + j) % 4 == 0) ? skyDots : whiteDots
                targetPath.appendOval(in: NSRect(x: proj.point.x - dotR, y: proj.point.y - dotR,
                                                 width: dotR * 2, height: dotR * 2))
            }
        }
        NSColor.white.withAlphaComponent(0.45).setFill()
        whiteDots.fill()
        sky.withAlphaComponent(0.60).setFill()
        skyDots.fill()
    }

    private static func chamferedPath(_ r: NSRect, cut: CGFloat) -> NSBezierPath {
        let c = min(cut, min(r.width, r.height) * 0.25)
        let p = NSBezierPath()
        p.move(to: NSPoint(x: r.minX + c, y: r.minY))
        p.line(to: NSPoint(x: r.maxX - c, y: r.minY))
        p.line(to: NSPoint(x: r.maxX, y: r.minY + c))
        p.line(to: NSPoint(x: r.maxX, y: r.maxY - c))
        p.line(to: NSPoint(x: r.maxX - c, y: r.maxY))
        p.line(to: NSPoint(x: r.minX + c, y: r.maxY))
        p.line(to: NSPoint(x: r.minX, y: r.maxY - c))
        p.line(to: NSPoint(x: r.minX, y: r.minY + c))
        p.close()
        return p
    }

    private static func drawEyeBox(_ image: CGImage?, in rect: NSRect, label: String) {
        let clip = chamferedPath(rect, cut: 5)
        NSColor(calibratedWhite: 0.08, alpha: 0.94).setFill()
        clip.fill()

        if let image, let ctx = NSGraphicsContext.current?.cgContext {
            let fit = max(rect.width / CGFloat(image.width), rect.height / CGFloat(image.height))
            let w = CGFloat(image.width) * fit
            let h = CGFloat(image.height) * fit
            let target = NSRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h)
            ctx.saveGState()
            clip.addClip()
            ctx.translateBy(x: target.maxX, y: target.maxY)
            ctx.scaleBy(x: -1, y: -1)
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(origin: .zero, size: target.size))
            ctx.restoreGState()
        }

        // Segmented hollow blue iris reticle + thin inner white ring + 4 cardinal ticks
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let r = min(rect.width, rect.height) * 0.34
        let innerR = r * 0.44
        let arcStroke = NSColor(calibratedRed: 0.02, green: 0.56, blue: 0.85, alpha: 0.92)
        arcStroke.setStroke()
        for (a0, a1) in [(16.0, 74.0), (106.0, 164.0), (196.0, 254.0), (286.0, 344.0)] as [(CGFloat, CGFloat)] {
            let arc = NSBezierPath()
            arc.lineWidth = 1.35
            arc.appendArc(withCenter: c, radius: r, startAngle: a0, endAngle: a1)
            arc.stroke()
        }
        let ticks = NSBezierPath()
        ticks.lineWidth = 1.25
        let tIn = max(innerR + 1.5, r - 2.6)
        let tOut = r + 2.6
        for (dx, dy) in [(1.0, 0.0), (-1.0, 0.0), (0.0, 1.0), (0.0, -1.0)] as [(CGFloat, CGFloat)] {
            ticks.move(to: NSPoint(x: c.x + dx * tIn, y: c.y + dy * tIn))
            ticks.line(to: NSPoint(x: c.x + dx * tOut, y: c.y + dy * tOut))
        }
        ticks.stroke()

        let inner = NSBezierPath(ovalIn: NSRect(x: c.x - innerR, y: c.y - innerR,
                                                width: innerR * 2, height: innerR * 2))
        inner.lineWidth = 0.75
        NSColor.white.withAlphaComponent(0.68).setStroke()
        inner.stroke()

        arcStroke.withAlphaComponent(0.75).setStroke()
        clip.lineWidth = 1.0
        clip.stroke()

        (label as NSString).draw(at: NSPoint(x: rect.minX + 6, y: rect.minY + 3),
            withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 8.5, weight: .semibold),
                             .foregroundColor: NSColor.white.withAlphaComponent(0.92)])
    }

    private static func drawPatchGrid(_ values: [Double]?, origin: NSPoint, cell: CGFloat, gap: CGFloat) {
        let count = GazeFeatures.patchWidth * GazeFeatures.patchHeight
        let vals = (values?.count == count) ? values! : [Double](repeating: 0, count: count)
        for row in 0..<GazeFeatures.patchHeight {
            for col in 0..<GazeFeatures.patchWidth {
                // Mirror horizontally so the grid matches the mirrored eye crop above it.
                let v = vals[row * GazeFeatures.patchWidth + (GazeFeatures.patchWidth - 1 - col)]
                let gray = max(0.08, min(0.94, 0.50 + v * 0.22))
                NSColor(calibratedWhite: CGFloat(gray), alpha: 1).setFill()
                NSRect(x: origin.x + CGFloat(col) * (cell + gap),
                       y: origin.y + CGFloat(row) * (cell + gap),
                       width: cell, height: cell).fill()
            }
        }
    }
}

/// Shared border-drag resize helper for both `CameraPreviewPanel` and
/// `CalibrationCanvas`'s embedded camera preview card.
enum PreviewResize {
    struct Edges: OptionSet {
        let rawValue: Int
        static let left   = Edges(rawValue: 1 << 0)
        static let right  = Edges(rawValue: 1 << 1)
        static let top    = Edges(rawValue: 1 << 2)
        static let bottom = Edges(rawValue: 1 << 3)
    }

    static let defaultSize = CGSize(width: 320, height: 214)
    static let minSize = CGSize(width: 280, height: 192)
    static let maxSize = CGSize(width: 720, height: 520)

    /// Corner-only resize hit detection: dragging any corner resizes both
    /// width and height together without triggering separate edge-only drags.
    static func edges(for point: NSPoint, in rect: NSRect, excluding buttons: [NSRect] = [], hitBand: CGFloat = 14) -> Edges {
        guard rect.insetBy(dx: -hitBand, dy: -hitBand).contains(point) else { return [] }
        for b in buttons where !b.isEmpty && b.insetBy(dx: -2, dy: -2).contains(point) {
            return []
        }
        let nearLeft = abs(point.x - rect.minX) <= hitBand
        let nearRight = abs(point.x - rect.maxX) <= hitBand
        let nearTop = abs(point.y - rect.minY) <= hitBand
        let nearBottom = abs(point.y - rect.maxY) <= hitBand
        guard (nearLeft || nearRight) && (nearTop || nearBottom) else { return [] }
        var e: Edges = []
        if nearLeft { e.insert(.left) }
        if nearRight { e.insert(.right) }
        if nearTop { e.insert(.top) }
        if nearBottom { e.insert(.bottom) }
        return e
    }

    static func cursor(for edges: Edges) -> NSCursor {
        if (edges.contains(.left) || edges.contains(.right)) && (edges.contains(.top) || edges.contains(.bottom)) {
            return .crosshair
        }
        if edges.contains(.left) || edges.contains(.right) { return .resizeLeftRight }
        if edges.contains(.top) || edges.contains(.bottom) { return .resizeUpDown }
        return .arrow
    }

    /// Computes a clamped NSRect in top-left flipped coordinates (`y` grows down).
    static func resizedFlippedRect(from start: NSRect,
                                   edges: Edges,
                                   dx: CGFloat,
                                   dy: CGFloat,
                                   bounds: NSRect) -> NSRect {
        var minX = start.minX, maxX = start.maxX
        var minY = start.minY, maxY = start.maxY
        if edges.contains(.left) {
            minX = min(maxX - minSize.width, max(maxX - maxSize.width, start.minX + dx))
        }
        if edges.contains(.right) {
            maxX = max(minX + minSize.width, min(minX + maxSize.width, start.maxX + dx))
        }
        if edges.contains(.top) {
            minY = min(maxY - minSize.height, max(maxY - maxSize.height, start.minY + dy))
        }
        if edges.contains(.bottom) {
            maxY = max(minY + minSize.height, min(minY + maxSize.height, start.maxY + dy))
        }
        var out = NSRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        let safe = bounds.insetBy(dx: 8, dy: 8)
        if out.minX < safe.minX { out.origin.x = safe.minX }
        if out.minY < safe.minY { out.origin.y = safe.minY }
        if out.maxX > safe.maxX { out.size.width = max(minSize.width, safe.maxX - out.minX) }
        if out.maxY > safe.maxY { out.size.height = max(minSize.height, safe.maxY - out.minY) }
        return out
    }

    /// Computes a clamped NSRect in AppKit screen coordinates (`y` grows up).
    static func resizedScreenRect(from start: NSRect,
                                   edges: Edges,
                                   dx: CGFloat,
                                   dy: CGFloat) -> NSRect {
        var minX = start.minX, maxX = start.maxX
        var minY = start.minY, maxY = start.maxY
        if edges.contains(.left) {
            minX = min(maxX - minSize.width, max(maxX - maxSize.width, start.minX + dx))
        }
        if edges.contains(.right) {
            maxX = max(minX + minSize.width, min(minX + maxSize.width, start.maxX + dx))
        }
        // Note: in view-flipped `edges`, `.top` is visual top (`maxY` in screen coords)
        if edges.contains(.top) {
            maxY = max(minY + minSize.height, min(minY + maxSize.height, start.maxY + dy))
        }
        if edges.contains(.bottom) {
            minY = min(maxY - minSize.height, max(maxY - maxSize.height, start.minY + dy))
        }
        return NSRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}

/// Small floating window that shows what the eye tracker is actually reading:
/// the camera frame, wireframe face mesh, stacked iris scopes and 6x4 patches,
/// plus the live gaze readout. Can be collapsed to its title bar or resized by
/// dragging any border.
final class CameraPreviewPanel: NSPanel {

    private let preview = CameraPreviewView()
    private var expandedFrame: NSRect = .zero

    var onClose: (() -> Void)?
    var onCollapseChanged: ((Bool) -> Void)?
    var isCollapsed: Bool { preview.collapsed }

    init() {
        super.init(contentRect: NSRect(origin: .zero, size: PreviewResize.defaultSize),
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered,
                   defer: false)
        level = .floating
        isFloatingPanel = true
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        acceptsMouseMovedEvents = true
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        contentView = preview

        preview.onToggleCollapse = { [weak self] in self?.toggleCollapsed() }
        preview.onClose = { [weak self] in self?.onClose?() }
        preview.onDidResize = { [weak self] newFrame in
            self?.expandedFrame = newFrame
        }
    }

    /// Show above the full-screen calibration canvas while a test is running.
    func setOverlayLevel(_ raised: Bool) {
        if raised {
            level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        } else {
            level = .floating
        }
    }

    func showPanel() {
        if !isVisible, expandedFrame == .zero {
            positionOnScreen()
        }
        orderFrontRegardless()
    }

    func setFrame(_ frame: GazeDebugFrame?) {
        preview.debugFrame = frame
        if frame != nil, !preview.collapsed { preview.needsDisplay = true }
    }

    func setGaze(_ point: CGPoint?, found: Bool) {
        preview.gaze = point
        let changed = preview.faceFound != found
        preview.faceFound = found
        if changed || preview.debugFrame == nil {
            preview.needsDisplay = true
        }
    }

    func setStats(_ text: String) {
        preview.stats = text
    }

    private func positionOnScreen() {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let visible = screen.visibleFrame
        let rect = NSRect(x: visible.minX + 22,
                          y: visible.minY + 24,
                          width: PreviewResize.defaultSize.width,
                          height: PreviewResize.defaultSize.height)
        setFrame(rect, display: true)
        expandedFrame = rect
    }

    private func toggleCollapsed() {
        if preview.collapsed {
            preview.collapsed = false
            let w = PreviewResize.defaultSize.width
            let h = PreviewResize.defaultSize.height
            let target = expandedFrame == .zero
                ? NSRect(x: frame.minX, y: frame.minY - (h - frame.height),
                         width: w, height: h)
                : expandedFrame
            expandedFrame = target
            setFrame(target, display: true, animate: true)
            onCollapseChanged?(false)
        } else {
            expandedFrame = frame
            let collapsed = NSRect(x: frame.minX, y: frame.maxY - 34, width: frame.width, height: 34)
            preview.collapsed = true
            setFrame(collapsed, display: true, animate: true)
            onCollapseChanged?(true)
        }
        preview.needsDisplay = true
    }
}

/// Draws the camera frame and the tracking overlays, mirroring what the
/// tracker saw so a bad landmark or a missed pupil is obvious at a glance.
final class CameraPreviewView: NSView {

    var debugFrame: GazeDebugFrame?
    var gaze: CGPoint?
    var faceFound = false
    var stats = ""
    var collapsed = false

    var onToggleCollapse: (() -> Void)?
    var onClose: (() -> Void)?
    var onDidResize: ((NSRect) -> Void)?

    private var collapseRect: NSRect = .zero
    private var closeRect: NSRect = .zero
    private var resizeState: (edges: PreviewResize.Edges, startMouse: NSPoint, startFrame: NSRect)?

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let btns = OpticalLabPreview.draw(in: bounds,
                                          frame: debugFrame,
                                          gaze: gaze,
                                          faceFound: faceFound,
                                          stats: stats,
                                          collapsed: collapsed,
                                          showClose: true)
        collapseRect = btns.minimizeRect
        closeRect = btns.closeRect
    }

    // MARK: - Mouse & border resize

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: bounds,
                                       options: [.mouseMoved, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseMoved(with event: NSEvent) {
        guard !collapsed else { NSCursor.arrow.set(); return }
        let p = convert(event.locationInWindow, from: nil)
        let edges = PreviewResize.edges(for: p, in: bounds, excluding: [collapseRect, closeRect])
        PreviewResize.cursor(for: edges).set()
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if collapseRect.insetBy(dx: -4, dy: -4).contains(p) {
            onToggleCollapse?()
            return
        }
        if closeRect.insetBy(dx: -4, dy: -4).contains(p) {
            onClose?()
            return
        }
        if !collapsed, let window {
            let edges = PreviewResize.edges(for: p, in: bounds, excluding: [collapseRect, closeRect])
            if !edges.isEmpty {
                resizeState = (edges, NSEvent.mouseLocation, window.frame)
                return
            }
        }
        window?.performDrag(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let state = resizeState, let window else {
            super.mouseDragged(with: event)
            return
        }
        let now = NSEvent.mouseLocation
        let next = PreviewResize.resizedScreenRect(
            from: state.startFrame,
            edges: state.edges,
            dx: now.x - state.startMouse.x,
            dy: now.y - state.startMouse.y
        )
        window.setFrame(next, display: true)
        onDidResize?(next)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        resizeState = nil
        super.mouseUp(with: event)
    }
}
