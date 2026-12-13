import AppKit

/// `JUNE --hud-demo` shows the pill for a few seconds and exits. Used for
/// screenshots and checking spacing without touching permissions.
final class HUDDemoDelegate: NSObject, NSApplicationDelegate {
    private let hud = HUD()

    func applicationDidFinishLaunching(_ notification: Notification) {
        hud.show("open the dustbin",
                 style: .success,
                 duration: 20,
                 detail: "Opened Trash")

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
        let duration: TimeInterval = 10.0
        let p = min(1, elapsed / duration)

        let targets = CalibrationPath.targets
        let doneCount = min(targets.count, Int(p * 10.0))

        canvas.showTargets = true
        canvas.targets = targets
        canvas.activeIndex = doneCount < targets.count ? doneCount : nil
        canvas.completedCount = doneCount
        canvas.guide = doneCount < targets.count ? targets[doneCount].point : nil
        canvas.progress = p
        canvas.testLabel = "Calibration"
        canvas.message = doneCount < targets.count ? "Look at \(targets[doneCount].name)" : "Done"
        canvas.submessage = "20 dots on the edges, corners and across the screen."

        let angle = -Double.pi / 2 + p * 5.0 * 2 * Double.pi
        let gaze = CGPoint(x: 0.50 + 0.44 * cos(angle),
                           y: 0.50 + 0.44 * sin(angle))
        canvas.gaze = gaze
        canvas.faceFound = true
        canvas.provisional = true
        canvas.stats = String(format: "camera 19/s  \u{00B7}  face 19/s  \u{00B7}  eyes 18/s  \u{00B7}  %d frames",
                              Int(elapsed * 18))
        canvas.addTrail(gaze)
        canvas.needsDisplay = true
    }
}
