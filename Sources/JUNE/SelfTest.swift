import AppKit
import Foundation
import CoreVideo
import CoreGraphics
import Vision

/// Tiny dependency-free test runner. `JUNE --self-test` exercises the grammar,
/// dictation phrases and matching helpers without touching the microphone,
/// the screen or TCC.
enum SelfTest {

    private static var failures = 0
    private static var checks = 0

    static func run() -> Bool {
        grammar()
        fuzzy()
        gaze()
        smoothingPreview()
        hands()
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
        expectIntent("open new tab") { if case .newTab = $0 { return true }; return false }
        expectIntent("open a new tab") { if case .newTab = $0 { return true }; return false }
        expectIntent("open new tap") { if case .newTab = $0 { return true }; return false }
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
        expectIntent("previous tab") { if case .previousTab = $0 { return true }; return false }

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
        expectIntent("open this product") {
            if case .openAtGaze = $0 { return true }
            return false
        }
        expectIntent("play it") {
            if case .openAtGaze = $0 { return true }
            return false
        }
        expectIntent("go back") {
            if case .history(false) = $0 { return true }
            return false
        }
        expectIntent("go to the previous page") {
            if case .history(false) = $0 { return true }
            return false
        }
        expectIntent("go back to previous page") {
            if case .history(false) = $0 { return true }
            return false
        }
        expectIntent("open left tab") {
            if case .switchTab(false) = $0 { return true }
            return false
        }
        expectIntent("open right tab") {
            if case .switchTab(true) = $0 { return true }
            return false
        }
        expectIntent("open a new tab") {
            if case .newTab = $0 { return true }
            return false
        }
        expectIntent("open the previous tab") {
            if case .previousTab = $0 { return true }
            return false
        }
        expectIntent("search Justin Bieber songs") {
            if case .search(let q) = $0 { return q == "Justin Bieber songs" }
            return false
        }
        expectIntent("search for iPhone") {
            if case .search(let q) = $0 { return q == "iPhone" }
            return false
        }
        expectIntent("search, iPhone 16") {
            if case .search(let q) = $0 { return q == "iPhone 16" }
            return false
        }
        check("bare search waits for query", Grammar.isLikelyIncomplete("search"))
        check("wake word detector matches Hey JUNE", Grammar.hasWakeWord("Hey JUNE, click it"))
        check("wake word detector matches JUNE prefix", Grammar.hasWakeWord("June refresh"))
        check("wake word detector ignores video dialogue", !Grammar.hasWakeWord("open the link below"))
        expectIntent("left. Click") { if case .clickAtGaze = $0 { return true }; return false }
        expectIntent("right, click") { if case .rightClickAtGaze = $0 { return true }; return false }
        expectIntent("do a left click") { if case .clickAtGaze = $0 { return true }; return false }
        expectIntent("do a right click") { if case .rightClickAtGaze = $0 { return true }; return false }
        expectIntent("left mouse click") { if case .clickAtGaze = $0 { return true }; return false }
        expectIntent("right mouse click") { if case .rightClickAtGaze = $0 { return true }; return false }
        expectIntent("right click this") { if case .rightClickAtGaze = $0 { return true }; return false }
        expectIntent("left click this") { if case .clickAtGaze = $0 { return true }; return false }
        expectIntent("bring Brave Browser") {
            if case .openApp("brave browser") = $0 { return true }
            return false
        }
        expectIntent("focus Brave Browser") {
            if case .openApp("brave browser") = $0 { return true }
            return false
        }
        expectIntent("recalibrate") { if case .recalibrate = $0 { return true }; return false }
        expectIntent("recalibrate my eyes") { if case .recalibrate = $0 { return true }; return false }
        expectIntent("recalibrate with my current position") { if case .recalibrate = $0 { return true }; return false }
        expectIntent("calibrate gaze") { if case .recalibrate = $0 { return true }; return false }
        expectIntent("refresh") { if case .refreshTab = $0 { return true }; return false }
        expectIntent("refresh the current tab") { if case .refreshTab = $0 { return true }; return false }
        expectIntent("reload page") { if case .refreshTab = $0 { return true }; return false }
        check("bare left waits for click", Grammar.isLikelyIncomplete("left"))
        check("bare right waits for click", Grammar.isLikelyIncomplete("right"))
        check("standalone click acts immediately", !Grammar.isLikelyIncomplete("click"))
        expectIntent("click on it") { if case .clickAtGaze = $0 { return true }; return false }
        expectIntent("click once") { if case .clickAtGaze = $0 { return true }; return false }
        check("pending left click side", Grammar.pendingClickSide(for: "left") == false)
        check("pending right click side", Grammar.pendingClickSide(for: "right") == true)
        check("conversation right over there ignored",
              Grammar.parse("right over there") == nil && !Grammar.isVerbFirst("right over there"))

        check("trailing echo word is stripped",
              SpeechEngine.sanitized("open Brave Browser brow") == "open Brave Browser")
        check("legitimate short final word is kept",
              SpeechEngine.sanitized("scroll down now") == "scroll down now")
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

        // Eyelid openness often covaries with vertical gaze during calibration;
        // the ridge fit must still follow pupil y so relaxed eyes can reach the bottom.
        var lidSamples: [GazeSample] = []
        for t in targets {
            let (mx, my) = rawForTarget(t.point)
            for _ in 0..<6 {
                var f = feature(mx, my)
                f[6] = 0.26 - 0.08 * (Double(t.point.y) - 0.5)
                lidSamples.append(GazeSample(features: f, x: Double(t.point.x), y: Double(t.point.y)))
            }
        }
        if let lidFit = GazeModel.fit(lidSamples, extent: extent) {
            var southOpen = feature(0.50, 0.64)
            southOpen[6] = 0.28
            let predicted = lidFit.model.point(southOpen)
            check("eyelid openness weight stays bounded", abs(lidFit.model.wy[6]) < 0.6)
            check("relaxed eyes still reach the bottom edge", (predicted?.y ?? 0) > 0.80)
        } else {
            fail("eyelid variance fit")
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

        calibrationPreviewMinimize()
    }

    private static func calibrationPreviewMinimize() {
        let cs = CGColorSpaceCreateDeviceRGB()
        var pixel = [UInt8](repeating: 0, count: 4)
        guard let ctx = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8,
                                  bytesPerRow: 4, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let img = ctx.makeImage(),
              let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 800, pixelsHigh: 600,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                         isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0),
              let nsCtx = NSGraphicsContext(bitmapImageRep: rep) else {
            fail("calibration preview graphics setup")
            return
        }

        let canvas = CalibrationCanvas(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        canvas.showDebugPreview = true
        canvas.debugFrame = GazeDebugFrame(
            image: img, size: CGSize(width: 204, height: 114),
            faceBox: nil, faceContour: [], nose: [], noseCrest: [],
            leftEye: [], rightEye: [], leftCrop: nil, rightCrop: nil,
            leftPupil: nil, rightPupil: nil, leftPatch: nil, rightPatch: nil,
            leftCropImage: nil, rightCropImage: nil,
            yaw: 0, pitch: 0, roll: 0, openness: 0.25
        )
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx
        canvas.draw(canvas.bounds)
        NSGraphicsContext.restoreGraphicsState()

        // Default card size is PreviewResize.defaultSize (320x214), cardX=22, cardY=600-214-44=342;
        // minRect center at card.maxX - 20, card.minY + 14.
        check("calibration preview default uses compact size",
              canvas.previewCardRect.size == PreviewResize.defaultSize)
        check("calibration preview minimize button hits",
              canvas.minimizeButtonHitTest(NSPoint(x: canvas.previewCardRect.maxX - 20,
                                                   y: canvas.previewCardRect.minY + 14)))
        check("calibration preview minimize ignores outside",
              !canvas.minimizeButtonHitTest(NSPoint(x: 200, y: 150)))

        canvas.showDebugPreview = false
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx
        canvas.draw(canvas.bounds)
        NSGraphicsContext.restoreGraphicsState()
        check("calibration preview hidden clears hit target",
              !canvas.minimizeButtonHitTest(NSPoint(x: 322, y: 356)))

        check("10 gaze pointer styles exist", GazePointerStyle.allCases.count == 10)
        let saved = UserDefaults.standard.string(forKey: GazePointerStyle.defaultsKey)
        GazePointerStyle.stored = .champagneGold
        check("gaze pointer style persists", GazePointerStyle.stored == .champagneGold)
        if let saved {
            UserDefaults.standard.set(saved, forKey: GazePointerStyle.defaultsKey)
        } else {
            UserDefaults.standard.removeObject(forKey: GazePointerStyle.defaultsKey)
        }

        let cardRect = NSRect(x: 22, y: 342,
                              width: PreviewResize.defaultSize.width,
                              height: PreviewResize.defaultSize.height)
        let midRight = PreviewResize.edges(for: NSPoint(x: cardRect.maxX, y: cardRect.midY), in: cardRect)
        check("preview resize ignores non-corner side edge", midRight.isEmpty)
        let midBottom = PreviewResize.edges(for: NSPoint(x: cardRect.midX, y: cardRect.maxY), in: cardRect)
        check("preview resize ignores non-corner bottom edge", midBottom.isEmpty)
        let topRightCorner = PreviewResize.edges(for: NSPoint(x: cardRect.maxX - 2, y: cardRect.minY + 2), in: cardRect)
        check("preview resize detects top-right corner", topRightCorner == [.right, .top])
        let bottomLeftCorner = PreviewResize.edges(for: NSPoint(x: cardRect.minX + 2, y: cardRect.maxY - 2), in: cardRect)
        check("preview resize detects bottom-left corner", bottomLeftCorner == [.left, .bottom])
        let resizedUp = PreviewResize.resizedFlippedRect(
            from: cardRect, edges: [.right, .top], dx: 120, dy: -60,
            bounds: NSRect(x: 0, y: 0, width: 1200, height: 800)
        )
        check("preview resize expands flipped rect from corner",
              abs(resizedUp.width - (PreviewResize.defaultSize.width + 120)) < 0.1
              && abs(resizedUp.height - (PreviewResize.defaultSize.height + 60)) < 0.1)
        let clampedMin = PreviewResize.resizedFlippedRect(
            from: cardRect, edges: [.right, .bottom], dx: -500, dy: -500,
            bounds: NSRect(x: 0, y: 0, width: 1200, height: 800)
        )
        check("preview resize clamps to minimum size",
              clampedMin.width == PreviewResize.minSize.width && clampedMin.height == PreviewResize.minSize.height)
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

    // MARK: - Hands

    /// Synthetic joints: one finger out, the rest curled back toward the palm.
    private static func skeleton(indexOut: Bool) -> [VNHumanHandPoseObservation.JointName: CGPoint] {
        var p: [VNHumanHandPoseObservation.JointName: CGPoint] = [
            .wrist: CGPoint(x: 0.50, y: 0.20),
            .indexMCP: CGPoint(x: 0.46, y: 0.36),
            .middleMCP: CGPoint(x: 0.50, y: 0.37),
            .ringMCP: CGPoint(x: 0.54, y: 0.36),
            .littleMCP: CGPoint(x: 0.58, y: 0.34)
        ]
        for (name, pip, tip, x) in [(Finger.index,
                                     VNHumanHandPoseObservation.JointName.indexPIP,
                                     VNHumanHandPoseObservation.JointName.indexTip, 0.46),
                                    (.middle, .middlePIP, .middleTip, 0.50),
                                    (.ring, .ringPIP, .ringTip, 0.54),
                                    (.pinky, .littlePIP, .littleTip, 0.58)] {
            p[pip] = CGPoint(x: x, y: 0.46)
            let out = name == .index ? indexOut : false
            p[tip] = CGPoint(x: x, y: out ? 0.58 : 0.42)
        }
        return p
    }

    private static func hand(_ x: Double, _ y: Double,
                             _ fingers: Set<Finger> = [.index]) -> HandPose {
        HandPose(palm: CGPoint(x: x, y: y), size: 0.12, extended: fingers)
    }

    private static func hands() {
        section("hands")

        if let pose = HandReader.pose(from: skeleton(indexOut: true)) {
            check("index out reads as a pointing hand", pose.isPoint && !pose.isOpenPalm)
            check("curled fingers are not extended", pose.extended == [.index])
        } else {
            check("synthetic hand is readable", false)
        }
        if let fist = HandReader.pose(from: skeleton(indexOut: false)) {
            check("all fingers curled is a fist", fist.isFist && !fist.isPoint)
        } else {
            check("synthetic fist is readable", false)
        }
        check("index and middle together also point",
              hand(0.5, 0.6, [.index, .middle]).isPoint)
        check("ring and pinky are not a scroll hand",
              !hand(0.5, 0.6, [.ring, .pinky]).isPoint)

        // Hand up scrolls the page down, and a faster swipe travels further.
        func swipe(_ dx: Double, _ dy: Double, seconds: Double = 0.20,
                   fingers: Set<Finger> = [.index]) -> [HandGestures.Action] {
            let g = HandGestures { CGPoint(x: 1 - $0.x, y: 1 - $0.y) }
            var out: [HandGestures.Action] = []
            let steps = 5
            for i in 0...steps {
                let t = seconds * Double(i) / Double(steps)
                out += g.feed([hand(0.5 + dx * Double(i) / Double(steps),
                                    0.55 + dy * Double(i) / Double(steps), fingers)], at: t)
            }
            return out
        }

        func scrollPixels(_ actions: [HandGestures.Action]) -> Int? {
            for action in actions {
                if case .scroll(let pixels) = action { return pixels }
            }
            return nil
        }

        if let pixels = scrollPixels(swipe(0, 0.20)) {
            check("swipe up scrolls down", pixels < 0)
        } else {
            check("swipe up emits a scroll", false)
        }
        if let pixels = scrollPixels(swipe(0, -0.20)) {
            check("swipe down scrolls up", pixels > 0)
        } else {
            check("swipe down emits a scroll", false)
        }
        let slow = abs(scrollPixels(swipe(0, 0.16, seconds: 0.32)) ?? 0)
        let fast = abs(scrollPixels(swipe(0, 0.16, seconds: 0.08)) ?? 0)
        check("a faster swipe scrolls further", slow > 0 && fast > slow)

        check("swipe left goes forward", swipe(0.20, 0).contains {
            if case .history(let forward) = $0 { return forward }
            return false
        })
        check("swipe right goes back", swipe(-0.20, 0).contains {
            if case .history(let forward) = $0 { return !forward }
            return false
        })
        check("a diagonal repositioning does nothing", swipe(0.16, 0.16).isEmpty)
        check("a hand on the keyboard does nothing", {
            let g = HandGestures { CGPoint(x: 1 - $0.x, y: 1 - $0.y) }
            var out: [HandGestures.Action] = []
            for i in 0...5 {
                out += g.feed([hand(0.5, 0.01 + Double(i) * 0.008)], at: Double(i) * 0.05)
            }
            return out.isEmpty
        }())

        // The open palm is the brake when held steady across 2 frames.
        check("open palm cancels a stroke and stops scrolling", {
            let g = HandGestures { CGPoint(x: 1 - $0.x, y: 1 - $0.y) }
            _ = g.feed([hand(0.5, 0.55)], at: 0)
            _ = g.feed([hand(0.5, 0.59)], at: 0.05)
            _ = g.feed([hand(0.5, 0.63, [.index, .middle, .ring, .pinky])], at: 0.10)
            let braked = g.feed([hand(0.5, 0.63, [.index, .middle, .ring, .pinky])], at: 0.14)
            let after = g.feed([hand(0.5, 0.75)], at: 0.18)
            return braked == [.stopScroll] && after.isEmpty
        }())

        // A horizontal or vertical swipe at chest/shoulder height still works.
        check("chest-level horizontal swipe works", {
            let g = HandGestures { CGPoint(x: 1 - $0.x, y: 1 - $0.y) }
            var fired = false
            for i in 0...5 {
                for a in g.feed([hand(0.30 + Double(i) * 0.04, 0.12)], at: Double(i) * 0.04) {
                    if case .history(true) = a { fired = true }
                }
            }
            return fired
        }())

        // Three fingers or slightly bent fingers still swipe by motion.
        check("three fingers swipe up scrolls down",
              scrollPixels(swipe(0, 0.20, fingers: [.index, .middle, .ring])) ?? 0 < 0)

        // Lowering the hand right after swiping up (even with a brief apex
        // hesitation) does not reverse-scroll.
        check("return drop after swipe up does not scroll back up", {
            let g = HandGestures { CGPoint(x: 1 - $0.x, y: 1 - $0.y) }
            var firedUp = false
            var firedDown = false
            for i in 0...5 {
                for a in g.feed([hand(0.5, 0.45 + Double(i) * 0.03)], at: Double(i) * 0.04) {
                    if case .scroll(let p) = a, p < 0 { firedUp = true }
                }
            }
            // Brief 0.18s hesitation at the apex before dropping back down.
            _ = g.feed([hand(0.5, 0.60)], at: 0.36)
            _ = g.feed([hand(0.5, 0.60)], at: 0.54)
            for i in 0...6 {
                let t = 0.58 + Double(i) * 0.04
                for a in g.feed([hand(0.5, 0.60 - Double(i) * 0.03)], at: t) {
                    if case .scroll(let p) = a, p > 0 { firedDown = true }
                }
            }
            return firedUp && !firedDown
        }())

        // Relaxing/closing fingers while lowering your hand never fires a scroll.
        check("curled hand return does not trigger reverse scroll", {
            let g = HandGestures { CGPoint(x: 1 - $0.x, y: 1 - $0.y) }
            var firedDown = false
            for i in 0...5 {
                _ = g.feed([hand(0.5, 0.45 + Double(i) * 0.03, [.index])], at: Double(i) * 0.04)
            }
            for i in 0...6 {
                for a in g.feed([hand(0.5, 0.60 - Double(i) * 0.03, [])], at: 0.40 + Double(i) * 0.04) {
                    if case .scroll(let p) = a, p > 0 { firedDown = true }
                }
            }
            return !firedDown
        }())

        // A deliberate hold (>= 0.6s) lets the user reverse scroll direction cleanly.
        check("deliberate pause allows reversing scroll direction", {
            let g = HandGestures { CGPoint(x: 1 - $0.x, y: 1 - $0.y) }
            var firedUp = false
            var firedDown = false
            for i in 0...5 {
                for a in g.feed([hand(0.5, 0.45 + Double(i) * 0.03)], at: Double(i) * 0.04) {
                    if case .scroll(let p) = a, p < 0 { firedUp = true }
                }
            }
            // Hold still for 0.65s
            for i in 0...6 {
                _ = g.feed([hand(0.5, 0.60)], at: 0.40 + Double(i) * 0.11)
            }
            for i in 0...5 {
                for a in g.feed([hand(0.5, 0.60 - Double(i) * 0.03)], at: 1.10 + Double(i) * 0.04) {
                    if case .scroll(let p) = a, p > 0 { firedDown = true }
                }
            }
            return firedUp && firedDown
        }())

        // Gaze edge auto-scroll: dwells >= 1.5s at browser bottom/address-bar then stops immediately.
        check("gaze edge scroll dwells 1.5s before scrolling and stops immediately", {
            let scroller = GazeEdgeScroller()
            scroller.enabled = true
            let before = scroller.evaluate(point: CGPoint(x: 0.5, y: 0.78), found: true, active: true, at: 0.0)
            let tooSoon = scroller.evaluate(point: CGPoint(x: 0.5, y: 0.78), found: true, active: true, at: 1.2)
            let active = scroller.evaluate(point: CGPoint(x: 0.5, y: 0.78), found: true, active: true, at: 1.6)
            let jitterHold = scroller.evaluate(point: CGPoint(x: 0.5, y: 0.74), found: true, active: true, at: 1.7)
            let stopped = scroller.evaluate(point: CGPoint(x: 0.5, y: 0.50), found: true, active: true, at: 1.8)
            return before == nil && tooSoon == nil && active == .down && jitterHold == .down && stopped == nil
        }())
        check("gaze edge scroll detects browser bottom, address bar, left, right and skips HUD pill",
              GazeEdgeScroller.edge(for: CGPoint(x: 0.5, y: 0.78)) == .down
              && GazeEdgeScroller.edge(for: CGPoint(x: 0.5, y: 0.96)) == .down
              && GazeEdgeScroller.edge(for: CGPoint(x: 0.35, y: 0.09)) == .up
              && GazeEdgeScroller.edge(for: CGPoint(x: 0.5, y: 0.02), hudVisible: true) == nil
              && GazeEdgeScroller.edge(for: CGPoint(x: 0.5, y: 0.02), hudVisible: false) == .up
              && GazeEdgeScroller.edge(for: CGPoint(x: 0.03, y: 0.5)) == .left
              && GazeEdgeScroller.edge(for: CGPoint(x: 0.97, y: 0.5)) == .right)
        check("gaze on Dock survives brief blink dropout and stops when looking away", {
            let scroller = GazeEdgeScroller()
            scroller.enabled = true
            let shortWin = CGRect(x: 0, y: 0.03, width: 1, height: 0.80)
            _ = scroller.evaluate(point: CGPoint(x: 0.5, y: 0.95), found: true, active: true, bounds: shortWin, at: 0.0)
            _ = scroller.evaluate(point: nil, found: false, active: true, bounds: shortWin, at: 0.25)
            let stillReady = scroller.evaluate(point: CGPoint(x: 0.5, y: 0.95), found: true, active: true, bounds: shortWin, at: 1.6)
            let throughBlink = scroller.evaluate(point: nil, found: false, active: true, bounds: shortWin, at: 1.8)
            let stopped = scroller.evaluate(point: CGPoint(x: 0.5, y: 0.50), found: true, active: true, bounds: shortWin, at: 1.9)
            return stillReady == .down && throughBlink == .down && stopped == nil
        }())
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

    private static func fail(_ name: String) {
        failures += 1
        print("  FAIL \(name)")
    }
}
