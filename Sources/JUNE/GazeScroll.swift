import AppKit
import CoreGraphics

/// Gaze-dwell edge auto-scroller. When gaze rests on the bottom, top, left, or
/// right edge of the screen for `dwellSeconds` (2.2s), emits silky 120 Hz
/// continuous scroll events; stops the instant gaze leaves the edge.
final class GazeEdgeScroller {
    enum Edge: Equatable {
        case up, down, left, right
    }

    private static let enabledKey = "june.gaze.edgeScroll"
    static let dwellSeconds: TimeInterval = 1.5
    static let verticalSpeedPerSec: Double = 220.0
    static let horizontalSpeedPerSec: Double = 180.0
    /// Default normalized browser bounds (below menu bar, above Dock).
    static let defaultBounds = CGRect(x: 0, y: 0.03, width: 1, height: 0.87)

    var enabled: Bool {
        didSet {
            UserDefaults.standard.set(enabled, forKey: Self.enabledKey)
            if !enabled { reset() }
        }
    }

    private var currentEdge: Edge?
    private var enteredAt: TimeInterval = 0
    private var scrollingEdge: Edge?

    private let queue = DispatchQueue(label: "june.gaze.scroll", qos: .userInteractive)
    private var timer: DispatchSourceTimer?
    private var accum: Double = 0

    init() {
        enabled = (UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool) ?? true
    }

    /// Pure edge classifier in top-left normalized `[0..1, 0..1]` gaze space,
    /// anchored to the browser window bounds (bottom of browser above Dock,
    /// top near the address bar, left and right edges).
    static func edge(for p: CGPoint, bounds: CGRect = defaultBounds, current: Edge? = nil) -> Edge? {
        let downY: CGFloat = bounds.maxY - (current == .down ? 0.17 : 0.14)
        let upY: CGFloat   = bounds.minY + (current == .up ? 0.17 : 0.14)
        let leftX: CGFloat = bounds.minX + (current == .left ? 0.095 : 0.07)
        let rightX: CGFloat = bounds.maxX - (current == .right ? 0.095 : 0.07)

        if p.y >= downY { return .down }
        // Exclude only the small top-center HUD pill strip so notifications don't scroll.
        if p.y <= upY, !(p.x > 0.32 && p.x < 0.68 && p.y < 0.045) { return .up }
        if p.x <= leftX { return .left }
        if p.x >= rightX { return .right }
        return nil
    }

    /// Normalized `[0..1, 0..1]` top-left frame of the frontmost window, clamped
    /// to the visible screen area above the Dock.
    private static func activeWindowBounds() -> CGRect {
        guard let win = AX.frontWindowFrame(),
              let screen = NSScreen.main ?? NSScreen.screens.first,
              let primary = NSScreen.screens.first,
              screen.frame.width > 0, screen.frame.height > 0 else {
            return defaultBounds
        }
        let screenTop = primary.frame.height - screen.frame.maxY
        let nx = (win.minX - screen.frame.minX) / screen.frame.width
        let ny = (win.minY - screenTop) / screen.frame.height
        let nw = win.width / screen.frame.width
        let nh = win.height / screen.frame.height
        let raw = CGRect(x: nx, y: ny, width: nw, height: nh)
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard raw.width >= 0.25, raw.height >= 0.25 else { return defaultBounds }
        return raw
    }

    /// Pure decision step so `--self-test` can verify dwell timing and instant stop.
    func evaluate(point: CGPoint?,
                  found: Bool,
                  active: Bool,
                  bounds: CGRect = defaultBounds,
                  at t: TimeInterval) -> Edge? {
        guard enabled, active, found, let point,
              let edge = Self.edge(for: point, bounds: bounds, current: currentEdge) else {
            currentEdge = nil
            enteredAt = 0
            return nil
        }
        if edge != currentEdge {
            currentEdge = edge
            enteredAt = t
            return nil
        }
        return (t - enteredAt >= Self.dwellSeconds) ? edge : nil
    }

    func feed(point: CGPoint?, found: Bool, active: Bool, at t: TimeInterval = Date().timeIntervalSinceReferenceDate) {
        let bounds = Self.activeWindowBounds()
        let target = evaluate(point: point, found: found, active: active, bounds: bounds, at: t)
        if target == scrollingEdge { return }
        scrollingEdge = target
        if let target {
            ensureCursorInFrontWindow()
            startTimer(for: target)
        } else {
            stopTimer()
        }
    }

    /// macOS WindowServer routes scroll-wheel CGEvents to whichever window is
    /// under the mouse pointer. If the cursor is sitting up at the menu bar or
    /// over the Dock, move it inside the frontmost window so scrolling lands
    /// inside the active browser/app.
    private func ensureCursorInFrontWindow() {
        guard let win = AX.frontWindowFrame(),
              let primary = NSScreen.screens.first else { return }
        let mouseAppKit = NSEvent.mouseLocation
        let mouseCG = CGPoint(x: mouseAppKit.x, y: primary.frame.height - mouseAppKit.y)
        let safe = win.insetBy(dx: 24, dy: 48)
        guard safe.width > 0, safe.height > 0, !safe.contains(mouseCG) else { return }
        CGWarpMouseCursorPosition(CGPoint(x: win.midX, y: win.midY))
    }

    func reset() {
        currentEdge = nil
        enteredAt = 0
        scrollingEdge = nil
        stopTimer()
    }

    private func startTimer(for edge: Edge) {
        queue.async { [weak self] in
            guard let self else { return }
            self.stopTimerLocked()
            self.accum = 0
            let t = DispatchSource.makeTimerSource(queue: self.queue)
            t.schedule(deadline: .now(), repeating: 1.0 / 120.0, leeway: .milliseconds(1))
            t.setEventHandler { [weak self] in self?.tick(edge: edge) }
            self.timer = t
            t.resume()
        }
    }

    private func stopTimer() {
        queue.async { self.stopTimerLocked() }
    }

    private func stopTimerLocked() {
        timer?.cancel()
        timer = nil
        accum = 0
    }

    private func tick(edge: Edge) {
        let rate: Double
        switch edge {
        case .up:    rate = Self.verticalSpeedPerSec / 120.0
        case .down:  rate = -Self.verticalSpeedPerSec / 120.0
        case .left:  rate = Self.horizontalSpeedPerSec / 120.0
        case .right: rate = -Self.horizontalSpeedPerSec / 120.0
        }
        accum += rate
        let whole = Int32(accum.rounded(.towardZero))
        guard whole != 0 else { return }
        accum -= Double(whole)

        let dy: Int32 = (edge == .up || edge == .down) ? whole : 0
        let dx: Int32 = (edge == .left || edge == .right) ? whole : 0
        guard let event = CGEvent(scrollWheelEvent2Source: nil,
                                  units: .pixel,
                                  wheelCount: 2,
                                  wheel1: dy,
                                  wheel2: dx,
                                  wheel3: 0) else { return }
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        event.post(tap: .cghidEventTap)
    }
}
