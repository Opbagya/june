import AppKit

/// Shared state. One process, one session; everything else points at this.
final class Session {
    enum AdjustTarget {
        case none, brightness, volume
    }

    var listening = true
    var dictating = false
    var showGazeDot = true
    var lidTapTouch = true
    /// In-memory only. Nothing is ever written to disk.
    var lastHeard = ""
    var lastGaze: CGPoint?
    private var gazeHistory: [(at: Date, point: CGPoint)] = []
    var lastAdjust: AdjustTarget = .none
    var startedAt = Date()

    let showLatency = ProcessInfo.processInfo.environment["JUNE_LATENCY"] == "1"

    let hud = HUD()
    let gazeDot = GazeOverlay()
    let gaze = GazeTracker()
    let tapFusion = TapFusion()
    let journal = UndoJournal()
    let speech = SpeechEngine()
    lazy var actions = Actions(session: self)
    let dictation = Dictation()

    func recordGaze(_ point: CGPoint?, at date: Date = Date()) {
        lastGaze = point
        guard let point else { return }
        gazeHistory.append((date, point))
        gazeHistory.removeAll { date.timeIntervalSince($0.at) > 0.85 }
        if gazeHistory.count > 20 {
            gazeHistory.removeFirst(gazeHistory.count - 20)
        }
    }

    /// Returns the median gaze from 80–550 ms before a physical lid tap so the
    /// tap's own camera shake or finger motion doesn't pull the target sideways.
    func stablePreTapGaze(before tapDate: Date = Date()) -> CGPoint? {
        let pre = gazeHistory.filter {
            let dt = tapDate.timeIntervalSince($0.at)
            return dt >= 0.08 && dt <= 0.55
        }
        guard pre.count >= 2 else { return lastGaze }
        let xs = pre.map { $0.point.x }.sorted()
        let ys = pre.map { $0.point.y }.sorted()
        return CGPoint(x: xs[xs.count / 2], y: ys[ys.count / 2])
    }

    func say(_ text: String, style: HUD.Style = .info, hold: TimeInterval = 2.0, detail: String? = nil) {
        hud.show(text, style: style, duration: hold, detail: detail)
        gaze.notifyHUDVisible()
    }

    var modeLabel: String {
        dictating ? "dictating" : "listening"
    }
}

/// Fuses mic chassis-thump impulses with camera lid-shake impulses within a
/// tight time window, while allowing crisp symmetric corner-shake bursts when
/// tapping the glass silently.
final class TapFusion {
    private var lastMic: (at: Date, strength: Double)?
    private var lastCam: (at: Date, strength: Double)?
    private var lastFired: Date = .distantPast

    let window: TimeInterval = 0.22
    let cooldown: TimeInterval = 0.65

    func recordMic(at date: Date = Date(), strength: Double) -> Bool {
        lastMic = (date, strength)
        return check(now: date)
    }

    func recordCamera(at date: Date = Date(), strength: Double, rigidBurst: Bool = false) -> Bool {
        // Camera background-strip shake fires directly on a crisp tap impulse
        // (touches on glass rarely produce an audible microphone thump).
        if rigidBurst, date.timeIntervalSince(lastFired) >= cooldown {
            lastFired = date
            lastMic = nil
            lastCam = nil
            return true
        }
        lastCam = (date, strength)
        return check(now: date)
    }

    func reset() {
        lastMic = nil
        lastCam = nil
    }

    private func check(now: Date) -> Bool {
        guard let m = lastMic, let c = lastCam else { return false }
        guard abs(m.at.timeIntervalSince(c.at)) <= window,
              now.timeIntervalSince(m.at) <= window,
              now.timeIntervalSince(c.at) <= window,
              now.timeIntervalSince(lastFired) >= cooldown else {
            return false
        }
        lastFired = now
        lastMic = nil
        lastCam = nil
        return true
    }
}
