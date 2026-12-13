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
    static let dwellSeconds: TimeInterval = 2.0
    static let verticalSpeedPerSec: Double = 220.0
    static let horizontalSpeedPerSec: Double = 180.0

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

    /// Pure edge classifier in top-left normalized `[0..1, 0..1]` gaze space.
    /// Bottom edge starts at `y >= 0.80` (bottom of a browser above the Dock),
    /// with optional hysteresis once dwelling/scrolling in that edge.
    static func edge(for p: CGPoint, current: Edge? = nil) -> Edge? {
        let downY: CGFloat = (current == .down) ? 0.77 : 0.80
        let upY: CGFloat   = (current == .up) ? 0.16 : 0.13
        let leftX: CGFloat = (current == .left) ? 0.09 : 0.07
        let rightX: CGFloat = (current == .right) ? 0.91 : 0.93

        if p.y >= downY { return .down }
        // Exclude top-center HUD pill strip so glancing at notifications won't scroll.
        if p.y <= upY, !(p.x > 0.28 && p.x < 0.72 && p.y < 0.055) { return .up }
        if p.x <= leftX { return .left }
        if p.x >= rightX { return .right }
        return nil
    }

    /// Pure decision step so `--self-test` can verify dwell timing and instant stop.
    func evaluate(point: CGPoint?, found: Bool, active: Bool, at t: TimeInterval) -> Edge? {
        guard enabled, active, found, let point, let edge = Self.edge(for: point, current: currentEdge) else {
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
        let target = evaluate(point: point, found: found, active: active, at: t)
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
