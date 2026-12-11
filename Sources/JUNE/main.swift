import AppKit

let arguments = CommandLine.arguments

// Headless checks: grammar, dictation phrases, fuzzy matching, values.
if arguments.contains("--self-test") {
    exit(SelfTest.run() ? 0 : 1)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)

// HUD-only mode, for screenshots and visual QA.
if arguments.contains("--hud-demo") {
    let demo = HUDDemoDelegate()
    app.delegate = demo
    app.run()
}

// Calibration-canvas demo, no camera required.
if arguments.contains("--calibration-demo") {
    let demo = CalibrationDemoDelegate()
    app.delegate = demo
    app.run()
}

// Live gaze from the saved model, full screen.
if arguments.contains("--gaze-demo") {
    let demo = GazeDemoDelegate()
    app.delegate = demo
    app.run()
}

let delegate = AppDelegate()
app.delegate = delegate
app.run()
