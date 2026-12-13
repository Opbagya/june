import AVFoundation

/// A short struck-bell tone for calibration feedback, synthesized at launch so
/// JUNE ships no audio file. Inharmonic partials with individually decaying
/// tails are what make it read as a bell rather than a beep.
///
/// Call it from the main thread only; it is used by the calibration ticker.
final class Chime {

    static let shared = Chime()

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
    private var buffer: AVAudioPCMBuffer?
    private var started = false

    private init() {}

    /// One struck note, about a second long. Does nothing (silently) if audio
    /// can't start, so a missing output device can never break a calibration.
    func strike() {
        guard ensureRunning(), let buffer else { return }
        player.scheduleBuffer(buffer, at: nil, options: [], completionHandler: nil)
        if !player.isPlaying { player.play() }
    }

    private func ensureRunning() -> Bool {
        if started { return true }
        if buffer == nil { buffer = makeBell() }
        guard buffer != nil else { return false }
        do {
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: format)
            engine.mainMixerNode.outputVolume = 0.42
            try engine.start()
            started = true
            return true
        } catch {
            return false
        }
    }

    private func makeBell() -> AVAudioPCMBuffer? {
        let rate = format.sampleRate
        let seconds = 0.8
        let frameCount = AVAudioFrameCount(rate * seconds)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount),
              let samples = buffer.floatChannelData?[0] else { return nil }
        buffer.frameLength = frameCount

        let base = 880.0  // A5: bright enough to carry across a room, still small
        let partials: [(ratio: Double, amp: Double, decay: Double)] = [
            (1.00, 0.46, 0.26),
            (2.00, 0.24, 0.18),
            (2.76, 0.13, 0.13),
            (4.07, 0.07, 0.09),
            (5.43, 0.04, 0.06)
        ]

        for i in 0..<Int(frameCount) {
            let t = Double(i) / rate
            var sample = 0.0
            for p in partials {
                sample += p.amp * exp(-t / p.decay) * sin(2 * .pi * base * p.ratio * t)
            }
            // 2 ms attack removes the click of an instant onset.
            let attack = min(1.0, t / 0.002)
            // 8 ms fade at the tail so the buffer ends in silence.
            let tail = min(1.0, (seconds - t) / 0.008)
            samples[i] = Float(sample * attack * max(0, tail) * 0.9)
        }
        return buffer
    }
}
