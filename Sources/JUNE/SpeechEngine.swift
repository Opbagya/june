import Foundation
import Speech
import AVFoundation
import CoreMedia

/// Streaming, on-device speech with fast endpointing.
///
/// On macOS 26+ this uses Apple's Neural Engine `SpeechAnalyzer` +
/// `SpeechTranscriber` over a single continuous microphone stream (no task
/// teardown/cold-start gap between commands, zero extra model weight in the
/// bundle). On macOS 14–15 (or when `JUNE_LEGACY_STT=1`), it falls back to
/// `SFSpeechRecognizer`.
///
/// Audio stays in memory only and is never written to disk or sent off-device.
final class SpeechEngine {

    var onPartial: ((String, Date) -> Void)?
    var onFinal: ((String, Date?, Date) -> Void)?
    var onError: ((String) -> Void)?

    /// Installed app names + system place words ("Dustbin", "Trash", etc.),
    /// seeded into the recogniser so proper nouns are not mangled.
    var contextualStrings: [String] = []

    private let audio = AVAudioEngine()
    private var running = false
    private var tapInstalled = false
    private var ticker: DispatchSourceTimer?
    private var reportedError = false

    // Shared utterance state (main thread)
    private var lastPartial = ""
    private var lastPartialAt = Date()
    private var firstPartialAt: Date?

    // Legacy SFSpeechRecognizer state
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var segmentActive = false
    private var usingModern = false

    // Modern SpeechAnalyzer state (macOS 26+)
    private var modernStop: (() -> Void)?
    private var modernFinalize: (() -> Void)?
    private var skipFinalUpTo: Double = 0
    private var lastAudioSeconds: Double = 0

    private let endpoint: TimeInterval = {
        if let raw = ProcessInfo.processInfo.environment["JUNE_ENDPOINT"], let v = Double(raw) {
            return v
        }
        return 0.38
    }()

    private let preferredLocale: Locale = {
        if let raw = ProcessInfo.processInfo.environment["JUNE_LOCALE"] {
            return Locale(identifier: raw)
        }
        let current = Locale.current
        if current.language.languageCode?.identifier == "en" {
            return current
        }
        return Locale(identifier: "en-US")
    }()

    init() {
        recognizer = SFSpeechRecognizer(locale: preferredLocale)
            ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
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
        lastPartial = ""
        firstPartialAt = nil
        skipFinalUpTo = 0
        lastAudioSeconds = 0

        let forceLegacy = ProcessInfo.processInfo.environment["JUNE_LEGACY_STT"] == "1"
        if #available(macOS 26.0, *), !forceLegacy {
            usingModern = true
            startModern()
        } else {
            usingModern = false
            startLegacy()
        }
        startTicker()
    }

    func stop() {
        running = false
        segmentActive = false
        ticker?.cancel()
        ticker = nil

        modernStop?()
        modernStop = nil
        modernFinalize = nil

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

    // MARK: - Modern SpeechAnalyzer (macOS 26+)

    @available(macOS 26.0, *)
    private func startModern() {
        let localeChoice = preferredLocale
        let hints = contextualStrings

        let runner = Task { [weak self] in
            guard let self else { return }
            do {
                let locale = await SpeechTranscriber.supportedLocale(equivalentTo: localeChoice)
                    ?? Locale(identifier: "en-US")

                let transcriber = SpeechTranscriber(
                    locale: locale,
                    transcriptionOptions: [],
                    reportingOptions: [.volatileResults, .fastResults],
                    attributeOptions: []
                )

                if let install = try? await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                    try? await install.downloadAndInstall()
                }

                guard let targetFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
                    throw NSError(domain: "JUNE.Speech", code: 1, userInfo: [NSLocalizedDescriptionKey: "No compatible audio format"])
                }

                let context = AnalysisContext()
                if !hints.isEmpty {
                    context.contextualStrings[.general] = hints
                }

                let analyzer = SpeechAnalyzer(
                    modules: [transcriber],
                    options: .init(priority: .userInitiated, modelRetention: .whileInUse)
                )
                try await analyzer.setContext(context)
                try await analyzer.prepareToAnalyze(in: targetFormat)

                let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()

                let resultsTask = Task { [weak self] in
                    do {
                        for try await result in transcriber.results {
                            let text = String(result.text.characters)
                                .trimmingCharacters(in: .whitespacesAndNewlines)
                            let endSec = result.range.end.seconds
                            let isFinal = result.isFinal
                            await MainActor.run { [weak self] in
                                self?.handleModern(text: text, isFinal: isFinal, endSeconds: endSec)
                            }
                        }
                    } catch is CancellationError {
                    } catch {
                        await MainActor.run { [weak self] in
                            guard let self, self.running else { return }
                            if !self.reportedError {
                                self.reportedError = true
                                self.onError?("Speech: \(error.localizedDescription)")
                            }
                        }
                    }
                }

                await MainActor.run {
                    guard self.running else {
                        continuation.finish()
                        resultsTask.cancel()
                        return
                    }
                    self.installModernTap(targetFormat: targetFormat, continuation: continuation)
                    self.modernFinalize = { [weak self] in
                        guard let self else { return }
                        let cut = CMTime(seconds: self.lastAudioSeconds,
                                         preferredTimescale: Int32(targetFormat.sampleRate))
                        Task { try? await analyzer.finalize(through: cut) }
                    }
                    self.modernStop = {
                        continuation.finish()
                        resultsTask.cancel()
                        Task { await analyzer.cancelAndFinishNow() }
                    }
                }

                try await analyzer.start(inputSequence: stream)
            } catch is CancellationError {
            } catch {
                await MainActor.run { [weak self] in
                    guard let self, self.running else { return }
                    // Fall back seamlessly to SFSpeechRecognizer if SpeechAnalyzer fails.
                    self.usingModern = false
                    self.modernStop = nil
                    self.modernFinalize = nil
                    if self.tapInstalled {
                        self.audio.inputNode.removeTap(onBus: 0)
                        self.tapInstalled = false
                    }
                    self.startLegacy()
                }
            }
        }
        modernStop = { runner.cancel() }
    }

    @available(macOS 26.0, *)
    private func installModernTap(targetFormat: AVAudioFormat,
                                  continuation: AsyncStream<AnalyzerInput>.Continuation) {
        if tapInstalled {
            audio.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        let input = audio.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            onError?("No microphone available")
            return
        }

        let converter = AVAudioConverter(from: inputFormat, to: targetFormat)
        var framesWritten: Int64 = 0
        let sampleRate = targetFormat.sampleRate

        input.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { [weak self] buffer, _ in
            let outBuffer: AVAudioPCMBuffer
            if inputFormat == targetFormat {
                outBuffer = buffer
            } else if let converter {
                let ratio = targetFormat.sampleRate / inputFormat.sampleRate
                let capacity = max(1, AVAudioFrameCount(ceil(Double(buffer.frameLength) * ratio)) + 16)
                guard let converted = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else { return }
                var consumed = false
                var err: NSError?
                converter.convert(to: converted, error: &err) { _, outStatus in
                    if consumed {
                        outStatus.pointee = .noDataNow
                        return nil
                    }
                    consumed = true
                    outStatus.pointee = .haveData
                    return buffer
                }
                guard err == nil, converted.frameLength > 0 else { return }
                outBuffer = converted
            } else {
                return
            }

            let start = CMTime(value: framesWritten, timescale: Int32(sampleRate))
            framesWritten += Int64(outBuffer.frameLength)
            let endSec = Double(framesWritten) / sampleRate
            DispatchQueue.main.async { [weak self] in
                self?.lastAudioSeconds = endSec
            }
            continuation.yield(AnalyzerInput(buffer: outBuffer, bufferStartTime: start))
        }

        tapInstalled = true
        audio.prepare()
        do {
            try audio.start()
        } catch {
            onError?("Microphone failed: \(error.localizedDescription)")
        }
    }

    private func handleModern(text: String, isFinal: Bool, endSeconds: Double) {
        guard running else { return }
        if endSeconds <= skipFinalUpTo + 0.05 { return }
        let now = Date()

        if isFinal {
            skipFinalUpTo = max(skipFinalUpTo, endSeconds)
            let first = firstPartialAt
            lastPartial = ""
            firstPartialAt = nil
            if !text.isEmpty {
                onFinal?(text, first, now)
            }
            return
        }

        if text.isEmpty { return }
        if text != lastPartial {
            lastPartial = text
            lastPartialAt = now
            if firstPartialAt == nil { firstPartialAt = now }
            onPartial?(text, now)
        }
    }

    // MARK: - Legacy SFSpeechRecognizer fallback (macOS 14–15)

    private func startLegacy() {
        guard recognizer != nil else {
            onError?("No speech recogniser for this language")
            return
        }
        installLegacyTapIfNeeded()
        startTask()
    }

    private func installLegacyTapIfNeeded() {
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

    private func startTask() {
        guard running, !usingModern, task == nil, let recognizer else { return }
        guard recognizer.isAvailable else {
            scheduleStart(after: 0.5)
            return
        }

        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.taskHint = .dictation
        if !contextualStrings.isEmpty {
            req.contextualStrings = contextualStrings
        }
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
            DispatchQueue.main.async { self?.handleLegacy(result: result, error: error) }
        }
    }

    private func handleLegacy(result: SFSpeechRecognitionResult?, error: Error?) {
        if let result {
            let text = result.bestTranscription.formattedString
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if result.isFinal {
                finishLegacy(text, at: Date())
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
                    finishLegacy(lastPartial, at: Date())
                } else {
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

    private func finishLegacy(_ text: String, at now: Date) {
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
            guard let self, self.running, !self.usingModern, self.task == nil else { return }
            self.startTask()
        }
    }

    // MARK: - Endpointer

    private func startTicker() {
        ticker?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 0.08, repeating: 0.08)
        timer.setEventHandler { [weak self] in self?.checkEndpoint() }
        timer.resume()
        ticker = timer
    }

    private func checkEndpoint() {
        guard running, !lastPartial.isEmpty else { return }
        if Date().timeIntervalSince(lastPartialAt) >= endpoint {
            let now = Date()
            if usingModern {
                let text = lastPartial
                let first = firstPartialAt
                skipFinalUpTo = max(skipFinalUpTo, lastAudioSeconds)
                lastPartial = ""
                firstPartialAt = nil
                onFinal?(text, first, now)
                modernFinalize?()
            } else if segmentActive {
                finishLegacy(lastPartial, at: now)
                if !audio.isRunning { try? audio.start() }
            }
        }
    }
}
