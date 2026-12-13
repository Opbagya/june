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
    private var modernUpdateContext: (([String]) -> Void)?
    private var finalizedEnd: Double = 0
    private var currentStart: Double = 0
    private var currentEnd: Double = 0
    private var dispatched: (start: Double, end: Double, text: String)?

    private let endpoint: TimeInterval = {
        if let raw = ProcessInfo.processInfo.environment["JUNE_ENDPOINT"], let v = Double(raw) {
            return v
        }
        return 0.78
    }()

    static let localeUserDefaultsKey = "june.speech.locale"

    static func supportedLocales() -> [Locale] {
        SFSpeechRecognizer.supportedLocales()
            .sorted { a, b in
                let nameA = Locale.current.localizedString(forIdentifier: a.identifier) ?? a.identifier
                let nameB = Locale.current.localizedString(forIdentifier: b.identifier) ?? b.identifier
                return nameA.localizedCaseInsensitiveCompare(nameB) == .orderedAscending
            }
    }

    static let defaultLocaleIdentifier = "en-IN"

    private(set) var currentLocale: Locale = {
        if let raw = ProcessInfo.processInfo.environment["JUNE_LOCALE"] {
            return Locale(identifier: raw)
        }
        if let saved = UserDefaults.standard.string(forKey: SpeechEngine.localeUserDefaultsKey) {
            return Locale(identifier: saved)
        }
        let indian = Locale(identifier: SpeechEngine.defaultLocaleIdentifier)
        if SFSpeechRecognizer.supportedLocales().contains(indian) || SFSpeechRecognizer(locale: indian) != nil {
            return indian
        }
        let current = Locale.current
        if current.language.languageCode?.identifier == "en" {
            return current
        }
        return Locale(identifier: "en-US")
    }()

    init() {
        recognizer = SFSpeechRecognizer(locale: currentLocale)
            ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    }

    func setLocale(_ locale: Locale) {
        guard locale.identifier != currentLocale.identifier else { return }
        currentLocale = locale
        UserDefaults.standard.set(locale.identifier, forKey: Self.localeUserDefaultsKey)
        recognizer = SFSpeechRecognizer(locale: locale)
            ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
        if running {
            stop()
            start()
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
        lastPartial = ""
        firstPartialAt = nil
        finalizedEnd = 0
        currentStart = 0
        currentEnd = 0
        dispatched = nil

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
        modernUpdateContext = nil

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

    func refreshContext(_ strings: [String]) {
        contextualStrings = strings
        modernUpdateContext?(strings)
    }

    // MARK: - Modern SpeechAnalyzer (macOS 26+)

    @available(macOS 26.0, *)
    private func startModern() {
        let localeChoice = currentLocale
        let hints = contextualStrings

        let runner = Task { [weak self] in
            guard let self else { return }
            do {
                // Use DictationTranscriber (.progressiveShortDictation) — the same
                // short-form model that powers macOS Dictation, with much higher
                // accuracy on app names & Indian/UK/US English than SpeechTranscriber.
                let locale = await DictationTranscriber.supportedLocale(equivalentTo: localeChoice)
                    ?? Locale(identifier: "en-US")

                let transcriber = DictationTranscriber(
                    locale: locale,
                    preset: .progressiveShortDictation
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
                            let text = Self.sanitized(String(result.text.characters))
                            let startSec = result.range.start.seconds
                            let endSec = result.range.end.seconds
                            let isFinal = result.isFinal
                            await MainActor.run { [weak self] in
                                self?.handleModern(text: text,
                                                   isFinal: isFinal,
                                                   startSeconds: startSec,
                                                   endSeconds: endSec)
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
                    self.modernUpdateContext = { latest in
                        let ctx = AnalysisContext()
                        ctx.contextualStrings[.general] = latest
                        Task { try? await analyzer.setContext(ctx) }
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
                    self.modernUpdateContext = nil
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

        input.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { buffer, _ in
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

    private func handleModern(text: String,
                              isFinal: Bool,
                              startSeconds: Double,
                              endSeconds: Double) {
        guard running else { return }
        let now = Date()

        if isFinal {
            finalizedEnd = max(finalizedEnd, endSeconds)
            let remainder = activeTail(of: text, startSeconds: startSeconds, endSeconds: endSeconds)
            dispatched = nil
            let first = firstPartialAt
            lastPartial = ""
            firstPartialAt = nil
            if !remainder.isEmpty {
                onFinal?(remainder, first, now)
            }
            return
        }

        if endSeconds <= finalizedEnd - 0.05 { return }
        if let d = dispatched, abs(startSeconds - d.start) >= 0.65 {
            dispatched = nil
        }

        let remainder = activeTail(of: text, startSeconds: startSeconds, endSeconds: endSeconds)
        if remainder.isEmpty { return }
        currentStart = startSeconds
        currentEnd = endSeconds

        if remainder != lastPartial {
            lastPartial = remainder
            lastPartialAt = now
            if firstPartialAt == nil { firstPartialAt = now }
            onPartial?(remainder, now)
        }
    }

    private func activeTail(of raw: String, startSeconds: Double, endSeconds: Double) -> String {
        guard let d = dispatched else { return raw }
        // Only strip words we already acted on when this result belongs to the
        // same audio range. A genuinely new command that happens to start with
        // the same words ("volume up" said twice) must still run.
        let overlaps = startSeconds < d.end + 0.20 && endSeconds > d.start + 0.20
        guard overlaps else { return raw }
        let dWords = Self.comparableWords(d.text)
        guard !dWords.isEmpty else { return raw }

        // Walk raw words in order and drop the prefix already acted on.
        let tokens = raw.split(separator: " ", omittingEmptySubsequences: true)
        var matched = 0
        for (idx, tok) in tokens.enumerated() {
            let clean = tok.lowercased().filter { $0.isLetter || $0.isNumber }
            if clean.isEmpty { continue }
            if matched < dWords.count && clean == dWords[matched] {
                matched += 1
                if matched == dWords.count {
                    let rest = Array(tokens[(idx + 1)...])
                    if rest.count == 1,
                       let lastWord = dWords.last,
                       lastWord.count >= 5 {
                        let tail = rest[0].lowercased().filter { $0.isLetter || $0.isNumber }
                        if tail.count >= 2, lastWord.hasPrefix(tail) {
                            return ""
                        }
                    }
                    return rest.joined(separator: " ")
                }
            } else {
                break
            }
        }
        if matched == dWords.count { return "" }
        // Same utterance with a trailing partial-word revision or stutter -> suppress repeat.
        let rawWords = Self.comparableWords(raw)
        if rawWords == dWords { return "" }
        if rawWords.count == dWords.count,
           dWords.count >= 2,
           rawWords.dropLast() == dWords.dropLast(),
           let prevLast = dWords.last, let curLast = rawWords.last,
           (prevLast.hasPrefix(curLast) || curLast.hasPrefix(prevLast)) {
            return ""
        }
        return raw
    }

    private static func comparableWords(_ s: String) -> [String] {
        s.lowercased()
            .split(separator: " ")
            .map { String($0.filter { $0.isLetter || $0.isNumber }) }
            .filter { !$0.isEmpty }
    }

    /// Dictation segments can begin with a continuation mark left over from the
    /// previous pause (", open YouTube", ". close finder"). The speaker never
    /// said it, so strip it before the text reaches the HUD, grammar or a text
    /// field. Punctuation inside the sentence is left untouched.
    static func sanitized(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let leading: Set<Character> = [
            ",", ".", ";", ":", "!", "?", "\u{2026}",
            "\u{00B7}", "\u{2022}", "-", "\u{2013}", "\u{2014}"
        ]
        while let first = s.first, leading.contains(first) {
            s.removeFirst()
            s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return stripTrailingWordEcho(s)
    }

    /// Speech models occasionally leave a clipped prefix of the just-finished
    /// word at the tail ("open Brave Browser brow"). Drop that echo token when
    /// it immediately follows a longer word with the same prefix.
    static func stripTrailingWordEcho(_ s: String) -> String {
        let tokens = s.split(separator: " ", omittingEmptySubsequences: true)
        guard tokens.count >= 2 else { return s }
        let prev = tokens[tokens.count - 2].lowercased().filter { $0.isLetter || $0.isNumber }
        let last = tokens[tokens.count - 1].lowercased().filter { $0.isLetter || $0.isNumber }
        if prev.count >= 5, last.count >= 2, last.count < prev.count, prev.hasPrefix(last) {
            return tokens.dropLast().joined(separator: " ")
        }
        return s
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
            let text = Self.sanitized(result.bestTranscription.formattedString)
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

        let trimmed = Self.sanitized(text)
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
        let wait = Grammar.isLikelyIncomplete(lastPartial) ? max(endpoint, 1.35) : endpoint
        if Date().timeIntervalSince(lastPartialAt) >= wait {
            let now = Date()
            if usingModern {
                let text = lastPartial
                let first = firstPartialAt
                if let d = dispatched, abs(currentStart - d.start) < 0.25 {
                    dispatched = (start: currentStart, end: currentEnd, text: d.text + " " + text)
                } else {
                    dispatched = (start: currentStart, end: currentEnd, text: text)
                }
                lastPartial = ""
                firstPartialAt = nil
                onFinal?(text, first, now)
            } else if segmentActive {
                finishLegacy(lastPartial, at: now)
                if !audio.isRunning { try? audio.start() }
            }
        }
    }
}
