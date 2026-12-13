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
    /// Motion-first swipe eligibility: any raised hand that is not an open
    /// palm brake. Accepts 1, 2, or 3 fingers and slightly curled flicks.
    var canSwipe: Bool { !isOpenPalm }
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
            if vLen > uLen * 1.12, cos > 0.55 { extended.insert(finger) }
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
        /// Circular dial motion adjusts volume in 5% steps.
        case volume(delta: Float)
        case beginRect(CGRect)
        case updateRect(CGRect, progress: Double)
        case confirmRect(CGRect)
        case cancelRect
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
    /// swiping up) for this long unless the user paused still first.
    static let reboundWindow = 0.85
    static let reboundPauseStill = 0.14
    /// Two fists must stay this still for this long before the shot is taken.
    static let rectHold = 0.9
    /// Palms may wander this far (normalised screen, sum of both axes) and still
    /// count as holding the box.
    static let rectStill = 0.025
    static let rectEntryFrames = 2
    /// A capture that is never confirmed is abandoned rather than left up.
    static let rectTimeout = 8.0

    /// Camera point → screen point, y down. The camera is unmirrored, so a
    /// mirrored map is what makes "my right" mean "screen right".
    private let toScreen: (CGPoint) -> CGPoint

    private struct Trail {
        var pose: HandPose
        var strokeStart: (t: TimeInterval, p: CGPoint)?
        var stillSince: TimeInterval?
        var pausedBeforeStroke = false
        var lastSeen: TimeInterval
    }

    private var trails: [Trail] = []
    private var cooldownUntil: TimeInterval = 0
    private var lastSwipe: (horizontal: Bool, positive: Bool, at: TimeInterval)?
    private var ringPoints: [(t: TimeInterval, p: CGPoint)] = []
    private var rectEntry = 0

    private var rectRect: CGRect?
    private var rectProgress: Double = 0
    private var rectLastSeen: TimeInterval = 0
    private var rectStartedAt: TimeInterval = 0
    private var rectLastStillAt: TimeInterval = 0
    private var rectLastBox: CGRect?

    init(toScreen: @escaping (CGPoint) -> CGPoint) {
        self.toScreen = toScreen
    }

    func reset() {
        trails.removeAll()
        cooldownUntil = 0
        lastSwipe = nil
        ringPoints.removeAll()
        rectEntry = 0
        clearRect()
    }

    private func clearRect() {
        rectRect = nil
        rectLastBox = nil
        rectProgress = 0
    }

    func feed(_ poses: [HandPose], at t: TimeInterval) -> [Action] {
        updateTrails(poses, at: t)

        if rectRect != nil { return rectActions(poses, at: t) }

        // The open palm is the brake: immediately stop any active scroll,
        // forget any stroke in progress, and block swipes while it is shown.
        if poses.contains(where: { $0.isOpenPalm }) {
            for i in trails.indices {
                trails[i].strokeStart = nil
                trails[i].stillSince = nil
                trails[i].pausedBeforeStroke = false
            }
            ringPoints.removeAll()
            rectEntry = 0
            return [.stopScroll]
        }

        // Two raised fists on opposite sides begin a capture rectangle. Fists
        // stand in for a pinch because a pinch's own fingers read as a fist from
        // the camera's point of view.
        let twoFists = poses.count == 2
            && poses.allSatisfy { $0.isFist || $0.extended.count <= 1 }
            && poses.allSatisfy { $0.palm.y > 0.35 }
            && abs(poses[0].palm.x - poses[1].palm.x) > 0.15

        if rectEntry > 0 || twoFists {
            ringPoints.removeAll()
            if twoFists {
                rectEntry += 1
                if rectEntry >= Self.rectEntryFrames {
                    let box = beginRect(poses, at: t)
                    return [.beginRect(box)]
                }
            } else {
                rectEntry = 0
            }
            return []
        }

        if poses.count == 1, poses[0].canSwipe, poses[0].palm.y > Self.raiseLine {
            ringPoints.append((t, toScreen(poses[0].pointer)))
            ringPoints.removeAll { t - $0.t > 0.75 }
        } else {
            ringPoints.removeAll()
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
                trails[i].pausedBeforeStroke = false
                continue
            }

            // Held still: re-anchor, so the next movement is measured from where
            // it actually begins (and mark deliberate pause for rebound reset).
            if travel < Self.still {
                let since = trail.stillSince ?? t
                trails[i].stillSince = since
                if t - since >= Self.reboundPauseStill {
                    trails[i].pausedBeforeStroke = true
                }
                trails[i].strokeStart = (t, trail.pose.palm)
                continue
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
               last.positive != positive,
               !trail.pausedBeforeStroke {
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
            ringPoints.removeAll()
            for j in trails.indices {
                trails[j].strokeStart = nil
                trails[j].stillSince = nil
                trails[j].pausedBeforeStroke = false
            }
            return [action]
        }

        if let delta = detectCircleVolume() {
            ringPoints.removeAll()
            cooldownUntil = t + 0.28
            for j in trails.indices { trails[j].strokeStart = nil }
            return [.volume(delta: delta)]
        }

        return []
    }

    private func detectCircleVolume() -> Float? {
        guard ringPoints.count >= 8 else { return nil }
        let pts = ringPoints.map(\.p)
        let cx = pts.reduce(0.0) { $0 + Double($1.x) } / Double(pts.count)
        let cy = pts.reduce(0.0) { $0 + Double($1.y) } / Double(pts.count)

        var pathLength = 0.0
        var swept = 0.0
        var posSteps = 0
        var negSteps = 0
        var maxR = 0.0

        for i in 0..<(pts.count - 1) {
            let ax = Double(pts[i].x) - cx
            let ay = Double(pts[i].y) - cy
            let bx = Double(pts[i + 1].x) - cx
            let by = Double(pts[i + 1].y) - cy
            let ra = hypot(ax, ay)
            let rb = hypot(bx, by)
            maxR = max(maxR, max(ra, rb))
            pathLength += hypot(Double(pts[i + 1].x - pts[i].x),
                                Double(pts[i + 1].y - pts[i].y))
            guard ra > 0.01, rb > 0.01 else { continue }
            let dTheta = atan2(ax * by - ay * bx, ax * bx + ay * by)
            swept += dTheta
            if dTheta > 0.04 { posSteps += 1 }
            else if dTheta < -0.04 { negSteps += 1 }
        }

        guard maxR >= 0.014, maxR <= 0.16, pathLength >= 0.10 else { return nil }
        let straight = hypot(Double(pts.last!.x - pts.first!.x),
                             Double(pts.last!.y - pts.first!.y))
        guard pathLength > straight * 1.65 else { return nil }
        guard abs(swept) >= 2.6 else { return nil }

        let totalDirectional = posSteps + negSteps
        guard totalDirectional >= 4 else { return nil }
        let dominant = swept > 0 ? posSteps : negSteps
        guard Double(dominant) / Double(totalDirectional) >= 0.70 else { return nil }

        // In screen space (x right, y down), positive swept angle is clockwise -> volume up.
        return swept > 0 ? 0.05 : -0.05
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
                trail.pose = pose
                trail.lastSeen = t
                // A stroke starts when a still hand begins to move.
                if !pose.canSwipe || pose.palm.y <= Self.raiseLine {
                    trail.strokeStart = nil
                    trail.stillSince = nil
                    trail.pausedBeforeStroke = false
                } else if trail.strokeStart == nil {
                    trail.strokeStart = (t, pose.palm)
                    trail.stillSince = t
                    trail.pausedBeforeStroke = false
                }
                next.append(trail)
            } else {
                next.append(Trail(pose: pose,
                                  strokeStart: pose.canSwipe ? (t, pose.palm) : nil,
                                  stillSince: pose.canSwipe ? t : nil,
                                  pausedBeforeStroke: false,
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

    // MARK: Capture rectangle

    private func beginRect(_ poses: [HandPose], at t: TimeInterval) -> CGRect {
        rectEntry = 0
        let box = rectangle(poses)
        rectRect = box
        rectLastBox = box
        rectProgress = 0
        rectStartedAt = t
        rectLastStillAt = t
        rectLastSeen = t
        return box
    }

    private func rectActions(_ poses: [HandPose], at t: TimeInterval) -> [Action] {
        guard rectRect != nil else { return [] }

        // An open palm, or losing a hand, cancels rather than captures. A
        // screenshot is easy to retake; a wrong one is not.
        if poses.count < 2 || poses.contains(where: { $0.isOpenPalm }) {
            if t - rectLastSeen > 0.35 || poses.contains(where: { $0.isOpenPalm }) {
                clearRect()
                return [.cancelRect]
            }
            return []
        }

        rectLastSeen = t
        if t - rectStartedAt > Self.rectTimeout {
            clearRect()
            return [.cancelRect]
        }

        let box = rectangle(poses)
        rectRect = box

        // Stillness is the palms not moving, measured against the previous box
        // so the hold clock only advances once the hands have settled.
        let drift: Double = if let prev = rectLastBox {
            Double(abs(box.minX - prev.minX) + abs(box.minY - prev.minY))
                + Double(abs(box.width - prev.width) + abs(box.height - prev.height))
        } else {
            .infinity
        }

        if drift < Self.rectStill {
            rectProgress = min(1, rectProgress + (t - rectLastStillAt) / Self.rectHold)
            rectLastStillAt = t
        } else {
            rectLastBox = box
            rectProgress = 0
            rectLastStillAt = t
        }

        if rectProgress >= 1 {
            clearRect()
            return [.confirmRect(box)]
        }
        return [.updateRect(box, progress: rectProgress)]
    }

    /// The box spanned by two palms, padded by the hands' own size so the
    /// selection starts just outside the fingers.
    private func rectangle(_ poses: [HandPose]) -> CGRect {
        guard poses.count >= 2 else { return CGRect(x: 0, y: 0, width: 0.04, height: 0.04) }
        let a = toScreen(poses[0].palm)
        let b = toScreen(poses[1].palm)
        let pad = min(0.06, max(0.012, (poses.map(\.size).max() ?? 0.02) * 1.4))
        var rect = CGRect(x: min(a.x, b.x) - pad, y: min(a.y, b.y) - pad,
                          width: abs(a.x - b.x) + pad * 2,
                          height: abs(a.y - b.y) + pad * 2)
        rect = rect.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        // A few pixels either way is a mis-fire, not a screenshot.
        if rect.width < 0.04 {
            rect.origin.x = min(max(0, rect.origin.x), 0.96)
            rect.size.width = 0.04
        }
        if rect.height < 0.04 {
            rect.origin.y = min(max(0, rect.origin.y), 0.96)
            rect.size.height = 0.04
        }
        return rect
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

// MARK: - Selection overlay

final class RectOverlay {
    private let panel: NSPanel
    private let view: RectView

    init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
                        styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: true)
        panel.level = .screenSaver
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        view = RectView(frame: .zero)
        panel.contentView = view
    }

    func show(_ normalized: CGRect, progress: Double) {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        if panel.frame != screen.frame { panel.setFrame(screen.frame, display: false) }
        view.frame = NSRect(origin: .zero, size: screen.frame.size)
        view.normalized = normalized
        view.progress = progress
        view.needsDisplay = true
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    func hide() {
        if panel.isVisible { panel.orderOut(nil) }
    }
}

private final class RectView: NSView {
    var normalized: CGRect = .zero
    var progress: Double = 0

    override func draw(_ dirtyRect: NSRect) {
        let w = bounds.width
        let h = bounds.height
        let rect = NSRect(x: normalized.minX * w,
                          y: (1 - normalized.maxY) * h,
                          width: normalized.width * w,
                          height: normalized.height * h)

        // Everything outside the selection is dimmed, so the shot's edge is
        // obvious without drawing a heavy frame around the whole screen.
        let mask = NSBezierPath(rect: bounds)
        mask.append(NSBezierPath(rect: rect))
        mask.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.26).setFill()
        mask.fill()

        let border = NSBezierPath(rect: rect)
        border.lineWidth = 1.5
        NSColor.white.withAlphaComponent(0.92).setStroke()
        border.stroke()

        let inner = NSBezierPath(rect: rect.insetBy(dx: 1, dy: 1))
        inner.lineWidth = 1
        NSColor.black.withAlphaComponent(0.35).setStroke()
        inner.stroke()

        // Hold progress sits just above the box, out of the way of the subject.
        if progress > 0.01 {
            let bar = NSRect(x: rect.minX, y: rect.maxY + 8,
                             width: rect.width * min(1, progress), height: 3)
            NSColor.white.withAlphaComponent(0.85).setFill()
            NSBezierPath(roundedRect: bar, xRadius: 1.5, yRadius: 1.5).fill()
        }

        let scale = window?.backingScaleFactor ?? 2
        let caption = progress > 0.01
            ? "Hold still to capture"
            : String(format: "Move your fists to frame it  ·  %d × %d px",
                     Int(rect.width * w * scale), Int(rect.height * h * scale))
        draw(caption, at: NSPoint(x: rect.minX + 2, y: rect.maxY + 14))
        _ = dirtyRect
    }

    private func draw(_ text: String, at origin: NSPoint) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.white.withAlphaComponent(0.92)
        ]
        let size = (text as NSString).size(withAttributes: attributes)
        let plate = NSRect(x: origin.x - 6, y: origin.y - 3,
                           width: size.width + 12, height: size.height + 6)
        NSColor.black.withAlphaComponent(0.55).setFill()
        NSBezierPath(roundedRect: plate, xRadius: 4, yRadius: 4).fill()
        (text as NSString).draw(at: origin, withAttributes: attributes)
    }
}

// MARK: - Screen capture

enum Shot {
    /// Screenshots live inside JUNE's own folder, not on the Desktop: Desktop is
    /// TCC-protected, and a second permission prompt for a file we also put on
    /// the clipboard would be noise. The menu opens this folder.
    static var folder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory,
                                            in: .userDomainMask)[0]
        return base.appendingPathComponent("JUNE/Shots", isDirectory: true)
    }

    /// Screen recording is a separate permission from Accessibility, asked for
    /// the first time a rectangle is confirmed.
    static func permission() -> Bool {
        if CGPreflightScreenCaptureAccess() { return true }
        return CGRequestScreenCaptureAccess()
    }

    static func capture(_ normalized: CGRect) -> URL? {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return nil }
        let frame = screen.frame
        let rect = CGRect(x: normalized.minX * frame.width,
                          y: (1 - normalized.maxY) * frame.height,
                          width: normalized.width * frame.width,
                          height: normalized.height * frame.height)
        guard rect.width >= 40, rect.height >= 40 else { return nil }
        // The window list takes global coordinates with the origin at the top
        // left of the main display, y down.
        guard let image = CGWindowListCreateImage(rect, .optionOnScreenOnly,
                                                  kCGNullWindowID, [.bestResolution])
        else { return nil }

        let stamp = ISO8601DateFormatter().string(from: Date())
            .replacingOccurrences(of: ":", with: "-")
        let url = folder.appendingPathComponent("JUNE Shot \(stamp).png")
        try? FileManager.default.createDirectory(at: folder,
                                                 withIntermediateDirectories: true)
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }

        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects([NSImage(cgImage: image,
                                         size: NSSize(width: image.width,
                                                      height: image.height))])
        return url
    }
}

// MARK: - Controller

/// Owns the sensor, the gesture decisions, the scroll driver and the selection
/// overlay. Everything runs on the camera queue except UI, which is main-only.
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
                DispatchQueue.main.async { self.overlay.hide() }
            }
        }
    }

    private let sensor = HandSensor()
    private let gestures: HandGestures
    private let scroll = ScrollDriver()
    private let overlay = RectOverlay()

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

        case .volume(let delta):
            let current = Audio.volume ?? 0.5
            let next = max(0, min(1, current + delta))
            Audio.setVolume(next)
            let percent = Int((next * 100).rounded())
            say("Volume \(percent)%", .info, hold: 1.2)

        case .beginRect(let rect):
            DispatchQueue.main.async { self.overlay.show(rect, progress: 0) }
            say("Move your fists to frame the shot", .info, hold: 1.6)

        case .updateRect(let rect, let progress):
            DispatchQueue.main.async { self.overlay.show(rect, progress: progress) }

        case .confirmRect(let rect):
            DispatchQueue.main.async {
                self.overlay.hide()
                // One frame without the overlay before the capture, so the
                // border never ends up in the image.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                    self.capture(rect)
                }
            }

        case .cancelRect:
            DispatchQueue.main.async { self.overlay.hide() }
        }
    }

    private func capture(_ rect: CGRect) {
        guard Shot.permission() else {
            say("Allow Screen Recording to take shots", .warn, hold: 3.2)
            return
        }
        if let url = Shot.capture(rect) {
            say("Screenshot copied", .success, hold: 2.2, detail: url.lastPathComponent)
        } else {
            say("Could not capture that area", .error, hold: 2.0)
        }
    }

    private func say(_ text: String, _ style: HUD.Style,
                     hold: TimeInterval = 1.4, detail: String? = nil) {
        DispatchQueue.main.async {
            self.onSay?(text, style, hold, detail)
        }
    }
}
