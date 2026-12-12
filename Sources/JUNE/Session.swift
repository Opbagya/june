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

    func say(_ text: String, style: HUD.Style = .info, hold: TimeInterval = 2.0, detail: String? = nil) {
        hud.show(text, style: style, duration: hold, detail: detail)
        gaze.notifyHUDVisible()
    }

    var modeLabel: String {
        dictating ? "dictating" : "listening"
    }
}

/// Fuses mic chassis-thump impulses with camera lid-shake impulses within a
/// tight time window so speech or head movement alone never triggers a touch.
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

    func recordCamera(at date: Date = Date(), strength: Double) -> Bool {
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
