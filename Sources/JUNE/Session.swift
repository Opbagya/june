import AppKit

/// Shared state. One process, one session; everything else points at this.
final class Session {
    enum AdjustTarget {
        case none, brightness, volume
    }

    var listening = true
    var showGazeDot = true
    var wakeWordOnly: Bool = UserDefaults.standard.bool(forKey: "june.speech.wakeWordOnly") {
        didSet { UserDefaults.standard.set(wakeWordOnly, forKey: "june.speech.wakeWordOnly") }
    }
    /// In-memory only. Nothing is ever written to disk.
    var lastHeard = ""
    var lastGaze: CGPoint?
    var lastAdjust: AdjustTarget = .none
    var startedAt = Date()

    let showLatency = ProcessInfo.processInfo.environment["JUNE_LATENCY"] == "1"

    let hud = HUD()
    let gazeDot = GazeOverlay()
    let gaze = GazeTracker()
    let edgeScroller = GazeEdgeScroller()
    let hands = HandController()
    let journal = UndoJournal()
    let speech = SpeechEngine()
    lazy var actions = Actions(session: self)
    var onRecalibrate: (() -> Actions.Outcome)?

    func say(_ text: String, style: HUD.Style = .info, hold: TimeInterval = 2.0, detail: String? = nil) {
        hud.show(text, style: style, duration: hold, detail: detail)
    }

    var modeLabel: String {
        "listening"
    }
}
