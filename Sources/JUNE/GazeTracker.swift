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

/// Per-user pupil envelope measured from Center + the 360° eye-rotation sweep.
/// Normalising upward and downward travel separately solves the anatomy mismatch
/// where an eyelid lets the iris travel farther down than up in pixels.
struct GazeExtent: Codable, Equatable {
    var centerX: Double
    var centerY: Double
    var minX: Double
    var maxX: Double
    var minY: Double
    var maxY: Double

    static let `default` = GazeExtent(
        centerX: 0.50, centerY: 0.50,
        minX: 0.30, maxX: 0.70,
        minY: 0.34, maxY: 0.68
    )

    func normalize(mx: Double, my: Double) -> (nx: Double, ny: Double) {
        let nx: Double
        if mx <= centerX {
            nx = (centerX - mx) / max(0.025, centerX - minX)
        } else {
            nx = -(mx - centerX) / max(0.025, maxX - centerX)
        }

        let ny: Double
        if my <= centerY {
            ny = -(centerY - my) / max(0.020, centerY - minY)
        } else {
            ny = (my - centerY) / max(0.020, maxY - centerY)
        }

        return (min(1.4, max(-1.4, nx)), min(1.4, max(-1.4, ny)))
    }

    static func estimate(from samples: [GazeSample],
                         center: (Double, Double)? = nil) -> GazeExtent {
        let xs = samples.map { $0.features[1] }.sorted()
        let ys = samples.map { $0.features[2] }.sorted()
        guard !xs.isEmpty, !ys.isEmpty else { return .default }

        func pct(_ sorted: [Double], _ p: Double) -> Double {
            let idx = min(sorted.count - 1, max(0, Int((Double(sorted.count - 1) * p).rounded())))
            return sorted[idx]
        }

        let minX = pct(xs, 0.02)
        let maxX = pct(xs, 0.98)
        let minY = pct(ys, 0.02)
        let maxY = pct(ys, 0.98)
        let cx = center?.0 ?? ((minX + maxX) * 0.5)
        let cy = center?.1 ?? ((minY + maxY) * 0.5)
        return GazeExtent(centerX: cx, centerY: cy,
                          minX: min(minX, cx - 0.025), maxX: max(maxX, cx + 0.025),
                          minY: min(minY, cy - 0.020), maxY: max(maxY, cy + 0.020))
    }
}

/// Eye-only feature vector: normalized pupil travel + quadratic terms +
/// openness + binocular difference + compact 6×4 greyscale eye patches.
///
/// Head pose and face box are deliberately excluded so the model cannot cheat
/// by tracking head turns instead of eye rotation.
///
/// Layout:
///   0        bias
///   1,2      pupil-in-eye mx, my (normalized via `GazeExtent` inside `GazeModel`)
///   3,4,5    nx², ny², nx·ny
///   6        openness (eye height / width)
///   7,8      left - right pupil separation (dx, dy)
///   9…       left eye patch, 6×4, then right eye patch, 6×4
enum GazeFeatures {
    static let patchWidth = 6
    static let patchHeight = 4
    static let patchCount = patchWidth * patchHeight
    static let patchOffset = 9
    static let dimension = patchOffset + patchCount * 2
    static let schema = 6

    static let minimumSamples = 45
}

/// Neutral face/lid posture captured at calibration time so slow lid-tilt or
/// desk-move changes can be detected and compensated automatically in the background.
struct GazePosture: Codable, Equatable {
    var pitch: Double
    var faceX: Double
    var faceY: Double
    var faceWidth: Double

    static let zero = GazePosture(pitch: 0, faceX: 0.5, faceY: 0.5, faceWidth: 0)
}

/// A linear model from eye appearance and extent-normalized pupil geometry to screen space.
struct GazeModel {

    static let dimension = GazeFeatures.dimension
    static let schema = GazeFeatures.schema

    let wx: [Double]
    let wy: [Double]
    let extent: GazeExtent
    var posture: GazePosture = .zero
    var biasX: Double = 0
    var biasY: Double = 0

    /// Converts raw extracted features `(mx, my, ...)` into extent-normalized
    /// model inputs `(nx, ny, nx², ny², nx·ny, ...)`.
    static func modelFeatures(_ raw: [Double], extent: GazeExtent) -> [Double] {
        var f = raw
        let (nx, ny) = extent.normalize(mx: raw[1], my: raw[2])
        f[1] = nx
        f[2] = ny
        f[3] = nx * nx
        f[4] = ny * ny
        f[5] = nx * ny
        return f
    }

    func point(_ rawFeatures: [Double], postureOffset: CGPoint = .zero) -> CGPoint? {
        guard rawFeatures.count == wx.count, wx.count == wy.count else { return nil }
        let features = Self.modelFeatures(rawFeatures, extent: extent)
        var x = biasX + Double(postureOffset.x)
        var y = biasY + Double(postureOffset.y)
        for i in 0..<wx.count {
            x += wx[i] * features[i]
            y += wy[i] * features[i]
        }
        guard x.isFinite, y.isFinite else { return nil }
        return CGPoint(x: min(1, max(0, x)), y: min(1, max(0, y)))
    }

    /// Ridge fit on extent-normalized, standardised features.
    static func fit(_ rawSamples: [GazeSample],
                    extent suppliedExtent: GazeExtent? = nil,
                    posture: GazePosture = .zero,
                    lambda: Double = 0) -> (model: GazeModel, rms: Double)? {
        guard rawSamples.count >= GazeFeatures.minimumSamples else { return nil }
        let d = dimension
        for s in rawSamples where s.features.count != d { return nil }

        let extent = suppliedExtent ?? GazeExtent.estimate(from: rawSamples)
        let samples = rawSamples.map {
            GazeSample(features: modelFeatures($0.features, extent: extent), x: $0.x, y: $0.y)
        }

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

        for i in 1..<d {
            let penalty = i < GazeFeatures.patchOffset ? ridge * 0.15 : ridge * 8.0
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

        rescale(samples: samples, weights: &wx, target: { $0.x })
        rescale(samples: samples, weights: &wy, target: { $0.y })

        let model = GazeModel(wx: wx, wy: wy, extent: extent, posture: posture)

        var err = 0.0
        for s in rawSamples {
            guard let p = model.point(s.features) else { return nil }
            err += (p.x - s.x) * (p.x - s.x) + (p.y - s.y) * (p.y - s.y)
        }
        return (model, sqrt(err / Double(rawSamples.count)))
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
    private static let keyExtent = "june.gaze.extent"
    private static let keyPosture = "june.gaze.posture"
    private static let keyBiasX = "june.gaze.biasX"
    private static let keyBiasY = "june.gaze.biasY"
    private static let keyN = "june.gaze.frames"
    private static let keyError = "june.gaze.error"

    static var exists: Bool {
        guard UserDefaults.standard.integer(forKey: keySchema) == GazeModel.schema else {
            return false
        }
        guard let x = UserDefaults.standard.array(forKey: keyX) as? [Double],
              let y = UserDefaults.standard.array(forKey: keyY) as? [Double],
              UserDefaults.standard.data(forKey: keyExtent) != nil else {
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
              let y = UserDefaults.standard.array(forKey: keyY) as? [Double],
              let data = UserDefaults.standard.data(forKey: keyExtent),
              let extent = try? JSONDecoder().decode(GazeExtent.self, from: data) else {
            return nil
        }
        let posture: GazePosture
        if let pData = UserDefaults.standard.data(forKey: keyPosture),
           let decoded = try? JSONDecoder().decode(GazePosture.self, from: pData) {
            posture = decoded
        } else {
            posture = .zero
        }
        // Clear any pre-v0.21 horizontal bias accumulated from off-center reading.
        let cleanedKey = "june.gaze.biasCleanV21"
        var bx = UserDefaults.standard.double(forKey: keyBiasX)
        var by = UserDefaults.standard.double(forKey: keyBiasY)
        if !UserDefaults.standard.bool(forKey: cleanedKey) {
            bx = 0
            by = 0
            UserDefaults.standard.set(0.0, forKey: keyBiasX)
            UserDefaults.standard.set(0.0, forKey: keyBiasY)
            UserDefaults.standard.set(true, forKey: cleanedKey)
        }
        return GazeModel(wx: x, wy: y, extent: extent, posture: posture, biasX: bx, biasY: by)
    }

    static func save(_ model: GazeModel, frames: Int, error: Double) {
        UserDefaults.standard.set(GazeModel.schema, forKey: keySchema)
        UserDefaults.standard.set(model.wx, forKey: keyX)
        UserDefaults.standard.set(model.wy, forKey: keyY)
        if let data = try? JSONEncoder().encode(model.extent) {
            UserDefaults.standard.set(data, forKey: keyExtent)
        }
        if let pData = try? JSONEncoder().encode(model.posture) {
            UserDefaults.standard.set(pData, forKey: keyPosture)
        }
        UserDefaults.standard.set(model.biasX, forKey: keyBiasX)
        UserDefaults.standard.set(model.biasY, forKey: keyBiasY)
        UserDefaults.standard.set(frames, forKey: keyN)
        UserDefaults.standard.set(error, forKey: keyError)
    }

    static func saveBias(x: Double, y: Double) {
        UserDefaults.standard.set(x, forKey: keyBiasX)
        UserDefaults.standard.set(y, forKey: keyBiasY)
    }

    static func clear() {
        for key in [keySchema, keyX, keyY, keyExtent, keyPosture, keyBiasX, keyBiasY, keyN, keyError] {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }
}

// MARK: - Debug snapshot

/// Build-time diagnostic snapshot of one camera frame: the camera image plus
/// the face, nose, eye contours, patch crop boxes, and pupil points JUNE read
/// from it. Off by default in user-facing builds (`JUNE_GAZE_PREVIEW=1` or `P` enables it).
struct GazeDebugFrame {
    static let enabled = ProcessInfo.processInfo.environment["JUNE_NO_PREVIEW"] == nil
    static let defaultVisible = ProcessInfo.processInfo.environment["JUNE_GAZE_PREVIEW"] == "1"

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

/// Carries gaze cleanly all the way to the outermost bezel (0.004 / 0.996) when
/// the user looks steadily into the outer edge zone of any side, and releases
/// immediately as soon as gaze moves back inward.
struct EdgeReachAssist {
    private var leftSince: Date?
    private var rightSince: Date?
    private var topSince: Date?
    private var bottomSince: Date?
    private var lastPoint: CGPoint?

    let zone: CGFloat = 0.17
    let releaseZone: CGFloat = 0.22
    let holdDelay: TimeInterval = 0.28
    let rampDuration: TimeInterval = 0.45

    mutating func reset() {
        leftSince = nil
        rightSince = nil
        topSince = nil
        bottomSince = nil
        lastPoint = nil
    }

    mutating func apply(_ p: CGPoint, now: Date) -> CGPoint {
        let prev = lastPoint
        lastPoint = p

        let nx = Self.updateAxis(coord: p.x, prevCoord: prev?.x, isLowEdge: true,
                                 since: &leftSince, now: now,
                                 zone: zone, releaseZone: releaseZone,
                                 holdDelay: holdDelay, rampDuration: rampDuration)
        let nx2 = (nx == p.x)
            ? Self.updateAxis(coord: p.x, prevCoord: prev?.x, isLowEdge: false,
                              since: &rightSince, now: now,
                              zone: zone, releaseZone: releaseZone,
                              holdDelay: holdDelay, rampDuration: rampDuration)
            : nx

        let ny = Self.updateAxis(coord: p.y, prevCoord: prev?.y, isLowEdge: true,
                                 since: &topSince, now: now,
                                 zone: zone, releaseZone: releaseZone,
                                 holdDelay: holdDelay, rampDuration: rampDuration)
        let ny2 = (ny == p.y)
            ? Self.updateAxis(coord: p.y, prevCoord: prev?.y, isLowEdge: false,
                              since: &bottomSince, now: now,
                              zone: zone, releaseZone: releaseZone,
                              holdDelay: holdDelay, rampDuration: rampDuration)
            : ny

        return CGPoint(x: min(1, max(0, nx2)), y: min(1, max(0, ny2)))
    }

    private static func updateAxis(coord: CGFloat, prevCoord: CGFloat?,
                                   isLowEdge: Bool, since: inout Date?, now: Date,
                                   zone: CGFloat, releaseZone: CGFloat,
                                   holdDelay: TimeInterval, rampDuration: TimeInterval) -> CGFloat {
        let inZone = isLowEdge ? (coord < zone) : (coord > 1 - zone)
        let pastRelease = isLowEdge ? (coord > releaseZone) : (coord < 1 - releaseZone)
        let movedInward = prevCoord.map {
            isLowEdge ? (coord - $0 > 0.045) : ($0 - coord > 0.045)
        } ?? false

        if pastRelease || movedInward {
            since = nil
            return coord
        }
        if inZone {
            if since == nil { since = now }
        }
        guard let start = since else { return coord }
        let held = now.timeIntervalSince(start)
        guard held >= holdDelay else { return coord }
        let t = min(1.0, (held - holdDelay) / rampDuration)
        let pull = CGFloat(t * t * (3 - 2 * t)) * 0.94
        let target: CGFloat = isLowEdge ? 0.004 : 0.996
        return coord + (target - coord) * pull
    }
}

// MARK: - Tracker

/// Low-resolution camera frames in, a coarse screen point out. Frames are
/// read in place and dropped; nothing is copied out or written.
final class GazeTracker: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {

    enum ShakeMethod: String {
        case vision, corner
    }

    var onGaze: ((CGPoint?, Bool, Bool) -> Void)?
    var onStatus: ((String) -> Void)?
    var onFit: ((Double) -> Void)?
    /// Frames with a face, frames with usable eyes, frames at all. Feeds the
    /// live counter on the canvas, so a silent failure is visible.
    var onCounters: ((Int, Int, Int) -> Void)?
    var onDebug: ((GazeDebugFrame) -> Void)?
    var onCameraShake: ((Date, Double, Bool) -> Void)?
    var onPostureAdjusted: ((String) -> Void)?
    /// Reports which screen corner (0=TL, 1=TR, 2=BR, 3=BL) the raw eye
    /// movement is currently pointing toward during Test 1 corner-tracing.
    var onRawCorner: ((Int?) -> Void)?
    var detectShake = false
    var captureDebugFrames = GazeDebugFrame.defaultVisible

    let shakeMethod: ShakeMethod = {
        ProcessInfo.processInfo.environment["JUNE_SHAKE_METHOD"] == "vision" ? .vision : .corner
    }()
    private var shakeTracker = CameraShakeDetector()
    private var edgeAssist = EdgeReachAssist()

    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "com.june.gaze")
    private var lastProcessed = Date.distantPast
    private var model: GazeModel?
    private var fitted = false
    private var samples: [GazeSample] = []
    private var rollSamples: [GazeSample] = []
    private var calibrationPostures: [GazePosture] = []
    private var collecting = false
    private var rollingEnvelope = false
    private var streaming = false
    private var centerAnchor: (Double, Double)?
    private var liveExtent: GazeExtent?
    private var guide = CGPoint(x: 0.5, y: 0.5)
    private var smoothed: CGPoint?
    private var recent: [CGPoint] = []
    private var recentFeatures: [[Double]] = []
    private var burstRemaining = 0
    private var burstTarget = CGPoint(x: 0.5, y: 0.5)
    private var burstCompletion: ((Int) -> Void)?

    // Background auto-calibration state (all local, in memory + UserDefaults bias)
    private var slowPosture: GazePosture?
    private var settledPosture: GazePosture?
    private var postureTransitionSince: Date?
    private var postureBoostUntil: Date = .distantPast
    private var lastPostureNoticeAt: Date = .distantPast
    private var lastRawPoint: CGPoint?
    private var lastRawAt: Date = .distantPast
    private var steadyAnchor: CGPoint?
    private var steadySince: Date = .distantPast
    private var fixationMean: CGPoint?
    private var fixationTicks = 0
    private var hudVisibleUntil: Date = .distantPast
    private var lastBiasSaveAt: Date = .distantPast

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

    func reloadModel() {
        queue.async {
            self.model = GazeModelStore.load()
            self.fitted = self.model != nil
            self.smoothed = nil
            self.recent.removeAll()
            self.edgeAssist.reset()
            self.slowPosture = nil
            self.settledPosture = self.model?.posture
            self.fixationMean = nil
            self.fixationTicks = 0
        }
    }

    /// Implicit anchor (Idea 2): when JUNE acts on a UI element via voice or
    /// lid-tap, nudge the local gaze bias toward that element's true screen center.
    func reinforceTarget(_ screenTarget: CGPoint) {
        queue.async { [weak self] in
            guard let self, self.fitted, var m = self.model,
                  let raw = self.lastRawPoint,
                  Date().timeIntervalSince(self.lastRawAt) < 0.9 else { return }
            let dx = Double(screenTarget.x - raw.x)
            let dy = Double(screenTarget.y - raw.y)
            guard hypot(dx, dy) <= 0.18 else { return }

            m.biasX = min(0.08, max(-0.08, m.biasX + dx * 0.18))
            m.biasY = min(0.08, max(-0.08, m.biasY + dy * 0.18))
            self.model = m
            GazeModelStore.saveBias(x: m.biasX, y: m.biasY)
        }
    }

    /// Called when the top HUD bar becomes visible so natural top-bar glances
    /// gently keep vertical bias accurate without saying any command.
    func notifyHUDVisible(at date: Date = Date()) {
        queue.async {
            self.hudVisibleUntil = date.addingTimeInterval(1.4)
        }
    }

    /// Instant recenter (optional manual fallback for "recenter gaze").
    func recenterToPoint(_ target: CGPoint = CGPoint(x: 0.5, y: 0.5)) -> Bool {
        queue.sync {
            guard fitted, var m = model,
                  let raw = lastRawPoint,
                  Date().timeIntervalSince(lastRawAt) < 1.2 else { return false }
            let dx = Double(target.x - raw.x)
            let dy = Double(target.y - raw.y)
            guard hypot(dx, dy) <= 0.35 else { return false }
            m.biasX = min(0.20, max(-0.20, m.biasX + dx * 0.65))
            m.biasY = min(0.20, max(-0.20, m.biasY + dy * 0.65))
            model = m
            GazeModelStore.saveBias(x: m.biasX, y: m.biasY)
            return true
        }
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
        // Add the camera input BEFORE checking `canSetSessionPreset`: before an
        // input is attached, `canSetSessionPreset(.hd1920x1080)` returns true
        // even on a 720p hardware camera (like M1 Air), which then makes
        // `canAddInput` fail silently and delivers zero frames.
        if session.inputs.isEmpty {
            guard session.canAddInput(input) else {
                session.commitConfiguration()
                onStatus?("Could not attach camera input")
                return false
            }
            session.addInput(input)
        }

        let requested = ProcessInfo.processInfo.environment["JUNE_GAZE_PRESET"]
        if requested == "medium", session.canSetSessionPreset(.medium) {
            session.sessionPreset = .medium
        } else if requested == "720", session.canSetSessionPreset(.hd1280x720) {
            session.sessionPreset = .hd1280x720
        } else if session.canSetSessionPreset(.hd1920x1080) {
            session.sessionPreset = .hd1920x1080
        } else if session.canSetSessionPreset(.hd1280x720) {
            session.sessionPreset = .hd1280x720
        }

        if session.outputs.isEmpty {
            let output = AVCaptureVideoDataOutput()
            output.alwaysDiscardsLateVideoFrames = true
            output.videoSettings = [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)
            ]
            output.setSampleBufferDelegate(self, queue: queue)
            guard session.canAddOutput(output) else {
                session.commitConfiguration()
                onStatus?("Could not attach camera output")
                return false
            }
            session.addOutput(output)
        }

        session.commitConfiguration()
        queue.async { [weak self] in
            self?.session.startRunning()
        }
        running = true
        return true
    }

    func stop() {
        guard running else { return }
        running = false
        queue.async { [weak self] in
            self?.session.stopRunning()
        }
    }

    // MARK: Calibration

    func setGuide(_ point: CGPoint) {
        queue.async { self.guide = point }
    }

    func beginCollecting() {
        queue.async {
            self.samples.removeAll(keepingCapacity: true)
            self.rollSamples.removeAll(keepingCapacity: true)
            self.calibrationPostures.removeAll(keepingCapacity: true)
            self.collecting = true
            self.rollingEnvelope = false
            self.streaming = false
            self.centerAnchor = nil
            self.liveExtent = nil
            self.burstRemaining = 0
            self.burstCompletion = nil
            self.model = nil
            self.fitted = false
            self.smoothed = nil
            self.recent.removeAll()
        }
    }

    func lockCenterFromRecent() {
        queue.async {
            let slice = self.recentFeatures.suffix(8)
            guard !slice.isEmpty else { return }
            let mx = slice.map { $0[1] }.reduce(0, +) / Double(slice.count)
            let my = slice.map { $0[2] }.reduce(0, +) / Double(slice.count)
            self.centerAnchor = (mx, my)
        }
    }

    func setRollingEnvelope(_ enabled: Bool) {
        queue.async {
            self.rollingEnvelope = enabled
            if enabled {
                self.rollSamples.removeAll(keepingCapacity: true)
            } else if !self.rollSamples.isEmpty {
                let raw = GazeExtent.estimate(from: self.rollSamples, center: self.centerAnchor)
                // Test 1 now traces the 4 actual corners of the MacBook screen,
                // so ~0.94x maps directly to the true screen corners without
                // looking outside the lid.
                let lRaw = max(0.03, raw.maxX - raw.centerX)
                let rRaw = max(0.03, raw.centerX - raw.minX)
                let smallH = min(lRaw, rRaw)
                let leftSpan = min(lRaw, smallH * 1.35) * 0.96
                let rightSpan = min(rRaw, smallH * 1.35) * 0.96
                let up = max(0.020, (raw.centerY - raw.minY) * 0.96)
                let down = max(0.020, (raw.maxY - raw.centerY) * 0.96)
                self.liveExtent = GazeExtent(
                    centerX: raw.centerX, centerY: raw.centerY,
                    minX: raw.centerX - rightSpan, maxX: raw.centerX + leftSpan,
                    minY: raw.centerY - up, maxY: raw.centerY + down
                )
            }
        }
    }

    func refitFromCollected() {
        queue.async {
            self.maybeProvisionalFit()
        }
    }

    func setStreaming(_ enabled: Bool) {
        queue.async {
            self.streaming = enabled
            if !enabled {
                self.liveExtent = GazeExtent.estimate(from: self.samples, center: self.centerAnchor)
                self.maybeProvisionalFit()
            }
        }
    }

    /// Captures ~10 stationary frames around an Enter press (the last 6 valid
    /// frames already holding steady on the dot + 4 fresh frames right after).
    func captureTarget(_ point: CGPoint,
                       isCenter: Bool = false,
                       completion: @escaping (Int) -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            self.collecting = true
            self.guide = point
            let startIdx = self.samples.count
            let prior = self.recentFeatures.suffix(6)
            for f in prior {
                self.samples.append(GazeSample(features: f, x: Double(point.x), y: Double(point.y)))
            }
            self.burstTarget = point
            self.burstRemaining = 4
            self.burstCompletion = { [weak self] total in
                if isCenter, let self {
                    let slice = self.samples.dropFirst(startIdx)
                    if !slice.isEmpty {
                        let mx = slice.map { $0.features[1] }.reduce(0, +) / Double(slice.count)
                        let my = slice.map { $0.features[2] }.reduce(0, +) / Double(slice.count)
                        self.centerAnchor = (mx, my)
                    }
                }
                completion(total)
            }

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
        guard samples.count >= GazeFeatures.minimumSamples else { return }
        let ext = GazeExtent.estimate(from: samples, center: centerAnchor)
        liveExtent = ext
        guard let fit = GazeModel.fit(samples, extent: ext) else { return }
        model = fit.model
        fitted = false
        DispatchQueue.main.async { self.onFit?(fit.rms) }
    }

    func finishCollecting() -> (frames: Int, rms: Double, ok: Bool) {
        queue.sync {
            collecting = false
            streaming = false
            burstRemaining = 0
            burstCompletion = nil
            guard samples.count >= GazeFeatures.minimumSamples else {
                return (samples.count, 1, false)
            }
            let ext = GazeExtent.estimate(from: samples, center: centerAnchor)
            let basePosture: GazePosture
            if calibrationPostures.isEmpty {
                basePosture = .zero
            } else {
                let n = Double(calibrationPostures.count)
                basePosture = GazePosture(
                    pitch: calibrationPostures.map { $0.pitch }.reduce(0, +) / n,
                    faceX: calibrationPostures.map { $0.faceX }.reduce(0, +) / n,
                    faceY: calibrationPostures.map { $0.faceY }.reduce(0, +) / n,
                    faceWidth: calibrationPostures.map { $0.faceWidth }.reduce(0, +) / n
                )
            }
            guard let fit = GazeModel.fit(samples, extent: ext, posture: basePosture) else {
                return (samples.count, 1, false)
            }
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
        guard let pixel = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        // Shake detection runs at full camera fps (30 fps) before the 18 fps
        // face-landmark throttle so short 20-30 ms lid taps aren't missed.
        if detectShake || onCameraShake != nil,
           let shake = shakeTracker.feed(pixel: pixel, method: shakeMethod, now: now) {
            if debug {
                NSLog("JUNE cam-shake (%.2f px, %@, rigid=%d)",
                      shake.shift, shakeMethod.rawValue, shake.rigidBurst ? 1 : 0)
            }
            DispatchQueue.main.async { self.onCameraShake?(now, shake.shift, shake.rigidBurst) }
        }

        guard now.timeIntervalSince(lastProcessed) >= 1.0 / 18.0 else { return }
        lastProcessed = now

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

        if GazeDebugFrame.enabled, captureDebugFrames, onDebug != nil,
           let snapshot = Self.debugSnapshot(face: faces.first, pixel: pixel, extracted: extracted) {
            DispatchQueue.main.async { self.onDebug?(snapshot) }
        }

        guard let extracted, let features = extracted.features as [Double]? else {
            DispatchQueue.main.async { self.onGaze?(nil, false, true) }
            return
        }

        frames += 1
        recentFeatures.append(features)
        if recentFeatures.count > 8 { recentFeatures.removeFirst(recentFeatures.count - 8) }

        if rollingEnvelope {
            rollSamples.append(GazeSample(features: features, x: Double(guide.x), y: Double(guide.y)))
            let (cx, cy) = centerAnchor ?? (0.5, 0.5)
            // Unmirrored camera: mx > cx = looking Left; my < cy = looking Up.
            let dxScreen = cx - features[1]   // negative = left, positive = right
            let dyScreen = features[2] - cy   // negative = up, positive = down
            let corner: Int?
            if abs(dxScreen) >= 0.022 && abs(dyScreen) >= 0.014 {
                if dxScreen < 0 && dyScreen < 0 { corner = 0 }       // Top-Left
                else if dxScreen > 0 && dyScreen < 0 { corner = 1 }  // Top-Right
                else if dxScreen > 0 && dyScreen > 0 { corner = 2 }  // Bottom-Right
                else { corner = 3 }                                  // Bottom-Left
            } else {
                corner = nil
            }
            if onRawCorner != nil {
                DispatchQueue.main.async { self.onRawCorner?(corner) }
            }
        }

        if streaming {
            samples.append(GazeSample(features: features, x: Double(guide.x), y: Double(guide.y)))
            if samples.count >= GazeFeatures.minimumSamples, samples.count % 30 == 0 {
                maybeProvisionalFit()
            }
        }

        if burstRemaining > 0 {
            calibrationPostures.append(extracted.posture)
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

        // Background auto-calibration (only on desktop after calibration finishes):
        //   1. Slow lid/laptop-move posture baseline offset
        //   2. Automatic steady-fixation & HUD-glance drift recentering
        let postureOffset = updatePosture(extracted.posture, now: now)
        let provisional = !fitted
        let raw = model?.point(features, postureOffset: postureOffset)
               ?? Self.rough(features, extent: liveExtent ?? .default)

        lastRawPoint = raw
        lastRawAt = now
        adaptBackgroundBias(raw: raw, now: now)

        var point = smooth(raw)
        if fitted && !collecting {
            point = edgeAssist.apply(point, now: now)
        }

        if debug, frames % 30 == 0 {
            let f = features.prefix(10).map { String(format: "%.2f", $0) }
            NSLog("JUNE gaze %@ ... -> %.3f, %.3f (%@)",
                  f.joined(separator: " "), point.x, point.y,
                  provisional ? "rough" : "fitted")
        }

        DispatchQueue.main.async { self.onGaze?(point, true, provisional) }
    }

    /// The prior, before calibration finishes: extent-normalized pupil-in-eye
    /// position mapped across the screen. Moves when the eyes move, not head.
    static func rough(_ f: [Double], extent: GazeExtent = .default) -> CGPoint {
        let (nx, ny) = extent.normalize(mx: f[1], my: f[2])
        let x = 0.5 + nx * 0.46
        let y = 0.5 + ny * 0.46
        return CGPoint(x: min(0.97, max(0.03, x)),
                       y: min(0.97, max(0.03, y)))
    }

    // MARK: Background posture & drift adaptation

    private func updatePosture(_ cur: GazePosture, now: Date) -> CGPoint {
        guard fitted, !collecting, let m = model else { return .zero }

        // Very slow 2.5s EMA so quick head glances don't move the offset,
        // while moving the laptop or tilting the lid settles into slowPosture.
        let slow: GazePosture
        if let prev = slowPosture {
            let a = 0.028
            slow = GazePosture(
                pitch: prev.pitch + (cur.pitch - prev.pitch) * a,
                faceX: prev.faceX + (cur.faceX - prev.faceX) * a,
                faceY: prev.faceY + (cur.faceY - prev.faceY) * a,
                faceWidth: prev.faceWidth + (cur.faceWidth - prev.faceWidth) * a
            )
        } else {
            slow = cur
        }
        slowPosture = slow

        // Detect when the MacBook lid or seat shifts significantly and settles.
        if let settled = settledPosture, settled.faceWidth > 0.05 {
            let moved = abs(slow.faceY - settled.faceY) > 0.055
                     || abs(slow.faceX - settled.faceX) > 0.075
                     || abs(slow.pitch - settled.pitch) > 0.08
            if moved {
                if postureTransitionSince == nil {
                    postureTransitionSince = now
                } else if now.timeIntervalSince(postureTransitionSince!) >= 1.2,
                          abs(cur.faceY - slow.faceY) < 0.025,
                          abs(cur.faceX - slow.faceX) < 0.03 {
                    // Settled in new lid/laptop angle: boost auto-recenter for 10 s.
                    settledPosture = slow
                    postureTransitionSince = nil
                    fixationMean = nil
                    fixationTicks = 0
                    postureBoostUntil = now.addingTimeInterval(10.0)
                    if now.timeIntervalSince(lastPostureNoticeAt) >= 15.0 {
                        lastPostureNoticeAt = now
                        DispatchQueue.main.async {
                            self.onPostureAdjusted?("Adjusted gaze to new screen angle")
                        }
                    }
                }
            } else {
                postureTransitionSince = nil
            }
        } else if slow.faceWidth > 0.05 {
            settledPosture = slow
        }

        // Slow baseline pitch / vertical-angle compensation (Idea 3).
        guard m.posture.faceWidth > 0.05 else { return .zero }
        let dyFace = slow.faceY - m.posture.faceY
        let dPitch = slow.pitch - m.posture.pitch
        var dy = 0.0
        if abs(dyFace) > 0.025 { dy += dyFace * 0.40 }
        if abs(dPitch) > 0.04 { dy += dPitch * 0.25 }
        dy = min(0.14, max(-0.14, dy))
        return CGPoint(x: 0, y: dy)
    }

    private func adaptBackgroundBias(raw: CGPoint, now: Date) {
        guard fitted, !collecting, var m = model else { return }

        // Track steady fixations (gaze staying within 0.035 screen units).
        if let anchor = steadyAnchor, hypot(raw.x - anchor.x, raw.y - anchor.y) <= 0.035 {
            steadyAnchor = CGPoint(x: anchor.x * 0.8 + raw.x * 0.2,
                                   y: anchor.y * 0.8 + raw.y * 0.2)
        } else {
            steadyAnchor = raw
            steadySince = now
            return
        }

        guard now.timeIntervalSince(steadySince) >= 0.45 else { return }

        // HUD glance anchor: if JUNE's top bar is visible and user looks near it,
        // gently pull vertical bias so the top bar stays reachable.
        if now < hudVisibleUntil,
           raw.x >= 0.30, raw.x <= 0.70, raw.y <= 0.20 {
            m.biasX = min(0.06, max(-0.06, m.biasX + (0.50 - Double(raw.x)) * 0.03))
            m.biasY = min(0.08, max(-0.08, m.biasY + (0.04 - Double(raw.y)) * 0.04))
            model = m
            if now.timeIntervalSince(lastBiasSaveAt) >= 4.0 {
                lastBiasSaveAt = now
                GazeModelStore.saveBias(x: m.biasX, y: m.biasY)
            }
            return
        }

        // Only adjust vertical posture/lid drift during central steady fixations;
        // never pull horizontal biasX toward center while reading on the left or right.
        guard raw.x >= 0.20, raw.x <= 0.80, raw.y >= 0.18, raw.y <= 0.82 else { return }
        let boost = now < postureBoostUntil
        let emaAlpha = boost ? 0.035 : 0.008
        if let fm = fixationMean {
            fixationMean = CGPoint(x: fm.x + (raw.x - fm.x) * emaAlpha,
                                   y: fm.y + (raw.y - fm.y) * emaAlpha)
        } else {
            fixationMean = raw
        }
        fixationTicks += 1
        guard fixationTicks % 20 == 0, let fm = fixationMean else { return }

        let step = boost ? 0.10 : 0.03
        m.biasY = min(0.08, max(-0.08, m.biasY + (0.48 - Double(fm.y)) * step))
        model = m
        if now.timeIntervalSince(lastBiasSaveAt) >= 4.0 {
            lastBiasSaveAt = now
            GazeModelStore.saveBias(x: m.biasX, y: m.biasY)
        }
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
        let posture: GazePosture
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
        let ly = 1 - left.y
        let ry = 1 - right.y
        let my = (ly + ry) / 2
        let openness = (left.open + right.open) / 2

        // A full blink has no gaze in it, but squinted or half-closed lids (and
        // looking down at the Dock) lower openness to ~0.05, so keep tracking down to 0.045.
        guard openness > 0.045, openness < 0.95 else { return nil }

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
        f[7] = left.x - right.x
        f[8] = ly - ry
        for i in 0..<GazeFeatures.patchCount {
            f[GazeFeatures.patchOffset + i] = leftPatch[i]
            f[GazeFeatures.patchOffset + GazeFeatures.patchCount + i] = rightPatch[i]
        }

        let lp = CGPoint(x: leftBox.minX + CGFloat(left.x) * leftBox.width,
                         y: leftBox.minY + CGFloat(left.y) * leftBox.height)
        let rp = CGPoint(x: rightBox.minX + CGFloat(right.x) * rightBox.width,
                         y: rightBox.minY + CGFloat(right.y) * rightBox.height)

        let posture = GazePosture(
            pitch: face.pitch?.doubleValue ?? 0,
            faceX: Double(face.boundingBox.midX),
            faceY: Double(face.boundingBox.midY),
            faceWidth: Double(face.boundingBox.width)
        )

        return Extraction(
            features: f,
            posture: posture,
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
        guard width >= 5, height >= 2 else { return nil }
        return CGRect(x: box.midX - width / 2, y: box.midY - height / 2,
                      width: width, height: height)
    }

    /// A 6×4 greyscale picture of one eye, contrast-normalised.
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
        guard width >= 5, height >= 2 else { return nil }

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
        guard sd >= 0.014 else { return nil }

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
        guard rect.width >= 6, rect.height >= 2 else { return nil }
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
        guard bw >= 6, bh >= 2 else { return nil }
        let openness = bh / bw

        // Narrow 5% horizontal trim keeps extreme left/right gaze inside the eye
        // corners while 2% vertical trim tracks squinted/half-closed lids.
        let x0 = max(0, Int(minX + bw * 0.05))
        let x1 = min(frame.width - 1, Int(maxX - bw * 0.05))
        let y0 = max(0, Int(minY + bh * 0.02))
        let y1 = min(frame.height - 1, Int(maxY - bh * 0.02))
        guard x1 > x0 + 2, y1 >= y0 + 1 else { return nil }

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
        guard values.count >= 8 else { return nil }

        let sorted = values.sorted()
        let k = max(2, Int(Double(sorted.count) * 0.10))
        let low = sorted.prefix(k).reduce(0, +) / Double(k)
        let rest = sorted.dropFirst(k)
        let high = rest.reduce(0, +) / Double(max(1, rest.count))

        // Washed out, closed, or no dark blob: no usable pupil.
        guard high - low >= 0.032 else { return nil }

        let cut = low + (high - low) * 0.28
        var sx = 0.0
        var sy = 0.0
        var sw = 0.0
        for i in 0..<values.count {
            let d = cut - values[i]
            if d <= 0 { continue }
            // Squared weight concentrates on the dark pupil core rather than
            // letting eyelashes or lid creases pull the centroid toward center.
            let w = d * d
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

// MARK: - Camera micro-shake detector

/// Measures frame-to-frame camera lid shake for tap detection, supporting both
/// Vision's built-in `VNTranslationalImageRegistrationRequest` (downscaled copy)
/// and a direct ~40-line corner-patch SAD shift check on the camera buffer.
final class CameraShakeDetector {

    private var prevTiny: CVPixelBuffer?
    private var curTiny: CVPixelBuffer?
    private var prevCornerL: [UInt8]?
    private var prevCornerR: [UInt8]?
    private var baseline: Double = 0.25
    private var lastTrigger: Date = .distantPast

    private let tinyW = 320
    private let tinyH = 180
    private let threshold: Double = {
        if let raw = ProcessInfo.processInfo.environment["JUNE_SHAKE_THRESHOLD"], let v = Double(raw) {
            return v
        }
        return 0.38
    }()

    func feed(pixel: CVPixelBuffer,
              method: GazeTracker.ShakeMethod,
              now: Date) -> (shift: Double, rigidBurst: Bool)? {
        let fullW = CVPixelBufferGetWidth(pixel)
        let fullH = CVPixelBufferGetHeight(pixel)
        guard fullW >= 160, fullH >= 120 else { return nil }

        let measured: (shift: Double, rigid: Bool)?
        switch method {
        case .vision:
            measured = measureVision(pixel: pixel, fullW: fullW, fullH: fullH).map { ($0, false) }
        case .corner:
            measured = measureCorner(pixel: pixel, fullW: fullW, fullH: fullH)
        }

        guard let measured, measured.shift.isFinite else { return nil }
        let shift = measured.shift
        let prevBaseline = baseline
        let spike = shift - prevBaseline
        baseline = min(1.2, prevBaseline * 0.85 + shift * 0.15)

        guard shift >= threshold, spike >= 0.25,
              now.timeIntervalSince(lastTrigger) >= 0.25 else {
            return nil
        }
        lastTrigger = now
        let rigidBurst = method == .corner && measured.rigid && prevBaseline < 0.32 && shift >= 0.85 && spike >= 0.60
        return (shift, rigidBurst)
    }

    private func measureVision(pixel: CVPixelBuffer, fullW: Int, fullH: Int) -> Double? {
        if curTiny == nil {
            CVPixelBufferCreate(nil, tinyW, tinyH, kCVPixelFormatType_32BGRA, nil, &curTiny)
        }
        guard let dst = curTiny else { return nil }

        CVPixelBufferLockBaseAddress(pixel, .readOnly)
        CVPixelBufferLockBaseAddress(dst, [])
        if let sBase = CVPixelBufferGetBaseAddress(pixel),
           let dBase = CVPixelBufferGetBaseAddress(dst) {
            let sStride = CVPixelBufferGetBytesPerRow(pixel)
            let dStride = CVPixelBufferGetBytesPerRow(dst)
            let sPtr = sBase.assumingMemoryBound(to: UInt32.self)
            let dPtr = dBase.assumingMemoryBound(to: UInt32.self)
            for y in 0..<tinyH {
                let sy = (y * fullH) / tinyH
                let sRow = sPtr + sy * (sStride / 4)
                let dRow = dPtr + y * (dStride / 4)
                for x in 0..<tinyW {
                    let sx = (x * fullW) / tinyW
                    dRow[x] = sRow[sx]
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(dst, [])
        CVPixelBufferUnlockBaseAddress(pixel, .readOnly)

        defer {
            let old = prevTiny
            prevTiny = dst
            curTiny = old
        }

        guard let ref = prevTiny else { return nil }
        let req = VNTranslationalImageRegistrationRequest(targetedCVPixelBuffer: ref)
        do {
            try VNImageRequestHandler(cvPixelBuffer: dst, orientation: .up).perform([req])
        } catch {
            return nil
        }
        guard let obs = req.results?.first as? VNImageTranslationAlignmentObservation else { return nil }
        let tx = Double(obs.alignmentTransform.tx) * Double(fullW) / Double(tinyW)
        let ty = Double(obs.alignmentTransform.ty) * Double(fullH) / Double(tinyH)
        return hypot(tx, ty)
    }

    /// ~40-line corner-patch shift check: samples two 28×28 greyscale background
    /// patches in the top-left and top-right corners (outside the face), finds
    /// the SAD minimum in [-4..4] with parabolic sub-pixel refinement, and
    /// checks whether both corners shifted coherently (rigid lid shake).
    private func measureCorner(pixel: CVPixelBuffer, fullW: Int, fullH: Int) -> (shift: Double, rigid: Bool)? {
        let size = 28
        let padX = max(8, Int(Double(fullW) * 0.04))
        let padY = max(8, Int(Double(fullH) * 0.06))
        let rx = max(0, fullW - padX - size)
        guard padX + size + 5 < fullW, padY + size + 5 < fullH else { return nil }

        CVPixelBufferLockBaseAddress(pixel, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixel, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixel) else { return nil }
        let stride = CVPixelBufferGetBytesPerRow(pixel)
        let bytes = base.assumingMemoryBound(to: UInt8.self)

        func grabPatch(x0: Int, y0: Int) -> [UInt8] {
            var buf = [UInt8](repeating: 0, count: size * size)
            for r in 0..<size {
                let rowOff = (y0 + r) * stride
                for c in 0..<size {
                    let o = rowOff + (x0 + c) * 4
                    let y = (Int(bytes[o]) * 29 + Int(bytes[o + 1]) * 150 + Int(bytes[o + 2]) * 77) >> 8
                    buf[r * size + c] = UInt8(y)
                }
            }
            return buf
        }

        let curL = grabPatch(x0: padX, y0: padY)
        let curR = grabPatch(x0: rx, y0: padY)
        defer { prevCornerL = curL; prevCornerR = curR }
        guard let pL = prevCornerL, let pR = prevCornerR else { return nil }

        return Self.measureCornerShift(prevL: pL, prevR: pR, curL: curL, curR: curR, size: size)
    }

    static func measureCornerShift(prevL: [UInt8], prevR: [UInt8],
                                   curL: [UInt8], curR: [UInt8],
                                   size: Int = 28) -> (shift: Double, rigid: Bool) {
        func bestShift(prev: [UInt8], cur: [UInt8]) -> (dx: Double, dy: Double) {
            let margin = 4
            let span = margin * 2 + 1
            var grid = [Int](repeating: 0, count: span * span)
            var best = Int.max
            var bestDx = 0, bestDy = 0
            for dy in -margin...margin {
                for dx in -margin...margin {
                    var sad = 0
                    for r in margin..<(size - margin) {
                        for c in margin..<(size - margin) {
                            sad += abs(Int(prev[(r + dy) * size + (c + dx)]) - Int(cur[r * size + c]))
                        }
                    }
                    grid[(dy + margin) * span + (dx + margin)] = sad
                    if sad < best { best = sad; bestDx = dx; bestDy = dy }
                }
            }
            func refine(_ idx: Int, at fixedOther: Int, horizontal: Bool) -> Double {
                guard idx > -margin, idx < margin else { return Double(idx) }
                let s0 = horizontal
                    ? grid[(fixedOther + margin) * span + (idx - 1 + margin)]
                    : grid[(idx - 1 + margin) * span + (fixedOther + margin)]
                let s1 = best
                let s2 = horizontal
                    ? grid[(fixedOther + margin) * span + (idx + 1 + margin)]
                    : grid[(idx + 1 + margin) * span + (fixedOther + margin)]
                let denom = s0 - 2 * s1 + s2
                guard denom > 0 else { return Double(idx) }
                let delta = min(0.5, max(-0.5, 0.5 * Double(s0 - s2) / Double(denom)))
                return Double(idx) + delta
            }
            return (refine(bestDx, at: bestDy, horizontal: true),
                    refine(bestDy, at: bestDx, horizontal: false))
        }

        let sL = bestShift(prev: prevL, cur: curL)
        let sR = bestShift(prev: prevR, cur: curR)
        let sameSign = (sL.dx * sR.dx >= -0.05) && (sL.dy * sR.dy >= -0.05)
        let rigid = sameSign && hypot(sL.dx - sR.dx, sL.dy - sR.dy) <= 1.2
        let avg = hypot((sL.dx + sR.dx) * 0.5, (sL.dy + sR.dy) * 0.5)
        return (avg, rigid)
    }
}
