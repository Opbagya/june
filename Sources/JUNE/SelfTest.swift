import Foundation
import CoreVideo

/// Tiny dependency-free test runner. `JUNE --self-test` exercises the grammar,
/// dictation phrases and matching helpers without touching the microphone,
/// the screen or TCC.
enum SelfTest {

    private static var failures = 0
    private static var checks = 0

    static func run() -> Bool {
        grammar()
        dictation()
        fuzzy()
        gaze()
        tap()
        values()
        print("")
        print(failures == 0 ? "PASS \(checks) checks" : "FAIL \(failures)/\(checks) checks")
        return failures == 0
    }

    // MARK: - Grammar

    private static func grammar() {
        section("grammar")

        expectIntent("open Safari") {
            if case .openApp("safari") = $0 { return true }
            return false
        }
        expectIntent("Open Google Chrome.") {
            if case .openApp("google chrome") = $0 { return true }
            return false
        }
        expectIntent("launch visual studio code") {
            if case .openApp("visual studio code") = $0 { return true }
            return false
        }
        expectIntent("hey june open mail") {
            if case .openApp("mail") = $0 { return true }
            return false
        }

        for phrase in ["close the linkedin tab", "close linkedin tab",
                       "end the linkedin tab", "leave youtube alone, end the linkedin tab"] {
            expectIntent(phrase) {
                if case .closeTab(let name) = $0 { return name == "linkedin" }
                return false
            }
        }

        expectIntent("close window") { if case .closeWindow = $0 { return true }; return false }
        expectIntent("close the current tab") {
            if case .closeTab(nil) = $0 { return true }
            return false
        }
        expectIntent("close active tab") {
            if case .closeTab(nil) = $0 { return true }
            return false
        }
        check("dangling partial waits for completion", Grammar.isLikelyIncomplete("close the"))
        check("complete tab close is not incomplete", !Grammar.isLikelyIncomplete("close the current tab"))
        expectIntent("new tab") { if case .newTab = $0 { return true }; return false }
        expectIntent("open a new tab") { if case .newTab = $0 { return true }; return false }
        expectIntent("open the whatsapp tab") {
            if case .switchToTab(let name) = $0 { return name == "whatsapp" }
            return false
        }
        expectIntent("switch to linkedin tab") {
            if case .switchToTab(let name) = $0 { return name == "linkedin" }
            return false
        }
        expectIntent("recenter gaze") {
            if case .recenterGaze = $0 { return true }
            return false
        }
        expectIntent("next tab") { if case .switchTab(true) = $0 { return true }; return false }
        expectIntent("previous tab") { if case .switchTab(false) = $0 { return true }; return false }

        expectIntent("brighter") {
            if case .brightnessBy(let d) = $0 { return abs(d - 0.05) < 0.001 }
            return false
        }
        expectIntent("brightness 60") {
            if case .brightnessTo(let v) = $0 { return abs(v - 0.6) < 0.001 }
            return false
        }
        expectIntent("volume 40") {
            if case .volumeTo(let v) = $0 { return abs(v - 0.4) < 0.001 }
            return false
        }
        expectIntent("louder") {
            if case .volumeBy(let d) = $0 { return abs(d - 0.05) < 0.001 }
            return false
        }
        expectIntent("mute") { if case .mute(true) = $0 { return true }; return false }
        expectIntent("unmute") { if case .mute(false) = $0 { return true }; return false }

        expectIntent("more") {
            if case .adjust(let d) = $0 { return abs(d - 0.05) < 0.001 }
            return false
        }
        expectIntent("a bit less") {
            if case .adjust(let d) = $0 { return abs(d + 0.05) < 0.001 }
            return false
        }
        expectIntent("a lot more") {
            if case .adjust(let d) = $0 { return abs(d - 0.25) < 0.001 }
            return false
        }

        expectIntent("type hello world") {
            if case .typeText(let t) = $0 { return t == "hello world" }
            return false
        }
        expectIntent("type mode") { if case .dictate(true) = $0 { return true }; return false }
        expectIntent("stop dictating") { if case .dictate(false) = $0 { return true }; return false }
        expectIntent("undo") { if case .undo = $0 { return true }; return false }
        expectIntent("lock the screen") { if case .lock = $0 { return true }; return false }
        expectIntent("click the file menu") {
            if case .clickMenu(let name, let openOnly) = $0 { return name == "file" && openOnly }
            return false
        }

        check("conversation is not a command", Grammar.parse("what is the weather tomorrow") == nil)
        check("normalize strips wake word", Grammar.normalize("Hey June, open Safari.") == "open safari")
        check("number words", Grammar.parse("volume fifty") != nil)
        check("punctuation is tolerated", Grammar.parse("Close the LinkedIn tab!") != nil)

        expectIntent("open the dustbin") {
            if case .openApp("dustbin") = $0 { return true }
            return false
        }
        expectIntent("can you please open the Brave Browser?") {
            if case .openApp("brave browser") = $0 { return true }
            return false
        }
        expectIntent("could you go to downloads") {
            if case .openApp("downloads") = $0 { return true }
            return false
        }
        expectIntent("increase the volume") {
            if case .volumeBy(let d) = $0 { return d > 0 }
            return false
        }
        expectIntent("turn down the brightness") {
            if case .brightnessBy(let d) = $0 { return d < 0 }
            return false
        }
        expectIntent("start Spotify") {
            if case .openApp("spotify") = $0 { return true }
            return false
        }
        expectIntent("minimise Brave Browser") {
            if case .minimize("brave browser") = $0 { return true }
            return false
        }
        expectIntent("minimize this window") {
            if case .minimize(nil) = $0 { return true }
            return false
        }
        expectIntent("reduce the brightness") {
            if case .brightnessBy(let d) = $0 { return abs(d + 0.05) < 0.001 }
            return false
        }
        expectIntent("brightness down") {
            if case .brightnessBy(let d) = $0 { return abs(d + 0.05) < 0.001 }
            return false
        }
        expectIntent("volume up") {
            if case .volumeBy(let d) = $0 { return abs(d - 0.05) < 0.001 }
            return false
        }
    }

    // MARK: - Dictation

    private static func dictation() {
        section("dictation")

        expectEdit("scratch that") { if case .back = $0 { return true }; return false }
        expectEdit("Scratch that.") { if case .back = $0 { return true }; return false }
        expectEdit("delete the last word") { if case .word = $0 { return true }; return false }
        expectEdit("backspace a word") { if case .word = $0 { return true }; return false }
        expectEdit("delete the last sentence") { if case .sentence = $0 { return true }; return false }
        expectEdit("delete everything") { if case .all = $0 { return true }; return false }
        expectEdit("new line") { if case .newline = $0 { return true }; return false }
        expectEdit("new paragraph") { if case .paragraph = $0 { return true }; return false }
        expectEdit("undo") { if case .undo = $0 { return true }; return false }
        expectEdit("comma") { if case .punctuation(",") = $0 { return true }; return false }
        expectEdit("question mark") { if case .punctuation("?") = $0 { return true }; return false }

        check("ordinary speech is not an edit", Dictation.edit(for: "the meeting is at four") == nil)
        check("trailing word", Dictation.trailingWordLength("hello brave world") == 5)
        check("trailing word with space", Dictation.trailingWordLength("hello world ") == 6)
        check("trailing sentence", Dictation.trailingSentenceLength("One. Two!") == 5)
        check("trailing sentence without stop", Dictation.trailingSentenceLength("One. Two three") == 10)
    }

    // MARK: - Fuzzy

    private static func fuzzy() {
        section("fuzzy")
        check("exact", Fuzzy.score("safari", "safari") == 1000)
        check("prefix", Fuzzy.score("safa", "safari") > 600)
        check("substring", Fuzzy.score("chrome", "google chrome") > 500)
        check("token overlap", Fuzzy.score("code", "visual studio code") > 400)
        check("typo", Fuzzy.score("safri", "safari") > 600)
        check("close app typo", Fuzzy.score("scrip editor", "Script Editor") >= 620)
        check("phonetic slip bro browser -> Brave Browser",
              Fuzzy.score("bro browser", "Brave Browser") >= 500)
    }

    // MARK: - Values

    // MARK: - Gaze

    /// The fit is the part that was wrong: it learned head position and it
    /// flipped the vertical axis. Both are checkable without a camera.
    private static func gaze() {
        section("gaze")

        func feature(_ mx: Double, _ my: Double) -> [Double] {
            var f = [Double](repeating: 0, count: GazeFeatures.dimension)
            f[0] = 1
            f[1] = mx
            f[2] = my
            f[3] = mx * mx
            f[4] = my * my
            f[5] = mx * my
            f[6] = 0.35
            return f
        }

        // Simulate realistic asymmetric eye anatomy: looking UP only shifts
        // pupil -0.06 from center, while looking DOWN shifts +0.14.
        let extent = GazeExtent(centerX: 0.50, centerY: 0.50,
                                minX: 0.30, maxX: 0.70,
                                minY: 0.44, maxY: 0.64)

        func rawForTarget(_ p: CGPoint) -> (Double, Double) {
            let mx = p.x <= 0.50
                ? 0.50 + (0.50 - Double(p.x)) / 0.45 * 0.20
                : 0.50 - (Double(p.x) - 0.50) / 0.45 * 0.20
            let my = p.y <= 0.50
                ? 0.50 - (0.50 - Double(p.y)) / 0.45 * 0.06
                : 0.50 + (Double(p.y) - 0.50) / 0.45 * 0.14
            return (mx, my)
        }

        var samples: [GazeSample] = []
        let targets = CalibrationPath.buildTwentyTargets()
        for t in targets {
            let (mx, my) = rawForTarget(t.point)
            for _ in 0..<6 {
                samples.append(GazeSample(features: feature(mx, my),
                                          x: Double(t.point.x), y: Double(t.point.y)))
            }
        }
        check("test 2 has 20 targets across edges and 4 quarters", targets.count == 20)

        guard let fit = GazeModel.fit(samples, extent: extent) else {
            fail("fit returns a model")
            return
        }
        check("fit error under 3%", fit.rms < 0.03)

        func point(_ mx: Double, _ my: Double) -> CGPoint? {
            fit.model.point(feature(mx, my))
        }

        if let north = point(0.50, 0.44),
           let south = point(0.50, 0.64) {
            check("north reaches the top edge", north.y < 0.12)
            check("south reaches the bottom edge", south.y > 0.88)
        } else {
            fail("vertical edge probe")
        }

        if let west = point(0.70, 0.50),
           let east = point(0.30, 0.50) {
            check("west reaches the left edge", west.x < 0.12)
            check("east reaches the right edge", east.x > 0.88)
        } else {
            fail("horizontal edge probe")
        }

        check("eye-only features (no head pose)",
              GazeModel.dimension == GazeFeatures.dimension && GazeModel.dimension == 57)
        check("old models are refused", GazeModel.schema == 6)
        check("too few samples are refused",
              GazeModel.fit(Array(samples.prefix(20))) == nil)

        gazePixels()

        // The uncalibrated dot. Direction is the whole point: without this,
        // the first seconds feel broken even though the numbers are fine.
        let centre = GazeTracker.rough(feature(0.5, 0.5))
        let up = GazeTracker.rough(feature(0.5, 0.36))
        let right = GazeTracker.rough(feature(0.32, 0.5))
        check("rough dot: looking up moves it up", up.y < centre.y - 0.05)
        check("rough dot: gaze right moves it right", right.x > centre.x + 0.05)

        var assist = EdgeReachAssist()
        let tBase = Date()
        _ = assist.apply(CGPoint(x: 0.14, y: 0.50), now: tBase)
        let pushedLeft = assist.apply(CGPoint(x: 0.14, y: 0.50), now: tBase.addingTimeInterval(0.85))
        check("edge-reach carries sustained left gaze to outer bezel", pushedLeft.x < 0.02)
        let returned = assist.apply(CGPoint(x: 0.32, y: 0.50), now: tBase.addingTimeInterval(0.92))
        check("edge-reach releases immediately when looking back center", returned.x > 0.30)

        // 1°-2° lid/laptop move triggers background recalibration without touching stationary gaze.
        var recal = PostureRecalibrator()
        let basePose = PostureRecalibrator.Pose(faceX: 0.50, faceY: 0.45, faceWidth: 0.22, pitch: 0)
        _ = recal.feed(pose: basePose, rawGaze: CGPoint(x: 0.25, y: 0.48), now: tBase)
        check("stationary off-center reading keeps offset zero", recal.offset == .zero)

        let tiltedPose = PostureRecalibrator.Pose(faceX: 0.50, faceY: 0.475, faceWidth: 0.22, pitch: 0)
        var gotNotice = false
        for step in 1...120 {
            let t = tBase.addingTimeInterval(Double(step) * 0.06)
            if recal.feed(pose: tiltedPose, rawGaze: CGPoint(x: 0.50, y: 0.24), now: t) != nil {
                gotNotice = true
            }
        }
        check("1.5 deg lid tilt triggers background recalibration", gotNotice && recal.offset.y > 0.03)
    }

    /// A white "eye" with one dark disc in it. The disc sits high in the box,
    /// so a flipped row read would put it low.
    private static func gazePixels() {
        var buffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferCGImageCompatibilityKey: true,
                          kCVPixelBufferCGBitmapContextCompatibilityKey: true] as CFDictionary
        guard CVPixelBufferCreate(nil, 200, 100, kCVPixelFormatType_32BGRA,
                                  attributes, &buffer) == kCVReturnSuccess,
              let pixel = buffer else {
            fail("pixel buffer")
            return
        }

        CVPixelBufferLockBaseAddress(pixel, [])
        if let base = CVPixelBufferGetBaseAddress(pixel) {
            let stride = CVPixelBufferGetBytesPerRow(pixel)
            let bytes = base.assumingMemoryBound(to: UInt8.self)
            memset(bytes, 255, stride * 100)

            // Vision coordinates: origin bottom left.
            for y in 0..<100 {
                let row = 99 - y
                for x in 0..<200 {
                    let dx = Double(x - 120)
                    let dy = Double(y - 40)
                    if dx * dx + dy * dy <= 81 {
                        let o = row * stride + x * 4
                        bytes[o] = 0
                        bytes[o + 1] = 0
                        bytes[o + 2] = 0
                        bytes[o + 3] = 255
                    }
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(pixel, [])

        let box = [CGPoint(x: 60, y: 5), CGPoint(x: 140, y: 5),
                   CGPoint(x: 140, y: 55), CGPoint(x: 60, y: 55)]

        guard let found = GazeTracker.pupilCentre(points: box, pixel: pixel) else {
            fail("pupil found in synthetic eye")
            return
        }

        check("pupil horizontal position", abs(found.x - 0.75) < 0.05)
        check("pupil is high in a high disc", abs(found.y - 0.70) < 0.06)
        check("eye openness", abs(found.open - 0.625) < 0.01)

        // The patch is the part that replaced the centroid. Its darkest cell
        // must be where the disc is: right of centre, near the top.
        guard let patch = GazeTracker.patchValues(points: box, pixel: pixel) else {
            fail("eye patch from synthetic eye")
            return
        }
        check("patch has 24 cells", patch.count == 24)
        if let dark = patch.enumerated().min(by: { $0.element < $1.element }) {
            let col = dark.offset % GazeFeatures.patchWidth
            let row = dark.offset / GazeFeatures.patchWidth
            check("patch puts the pupil right of centre", col >= 3 && col <= 5)
            check("patch puts the pupil near the top", row <= 1)
        }
    }

    private static func tap() {
        section("tap")

        let mic = MicThumpDetector()
        // Sustained speech sine-like energy should NOT trigger a thump.
        var speech = [Float](repeating: 0.04, count: 1024)
        for i in 0..<speech.count where i % 2 == 1 { speech[i] = -0.04 }
        check("steady speech does not trigger mic thump",
              mic.feed(samples: &speech, count: speech.count) == nil)

        // Sharp short lid-tap spike (high crest factor + >5x baseline) MUST trigger.
        var impulse = [Float](repeating: 0.002, count: 1024)
        for i in 100..<108 { impulse[i] = 0.22 }
        check("sharp impulse triggers mic thump",
              mic.feed(samples: &impulse, count: impulse.count, now: Date().addingTimeInterval(0.4)) != nil)

        // Corner-strip shift check: rigid (+2, 0) shift in both background corners.
        let sz = 28
        var prev = [UInt8](repeating: 180, count: sz * sz)
        var curSame = [UInt8](repeating: 180, count: sz * sz)
        var curOpp = [UInt8](repeating: 180, count: sz * sz)
        for r in 6..<22 {
            prev[r * sz + 12] = 40; prev[r * sz + 13] = 40
            curSame[r * sz + 14] = 40; curSame[r * sz + 15] = 40
            curOpp[r * sz + 10] = 40; curOpp[r * sz + 11] = 40
        }
        let rigidRes = CameraShakeDetector.measureCornerShift(
            prevL: prev, prevR: prev, curL: curSame, curR: curSame, size: sz
        )
        check("corner-strip measures rigid 2px camera shift",
              abs(rigidRes.shift - 2.0) < 0.25 && rigidRes.rigid)
        let oppRes = CameraShakeDetector.measureCornerShift(
            prevL: prev, prevR: prev, curL: curSame, curR: curOpp, size: sz
        )
        check("corner-strip rejects opposing non-rigid corner motion", !oppRes.rigid)

        // Fusion: requires both mic + camera within 220 ms (or rigidBurst) and enforces 650 ms cooldown.
        let fusion = TapFusion()
        let t0 = Date()
        check("mic alone does not fire", !fusion.recordMic(at: t0, strength: 0.2))
        check("camera within 100ms confirms tap",
              fusion.recordCamera(at: t0.addingTimeInterval(0.10), strength: 1.5))
        check("cooldown blocks double tap at 300ms",
              !fusion.recordMic(at: t0.addingTimeInterval(0.30), strength: 0.2)
              && !fusion.recordCamera(at: t0.addingTimeInterval(0.32), strength: 1.5))
        let t1 = t0.addingTimeInterval(1.0)
        _ = fusion.recordMic(at: t1, strength: 0.2)
        check("after cooldown + >220ms skew does not fire",
              !fusion.recordCamera(at: t1.addingTimeInterval(0.35), strength: 1.5))
        check("silent rigid corner-shake burst fires after cooldown",
              fusion.recordCamera(at: t1.addingTimeInterval(0.8), strength: 1.4, rigidBurst: true))

        // Optical-flow slight-touch detector (exposure-immune sub-pixel background shift).
        let fw = 64, fh = 48
        func flowPatch(sx: Double, sy: Double, bias: Double = 0) -> [UInt8] {
            var b = [UInt8](repeating: 0, count: fw * fh)
            for y in 0..<fh {
                for x in 0..<fw {
                    let fx = Double(x) - sx
                    let fy = Double(y) - sy
                    let v = bias + 140.0 + 30.0 * tanh((fx - 28.0) / 2.5) + 18.0 * sin(fy * 0.16)
                    b[y * fw + x] = UInt8(min(255, max(0, v)))
                }
            }
            return b
        }
        let fRef = flowPatch(sx: 0, sy: 0)
        let fExp = flowPatch(sx: 0, sy: 0, bias: 8)
        let fSlight = flowPatch(sx: 0.35, sy: 0.15)
        let fOpp = flowPatch(sx: -0.35, sy: -0.15)
        let expRes = CameraShakeDetector.measureOpticalFlow(prevL: fRef, prevR: fRef, curL: fExp, curR: fExp, w: fw, h: fh)
        check("optical flow ignores exposure jump with zero motion", expRes.shift < 0.05)
        let slightRes = CameraShakeDetector.measureOpticalFlow(prevL: fRef, prevR: fRef, curL: fSlight, curR: fSlight, w: fw, h: fh)
        check("optical flow catches slight 0.35px glass touch", slightRes.shift > 0.25 && slightRes.rigid)
        let oppFlow = CameraShakeDetector.measureOpticalFlow(prevL: fRef, prevR: fRef, curL: fSlight, curR: fOpp, w: fw, h: fh)
        check("optical flow rejects opposing non-rigid corner motion", !oppFlow.rigid)
    }

    private static func values() {
        section("values")
        let brightness = Display.brightness
        print("  brightness: \(brightness.map { String(format: "%.0f%%", $0 * 100) } ?? "n/a")")
        print("  volume:     \(Audio.volume.map { String(format: "%.0f%%", $0 * 100) } ?? "n/a")")
        print("  muted:      \(Audio.isMuted)")
    }

    // MARK: - Assertions

    private static func section(_ name: String) {
        print("\n\(name)")
    }

    private static func check(_ name: String, _ condition: Bool) {
        checks += 1
        if condition { print("  ok   \(name)") } else { fail(name) }
    }

    private static func expectIntent(_ name: String, _ matches: (Intent) -> Bool) {
        checks += 1
        guard let parsed = Grammar.parse(name), matches(parsed) else {
            fail("\(name)  ->  \(String(describing: Grammar.parse(name)))")
            return
        }
    }

    private static func expectEdit(_ name: String, _ matches: (Dictation.Edit) -> Bool) {
        checks += 1
        guard let edit = Dictation.edit(for: name), matches(edit) else {
            fail(name)
            return
        }
    }

    private static func fail(_ name: String) {
        failures += 1
        print("  FAIL \(name)")
    }
}
