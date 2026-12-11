import AppKit

/// `JUNE --hud-demo` shows the pill for a few seconds and exits. Used for
/// screenshots and checking spacing without touching permissions.
final class HUDDemoDelegate: NSObject, NSApplicationDelegate {
    private let hud = HUD()

    func applicationDidFinishLaunching(_ notification: Notification) {
        hud.show("Closed \u{201C}LinkedIn \u{2014} Feed\u{201D}",
                 style: .success,
                 duration: 20,
                 detail: "238 ms to act  \u{00B7}  stt 191  \u{00B7}  act 12")

        DispatchQueue.main.asyncAfter(deadline: .now() + 21) {
            NSApp.terminate(nil)
        }
    }
}

/// `JUNE --gaze-demo` shows the live dot from the saved model, full screen and
/// click-through-free, so a calibration can be checked without redoing it.
final class GazeDemoDelegate: NSObject, NSApplicationDelegate {
    private var window: CalibrationWindow!
    private var canvas: CalibrationCanvas!
    private let tracker = GazeTracker()

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }

        canvas = CalibrationCanvas(frame: screen.frame)
        window = CalibrationWindow(contentRect: screen.frame,
                                   styleMask: [.borderless],
                                   backing: .buffered,
                                   defer: false)
        window.level = .screenSaver
        window.isOpaque = true
        window.backgroundColor = .white
        window.hasShadow = false
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        window.isReleasedWhenClosed = false
        window.contentView = canvas
        window.onEscape = { [weak self] in
            self?.tracker.stop()
            NSApp.terminate(nil)
        }
        window.onTogglePreview = { [weak self] in
            guard let self else { return }
            self.canvas.showDebugPreview.toggle()
            self.canvas.needsDisplay = true
        }

        canvas.reset()
        canvas.message = GazeModelStore.exists
            ? "Move your eyes around the screen"
            : "No model yet \u{2014} calibrate in Setup"
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        // The camera runs even without a model: the counter is the proof that
        // frames and eyes are arriving, which is a different question from
        // whether the mapping is any good.
        tracker.onGaze = { [weak self] point, found, provisional in
            guard let self else { return }
            self.canvas.gaze = point
            self.canvas.faceFound = found
            self.canvas.provisional = provisional
            if let point { self.canvas.addTrail(point) }
            self.canvas.needsDisplay = true
        }

        tracker.onCounters = { [weak self] faces, eyes, total in
            self?.canvas.stats = String(
                format: "camera %.0f/s  \u{00B7}  face %.0f/s  \u{00B7}  eyes %.0f/s",
                Double(total) * 2, Double(faces) * 2, Double(eyes) * 2)
            self?.canvas.needsDisplay = true
        }

        tracker.onDebug = { [weak self] snapshot in
            self?.canvas.debugFrame = snapshot
            self?.canvas.needsDisplay = true
        }

        guard tracker.start() else {
            canvas.message = "Camera access is off"
            canvas.needsDisplay = true
            return
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        tracker.stop()
    }
}

/// `JUNE --calibration-demo` draws the real calibration canvas with a synthetic
/// gaze trail. No camera, no permissions.
final class CalibrationDemoDelegate: NSObject, NSApplicationDelegate {
    private var window: CalibrationWindow!
    private var canvas: CalibrationCanvas!
    private var timer: Timer?
    private var startedAt = Date()

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }

        canvas = CalibrationCanvas(frame: screen.frame)
        window = CalibrationWindow(contentRect: screen.frame,
                                   styleMask: [.borderless],
                                   backing: .buffered,
                                   defer: false)
        window.level = .screenSaver
        window.isOpaque = true
        window.backgroundColor = .white
        window.hasShadow = false
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        window.isReleasedWhenClosed = false
        window.contentView = canvas
        window.onEscape = { NSApp.terminate(nil) }

        canvas.reset()
        canvas.message = "Follow the dot with your eyes"
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        startedAt = Date()
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer

        DispatchQueue.main.asyncAfter(deadline: .now() + 16) { NSApp.terminate(nil) }
    }

    private func tick() {
        let elapsed = Date().timeIntervalSince(startedAt)
        let lead: TimeInterval = 2.2
        let duration: TimeInterval = 10

        if elapsed < lead { return }
        let t = elapsed - lead
        if t >= duration { return }

        canvas.message = nil
        let (point, progress) = CalibrationPath.point(at: t, duration: duration)
        canvas.guide = point
        canvas.progress = progress
        let gaze = CGPoint(x: point.x + sin(t * 2.7) * 0.012 + 0.004,
                           y: point.y + cos(t * 2.1) * 0.010)
        canvas.gaze = gaze
        canvas.faceFound = true
        canvas.provisional = t < duration * 0.40
        canvas.stats = String(format: "eyes 17/s  \u{00B7}  %d frames  \u{00B7}  camera 19/s",
                              Int(t * 19))
        canvas.addTrail(gaze)
        canvas.needsDisplay = true
    }
}
