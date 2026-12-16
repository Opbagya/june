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
    /// coordinates without clamping/rejecting elements scrolled off-screen.
    private static func unclampedNormalizedCenter(of el: AXUIElement) -> CGPoint? {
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
        return CGPoint(x: nx, y: ny)
    }

    /// Returns the element's center in normalized `[0..1, 0..1]` screen-down
    /// coordinates for implicit background gaze calibration.
    static func normalizedCenter(of el: AXUIElement) -> CGPoint? {
        guard let p = unclampedNormalizedCenter(of: el),
              p.x >= 0, p.x <= 1, p.y >= 0, p.y <= 1 else { return nil }
        return p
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

    static func frontWindowFrame() -> CGRect? {
        guard let win = focusedWindow(),
              let posVal = attr(win, kAXPositionAttribute),
              let sizeVal = attr(win, kAXSizeAttribute),
              CFGetTypeID(posVal) == AXValueGetTypeID(),
              CFGetTypeID(sizeVal) == AXValueGetTypeID() else { return nil }
        var pos = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(posVal as! AXValue, .cgPoint, &pos),
              AXValueGetValue(sizeVal as! AXValue, .cgSize, &size),
              size.width > 0, size.height > 0 else { return nil }
        return CGRect(origin: pos, size: size)
    }

    static func isTextTarget() -> Bool {
        guard let r = focusedRole() else { return false }
        if r == "AXWebArea" { return false }
        let textRoles: Set<String> = [
            "AXTextField", "AXTextArea", "AXComboBox", "AXSearchField",
            "AXSecureTextField"
        ]
        if textRoles.contains(r) { return true }
        if let el = focusedElement(), attr(el, kAXSelectedTextAttribute) != nil { return true }
        return false
    }

    // MARK: - Gaze targeting

    /// Gaze coordinates are normalized top-left `[0..1]`. Accessibility and
    /// CoreGraphics want global pixels measured from the top-left of the
    /// primary display, which is exactly what this converts to.
    static func screenPoint(fromGaze p: CGPoint) -> CGPoint? {
        guard let screen = NSScreen.main ?? NSScreen.screens.first,
              let primary = NSScreen.screens.first else { return nil }
        let screenTop = primary.frame.height - screen.frame.maxY
        return CGPoint(x: screen.frame.minX + p.x * screen.frame.width,
                       y: screenTop + p.y * screen.frame.height)
    }

    static func element(atScreenPoint p: CGPoint) -> AXUIElement? {
        let system = AXUIElementCreateSystemWide()
        var found: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(p.x), Float(p.y), &found) == .success else {
            return nil
        }
        return found
    }

    static func supportsAction(_ el: AXUIElement, _ action: String) -> Bool {
        var names: CFArray?
        guard AXUIElementCopyActionNames(el, &names) == .success,
              let list = names as? [String] else { return false }
        return list.contains(action)
    }

    /// Climbs from the pixel under the gaze dot to the nearest thing a person
    /// would call a button: a Dock icon, a link, a tab, a menu item, a file.
    static func actionableAncestor(_ start: AXUIElement) -> AXUIElement? {
        let actionableRoles: Set<String> = [
            "AXButton", "AXMenuItem", "AXMenuBarItem", "AXDockItem", "AXLink",
            "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton",
            "AXDisclosureTriangle", "AXSwitch", "AXCell"
        ]
        var current: AXUIElement? = start
        var depth = 0
        while let el = current, depth < 8 {
            let r = role(el) ?? ""
            if actionableRoles.contains(r) || supportsAction(el, kAXPressAction as String) {
                return el
            }
            current = element(attr(el, kAXParentAttribute))
            depth += 1
        }
        return nil
    }

    /// "Open" — press an actionable element (Dock icon, web link, YouTube video,
    /// product card) in the frontmost app or under the gaze dot; only bring a
    /// background app forward if the gaze is on a different app.
    static func openAtGaze(_ normalized: CGPoint) -> (message: String, anchor: CGPoint?)? {
        guard let p = screenPoint(fromGaze: normalized),
              let raw = element(atScreenPoint: p) else { return nil }

        var pid: pid_t = 0
        _ = AXUIElementGetPid(raw, &pid)
        let isFrontmost = (pid == frontApp()?.processIdentifier)

        if let target = actionableAncestor(raw) {
            let r = role(target) ?? ""
            let label = title(target)
            if r == "AXDockItem" || r == "AXCell" || isFrontmost {
                if press(target) {
                    return ("Opened \(label.isEmpty ? "item" : label)",
                            normalizedCenter(of: target) ?? normalized)
                }
                if isFrontmost {
                    return click(atGaze: normalized, right: false)
                }
            }
        } else if isFrontmost {
            return click(atGaze: normalized, right: false)
        }

        guard pid != 0, let app = NSRunningApplication(processIdentifier: pid) else { return nil }
        app.activate()
        let axApp = appElement(pid)
        if let win = element(attr(axApp, kAXFocusedWindowAttribute)) {
            AXUIElementPerformAction(win, kAXRaiseAction as CFString)
        }
        return ("Opened \(app.localizedName ?? "app")",
                normalizedCenter(of: raw) ?? normalized)
    }

    private static func findWebArea(in root: AXUIElement) -> AXUIElement? {
        var queue: [(AXUIElement, Int)] = [(root, 0)]
        var head = 0
        while head < queue.count, head < 180 {
            let (el, depth) = queue[head]
            head += 1
            let r = role(el) ?? ""
            if r == "AXWebArea" { return el }
            if r == "AXTabGroup" || r == "AXToolbar" || r == "AXMenuBar" || r == "AXMenu" {
                continue
            }
            guard depth < 14 else { continue }
            for child in children(el) {
                queue.append((child, depth + 1))
            }
        }
        return nil
    }

    /// Finds the active page's primary search box (YouTube, Amazon, etc.),
    /// focuses it (scrolling it into view if needed), pastes `query`, and submits Enter.
    static func searchInActivePage(_ query: String) -> (message: String, anchor: CGPoint?)? {
        if ensureBrowserFrontmost() { usleep(90_000) }
        let win: AXUIElement? = {
            if let browser = runningBrowser() {
                let axApp = appElement(browser.processIdentifier)
                if let fw = element(attr(axApp, kAXFocusedWindowAttribute)) { return fw }
                if let wins = attr(axApp, kAXWindowsAttribute) as? [AXUIElement] {
                    return wins.first { (attr($0, kAXMinimizedAttribute) as? Bool) != true } ?? wins.first
                }
            }
            return focusedWindow()
        }()
        guard let win else { return nil }
        let webArea = findWebArea(in: win)

        func bestWebSearchField(in root: AXUIElement) -> AXUIElement? {
            let fields = findEditableFields(in: root, maxNodes: 1400, maxDepth: 32, allowOffscreen: true)
            guard !fields.isEmpty else { return nil }
            let scored = fields.map { ($0, scoreSearchField($0)) }
                .sorted { $0.1 > $1.1 }
            return scored.first?.0
        }

        var targetField: AXUIElement?
        if let webArea {
            targetField = bestWebSearchField(in: webArea)
            if targetField == nil && children(webArea).isEmpty {
                // Chromium initializes web accessibility asynchronously on first query.
                usleep(120_000)
                targetField = bestWebSearchField(in: webArea)
            }
            if targetField == nil {
                // Responsive sites sometimes hide search behind a header search button.
                let buttons = walkElements(in: webArea, maxNodes: 400, maxDepth: 16) { el in
                    let r = role(el) ?? ""
                    guard r == "AXButton" || r == "AXLink" else { return false }
                    guard let c = normalizedCenter(of: el), c.y < 0.25 else { return false }
                    let text = (title(el) + " " + (string(el, kAXHelpAttribute) ?? "")).lowercased()
                    return text.contains("search")
                }
                if let btn = buttons.first, press(btn) {
                    usleep(140_000)
                    targetField = bestWebSearchField(in: webArea)
                }
            }
        }
        if targetField == nil {
            let fallbackFields = findEditableFields(in: win, maxNodes: 350, maxDepth: 14, allowOffscreen: false)
            targetField = fallbackFields.max { scoreSearchField($0) < scoreSearchField($1) }
        }
        if let field = targetField, activateSearchField(field) {
            let anchor = normalizedCenter(of: field)
            usleep(60_000)
            Keys.selectAll()
            usleep(25_000)
            guard Keys.pasteText(query) else { return nil }
            usleep(45_000)
            Keys.returnKey()
            return ("Searched \u{201C}\(query)\u{201D}", anchor)
        }

        // YouTube fallback: `/` focuses the search bar from any scroll position.
        if let webArea,
           let url = string(webArea, "AXURL")?.lowercased(),
           url.contains("youtube.com") {
            _ = Keys.post(44)
            usleep(100_000)
            Keys.selectAll()
            usleep(25_000)
            guard Keys.pasteText(query) else { return nil }
            usleep(45_000)
            Keys.returnKey()
            return ("Searched \u{201C}\(query)\u{201D}", nil)
        }
        return nil
    }

    private static func scoreSearchField(_ el: AXUIElement) -> Double {
        let r = role(el) ?? ""
        let sr = string(el, kAXSubroleAttribute) ?? ""
        let label = (
            title(el) + " "
            + (string(el, kAXPlaceholderValueAttribute) ?? "") + " "
            + (string(el, kAXHelpAttribute) ?? "") + " "
            + (string(el, "AXIdentifier") ?? "")
        ).lowercased()
        var score = 0.0
        if r == "AXSearchField" || sr == "AXSearchField" || label.contains("search") || label.contains("query") {
            score += 1500
        } else if label.contains("find") || label.contains("ask") {
            score += 900
        }
        if r == "AXTextField" || r == "AXComboBox" { score += 250 }
        if let c = unclampedNormalizedCenter(of: el) {
            if c.y >= 0.03 && c.y <= 0.45 {
                score += 300 + (1.0 - Double(c.y)) * 220
            } else if c.y < 0.03 {
                // Scrolled above viewport (e.g. Amazon header when scrolled down).
                score += 180
            } else {
                score -= 400
            }
        }
        return score
    }

    /// Focuses the editable field under gaze, or otherwise the primary search /
    /// text box in the frontmost window so the user can dictate immediately.
    @discardableResult
    static func focusPrimaryTextField(nearGaze normalized: CGPoint?) -> Bool {
        let editableRoles: Set<String> = [
            "AXTextField", "AXSearchField", "AXComboBox", "AXTextArea"
        ]
        if let normalized, let p = screenPoint(fromGaze: normalized),
           var cur = element(atScreenPoint: p) {
            for _ in 0..<6 {
                if editableRoles.contains(role(cur) ?? "") {
                    return activateField(cur)
                }
                guard let parent = element(attr(cur, kAXParentAttribute)) else { break }
                cur = parent
            }
        }

        guard let win = focusedWindow() else { return false }
        let webArea = findWebArea(in: win)
        let searchRoot = webArea ?? win
        var fields = findEditableFields(in: searchRoot, maxNodes: 800, maxDepth: 28)
        if fields.isEmpty, webArea != nil {
            fields = findEditableFields(in: win, maxNodes: 300, maxDepth: 14)
        }
        guard !fields.isEmpty else { return false }

        let best = fields.max { a, b in
            scoreField(a, gaze: normalized) < scoreField(b, gaze: normalized)
        } ?? fields[0]
        return activateField(best)
    }

    private static func findEditableFields(in root: AXUIElement,
                                           maxNodes: Int,
                                           maxDepth: Int,
                                           allowOffscreen: Bool = false) -> [AXUIElement] {
        let editableRoles: Set<String> = [
            "AXTextField", "AXSearchField", "AXComboBox", "AXTextArea"
        ]
        return walkElements(in: root, maxNodes: maxNodes, maxDepth: maxDepth) { el in
            let r = role(el) ?? ""
            let sr = string(el, kAXSubroleAttribute) ?? ""
            guard editableRoles.contains(r) || sr == "AXSearchField" else { return false }
            guard let sizeVal = attr(el, kAXSizeAttribute),
                  CFGetTypeID(sizeVal) == AXValueGetTypeID() else { return false }
            var size = CGSize.zero
            guard AXValueGetValue(sizeVal as! AXValue, .cgSize, &size),
                  size.width >= 40, size.height >= 16 else { return false }
            if allowOffscreen {
                // Keep horizontally-on-page inputs even when scrolled vertically off-screen,
                // while filtering out off-canvas hidden drawers (nx < 0 or nx > 1).
                guard let center = unclampedNormalizedCenter(of: el) else { return false }
                return center.x >= 0 && center.x <= 1
            }
            guard let center = normalizedCenter(of: el) else { return false }
            return center.y >= 0.03 && center.y <= 0.95
        }
    }

    private static func scoreField(_ el: AXUIElement, gaze: CGPoint?) -> Double {
        let r = role(el) ?? ""
        let label = (title(el) + " " + (string(el, kAXPlaceholderValueAttribute) ?? "")).lowercased()
        var score = 0.0
        if r == "AXSearchField" || label.contains("search") { score += 1000 }
        if r == "AXTextField" || r == "AXComboBox" { score += 200 }
        if let c = normalizedCenter(of: el) {
            // Prefer top/header search bars over footer inputs.
            score += (1.0 - Double(c.y)) * 120
            if let g = gaze {
                score -= hypot(Double(c.x - g.x), Double(c.y - g.y)) * 180
            }
        }
        return score
    }

    private static func activateSearchField(_ el: AXUIElement) -> Bool {
        let initial = unclampedNormalizedCenter(of: el)
        if initial == nil || initial!.y < 0.11 || initial!.y > 0.95 {
            _ = AXUIElementPerformAction(el, "AXScrollToVisible" as CFString)
            usleep(140_000)
        }
        _ = AXUIElementSetAttributeValue(el, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        if let center = normalizedCenter(of: el), center.y >= 0.11 && center.y <= 0.96 {
            _ = click(atGaze: center, right: false)
            return true
        }
        return press(el) || (attr(el, kAXFocusedAttribute) as? Bool) == true
    }

    private static func activateField(_ el: AXUIElement) -> Bool {
        _ = AXUIElementSetAttributeValue(el, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        if let center = normalizedCenter(of: el) {
            _ = click(atGaze: center, right: false)
            return true
        }
        return press(el)
    }

    private static func walkElements(in root: AXUIElement,
                                     maxNodes: Int,
                                     maxDepth: Int,
                                     matching predicate: (AXUIElement) -> Bool) -> [AXUIElement] {
        var matches: [AXUIElement] = []
        var queue: [(AXUIElement, Int)] = [(root, 0)]
        var head = 0
        while head < queue.count, head < maxNodes {
            let (el, depth) = queue[head]
            head += 1
            if predicate(el) { matches.append(el) }
            guard depth < maxDepth else { continue }
            for child in children(el) {
                queue.append((child, depth + 1))
            }
        }
        return matches
    }

    /// "Okay" / "press" — prefer the element's own Press action (does not move
    /// the pointer), and fall back to a real click when the surface is custom.
    static func pressAtGaze(_ normalized: CGPoint) -> (message: String, anchor: CGPoint?)? {
        guard let p = screenPoint(fromGaze: normalized),
              let raw = element(atScreenPoint: p),
              let target = actionableAncestor(raw) else { return nil }
        let label = title(target)
        if press(target) {
            return (label.isEmpty ? "Pressed" : "Pressed \(label)",
                    normalizedCenter(of: target) ?? normalized)
        }
        return click(atGaze: normalized, right: false)
    }

    /// "Click" / "right click" — moves the real pointer to the gaze point and
    /// posts a standard HID click event so video players (e.g. YouTube) and
    /// custom web controls react identically to a physical mouse click.
    static func click(atGaze normalized: CGPoint, right: Bool) -> (message: String, anchor: CGPoint?)? {
        guard let p = screenPoint(fromGaze: normalized) else { return nil }
        let source = CGEventSource(stateID: .hidSystemState)
        CGWarpMouseCursorPosition(p)
        if let move = CGEvent(mouseEventSource: source, mouseType: .mouseMoved,
                              mouseCursorPosition: p, mouseButton: .left) {
            move.post(tap: .cghidEventTap)
        }
        usleep(12_000)

        let button: CGMouseButton = right ? .right : .left
        let downType: CGEventType = right ? .rightMouseDown : .leftMouseDown
        let upType: CGEventType = right ? .rightMouseUp : .leftMouseUp
        guard let down = CGEvent(mouseEventSource: source, mouseType: downType,
                                 mouseCursorPosition: p, mouseButton: button),
              let up = CGEvent(mouseEventSource: source, mouseType: upType,
                               mouseCursorPosition: p, mouseButton: button) else {
            return nil
        }
        down.setIntegerValueField(.mouseEventClickState, value: 1)
        up.setIntegerValueField(.mouseEventClickState, value: 1)
        down.post(tap: .cghidEventTap)
        usleep(22_000)
        up.post(tap: .cghidEventTap)

        var label = ""
        if let target = element(atScreenPoint: p).flatMap(actionableAncestor) {
            let t = title(target)
            if !t.isEmpty { label = " \(t)" }
        }
        return (right ? "Right-clicked\(label)" : "Clicked\(label)", normalized)
    }

    /// Un-minimizes (when all windows are minimized) and raises an app's window
    /// so bringing a background app forward always surfaces a visible window.
    static func raiseApp(pid: pid_t) {
        let axApp = appElement(pid)
        guard let wins = attr(axApp, kAXWindowsAttribute) as? [AXUIElement], !wins.isEmpty else {
            return
        }
        let open = wins.first { (attr($0, kAXMinimizedAttribute) as? Bool) != true }
        let target = open ?? wins[0]
        if open == nil {
            _ = AXUIElementSetAttributeValue(target, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        }
        _ = AXUIElementPerformAction(target, kAXRaiseAction as CFString)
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

        guard let winner = bestWindow(matching: query) else { return nil }
        if let win = winner.window, let hit = minimize(win, label: winner.title) {
            return hit
        }
        if winner.app.hide() {
            return ("Hid \(winner.title)", nil)
        }
        return nil
    }

    /// "Close Settings" should close the Settings window, not quit the app.
    /// Quitting stays available through the separate "quit" command.
    static func closeWindow(matching query: String) -> (message: String, anchor: CGPoint?)? {
        guard let winner = bestWindow(matching: query), let win = winner.window else { return nil }
        if let button = element(attr(win, kAXCloseButtonAttribute)) {
            let anchor = normalizedCenter(of: button)
            if press(button) { return ("Closed \(winner.title)", anchor) }
        }
        winner.app.activate()
        usleep(60_000)
        if Keys.command("w") { return ("Closed \(winner.title)", nil) }
        return nil
    }

    /// Shared scorer: running regular apps, watching their window titles too,
    /// with a context boost for apps that have a real window on screen.
    private static func bestWindow(matching query: String)
        -> (app: NSRunningApplication, window: AXUIElement?, title: String, score: Int)? {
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
        return (winner.app, winner.win, winner.title, winner.score)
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

    private static let browserNames: Set<String> = [
        "Brave Browser", "Safari", "Google Chrome", "Arc", "Firefox",
        "Microsoft Edge", "Chromium", "Opera", "Vivaldi"
    ]
    private static let tabLock = NSLock()
    private static var currentTabRef: (pid: pid_t, url: String, title: String)?
    private static var previousTabRef: (pid: pid_t, url: String, title: String)?
    private static var lastTabSampleAt: TimeInterval = 0
    private static var isSamplingTab = false

    static func runningBrowser() -> NSRunningApplication? {
        if let front = frontApp(), browserNames.contains(front.localizedName ?? "") {
            return front
        }
        let browsers = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && browserNames.contains($0.localizedName ?? "")
        }
        return browsers.first(where: { !$0.isHidden }) ?? browsers.first
    }

    @discardableResult
    static func ensureBrowserFrontmost() -> Bool {
        if let front = frontApp(), browserNames.contains(front.localizedName ?? "") {
            return false
        }
        guard let browser = runningBrowser() else { return false }
        if browser.isHidden { browser.unhide() }
        _ = AXUIElementSetAttributeValue(appElement(browser.processIdentifier),
                                         kAXFrontmostAttribute as CFString,
                                         kCFBooleanTrue)
        browser.activate()
        raiseApp(pid: browser.processIdentifier)
        let deadline = Date().addingTimeInterval(0.25)
        while Date() < deadline {
            if frontApp()?.processIdentifier == browser.processIdentifier { return true }
            usleep(15_000)
        }
        if let url = browser.bundleURL {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(at: url, configuration: config, completionHandler: nil)
            let fallbackDeadline = Date().addingTimeInterval(0.35)
            while Date() < fallbackDeadline {
                if frontApp()?.processIdentifier == browser.processIdentifier { break }
                usleep(15_000)
            }
        }
        return true
    }

    static func openNewTabInBrowser() -> Bool {
        guard let browser = runningBrowser() else { return false }
        _ = ensureBrowserFrontmost()
        guard let front = frontApp(), browserNames.contains(front.localizedName ?? "") else {
            // Try File -> New Tab directly on the browser's AX menu bar if focus hasn't settled.
            let bars = menuBarItems(pid: browser.processIdentifier)
            for bar in bars where title(bar).lowercased() == "file" {
                if press(bar) {
                    usleep(60_000)
                    if let newTabItem = items(inMenuOf: bar).first(where: { title($0).lowercased() == "new tab" }) {
                        return press(newTabItem)
                    }
                    Keys.escape()
                }
            }
            return false
        }
        recordActiveTabIfNeeded(force: true)
        return Keys.command("t")
    }

    static func recordActiveTabIfNeeded(force: Bool = false) {
        let now = Date().timeIntervalSinceReferenceDate
        tabLock.lock()
        let skip = (!force && now - lastTabSampleAt < 1.0) || isSamplingTab
        if !skip {
            isSamplingTab = true
            lastTabSampleAt = now
        }
        tabLock.unlock()
        guard !skip else { return }
        defer {
            tabLock.lock()
            isSamplingTab = false
            tabLock.unlock()
        }
        guard let front = frontApp(), browserNames.contains(front.localizedName ?? ""),
              let win = element(attr(appElement(front.processIdentifier), kAXFocusedWindowAttribute)),
              let selected = tabs(of: win).first(where: isSelected) else {
            return
        }
        let url = tabURL(selected)
        let t = tabTitle(selected)
        guard !url.isEmpty || !t.isEmpty else { return }
        let next = (pid: front.processIdentifier, url: url, title: t)
        tabLock.lock()
        if let cur = currentTabRef {
            if !(cur.pid == next.pid && cur.url == next.url && cur.title == next.title) {
                previousTabRef = cur
                currentTabRef = next
            }
        } else {
            currentTabRef = next
        }
        tabLock.unlock()
    }

    static func selectPreviousTab() -> (message: String, anchor: CGPoint?)? {
        recordActiveTabIfNeeded(force: true)
        tabLock.lock()
        let targetRef = previousTabRef
        tabLock.unlock()
        guard let targetRef else { return nil }
        let candidateApps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && browserNames.contains($0.localizedName ?? "")
        }
        for app in candidateApps where app.processIdentifier == targetRef.pid {
            let axApp = appElement(app.processIdentifier)
            guard let wins = attr(axApp, kAXWindowsAttribute) as? [AXUIElement] else { continue }
            for win in wins {
                let all = tabs(of: win)
                let match = all.first { tab in
                    guard !isSelected(tab) else { return false }
                    if !targetRef.url.isEmpty && tabURL(tab) == targetRef.url { return true }
                    return !targetRef.title.isEmpty && tabTitle(tab) == targetRef.title
                }
                if let match {
                    let anchor = normalizedCenter(of: match)
                    if frontApp()?.processIdentifier != app.processIdentifier {
                        if app.isHidden { app.unhide() }
                        app.activate()
                        AXUIElementPerformAction(win, kAXRaiseAction as CFString)
                    }
                    _ = press(match)
                    tabLock.lock()
                    let prev = currentTabRef
                    currentTabRef = targetRef
                    previousTabRef = prev
                    tabLock.unlock()
                    let clean = targetRef.title.split(separator: "\u{2014}").first.map(String.init) ?? targetRef.title
                    return ("Switched to \(clean.trimmingCharacters(in: .whitespaces))", anchor)
                }
            }
        }
        return nil
    }

    static func selectTab(matching query: String) -> (message: String, anchor: CGPoint?)? {
        recordActiveTabIfNeeded(force: true)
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
            let pid = frontApp()?.processIdentifier ?? 0
            let nextRef = (pid: pid, url: tabURL(hit.0), title: hit.1)
            let anchor = normalizedCenter(of: hit.0)
            _ = press(hit.0)
            tabLock.lock()
            if let cur = currentTabRef, !(cur.pid == nextRef.pid && cur.url == nextRef.url && cur.title == nextRef.title) {
                previousTabRef = cur
            }
            currentTabRef = nextRef
            tabLock.unlock()
            let clean = hit.1.split(separator: "\u{2014}").first.map(String.init) ?? hit.1
            return ("Switched to \(clean.trimmingCharacters(in: .whitespaces))", anchor)
        }

        // Also check running browsers if another app is currently frontmost.
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            let name = app.localizedName ?? ""
            guard browserNames.contains(name) else { continue }
            let axApp = appElement(app.processIdentifier)
            guard let wins = attr(axApp, kAXWindowsAttribute) as? [AXUIElement] else { continue }
            for win in wins {
                if let hit = bestTab(in: win) {
                    let nextRef = (pid: app.processIdentifier, url: tabURL(hit.0), title: hit.1)
                    let anchor = normalizedCenter(of: hit.0)
                    app.activate()
                    AXUIElementPerformAction(win, kAXRaiseAction as CFString)
                    _ = press(hit.0)
                    tabLock.lock()
                    if let cur = currentTabRef, !(cur.pid == nextRef.pid && cur.url == nextRef.url && cur.title == nextRef.title) {
                        previousTabRef = cur
                    }
                    currentTabRef = nextRef
                    tabLock.unlock()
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
}

/// Synthetic keyboard events. Used only where there is no AX action.
enum Keys {
    @discardableResult
    static func pasteText(_ text: String) -> Bool {
        let pb = NSPasteboard.general
        let previous = pb.string(forType: .string)
        pb.clearContents()
        pb.setString(text, forType: .string)
        let ok = command("v")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
            guard pb.string(forType: .string) == text else { return }
            pb.clearContents()
            if let previous { pb.setString(previous, forType: .string) }
        }
        return ok
    }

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

    static func tab(shift: Bool = false) {
        _ = post(48, flags: shift ? .maskShift : [])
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
        case "r": return 15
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
