import AppKit

/// Small floating window that shows what the eye tracker is actually reading:
/// the camera frame, face/eye contours, the pupil points and the patch crops,
/// plus the live gaze readout. It is a testing aid, so it can be collapsed to
/// its title bar in one click when the screen is being recorded.
final class CameraPreviewPanel: NSPanel {

    private let preview = CameraPreviewView()
    private let expandedHeight: CGFloat = 34 + 236 + 34
    private let width: CGFloat = 300
    private var expandedFrame: NSRect = .zero

    var onClose: (() -> Void)?

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 300, height: 34 + 236 + 34),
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
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        contentView = preview

        preview.onToggleCollapse = { [weak self] in self?.toggleCollapsed() }
        preview.onClose = { [weak self] in self?.onClose?() }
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
        if frame != nil { preview.needsDisplay = true }
    }

    func setGaze(_ point: CGPoint?, found: Bool) {
        preview.gaze = point
        preview.faceFound = found
        preview.needsDisplay = true
    }

    func setStats(_ text: String) {
        preview.stats = text
    }

    private func positionOnScreen() {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let visible = screen.visibleFrame
        let rect = NSRect(x: visible.minX + 28,
                          y: visible.minY + 28,
                          width: width,
                          height: expandedHeight)
        setFrame(rect, display: true)
        expandedFrame = rect
    }

    private func toggleCollapsed() {
        if preview.collapsed {
            preview.collapsed = false
            let target = expandedFrame == .zero
                ? NSRect(x: frame.minX, y: frame.minY - (expandedHeight - frame.height),
                         width: width, height: expandedHeight)
                : expandedFrame
            expandedFrame = target
            setFrame(target, display: true, animate: true)
        } else {
            expandedFrame = frame
            let collapsed = NSRect(x: frame.minX, y: frame.maxY - 34, width: width, height: 34)
            preview.collapsed = true
            setFrame(collapsed, display: true, animate: true)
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

    private let headerHeight: CGFloat = 34
    private let footerHeight: CGFloat = 34

    override var isFlipped: Bool { true }

    private var collapseRect: NSRect {
        NSRect(x: bounds.maxX - 62, y: 6, width: 26, height: 22)
    }

    private var closeRect: NSRect {
        NSRect(x: bounds.maxX - 32, y: 6, width: 22, height: 22)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(calibratedWhite: 0.08, alpha: 0.97).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10).fill()

        drawHeader()
        guard !collapsed else { return }

        let body = NSRect(x: 10,
                          y: headerHeight,
                          width: bounds.width - 20,
                          height: bounds.height - headerHeight - footerHeight)
        if let frame = debugFrame, frame.size.width > 0, frame.size.height > 0 {
            drawFrame(frame, in: body)
        } else {
            drawPlaceholder(in: body)
        }
        drawFooter()
    }

    // MARK: - Header

    private func drawHeader() {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10).addClip()
        NSColor(calibratedWhite: 0.14, alpha: 1).setFill()
        NSBezierPath(rect: NSRect(x: 0, y: 0, width: bounds.width, height: headerHeight)).fill()
        ctx.restoreGState()

        let dot = faceFound
            ? NSColor(calibratedRed: 0.30, green: 0.88, blue: 0.52, alpha: 1)
            : NSColor(calibratedRed: 0.96, green: 0.72, blue: 0.25, alpha: 1)
        dot.setFill()
        NSBezierPath(ovalIn: NSRect(x: 12, y: 14, width: 6, height: 6)).fill()

        let title = collapsed ? "Eye tracking \u{00B7} minimised" : "Eye tracking"
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: NSColor.white.withAlphaComponent(0.86)
        ]
        (title as NSString).draw(at: NSPoint(x: 26, y: 9), withAttributes: attrs)

        drawButton(collapseRect, glyph: collapsed ? "\u{25A2}" : "\u{2013}")
        drawButton(closeRect, glyph: "\u{00D7}")
    }

    private func drawButton(_ rect: NSRect, glyph: String) {
        NSColor(calibratedWhite: 1, alpha: 0.08).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5).fill()

        let style = NSMutableParagraphStyle()
        style.alignment = .center
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.white.withAlphaComponent(0.7),
            .paragraphStyle: style
        ]
        (glyph as NSString).draw(in: NSRect(x: rect.minX, y: rect.midY - 7,
                                            width: rect.width, height: 16),
                                 withAttributes: attrs)
    }

    // MARK: - Camera frame

    private func drawPlaceholder(in rect: NSRect) {
        NSColor(calibratedWhite: 0.16, alpha: 1).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()

        let style = NSMutableParagraphStyle()
        style.alignment = .center
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .regular),
            .foregroundColor: NSColor.white.withAlphaComponent(0.5),
            .paragraphStyle: style
        ]
        ("Waiting for the camera" as NSString).draw(
            in: NSRect(x: rect.minX, y: rect.midY - 8, width: rect.width, height: 18),
            withAttributes: attrs)
    }

    private func drawFrame(_ frame: GazeDebugFrame, in area: NSRect) {
        // Aspect-fit the camera image so the overlays land on the right pixels.
        let scale = min(area.width / frame.size.width, area.height / frame.size.height)
        let w = frame.size.width * scale
        let h = frame.size.height * scale
        let video = NSRect(x: area.midX - w / 2, y: area.midY - h / 2, width: w, height: h)

        if let ctx = NSGraphicsContext.current?.cgContext {
            ctx.saveGState()
            NSBezierPath(roundedRect: video, xRadius: 6, yRadius: 6).addClip()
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

        func stroke(_ pts: [CGPoint], _ color: NSColor, _ width: CGFloat, closed: Bool) {
            guard pts.count > 1 else { return }
            let path = NSBezierPath()
            path.lineWidth = width
            path.lineJoinStyle = .round
            for (i, pt) in pts.enumerated() {
                let m = map(pt)
                if i == 0 { path.move(to: m) } else { path.line(to: m) }
            }
            if closed { path.close() }
            color.setStroke()
            path.stroke()
        }

        if let fb = frame.faceBox {
            let box = CGRect(x: fb.minX * frame.size.width,
                             y: fb.minY * frame.size.height,
                             width: fb.width * frame.size.width,
                             height: fb.height * frame.size.height)
            let path = NSBezierPath(rect: mapRect(box))
            path.lineWidth = 1
            NSColor.white.withAlphaComponent(0.3).setStroke()
            path.stroke()
        }

        stroke(frame.nose,
               NSColor(calibratedRed: 0.96, green: 0.72, blue: 0.25, alpha: 0.92),
               1.2, closed: true)

        let eyeColor = NSColor(calibratedRed: 0.30, green: 0.88, blue: 0.52, alpha: 0.95)
        stroke(frame.leftEye, eyeColor, 1.1, closed: true)
        stroke(frame.rightEye, eyeColor, 1.1, closed: true)

        let cropColor = NSColor(calibratedRed: 0.35, green: 0.78, blue: 0.98, alpha: 0.8)
        for crop in [frame.leftCrop, frame.rightCrop].compactMap({ $0 }) {
            let path = NSBezierPath(rect: mapRect(crop))
            path.lineWidth = 1
            cropColor.setStroke()
            path.stroke()
        }

        for pupil in [frame.leftPupil, frame.rightPupil].compactMap({ $0 }) {
            let m = map(pupil)
            NSColor(calibratedRed: 0.95, green: 0.36, blue: 0.28, alpha: 1).setFill()
            NSBezierPath(ovalIn: NSRect(x: m.x - 2.5, y: m.y - 2.5,
                                        width: 5, height: 5)).fill()
            let ring = NSBezierPath(ovalIn: NSRect(x: m.x - 5.5, y: m.y - 5.5,
                                                   width: 11, height: 11))
            ring.lineWidth = 1
            NSColor.white.withAlphaComponent(0.55).setStroke()
            ring.stroke()
        }
    }

    // MARK: - Footer

    private func drawFooter() {
        let y = bounds.maxY - 24
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 9.5, weight: .regular),
            .foregroundColor: NSColor.white.withAlphaComponent(0.6)
        ]

        let left: String
        if let gaze {
            left = String(format: "gaze  x %.2f  y %.2f", gaze.x, gaze.y)
        } else if faceFound {
            left = "gaze  \u{2014}"
        } else {
            left = "no face"
        }
        (left as NSString).draw(at: NSPoint(x: 12, y: y), withAttributes: attrs)

        let right = stats as NSString
        let size = right.size(withAttributes: attrs)
        right.draw(at: NSPoint(x: bounds.maxX - 12 - size.width, y: y), withAttributes: attrs)
    }

    // MARK: - Mouse

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if collapseRect.contains(p) {
            onToggleCollapse?()
            return
        }
        if closeRect.contains(p) {
            onClose?()
            return
        }
        window?.performDrag(with: event)
    }
}
