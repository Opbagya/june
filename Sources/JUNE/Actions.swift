import AppKit
import Foundation

/// Turns parsed intents into things that happen. Everything is synchronous
/// except launching an app, because the point is that the screen answers you
/// before you finish the word.
final class Actions {

    struct Outcome {
        let message: String
        let ok: Bool
        let anchor: CGPoint?

        init(_ message: String, _ ok: Bool, anchor: CGPoint? = nil) {
            self.message = message
            self.ok = ok
            self.anchor = anchor
        }
    }

    private weak var session: Session?
    private var apps: [(name: String, url: URL)] = []
    private var lastLaunch: (url: URL, at: Date)?

    init(session: Session) {
        self.session = session
    }

    func perform(_ intent: Intent) -> Outcome {
        guard let session else { return Outcome("JUNE is shutting down", false) }

        switch intent {
        case .openApp(let name):
            if let place = openPlace(name) { return place }
            // Prefer what's already open (running app or existing browser tab)
            // before launching a new app/tab.
            if let running = runningApp(name, minScore: 440) {
                return activateRunning(running, fallbackName: name)
            }
            if AX.isTrustedLive(), let tabHit = AX.selectTab(matching: name) {
                return Outcome(tabHit.message, true, anchor: tabHit.anchor)
            }
            if let url = findApp(name) {
                return launch(url)
            }
            return Outcome("I can't find an app called \(name)", false)

        case .openAtGaze:
            guard AX.isTrustedLive() else { return permissionOutcome() }
            guard let gaze = session.lastGaze else { return lookAwayOutcome() }
            guard let hit = AX.openAtGaze(gaze) else {
                return Outcome("Nothing to open there", false)
            }
            return Outcome(hit.message, true, anchor: hit.anchor)

        case .search(let query):
            guard AX.isTrustedLive() else { return permissionOutcome() }
            guard let hit = AX.searchInActivePage(query) else {
                return Outcome("No search box found here", false)
            }
            return Outcome(hit.message, true, anchor: hit.anchor)

        case .history(let forward):
            if AX.frontApp()?.bundleIdentifier == Bundle.main.bundleIdentifier,
               AX.ensureBrowserFrontmost() {
                usleep(80_000)
            }
            let ok = Keys.command(forward ? "]" : "[")
            return Outcome(ok ? (forward ? "Forward" : "Back") : "Can't go back here", ok)

        case .pressAtGaze:
            guard AX.isTrustedLive() else { return permissionOutcome() }
            guard let gaze = session.lastGaze else { return lookAwayOutcome() }
            AX.recordActiveTabIfNeeded(force: true)
            guard let hit = AX.pressAtGaze(gaze) else {
                return Outcome("Nothing to press there", false)
            }
            return Outcome(hit.message, true, anchor: hit.anchor)

        case .clickAtGaze:
            guard AX.isTrustedLive() else { return permissionOutcome() }
            guard let gaze = session.lastGaze else { return lookAwayOutcome() }
            AX.recordActiveTabIfNeeded(force: true)
            guard let hit = AX.click(atGaze: gaze, right: false) else {
                return Outcome("I can't tell where you're looking", false)
            }
            return Outcome(hit.message, true, anchor: hit.anchor)

        case .rightClickAtGaze:
            guard AX.isTrustedLive() else { return permissionOutcome() }
            guard let gaze = session.lastGaze else { return lookAwayOutcome() }
            guard let hit = AX.click(atGaze: gaze, right: true) else {
                return Outcome("I can't tell where you're looking", false)
            }
            return Outcome(hit.message, true, anchor: hit.anchor)

        case .quitApp(let name):
            return quitApp(name)

        case .minimize(let name):
            guard AX.isTrustedLive() else { return permissionOutcome() }
            guard let hit = AX.minimizeWindow(matching: name) else {
                return Outcome(name.map { "I couldn't find \($0) to minimise" } ?? "Nothing to minimise", false)
            }
            return Outcome(hit.message, true, anchor: hit.anchor)

        case .closeWindow:
            let what = AX.windowTitle()
            guard AX.closeFocusedWindow() else {
                return Outcome("Nothing to close", false)
            }
            let label = what.isEmpty ? "the window" : "\u{201C}\(what)\u{201D}"
            return Outcome("Closed \(label)", true)

        case .closeTab(let name):
            guard AX.isTrustedLive() else { return permissionOutcome() }
            if let hit = AX.closeTab(matching: name) {
                session.journal.record("closing that tab") {
                    Keys.reopenTab() ? "Reopened the tab" : nil
                }
                return Outcome(hit.message, true, anchor: hit.anchor)
            }
            return Outcome("I couldn't find that tab", false)

        case .closeAppOrTab(let name):
            guard AX.isTrustedLive() else { return permissionOutcome() }
            if let hit = AX.closeWindow(matching: name) {
                return Outcome(hit.message, true, anchor: hit.anchor)
            }
            if let running = runningApp(name, minScore: 620) {
                return quit(running)
            }
            if let hit = AX.closeTab(matching: name) {
                session.journal.record("closing that tab") {
                    Keys.reopenTab() ? "Reopened the tab" : nil
                }
                return Outcome(hit.message, true, anchor: hit.anchor)
            }
            return Outcome("I couldn't find \(name)", false)

        case .clickMenu(let name, let openOnly):
            guard AX.isTrustedLive() else { return permissionOutcome() }
            guard let hit = AX.clickMenu(name, openOnly: openOnly) else {
                return Outcome("I couldn't find that menu item", false)
            }
            return Outcome(hit.message, true, anchor: hit.anchor)

        case .brightnessBy(let delta):
            return nudgeBrightness(Float(delta))
        case .brightnessTo(let value):
            return setBrightness(Float(value))
        case .volumeBy(let delta):
            return nudgeVolume(Float(delta))
        case .volumeTo(let value):
            return setVolume(Float(value))

        case .adjust(let delta):
            switch session.lastAdjust {
            case .brightness: return nudgeBrightness(Float(delta))
            case .volume:     return nudgeVolume(Float(delta))
            case .none:       return Outcome("Say a volume or brightness first", false)
            }

        case .mute(let on):
            let was = Audio.isMuted
            Audio.setMuted(on)
            session.journal.record(on ? "muting" : "unmuting") {
                Audio.setMuted(was)
                return was ? "Muted again" : "Unmuted"
            }
            return Outcome(on ? "Muted" : "Unmuted", true)

        case .newTab:
            if AX.runningBrowser() == nil {
                if let url = findApp("brave browser") ?? findApp("safari") {
                    return launch(url)
                }
                return Outcome("Open a browser first", false)
            }
            let ok = AX.openNewTabInBrowser()
            if ok {
                session.journal.record("opening a tab") {
                    Keys.command("w") ? "Closed that new tab" : nil
                }
            }
            return Outcome(ok ? "New tab" : "That app doesn't take new tabs", ok)

        case .refreshTab:
            if AX.frontApp()?.bundleIdentifier == Bundle.main.bundleIdentifier,
               AX.ensureBrowserFrontmost() {
                usleep(80_000)
            }
            let ok = Keys.command("r")
            return Outcome(ok ? "Refreshed" : "Can't refresh here", ok)

        case .previousTab:
            guard AX.isTrustedLive() else { return permissionOutcome() }
            if let hit = AX.selectPreviousTab() {
                return Outcome(hit.message, true, anchor: hit.anchor)
            }
            if AX.ensureBrowserFrontmost() { usleep(90_000) }
            let ok = Keys.previousTab()
            return Outcome(ok ? "Previous tab" : "Can't switch tabs here", ok)

        case .switchTab(let next):
            if AX.ensureBrowserFrontmost() { usleep(90_000) }
            AX.recordActiveTabIfNeeded(force: true)
            let ok = next ? Keys.nextTab() : Keys.previousTab()
            return Outcome(ok ? (next ? "Next tab" : "Previous tab") : "Can't switch tabs here", ok)

        case .switchToTab(let name):
            guard AX.isTrustedLive() else { return permissionOutcome() }
            if let hit = AX.selectTab(matching: name) {
                return Outcome(hit.message, true, anchor: hit.anchor)
            }
            return Outcome("I couldn't find the \(name) tab", false)

        case .recenterGaze:
            let ok = session.gaze.recenterToPoint(CGPoint(x: 0.5, y: 0.04))
            return Outcome(ok ? "Gaze recentered" : "Look at the top bar to recenter", ok)

        case .recalibrate:
            guard let onRecalibrate = session.onRecalibrate else {
                return Outcome("Calibration isn't ready", false)
            }
            return onRecalibrate()

        case .undo:
            guard let message = session.journal.undo() else {
                return Outcome("Nothing to undo", false)
            }
            return Outcome(message, true)

        case .lock:
            return lockScreen()

        case .unknown:
            return Outcome("I didn't catch that", false)
        }
    }

    // MARK: - Apps

    func installedNames() -> [String] {
        var names = AX.screenContextNames()
        names.append(contentsOf: loadApps().map { $0.name })
        names.append(contentsOf: [
            "Dustbin", "Trash", "Downloads", "Documents", "Desktop", "System Settings",
            "Brave Browser", "Google Keep", "WhatsApp", "Gemini",
            "Minimise", "Reduce brightness", "Increase volume"
        ])
        return Array(Set(names))
    }

    func strongAppMatch(_ query: String) -> Bool {
        let q = aliasedQuery(query)
        if specialPlace(q) != nil { return true }
        if runningApp(q, minScore: 760) != nil { return true }
        guard let best = Fuzzy.best(q, in: loadApps(), key: { $0.name }) else { return false }
        return best.1 >= 760
    }

    private func aliasedQuery(_ raw: String) -> String {
        let q = raw.lowercased().trimmingCharacters(in: .whitespaces)
        switch q {
        case "settings", "preferences", "system preferences": return "system settings"
        case "vs code", "vscode", "code":                      return "visual studio code"
        case "chrome":                                        return "google chrome"
        case "brave":                                         return "brave browser"
        case "files":                                         return "finder"
        case "terminal", "term", "iterm":                     return "iterm2"
        default:                                              return q
        }
    }

    private func specialPlace(_ query: String) -> (url: URL, label: String)? {
        let fm = FileManager.default
        let q = query.lowercased().trimmingCharacters(in: .whitespaces)
        switch q {
        case "dustbin", "trash", "bin", "recycle bin", "garbage", "trash can", "wastebasket":
            let url = fm.urls(for: .trashDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory() + "/.Trash")
            return (url, "Trash")
        case "downloads":
            if let url = fm.urls(for: .downloadsDirectory, in: .userDomainMask).first {
                return (url, "Downloads")
            }
        case "desktop":
            if let url = fm.urls(for: .desktopDirectory, in: .userDomainMask).first {
                return (url, "Desktop")
            }
        case "documents":
            if let url = fm.urls(for: .documentDirectory, in: .userDomainMask).first {
                return (url, "Documents")
            }
        case "home":
            return (fm.homeDirectoryForCurrentUser, "Home")
        default:
            break
        }
        return nil
    }

    private func openPlace(_ name: String) -> Outcome? {
        guard let target = specialPlace(name) else { return nil }
        if let last = lastLaunch, last.url == target.url,
           Date().timeIntervalSince(last.at) < 6 {
            return Outcome("Opened \(target.label)", true)
        }
        lastLaunch = (target.url, Date())
        NSWorkspace.shared.open(target.url)
        return Outcome("Opened \(target.label)", true)
    }

    private func loadApps() -> [(name: String, url: URL)] {
        if !apps.isEmpty { return apps }
        let fm = FileManager.default
        var roots = [
            "/Applications",
            "/System/Applications",
            "/System/Applications/Utilities",
            "/System/Library/CoreServices"
        ]
        roots.append(NSHomeDirectory() + "/Applications")
        roots.append(NSHomeDirectory() + "/Applications/Brave Browser Apps.localized")
        roots.append(NSHomeDirectory() + "/Applications/Chrome Apps.localized")
        roots.append(NSHomeDirectory() + "/Desktop")

        for root in roots {
            guard let items = try? fm.contentsOfDirectory(atPath: root) else { continue }
            for item in items {
                let url = URL(fileURLWithPath: root).appendingPathComponent(item)
                if item.hasSuffix(".app") {
                    let name = item.replacingOccurrences(of: ".app", with: "")
                    apps.append((name, url))
                } else if root == "/Applications",
                          let sub = try? fm.contentsOfDirectory(atPath: url.path) {
                    for s in sub where s.hasSuffix(".app") {
                        let subURL = url.appendingPathComponent(s)
                        apps.append((s.replacingOccurrences(of: ".app", with: ""), subURL))
                    }
                }
            }
        }
        return apps
    }

    private func findApp(_ query: String) -> URL? {
        let q = aliasedQuery(query)
        if q.contains("."),
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: q) {
            return url
        }
        guard let best = Fuzzy.best(q, in: loadApps(), key: { $0.name }),
              best.1 >= 300 else { return nil }
        return best.0.url
    }

    private func activateRunning(_ running: NSRunningApplication, fallbackName: String) -> Outcome {
        if running.isHidden {
            _ = running.unhide()
        }
        if AX.isTrustedLive() {
            AX.raiseApp(pid: running.processIdentifier)
        }
        NSApp.yieldActivation(to: running)
        _ = running.activate()

        // Under macOS cooperative activation, `NSRunningApplication.activate()`
        // from a background process can be ignored or leave a windowless/minimized
        // app hidden. Routing through LaunchServices ensures it surfaces reliably.
        if let url = running.bundleURL {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(at: url, configuration: config) { _, error in
                if let error {
                    NSLog("JUNE: activate failed \(error.localizedDescription)")
                }
            }
        }
        let title = running.localizedName ?? fallbackName
        return Outcome("Switched to \(title)", true)
    }

    private func launch(_ url: URL) -> Outcome {
        let name = url.deletingPathExtension().lastPathComponent

        // Chromium "web apps" (YouTube, Gmail, Keep …) live in an
        // `Apps.localized` folder. Launching the bundle can open the page in
        // the browser and in the app window at once, so one command ends up
        // with two tabs. Open the site URL exactly once instead.
        if let site = webAppSite(url) {
            if let last = lastLaunch, last.url == site,
               Date().timeIntervalSince(last.at) < 6 {
                return Outcome("Opened \(name)", true)
            }
            lastLaunch = (site, Date())
            NSWorkspace.shared.open(site)
            return Outcome("Opened \(name)", true)
        }

        // A late duplicate final must never open the same app twice.
        if let last = lastLaunch, last.url == url, Date().timeIntervalSince(last.at) < 6 {
            return Outcome("Opened \(name)", true)
        }
        lastLaunch = (url, Date())
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: config) { _, error in
            if let error {
                NSLog("JUNE: launch failed \(error.localizedDescription)")
            }
        }
        return Outcome("Opened \(name)", true)
    }

    /// The page a Chromium web-app bundle points at, if this is one.
    private func webAppSite(_ url: URL) -> URL? {
        guard url.path.contains("Apps.localized"),
              let bundle = Bundle(url: url),
              let raw = bundle.object(forInfoDictionaryKey: "CrAppModeShortcutURL") as? String,
              let site = URL(string: raw) else { return nil }
        return site
    }

    private func quitApp(_ name: String) -> Outcome {
        guard let running = runningApp(name, minScore: 440) else {
            return Outcome("\(name) isn't running", false)
        }
        return quit(running)
    }

    private func runningApp(_ name: String, minScore: Int = 300) -> NSRunningApplication? {
        let q = aliasedQuery(name)
        let candidates = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.bundleURL?.pathExtension == "app"
        }
        var best: (NSRunningApplication, Int)?
        for app in candidates {
            let appName = app.localizedName ?? ""
            let base = Fuzzy.score(q, appName)
            guard base >= 280 else { continue }
            // On-screen running apps get a context boost (+180), so slight STT
            // slips like "bro browser" prefer the open Brave Browser on screen.
            let total = base + 180
            if total > (best?.1 ?? 0) { best = (app, total) }
        }
        guard let winner = best, winner.1 >= minScore else { return nil }
        return winner.0
    }

    private func quit(_ app: NSRunningApplication) -> Outcome {
        let name = app.localizedName ?? "the app"
        let url = app.bundleURL
        app.terminate()
        if let url {
            session?.journal.record("quitting \(name)") {
                let config = NSWorkspace.OpenConfiguration()
                NSWorkspace.shared.openApplication(at: url, configuration: config, completionHandler: nil)
                return "Reopened \(name)"
            }
        }
        return Outcome("Quit \(name)", true)
    }

    // MARK: - Values

    private func nudgeBrightness(_ delta: Float) -> Outcome {
        guard let current = Display.brightness else {
            return Outcome("Brightness isn't readable on this display", false)
        }
        return writeBrightness(current + delta)
    }

    private func setBrightness(_ value: Float) -> Outcome {
        writeBrightness(value)
    }

    private func writeBrightness(_ target: Float) -> Outcome {
        let clamped = max(0.02, min(1, target))
        guard Display.setBrightness(clamped) else {
            return Outcome("Brightness isn't controllable on this display", false)
        }
        session?.lastAdjust = .brightness
        return Outcome("Brightness \(Int((clamped * 100).rounded()))%", true)
    }

    private func nudgeVolume(_ delta: Float) -> Outcome {
        guard let current = Audio.volume else {
            return Outcome("Volume isn't readable on this output", false)
        }
        return writeVolume(current + delta)
    }

    private func setVolume(_ value: Float) -> Outcome {
        writeVolume(value)
    }

    private func writeVolume(_ target: Float) -> Outcome {
        let clamped = max(0, min(1, target))
        Audio.setVolume(clamped)
        session?.lastAdjust = .volume
        return Outcome("Volume \(Int((clamped * 100).rounded()))%", true)
    }

    // MARK: - Misc

    private func permissionOutcome() -> Outcome {
        Outcome("Accessibility permission is off", false)
    }

    private func lookAwayOutcome() -> Outcome {
        Outcome("Look at the screen so I can see where you mean", false)
    }

    private func lockScreen() -> Outcome {
        let cgSession = "/System/Library/CoreServices/Menu Extras/User.menu/Contents/Resources/CGSession"
        let process = Process()
        if FileManager.default.isExecutableFile(atPath: cgSession) {
            process.executableURL = URL(fileURLWithPath: cgSession)
            process.arguments = ["-suspend"]
        } else {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-e",
                "tell application \"System Events\" to keystroke \"q\" using {command down, control down}"]
        }
        do {
            try process.run()
            return Outcome("Locking", true)
        } catch {
            return Outcome("Couldn't lock the screen", false)
        }
    }
}
