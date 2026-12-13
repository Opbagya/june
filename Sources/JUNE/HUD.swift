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

/// Click-through live gaze dot shown on desktop once calibrated.
final class GazeOverlay {
    private let panel: NSPanel
    private let size: CGFloat = 24

    private final class DotView: NSView {
        override func draw(_ dirtyRect: NSRect) {
            let pine = NSColor(calibratedRed: 0.18, green: 0.37, blue: 0.31, alpha: 1)
            let ring = NSBezierPath(ovalIn: bounds.insetBy(dx: 4, dy: 4))
            ring.lineWidth = 1.5
            pine.withAlphaComponent(0.45).setStroke()
            ring.stroke()

            let dot = NSBezierPath(ovalIn: NSRect(x: bounds.midX - 2.5,
                                                  y: bounds.midY - 2.5,
                                                  width: 5, height: 5))
            pine.withAlphaComponent(0.88).setFill()
            dot.fill()
        }
    }

    init() {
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
        panel.contentView = DotView(frame: NSRect(x: 0, y: 0, width: size, height: size))
    }

    func move(to normalized: CGPoint?) {
        guard let p = normalized,
              let screen = NSScreen.main ?? NSScreen.screens.first else {
            hide()
            return
        }
        let frame = screen.frame
        let x = frame.minX + p.x * frame.width - size / 2
        let y = frame.maxY - p.y * frame.height - size / 2
        panel.setFrameOrigin(NSPoint(x: x, y: y))
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    func hide() {
        if panel.isVisible { panel.orderOut(nil) }
    }
}
