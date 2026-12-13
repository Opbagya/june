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
    static let dwellSeconds: TimeInterval = 2.2
    static let verticalSpeedPerSec: Double = 210.0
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
    static func edge(for p: CGPoint) -> Edge? {
        if p.y >= 0.88 { return .down }
        // Exclude top-center HUD pill strip so glancing at notifications won't scroll.
        if p.y <= 0.12, !(p.x > 0.28 && p.x < 0.72 && p.y < 0.055) { return .up }
        if p.x <= 0.06 { return .left }
        if p.x >= 0.94 { return .right }
        return nil
    }

    /// Pure decision step so `--self-test` can verify dwell timing and instant stop.
    func evaluate(point: CGPoint?, found: Bool, active: Bool, at t: TimeInterval) -> Edge? {
        guard enabled, active, found, let point, let edge = Self.edge(for: point) else {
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
            startTimer(for: target)
        } else {
            stopTimer()
        }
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
