import AppKit
import AVFoundation
import Speech

final class AppDelegate: NSObject, NSApplicationDelegate {

    private let session = Session()
    private let state = AppState()
    private var statusItem: NSStatusItem!
    private var onboarding: OnboardingWindowController?
    private var calibration: CalibrationController?
    private var cameraPreview: CameraPreviewPanel?
    private var cameraPreviewDismissed = false
    private var earlyWork: DispatchWorkItem?
    private var earlyActed: (normalized: String, at: Date)?
    private var pendingClickSide: (right: Bool, at: Date)?
    private var lastValidGaze: (point: CGPoint, at: Date)?

    // MARK: - Launch

    func applicationDidFinishLaunching(_ notification: Notification) {
        session.listening = false
        session.gazeDot.style = state.pointerStyle
        session.onRecalibrate = { [weak self] in
            guard let self else { return Actions.Outcome("JUNE is shutting down", false) }
            if self.calibration != nil {
                return Actions.Outcome("Calibration is already open", true)
            }
            guard self.state.camera == .granted else {
                self.runCalibration()
                return Actions.Outcome("Turn on the camera to calibrate", false)
            }
            self.runCalibration()
            return Actions.Outcome("Recalibrating for current position", true)
        }
        state.onPointerStyleChanged = { [weak self] style in
            self?.session.gazeDot.style = style
            self?.updateStatusItem()
        }
        buildStatusItem()
        wireSpeech()
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self, self.state.running, self.session.listening else { return }
            self.session.edgeScroller.invalidateWindowCache()
            AX.recordActiveTabIfNeeded()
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
        session.speech.contextualStrings = session.actions.installedNames()
            + ["click", "left click", "right click", "recalibrate", "refresh",
               "open a new tab", "go back", "open the previous tab", "search"]
        AX.recordActiveTabIfNeeded(force: true)
        session.speech.start()
        if !cameraPreviewDismissed {
            ensureCameraPreviewVisible()
        }
        startGazeIfReady()
        onboarding?.window?.orderOut(nil)
        NSApp.setActivationPolicy(.regular)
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
        pendingClickSide = nil
        session.speech.stop()
        stopGaze()
        cameraPreview?.orderOut(nil)
        session.hud.hide()
        session.say("JUNE stopped \u{00B7} sensors off", style: .info, hold: 1.8)
        updateStatusItem()
    }

    private func startGazeIfReady() {
        // The preview is a live camera view, so it needs the camera even when
        // the gaze dot is off or no calibration is stored yet.
        let needGaze = (GazeModelStore.exists && (session.showGazeDot || session.edgeScroller.enabled))
            || cameraPreview?.isVisible == true
            || session.hands.enabled
        guard state.running, state.camera == .granted, needGaze else {
            stopGaze()
            return
        }
        session.gaze.reloadModel()

        // Hand control is off by default; when enabled it rides the camera frames.
        if session.hands.enabled {
            session.gaze.onFrame = { [weak self] pixel, time in
                self?.session.hands.process(pixel: pixel, at: time)
            }
            session.hands.onSay = { [weak self] text, style, hold, detail in
                self?.session.hud.show(text, style: style, duration: hold, detail: detail)
            }
        } else {
            session.gaze.onFrame = nil
        }

        session.gaze.onGaze = { [weak self] point, found, _ in
            guard let self, self.state.running else { return }
            let now = Date()
            let validNow = (found && GazeModelStore.exists) ? point : nil
            if let validNow {
                self.lastValidGaze = (validNow, now)
                self.session.lastGaze = validNow
            } else if let prev = self.lastValidGaze, now.timeIntervalSince(prev.at) <= 0.35 {
                // Brief blink grace so a single blink never flickers the dot or breaks "click".
            } else {
                self.lastValidGaze = nil
                self.session.lastGaze = nil
            }
            self.session.edgeScroller.feed(point: validNow ?? self.session.lastGaze,
                                           found: found && GazeModelStore.exists,
                                           active: true,
                                           hudVisible: self.session.hud.isVisible,
                                           at: now.timeIntervalSinceReferenceDate)
            if self.session.showGazeDot && GazeModelStore.exists, let dotPoint = self.session.lastGaze {
                self.session.gazeDot.move(to: dotPoint)
            } else {
                self.session.gazeDot.hide()
            }
            self.cameraPreview?.setGaze(point, found: found)
            DispatchQueue.global(qos: .utility).async {
                AX.recordActiveTabIfNeeded()
            }
        }

        session.gaze.onCounters = { [weak self] _, eyes, total in
            self?.cameraPreview?.setStats(String(format: "%.0f/s  \u{00B7}  eyes %.0f/s",
                                                 Double(total) * 2, Double(eyes) * 2))
        }

        if let cameraPreview, cameraPreview.isVisible && !cameraPreview.isCollapsed {
            session.gaze.captureDebugFrames = true
            session.gaze.onDebug = { [weak self] snapshot in
                self?.cameraPreview?.setFrame(snapshot)
            }
        } else {
            session.gaze.captureDebugFrames = false
            session.gaze.onDebug = nil
        }

        session.gaze.start()
    }

    private func stopGaze() {
        session.edgeScroller.reset()
        session.gaze.stop()
        session.gaze.onGaze = nil
        session.gaze.onFrame = nil
        session.lastGaze = nil
        lastValidGaze = nil
        session.gazeDot.hide()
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
        cameraPreview?.orderOut(nil)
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
                let percent = Int((rms * 100).rounded())
                if !self.state.running {
                    if self.state.canStart {
                        self.startJUNE()
                        self.session.say("Calibrated (\(percent)% error) \u{00B7} JUNE is running",
                                         style: .success, hold: 2.5)
                    } else {
                        self.showSetup()
                        self.session.say("Calibrated \u{00B7} \(percent)% error", style: .success, hold: 2)
                    }
                } else {
                    if !self.cameraPreviewDismissed {
                        self.ensureCameraPreviewVisible()
                    }
                    self.startGazeIfReady()
                    self.session.say("Calibrated \u{00B7} \(percent)% error", style: .success, hold: 2)
                }
                self.updateStatusItem()
            },
            onCancel: { [weak self] in
                guard let self else { return }
                self.calibration = nil
                if !self.state.running {
                    self.showSetup()
                } else {
                    if !self.cameraPreviewDismissed {
                        self.ensureCameraPreviewVisible()
                    }
                    self.startGazeIfReady()
                    self.session.say("Recalibration cancelled", style: .info, hold: 1.4)
                }
                self.updateStatusItem()
            },
            onError: { [weak self] message in
                guard let self else { return }
                self.calibration = nil
                if !self.state.running {
                    self.showSetup()
                } else {
                    if !self.cameraPreviewDismissed {
                        self.ensureCameraPreviewVisible()
                    }
                    self.startGazeIfReady()
                }
                self.session.say(message, style: .error, hold: 4)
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
            if let acted = self.earlyActed,
               Date().timeIntervalSince(acted.at) < 1.8 {
                let norm = Grammar.normalize(text)
                if norm == acted.normalized || norm.hasPrefix(acted.normalized + " ") {
                    return
                }
            }
            if self.session.wakeWordOnly && !Grammar.hasWakeWord(text) { return }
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
               acted.normalized == normalized || normalized.hasPrefix(acted.normalized + " ") {
                self.earlyActed = nil
                return
            }
            self.earlyActed = nil
            self.route(text, firstPartial: first, speechEnd: end)
        }

        session.speech.onError = { [weak self] message in
            self?.session.say(message, style: .error, hold: 4)
        }
    }

    private func scheduleEarlyActIfReady(_ text: String, at partialAt: Date) {
        earlyWork?.cancel()
        earlyWork = nil
        guard let intent = Grammar.parse(text), canActEarly(intent) else { return }

        let normalized = Grammar.normalize(text)
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.session.listening else { return }
            self.earlyActed = (normalized, Date())
            self.route(text, firstPartial: partialAt, speechEnd: Date())
        }
        earlyWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: work)
    }

    private func canActEarly(_ intent: Intent) -> Bool {
        switch intent {
        case .mute, .undo: return true
        default: return false
        }
    }

    // MARK: - Routing

    private func route(_ raw: String, firstPartial: Date?, speechEnd: Date) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, session.listening else { return }
        if session.wakeWordOnly && !Grammar.hasWakeWord(text) { return }
        session.lastHeard = text

        let normalized = Grammar.normalize(text)

        if let side = Grammar.pendingClickSide(for: text) {
            pendingClickSide = (side, Date())
            session.hud.live(side ? "right\u{2026}" : "left\u{2026}")
            return
        }

        guard var intent = Grammar.parse(text) else {
            pendingClickSide = nil
            if Grammar.isVerbFirst(normalized) {
                session.say("No action for \u{201C}\(shorten(text))\u{201D}", style: .warn, hold: 2.2)
            }
            return
        }

        if case .clickAtGaze = intent,
           let pending = pendingClickSide,
           Date().timeIntervalSince(pending.at) <= 2.5 {
            intent = pending.right ? .rightClickAtGaze : .clickAtGaze
        }
        pendingClickSide = nil

        let words = normalized.split(separator: " ").count
        let woke = text.lowercased().contains("june")
        let isSearch: Bool = { if case .search = intent { return true }; return false }()
        guard woke || isSearch || words <= 9 else {
            session.say("That sounded like a sentence, not a command", style: .warn, hold: 2.0)
            return
        }

        let arrived = Date()
        // Pure new-base-v3 has no implicit re-anchoring after an action; the
        // gaze only moves by what the user asked for.
        let outcome = session.actions.perform(intent)
        let done = Date()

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
        let img = NSImage(size: NSSize(width: 24, height: 18), flipped: false) { _ in
            NSColor.black.setFill()
            NSColor.black.setStroke()

            let cx: CGFloat = 12.0
            let cy: CGFloat = 9.0

            func mirrored(_ build: (NSBezierPath) -> Void) {
                let p = NSBezierPath()
                build(p)
                p.fill()
                let lp = p.copy() as! NSBezierPath
                lp.transform(using: AffineTransform(scaleByX: -1, byY: 1))
                lp.transform(using: AffineTransform(translationByX: 24, byY: 0))
                lp.fill()
            }

            // Four sweeping feathered angel wing pairs (matching JUNE's Seraph mark)
            mirrored { p in
                p.move(to: NSPoint(x: 14.3, y: 12.1))
                p.curve(to: NSPoint(x: 20.6, y: 16.5), controlPoint1: NSPoint(x: 16.0, y: 14.4), controlPoint2: NSPoint(x: 18.6, y: 16.1))
                p.curve(to: NSPoint(x: 17.2, y: 13.5), controlPoint1: NSPoint(x: 19.6, y: 14.5), controlPoint2: NSPoint(x: 18.5, y: 13.8))
                p.line(to: NSPoint(x: 19.3, y: 13.8))
                p.curve(to: NSPoint(x: 16.3, y: 12.0), controlPoint1: NSPoint(x: 18.3, y: 12.5), controlPoint2: NSPoint(x: 17.3, y: 12.1))
                p.line(to: NSPoint(x: 18.0, y: 12.1))
                p.curve(to: NSPoint(x: 14.8, y: 11.1), controlPoint1: NSPoint(x: 17.0, y: 11.2), controlPoint2: NSPoint(x: 15.8, y: 11.0))
                p.close()
            }
            mirrored { p in
                p.move(to: NSPoint(x: 15.8, y: 9.8))
                p.curve(to: NSPoint(x: 23.0, y: 12.2), controlPoint1: NSPoint(x: 18.3, y: 10.6), controlPoint2: NSPoint(x: 21.0, y: 11.7))
                p.curve(to: NSPoint(x: 18.9, y: 9.8), controlPoint1: NSPoint(x: 21.5, y: 10.4), controlPoint2: NSPoint(x: 20.2, y: 9.9))
                p.line(to: NSPoint(x: 21.4, y: 9.8))
                p.curve(to: NSPoint(x: 17.8, y: 8.3), controlPoint1: NSPoint(x: 20.0, y: 8.6), controlPoint2: NSPoint(x: 18.9, y: 8.4))
                p.line(to: NSPoint(x: 19.6, y: 8.1))
                p.curve(to: NSPoint(x: 15.5, y: 7.7), controlPoint1: NSPoint(x: 18.2, y: 7.5), controlPoint2: NSPoint(x: 16.7, y: 7.5))
                p.close()
            }
            mirrored { p in
                p.move(to: NSPoint(x: 15.0, y: 6.8))
                p.curve(to: NSPoint(x: 20.6, y: 3.3), controlPoint1: NSPoint(x: 17.6, y: 6.2), controlPoint2: NSPoint(x: 19.5, y: 4.8))
                p.curve(to: NSPoint(x: 17.0, y: 4.3), controlPoint1: NSPoint(x: 19.0, y: 3.6), controlPoint2: NSPoint(x: 18.0, y: 3.9))
                p.line(to: NSPoint(x: 18.4, y: 2.9))
                p.curve(to: NSPoint(x: 14.3, y: 5.7), controlPoint1: NSPoint(x: 16.5, y: 3.3), controlPoint2: NSPoint(x: 15.1, y: 4.5))
                p.close()
            }
            mirrored { p in
                p.move(to: NSPoint(x: 13.0, y: 5.0))
                p.curve(to: NSPoint(x: 15.6, y: 1.2), controlPoint1: NSPoint(x: 14.3, y: 3.8), controlPoint2: NSPoint(x: 15.2, y: 2.5))
                p.curve(to: NSPoint(x: 13.1, y: 2.8), controlPoint1: NSPoint(x: 14.5, y: 1.7), controlPoint2: NSPoint(x: 13.7, y: 2.2))
                p.line(to: NSPoint(x: 13.4, y: 1.4))
                p.curve(to: NSPoint(x: 12.2, y: 4.9), controlPoint1: NSPoint(x: 12.6, y: 2.4), controlPoint2: NSPoint(x: 12.3, y: 3.7))
                p.close()
            }

            // Crisp orbital ring
            let ringR: CGFloat = 3.6
            let ring = NSBezierPath(ovalIn: NSRect(x: cx - ringR, y: cy - ringR,
                                                   width: ringR * 2, height: ringR * 2))
            ring.lineWidth = 1.05
            ring.stroke()

            // Crisp almond eye
            let eye = NSBezierPath()
            eye.move(to: NSPoint(x: cx - 2.6, y: cy))
            eye.curve(to: NSPoint(x: cx + 2.6, y: cy),
                      controlPoint1: NSPoint(x: cx - 1.1, y: cy + 1.65),
                      controlPoint2: NSPoint(x: cx + 1.1, y: cy + 1.65))
            eye.curve(to: NSPoint(x: cx - 2.6, y: cy),
                      controlPoint1: NSPoint(x: cx + 1.1, y: cy - 1.65),
                      controlPoint2: NSPoint(x: cx - 1.1, y: cy - 1.65))
            eye.close()
            eye.lineWidth = 0.9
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

            let wakeItem = NSMenuItem(title: "Require \u{201C}JUNE\u{201D} Wake Word",
                                      action: #selector(toggleWakeWordOnly), keyEquivalent: "")
            wakeItem.target = self
            wakeItem.state = session.wakeWordOnly ? .on : .off
            menu.addItem(wakeItem)

            if state.camera == .granted, GazeModelStore.exists {
                let gazeItem = NSMenuItem(title: "Show Gaze Dot",
                                          action: #selector(toggleGazeDot), keyEquivalent: "g")
                gazeItem.target = self
                gazeItem.state = session.showGazeDot ? .on : .off
                menu.addItem(gazeItem)

                let edgeScrollItem = NSMenuItem(title: "Gaze Edge Scroll",
                                                action: #selector(toggleEdgeScroll), keyEquivalent: "")
                edgeScrollItem.target = self
                edgeScrollItem.state = session.edgeScroller.enabled ? .on : .off
                menu.addItem(edgeScrollItem)
            }

            let handsItem = NSMenuItem(title: "Hand Control",
                                       action: #selector(toggleHands), keyEquivalent: "h")
            handsItem.target = self
            handsItem.state = session.hands.enabled ? .on : .off
            menu.addItem(handsItem)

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

        let previewItem = NSMenuItem(title: "Camera Preview",
                                     action: #selector(toggleCameraPreview), keyEquivalent: "")
        previewItem.target = self
        previewItem.state = (cameraPreview?.isVisible == true) ? .on : .off
        menu.addItem(previewItem)

        let pointerMenu = NSMenu()
        for style in GazePointerStyle.allCases {
            let item = NSMenuItem(title: style.title, action: #selector(selectPointerStyle(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = style
            item.state = (state.pointerStyle == style) ? .on : .off
            pointerMenu.addItem(item)
        }
        let pointerItem = NSMenuItem(title: "Gaze Pointer", action: nil, keyEquivalent: "")
        pointerItem.submenu = pointerMenu
        menu.addItem(pointerItem)

        let langMenu = NSMenu()
        let currentId = session.speech.currentLocale.identifier.replacingOccurrences(of: "_", with: "-")
        for locale in SpeechEngine.supportedLocales() {
            let title = Locale.current.localizedString(forIdentifier: locale.identifier) ?? locale.identifier
            let item = NSMenuItem(title: title, action: #selector(selectSpeechLocale(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = locale
            let itemId = locale.identifier.replacingOccurrences(of: "_", with: "-")
            item.state = (itemId == currentId) ? .on : .off
            langMenu.addItem(item)
        }
        let langItem = NSMenuItem(title: "Speech Language", action: nil, keyEquivalent: "")
        langItem.submenu = langMenu
        menu.addItem(langItem)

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

    private func ensureCameraPreviewVisible() {
        guard GazeDebugFrame.enabled else { return }
        if cameraPreview == nil {
            let panel = CameraPreviewPanel()
            panel.onClose = { [weak self] in
                guard let self else { return }
                self.cameraPreviewDismissed = true
                self.cameraPreview?.orderOut(nil)
                self.session.gaze.onDebug = nil
                self.session.gaze.captureDebugFrames = false
                if self.calibration == nil { self.startGazeIfReady() }
                self.updateStatusItem()
            }
            panel.onCollapseChanged = { [weak self] collapsed in
                guard let self, self.calibration == nil else { return }
                self.session.gaze.captureDebugFrames = !collapsed
                if !collapsed {
                    self.session.gaze.onDebug = { [weak self] snapshot in
                        self?.cameraPreview?.setFrame(snapshot)
                    }
                } else {
                    self.session.gaze.onDebug = nil
                }
            }
            cameraPreview = panel
        }
        cameraPreview?.showPanel()
    }

    @objc private func toggleWakeWordOnly() {
        session.wakeWordOnly.toggle()
        session.say(session.wakeWordOnly
                    ? "Wake word on \u{2014} say \u{201C}JUNE\u{201D} before commands"
                    : "Wake word off \u{2014} direct commands active",
                    style: .info, hold: 2.2)
        updateStatusItem()
    }

    @objc private func toggleCameraPreview() {
        if let cameraPreview, cameraPreview.isVisible {
            cameraPreviewDismissed = true
            cameraPreview.orderOut(nil)
            if calibration == nil {
                session.gaze.onDebug = nil
                session.gaze.captureDebugFrames = false
                startGazeIfReady()
            }
        } else {
            cameraPreviewDismissed = false
            ensureCameraPreviewVisible()
            if calibration != nil {
                cameraPreview?.setOverlayLevel(true)
            } else {
                session.gaze.captureDebugFrames = true
                session.gaze.onDebug = { [weak self] snapshot in
                    self?.cameraPreview?.setFrame(snapshot)
                }
                startGazeIfReady()
                if session.gaze.running, let point = session.lastGaze {
                    cameraPreview?.setGaze(point, found: true)
                }
            }
        }
        updateStatusItem()
    }

    /// Hand tracking only needs the camera, so it can be switched on before
    /// calibration: turning it on also starts the camera when nothing else does.
    @objc private func toggleHands() {
        session.hands.enabled.toggle()
        session.say(session.hands.enabled
                    ? "Hand control on · swipe to scroll or turn pages"
                    : "Hand control off",
                    style: .info, hold: 2.4)
        startGazeIfReady()
        updateStatusItem()
    }

    @objc private func toggleGazeDot() {
        session.showGazeDot.toggle()
        startGazeIfReady()
        updateStatusItem()
    }

    @objc private func toggleEdgeScroll() {
        session.edgeScroller.enabled.toggle()
        session.say(session.edgeScroller.enabled ? "Gaze edge scroll on" : "Gaze edge scroll off",
                    style: .info, hold: 1.4)
        startGazeIfReady()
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

    @objc private func selectPointerStyle(_ sender: NSMenuItem) {
        guard let style = sender.representedObject as? GazePointerStyle else { return }
        state.pointerStyle = style
        session.gazeDot.style = style
        session.say("Pointer \u{00B7} \(style.title)", style: .info, hold: 1.4)
        updateStatusItem()
    }

    @objc private func selectSpeechLocale(_ sender: NSMenuItem) {
        guard let locale = sender.representedObject as? Locale else { return }
        session.speech.setLocale(locale)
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
