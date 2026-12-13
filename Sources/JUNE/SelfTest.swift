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
        smoothingPreview()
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

        // Gaze-pointed commands: bare verbs act where the dot is.
        expectIntent("open") { if case .openAtGaze = $0 { return true }; return false }
        expectIntent("open this") { if case .openAtGaze = $0 { return true }; return false }
        expectIntent("okay") { if case .pressAtGaze = $0 { return true }; return false }
        expectIntent("ok") { if case .pressAtGaze = $0 { return true }; return false }
        expectIntent("press") { if case .pressAtGaze = $0 { return true }; return false }
        expectIntent("press it") { if case .pressAtGaze = $0 { return true }; return false }
        expectIntent("press this button") { if case .pressAtGaze = $0 { return true }; return false }
        expectIntent("click") { if case .clickAtGaze = $0 { return true }; return false }
        expectIntent("click here") { if case .clickAtGaze = $0 { return true }; return false }
        expectIntent("right click") { if case .rightClickAtGaze = $0 { return true }; return false }
        expectIntent("right-click") { if case .rightClickAtGaze = $0 { return true }; return false }
        expectIntent("open youtube") {
            if case .openApp(let name) = $0 { return name == "youtube" }
            return false
        }

        // Dictation segments sometimes start with a stray continuation comma.
        check("leading comma is stripped", SpeechEngine.sanitized(", open YouTube") == "open YouTube")
        check("leading period is stripped", SpeechEngine.sanitized(". close finder") == "close finder")
        check("repeated marks are stripped", SpeechEngine.sanitized(" , . okay") == "okay")
        check("inner punctuation is kept", SpeechEngine.sanitized("open, please") == "open, please")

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

        // One test only: the 20 targets, starting with the centre.
        let targets = CalibrationPath.buildTwentyTargets()
        check("test has 20 targets", targets.count == 20)
        check("test starts on the centre", targets.first?.name == "Center")
        check("test has 9 anchor targets first",
              CalibrationPath.targets.count == 9)
        check("centre is among the anchors",
              CalibrationPath.targets.contains { $0.name == "Center" })
        check("anchors cover all 4 corners",
              [[0.05, 0.05], [0.95, 0.05], [0.95, 0.95], [0.05, 0.95]].allSatisfy { c in
                  CalibrationPath.targets.contains { abs(Double($0.point.x) - c[0]) < 0.001 && abs(Double($0.point.y) - c[1]) < 0.001 }
              })

        var samples: [GazeSample] = []
        for t in targets {
            let (mx, my) = rawForTarget(t.point)
            for _ in 0..<6 {
                samples.append(GazeSample(features: feature(mx, my),
                                          x: Double(t.point.x), y: Double(t.point.y)))
            }
        }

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
        check("old models are refused", GazeModel.schema == 7)

        // The mapping the live dot uses. new-base-v2 means: extent from the
        // calibration samples, ridge model applied directly, and the reported
        // error is the model's own RMS — no correction layer.
        let baseEnv = ProcessInfo.processInfo.environment["JUNE_GAZE_BASE"]
        check("new-base-v2 is the default gaze mapping",
              baseEnv == nil ? GazeTracker.gazeBaseName == "v2"
                             : GazeTracker.gazeBaseName == "v031")
        check("pipeline signature names finder and mapping",
              GazeTracker.pipelineName ==
              "\(GazeTracker.pupilFinderName)+\(GazeTracker.gazeBaseName)")
        let v2Extent = GazeExtent.default
        check("new-base-v2 extent defaults restored",
              v2Extent.minX == 0.30 && v2Extent.maxX == 0.70 &&
              v2Extent.minY == 0.34 && v2Extent.maxY == 0.68)
        let identityRMS = GazeCorrection.rms(samples: samples, model: fit.model,
                                             correction: .identity)
        check("v2 error is the model's own RMS",
              abs(identityRMS - fit.rms) < 1e-9)

        check("too few samples are refused",
              GazeModel.fit(Array(samples.prefix(20))) == nil)

        // A real eye rotates by an *angle*, so the pupil travel to a corner is
        // not twice the travel to an edge. A ridge fit over that geometry
        // shrinks at the corners, and the calibration truth correction is
        // what puts them back.
        func angularPupil(_ p: CGPoint) -> (Double, Double) {
            let dx = Double(p.x) - 0.5
            let dy = Double(p.y) - 0.5
            let r = max(1e-6, (dx * dx + dy * dy).squareRoot())
            return (0.50 - 0.10 * dx / r, 0.50 + 0.10 * dy / r)
        }
        var angularSamples: [GazeSample] = []
        for t in CalibrationPath.targets {
            let (mx, my) = angularPupil(t.point)
            for _ in 0..<8 {
                angularSamples.append(GazeSample(features: feature(mx, my),
                                                 x: Double(t.point.x), y: Double(t.point.y)))
            }
        }
        if let angularFit = GazeModel.fit(angularSamples),
           let northWest = angularFit.model.point(feature(angularPupil(CGPoint(x: 0.05, y: 0.05)).0,
                                                          angularPupil(CGPoint(x: 0.05, y: 0.05)).1)) {
            let correction = GazeCorrection.fit(samples: angularSamples, model: angularFit.model)
            let fixed = correction.apply(northWest)
            let before = hypot(northWest.x - 0.05, northWest.y - 0.05)
            let after = hypot(fixed.x - 0.05, fixed.y - 0.05)
            check("correction pulls a shrunken corner back", after < before)
            check("corrected corner lands near the corner", after < 0.10)
        } else {
            fail("angular eye fit")
        }

        gazePixels()

        // The uncalibrated dot. Direction is the whole point: without this,
        // the first seconds feel broken even though the numbers are fine.
        let centre = GazeTracker.rough(feature(0.5, 0.5))
        let up = GazeTracker.rough(feature(0.5, 0.36))
        let right = GazeTracker.rough(feature(0.32, 0.5))
        check("rough dot: looking up moves it up", up.y < centre.y - 0.05)
        check("rough dot: gaze right moves it right", right.x > centre.x + 0.05)

        // The supervised mapping: a confirmed ring tells the tracker where that
        // pupil position points, so a short-travel user can still reach the
        // corner instead of being stuck with a dot that stops halfway.
        //
        // This user only travels 0.10 of the assumed 0.20 to the left.
        let leftPupil = CGPoint(x: 0.60, y: 0.50)
        let supervised = GazeExtent.fit(
            [GazeExtent.Pair(target: CGPoint(x: 0.05, y: 0.50), pupil: leftPupil)],
            center: CGPoint(x: 0.50, y: 0.50))
        let learned = GazeTracker.rough(feature(leftPupil.x, leftPupil.y), extent: supervised)
        check("supervised mapping reaches the corner the eye cannot", learned.x < 0.10)
        let stillCentre = GazeTracker.rough(feature(0.50, 0.50), extent: supervised)
        check("supervised mapping keeps the centre still", abs(stillCentre.x - 0.50) < 0.01)
        check("supervised mapping learned the short travel",
              supervised.maxX - supervised.centerX < 0.15)

        // A corner ring shares its travel between both axes, so an axis ring
        // (West, East, North, South) is the better teacher for that axis.
        let cornerAndAxis = GazeExtent.fit([
            GazeExtent.Pair(target: CGPoint(x: 0.05, y: 0.05), pupil: CGPoint(x: 0.58, y: 0.44)),
            GazeExtent.Pair(target: CGPoint(x: 0.05, y: 0.50), pupil: CGPoint(x: 0.60, y: 0.50))
        ], center: CGPoint(x: 0.50, y: 0.50))
        let axisTravel = 0.46 * 0.10 / 0.45
        check("axis ring wins over corner ring for that axis",
              abs(cornerAndAxis.maxX - (0.50 + axisTravel)) < 0.0005)
        // No axis ring taught up/down, so the corner ring is used for those.
        let cornerTravel = 0.46 * 0.06 / 0.45
        check("corner ring teaches the axis nothing else did",
              abs(cornerAndAxis.minY - (0.50 - cornerTravel)) < 0.0005)

        // The correction pulls a shrunken ridge fit back onto the targets the
        // user actually looked at.
        let correction = GazeCorrection.fit(samples: samples, model: fit.model)
        let correctedRMS = GazeCorrection.rms(samples: samples, model: fit.model,
                                              correction: correction)
        check("correction does not make the fit worse", correctedRMS <= fit.rms + 0.0001)
        check("correction is centred on zero by default",
              GazeCorrection.identity.apply(CGPoint(x: 0.2, y: 0.8))
                  == CGPoint(x: 0.2, y: 0.8))

        // A look at the top-right corner must never be recorded as an East
        // sample, and the same for every other neighbour.
        let eye = CGPoint(x: 0.50, y: 0.50)
        let northEast = CGPoint(x: 0.50 - 0.07, y: 0.50 - 0.07)
        let east = CGPoint(x: 0.50 - 0.10, y: 0.50)
        if let cornerAngle = GazeTracker.lookAngle(target: CGPoint(x: 0.95, y: 0.50),
                                                    offset: CGPoint(x: northEast.x - eye.x,
                                                                    y: northEast.y - eye.y)),
           let eastAngle = GazeTracker.lookAngle(target: CGPoint(x: 0.95, y: 0.50),
                                                offset: CGPoint(x: east.x - eye.x,
                                                                y: east.y - eye.y)) {
            check("a corner look does not count as the edge ring", cornerAngle > 0.52)
            check("a straight look counts as its own ring", eastAngle < 0.10)
        } else {
            fail("look angle")
        }
        check("the centre ring has no direction",
              GazeTracker.lookAngle(target: CGPoint(x: 0.5, y: 0.5),
                                    offset: CGPoint(x: 0.02, y: 0)) == nil)
    }

    /// The gaze ray in the preview: direction must be the direction of the
    /// look, the length must stay on the face, and a centred gaze must not
    /// draw a random line.
    private static func smoothingPreview() {
        section("preview ray")

        let origin = CGPoint(x: 100, y: 100)
        let right = PreviewRay.rayEnd(from: origin, gaze: CGPoint(x: 0.8, y: 0.5))
        check("a look right draws the ray right", right.x > origin.x + 5)
        check("a look right does not tilt the ray", abs(right.y - origin.y) < 0.01)

        let up = PreviewRay.rayEnd(from: origin, gaze: CGPoint(x: 0.5, y: 0.2))
        check("a look up draws the ray up", up.y < origin.y - 5)

        let centre = PreviewRay.rayEnd(from: origin, gaze: CGPoint(x: 0.5, y: 0.5))
        check("a centred gaze draws nothing", centre == origin)

        let far = PreviewRay.rayEnd(from: origin, gaze: CGPoint(x: 1.4, y: 0.5))
        check("the ray stays on the face", hypot(far.x - origin.x, far.y - origin.y) <= 38.01)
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

        // The iris-edge experiment. A lash is a second dark band above a
        // complete pupil edge: the darkness centroid is pulled toward it, the
        // edge fit is not, because its opposite-pair midpoints do not move.
        let eyeBox = [CGPoint(x: 60, y: 5), CGPoint(x: 140, y: 5),
                      CGPoint(x: 140, y: 55), CGPoint(x: 60, y: 55)]
        let trueX = 0.5
        let trueY = (32.0 - 5.0) / 50.0
        func error(_ x: Double, _ y: Double) -> Double {
            hypot((x - trueX) * 80, (y - trueY) * 50)
        }
        if let clean = syntheticEye(centre: CGPoint(x: 100, y: 32), radius: 12,
                                    lash: false),
           let centroid = GazeTracker.pupilCentre(points: eyeBox, pixel: clean),
           let fitted = GazeTracker.irisCentre(points: eyeBox, pixel: clean) {
            let cErr = error(centroid.x, centroid.y)
            let iErr = error(fitted.x, fitted.y)
            print(String(format: "  clean: centroid %.1f px, iris %.1f px, edges %d",
                         cErr, iErr, fitted.edges))
            check("iris edge fit runs on a clean eye", fitted.edges >= 6)
            check("iris edge finds the clean pupil", iErr < 1.5)
            check("iris edge is not worse than the centroid when clean",
                  iErr <= cErr + 0.75)
        } else {
            fail("iris edge fit on a clean eye")
        }

        if let lashy = syntheticEye(centre: CGPoint(x: 100, y: 32), radius: 12,
                                    lash: true),
           let centroid = GazeTracker.pupilCentre(points: eyeBox, pixel: lashy),
           let fitted = GazeTracker.irisCentre(points: eyeBox, pixel: lashy) {
            let cErr = error(centroid.x, centroid.y)
            let iErr = error(fitted.x, fitted.y)
            print(String(format: "  lash: centroid %.1f px, iris edge %.1f px", cErr, iErr))
            check("a lash line pulls the darkness centroid", cErr > 1.0)
            check("the iris edge ignores the lash", iErr < cErr)
        } else {
            fail("iris edge fit with a lash")
        }
    }

    /// A 200×100 BGRA frame with a bright sclera and a dark pupil disc, drawn in
    /// Vision coordinates (y up). `lash` adds a dark band across the top of the
    /// eye box, like a lash line inside the landmark.
    private static func syntheticEye(centre: CGPoint, radius: Double,
                                     lash: Bool) -> CVPixelBuffer? {
        var pixel: CVPixelBuffer?
        guard CVPixelBufferCreate(nil, 200, 100, kCVPixelFormatType_32BGRA,
                                  nil, &pixel) == kCVReturnSuccess,
              let pixel else { return nil }
        CVPixelBufferLockBaseAddress(pixel, [])
        defer { CVPixelBufferUnlockBaseAddress(pixel, []) }
        guard let base = CVPixelBufferGetBaseAddress(pixel) else { return nil }
        let stride = CVPixelBufferGetBytesPerRow(pixel)
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        for y in 0..<100 {
            let row = 99 - y
            for x in 0..<200 {
                var v: UInt8 = 225
                let dx = Double(x) - Double(centre.x)
                let dy = Double(y) - Double(centre.y)
                if dx * dx + dy * dy <= radius * radius { v = 18 }
                if lash, y >= 49, y <= 51 { v = 30 }
                let o = row * stride + x * 4
                bytes[o] = v
                bytes[o + 1] = v
                bytes[o + 2] = v
                bytes[o + 3] = 255
            }
        }
        return pixel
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
