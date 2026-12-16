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
    static let dropoutGraceSeconds: TimeInterval = 0.45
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
    private var lastSeenAt: TimeInterval = 0
    private var scrollingEdge: Edge?
    private var cachedWindowFrame: CGRect?
    private var cachedBounds: CGRect = defaultBounds
    private var lastWindowProbe: TimeInterval = 0

    private let queue = DispatchQueue(label: "june.gaze.scroll", qos: .userInteractive)
    private var timer: DispatchSourceTimer?
    private var accum: Double = 0

    init() {
        enabled = (UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool) ?? true
    }

    /// Pure edge classifier in top-left normalized `[0..1, 0..1]` gaze space,
    /// anchored to the browser window bounds (bottom of browser, the Dock
    /// strip below it, top near the address bar, left and right edges).
    static func edge(for p: CGPoint,
                     bounds: CGRect = defaultBounds,
                     current: Edge? = nil,
                     hudVisible: Bool = true) -> Edge? {
        let dockY: CGFloat = (current == .down) ? 0.86 : 0.88
        let downY: CGFloat = min(bounds.maxY - (current == .down ? 0.17 : 0.14), dockY)
        let upY: CGFloat   = bounds.minY + (current == .up ? 0.17 : 0.14)
        let leftX: CGFloat = bounds.minX + (current == .left ? 0.095 : 0.07)
        let rightX: CGFloat = bounds.maxX - (current == .right ? 0.095 : 0.07)

        if p.y >= downY { return .down }
        // Exclude the top-center HUD strip only while a notification toast is on screen.
        if p.y <= upY, (!hudVisible || !(p.x > 0.32 && p.x < 0.68 && p.y < 0.045)) { return .up }
        if p.x <= leftX { return .left }
        if p.x >= rightX { return .right }
        return nil
    }

    func invalidateWindowCache() {
        lastWindowProbe = 0
    }

    /// Normalized `[0..1, 0..1]` top-left frame of the frontmost window, cached
    /// for 0.35s so the main runloop never stalls on 30 Hz synchronous AX IPC.
    private func activeWindowBounds(at now: TimeInterval) -> CGRect {
        if now - lastWindowProbe < 0.35 {
            return cachedBounds
        }
        lastWindowProbe = now
        cachedWindowFrame = AX.frontWindowFrame()
        guard let win = cachedWindowFrame,
              let screen = NSScreen.main ?? NSScreen.screens.first,
              let primary = NSScreen.screens.first,
              screen.frame.width > 0, screen.frame.height > 0 else {
            cachedBounds = Self.defaultBounds
            return cachedBounds
        }
        let screenTop = primary.frame.height - screen.frame.maxY
        let nx = (win.minX - screen.frame.minX) / screen.frame.width
        let ny = (win.minY - screenTop) / screen.frame.height
        let nw = win.width / screen.frame.width
        let nh = win.height / screen.frame.height
        let raw = CGRect(x: nx, y: ny, width: nw, height: nh)
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        cachedBounds = (raw.width >= 0.25 && raw.height >= 0.25) ? raw : Self.defaultBounds
        return cachedBounds
    }

    /// Pure decision step so `--self-test` can verify dwell timing and instant stop.
    func evaluate(point: CGPoint?,
                  found: Bool,
                  active: Bool,
                  bounds: CGRect = defaultBounds,
                  hudVisible: Bool = true,
                  at t: TimeInterval) -> Edge? {
        guard enabled, active else {
            currentEdge = nil
            enteredAt = 0
            lastSeenAt = 0
            return nil
        }
        // Brief blinks or low-lid frames when looking down at the Dock must not
        // reset the 1.5s dwell or interrupt active scrolling.
        guard found, let point else {
            if let currentEdge, t - lastSeenAt <= Self.dropoutGraceSeconds {
                return (t - enteredAt >= Self.dwellSeconds) ? currentEdge : nil
            }
            currentEdge = nil
            enteredAt = 0
            lastSeenAt = 0
            return nil
        }
        lastSeenAt = t
        guard let edge = Self.edge(for: point, bounds: bounds, current: currentEdge, hudVisible: hudVisible) else {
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

    func feed(point: CGPoint?,
              found: Bool,
              active: Bool,
              hudVisible: Bool = false,
              at t: TimeInterval = Date().timeIntervalSinceReferenceDate) {
        let bounds = activeWindowBounds(at: t)
        let target = evaluate(point: point, found: found, active: active, bounds: bounds, hudVisible: hudVisible, at: t)
        if let target {
            ensureCursorInFrontWindow(win: cachedWindowFrame)
            if target == scrollingEdge { return }
            scrollingEdge = target
            startTimer(for: target)
        } else if scrollingEdge != nil {
            scrollingEdge = nil
            stopTimer()
        }
    }

    /// macOS WindowServer routes scroll-wheel CGEvents to whichever window is
    /// under the mouse pointer. Keep the pointer inside the web/content region
    /// (clear of the browser tab/URL chrome above `minY + 115` and the Dock
    /// below) so top-edge/menu-bar gaze scrolls the page reliably.
    private func ensureCursorInFrontWindow(win: CGRect?) {
        guard let win = win ?? AX.frontWindowFrame(),
              let primary = NSScreen.screens.first else { return }
        let mouseAppKit = NSEvent.mouseLocation
        let mouseCG = CGPoint(x: mouseAppKit.x, y: primary.frame.height - mouseAppKit.y)
        let topChrome: CGFloat = min(115, win.height * 0.25)
        let safe = CGRect(x: win.minX + 24,
                          y: win.minY + topChrome,
                          width: max(0, win.width - 48),
                          height: max(0, win.height - topChrome - 36))
        guard safe.width > 0, safe.height > 0, !safe.contains(mouseCG) else { return }
        CGWarpMouseCursorPosition(CGPoint(x: win.midX, y: win.midY))
    }

    func reset() {
        currentEdge = nil
        enteredAt = 0
        lastSeenAt = 0
        scrollingEdge = nil
        lastWindowProbe = 0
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
