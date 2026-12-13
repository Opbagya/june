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

    /// Pure new-base-v3 (v0.25 / 7cdbc0e) defaults. The tighter 0.37..0.63
    /// variant added in v0.26 amplified the corner pull and is gone.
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

        let minX = pct(xs, 0.03)
        let maxX = pct(xs, 0.97)
        let minY = pct(ys, 0.03)
        let maxY = pct(ys, 0.97)
        let cx = center?.0 ?? ((minX + maxX) * 0.5)
        let cy = center?.1 ?? ((minY + maxY) * 0.5)
        return GazeExtent(centerX: cx, centerY: cy,
                          minX: min(minX, cx - 0.025), maxX: max(maxX, cx + 0.025),
                          minY: min(minY, cy - 0.020), maxY: max(maxY, cy + 0.020))
    }

    /// One supervised measurement: "the pupil was at this position while the
    /// user was looking at this point on screen".
    struct Pair {
        var target: CGPoint
        var pupil: CGPoint
    }

    /// Fits the pupil→screen travel from confirmed calibration rings.
    ///
    /// The eye may only travel so far, so the mapping has to stretch that
    /// travel across the whole screen: a user whose pupil moves 0.05 to the
    /// left still has to reach the left edge. Each far-edge ring says "this
    /// pupil position means this point on screen"; the implied travel of each
    /// ring is combined by the median, so one odd glance cannot distort the
    /// result. A ring on an axis (West, East, North, South) is preferred over
    /// a corner ring for that axis, because a diagonal look shares its travel
    /// between both axes.
    ///
    /// The camera is unmirrored: looking **left** moves the pupil to a larger
    /// x, looking **right** to a smaller x, looking **up** to a smaller y and
    /// looking **down** to a larger y.
    static func fit(_ pairs: [Pair], center: CGPoint) -> GazeExtent {
        var ext = GazeExtent(centerX: center.x, centerY: center.y,
                             minX: center.x - 0.20, maxX: center.x + 0.20,
                             minY: center.y - 0.16, maxY: center.y + 0.16)

        struct Travel { var value: Double; var pure: Bool }

        func median(_ xs: [Travel]) -> Double? {
            guard !xs.isEmpty else { return nil }
            let s = xs.sorted { $0.value < $1.value }
            if s.count % 2 == 1 { return s[s.count / 2].value }
            return (s[s.count / 2 - 1].value + s[s.count / 2].value) / 2
        }
        func pick(_ xs: [Travel]) -> Double? {
            let pure = xs.filter { $0.pure }
            return median(pure.isEmpty ? xs : pure)
        }

        var left: [Travel] = []
        var right: [Travel] = []
        var up: [Travel] = []
        var down: [Travel] = []

        for p in pairs {
            let u = p.pupil.x - center.x
            let v = p.pupil.y - center.y
            // A ring on the vertical centre line is a pure up/down look; a ring
            // on the horizontal centre line is a pure left/right look.
            let pureVertical = abs(p.target.x - 0.5) < 0.001
            let pureHorizontal = abs(p.target.y - 0.5) < 0.001

            if p.target.x <= 0.10, u > 0.004 {
                left.append(Travel(value: 0.46 * u / max(0.05, 0.5 - p.target.x),
                                   pure: pureHorizontal))
            } else if p.target.x >= 0.90, u < -0.004 {
                right.append(Travel(value: 0.46 * -u / max(0.05, p.target.x - 0.5),
                                    pure: pureHorizontal))
            }
            if p.target.y <= 0.10, v < -0.004 {
                up.append(Travel(value: 0.46 * -v / max(0.05, 0.5 - p.target.y),
                                 pure: pureVertical))
            } else if p.target.y >= 0.90, v > 0.004 {
                down.append(Travel(value: 0.46 * v / max(0.05, p.target.y - 0.5),
                                   pure: pureVertical))
            }
        }

        if let m = pick(left) { ext.maxX = center.x + m }
        if let m = pick(right) { ext.minX = center.x - m }
        if let m = pick(up) { ext.minY = center.y - m }
        if let m = pick(down) { ext.maxY = center.y + m }

        // Clamp so a single odd glance cannot make the dot hypersensitive.
        ext.minX = min(ext.minX, ext.centerX - 0.045)
        ext.maxX = max(ext.maxX, ext.centerX + 0.045)
        ext.minY = min(ext.minY, ext.centerY - 0.035)
        ext.maxY = max(ext.maxY, ext.centerY + 0.035)
        ext.minX = max(ext.minX, ext.centerX - 0.35)
        ext.maxX = min(ext.maxX, ext.centerX + 0.35)
        ext.minY = max(ext.minY, ext.centerY - 0.30)
        ext.maxY = min(ext.maxY, ext.centerY + 0.30)
        return ext
    }
}

/// **Calibration truth correction.** A ridge fit over 57 eye features with
/// only ~200 samples shrinks toward the mean, so corners never quite arrive.
/// This learns the residual shape from the calibration targets themselves —
/// a small global shift plus a separate gain for each of the four directions —
/// and applies it to the live gaze point. Nothing drifts: the numbers are
/// fixed the moment calibration ends.
struct GazeCorrection: Codable, Equatable {
    var shiftX: Double = 0
    var shiftY: Double = 0
    var left: Double = 1
    var right: Double = 1
    var up: Double = 1
    var down: Double = 1

    static let identity = GazeCorrection()

    func apply(_ p: CGPoint) -> CGPoint {
        let x = p.x <= 0.5 ? 0.5 + left * (p.x - 0.5) + shiftX
                           : 0.5 + right * (p.x - 0.5) + shiftX
        let y = p.y <= 0.5 ? 0.5 + up * (p.y - 0.5) + shiftY
                           : 0.5 + down * (p.y - 0.5) + shiftY
        return CGPoint(x: min(1.02, max(-0.02, x)), y: min(1.02, max(-0.02, y)))
    }

    /// Least-squares fit of the correction against the calibration targets.
    static func fit(samples: [GazeSample], model: GazeModel) -> GazeCorrection {
        var c = GazeCorrection()
        let pairs = samples.compactMap { s -> (CGPoint, CGPoint)? in
            guard let p = model.point(s.features) else { return nil }
            return (p, CGPoint(x: s.x, y: s.y))
        }
        guard pairs.count >= 8 else { return c }

        var dx = 0.0, dy = 0.0
        for (p, t) in pairs {
            dx += t.x - p.x
            dy += t.y - p.y
        }
        c.shiftX = min(0.05, max(-0.05, dx / Double(pairs.count)))
        c.shiftY = min(0.05, max(-0.05, dy / Double(pairs.count)))

        func gain(for side: Int) -> Double {
            var num = 0.0, den = 0.0
            for (p, t) in pairs {
                let target = side < 2 ? t.x : t.y
                let shifted = side < 2 ? p.x + c.shiftX : p.y + c.shiftY
                let onSide = (side % 2 == 0) ? target <= 0.5 : target >= 0.5
                guard onSide else { continue }
                num += (shifted - 0.5) * (target - 0.5)
                den += (shifted - 0.5) * (shifted - 0.5)
            }
            guard den > 1e-6 else { return 1 }
            return min(2.6, max(0.5, num / den))
        }
        c.left = gain(for: 0)
        c.right = gain(for: 1)
        c.up = gain(for: 2)
        c.down = gain(for: 3)
        return c
    }

    /// Root-mean-square error of the *corrected* prediction against targets.
    static func rms(samples: [GazeSample], model: GazeModel, correction: GazeCorrection) -> Double {
        var err = 0.0
        var n = 0
        for s in samples {
            guard let p = model.point(s.features) else { continue }
            let c = correction.apply(p)
            err += (c.x - s.x) * (c.x - s.x) + (c.y - s.y) * (c.y - s.y)
            n += 1
        }
        guard n > 0 else { return 1 }
        return sqrt(err / Double(n))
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
    static let schema = 7

    static let minimumSamples = 45
}

/// Which mapping turns the fitted model into the live dot.
///
/// `.v2` is the `new-base-v2` accuracy math (`7cdbc0e`): the extent is estimated
/// from the calibration samples, the ridge model is applied directly, and the
/// reported error is the model's own RMS.
///
/// `.v031` is the mapping added in v0.31: a supervised extent while calibrating,
/// a calibration-truth correction that scales the prediction per direction, and
/// a plausibility gate on which ring samples are accepted. It is kept because it
/// is the honest alternative, not because it is in use.
enum GazeBase {
    case v2
    case v031
}

/// A linear model from eye appearance and extent-normalized pupil geometry to screen space.
struct GazeModel {

    static let dimension = GazeFeatures.dimension
    static let schema = GazeFeatures.schema

    let wx: [Double]
    let wy: [Double]
    let extent: GazeExtent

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

    func point(_ rawFeatures: [Double]) -> CGPoint? {
        guard rawFeatures.count == wx.count, wx.count == wy.count else { return nil }
        let features = Self.modelFeatures(rawFeatures, extent: extent)
        var x = 0.0
        var y = 0.0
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

        let model = GazeModel(wx: wx, wy: wy, extent: extent)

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
    private static let keyN = "june.gaze.frames"
    private static let keyError = "june.gaze.error"
    private static let keyCorrection = "june.gaze.correction"
    private static let keyPipeline = "june.gaze.pipeline"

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
        return GazeModel(wx: x, wy: y, extent: extent)
    }

    static func save(_ model: GazeModel, correction: GazeCorrection, frames: Int, error: Double) {
        UserDefaults.standard.set(GazeModel.schema, forKey: keySchema)
        UserDefaults.standard.set(model.wx, forKey: keyX)
        UserDefaults.standard.set(model.wy, forKey: keyY)
        if let data = try? JSONEncoder().encode(model.extent) {
            UserDefaults.standard.set(data, forKey: keyExtent)
        }
        if let data = try? JSONEncoder().encode(correction) {
            UserDefaults.standard.set(data, forKey: keyCorrection)
        }
        UserDefaults.standard.set(frames, forKey: keyN)
        UserDefaults.standard.set(error, forKey: keyError)
        UserDefaults.standard.set(GazeTracker.pipelineName, forKey: keyPipeline)
    }

    static func loadCorrection() -> GazeCorrection {
        guard let data = UserDefaults.standard.data(forKey: keyCorrection),
              let correction = try? JSONDecoder().decode(GazeCorrection.self, from: data) else {
            return .identity
        }
        return correction
    }

    static func clear() {
        for key in [keySchema, keyX, keyY, keyExtent, keyN, keyError, keyCorrection,
                    keyPipeline, "june.gaze.posture", "june.gaze.biasX", "june.gaze.biasY"] {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    /// Calibration saved by an older schema was fitted with a different mapping
    /// and cannot be trusted, so it is dropped rather than half-used.
    static func clearIfStale() {
        let schema = UserDefaults.standard.integer(forKey: keySchema)
        guard schema != 0, schema != GazeModel.schema else { return }
        clear()
    }

    /// A model fitted by one pipeline is meaningless to another: the same pupil
    /// position maps to a different number. Switching the pupil finder or the
    /// gaze mapping therefore costs one calibration rather than silently mixing.
    /// A stored model with no signature was fitted by the v0.31 pipeline.
    static func clearIfPipelineChanged() {
        guard exists else { return }
        let stored = UserDefaults.standard.string(forKey: keyPipeline) ?? "centroid+v031"
        guard stored != GazeTracker.pipelineName else { return }
        clear()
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
    /// The eye crop at 2×, drawn so the pupil is visible. Diagnostic only:
    /// the model still reads the 6×4 summary, never this image.
    let leftCropImage: CGImage?
    let rightCropImage: CGImage?
    /// The iris edge the pupil finder fitted, when the edge finder ran.
    let leftIris: IrisRing?
    let rightIris: IrisRing?
    let yaw: Double
    let pitch: Double
    let roll: Double
    let openness: Double
}

/// Radii of the fitted iris edge, in pixels, for the preview ring.
struct IrisRing {
    let rx: Double
    let ry: Double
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
    /// Raw pupil-in-eye coordinates for the calibration controller, so it can
    /// tell "the eyes are at their physical limit" from "the mapping is short".
    var onRawPupil: ((CGPoint) -> Void)?
    /// Fires once the centre pupil anchor is known.
    var onCenterAnchor: ((CGPoint) -> Void)?
    var captureDebugFrames = GazeDebugFrame.defaultVisible

    /// Live calibration correction learned from the targets themselves.
    private var correction = GazeCorrection.identity
    /// Pupil→screen mapping supervised by the confirmed calibration rings.
    private var supervised: GazeExtent?
    /// Every confirmed ring, so the mapping can be refitted from scratch.
    private var supervisedPairs: [GazeExtent.Pair] = []
    /// Explicit, user-triggered nudge ("recenter gaze"). Never drifts.
    private var manualOffset: CGPoint = .zero
    private var lastRawPoint: CGPoint?
    private var lastRawAt: Date = .distantPast
    private var lastPupil: CGPoint?
    private var pupilMinX = Double.greatestFiniteMagnitude
    private var pupilMaxX = -Double.greatestFiniteMagnitude
    private var pupilMinY = Double.greatestFiniteMagnitude
    private var pupilMaxY = -Double.greatestFiniteMagnitude
    /// The furthest the eyes have ever travelled from the centre, in pupil
    /// units.
    private var pupilMaxRadius = 0.0
    /// The pupil offset from the centre, and the furthest the eyes have ever
    /// travelled on each axis. Together they say "the eyes are at their
    /// physical limit" — the limit is an ellipse, because the eye rotates on
    /// two axes independently.
    private var saturatedOffset: CGPoint = .zero
    private var saturatedMaxX = 0.0
    private var saturatedMaxY = 0.0

    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "com.june.gaze")
    private var lastProcessed = Date.distantPast
    private var model: GazeModel?
    private var fitted = false
    private var samples: [GazeSample] = []
    private var collecting = false
    private var streaming = false
    private var centerAnchor: (Double, Double)?
    private var liveExtent: GazeExtent?
    private var guide = CGPoint(x: 0.5, y: 0.5)
    private var smoothed: CGPoint?
    private var recent: [CGPoint] = []
    private var recentFeatures: [[Double]] = []
    private var burstRemaining = 0
    private var burstTarget = CGPoint(x: 0.5, y: 0.5)
    /// Whether the burst frames may be labelled with the target. False when
    /// the eyes were demonstrably not pointing at it.
    private var burstRecord = true
    private var burstCompletion: ((Int, Bool) -> Void)?
    private var frames = 0
    private var seenWindow = 0
    private var faceWindow = 0
    private var totalWindow = 0
    private var lastEmit = Date.distantPast
    private(set) var running = false

    private let debug = ProcessInfo.processInfo.environment["JUNE_GAZE_DEBUG"] != nil

    override init() {
        model = GazeModelStore.load()
        correction = GazeModelStore.loadCorrection()
        fitted = model != nil
        super.init()
    }

    func reloadModel() {
        queue.async {
            self.model = GazeModelStore.load()
            self.correction = GazeModelStore.loadCorrection()
            self.fitted = self.model != nil
            self.smoothed = nil
            self.recent.removeAll()
            self.manualOffset = .zero
        }
    }

    /// Pure new-base-v3 has no implicit re-anchoring: the gaze point is only
    /// ever moved by an explicit command or by the calibration targets.
    func reinforceTarget(_ screenTarget: CGPoint) {}

    func notifyHUDVisible(at date: Date = Date()) {}

    /// "recenter gaze" — one explicit nudge so the point you are looking at
    /// becomes the requested target. Deliberately a single action, never a
    /// background drift loop.
    func recenterToPoint(_ target: CGPoint = CGPoint(x: 0.5, y: 0.5)) -> Bool {
        queue.sync {
            guard fitted, !collecting, let raw = lastRawPoint,
                  Date().timeIntervalSince(lastRawAt) < 1.2 else { return false }
            manualOffset = CGPoint(x: min(0.12, max(-0.12, target.x - raw.x)),
                                   y: min(0.12, max(-0.12, target.y - raw.y)))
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
            self.collecting = true
            self.streaming = false
            self.centerAnchor = nil
            self.liveExtent = nil
            self.supervised = nil
            self.supervisedPairs.removeAll(keepingCapacity: true)
            self.correction = GazeCorrection.identity
            self.manualOffset = .zero
            self.pupilMinX = Double.greatestFiniteMagnitude
            self.pupilMaxX = -Double.greatestFiniteMagnitude
            self.pupilMinY = Double.greatestFiniteMagnitude
            self.pupilMaxY = -Double.greatestFiniteMagnitude
            self.pupilMaxRadius = 0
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
    ///
    /// The sample is only labelled with the target when the eyes were actually
    /// pointing that way. A forced capture of a corner the user never reached
    /// used to poison the model — it taught "centre pupil = bottom-left corner"
    /// and dragged the gaze into that corner forever after.
    func captureTarget(_ point: CGPoint,
                       isCenter: Bool = false,
                       completion: @escaping (Int, Bool) -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            self.collecting = true
            self.guide = point
            let startIdx = self.samples.count

            let prior = Array(self.recentFeatures.suffix(6))
            let meanPupil = prior.isEmpty ? nil : CGPoint(
                x: prior.map { $0[1] }.reduce(0, +) / Double(prior.count),
                y: prior.map { $0[2] }.reduce(0, +) / Double(prior.count))
            // v0.31 refuses a ring sample whose eyes were pointed at a
            // neighbouring ring; the new-base-v2 mapping accepts every
            // confirmed ring, which is what it was calibrated with.
            let plausible = Self.gazeBase == .v031
                ? self.isPlausible(target: point, pupil: meanPupil) : true
            self.burstRecord = plausible

            if plausible {
                for f in prior {
                    self.samples.append(GazeSample(features: f, x: Double(point.x), y: Double(point.y)))
                }
            }

            self.burstTarget = point
            self.burstRemaining = 4
            self.burstCompletion = { [weak self] total, _ in
                guard let self else { return }
                if isCenter, plausible {
                    let slice = self.samples.dropFirst(startIdx)
                    if !slice.isEmpty {
                        let mx = slice.map { $0.features[1] }.reduce(0, +) / Double(slice.count)
                        let my = slice.map { $0.features[2] }.reduce(0, +) / Double(slice.count)
                        self.centerAnchor = (mx, my)
                        // v0.31 starts the supervised mapping at the measured
                        // centre; new-base-v2 keeps the plain extent estimate.
                        if Self.gazeBase == .v031 {
                            if self.supervised == nil {
                                self.supervised = GazeExtent(centerX: mx, centerY: my,
                                                             minX: mx - 0.20, maxX: mx + 0.20,
                                                             minY: my - 0.16, maxY: my + 0.16)
                            }
                            self.liveExtent = self.supervised
                        }
                        let anchor = CGPoint(x: mx, y: my)
                        DispatchQueue.main.async { self.onCenterAnchor?(anchor) }
                    }
                }
                // Every confirmed ring teaches the mapping where that pupil
                // position points on screen, so the next ring is reachable.
                if Self.gazeBase == .v031, plausible, let pupil = meanPupil {
                    self.learnSupervised(target: point, pupil: pupil)
                }
                completion(total, plausible)
            }

            // Safety valve: don't stall if eyes blinked right after Enter.
            self.queue.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                guard let self, let done = self.burstCompletion else { return }
                self.burstRemaining = 0
                self.burstCompletion = nil
                self.maybeProvisionalFit()
                let total = self.samples.count
                DispatchQueue.main.async { done(total, plausible) }
            }
        }
    }

    /// The angle between where the eyes are pointing and where the ring is.
    ///
    /// `offset` is the pupil offset from the centre anchor. The camera is
    /// unmirrored, so screen-left is a larger pupil x and screen-up is a
    /// smaller pupil y. `nil` for the centre ring, which has no direction.
    static func lookAngle(target: CGPoint, offset: CGPoint) -> Double? {
        let tdx = -(target.x - 0.5)
        let tdy = target.y - 0.5
        let targetLength = hypot(tdx, tdy)
        guard targetLength > 0.02 else { return nil }
        let length = hypot(offset.x, offset.y)
        guard length > 0 else { return nil }
        let cosine = (tdx * offset.x + tdy * offset.y) / (targetLength * length)
        return Foundation.acos(min(1, max(-1, cosine)))
    }

    /// Is the eye actually pointing at this target?
    ///
    /// The check is the *angle* between where the eyes are pointing and where
    /// the ring is, because a ring must not be labelled from a look aimed at
    /// its neighbour (looking at the top-right corner must never be recorded
    /// as an East sample).
    private func isPlausible(target: CGPoint, pupil: CGPoint?) -> Bool {
        guard let pupil, let center = centerAnchor else { return true }
        let dx = pupil.x - center.0
        let dy = pupil.y - center.1

        // Where the ring is, as a direction from the centre of the screen.
        let tdx = -(target.x - 0.5)
        let tdy = target.y - 0.5
        let targetLength = hypot(tdx, tdy)
        guard targetLength > 0.02 else { return true }   // the centre ring
        let length = hypot(dx, dy)
        // The look has to have moved enough to tell where it points. The bar
        // scales with how far this user's eyes travel, so a ring just off the
        // centre is still checkable for a short-travel user.
        guard length > max(0.002, pupilMaxRadius * 0.08) else { return false }

        guard let angle = Self.lookAngle(target: target,
                                         offset: CGPoint(x: dx, y: dy)) else {
            return true
        }
        // A ring on an axis is the easiest to confuse with its neighbour.
        let onAxis = abs(target.x - 0.5) < 0.06 || abs(target.y - 0.5) < 0.06
        return angle <= (onAxis ? 0.52 : 0.70)          // 30° / 40°
    }

    /// Folds a confirmed target into the live pupil→screen mapping.
    private func learnSupervised(target: CGPoint, pupil: CGPoint) {
        supervisedPairs.append(GazeExtent.Pair(target: target, pupil: pupil))
        let center = centerAnchor.map { CGPoint(x: $0.0, y: $0.1) } ?? CGPoint(x: 0.5, y: 0.5)
        let ext = GazeExtent.fit(supervisedPairs, center: center)
        supervised = ext
        liveExtent = ext
    }

    /// True when the eyes have gone as far as they physically can in the
    /// direction of `target` — the ring can never be hit by eye travel alone,
    /// so this is the "I really am looking there" signal.
    ///
    /// The eye rotates on two axes independently, so the limit is an *ellipse*:
    /// the pupil is at the edge of its travel in x and/or in y. The look also
    /// has to point at the ring, so a look at the top-right corner never
    /// counts as "East".
    func isSaturated(toward target: CGPoint) -> Bool {
        // Only the edge rings need this. The interior rings are reached by the
        // dot itself, so the user has to land on them exactly.
        guard abs(target.x - 0.5) > 0.40 || abs(target.y - 0.5) > 0.40 else { return false }

        let dx = saturatedOffset.x
        let dy = saturatedOffset.y
        let radius = hypot(dx, dy)
        guard radius > 0.006 else { return false }

        // The look has to point at the ring, not at its neighbour.
        if let angle = Self.lookAngle(target: target, offset: saturatedOffset) {
            guard angle <= 0.70 else { return false }       // 40°
        }

        // And the eyes have to be at the edge of their travel in that
        // direction, measured per axis.
        let ex = dx / max(0.008, saturatedMaxX)
        let ey = dy / max(0.008, saturatedMaxY)
        return ex * ex + ey * ey >= 0.64
    }

    /// Recomputed on the camera queue so the UI thread never waits on it.
    private func updateSaturation() {
        guard let pupil = lastPupil, let center = centerAnchor else {
            saturatedOffset = .zero
            saturatedMaxX = 0
            saturatedMaxY = 0
            return
        }
        let dx = pupil.x - center.0
        let dy = pupil.y - center.1
        pupilMaxRadius = max(pupilMaxRadius, hypot(dx, dy))
        saturatedMaxX = max(saturatedMaxX, abs(dx))
        saturatedMaxY = max(saturatedMaxY, abs(dy))
        saturatedOffset = CGPoint(x: dx, y: dy)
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
            guard let fit = GazeModel.fit(samples, extent: ext) else {
                return (samples.count, 1, false)
            }
            // Calibration truth: v0.31 learns the residual shape from the
            // targets so the corners the user actually looked at are the corners
            // they get. new-base-v2 applies the ridge model directly and reports
            // its own RMS, which is the number it was approved on.
            let correction: GazeCorrection
            let rms: Double
            if Self.gazeBase == .v031 {
                correction = GazeCorrection.fit(samples: samples, model: fit.model)
                rms = GazeCorrection.rms(samples: samples, model: fit.model,
                                         correction: correction)
            } else {
                correction = .identity
                rms = fit.rms
            }
            model = fit.model
            self.correction = correction
            let ok = rms <= 0.16
            fitted = ok
            if ok {
                GazeModelStore.save(fit.model, correction: correction,
                                    frames: samples.count, error: rms)
            }
            return (samples.count, rms, ok)
        }
    }

    // MARK: Capture

    func captureOutput(_ output: AVCaptureOutput,
                       didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        let now = Date()
        guard let pixel = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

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

        if streaming {
            samples.append(GazeSample(features: features, x: Double(guide.x), y: Double(guide.y)))
            if samples.count >= GazeFeatures.minimumSamples, samples.count % 30 == 0 {
                maybeProvisionalFit()
            }
        }

        if burstRemaining > 0 {
            if burstRecord {
                samples.append(GazeSample(features: features,
                                          x: Double(burstTarget.x),
                                          y: Double(burstTarget.y)))
            }
            burstRemaining -= 1
            if burstRemaining == 0, let done = burstCompletion {
                burstCompletion = nil
                maybeProvisionalFit()
                let total = samples.count
                DispatchQueue.main.async { done(total, true) }
            }
        }

        // Raw pupil tracking: the calibration controller needs to know when the
        // eyes have reached their physical limit in a direction.
        let pupil = CGPoint(x: features[1], y: features[2])
        lastPupil = pupil
        pupilMinX = min(pupilMinX, pupil.x)
        pupilMaxX = max(pupilMaxX, pupil.x)
        pupilMinY = min(pupilMinY, pupil.y)
        pupilMaxY = max(pupilMaxY, pupil.y)
        if let onRawPupil {
            DispatchQueue.main.async { onRawPupil(pupil) }
        }
        updateSaturation()

        // new-base-v2 mapping: the fitted model is the dot. v0.31 adds the
        // calibration-truth correction and the explicit recenter nudge on top.
        let provisional = !fitted
        var raw: CGPoint
        if collecting {
            raw = Self.rough(features, extent: supervised ?? liveExtent ?? .default)
        } else if let model, let predicted = model.point(features) {
            if Self.gazeBase == .v031 {
                raw = correction.apply(predicted)
            } else {
                raw = predicted
            }
            // The explicit recenter is a user action, not part of the mapping,
            // so it stays in both bases. It only ever moves on request.
            raw = CGPoint(x: raw.x + manualOffset.x, y: raw.y + manualOffset.y)
        } else {
            raw = Self.rough(features, extent: liveExtent ?? .default)
        }
        lastRawPoint = raw
        lastRawAt = now

        let point = smooth(raw)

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
        guard let found = pupil(in: points, frame: frame) else { return nil }
        return (x: found.x, y: found.y, open: found.open)
    }

    /// Test hook: the edge fit, forced on regardless of `JUNE_PUPIL`. Returns
    /// the centre in eye-box coordinates and how many opposite-edge pairs
    /// agreed, so a test can prove the fit actually ran.
    static func irisCentre(points: [CGPoint],
                           pixel: CVPixelBuffer) -> (x: Double, y: Double, edges: Int)? {
        var minX = Double.infinity, maxX = -Double.infinity
        var minY = Double.infinity, maxY = -Double.infinity
        for p in points {
            minX = min(minX, Double(p.x)); maxX = max(maxX, Double(p.x))
            minY = min(minY, Double(p.y)); maxY = max(maxY, Double(p.y))
        }
        let bw = maxX - minX
        let bh = maxY - minY
        guard bw >= 6, bh >= 3 else { return nil }

        CVPixelBufferLockBaseAddress(pixel, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixel, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixel) else { return nil }
        let frame = Frame(bytes: base.assumingMemoryBound(to: UInt8.self),
                          stride: CVPixelBufferGetBytesPerRow(pixel),
                          width: CVPixelBufferGetWidth(pixel),
                          height: CVPixelBufferGetHeight(pixel))

        guard let seed = pupil(in: points, frame: frame) else { return nil }
        guard let fit = irisFit(minX: minX, maxX: maxX, minY: minY, maxY: maxY,
                                frame: frame,
                                seed: (minX + seed.x * bw, minY + seed.y * bh))
        else { return nil }
        return (x: (fit.x - minX) / bw, y: (fit.y - minY) / bh, edges: fit.edges)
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
        let leftIris: IrisRing?
        let rightIris: IrisRing?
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

        return Extraction(
            features: f,
            leftPupil: lp,
            rightPupil: rp,
            leftCrop: patchRect(leftPoints),
            rightCrop: patchRect(rightPoints),
            leftPatch: leftPatch,
            rightPatch: rightPatch,
            leftIris: left.ring,
            rightIris: right.ring,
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
        let leftCrop = extracted?.leftCrop ?? patchRect(leftEye)
        let rightCrop = extracted?.rightCrop ?? patchRect(rightEye)

        return GazeDebugFrame(
            image: cgImage,
            size: size,
            faceBox: face?.boundingBox,
            faceContour: landmarks?.faceContour?.pointsInImage(imageSize: size) ?? [],
            nose: landmarks?.nose?.pointsInImage(imageSize: size) ?? [],
            noseCrest: landmarks?.noseCrest?.pointsInImage(imageSize: size) ?? [],
            leftEye: leftEye,
            rightEye: rightEye,
            leftCrop: leftCrop,
            rightCrop: rightCrop,
            leftPupil: extracted?.leftPupil,
            rightPupil: extracted?.rightPupil,
            leftPatch: extracted?.leftPatch,
            rightPatch: extracted?.rightPatch,
            leftCropImage: eyeImage(leftCrop, from: cgImage, size: size),
            rightCropImage: eyeImage(rightCrop, from: cgImage, size: size),
            leftIris: extracted?.leftIris,
            rightIris: extracted?.rightIris,
            yaw: face?.yaw?.doubleValue ?? 0,
            pitch: face?.pitch?.doubleValue ?? 0,
            roll: face?.roll?.doubleValue ?? 0,
            openness: extracted?.openness ?? 0
        )
    }

    /// Two-times magnified copy of one eye, so the pupil can be seen clearly.
    ///
    /// This is for the eye, not for the model: the ridge fit still reads the
    /// 6×4 contrast-normalised summary. Upscaling adds no information — it only
    /// stops the eye from being a 48×24 pt block of cells — and the redraw
    /// through a bitmap means the image owns its pixels instead of borrowing
    /// the capture pool buffer.
    private static func eyeImage(_ rect: CGRect?, from image: CGImage,
                                 size: CGSize) -> CGImage? {
        guard let rect, rect.width >= 6, rect.height >= 4 else { return nil }
        // The crop boxes are bottom-left pixel space; CGImage is top-left.
        let crop = CGRect(x: rect.minX,
                          y: size.height - rect.maxY,
                          width: rect.width,
                          height: rect.height)
            .integral
            .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard !crop.isNull, crop.width >= 4, crop.height >= 3,
              let cropped = image.cropping(to: crop) else { return nil }

        let scale: CGFloat = 2
        let width = Int(crop.width * scale)
        let height = Int(crop.height * scale)
        guard width >= 8, height >= 6,
              let ctx = CGContext(data: nil, width: width, height: height,
                                  bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()
    }

    private static func patchRect(_ points: [CGPoint]) -> CGRect? {
        guard let box = bounds(points) else { return nil }
        let width = box.width * 1.18
        let height = box.height * 1.35
        guard width >= 5, height >= 3 else { return nil }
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
                                       box: CGRect) -> (x: Double, y: Double, open: Double, ring: IrisRing?)? {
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
                open: box.height / box.width,
                ring: nil)
    }

    /// Centre of the dark blob inside one eye, normalised to that eye's box.
    /// Vision's pupil landmarks are unreliable (often absent, and delivered in
    /// face-relative coordinates that move with the head), so the iris is found
    /// in the pixels instead.
    private static func pupil(in raw: [CGPoint],
                              frame: Frame) -> (x: Double, y: Double, open: Double, ring: IrisRing?)? {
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

        var cxPix = sx / sw
        var cyPix = sy / sw
        var ring: IrisRing?

        // Experiment (`JUNE_PUPIL=iris`): refine the dark-blob centroid onto the
        // iris edge. The centroid is still the starting guess and the fallback.
        if pupilFinder == .iris,
           let fit = irisFit(minX: minX, maxX: maxX, minY: minY, maxY: maxY,
                             frame: frame, seed: (cxPix, cyPix)),
           fit.edges >= 4 {
            cxPix = fit.x
            cyPix = fit.y
            ring = fit.ring
        }

        return (x: (cxPix - minX) / bw,
                y: (cyPix - minY) / bh,
                open: openness,
                ring: ring)
    }

    enum PupilFinder { case centroid, iris }

    /// Which pupil centre finder is in use. The approved base is `.centroid`;
    /// `JUNE_PUPIL=iris` turns on the edge fit for comparison.
    static let pupilFinder: PupilFinder =
        ProcessInfo.processInfo.environment["JUNE_PUPIL"] == "iris" ? .iris : .centroid

    static var pupilFinderName: String {
        pupilFinder == .iris ? "iris" : "centroid"
    }

    /// The live mapping. `JUNE_GAZE_BASE=v031` returns to the v0.31 layers for
    /// comparison; everything else gets the new-base-v2 accuracy math.
    static let gazeBase: GazeBase =
        ProcessInfo.processInfo.environment["JUNE_GAZE_BASE"] == "v031" ? .v031 : .v2

    static var gazeBaseName: String {
        gazeBase == .v2 ? "v2" : "v031"
    }

    /// Everything that changes the meaning of a stored model: the pupil finder
    /// and the mapping. A model is only valid for the exact pair that fitted it.
    static var pipelineName: String {
        "\(pupilFinderName)+\(gazeBaseName)"
    }

    private struct IrisFit {
        let x: Double
        let y: Double
        let ring: IrisRing?
        let edges: Int
    }

    /// Edge-based pupil centre, in pixel coordinates (Vision y-up).
    ///
    /// The dark-blob centroid is pulled by anything else dark — lashes, a lid
    /// crease, the brow — and by a half-closed lid, because those change the
    /// amount of dark mass, not where the pupil is. The pupil's *edge* is a
    /// circle/ellipse, and for any ellipse the midpoint of a chord through its
    /// centre is the centre. So: cast a pair of opposite rays, find the
    /// dark-to-light edge on each, and take the midpoint; repeat that for 12
    /// pairs, take the median of the midpoints, and iterate three times from
    /// the centroid seed. A bad pair (lash, brow, lid) cannot move a median of
    /// twelve much, and it does not need the whole circle to be visible.
    private static func irisFit(minX: Double, maxX: Double, minY: Double, maxY: Double,
                                frame: Frame, seed: (Double, Double)) -> IrisFit? {
        let bw = maxX - minX
        let bh = maxY - minY
        guard bw >= 8, bh >= 5 else { return nil }
        let maxRadius = min(0.55 * min(bw, bh), 64)
        guard maxRadius >= 5 else { return nil }

        let limitX = (minX + bw * 0.04, maxX - bw * 0.04)
        let limitY = (minY + bh * 0.04, maxY - bh * 0.04)

        var cx = seed.0
        var cy = seed.1
        var pairs = 0

        for pass in 0..<3 {
            let reach = maxRadius * (pass == 0 ? 1.0 : 0.85)
            var midX: [Double] = []
            var midY: [Double] = []
            for i in 0..<12 {
                let a = Double(i) * Double.pi / 12
                guard let p = irisEdge(frame: frame, centre: (cx, cy), angle: a, reach: reach),
                      let q = irisEdge(frame: frame, centre: (cx, cy), angle: a + Double.pi, reach: reach)
                else { continue }
                let mx = (p.0 + q.0) / 2
                let my = (p.1 + q.1) / 2
                // A midpoint outside the eye is not a chord of this pupil.
                if mx > limitX.0, mx < limitX.1, my > limitY.0, my < limitY.1 {
                    midX.append(mx)
                    midY.append(my)
                }
            }
            guard midX.count >= 4 else { return nil }
            pairs = midX.count
            let nx = median(midX)
            let ny = median(midY)
            // One pass may not teleport the centre onto a lash.
            let step = maxRadius * 0.35
            cx += max(-step, min(step, nx - cx))
            cy += max(-step, min(step, ny - cy))
        }

        // Radii from the four cardinal rays, for the preview ring only.
        var rx = 0.0
        var ry = 0.0
        if let e = irisEdge(frame: frame, centre: (cx, cy), angle: 0, reach: maxRadius),
           let w = irisEdge(frame: frame, centre: (cx, cy), angle: Double.pi, reach: maxRadius) {
            rx = (hypot(e.0 - cx, e.1 - cy) + hypot(w.0 - cx, w.1 - cy)) / 2
        }
        if let n = irisEdge(frame: frame, centre: (cx, cy), angle: Double.pi / 2, reach: maxRadius),
           let s = irisEdge(frame: frame, centre: (cx, cy), angle: -Double.pi / 2, reach: maxRadius) {
            ry = (hypot(n.0 - cx, n.1 - cy) + hypot(s.0 - cx, s.1 - cy)) / 2
        }
        let ring = (rx >= 3 && ry >= 3) ? IrisRing(rx: rx, ry: ry) : nil

        return IrisFit(x: cx, y: cy, ring: ring, edges: pairs)
    }

    /// The strongest dark-to-light edge along a ray, with subpixel refinement.
    private static func irisEdge(frame: Frame, centre: (Double, Double),
                                 angle: Double, reach: Double)
        -> (Double, Double)? {
        let dx = cos(angle)
        let dy = sin(angle)
        let step = 0.75
        let start = max(2.0, reach * 0.18)
        guard reach > start + step * 2 else { return nil }

        var samples: [(Double, Double)] = []
        var previous = frame.luma(x: centre.0 + dx * start, yUp: centre.1 + dy * start)
        var r = start + step
        while r <= reach {
            let value = frame.luma(x: centre.0 + dx * r, yUp: centre.1 + dy * r)
            samples.append((r, value - previous))     // dark inside, lighter outside
            previous = value
            r += step
        }
        guard samples.count >= 3 else { return nil }

        var best = 1
        for i in 1..<(samples.count - 1) where samples[i].1 > samples[best].1 {
            best = i
        }
        guard samples[best].1 >= 0.045 else { return nil }

        // Parabolic peak: the edge is between samples, and the pupil moves by
        // fractions of a pixel per frame.
        let d0 = samples[best - 1].1
        let d1 = samples[best].1
        let d2 = samples[best + 1].1
        let denominator = d0 - 2 * d1 + d2
        let offset = abs(denominator) > 1e-6 ? 0.5 * (d0 - d2) / denominator : 0
        let distance = samples[best].0 + max(-0.5, min(0.5, offset)) * step
        return (centre.0 + dx * distance, centre.1 + dy * distance)
    }

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        let mid = sorted.count / 2
        return sorted.count % 2 == 0 ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
    }
}
