import AppKit

/// Shared state. One process, one session; everything else points at this.
final class Session {
    enum AdjustTarget {
        case none, brightness, volume
    }

    var listening = true
    var dictating = false
    var showGazeDot = true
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
    let dictation = Dictation()

    func say(_ text: String, style: HUD.Style = .info, hold: TimeInterval = 2.0, detail: String? = nil) {
        hud.show(text, style: style, duration: hold, detail: detail)
    }

    var modeLabel: String {
        dictating ? "dictating" : "listening"
    }
}
