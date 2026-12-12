import AppKit
import AVFoundation
import Speech

final class AppDelegate: NSObject, NSApplicationDelegate {

    private let session = Session()
    private let state = AppState()
    private var statusItem: NSStatusItem!
    private var onboarding: OnboardingWindowController?
    private var calibration: CalibrationController?
    private var earlyWork: DispatchWorkItem?
    private var earlyActed: (normalized: String, at: Date)?

    // MARK: - Launch

    func applicationDidFinishLaunching(_ notification: Notification) {
        session.listening = false
        buildStatusItem()
        wireSpeech()
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self, self.state.running, self.session.listening else { return }
            self.session.speech.refreshContext(self.session.actions.installedNames())
        }
        showSetup()
    }

    func applicationWillTerminate(_ notification: Notification) {
        session.speech.stop()
        stopGaze()
        state.stopPolling()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        state.refresh()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication,
                                       hasVisibleWindows flag: Bool) -> Bool {
        if !flag { showSetup() }
        return true
    }

    // MARK: - Setup window

    private func showSetup() {
        if onboarding == nil {
            onboarding = OnboardingWindowController(
                state: state,
                onStart: { [weak self] in self?.startJUNE() },
                onStop: { [weak self] in self?.stopJUNE() },
                onCalibrate: { [weak self] in self?.runCalibration() }
            )
        }
        // A menu-bar-only app is invisible in Cmd-Tab, so every system
        // permission prompt used to strand the setup window behind Settings
        // with no way back except the menu bar. While setup is open, be a
        // normal app; go back to accessory when JUNE starts.
        NSApp.setActivationPolicy(.regular)
        state.refresh()
        onboarding?.show()
        updateStatusItem()
    }

    private func startJUNE() {
        guard state.canStart else {
            let missing = state.missing.joined(separator: ", ")
            session.say("Grant \(missing) above to start", style: .warn, hold: 2.8)
            showSetup()
            if state.microphone != .granted { state.requestMicrophone() }
            else if state.speech != .granted { state.requestSpeech() }
            else if !state.calibrated { runCalibration() }
            return
        }

        state.running = true
        session.listening = true
        session.dictating = false
        session.speech.contextualStrings = session.actions.installedNames()
        session.speech.start()
        startGazeIfReady()
        onboarding?.window?.orderOut(nil)
        NSApp.setActivationPolicy(.accessory)
        if state.accessibility == .granted {
            session.say("JUNE is running \u{2014} try \u{201C}open Brave Browser\u{201D}",
                        style: .success, hold: 3)
        } else {
            session.say("JUNE is running \u{2014} enable Accessibility for clicking",
                        style: .info, hold: 3.2)
        }
        updateStatusItem()
    }

    private func stopJUNE() {
        state.running = false
        session.listening = false
        session.dictating = false
        session.speech.stop()
        stopGaze()
        session.hud.hide()
        session.say("JUNE stopped \u{00B7} sensors off", style: .info, hold: 1.8)
        updateStatusItem()
    }

    private func startGazeIfReady() {
        let needGaze = GazeModelStore.exists && session.showGazeDot
        let needShake = session.lidTapTouch
        guard state.running, state.camera == .granted, (needGaze || needShake) else {
            stopGaze()
            return
        }
        session.gaze.reloadModel()
        session.gaze.detectShake = needShake

        session.gaze.onGaze = { [weak self] point, found, _ in
            guard let self, self.state.running else { return }
            let active = (found && GazeModelStore.exists) ? point : nil
            self.session.recordGaze(active)
            if self.session.showGazeDot && GazeModelStore.exists {
                self.session.gazeDot.move(to: active)
            } else {
                self.session.gazeDot.hide()
            }
        }

        session.gaze.onCameraShake = { [weak self] date, strength, rigidBurst in
            guard let self, self.state.running, self.session.lidTapTouch else { return }
            if self.session.tapFusion.recordCamera(at: date, strength: strength, rigidBurst: rigidBurst) {
                self.handleLidTap(at: date)
            }
        }

        session.gaze.onPostureAdjusted = { [weak self] message in
            guard let self, self.state.running else { return }
            self.session.say(message, style: .info, hold: 1.6)
        }

        session.gaze.start()
    }

    private func stopGaze() {
        session.gaze.stop()
        session.gaze.detectShake = false
        session.gaze.onGaze = nil
        session.gaze.onCameraShake = nil
        session.gaze.onPostureAdjusted = nil
        session.tapFusion.reset()
        session.recordGaze(nil)
        session.gazeDot.hide()
    }

    private func handleLidTap(at tapDate: Date = Date()) {
        if let gaze = session.stablePreTapGaze(before: tapDate) {
            if let hit = AX.touchAt(normalizedGaze: gaze) {
                if let anchor = hit.anchor {
                    session.gaze.reinforceTarget(anchor)
                }
                session.say(hit.message, style: .success, hold: 1.8)
            } else {
                session.say("Screen tap detected", style: .info, hold: 1.2)
            }
        } else {
            session.say("Tap detected", style: .info, hold: 1.2)
        }
    }

    // MARK: - Calibration

    private func runCalibration() {
        guard state.camera == .granted else {
            state.requestCamera()
            if state.camera != .granted {
                session.say("Turn on the camera to calibrate", style: .warn, hold: 3)
            }
            return
        }

        stopGaze()
        onboarding?.window?.orderOut(nil)
        let controller = CalibrationController()
        calibration = controller

        controller.present(
            parent: onboarding?.window,
            onFinish: { [weak self] frames, rms in
                guard let self else { return }
                self.state.calibrated = true
                self.state.calibrationPoints = frames
                self.state.calibrationError = rms
                self.calibration = nil
                self.startGazeIfReady()
                let percent = Int((rms * 100).rounded())
                self.session.say("Calibrated \u{00B7} \(percent)% error", style: .success, hold: 2)
                self.updateStatusItem()
            },
            onCancel: { [weak self] in
                self?.calibration = nil
                self?.startGazeIfReady()
                self?.showSetup()
            },
            onError: { [weak self] message in
                guard let self else { return }
                self.calibration = nil
                self.startGazeIfReady()
                self.session.say(message, style: .error, hold: 4)
                self.showSetup()
                let alert = NSAlert()
                alert.messageText = "Calibration"
                alert.informativeText = message
                alert.addButton(withTitle: "OK")
                alert.runModal()
            }
        )
    }

    // MARK: - Speech wiring

    private func wireSpeech() {
        session.speech.onPartial = { [weak self] text, now in
            guard let self, self.session.listening else { return }
            self.session.lastHeard = text
            self.session.hud.live(text)
            self.scheduleEarlyActIfReady(text, at: now)
        }

        session.speech.onFinal = { [weak self] text, first, end in
            guard let self else { return }
            self.earlyWork?.cancel()
            self.earlyWork = nil

            let normalized = Grammar.normalize(text)
            if let acted = self.earlyActed,
               Date().timeIntervalSince(acted.at) < 2.2,
               acted.normalized == normalized {
                self.earlyActed = nil
                return
            }
            self.earlyActed = nil
            self.route(text, firstPartial: first, speechEnd: end)
        }

        session.speech.onError = { [weak self] message in
            self?.session.say(message, style: .error, hold: 4)
        }

        session.speech.onMicThump = { [weak self] date, strength in
            guard let self, self.state.running, self.session.lidTapTouch else { return }
            if self.session.tapFusion.recordMic(at: date, strength: strength) {
                self.handleLidTap()
            }
        }
    }

    private func scheduleEarlyActIfReady(_ text: String, at partialAt: Date) {
        earlyWork?.cancel()
        earlyWork = nil
        guard !session.dictating, let intent = Grammar.parse(text), canActEarly(intent) else { return }

        let normalized = Grammar.normalize(text)
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.session.listening, !self.session.dictating else { return }
            self.earlyActed = (normalized, Date())
            self.route(text, firstPartial: partialAt, speechEnd: Date())
        }
        earlyWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: work)
    }

    private func canActEarly(_ intent: Intent) -> Bool {
        switch intent {
        case .openApp(let name): return session.actions.strongAppMatch(name)
        case .mute, .undo, .newTab, .switchTab: return true
        default: return false
        }
    }

    // MARK: - Routing

    private func route(_ raw: String, firstPartial: Date?, speechEnd: Date) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, session.listening else { return }
        session.lastHeard = text

        let normalized = Grammar.normalize(text)

        if session.dictating {
            if ["stop dictating", "stop typing", "command mode", "commands", "stop listening"]
                .contains(normalized) {
                session.dictating = false
                updateStatusItem()
                session.say("Listening for commands", style: .success, hold: 1.4)
                return
            }
            if let message = session.dictation.consume(text) {
                session.say(message, style: .success, hold: 1.3)
                return
            }
            let message = session.dictation.insert(text)
            session.say(message, style: .info, hold: 1.2)
            return
        }

        guard let intent = Grammar.parse(text) else {
            if Grammar.isVerbFirst(normalized) {
                session.say("No action for \u{201C}\(shorten(text))\u{201D}", style: .warn, hold: 2.2)
            }
            return
        }

        let words = normalized.split(separator: " ").count
        let woke = text.lowercased().contains("june")
        guard woke || words <= 9 else {
            session.say("That sounded like a sentence, not a command", style: .warn, hold: 2.0)
            return
        }

        let arrived = Date()
        let outcome = session.actions.perform(intent)
        let done = Date()
        if outcome.ok, let anchor = outcome.anchor {
            session.gaze.reinforceTarget(anchor)
        }

        var detail: String?
        if session.showLatency {
            let settle = firstPartial.map { speechEnd.timeIntervalSince($0) } ?? 0
            let act = done.timeIntervalSince(arrived)
            let total = done.timeIntervalSince(firstPartial ?? arrived)
            detail = String(format: "%.0f ms to act  \u{00B7}  stt %.0f  \u{00B7}  act %.1f",
                            total * 1000, settle * 1000, act * 1000)
            NSLog("JUNE latency %@ :: %@", detail ?? "", text)
        }

        session.say(outcome.message,
                    style: outcome.ok ? .success : .error,
                    hold: outcome.ok ? 1.7 : 3.0,
                    detail: detail)
        updateStatusItem()
    }

    private func shorten(_ text: String) -> String {
        text.count > 34 ? String(text.prefix(34)) + "\u{2026}" : text
    }

    // MARK: - Status item

    private func buildStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.imagePosition = .imageOnly
        updateStatusItem()
    }

    private static func menuBarSeraphImage() -> NSImage {
        let img = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.setFill()
            NSColor.black.setStroke()

            let cx: CGFloat = 9.0
            let cy: CGFloat = 9.0

            func mirrorWing(_ pts: [(CGFloat, CGFloat)]) {
                let r = NSBezierPath()
                for (i, p) in pts.enumerated() {
                    let pt = NSPoint(x: p.0, y: p.1)
                    if i == 0 { r.move(to: pt) } else { r.line(to: pt) }
                }
                r.close()
                r.fill()

                let l = NSBezierPath()
                for (i, p) in pts.enumerated() {
                    let pt = NSPoint(x: 18.0 - p.0, y: p.1)
                    if i == 0 { l.move(to: pt) } else { l.line(to: pt) }
                }
                l.close()
                l.fill()
            }

            // Three crisp swept wing pairs (bold at 18pt Retina with clean air gaps)
            mirrorWing([(11.6, 12.1), (16.4, 15.8), (15.1, 13.0), (12.4, 11.2)])
            mirrorWing([(12.9, 9.7),  (17.5, 11.4), (16.8, 9.0),  (12.9, 8.2)])
            mirrorWing([(12.0, 7.1),  (15.2, 3.2),  (13.2, 3.4),  (10.8, 5.9)])

            // Crisp orbital ring
            let ringR: CGFloat = 3.8
            let ring = NSBezierPath(ovalIn: NSRect(x: cx - ringR, y: cy - ringR,
                                                   width: ringR * 2, height: ringR * 2))
            ring.lineWidth = 1.2
            ring.stroke()

            // Crisp almond eye
            let eye = NSBezierPath()
            eye.move(to: NSPoint(x: cx - 2.6, y: cy))
            eye.curve(to: NSPoint(x: cx + 2.6, y: cy),
                      controlPoint1: NSPoint(x: cx - 1.1, y: cy + 1.85),
                      controlPoint2: NSPoint(x: cx + 1.1, y: cy + 1.85))
            eye.curve(to: NSPoint(x: cx - 2.6, y: cy),
                      controlPoint1: NSPoint(x: cx + 1.1, y: cy - 1.85),
                      controlPoint2: NSPoint(x: cx - 1.1, y: cy - 1.85))
            eye.close()
            eye.lineWidth = 1.05
            eye.stroke()

            // Center pupil dot
            let pr: CGFloat = 0.95
            NSBezierPath(ovalIn: NSRect(x: cx - pr, y: cy - pr, width: pr * 2, height: pr * 2)).fill()
            return true
        }
        img.isTemplate = true
        return img
    }

    private func updateStatusItem() {
        statusItem.button?.alphaValue = 1.0
        if state.running && !session.listening {
            statusItem.button?.image = NSImage(systemSymbolName: "waveform.slash", accessibilityDescription: "JUNE")
        } else if state.running && session.dictating {
            statusItem.button?.image = NSImage(systemSymbolName: "text.cursor", accessibilityDescription: "JUNE")
        } else {
            statusItem.button?.image = Self.menuBarSeraphImage()
        }
        statusItem.button?.toolTip = "JUNE"
        statusItem.menu = buildMenu()
    }

    private func buildMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false

        let header = NSMenuItem(title: state.running ? "JUNE \u{00B7} \(session.modeLabel)" : "JUNE \u{00B7} setup",
                                action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)

        let heard = NSMenuItem(title: session.lastHeard.isEmpty ? "\u{2014}" : "\u{201C}\(shorten(session.lastHeard))\u{201D}",
                               action: nil, keyEquivalent: "")
        heard.isEnabled = false
        menu.addItem(heard)
        menu.addItem(.separator())

        let setup = NSMenuItem(title: "Setup and Calibration\u{2026}",
                               action: #selector(showSetupFromMenu), keyEquivalent: ",")
        setup.target = self
        menu.addItem(setup)

        if state.running {
            let listen = NSMenuItem(title: session.listening ? "Pause Listening" : "Resume Listening",
                                    action: #selector(toggleListening), keyEquivalent: "l")
            listen.target = self
            menu.addItem(listen)

            let dictate = NSMenuItem(title: "Dictation Mode",
                                     action: #selector(toggleDictation), keyEquivalent: "d")
            dictate.target = self
            dictate.state = session.dictating ? .on : .off
            menu.addItem(dictate)

            if state.camera == .granted {
                if GazeModelStore.exists {
                    let gazeItem = NSMenuItem(title: "Show Gaze Dot",
                                              action: #selector(toggleGazeDot), keyEquivalent: "g")
                    gazeItem.target = self
                    gazeItem.state = session.showGazeDot ? .on : .off
                    menu.addItem(gazeItem)
                }

                let tapItem = NSMenuItem(title: "Lid Tap Touch (\(session.gaze.shakeMethod.rawValue))",
                                         action: #selector(toggleLidTapTouch), keyEquivalent: "t")
                tapItem.target = self
                tapItem.state = session.lidTapTouch ? .on : .off
                menu.addItem(tapItem)
            }

            let undo = NSMenuItem(title: "Undo Last Action",
                                  action: #selector(undoLast), keyEquivalent: "z")
            undo.target = self
            undo.isEnabled = !session.journal.isEmpty
            menu.addItem(undo)

            let stopItem = NSMenuItem(title: "Stop JUNE (Save Battery)",
                                      action: #selector(stopJUNEFromMenu), keyEquivalent: "")
            stopItem.target = self
            menu.addItem(stopItem)
        }

        menu.addItem(.separator())

        let ax = NSMenuItem(title: "Accessibility Settings\u{2026}",
                            action: #selector(openAccessibility), keyEquivalent: "")
        ax.target = self
        menu.addItem(ax)

        let mic = NSMenuItem(title: "Microphone Settings\u{2026}",
                             action: #selector(openMicrophone), keyEquivalent: "")
        mic.target = self
        menu.addItem(mic)

        let speech = NSMenuItem(title: "Speech Settings\u{2026}",
                                action: #selector(openSpeech), keyEquivalent: "")
        speech.target = self
        menu.addItem(speech)

        menu.addItem(.separator())

        let quit = NSMenuItem(title: "Quit JUNE", action: #selector(quitJUNE), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)

        return menu
    }

    // MARK: - Menu actions

    @objc private func showSetupFromMenu() {
        showSetup()
    }

    @objc private func stopJUNEFromMenu() {
        stopJUNE()
    }

    @objc private func toggleListening() {
        session.listening.toggle()
        if session.listening {
            session.speech.start()
            session.say("Listening", style: .success, hold: 1.2)
        } else {
            session.speech.stop()
            session.hud.hide()
        }
        updateStatusItem()
    }

    @objc private func toggleDictation() {
        session.dictating.toggle()
        if !session.dictating { session.dictation.reset() }
        session.say(session.dictating ? "Dictating" : "Listening for commands",
                    style: .success, hold: 1.4)
        updateStatusItem()
    }

    @objc private func toggleGazeDot() {
        session.showGazeDot.toggle()
        startGazeIfReady()
        updateStatusItem()
    }

    @objc private func toggleLidTapTouch() {
        session.lidTapTouch.toggle()
        startGazeIfReady()
        session.say(session.lidTapTouch ? "Lid tap touch on" : "Lid tap touch off",
                    style: .info, hold: 1.4)
        updateStatusItem()
    }

    @objc private func undoLast() {
        if let message = session.journal.undo() {
            session.say(message, style: .success, hold: 1.6)
        } else {
            session.say("Nothing to undo", style: .warn, hold: 1.6)
        }
        updateStatusItem()
    }

    @objc private func openAccessibility() { SystemSettings.open("Privacy_Accessibility") }
    @objc private func openMicrophone() { SystemSettings.open("Privacy_Microphone") }
    @objc private func openSpeech() { SystemSettings.open("Privacy_SpeechRecognition") }

    @objc private func quitJUNE() {
        session.speech.stop()
        stopGaze()
        state.stopPolling()
        NSApp.terminate(nil)
    }
}
