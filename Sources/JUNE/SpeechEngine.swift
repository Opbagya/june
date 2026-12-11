import Foundation
import Speech
import AVFoundation

/// Streaming, on-device speech with our own endpointer.
///
/// Audio is appended to the recognition request and forgotten. There is no
/// file, no encoding, no retained buffer, no cache. The microphone stays open;
/// each utterance is a fresh recognition task, cut at 700 ms of silence so a
/// command acts while the next thought is still forming.
final class SpeechEngine {

    var onPartial: ((String, Date) -> Void)?
    var onFinal: ((String, Date?, Date) -> Void)?
    var onError: ((String) -> Void)?

    private var recognizer: SFSpeechRecognizer?
    private let audio = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var running = false
    private var tapInstalled = false
    private var segmentActive = false
    private var lastPartial = ""
    private var lastPartialAt = Date()
    private var firstPartialAt: Date?
    private var ticker: DispatchSourceTimer?
    private var reportedError = false

    private let endpoint: TimeInterval = {
        if let raw = ProcessInfo.processInfo.environment["JUNE_ENDPOINT"], let v = Double(raw) { return v }
        return 0.70
    }()

    init() {
        let wanted = ProcessInfo.processInfo.environment["JUNE_LOCALE"] ?? "en-GB"
        if let r = SFSpeechRecognizer(locale: Locale(identifier: wanted)) {
            recognizer = r
        } else {
            recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
        }
    }

    // MARK: - Lifecycle

    func requestAuthorization(_ done: @escaping (Bool) -> Void) {
        SFSpeechRecognizer.requestAuthorization { status in
            DispatchQueue.main.async { done(status == .authorized) }
        }
    }

    func start() {
        guard !running else { return }
        running = true
        reportedError = false
        guard recognizer != nil else {
            onError?("No speech recogniser for this language")
            return
        }
        installTapIfNeeded()
        startTask()
        startTicker()
    }

    func stop() {
        running = false
        segmentActive = false
        ticker?.cancel()
        ticker = nil
        request?.endAudio()
        task?.cancel()
        task = nil
        request = nil
        if audio.isRunning { audio.stop() }
        if tapInstalled {
            audio.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        lastPartial = ""
        firstPartialAt = nil
    }

    // MARK: - Microphone

    private func installTapIfNeeded() {
        guard !tapInstalled else {
            if !audio.isRunning { try? audio.start() }
            return
        }
        let input = audio.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            onError?("No microphone available")
            return
        }
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            // Straight into the recogniser, then gone.
            self?.request?.append(buffer)
        }
        tapInstalled = true
        audio.prepare()
        do {
            try audio.start()
        } catch {
            onError?("Microphone failed: \(error.localizedDescription)")
        }
    }

    // MARK: - Recognition task

    private func startTask() {
        guard running, task == nil, let recognizer else { return }
        guard recognizer.isAvailable else {
            scheduleStart(after: 0.5)
            return
        }

        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.taskHint = .dictation
        if #available(macOS 13.0, *) { req.addsPunctuation = true }
        if recognizer.supportsOnDeviceRecognition {
            req.requiresOnDeviceRecognition = true
        }
        request = req
        segmentActive = true
        lastPartial = ""
        firstPartialAt = nil
        lastPartialAt = Date()

        task = recognizer.recognitionTask(with: req) { [weak self] result, error in
            // The recogniser calls back on its own queue; all state lives on main.
            DispatchQueue.main.async { self?.handle(result: result, error: error) }
        }
    }

    private func handle(result: SFSpeechRecognitionResult?, error: Error?) {
        if let result {
            let text = result.bestTranscription.formattedString
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if result.isFinal {
                finish(text, at: Date())
                return
            }
            if text != lastPartial {
                let now = Date()
                lastPartial = text
                lastPartialAt = now
                if firstPartialAt == nil { firstPartialAt = now }
                if !text.isEmpty { onPartial?(text, now) }
            }
        }

        if let error {
            if segmentActive {
                let message = (error as NSError).localizedDescription
                if !reportedError, lastPartial.isEmpty {
                    reportedError = true
                    onError?("Speech: \(message)")
                }
                if !lastPartial.isEmpty {
                    finish(lastPartial, at: Date())
                } else {
                    // Silence, or a task that expired. Rotate quietly.
                    segmentActive = false
                    request?.endAudio()
                    task?.cancel()
                    task = nil
                    request = nil
                    scheduleStart(after: 0.3)
                }
            }
        }
    }

    /// End the current utterance: dispatch it, tear the task down, start clean.
    private func finish(_ text: String, at now: Date) {
        guard segmentActive else { return }
        segmentActive = false

        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let first = firstPartialAt
        if !trimmed.isEmpty {
            onFinal?(trimmed, first, now)
        }

        request?.endAudio()
        task?.cancel()
        task = nil
        request = nil
        lastPartial = ""
        firstPartialAt = nil
        scheduleStart(after: 0.05)
    }

    private func scheduleStart(after delay: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.running, self.task == nil else { return }
            self.startTask()
        }
    }

    // MARK: - Endpointer

    private func startTicker() {
        ticker?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 0.1, repeating: 0.1)
        timer.setEventHandler { [weak self] in self?.checkEndpoint() }
        timer.resume()
        ticker = timer
    }

    private func checkEndpoint() {
        guard running, segmentActive, !lastPartial.isEmpty else { return }
        if Date().timeIntervalSince(lastPartialAt) >= endpoint {
            finish(lastPartial, at: Date())
            if !audio.isRunning { try? audio.start() }
        }
    }
}
