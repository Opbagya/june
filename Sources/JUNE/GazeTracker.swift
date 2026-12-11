import AVFoundation
import Vision
import CoreGraphics
import Foundation

/// A 12-number linear model from face landmarks to a screen point. About 200
/// bytes on disk; no images, no video, no audio.
struct GazeModel {
    static let dimension = 12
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
}

enum GazeModelStore {
    private static let keyX = "june.gaze.wx"
    private static let keyY = "june.gaze.wy"
    private static let keyN = "june.gaze.points"

    static var exists: Bool {
        UserDefaults.standard.array(forKey: keyX) != nil
    }

    static var pointCount: Int {
        UserDefaults.standard.integer(forKey: keyN)
    }

    static func load() -> GazeModel? {
        guard let x = UserDefaults.standard.array(forKey: keyX) as? [Double],
              let y = UserDefaults.standard.array(forKey: keyY) as? [Double],
              x.count == GazeModel.dimension, y.count == GazeModel.dimension else {
            return nil
        }
        return GazeModel(wx: x, wy: y)
    }

    static func save(_ model: GazeModel, points: Int) {
        UserDefaults.standard.set(model.wx, forKey: keyX)
        UserDefaults.standard.set(model.wy, forKey: keyY)
        UserDefaults.standard.set(points, forKey: keyN)
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: keyX)
        UserDefaults.standard.removeObject(forKey: keyY)
        UserDefaults.standard.removeObject(forKey: keyN)
    }
}

/// Low-resolution camera frames in, a coarse screen point out. Frames are
/// processed and dropped; nothing is encoded or written.
final class GazeTracker: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {

    var onGaze: ((CGPoint?, Bool) -> Void)?
    var onStatus: ((String) -> Void)?

    private let session = AVCaptureSession()
    private let processing = DispatchQueue(label: "com.june.gaze")
    private var lastProcessed = Date.distantPast
    private var model: GazeModel?
    private var collecting = false
    private var samples: [(features: [Double], x: Double, y: Double)] = []
    private var guide = CGPoint.zero
    private(set) var running = false

    override init() {
        model = GazeModelStore.load()
        super.init()
    }

    // MARK: - Camera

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
        session.sessionPreset = .medium
        if session.canAddInput(input) { session.addInput(input) }

        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)
        ]
        output.setSampleBufferDelegate(self, queue: processing)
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

    // MARK: - Calibration collection

    func setGuide(_ point: CGPoint) {
        processing.async { self.guide = point }
    }

    func beginCollecting() {
        processing.async {
            self.samples.removeAll(keepingCapacity: true)
            self.collecting = true
        }
    }

    /// Fits the mapping and returns how many frames were used.
    func finishCollecting() -> Int {
        processing.sync {
            collecting = false
            guard samples.count >= 40 else { return samples.count }
            fit()
            return samples.count
        }
    }

    // MARK: - Capture

    func captureOutput(_ output: AVCaptureOutput,
                       didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        let now = Date()
        guard now.timeIntervalSince(lastProcessed) >= 1.0 / 15.0 else { return }
        lastProcessed = now
        guard let pixel = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        let request = VNDetectFaceLandmarksRequest()
        let handler = VNImageRequestHandler(cvPixelBuffer: pixel, orientation: .up, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return
        }

        guard let face = request.results?.first,
              let features = Self.features(from: face) else {
            DispatchQueue.main.async { self.onGaze?(nil, false) }
            return
        }

        if collecting {
            samples.append((features, Double(guide.x), Double(guide.y)))
            if samples.count > 4000 { collecting = false }
        }

        let point = model?.point(features) ?? Self.roughPoint(features)
        DispatchQueue.main.async { self.onGaze?(point, true) }
    }

    // MARK: - Features

    private static func features(from face: VNFaceObservation) -> [Double]? {
        guard let landmarks = face.landmarks,
              let leftEye = landmarks.leftEye,
              let rightEye = landmarks.rightEye else { return nil }

        let box = face.boundingBox
        guard box.width > 0.04, box.height > 0.04 else { return nil }

        guard let leftPupil = regionCenter(landmarks.leftPupil),
              let rightPupil = regionCenter(landmarks.rightPupil),
              let leftCenter = regionCenter(leftEye),
              let rightCenter = regionCenter(rightEye) else { return nil }

        func absolute(_ p: CGPoint) -> CGPoint {
            CGPoint(x: box.minX + p.x * box.width,
                    y: box.minY + p.y * box.height)
        }

        let lp = absolute(leftPupil)
        let rp = absolute(rightPupil)
        let le = absolute(leftCenter)
        let re = absolute(rightCenter)
        let mid = CGPoint(x: (le.x + re.x) / 2, y: (le.y + re.y) / 2)

        let eyeWidth = max(0.0001, abs(re.x - le.x))
        let eyeHeight = max(0.0001, abs(re.y - le.y))
        let yaw = face.yaw?.doubleValue ?? 0
        let pitch = face.pitch?.doubleValue ?? 0
        let roll = face.roll?.doubleValue ?? 0

        return [
            1,
            Double(lp.x), Double(lp.y),
            Double(rp.x), Double(rp.y),
            Double(mid.x), Double(mid.y),
            Double(eyeWidth), Double(eyeHeight),
            yaw, pitch, roll
        ]
    }

    private static func regionCenter(_ region: VNFaceLandmarkRegion2D?) -> CGPoint? {
        guard let region, region.pointCount > 0 else { return nil }
        let points = region.normalizedPoints
        var x = 0.0
        var y = 0.0
        for i in 0..<region.pointCount {
            x += Double(points[i].x)
            y += Double(points[i].y)
        }
        return CGPoint(x: x / Double(region.pointCount), y: y / Double(region.pointCount))
    }

    /// Coarse feedback before a model exists, so the white canvas has a dot.
    private static func roughPoint(_ f: [Double]) -> CGPoint {
        let midX = f[5]
        let midY = f[6]
        let x = 0.5 + (0.5 - midX) * 2.2
        let y = 0.5 + (midY - 0.5) * 2.2
        return CGPoint(x: min(1, max(0, x)), y: min(1, max(0, y)))
    }

    // MARK: - Fit

    private func fit() {
        let d = GazeModel.dimension
        var ata = [[Double]](repeating: [Double](repeating: 0, count: d), count: d)
        var xtx = [Double](repeating: 0, count: d)
        var yty = [Double](repeating: 0, count: d)

        for sample in samples {
            let f = sample.features
            for i in 0..<d {
                let fi = f[i]
                for j in 0..<d { ata[i][j] += fi * f[j] }
                xtx[i] += fi * sample.x
                yty[i] += fi * sample.y
            }
        }

        // Ridge keeps a nearly singular design matrix from exploding.
        for i in 0..<d { ata[i][i] += 0.8 }

        guard let wx = Self.solve(ata, xtx), let wy = Self.solve(ata, yty) else { return }
        let model = GazeModel(wx: wx, wy: wy)
        self.model = model
        GazeModelStore.save(model, points: samples.count)
    }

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
