import AppKit
import ApplicationServices

/// Thin, forgiving wrapper over the Accessibility API.
/// All geometry is macOS's problem: we ask for the close button, never hunt
/// for pixels.
enum AX {

    static func isTrusted(prompt: Bool = false) -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        return AXIsProcessTrustedWithOptions([key: prompt] as CFDictionary)
    }

    /// `AXIsProcessTrusted()` can keep returning the answer it saw at launch.
    /// Querying `systemWide` also false-positives when JUNE itself is the
    /// frontmost app, because an app can always read its own focused element.
    /// Ask another process (`Dock`) for its role instead: an untrusted process
    /// gets `.apiDisabled` (`-25211`), a trusted one gets `.success` (`0`).
    static func isTrustedLive() -> Bool {
        if isTrusted() { return true }
        guard let dock = NSRunningApplication
            .runningApplications(withBundleIdentifier: "com.apple.dock")
            .first else {
            return false
        }
        let app = AXUIElementCreateApplication(dock.processIdentifier)
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(app, kAXRoleAttribute as CFString, &value)
        return error == .success
    }

    // MARK: - Attribute plumbing

    static func attr(_ el: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, name as CFString, &value) == .success else { return nil }
        return value
    }

    static func string(_ el: AXUIElement, _ name: String) -> String? {
        attr(el, name) as? String
    }

    static func element(_ value: CFTypeRef?) -> AXUIElement? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    static func children(_ el: AXUIElement) -> [AXUIElement] {
        (attr(el, kAXChildrenAttribute) as? [AXUIElement]) ?? []
    }

    static func role(_ el: AXUIElement) -> String? {
        string(el, kAXRoleAttribute)
    }

    static func title(_ el: AXUIElement) -> String {
        string(el, kAXTitleAttribute) ?? string(el, kAXDescriptionAttribute) ?? ""
    }

    @discardableResult
    static func press(_ el: AXUIElement) -> Bool {
        AXUIElementPerformAction(el, kAXPressAction as CFString) == .success
    }

    /// Returns the element's center in normalized `[0..1, 0..1]` screen-down
    /// coordinates for implicit background gaze calibration.
    static func normalizedCenter(of el: AXUIElement) -> CGPoint? {
        guard let posVal = attr(el, kAXPositionAttribute),
              let sizeVal = attr(el, kAXSizeAttribute),
              CFGetTypeID(posVal) == AXValueGetTypeID(),
              CFGetTypeID(sizeVal) == AXValueGetTypeID() else { return nil }
        var pos = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(posVal as! AXValue, .cgPoint, &pos),
              AXValueGetValue(sizeVal as! AXValue, .cgSize, &size),
              let screen = NSScreen.main ?? NSScreen.screens.first,
              let primary = NSScreen.screens.first,
              screen.frame.width > 0, screen.frame.height > 0 else { return nil }
        let cx = pos.x + size.width / 2
        let cy = pos.y + size.height / 2
        let screenTop = primary.frame.height - screen.frame.maxY
        let nx = (cx - screen.frame.minX) / screen.frame.width
        let ny = (cy - screenTop) / screen.frame.height
        guard nx >= 0, nx <= 1, ny >= 0, ny <= 1 else { return nil }
        return CGPoint(x: nx, y: ny)
    }

    // MARK: - Focus

    static func frontApp() -> NSRunningApplication? {
        NSWorkspace.shared.frontmostApplication
    }

    static func appElement(_ pid: pid_t) -> AXUIElement {
        AXUIElementCreateApplication(pid)
    }

    static func focusedWindow() -> AXUIElement? {
        guard let app = frontApp() else { return nil }
        return element(attr(appElement(app.processIdentifier), kAXFocusedWindowAttribute))
    }

    static func focusedElement() -> AXUIElement? {
        guard let app = frontApp() else { return nil }
        return element(attr(appElement(app.processIdentifier), kAXFocusedUIElementAttribute))
    }

    static func focusedRole() -> String? {
        guard let el = focusedElement() else { return nil }
        return role(el)
    }

    static func isTextTarget() -> Bool {
        guard let r = focusedRole() else { return false }
        let textRoles: Set<String> = [
            "AXTextField", "AXTextArea", "AXComboBox", "AXSearchField",
            "AXSecureTextField", "AXWebArea"
        ]
        if textRoles.contains(r) { return true }
        if let el = focusedElement(), attr(el, kAXSelectedTextAttribute) != nil { return true }
        return false
    }

    // MARK: - Windows

    /// The close control is an attribute of the window, not a place on screen.
    static func closeFocusedWindow() -> Bool {
        guard let win = focusedWindow() else { return false }
        if let button = element(attr(win, kAXCloseButtonAttribute)) {
            return press(button)
        }
        return Keys.command("w")
    }

    static func windowTitle() -> String {
        guard let win = focusedWindow() else { return "" }
        return string(win, kAXTitleAttribute) ?? ""
    }

    /// Minimizes either the focused window or a matching visible/running app window.
    static func minimizeWindow(matching query: String?) -> (message: String, anchor: CGPoint?)? {
        func minimize(_ win: AXUIElement, label: String) -> (String, CGPoint?)? {
            if let button = element(attr(win, kAXMinimizeButtonAttribute)) {
                let anchor = normalizedCenter(of: button)
                if press(button) { return ("Minimised \(label)", anchor) }
            }
            if AXUIElementSetAttributeValue(win, kAXMinimizedAttribute as CFString, kCFBooleanTrue) == .success {
                return ("Minimised \(label)", nil)
            }
            return nil
        }

        guard let query, !query.isEmpty else {
            guard let win = focusedWindow() else { return nil }
            let what = windowTitle()
            let label = what.isEmpty ? "window" : "\u{201C}\(what)\u{201D}"
            if let hit = minimize(win, label: label) { return hit }
            return Keys.command("m") ? ("Minimised \(label)", nil) : nil
        }

        // Score all running regular apps, giving a strong context boost to apps
        // that currently have an open unminimized window on screen.
        let running = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.bundleURL?.pathExtension == "app"
        }
        var best: (app: NSRunningApplication, win: AXUIElement?, title: String, score: Int)?
        for app in running {
            let appName = app.localizedName ?? ""
            let axApp = appElement(app.processIdentifier)
            let wins = (attr(axApp, kAXWindowsAttribute) as? [AXUIElement]) ?? []
            let openWins = wins.filter { (attr($0, kAXMinimizedAttribute) as? Bool) != true }
            let visibleBoost = openWins.isEmpty ? 0 : 180

            var appScore = Fuzzy.score(query, appName)
            var chosenWin = openWins.first ?? wins.first
            for w in openWins {
                let wt = string(w, kAXTitleAttribute) ?? ""
                let ws = Fuzzy.score(query, wt)
                if ws > appScore {
                    appScore = ws
                    chosenWin = w
                }
            }
            let total = appScore + (appScore >= 300 ? visibleBoost : 0)
            if total > (best?.score ?? 0) {
                best = (app, chosenWin, appName, total)
            }
        }

        guard let winner = best, winner.score >= 420 else { return nil }
        if let win = winner.win, let hit = minimize(win, label: winner.title) {
            return hit
        }
        if winner.app.hide() {
            return ("Hid \(winner.title)", nil)
        }
        return nil
    }

    /// Collects live on-screen context: running app names, visible window titles,
    /// and open browser tab titles (capped cleanly for speech contextual hints).
    static func screenContextNames() -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        func add(_ raw: String) {
            let clean = raw.split(separator: "\u{2014}").first.map(String.init)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard clean.count >= 2, clean.count <= 48, !seen.contains(clean) else { return }
            seen.insert(clean)
            result.append(clean)
        }

        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            if let name = app.localizedName { add(name) }
            let axApp = appElement(app.processIdentifier)
            if let wins = attr(axApp, kAXWindowsAttribute) as? [AXUIElement] {
                for win in wins.prefix(4) {
                    if let title = string(win, kAXTitleAttribute) { add(title) }
                    for tab in tabs(of: win).prefix(12) {
                        add(tabTitle(tab))
                    }
                }
            }
            if result.count >= 40 { break }
        }
        return result
    }

    // MARK: - Tabs

    /// Finds the first AXTabGroup anywhere under the window (browsers bury it
    /// a few levels down and the shape differs between Chrome and Safari).
    static func tabGroup(under window: AXUIElement, depth: Int = 0) -> AXUIElement? {
        if depth > 8 { return nil }
        if role(window) == "AXTabGroup" { return window }
        for child in children(window).prefix(80) {
            if let found = tabGroup(under: child, depth: depth + 1) { return found }
        }
        return nil
    }

    static func tabs(of window: AXUIElement) -> [AXUIElement] {
        guard let group = tabGroup(under: window) else { return [] }
        return children(group).filter { role($0) == "AXRadioButton" }
    }

    static func tabTitle(_ tab: AXUIElement) -> String {
        title(tab)
    }

    static func tabURL(_ tab: AXUIElement) -> String {
        string(tab, "AXURL") ?? ""
    }

    static func isSelected(_ tab: AXUIElement) -> Bool {
        if let v = attr(tab, kAXValueAttribute) as? Int { return v == 1 }
        if let s = attr(tab, kAXSelectedAttribute) as? Bool { return s }
        return false
    }

    static func closeTab(matching query: String?) -> (message: String, anchor: CGPoint?)? {
        guard let win = focusedWindow() else { return nil }
        let all = tabs(of: win)
        guard !all.isEmpty else {
            return Keys.command("w") ? ("Closed the tab", nil) : nil
        }

        var target: AXUIElement?
        var matchedName = ""

        if let query, !query.isEmpty {
            let scored = all.map { tab -> (AXUIElement, Int) in
                let s = max(Fuzzy.score(query, tabTitle(tab)), Fuzzy.score(query, tabURL(tab)))
                return (tab, s)
            }.sorted { $0.1 > $1.1 }
            if let top = scored.first, top.1 >= 260 {
                target = top.0
                matchedName = tabTitle(top.0)
            }
        } else {
            target = all.first(where: isSelected) ?? all.first
            matchedName = target.map(tabTitle) ?? ""
        }

        guard let tab = target else { return nil }
        let anchor = normalizedCenter(of: tab)
        _ = press(tab)                       // select it first
        usleep(70_000)
        if let close = children(tab).first(where: { role($0) == "AXButton" }) {
            _ = press(close)
        } else {
            _ = Keys.command("w")
        }
        let clean = matchedName.split(separator: "\u{2014}").first.map(String.init) ?? matchedName
        return ("Closed \(clean.trimmingCharacters(in: .whitespaces))", anchor)
    }

    static func selectTab(matching query: String) -> (message: String, anchor: CGPoint?)? {
        func bestTab(in win: AXUIElement) -> (AXUIElement, String, Int)? {
            let all = tabs(of: win)
            guard !all.isEmpty else { return nil }
            let scored = all.map { tab -> (AXUIElement, String, Int) in
                let name = tabTitle(tab)
                let s = max(Fuzzy.score(query, name), Fuzzy.score(query, tabURL(tab)))
                return (tab, name, s)
            }.sorted { $0.2 > $1.2 }
            if let top = scored.first, top.2 >= 260 { return top }
            return nil
        }

        if let win = focusedWindow(), let hit = bestTab(in: win) {
            let anchor = normalizedCenter(of: hit.0)
            _ = press(hit.0)
            let clean = hit.1.split(separator: "\u{2014}").first.map(String.init) ?? hit.1
            return ("Switched to \(clean.trimmingCharacters(in: .whitespaces))", anchor)
        }

        // Also check running browsers if another app is currently frontmost.
        let browsers = ["Brave Browser", "Safari", "Google Chrome", "Arc", "Firefox", "Microsoft Edge"]
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            let name = app.localizedName ?? ""
            guard browsers.contains(name) else { continue }
            let axApp = appElement(app.processIdentifier)
            guard let wins = attr(axApp, kAXWindowsAttribute) as? [AXUIElement] else { continue }
            for win in wins {
                if let hit = bestTab(in: win) {
                    let anchor = normalizedCenter(of: hit.0)
                    app.activate()
                    AXUIElementPerformAction(win, kAXRaiseAction as CFString)
                    _ = press(hit.0)
                    let clean = hit.1.split(separator: "\u{2014}").first.map(String.init) ?? hit.1
                    return ("Switched to \(clean.trimmingCharacters(in: .whitespaces))", anchor)
                }
            }
        }
        return nil
    }

    // MARK: - Menus

    static func menuBarItems(pid: pid_t) -> [AXUIElement] {
        guard let bar = element(attr(appElement(pid), kAXMenuBarAttribute)) else { return [] }
        return children(bar)
    }

    static func items(inMenuOf barItem: AXUIElement) -> [AXUIElement] {
        for child in children(barItem) where role(child) == "AXMenu" {
            return children(child)
        }
        return children(barItem)
    }

    /// "click Export" walks the menu bar and presses the matching item.
    /// "click the File menu" just opens the menu and leaves it up.
    static func clickMenu(_ name: String, openOnly: Bool) -> (message: String, anchor: CGPoint?)? {
        guard let app = frontApp() else { return nil }
        let pid = app.processIdentifier
        let bars = menuBarItems(pid: pid)
        guard !bars.isEmpty else { return nil }

        if openOnly {
            for bar in bars where Fuzzy.score(name, title(bar)) > 500 {
                let anchor = normalizedCenter(of: bar)
                _ = press(bar)
                return ("Opened the \(title(bar)) menu", anchor)
            }
            return nil
        }

        var best: (AXUIElement, Int)?
        for bar in bars.prefix(16) {
            if !press(bar) { continue }
            usleep(60_000)
            for item in items(inMenuOf: bar) {
                let score = Fuzzy.score(name, title(item))
                if score > (best?.1 ?? 0) { best = (item, score) }
            }
            if let best, best.1 >= 700 { break }
        }

        if let best, best.1 >= 450 {
            let anchor = normalizedCenter(of: best.0)
            _ = press(best.0)
            return ("Clicked \(title(best.0))", anchor)
        }
        Keys.escape()
        return nil
    }

    // MARK: - Gaze touch

    /// Inspects the accessibility element at a normalized screen-down gaze point
    /// and presses it when interactive (Dock icon, button, tab, link, menu).
    static func touchAt(normalizedGaze p: CGPoint) -> (message: String, anchor: CGPoint?)? {
        guard isTrustedLive(),
              let screen = NSScreen.main ?? NSScreen.screens.first,
              let primary = NSScreen.screens.first else { return nil }

        let cgX = screen.frame.minX + p.x * screen.frame.width
        let cgY = (primary.frame.height - screen.frame.maxY) + p.y * screen.frame.height
        let system = AXUIElementCreateSystemWide()

        let offsets: [(CGFloat, CGFloat)] = [
            (0, 0), (0, -16), (0, 16), (-16, 0), (16, 0), (0, -26), (0, 26)
        ]
        for (dx, dy) in offsets {
            var hit: AXUIElement?
            let err = AXUIElementCopyElementAtPosition(system, Float(cgX + dx), Float(cgY + dy), &hit)
            guard err == .success, let hit else { continue }
            if let target = interactiveAncestor(of: hit) {
                let name = title(target)
                let anchor = normalizedCenter(of: target)
                guard press(target) else { continue }
                let msg = name.isEmpty ? "Touched element" : "Touched \u{00B7} \(name)"
                return (msg, anchor)
            }
        }
        return nil
    }

    private static func interactiveAncestor(of element: AXUIElement) -> AXUIElement? {
        let clickable: Set<String> = [
            "AXDockItem", "AXButton", "AXLink", "AXMenuItem",
            "AXMenuBarItem", "AXRadioButton", "AXCheckBox", "AXTab", "AXPopUpButton"
        ]
        var cur: AXUIElement? = element
        for _ in 0..<3 {
            guard let el = cur else { break }
            if let r = role(el), clickable.contains(r) { return el }
            cur = self.element(attr(el, kAXParentAttribute))
        }
        return nil
    }
}

/// Synthetic keyboard events. Used only where there is no AX action.
enum Keys {
    @discardableResult
    static func command(_ letter: String, shift: Bool = false) -> Bool {
        guard let code = keyCode(for: letter) else { return false }
        var flags: CGEventFlags = .maskCommand
        if shift { flags.insert(.maskShift) }
        return post(code, flags: flags)
    }

    @discardableResult
    static func post(_ code: CGKeyCode, flags: CGEventFlags = []) -> Bool {
        let source = CGEventSource(stateID: .hidSystemState)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false) else {
            return false
        }
        down.flags = flags
        up.flags = flags
        down.post(tap: .cghidEventTap)
        usleep(12_000)
        up.post(tap: .cghidEventTap)
        return true
    }

    static func escape() {
        _ = post(53)
    }

    static func backspace(_ count: Int) {
        guard count > 0 else { return }
        for _ in 0..<count { _ = post(51) }
    }

    static func returnKey() {
        _ = post(36)
    }

    static func selectAll() {
        _ = post(0, flags: .maskCommand)
    }

    static func undoKeystroke() {
        _ = post(6, flags: .maskCommand)
    }

    static func reopenTab() -> Bool {
        post(17, flags: [.maskCommand, .maskShift])
    }

    static func nextTab() -> Bool {
        post(30, flags: [.maskCommand, .maskShift])
    }

    static func previousTab() -> Bool {
        post(33, flags: [.maskCommand, .maskShift])
    }

    static func keyCode(for letter: String) -> CGKeyCode? {
        switch letter.lowercased() {
        case "a": return 0
        case "w": return 13
        case "q": return 12
        case "z": return 6
        case "v": return 9
        case "c": return 8
        case "t": return 17
        case "[": return 33
        case "]": return 30
        default: return nil
        }
    }
}
