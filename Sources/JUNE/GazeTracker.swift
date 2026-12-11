import AVFoundation
import Vision
import CoreGraphics
import CoreVideo
import VideoToolbox
import Foundation

// MARK: - Model

/// One calibration frame: what the eyes were doing, and where the dot was.
struct GazeSample {
    var features: [Double]
    var x: Double
    var y: Double
}

/// The feature vector: eye geometry + quadratic terms + head pose + compact
/// 6×4 greyscale eye patches (24 cells per eye).
///
/// Layout:
///   0        bias
///   1,2      pupil-in-eye x, y (mean of the two eyes)
///   3,4,5    mx², my², mx·my
///   6        openness (eye height / width)
///   7,8,9    head yaw, pitch, roll in radians
///   10,11,12 face centre x, y and width, normalised
///   13…      left eye patch, 6×4, then right eye patch, 6×4
enum GazeFeatures {
    static let patchWidth = 6
    static let patchHeight = 4
    static let patchCount = patchWidth * patchHeight
    static let patchOffset = 13
    static let dimension = patchOffset + patchCount * 2
    static let schema = 5

    static let minimumSamples = 45
}

/// A linear model from eye appearance and head pose to a screen point.
struct GazeModel {

    static let dimension = GazeFeatures.dimension
    static let schema = GazeFeatures.schema

    let wx: [Double]
    let wy: [Double]

    func point(_ features: [Double]) -> CGPoint? {
        guard features.count == wx.count, wx.count == wy.count else { return nil }
        var x = 0.0
        var y = 0.0
        for i in 0..<wx.count {
            x += wx[i] * features[i]
            y += wy[i] * features[i]
        }
        guard x.isFinite, y.isFinite else { return nil }
        return CGPoint(x: min(1, max(0, x)), y: min(1, max(0, y)))
    }

    /// Ridge fit on standardised features. Standardising matters: raw degrees
    /// and raw 0–1 coordinates in one matrix make the penalty meaningless and
    /// hand the model to whichever column has the biggest numbers.
    ///
    /// Returns the model and the RMS error in screen units (0–1).
    static func fit(_ samples: [GazeSample],
                    lambda: Double = 0) -> (model: GazeModel, rms: Double)? {
        guard samples.count >= GazeFeatures.minimumSamples else { return nil }
        let d = dimension
        for s in samples where s.features.count != d { return nil }

        let ridge = lambda > 0 ? lambda : max(2.0, min(14.0, 0.05 * Double(samples.count)))

        var mean = [Double](repeating: 0, count: d)
        for s in samples { for i in 0..<d { mean[i] += s.features[i] } }
        for i in 0..<d { mean[i] /= Double(samples.count) }

        var sd = [Double](repeating: 0, count: d)
        for s in samples {
            for i in 0..<d {
                let v = s.features[i] - mean[i]
                sd[i] += v * v
            }
        }
        for i in 0..<d { sd[i] = max(1e-6, sqrt(sd[i] / Double(samples.count))) }

        var yMeanX = 0.0
        var yMeanY = 0.0
        for s in samples {
            yMeanX += s.x
            yMeanY += s.y
        }
        yMeanX /= Double(samples.count)
        yMeanY /= Double(samples.count)

        var a = [[Double]](repeating: [Double](repeating: 0, count: d), count: d)
        var bx = [Double](repeating: 0, count: d)
        var by = [Double](repeating: 0, count: d)

        for s in samples {
            var z = [Double](repeating: 0, count: d)
            for i in 1..<d { z[i] = (s.features[i] - mean[i]) / sd[i] }
            for i in 1..<d where z[i] != 0 {
                for j in 1..<d where z[j] != 0 { a[i][j] += z[i] * z[j] }
                bx[i] += z[i] * (s.x - yMeanX)
                by[i] += z[i] * (s.y - yMeanY)
            }
        }

        // Columns 1..12 are explicit eye geometry, quadratics, & head pose;
        // 13..60 are 48 correlated patch pixels. Light shrinkage on geometry
        // preserves full edge/upward travel; stronger shrinkage on patches
        // stops 48 pixels from drowning out `my` or amplifying jitter.
        for i in 1..<d {
            let penalty = i < GazeFeatures.patchOffset ? ridge * 0.15 : ridge * 6.0
            a[i][i] += penalty
        }
        a[0][0] = 1

        guard let zx = solve(a, bx), let zy = solve(a, by) else { return nil }

        var wx = [Double](repeating: 0, count: d)
        var wy = [Double](repeating: 0, count: d)
        for i in 1..<d {
            wx[i] = zx[i] / sd[i]
            wy[i] = zy[i] / sd[i]
        }

        var cx = yMeanX
        var cy = yMeanY
        for i in 1..<d {
            cx -= wx[i] * mean[i]
            cy -= wy[i] * mean[i]
        }
        wx[0] = cx
        wy[0] = cy

        // Undo ridge shrinkage bias along each axis so North/South/East/West
        // predictions reach the true screen edges instead of stopping halfway.
        rescale(samples: samples, weights: &wx, target: { $0.x })
        rescale(samples: samples, weights: &wy, target: { $0.y })

        let model = GazeModel(wx: wx, wy: wy)

        var err = 0.0
        for s in samples {
            guard let p = model.point(s.features) else { return nil }
            err += (p.x - s.x) * (p.x - s.x) + (p.y - s.y) * (p.y - s.y)
        }
        return (model, sqrt(err / Double(samples.count)))
    }

    private static func rescale(samples: [GazeSample],
                                weights w: inout [Double],
                                target: (GazeSample) -> Double) {
        var preds: [Double] = []
        var ys: [Double] = []
        preds.reserveCapacity(samples.count)
        ys.reserveCapacity(samples.count)
        for s in samples {
            var p = 0.0
            for i in 0..<w.count { p += w[i] * s.features[i] }
            preds.append(p)
            ys.append(target(s))
        }
        let n = Double(samples.count)
        let pm = preds.reduce(0, +) / n
        let ym = ys.reduce(0, +) / n
        var num = 0.0
        var den = 0.0
        for i in 0..<samples.count {
            let dp = preds[i] - pm
            num += dp * (ys[i] - ym)
            den += dp * dp
        }
        guard den > 1e-8 else { return }
        let gain = min(2.4, max(0.85, num / den))
        let offset = ym - gain * pm
        for i in 1..<w.count { w[i] *= gain }
        w[0] = w[0] * gain + offset
    }

    /// Gaussian elimination with partial pivoting.
    private static func solve(_ a0: [[Double]], _ b0: [Double]) -> [Double]? {
        var a = a0
        var b = b0
        let n = b.count
        for col in 0..<n {
            var pivot = col
            for row in (col + 1)..<n where abs(a[row][col]) > abs(a[pivot][col]) {
                pivot = row
            }
            if abs(a[pivot][col]) < 1e-12 { return nil }
            if pivot != col {
                a.swapAt(pivot, col)
                b.swapAt(pivot, col)
            }
            let diagonal = a[col][col]
            for j in col..<n { a[col][j] /= diagonal }
            b[col] /= diagonal
            for row in 0..<n where row != col {
                let factor = a[row][col]
                if factor == 0 { continue }
                for j in col..<n { a[row][j] -= factor * a[col][j] }
                b[row] -= factor * b[col]
            }
        }
        return b.allSatisfy { $0.isFinite } ? b : nil
    }
}

// MARK: - Store

enum GazeModelStore {
    private static let keySchema = "june.gaze.schema"
    private static let keyX = "june.gaze.wx"
    private static let keyY = "june.gaze.wy"
    private static let keyN = "june.gaze.frames"
    private static let keyError = "june.gaze.error"

    static var exists: Bool {
        guard UserDefaults.standard.integer(forKey: keySchema) == GazeModel.schema else {
            return false
        }
        guard let x = UserDefaults.standard.array(forKey: keyX) as? [Double],
              let y = UserDefaults.standard.array(forKey: keyY) as? [Double] else {
            return false
        }
        return x.count == GazeModel.dimension && y.count == GazeModel.dimension
    }

    static var frameCount: Int {
        exists ? UserDefaults.standard.integer(forKey: keyN) : 0
    }

    static var error: Double {
        exists ? UserDefaults.standard.double(forKey: keyError) : 0
    }

    static func load() -> GazeModel? {
        guard exists,
              let x = UserDefaults.standard.array(forKey: keyX) as? [Double],
              let y = UserDefaults.standard.array(forKey: keyY) as? [Double] else {
            return nil
        }
        return GazeModel(wx: x, wy: y)
    }

    static func save(_ model: GazeModel, frames: Int, error: Double) {
        UserDefaults.standard.set(GazeModel.schema, forKey: keySchema)
        UserDefaults.standard.set(model.wx, forKey: keyX)
        UserDefaults.standard.set(model.wy, forKey: keyY)
        UserDefaults.standard.set(frames, forKey: keyN)
        UserDefaults.standard.set(error, forKey: keyError)
    }

    static func clear() {
        for key in [keySchema, keyX, keyY, keyN, keyError] {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }
}

// MARK: - Debug snapshot

/// Build-time diagnostic snapshot of one camera frame: the camera image plus
/// the face, nose, eye contours, patch crop boxes, and pupil points JUNE read
/// from it. Strictly for development (`JUNE_NO_PREVIEW=1` turns it off).
struct GazeDebugFrame {
    static let enabled = ProcessInfo.processInfo.environment["JUNE_NO_PREVIEW"] == nil

    let image: CGImage
    let size: CGSize                // pixel dimensions
    let faceBox: CGRect?            // normalised Vision coordinates (origin bottom-left)
    let faceContour: [CGPoint]      // pixel coordinates (origin bottom-left)
    let nose: [CGPoint]
    let noseCrest: [CGPoint]
    let leftEye: [CGPoint]
    let rightEye: [CGPoint]
    let leftCrop: CGRect?
    let rightCrop: CGRect?
    let leftPupil: CGPoint?
    let rightPupil: CGPoint?
    let leftPatch: [Double]?
    let rightPatch: [Double]?
    let yaw: Double
    let pitch: Double
    let roll: Double
    let openness: Double
}

// MARK: - Tracker

/// Low-resolution camera frames in, a coarse screen point out. Frames are
/// read in place and dropped; nothing is copied out or written.
final class GazeTracker: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {

    var onGaze: ((CGPoint?, Bool, Bool) -> Void)?
    var onStatus: ((String) -> Void)?
    var onFit: ((Double) -> Void)?
    /// Frames with a face, frames with usable eyes, frames at all. Feeds the
    /// live counter on the canvas, so a silent failure is visible.
    var onCounters: ((Int, Int, Int) -> Void)?
    var onDebug: ((GazeDebugFrame) -> Void)?

    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "com.june.gaze")
    private var lastProcessed = Date.distantPast
    private var model: GazeModel?
    private var fitted = false
    private var samples: [GazeSample] = []
    private var collecting = false
    private var guide = CGPoint(x: 0.5, y: 0.5)
    private var smoothed: CGPoint?
    private var recent: [CGPoint] = []
    private var recentFeatures: [[Double]] = []
    private var burstRemaining = 0
    private var burstTarget = CGPoint(x: 0.5, y: 0.5)
    private var burstCompletion: ((Int) -> Void)?
    private var frames = 0
    private var seenWindow = 0
    private var faceWindow = 0
    private var totalWindow = 0
    private var lastEmit = Date.distantPast
    private(set) var running = false

    private let debug = ProcessInfo.processInfo.environment["JUNE_GAZE_DEBUG"] != nil

    override init() {
        model = GazeModelStore.load()
        fitted = model != nil
        super.init()
    }

    // MARK: Camera

    @discardableResult
    func start() -> Bool {
        guard !running else { return true }
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else {
            onStatus?("Camera access is off")
            return false
        }
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device) else {
            onStatus?("No camera available")
            return false
        }

        session.beginConfiguration()
        // 720p is the default while we are measuring accuracy. 480p is the
        // lighter path and returns with JUNE_GAZE_PRESET=medium.
        let requested = ProcessInfo.processInfo.environment["JUNE_GAZE_PRESET"]
        session.sessionPreset = requested == "medium" ? .medium : .hd1280x720
        if session.canAddInput(input) { session.addInput(input) }

        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)
        ]
        output.setSampleBufferDelegate(self, queue: queue)
        if session.canAddOutput(output) { session.addOutput(output) }

        session.commitConfiguration()
        session.startRunning()
        running = true
        return true
    }

    func stop() {
        guard running else { return }
        session.stopRunning()
        running = false
    }

    // MARK: Calibration

    func setGuide(_ point: CGPoint) {
        queue.async { self.guide = point }
    }

    func beginCollecting() {
        queue.async {
            self.samples.removeAll(keepingCapacity: true)
            self.collecting = true
            self.burstRemaining = 0
            self.burstCompletion = nil
            self.model = nil
            self.fitted = false
            self.smoothed = nil
            self.recent.removeAll()
        }
    }

    /// Captures ~10 stationary frames around an Enter press (the last 6 valid
    /// frames already holding steady on the dot + 4 fresh frames right after).
    func captureTarget(_ point: CGPoint, completion: @escaping (Int) -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            self.collecting = true
            self.guide = point
            let prior = self.recentFeatures.suffix(6)
            for f in prior {
                self.samples.append(GazeSample(features: f, x: Double(point.x), y: Double(point.y)))
            }
            self.burstTarget = point
            self.burstRemaining = 4
            self.burstCompletion = completion

            // Safety valve: don't stall if eyes blinked right after Enter.
            self.queue.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                guard let self, let done = self.burstCompletion else { return }
                self.burstRemaining = 0
                self.burstCompletion = nil
                self.maybeProvisionalFit()
                let total = self.samples.count
                DispatchQueue.main.async { done(total) }
            }
        }
    }

    private func maybeProvisionalFit() {
        guard samples.count >= 36, let fit = GazeModel.fit(samples) else { return }
        model = fit.model
        fitted = false
        DispatchQueue.main.async { self.onFit?(fit.rms) }
    }

    func finishCollecting() -> (frames: Int, rms: Double, ok: Bool) {
        queue.sync {
            collecting = false
            burstRemaining = 0
            burstCompletion = nil
            guard samples.count >= GazeFeatures.minimumSamples else {
                return (samples.count, 1, false)
            }
            guard let fit = GazeModel.fit(samples) else { return (samples.count, 1, false) }
            model = fit.model
            let ok = fit.rms <= 0.16
            fitted = ok
            if ok {
                GazeModelStore.save(fit.model, frames: samples.count, error: fit.rms)
            }
            return (samples.count, fit.rms, ok)
        }
    }

    // MARK: Capture

    func captureOutput(_ output: AVCaptureOutput,
                       didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        let now = Date()
        guard now.timeIntervalSince(lastProcessed) >= 1.0 / 18.0 else { return }
        lastProcessed = now
        guard let pixel = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        let request = VNDetectFaceLandmarksRequest()
        let handler = VNImageRequestHandler(cvPixelBuffer: pixel, orientation: .up)
        do {
            try handler.perform([request])
        } catch {
            return
        }

        let faces = (request.results ?? []).sorted {
            $0.boundingBox.width * $0.boundingBox.height >
            $1.boundingBox.width * $1.boundingBox.height
        }

        totalWindow += 1
        if faces.first != nil { faceWindow += 1 }

        let extracted = faces.first.flatMap { Self.extract($0, pixel: pixel) }
        if extracted != nil { seenWindow += 1 }
        emitCounters()

        if GazeDebugFrame.enabled, onDebug != nil,
           let snapshot = Self.debugSnapshot(face: faces.first, pixel: pixel, extracted: extracted) {
            DispatchQueue.main.async { self.onDebug?(snapshot) }
        }

        guard let features = extracted?.features else {
            DispatchQueue.main.async { self.onGaze?(nil, false, true) }
            return
        }

        frames += 1
        recentFeatures.append(features)
        if recentFeatures.count > 8 { recentFeatures.removeFirst(recentFeatures.count - 8) }

        if burstRemaining > 0 {
            samples.append(GazeSample(features: features,
                                      x: Double(burstTarget.x),
                                      y: Double(burstTarget.y)))
            burstRemaining -= 1
            if burstRemaining == 0, let done = burstCompletion {
                burstCompletion = nil
                maybeProvisionalFit()
                let total = samples.count
                DispatchQueue.main.async { done(total) }
            }
        }

        // Rough mapping straight away, so the dot is alive from the first
        // frame instead of waiting for a fit. Direction is fixed by the same
        // observation that proved the old vertical axis was upside down:
        // an unmirrored front camera puts your right on the image's left.
        let provisional = !fitted
        let raw = model?.point(features) ?? Self.rough(features)
        let point = smooth(raw)

        if debug, frames % 30 == 0 {
            let f = features.prefix(10).map { String(format: "%.2f", $0) }
            NSLog("JUNE gaze %@ ... -> %.3f, %.3f (%@)",
                  f.joined(separator: " "), point.x, point.y,
                  provisional ? "rough" : "fitted")
        }

        DispatchQueue.main.async { self.onGaze?(point, true, provisional) }
    }

    /// The prior, before any calibration: pupil-in-eye position mapped with a
    /// fixed gain. Wrong by a few centimetres, right in direction, and it
    /// moves when the eyes move and not when the head does.
    ///
    /// Internal rather than private so the self-test can pin the direction.
    static func rough(_ f: [Double]) -> CGPoint {
        let mx = f[1]
        let my = f[2]
        let gain = 1.9
        let x = 0.5 - (mx - 0.5) * gain
        let y = 0.5 + (my - 0.5) * gain
        return CGPoint(x: min(0.97, max(0.03, x)),
                       y: min(0.97, max(0.03, y)))
    }

    // MARK: Counters

    /// Twice a second: how many frames the camera delivered, and how many had
    /// usable eyes in them. This is the difference between "the tracker is
    /// broken" and "the camera never delivered a frame".
    private func emitCounters() {
        let now = Date()
        guard now.timeIntervalSince(lastEmit) >= 0.5 else { return }
        lastEmit = now
        let faces = faceWindow
        let eyes = seenWindow
        let total = totalWindow
        faceWindow = 0
        seenWindow = 0
        totalWindow = 0
        DispatchQueue.main.async { self.onCounters?(faces, eyes, total) }
    }

    // MARK: Smoothing
    /// Median of 3 to reject blink outliers, then velocity-adaptive smoothing
    /// (One-Euro idea): heavy damping when eyes are still so fixation doesn't
    /// jitter, quick response when jumping across the screen.
    private func smooth(_ p: CGPoint) -> CGPoint {
        recent.append(p)
        if recent.count > 3 { recent.removeFirst(recent.count - 3) }

        let xs = recent.map { $0.x }.sorted()
        let ys = recent.map { $0.y }.sorted()
        let mx = xs[xs.count / 2]
        let my = ys[ys.count / 2]

        if let previous = smoothed {
            let dist = hypot(mx - previous.x, my - previous.y)
            let t = min(1.0, max(0.0, (dist - 0.015) / 0.055))
            let a: CGFloat = 0.09 + (0.55 - 0.09) * t
            let next = CGPoint(x: previous.x + (mx - previous.x) * a,
                               y: previous.y + (my - previous.y) * a)
            smoothed = next
            return next
        }
        smoothed = CGPoint(x: mx, y: my)
        return CGPoint(x: mx, y: my)
    }

    // MARK: Features

    /// Test hook: run the pupil finder on a supplied buffer, so the row
    /// direction can be checked without a camera.
    static func pupilCentre(points: [CGPoint],
                            pixel: CVPixelBuffer) -> (x: Double, y: Double, open: Double)? {
        CVPixelBufferLockBaseAddress(pixel, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixel, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixel) else { return nil }
        let frame = Frame(bytes: base.assumingMemoryBound(to: UInt8.self),
                          stride: CVPixelBufferGetBytesPerRow(pixel),
                          width: CVPixelBufferGetWidth(pixel),
                          height: CVPixelBufferGetHeight(pixel))
        return pupil(in: points, frame: frame)
    }

    private struct Frame {
        let bytes: UnsafePointer<UInt8>
        let stride: Int
        let width: Int
        let height: Int

        func luma(x: Int, y: Int) -> Double {
            let o = y * stride + x * 4
            let b = Double(bytes[o])
            let g = Double(bytes[o + 1])
            let r = Double(bytes[o + 2])
            return (0.114 * b + 0.587 * g + 0.299 * r) / 255
        }

        /// Bilinear read in Vision's coordinates: x right, y **up**.
        func luma(x: Double, yUp: Double) -> Double {
            let px = min(Double(width - 1), max(0, x))
            let py = min(Double(height - 1), max(0, Double(height - 1) - yUp))
            let x0 = Int(px)
            let y0 = Int(py)
            let x1 = min(width - 1, x0 + 1)
            let y1 = min(height - 1, y0 + 1)
            let fx = px - Double(x0)
            let fy = py - Double(y0)
            let top = luma(x: x0, y: y0) * (1 - fx) + luma(x: x1, y: y0) * fx
            let bottom = luma(x: x0, y: y1) * (1 - fx) + luma(x: x1, y: y1) * fx
            return top * (1 - fy) + bottom * fy
        }
    }

    private struct Extraction {
        let features: [Double]
        let leftPupil: CGPoint
        let rightPupil: CGPoint
        let leftCrop: CGRect?
        let rightCrop: CGRect?
        let leftPatch: [Double]
        let rightPatch: [Double]
        let openness: Double
    }

    static func features(_ face: VNFaceObservation, pixel: CVPixelBuffer) -> [Double]? {
        extract(face, pixel: pixel)?.features
    }

    private static func extract(_ face: VNFaceObservation, pixel: CVPixelBuffer) -> Extraction? {
        guard let landmarks = face.landmarks,
              let leftEye = landmarks.leftEye,
              let rightEye = landmarks.rightEye else { return nil }

        let size = CGSize(width: CVPixelBufferGetWidth(pixel),
                          height: CVPixelBufferGetHeight(pixel))

        let leftPoints = leftEye.pointsInImage(imageSize: size)
        let rightPoints = rightEye.pointsInImage(imageSize: size)
        guard leftPoints.count >= 4, rightPoints.count >= 4 else { return nil }

        CVPixelBufferLockBaseAddress(pixel, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixel, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixel) else { return nil }

        let frame = Frame(bytes: base.assumingMemoryBound(to: UInt8.self),
                          stride: CVPixelBufferGetBytesPerRow(pixel),
                          width: Int(size.width),
                          height: Int(size.height))

        guard let leftBox = bounds(leftPoints), let rightBox = bounds(rightPoints) else { return nil }

        // Pixels first, Vision's pupil landmarks as a fallback.
        let left = pupil(in: leftPoints, frame: frame)
                ?? landmarkCentre(landmarks.leftPupil, imageSize: size, box: leftBox)
        let right = pupil(in: rightPoints, frame: frame)
                 ?? landmarkCentre(landmarks.rightPupil, imageSize: size, box: rightBox)

        guard let left, let right else { return nil }

        let mx = (left.x + right.x) / 2
        // Eye-box y runs up; my is 0 at the top, so the rough prior and the
        // fitted model agree with the screen's downward y.
        let my = 1 - (left.y + right.y) / 2
        let openness = (left.open + right.open) / 2

        // A blink has no gaze in it, and a closed eye has no picture either.
        guard openness > 0.12, openness < 0.95 else { return nil }

        guard let leftPatch = patch(leftPoints, frame: frame),
              let rightPatch = patch(rightPoints, frame: frame) else { return nil }

        var f = [Double](repeating: 0, count: GazeFeatures.dimension)
        f[0] = 1
        f[1] = mx
        f[2] = my
        f[3] = mx * mx
        f[4] = my * my
        f[5] = mx * my
        f[6] = openness
        f[7] = face.yaw?.doubleValue ?? 0
        f[8] = face.pitch?.doubleValue ?? 0
        f[9] = face.roll?.doubleValue ?? 0
        f[10] = Double(face.boundingBox.midX)
        f[11] = Double(face.boundingBox.midY)
        f[12] = Double(face.boundingBox.width)
        for i in 0..<GazeFeatures.patchCount {
            f[GazeFeatures.patchOffset + i] = leftPatch[i]
            f[GazeFeatures.patchOffset + GazeFeatures.patchCount + i] = rightPatch[i]
        }

        let lp = CGPoint(x: leftBox.minX + CGFloat(left.x) * leftBox.width,
                         y: leftBox.minY + CGFloat(left.y) * leftBox.height)
        let rp = CGPoint(x: rightBox.minX + CGFloat(right.x) * rightBox.width,
                         y: rightBox.minY + CGFloat(right.y) * rightBox.height)

        return Extraction(
            features: f,
            leftPupil: lp,
            rightPupil: rp,
            leftCrop: patchRect(leftPoints),
            rightCrop: patchRect(rightPoints),
            leftPatch: leftPatch,
            rightPatch: rightPatch,
            openness: openness
        )
    }

    private static func debugSnapshot(face: VNFaceObservation?,
                                      pixel: CVPixelBuffer,
                                      extracted: Extraction?) -> GazeDebugFrame? {
        var cgImage: CGImage?
        VTCreateCGImageFromCVPixelBuffer(pixel, options: nil, imageOut: &cgImage)
        guard let cgImage else { return nil }

        let size = CGSize(width: CVPixelBufferGetWidth(pixel),
                          height: CVPixelBufferGetHeight(pixel))
        let landmarks = face?.landmarks
        let leftEye = landmarks?.leftEye?.pointsInImage(imageSize: size) ?? []
        let rightEye = landmarks?.rightEye?.pointsInImage(imageSize: size) ?? []

        return GazeDebugFrame(
            image: cgImage,
            size: size,
            faceBox: face?.boundingBox,
            faceContour: landmarks?.faceContour?.pointsInImage(imageSize: size) ?? [],
            nose: landmarks?.nose?.pointsInImage(imageSize: size) ?? [],
            noseCrest: landmarks?.noseCrest?.pointsInImage(imageSize: size) ?? [],
            leftEye: leftEye,
            rightEye: rightEye,
            leftCrop: extracted?.leftCrop ?? patchRect(leftEye),
            rightCrop: extracted?.rightCrop ?? patchRect(rightEye),
            leftPupil: extracted?.leftPupil,
            rightPupil: extracted?.rightPupil,
            leftPatch: extracted?.leftPatch,
            rightPatch: extracted?.rightPatch,
            yaw: face?.yaw?.doubleValue ?? 0,
            pitch: face?.pitch?.doubleValue ?? 0,
            roll: face?.roll?.doubleValue ?? 0,
            openness: extracted?.openness ?? 0
        )
    }

    private static func patchRect(_ points: [CGPoint]) -> CGRect? {
        guard let box = bounds(points) else { return nil }
        let width = box.width * 1.18
        let height = box.height * 1.35
        guard width >= 5, height >= 3 else { return nil }
        return CGRect(x: box.midX - width / 2, y: box.midY - height / 2,
                      width: width, height: height)
    }

    /// A 12×6 greyscale picture of one eye, contrast-normalised.
    ///
    /// This is the part the centroid threw away. The pupil's dark disc lands
    /// in a different cell as the eye moves, the lid changes the upper rows,
    /// and a head turn skews the whole patch — all of it is signal.
    private static func patch(_ points: [CGPoint], frame: Frame) -> [Double]? {
        guard let box = bounds(points) else { return nil }

        // A little wider than the landmark box, so the corners and lashes are
        // included; a little taller, so the lid is.
        let width = box.width * 1.18
        let height = box.height * 1.35
        guard width >= 5, height >= 3 else { return nil }

        let minX = box.midX - width / 2
        let maxY = box.midY + height / 2
        let w = Double(GazeFeatures.patchWidth)
        let h = Double(GazeFeatures.patchHeight)

        var values = [Double]()
        values.reserveCapacity(GazeFeatures.patchCount)
        for row in 0..<GazeFeatures.patchHeight {
            let v = h <= 1 ? 0.5 : Double(row) / (h - 1)
            let y = maxY - v * Double(height)          // row 0 is the top lid
            for col in 0..<GazeFeatures.patchWidth {
                let u = w <= 1 ? 0.5 : Double(col) / (w - 1)
                values.append(frame.luma(x: Double(minX) + u * Double(width),
                                         yUp: y))
            }
        }

        let mean = values.reduce(0, +) / Double(values.count)
        var variance = 0.0
        for value in values {
            let d = value - mean
            variance += d * d
        }
        let sd = sqrt(variance / Double(values.count))
        // Flat grey: closed eye, washed out, or a landmark box in the dark.
        guard sd >= 0.02 else { return nil }

        return values.map { ($0 - mean) / sd }
    }

    /// Test hook: the patch for a supplied eye box and buffer.
    static func patchValues(points: [CGPoint], pixel: CVPixelBuffer) -> [Double]? {
        CVPixelBufferLockBaseAddress(pixel, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixel, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixel) else { return nil }
        let frame = Frame(bytes: base.assumingMemoryBound(to: UInt8.self),
                          stride: CVPixelBufferGetBytesPerRow(pixel),
                          width: CVPixelBufferGetWidth(pixel),
                          height: CVPixelBufferGetHeight(pixel))
        return patch(points, frame: frame)
    }

    private static func bounds(_ points: [CGPoint]) -> CGRect? {
        guard points.count >= 4 else { return nil }
        var rect = CGRect(origin: points[0], size: .zero)
        for p in points.dropFirst() { rect = rect.union(CGRect(origin: p, size: .zero)) }
        guard rect.width >= 6, rect.height >= 3 else { return nil }
        return rect
    }

    private static func landmarkCentre(_ region: VNFaceLandmarkRegion2D?,
                                       imageSize: CGSize,
                                       box: CGRect) -> (x: Double, y: Double, open: Double)? {
        guard let region, region.pointCount > 0 else { return nil }
        let points = region.pointsInImage(imageSize: imageSize)
        guard !points.isEmpty else { return nil }

        var sx = 0.0
        var sy = 0.0
        for p in points {
            sx += Double(p.x)
            sy += Double(p.y)
        }
        let cx = sx / Double(points.count)
        let cy = sy / Double(points.count)
        return (x: (cx - box.minX) / box.width,
                y: (cy - box.minY) / box.height,
                open: box.height / box.width)
    }

    /// Centre of the dark blob inside one eye, normalised to that eye's box.
    /// Vision's pupil landmarks are unreliable (often absent, and delivered in
    /// face-relative coordinates that move with the head), so the iris is found
    /// in the pixels instead.
    private static func pupil(in raw: [CGPoint],
                              frame: Frame) -> (x: Double, y: Double, open: Double)? {
        var minX = Double.infinity, maxX = -Double.infinity
        var minY = Double.infinity, maxY = -Double.infinity
        for p in raw {
            minX = min(minX, Double(p.x)); maxX = max(maxX, Double(p.x))
            minY = min(minY, Double(p.y)); maxY = max(maxY, Double(p.y))
        }

        let bw = maxX - minX
        let bh = maxY - minY
        guard bw >= 6, bh >= 3 else { return nil }
        let openness = bh / bw

        // Inner horizontal band excludes the corners, while keeping nearly all
        // of the vertical height (top 4% margin only) so upward gaze isn't clipped.
        let x0 = max(0, Int(minX + bw * 0.16))
        let x1 = min(frame.width - 1, Int(maxX - bw * 0.16))
        let y0 = max(0, Int(minY + bh * 0.10))
        let y1 = min(frame.height - 1, Int(maxY - bh * 0.04))
        guard x1 > x0 + 2, y1 > y0 + 1 else { return nil }

        var values: [Double] = []
        var px: [Int] = []
        var py: [Int] = []
        values.reserveCapacity((x1 - x0) * (y1 - y0))
        px.reserveCapacity(values.capacity)
        py.reserveCapacity(values.capacity)

        for yv in y0...y1 {
            let row = frame.height - 1 - yv
            if row < 0 || row >= frame.height { continue }
            for xv in x0...x1 {
                values.append(frame.luma(x: xv, y: row))
                px.append(xv)
                py.append(yv)
            }
        }
        guard values.count >= 16 else { return nil }

        let sorted = values.sorted()
        let k = max(3, Int(Double(sorted.count) * 0.10))
        let low = sorted.prefix(k).reduce(0, +) / Double(k)
        let rest = sorted.dropFirst(k)
        let high = rest.reduce(0, +) / Double(max(1, rest.count))

        // Washed out, closed, or no dark blob: no usable pupil.
        guard high - low >= 0.05 else { return nil }

        let cut = low + (high - low) * 0.45
        var sx = 0.0
        var sy = 0.0
        var sw = 0.0
        for i in 0..<values.count {
            let w = cut - values[i]
            if w <= 0 { continue }
            sx += Double(px[i]) * w
            sy += Double(py[i]) * w
            sw += w
        }
        guard sw > 0 else { return nil }

        return (x: (sx / sw - minX) / bw,
                y: (sy / sw - minY) / bh,
                open: openness)
    }
}
