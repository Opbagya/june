import AppKit

/// Settled, low-contrast matte slate micro-bar sitting cleanly above tabs.
/// Click-through, non-activating, adapts over dark apps, light apps, and busy
/// wallpapers without neon borders or heavy chrome.
final class HUD {
    enum Style {
        case info, success, warn, error, listening

        var dot: NSColor {
            switch self {
            case .info:      return NSColor(calibratedRed: 0.50, green: 0.68, blue: 0.78, alpha: 1)
            case .success:   return NSColor(calibratedRed: 0.36, green: 0.65, blue: 0.54, alpha: 1)
            case .warn:      return NSColor(calibratedRed: 0.82, green: 0.65, blue: 0.36, alpha: 1)
            case .error:     return NSColor(calibratedRed: 0.80, green: 0.44, blue: 0.44, alpha: 1)
            case .listening: return NSColor(calibratedWhite: 0.64, alpha: 1)
            }
        }
    }

    private let panel: NSPanel
    private let container = NSView(frame: .zero)
    private let glass: NSVisualEffectView
    private let dotView = NSView(frame: .zero)
    private let label = NSTextField(labelWithString: "")
    private var hideWork: DispatchWorkItem?
    private var generation = 0
    var isVisible: Bool { panel.isVisible }

    private let padH: CGFloat = 12
    private let padV: CGFloat = 6
    private let dotSize: CGFloat = 6
    private let dotGap: CGFloat = 8

    init() {
        glass = NSVisualEffectView(frame: .zero)
        glass.material = .hudWindow
        glass.blendingMode = .behindWindow
        glass.state = .active
        glass.appearance = NSAppearance(named: .darkAqua)
        glass.alphaValue = 0.55
        glass.wantsLayer = true
        glass.layer?.cornerRadius = 7
        glass.layer?.borderWidth = 1
        glass.layer?.borderColor = NSColor.white.withAlphaComponent(0.08).cgColor
        glass.layer?.backgroundColor = NSColor(calibratedWhite: 0.11, alpha: 0.34).cgColor
        glass.layer?.masksToBounds = true

        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10),
                        styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered,
                        defer: true)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.contentView = container

        dotView.wantsLayer = true
        dotView.layer?.cornerRadius = dotSize / 2

        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.cell?.wraps = false
        label.cell?.usesSingleLineMode = true

        container.addSubview(glass)
        container.addSubview(dotView)
        container.addSubview(label)
    }

    // MARK: - Public

    func show(_ text: String, style: Style = .info, duration: TimeInterval = 2.0, detail: String? = nil) {
        generation += 1
        hideWork?.cancel()
        hideWork = nil

        dotView.layer?.backgroundColor = style.dot.cgColor

        let attributed = NSMutableAttributedString(
            string: text,
            attributes: [
                .font: NSFont.systemFont(ofSize: 12.5, weight: .medium),
                .foregroundColor: NSColor(calibratedRed: 0.95, green: 0.94, blue: 0.92, alpha: 1)
            ]
        )
        if let detail, !detail.isEmpty {
            attributed.append(NSAttributedString(
                string: "  \u{00B7}  \(detail)",
                attributes: [
                    .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular),
                    .foregroundColor: NSColor(calibratedRed: 0.60, green: 0.59, blue: 0.56, alpha: 1)
                ]
            ))
        }
        label.attributedStringValue = attributed

        layout()

        if panel.alphaValue < 1 { panel.alphaValue = 1 }
        panel.orderFrontRegardless()

        guard duration > 0 else { return }
        let g = generation
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.generation == g else { return }
            self.fadeOut()
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    /// Live partial transcript. Stays up while speech keeps changing.
    func live(_ text: String, detail: String? = nil) {
        show(text, style: .listening, duration: 0.9, detail: detail)
    }

    func hide() {
        generation += 1
        hideWork?.cancel()
        hideWork = nil
        panel.orderOut(nil)
    }

    // MARK: - Layout

    private func layout() {
        let textSize = label.attributedStringValue.size()
        let textW = ceil(textSize.width) + 6
        let textH = ceil(textSize.height)
        let height = max(28, textH + padV * 2)
        let rawWidth = padH + dotSize + dotGap + textW + padH
        let width = min(rawWidth, 580)

        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let vf = screen.visibleFrame
        let x = min(max(vf.minX + 8, vf.midX - width / 2), vf.maxX - width - 8)
        let y = vf.maxY - height - 4

        container.frame = NSRect(x: 0, y: 0, width: width, height: height)
        glass.frame = container.bounds
        dotView.frame = NSRect(x: padH, y: round((height - dotSize) / 2),
                               width: dotSize, height: dotSize)
        let textX = padH + dotSize + dotGap
        label.frame = NSRect(x: textX, y: round((height - textH) / 2),
                             width: width - textX - padH, height: textH)

        panel.setFrame(NSRect(x: x, y: y, width: width, height: height), display: true)
    }

    private func fadeOut() {
        let g = generation
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.18
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self, self.generation == g else { return }
            self.panel.orderOut(nil)
            self.panel.alphaValue = 1
        })
    }
}

/// Selectable on-screen gaze pointer styles (zero green, zero sparkle).
enum GazePointerStyle: String, CaseIterable {
    case frostedHalo    = "frostedHalo"
    case dualContrast   = "dualContrast"
    case terracottaPin  = "terracottaPin"
    case champagneGold  = "champagneGold"
    case cobaltLens     = "cobaltLens"
    case microTeardrop  = "microTeardrop"
    case leicaVermilion = "leicaVermilion"
    case indigoOrb      = "indigoOrb"
    case dwellArc       = "dwellArc"
    case openBrackets   = "openBrackets"

    static let defaultsKey = "june.gaze.pointerStyle"

    static var stored: GazePointerStyle {
        get {
            guard let raw = UserDefaults.standard.string(forKey: defaultsKey),
                  let parsed = GazePointerStyle(rawValue: raw) else {
                return .dualContrast
            }
            return parsed
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: defaultsKey)
        }
    }

    var title: String {
        switch self {
        case .frostedHalo:    return "visionOS Frosted Halo"
        case .dualContrast:   return "Dual-Contrast Ring"
        case .terracottaPin:  return "Warm Terracotta Pin"
        case .champagneGold:  return "Champagne Gold Ring"
        case .cobaltLens:     return "Cobalt Focus Lens"
        case .microTeardrop:  return "Micro Pointer"
        case .leicaVermilion: return "Vermilion Pinpoint"
        case .indigoOrb:      return "Indigo Feather Orb"
        case .dwellArc:       return "Slate Arc"
        case .openBrackets:   return "Open Brackets"
        }
    }
}

/// Click-through live gaze dot shown on desktop once calibrated.
final class GazeOverlay {
    private let panel: NSPanel
    private let dotView: DotView
    private let size: CGFloat = 32
    private var currentNormalized: CGPoint?
    private var targetNormalized: CGPoint?
    private var animTimer: DispatchSourceTimer?

    var style: GazePointerStyle = GazePointerStyle.stored {
        didSet {
            dotView.style = style
            dotView.needsDisplay = true
        }
    }

    private final class DotView: NSView {
        var style: GazePointerStyle = GazePointerStyle.stored

        override func draw(_ dirtyRect: NSRect) {
            let c = NSPoint(x: bounds.midX, y: bounds.midY)
            switch style {
            case .frostedHalo:
                let halo = NSBezierPath(ovalIn: NSRect(x: c.x - 12, y: c.y - 12, width: 24, height: 24))
                NSColor.black.withAlphaComponent(0.16).setFill()
                halo.fill()
                halo.lineWidth = 1.4
                NSColor.white.withAlphaComponent(0.62).setStroke()
                halo.stroke()
                NSColor.black.withAlphaComponent(0.45).setFill()
                NSBezierPath(ovalIn: NSRect(x: c.x - 3, y: c.y - 3, width: 6, height: 6)).fill()
                NSColor.white.withAlphaComponent(0.95).setFill()
                NSBezierPath(ovalIn: NSRect(x: c.x - 2, y: c.y - 2, width: 4, height: 4)).fill()

            case .dualContrast:
                let outer = NSBezierPath(ovalIn: NSRect(x: c.x - 9.5, y: c.y - 9.5, width: 19, height: 19))
                outer.lineWidth = 2.4
                NSColor.black.withAlphaComponent(0.48).setStroke()
                outer.stroke()
                let inner = NSBezierPath(ovalIn: NSRect(x: c.x - 9.5, y: c.y - 9.5, width: 19, height: 19))
                inner.lineWidth = 1.2
                NSColor.white.withAlphaComponent(0.95).setStroke()
                inner.stroke()
                NSColor.black.withAlphaComponent(0.55).setFill()
                NSBezierPath(ovalIn: NSRect(x: c.x - 2.8, y: c.y - 2.8, width: 5.6, height: 5.6)).fill()
                NSColor.white.setFill()
                NSBezierPath(ovalIn: NSRect(x: c.x - 1.8, y: c.y - 1.8, width: 3.6, height: 3.6)).fill()

            case .terracottaPin:
                let col = NSColor(calibratedRed: 0.85, green: 0.38, blue: 0.27, alpha: 1)
                col.withAlphaComponent(0.16).setFill()
                NSBezierPath(ovalIn: NSRect(x: c.x - 12, y: c.y - 12, width: 24, height: 24)).fill()
                col.withAlphaComponent(0.32).setFill()
                NSBezierPath(ovalIn: NSRect(x: c.x - 6.5, y: c.y - 6.5, width: 13, height: 13)).fill()
                col.setFill()
                NSBezierPath(ovalIn: NSRect(x: c.x - 3, y: c.y - 3, width: 6, height: 6)).fill()

            case .champagneGold:
                let col = NSColor(calibratedRed: 0.84, green: 0.72, blue: 0.49, alpha: 1)
                col.withAlphaComponent(0.14).setFill()
                NSBezierPath(ovalIn: NSRect(x: c.x - 10.5, y: c.y - 10.5, width: 21, height: 21)).fill()
                let ring = NSBezierPath(ovalIn: NSRect(x: c.x - 10.5, y: c.y - 10.5, width: 21, height: 21))
                ring.lineWidth = 1.4
                col.withAlphaComponent(0.88).setStroke()
                ring.stroke()
                col.setFill()
                NSBezierPath(ovalIn: NSRect(x: c.x - 2.5, y: c.y - 2.5, width: 5, height: 5)).fill()

            case .cobaltLens:
                let col = NSColor(calibratedRed: 0.30, green: 0.55, blue: 1.0, alpha: 1)
                let disc = NSBezierPath(ovalIn: NSRect(x: c.x - 12, y: c.y - 12, width: 24, height: 24))
                col.withAlphaComponent(0.18).setFill()
                disc.fill()
                disc.lineWidth = 1.2
                col.withAlphaComponent(0.68).setStroke()
                disc.stroke()

            case .microTeardrop:
                let p = NSBezierPath()
                // Tip at center (y-up in AppKit unflipped view)
                p.move(to: NSPoint(x: c.x - 3.5, y: c.y + 6.5))
                p.line(to: NSPoint(x: c.x + 7.5, y: c.y - 0.5))
                p.line(to: NSPoint(x: c.x + 1.0, y: c.y - 2.5))
                p.line(to: NSPoint(x: c.x - 1.5, y: c.y - 8.0))
                p.close()
                NSColor.black.withAlphaComponent(0.85).setFill()
                p.fill()
                NSColor.white.withAlphaComponent(0.95).setStroke()
                p.lineWidth = 1.2
                p.stroke()

            case .leicaVermilion:
                let col = NSColor(calibratedRed: 0.90, green: 0.28, blue: 0.23, alpha: 1)
                col.withAlphaComponent(0.15).setFill()
                NSBezierPath(ovalIn: NSRect(x: c.x - 8, y: c.y - 8, width: 16, height: 16)).fill()
                col.setFill()
                NSBezierPath(ovalIn: NSRect(x: c.x - 3, y: c.y - 3, width: 6, height: 6)).fill()

            case .indigoOrb:
                let col = NSColor(calibratedRed: 0.42, green: 0.42, blue: 0.90, alpha: 1)
                for (r, a) in [(14.5, 0.08), (10.0, 0.16), (6.0, 0.34), (3.0, 0.90)] {
                    col.withAlphaComponent(a).setFill()
                    NSBezierPath(ovalIn: NSRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)).fill()
                }

            case .dwellArc:
                let ring = NSBezierPath(ovalIn: NSRect(x: c.x - 10.5, y: c.y - 10.5, width: 21, height: 21))
                ring.lineWidth = 1.2
                NSColor.white.withAlphaComponent(0.45).setStroke()
                ring.stroke()
                let arc = NSBezierPath()
                arc.lineWidth = 2.0
                arc.lineCapStyle = .round
                arc.appendArc(withCenter: c, radius: 10.5, startAngle: 90, endAngle: -140, clockwise: true)
                NSColor(calibratedRed: 0.94, green: 0.62, blue: 0.35, alpha: 1).setStroke()
                arc.stroke()
                NSColor.black.withAlphaComponent(0.45).setFill()
                NSBezierPath(ovalIn: NSRect(x: c.x - 2.6, y: c.y - 2.6, width: 5.2, height: 5.2)).fill()
                NSColor.white.setFill()
                NSBezierPath(ovalIn: NSRect(x: c.x - 1.8, y: c.y - 1.8, width: 3.6, height: 3.6)).fill()

            case .openBrackets:
                let r = NSRect(x: c.x - 9.5, y: c.y - 9.5, width: 19, height: 19)
                let arm: CGFloat = 4.5
                func strokeBrackets(_ col: NSColor, _ lw: CGFloat) {
                    let p = NSBezierPath()
                    p.lineWidth = lw
                    p.lineCapStyle = .round
                    p.move(to: NSPoint(x: r.minX, y: r.maxY - arm)); p.line(to: NSPoint(x: r.minX, y: r.maxY)); p.line(to: NSPoint(x: r.minX + arm, y: r.maxY))
                    p.move(to: NSPoint(x: r.maxX - arm, y: r.maxY)); p.line(to: NSPoint(x: r.maxX, y: r.maxY)); p.line(to: NSPoint(x: r.maxX, y: r.maxY - arm))
                    p.move(to: NSPoint(x: r.minX, y: r.minY + arm)); p.line(to: NSPoint(x: r.minX, y: r.minY)); p.line(to: NSPoint(x: r.minX + arm, y: r.minY))
                    p.move(to: NSPoint(x: r.maxX - arm, y: r.minY)); p.line(to: NSPoint(x: r.maxX, y: r.minY)); p.line(to: NSPoint(x: r.maxX, y: r.minY + arm))
                    col.setStroke()
                    p.stroke()
                }
                strokeBrackets(NSColor.black.withAlphaComponent(0.45), 2.4)
                strokeBrackets(NSColor.white.withAlphaComponent(0.92), 1.2)
            }
        }
    }

    init() {
        dotView = DotView(frame: NSRect(x: 0, y: 0, width: size, height: size))
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: size, height: size),
                        styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered,
                        defer: true)
        panel.level = .screenSaver
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.contentView = dotView
    }

    func move(to normalized: CGPoint?) {
        guard let p = normalized else {
            hide()
            return
        }
        targetNormalized = p
        guard let cur = currentNormalized,
              panel.isVisible,
              hypot(p.x - cur.x, p.y - cur.y) < 0.35 else {
            currentNormalized = p
            applyOrigin(for: p)
            stopAnimator()
            return
        }
        startAnimatorIfNeeded()
    }

    func hide() {
        stopAnimator()
        currentNormalized = nil
        targetNormalized = nil
        if panel.isVisible { panel.orderOut(nil) }
    }

    private func applyOrigin(for p: CGPoint) {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let frame = screen.frame
        let x = frame.minX + p.x * frame.width - size / 2
        let y = frame.maxY - p.y * frame.height - size / 2
        panel.setFrameOrigin(NSPoint(x: x, y: y))
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    private func startAnimatorIfNeeded() {
        guard animTimer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + .milliseconds(8), repeating: 1.0 / 120.0, leeway: .milliseconds(1))
        t.setEventHandler { [weak self] in self?.stepAnimation() }
        animTimer = t
        t.resume()
    }

    private func stopAnimator() {
        animTimer?.cancel()
        animTimer = nil
    }

    private func stepAnimation() {
        guard let target = targetNormalized, let cur = currentNormalized else {
            stopAnimator()
            return
        }
        let dx = target.x - cur.x
        let dy = target.y - cur.y
        if hypot(dx, dy) <= 0.0004 {
            currentNormalized = target
            applyOrigin(for: target)
            stopAnimator()
            return
        }
        let alpha: CGFloat = 0.36
        let next = CGPoint(x: cur.x + dx * alpha, y: cur.y + dy * alpha)
        currentNormalized = next
        applyOrigin(for: next)
    }
}
