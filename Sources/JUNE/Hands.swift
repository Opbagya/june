import AppKit
import AVFoundation
import CoreGraphics
import Vision

// MARK: - What one hand is doing

enum Finger: CaseIterable {
    case index, middle, ring, pinky
}

/// One hand, reduced to the three things a gesture needs: where the palm is,
/// how big it looks, and which fingers are out. Joints are Vision's, so the
/// origin is bottom-left and y points up.
struct HandPose {
    var palm: CGPoint
    /// Wrist → middle knuckle, in frame heights. Used to judge "this hand is
    /// close to the camera" instead of assuming a fixed size.
    var size: Double
    var extended: Set<Finger>
    var tip: CGPoint? = nil

    var pointer: CGPoint { tip ?? palm }
    var isFist: Bool { extended.isEmpty }
    var isOpenPalm: Bool { extended.count >= 4 }
    /// One or two fingers out — the explicit pointing pose.
    var isPoint: Bool {
        extended == [.index] || extended == [.middle] || extended == [.index, .middle]
    }
    /// Active swipe eligibility: 1, 2, or 3 extended fingers (tolerant of count
    /// or slight bend), while an open palm brakes and a closed/relaxed hand
    /// resets safely without triggering a reverse swipe.
    var canSwipe: Bool { !isOpenPalm && !extended.isEmpty }
}

/// Turns Vision's joint dictionary into a `HandPose`. Pure, so the self-test can
/// feed it synthetic skeletons without a camera.
enum HandReader {
    static let palmJoints: [VNHumanHandPoseObservation.JointName] = [
        .wrist, .indexMCP, .middleMCP, .ringMCP, .littleMCP
    ]

    static let fingers: [(Finger, VNHumanHandPoseObservation.JointName,
                          VNHumanHandPoseObservation.JointName)] = [
        (.index, .indexPIP, .indexTip),
        (.middle, .middlePIP, .middleTip),
        (.ring, .ringPIP, .ringTip),
        (.pinky, .littlePIP, .littleTip)
    ]

    static func pose(from points: [VNHumanHandPoseObservation.JointName: CGPoint]) -> HandPose? {
        guard let wrist = points[.wrist], let knuckle = points[.middleMCP] else { return nil }

        var sx = 0.0
        var sy = 0.0
        var n = 0
        for name in palmJoints {
            guard let p = points[name] else { continue }
            sx += p.x
            sy += p.y
            n += 1
        }
        guard n >= 3 else { return nil }

        var extended: Set<Finger> = []
        for (finger, pip, tip) in fingers {
            guard let a = points[pip], let b = points[tip] else { continue }
            // A finger is out when its tip has moved clearly past the joint
            // before it, measured from the wrist, *and* is still heading the
            // same way. Ratios, not pixels, because the hand's size in frame
            // changes with distance. The direction check keeps a hand held
            // upside down (tip far from wrist, but curled back) from reading as
            // an open palm.
            let vx = b.x - wrist.x
            let vy = b.y - wrist.y
            let ux = a.x - wrist.x
            let uy = a.y - wrist.y
            let vLen = hypot(vx, vy)
            let uLen = hypot(ux, uy)
            guard uLen > 1e-6, vLen > 1e-6 else { continue }
            let cos = (vx * ux + vy * uy) / (vLen * uLen)
            if vLen > uLen * 1.07, cos > 0.45 { extended.insert(finger) }
        }

        let size = hypot(knuckle.x - wrist.x, knuckle.y - wrist.y)
        guard size > 0.008 else { return nil }

        let tip = points[.indexTip] ?? points[.middleTip]
        return HandPose(palm: CGPoint(x: sx / Double(n), y: sy / Double(n)),
                        size: size, extended: extended, tip: tip)
    }
}

// MARK: - Gestures

/// The decision layer, with no camera and no AppKit in it: poses in, actions
/// out. Every threshold here is a judgement about accidental input, so they are
/// named and commented rather than buried in the maths.
final class HandGestures {

    enum Action: Equatable {
        /// Signed like a scroll wheel: positive scrolls the content up.
        case scroll(pixels: Int)
        /// Open palm immediately brakes active smooth scrolling.
        case stopScroll
        /// History navigation: forward is Cmd+], back is Cmd+[.
        case history(forward: Bool)
    }

    /// A hand below this line is on the keyboard, not gesturing.
    static let raiseLine = 0.22
    /// Frame heights a hand must travel before it counts as a swipe.
    static let minTravel = 0.065
    static let maxStroke = 0.65          // seconds; longer is a slow drift, not a swipe
    static let minSpeed = 0.22           // frame heights per second
    /// Per-sample movement under this is a hand being held, not moved, so the
    /// stroke anchor is re-taken from here.
    static let still = 0.006
    static let dominance = 1.45          // one axis must clearly win
    static let cooldown = 0.36           // seconds between gestures
    /// Suppress opposite-direction return strokes (e.g. lowering the hand after
    /// swiping up) so resetting your hand never reverses the scroll.
    static let reboundWindow = 1.25
    static let reboundPauseStill = 0.55

    /// Camera point → screen point, y down. The camera is unmirrored, so a
    /// mirrored map is what makes "my right" mean "screen right".
    private let toScreen: (CGPoint) -> CGPoint

    private struct Trail {
        var pose: HandPose
        var prevPalm: CGPoint
        var strokeStart: (t: TimeInterval, p: CGPoint)?
        var stillSince: TimeInterval?
        var lastSeen: TimeInterval
    }

    private var trails: [Trail] = []
    private var cooldownUntil: TimeInterval = 0
    private var lastSwipe: (horizontal: Bool, positive: Bool, at: TimeInterval)?

    init(toScreen: @escaping (CGPoint) -> CGPoint) {
        self.toScreen = toScreen
    }

    func reset() {
        trails.removeAll()
        cooldownUntil = 0
        lastSwipe = nil
    }

    func feed(_ poses: [HandPose], at t: TimeInterval) -> [Action] {
        updateTrails(poses, at: t)

        // The open palm is the brake: immediately stop any active scroll,
        // forget any stroke in progress, and block swipes while it is shown.
        if poses.contains(where: { $0.isOpenPalm }) {
            for i in trails.indices {
                trails[i].strokeStart = nil
                trails[i].stillSince = nil
            }
            lastSwipe = nil
            return [.stopScroll]
        }

        guard t >= cooldownUntil else { return [] }

        for i in trails.indices {
            let trail = trails[i]
            guard trail.pose.canSwipe,
                  trail.pose.palm.y > Self.raiseLine,
                  let start = trail.strokeStart else { continue }

            let dx = trail.pose.palm.x - start.p.x
            let dy = trail.pose.palm.y - start.p.y
            let dt = t - start.t
            let travel = hypot(dx, dy)

            guard dt >= 0.05 else { continue }

            // Too long to be a swipe: restart from here so a slow drift never
            // accumulates into a jump.
            if dt > Self.maxStroke {
                trails[i].strokeStart = (t, trail.pose.palm)
                trails[i].stillSince = t
                continue
            }

            // Held still: re-anchor, so the next movement is measured from where
            // it actually begins. A long deliberate hold (>= 0.55s) clears any
            // previous rebound lock so the user can reverse direction cleanly.
            if travel < Self.still {
                let since = trail.stillSince ?? t
                trails[i].stillSince = since
                if t - since >= Self.reboundPauseStill {
                    lastSwipe = nil
                }
                trails[i].strokeStart = (t, trail.pose.palm)
                continue
            }
            if let since = trail.stillSince, t - since >= Self.reboundPauseStill {
                lastSwipe = nil
            }
            trails[i].stillSince = nil

            let speed = travel / dt
            guard speed >= Self.minSpeed, travel >= Self.minTravel else { continue }

            let horizontal = abs(dx) > abs(dy) * Self.dominance
            let vertical = abs(dy) > abs(dx) * Self.dominance
            guard horizontal || vertical else { continue }   // diagonal: repositioning

            let positive = vertical ? (dy > 0) : (dx > 0)
            if let last = lastSwipe,
               t - last.at < Self.reboundWindow,
               last.horizontal == horizontal,
               last.positive != positive {
                // Rebound / return drop after a swipe: ignore it instead of
                // reversing the scroll or page jump.
                trails[i].strokeStart = (t, trail.pose.palm)
                continue
            }

            let action: Action
            if vertical {
                // A faster swipe scrolls further: the amount is the user's
                // speed, only the delivery is ours. Hand up (dy > 0, y-up
                // frame) scrolls the page down, matching a trackpad with
                // natural scrolling.
                let amount = min(1600, max(140, speed * 900))
                action = .scroll(pixels: Int((dy > 0 ? -amount : amount).rounded()))
            } else {
                // Camera is unmirrored: larger x is the user's left, and the
                // request was left = forward.
                action = .history(forward: dx > 0)
            }
            lastSwipe = (horizontal: horizontal, positive: positive, at: t)
            cooldownUntil = t + Self.cooldown
            for j in trails.indices {
                trails[j].strokeStart = nil
                trails[j].stillSince = nil
            }
            return [action]
        }

        return []
    }

    // MARK: Stroke bookkeeping

    private func updateTrails(_ poses: [HandPose], at t: TimeInterval) {
        var remaining = trails
        var next: [Trail] = []

        for pose in poses {
            var best: Int?
            var bestDistance = 0.22
            for (i, trail) in remaining.enumerated() {
                let d = hypot(trail.pose.palm.x - pose.palm.x,
                              trail.pose.palm.y - pose.palm.y)
                if d < bestDistance { bestDistance = d; best = i }
            }
            if let i = best {
                var trail = remaining.remove(at: i)
                let step = hypot(pose.palm.x - trail.prevPalm.x,
                                 pose.palm.y - trail.prevPalm.y)
                trail.prevPalm = pose.palm
                trail.pose = pose
                trail.lastSeen = t
                if step < Self.still {
                    trail.stillSince = trail.stillSince ?? t
                } else {
                    trail.stillSince = nil
                }
                // A stroke starts when an active pointing hand is raised and
                // cooldown has ended (never mid-follow-through of the last swipe).
                // Relaxing/closing fingers or lowering below raiseLine resets
                // the stroke cleanly.
                if !pose.canSwipe || pose.palm.y <= Self.raiseLine || t < cooldownUntil {
                    trail.strokeStart = nil
                    if pose.palm.y <= Self.raiseLine {
                        lastSwipe = nil
                    }
                } else if trail.strokeStart == nil {
                    trail.strokeStart = (t, pose.palm)
                }
                next.append(trail)
            } else {
                let eligible = pose.canSwipe && pose.palm.y > Self.raiseLine && t >= cooldownUntil
                next.append(Trail(pose: pose,
                                  prevPalm: pose.palm,
                                  strokeStart: eligible ? (t, pose.palm) : nil,
                                  stillSince: t,
                                  lastSeen: t))
            }
        }

        // A single missed detection should not throw away a stroke in progress.
        // Unmatched trails linger, stale, for a quarter of a second: too short
        // to fire a gesture (their pose never advances), long enough to rejoin.
        for trail in remaining where t - trail.lastSeen <= 0.25 {
            next.append(trail)
        }

        trails = next
    }
}

// MARK: - Vision

/// Runs one hand-pose pass on a frame. Kept separate so the cost is obvious and
/// the request is only ever allocated while hand control is on.
final class HandSensor {
    private let request = VNDetectHumanHandPoseRequest()

    init() {
        request.maximumHandCount = 2
    }

    func read(_ pixel: CVPixelBuffer) -> [HandPose] {
        let handler = VNImageRequestHandler(cvPixelBuffer: pixel, orientation: .up)
        do {
            try handler.perform([request])
        } catch {
            return []
        }

        let observations = request.results ?? []
        return observations.compactMap { observation in
            var points: [VNHumanHandPoseObservation.JointName: CGPoint] = [:]
            guard let recognized = try? observation.recognizedPoints(.all) else { return nil }
            for (name, point) in recognized where point.confidence > 0.3 {
                points[name] = point.location
            }
            return HandReader.pose(from: points)
        }
    }
}

// MARK: - 120 Hz scroll

/// Emits scroll events at 120 Hz with an ease-out, so a swipe arrives as motion
/// rather than one jump. Speed is the user's, duration is ours.
final class ScrollDriver {
    private var timer: DispatchSourceTimer?
    private var total: Double = 0
    private var sent: Double = 0
    private var elapsed: Double = 0
    private var duration: Double = 0.3

    private let queue = DispatchQueue(label: "june.scroll", qos: .userInteractive)

    func push(pixels: Int) {
        queue.async {
            self.total += Double(pixels)
            self.duration = min(0.6, 0.26 + abs(Double(pixels)) / 5200)
            self.elapsed = 0
            self.start()
        }
    }

    func stop() {
        queue.async {
            self.timer?.cancel()
            self.timer = nil
            self.total = 0
            self.sent = 0
        }
    }

    private func start() {
        guard timer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: 1.0 / 120.0, leeway: .milliseconds(1))
        timer.setEventHandler { [weak self] in self?.tick() }
        self.timer = timer
        timer.resume()
    }

    private func tick() {
        elapsed += 1.0 / 120.0
        let t = min(1, elapsed / duration)
        // 1 - (1 - t)³: fast start, long soft tail.
        let eased = 1 - pow(1 - t, 3)
        let want = total * eased
        let step = want - sent
        sent = want

        let whole = Int(step.rounded())
        if whole != 0 { post(whole) }

        if t >= 1 {
            let rest = Int((total - sent).rounded())
            if rest != 0 { post(rest) }
            sent = total
            timer?.cancel()
            timer = nil
            total = 0
            sent = 0
        }
    }

    private func post(_ amount: Int) {
        guard let event = CGEvent(scrollWheelEvent2Source: nil,
                                  units: .pixel,
                                  wheelCount: 1,
                                  wheel1: Int32(amount),
                                  wheel2: 0,
                                  wheel3: 0) else { return }
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        event.post(tap: .cghidEventTap)
    }
}

// MARK: - Controller

/// Owns the sensor, the gesture decisions, and the 120 Hz scroll driver.
/// Everything runs on the camera queue except UI, which is main-only.
final class HandController {
    private static let enabledKey = "june.hands.enabled"

    /// Called on main with a short status line.
    var onSay: ((String, HUD.Style, TimeInterval, String?) -> Void)?

    private let lock = NSLock()
    private var _enabled: Bool

    /// On by default: the camera is already running when JUNE is, so the only
    /// extra cost is one Vision pass. The menu switch turns it off.
    var enabled: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _enabled }
        set {
            lock.lock()
            let changed = _enabled != newValue
            _enabled = newValue
            lock.unlock()
            guard changed else { return }
            UserDefaults.standard.set(newValue, forKey: Self.enabledKey)
            if !newValue {
                gestures.reset()
                scroll.stop()
            }
        }
    }

    private let sensor = HandSensor()
    private let gestures: HandGestures
    private let scroll = ScrollDriver()

    private var lastRun: TimeInterval = 0
    /// 24 Hz is the compromise: fast enough to time a swipe, half the Vision
    /// passes of the 30 fps camera.
    private let interval: TimeInterval = 1.0 / 24.0

    init() {
        gestures = HandGestures { point in
            // Mirrored map: my right is screen right, and y flips to y-down.
            CGPoint(x: 1 - point.x, y: 1 - point.y)
        }
        _enabled = (UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool) ?? true
    }

    /// Called from the camera queue for every frame.
    func process(pixel: CVPixelBuffer, at time: TimeInterval) {
        guard enabled, time - lastRun >= interval else { return }
        lastRun = time

        let poses = sensor.read(pixel)
        for action in gestures.feed(poses, at: time) { perform(action) }
    }

    private func perform(_ action: HandGestures.Action) {
        switch action {
        case .scroll(let pixels):
            scroll.push(pixels: pixels)

        case .stopScroll:
            scroll.stop()

        case .history(let forward):
            // Cmd+] / Cmd+[ are history forward and back in browsers and Finder.
            _ = Keys.command(forward ? "]" : "[")
            say(forward ? "Forward" : "Back", .info, hold: 1.0)
        }
    }

    private func say(_ text: String, _ style: HUD.Style,
                     hold: TimeInterval = 1.4, detail: String? = nil) {
        DispatchQueue.main.async {
            self.onSay?(text, style, hold, detail)
        }
    }
}
