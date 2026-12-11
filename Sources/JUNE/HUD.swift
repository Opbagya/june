import AppKit

/// The only thing JUNE ever draws: one small pill near the top of the screen.
/// Click-through, non-activating, never takes focus.
final class HUD {
    enum Style {
        case info, success, warn, error, listening

        var accent: NSColor {
            switch self {
            case .info:      return NSColor(calibratedRed: 0.35, green: 0.82, blue: 1.00, alpha: 1)
            case .success:   return NSColor(calibratedRed: 0.35, green: 0.90, blue: 0.62, alpha: 1)
            case .warn:      return NSColor(calibratedRed: 1.00, green: 0.78, blue: 0.35, alpha: 1)
            case .error:     return NSColor(calibratedRed: 1.00, green: 0.44, blue: 0.50, alpha: 1)
            case .listening: return NSColor(calibratedWhite: 0.78, alpha: 1)
            }
        }
    }

    private let panel: NSPanel
    private let pill: NSView
    private let title = NSTextField(labelWithString: "")
    private let meta = NSTextField(labelWithString: "")
    private var hideWork: DispatchWorkItem?
    private var generation = 0

    private let padH: CGFloat = 15
    private let padV: CGFloat = 8
    private let gap: CGFloat = 5

    init() {
        pill = NSView(frame: .zero)
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10),
                        styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered,
                        defer: true)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.contentView = pill

        pill.wantsLayer = true
        pill.layer?.cornerRadius = 15
        pill.layer?.borderWidth = 1
        pill.layer?.masksToBounds = true

        title.font = .systemFont(ofSize: 13, weight: .medium)
        title.textColor = .white
        title.lineBreakMode = .byTruncatingTail
        title.maximumNumberOfLines = 1

        meta.font = .monospacedSystemFont(ofSize: 10.5, weight: .regular)
        meta.textColor = NSColor(calibratedWhite: 0.65, alpha: 1)
        meta.lineBreakMode = .byTruncatingTail

        pill.addSubview(title)
        pill.addSubview(meta)
    }

    // MARK: - Public

    func show(_ text: String, style: Style = .info, duration: TimeInterval = 2.0, detail: String? = nil) {
        generation += 1
        hideWork?.cancel()
        hideWork = nil

        let accent = style.accent
        title.attributedStringValue = NSAttributedString(
            string: text,
            attributes: [
                .font: NSFont.systemFont(ofSize: 13, weight: .medium),
                .foregroundColor: NSColor.white
            ]
        )
        meta.attributedStringValue = NSAttributedString(
            string: detail ?? "",
            attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular),
                .foregroundColor: NSColor(calibratedWhite: 0.66, alpha: 1)
            ]
        )

        layout()

        pill.layer?.backgroundColor = NSColor(calibratedWhite: 0.07, alpha: 0.95).cgColor
        pill.layer?.borderColor = accent.withAlphaComponent(0.45).cgColor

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
        show(text, style: .listening, duration: 1.0, detail: detail)
    }

    func hide() {
        generation += 1
        hideWork?.cancel()
        hideWork = nil
        panel.orderOut(nil)
    }

    // MARK: - Layout

    private func layout() {
        let titleSize = title.attributedStringValue.size()
        let metaText = meta.attributedStringValue.string
        let metaSize = metaText.isEmpty ? .zero : meta.attributedStringValue.size()

        let contentW = max(titleSize.width, metaSize.width)
        let contentH = ceil(titleSize.height) + (metaText.isEmpty ? 0 : gap + ceil(metaSize.height))

        var width = ceil(contentW) + padH * 2
        let height = contentH + padV * 2
        width = min(width, 760)

        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let vf = screen.visibleFrame
        let x = min(max(vf.minX + 8, vf.midX - width / 2), vf.maxX - width - 8)
        let y = vf.maxY - height - 6

        pill.frame = NSRect(x: 0, y: 0, width: width, height: height)
        pill.layer?.cornerRadius = height / 2

        let innerX = padH
        let innerW = width - padH * 2
        if metaText.isEmpty {
            title.frame = NSRect(x: innerX, y: padV, width: innerW, height: ceil(titleSize.height))
        } else {
            title.frame = NSRect(x: innerX, y: padV + ceil(metaSize.height) + gap,
                                 width: innerW, height: ceil(titleSize.height))
            meta.frame = NSRect(x: innerX, y: padV, width: innerW, height: ceil(metaSize.height))
        }

        panel.setFrame(NSRect(x: x, y: y, width: width, height: height), display: true)
    }

    private func fadeOut() {
        let g = generation
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.22
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self, self.generation == g else { return }
            self.panel.orderOut(nil)
            self.panel.alphaValue = 1
        })
    }
}
