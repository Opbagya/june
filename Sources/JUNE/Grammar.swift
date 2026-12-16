import Foundation

enum Intent {
    case openApp(String)
    case openAtGaze
    case search(String)
    case pressAtGaze
    case clickAtGaze
    case rightClickAtGaze
    case history(forward: Bool)
    case quitApp(String)
    case minimize(String?)
    case closeWindow
    case closeTab(String?)
    case closeAppOrTab(String)
    case clickMenu(String, openOnly: Bool)
    case brightnessBy(Double)
    case brightnessTo(Double)
    case volumeBy(Double)
    case volumeTo(Double)
    case adjust(Double)
    case mute(Bool)
    case newTab
    case refreshTab
    case previousTab
    case switchTab(Bool)
    case switchToTab(String)
    case undo
    case lock
    case recenterGaze
    case recalibrate
    case unknown
}

/// A closed grammar. No language model: the command set is matched, not inferred.
enum Grammar {

    static let verbs: Set<String> = [
        "open", "launch", "start", "bring", "focus", "activate", "go", "back", "forward", "play",
        "search",
        "quit", "close", "end", "click", "show", "hide",
        "minimise", "minimize",
        "brighter", "darker", "dim", "louder", "quieter", "softer", "mute", "unmute",
        "increase", "raise", "boost", "reduce", "decrease", "lower",
        "new", "next", "previous", "switch",
        "stop", "undo", "lock", "recenter", "recentre", "recalibrate", "calibrate",
        "refresh", "reload",
        "volume", "brightness", "turn", "more", "less"
    ]

    /// True when the raw utterance explicitly addresses JUNE ("Hey JUNE ...", "JUNE ...").
    static func hasWakeWord(_ raw: String) -> Bool {
        var s = raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        while let first = s.first, ",.!? ".contains(first) { s.removeFirst() }
        for wake in ["hey june", "hi june", "ok june", "okay june", "june"] {
            if s == wake { return true }
            if s.hasPrefix(wake), let next = s.dropFirst(wake.count).first,
               " ,.!?:;".contains(next) {
                return true
            }
        }
        return false
    }

    /// Lower-cased, wake-word & polite filler stripped, punctuation removed.
    static func normalize(_ raw: String) -> String {
        var s = raw.lowercased()
        s = s.replacingOccurrences(of: "\u{2019}", with: "'")
        for wake in ["hey june", "hi june", "ok june", "okay june", "june,"] where s.hasPrefix(wake) {
            s.removeFirst(wake.count)
        }
        if s.hasPrefix("june ") { s.removeFirst(5) }
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)

        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " '-,."))
        s = String(s.unicodeScalars.filter { allowed.contains($0) })
        s = s.replacingOccurrences(of: ",", with: " ")
        s = s.replacingOccurrences(of: ".", with: " ")
        while s.contains("  ") { s = s.replacingOccurrences(of: "  ", with: " ") }
        s = s.trimmingCharacters(in: .whitespaces)

        // Strip natural conversational lead-ins so "can you open the dustbin"
        // and "please open Brave Browser" resolve just like "open ...".
        let leadIns = [
            "can you ", "could you ", "would you ", "will you ",
            "please ", "just ", "go ahead and ", "go ahead ",
            "do a ", "make a ", "perform a ",
            "i want to ", "i would like to ", "i'd like to ",
            "let's ", "lets ", "help me ", "kindly ", "now "
        ]
        var stripped = true
        while stripped {
            stripped = false
            for prefix in leadIns where s.hasPrefix(prefix) {
                s.removeFirst(prefix.count)
                s = s.trimmingCharacters(in: .whitespaces)
                stripped = true
                break
            }
        }

        if !s.hasPrefix("type ") {
            for suffix in [" please", " for me", " right now"] where s.hasSuffix(suffix) {
                s.removeLast(suffix.count)
                s = s.trimmingCharacters(in: .whitespaces)
            }
        }
        return s.trimmingCharacters(in: .whitespaces)
    }

    static func cleanTarget(_ raw: String) -> String {
        var t = raw.trimmingCharacters(in: .whitespaces)
        for prefix in ["the ", "a ", "an ", "my "] where t.hasPrefix(prefix) {
            t.removeFirst(prefix.count)
            t = t.trimmingCharacters(in: .whitespaces)
        }
        t = t.replacingOccurrences(of: " the ", with: " ")
            .replacingOccurrences(of: " a ", with: " ")
            .trimmingCharacters(in: .whitespaces)
        if t != "app store" {
            for suffix in [" application", " app", " folder"] where t.hasSuffix(suffix) && t.count > suffix.count {
                t.removeLast(suffix.count)
                t = t.trimmingCharacters(in: .whitespaces)
            }
        }
        return t
    }

    static func isVerbFirst(_ normalized: String) -> Bool {
        guard let first = normalized.split(separator: " ").first else { return false }
        return verbs.contains(String(first))
    }

    /// True when the user appears mid-phrase (e.g. "close the", "open", "switch to"),
    /// so the speech endpointer waits longer instead of cutting off the sentence.
    static func isLikelyIncomplete(_ raw: String) -> Bool {
        let s = normalize(raw)
        guard !s.isEmpty else { return false }
        let words = s.split(separator: " ").map(String.init)
        guard let first = words.first, let last = words.last else { return false }

        let bareVerbs: Set<String> = [
            "open", "launch", "start", "bring", "focus", "activate", "go", "quit", "close", "end",
            "search",
            "left", "right", "show", "minimize", "minimise", "switch", "increase",
            "reduce", "decrease", "lower", "raise", "turn", "can", "could", "please"
        ]
        if words.count == 1 && bareVerbs.contains(first) { return true }
        if s == "left mouse" || s == "right mouse" { return true }

        let danglingEndings: Set<String> = [
            "the", "a", "an", "to", "my", "this", "that", "current", "active",
            "for", "of", "in", "on", "with", "into"
        ]
        if danglingEndings.contains(last) { return true }
        if isVerbFirst(s) && parse(raw) == nil { return true }
        return false
    }

    /// Returns `false` for a standalone left-click prefix ("left", "left mouse")
    /// or `true` for a standalone right-click prefix ("right", "right mouse")
    /// when STT pauses between the side word and "click".
    static func pendingClickSide(for raw: String) -> Bool? {
        let s = normalize(raw)
        if s == "left" || s == "left mouse" { return false }
        if s == "right" || s == "right mouse" { return true }
        return nil
    }

    /// Returns nil for "not a command", so the caller can ignore it.
    static func parse(_ raw: String) -> Intent? {
        let s = normalize(raw)
        guard !s.isEmpty else { return nil }
        let words = s.split(separator: " ").map(String.init)
        guard let first = words.first else { return nil }

        func rest(_ n: Int) -> String {
            words.dropFirst(n).joined(separator: " ")
        }

        // "leave YouTube alone, end the LinkedIn tab" — act on the second clause.
        if let end = words.firstIndex(of: "end") {
            let tail = words[end...].joined(separator: " ")
            if tail.contains("tab") {
                return .closeTab(tabName(Array(words[(end + 1)...])))
            }
        }

        // Pointer commands act where the gaze dot is.
        if s == "right click" || s == "right-click" || s == "secondary click"
            || s == "right mouse click" || s == "mouse right click"
            || s.hasPrefix("right click ") || s.hasPrefix("right-click ") || s.hasPrefix("right mouse click ") {
            return .rightClickAtGaze
        }
        if s == "left click" || s == "left-click" || s == "primary click"
            || s == "left mouse click" || s == "mouse left click" || s == "mouse click"
            || s.hasPrefix("left click ") || s.hasPrefix("left-click ")
            || s.hasPrefix("left mouse click ") || s.hasPrefix("mouse click ") {
            return .clickAtGaze
        }
        if ["go back", "back", "previous page", "page back", "last page",
            "go to previous page", "go to the previous page", "go previous page",
            "go back a page", "go back one page", "go back to previous page",
            "go back to the previous page"].contains(s) {
            return .history(forward: false)
        }
        if ["go forward", "forward", "next page", "page forward",
            "go to next page", "go to the next page", "go next page",
            "go forward a page"].contains(s) {
            return .history(forward: true)
        }
        if ["previous tab", "the previous tab", "last tab", "the last tab"].contains(s) {
            return .previousTab
        }
        if s == "left tab" || s == "the left tab" || s == "tab on the left" || s == "tab on left" {
            return .switchTab(false)
        }
        if s == "right tab" || s == "the right tab" || s == "tab on the right" || s == "tab on right" {
            return .switchTab(true)
        }

        // Continuous adjustment: "more", "a bit less", "turn it up".
        if let delta = adjustment(s) { return .adjust(delta) }

        switch first {
        case "open", "launch", "bring", "focus", "activate":
            var rawTarget = rest(1)
            if first == "bring", rawTarget.hasPrefix("up ") {
                rawTarget = String(rawTarget.dropFirst(3))
            }
            if first == "open" || first == "launch" {
                if s.hasSuffix(" tab") || s.contains("new tab") || s.contains("new tap") {
                    if let name = tabName(Array(words.dropFirst())) {
                        if name == "left" { return .switchTab(false) }
                        if name == "right" { return .switchTab(true) }
                        if ["previous", "last", "back"].contains(name) { return .previousTab }
                        if !["new", "new tap", "blank", "another", "empty"].contains(name) {
                            return .switchToTab(name)
                        }
                    }
                    return .newTab
                }
            }
            let target = cleanTarget(rawTarget)
            if target.isEmpty { return (first == "open" || first == "launch") ? .openAtGaze : nil }
            if (first == "open" || first == "launch"),
               ["it", "this", "that", "here", "there", "product", "this product",
                "video", "this video", "link", "this link", "page"].contains(target) {
                return .openAtGaze
            }
            return .openApp(target)

        case "play":
            let target = cleanTarget(rest(1))
            if target.isEmpty || ["it", "this", "that", "here", "there", "video",
                                  "this video", "that video"].contains(target) {
                return .openAtGaze
            }
            return nil

        case "search":
            if let q = extractSearchQuery(from: raw) { return .search(q) }
            return nil

        case "go":
            let rawTarget = rest(1)
            if rawTarget == "back" || rawTarget.hasPrefix("back ") { return .history(forward: false) }
            if rawTarget == "forward" || rawTarget.hasPrefix("forward ") { return .history(forward: true) }
            let trimmed = rawTarget.hasPrefix("to ") ? String(rawTarget.dropFirst(3)) : rawTarget
            if ["previous page", "the previous page", "last page", "the last page"].contains(trimmed) {
                return .history(forward: false)
            }
            if ["next page", "the next page"].contains(trimmed) {
                return .history(forward: true)
            }
            if trimmed.hasSuffix(" tab"), let name = tabName(Array(words.dropFirst(rawTarget.hasPrefix("to ") ? 2 : 1))) {
                if name == "left" { return .switchTab(false) }
                if name == "right" { return .switchTab(true) }
                if ["previous", "last", "back"].contains(name) { return .previousTab }
                return .switchToTab(name)
            }
            let target = cleanTarget(trimmed)
            if target.isEmpty { return nil }
            return .openApp(target)

        case "quit":
            let target = cleanTarget(rest(1))
            guard !target.isEmpty else { return nil }
            return .quitApp(target)

        case "minimise", "minimize", "hide":
            let raw = rest(1)
            let target = cleanTarget(raw)
            if target.isEmpty || target == "window" || target == "this" || target == "this window" {
                return .minimize(nil)
            }
            return .minimize(target)

        case "close":
            let target = rest(1)
            if target.isEmpty || target == "window" || target == "this window"
                || target == "the window" || target == "this" {
                return .closeWindow
            }
            if target == "tab" || target == "this tab" || target == "the tab"
                || target == "current tab" || target == "the current tab"
                || target == "active tab" || target == "the active tab" {
                return .closeTab(nil)
            }
            if target.hasSuffix("tab") {
                return .closeTab(tabName(Array(words.dropFirst())))
            }
            if target.hasSuffix("window") { return .closeWindow }
            return .closeAppOrTab(cleanTarget(target))

        case "click":
            let target = rest(1)
            let cleaned = cleanTarget(target)
            if cleaned.isEmpty { return target.isEmpty ? .clickAtGaze : nil }
            if ["it", "this", "that", "here", "there", "now", "once",
                "on it", "on this", "on that"].contains(cleaned) {
                return .clickAtGaze
            }
            let openOnly = target.hasSuffix(" menu")
            var name = openOnly ? String(target.dropLast(5)) : target
            name = cleanTarget(name)
            return .clickMenu(name, openOnly: openOnly)

        case "okay", "ok", "press", "tap", "select":
            let target = cleanTarget(rest(1))
            if target.isEmpty || ["it", "this", "that", "here", "there",
                                  "button", "this button", "that button"].contains(target) {
                return .pressAtGaze
            }
            return nil

        case "show":
            let target = rest(1)
            if target.hasSuffix("menu") {
                return .clickMenu(cleanTarget(String(target.dropLast(4))), openOnly: true)
            }
            if target.hasSuffix(" tab"), let name = tabName(Array(words.dropFirst())) {
                return .switchToTab(name)
            }
            let cleaned = cleanTarget(target)
            if !cleaned.isEmpty { return .openApp(cleaned) }
            return nil

        case "brightness":
            if s.contains("up") || s.contains("increase") || s.contains("more") { return .brightnessBy(0.05) }
            if s.contains("down") || s.contains("reduce") || s.contains("decrease") || s.contains("lower") || s.contains("less") {
                return .brightnessBy(-0.05)
            }
            if let n = number(in: s) { return .brightnessTo(Double(n) / 100.0) }
            return nil

        case "brighter":
            if let n = number(in: s) { return .brightnessBy(Double(n) / 100.0) }
            return .brightnessBy(0.05)

        case "darker", "dim":
            if let n = number(in: s) { return .brightnessBy(-Double(n) / 100.0) }
            return .brightnessBy(-0.05)

        case "louder":
            if let n = number(in: s) { return .volumeBy(Double(n) / 100.0) }
            return .volumeBy(0.05)

        case "quieter", "softer":
            if let n = number(in: s) { return .volumeBy(-Double(n) / 100.0) }
            return .volumeBy(-0.05)

        case "increase", "raise", "boost":
            let step = number(in: s).map { Double($0) / 100.0 } ?? 0.05
            if s.contains("bright") || s.contains("screen") { return .brightnessBy(step) }
            if s.contains("vol") || s.contains("sound") || s.contains("audio") { return .volumeBy(step) }
            if words.count <= 2 { return .adjust(step) }
            return nil

        case "reduce", "decrease", "lower":
            let step = number(in: s).map { Double($0) / 100.0 } ?? 0.05
            if s.contains("bright") || s.contains("screen") { return .brightnessBy(-step) }
            if s.contains("vol") || s.contains("sound") || s.contains("audio") { return .volumeBy(-step) }
            if words.count <= 2 { return .adjust(-step) }
            return nil

        case "volume":
            if s.contains("unmute") { return .mute(false) }
            if s.contains("mute") { return .mute(true) }
            if s.contains("up") || s.contains("increase") || s.contains("more") { return .volumeBy(0.05) }
            if s.contains("down") || s.contains("reduce") || s.contains("decrease") || s.contains("lower") || s.contains("less") {
                return .volumeBy(-0.05)
            }
            if let n = number(in: s) { return .volumeTo(Double(n) / 100.0) }
            return nil

        case "turn":
            if s.contains("unmute") || s.contains("sound on") { return .mute(false) }
            if s.contains("mute") || s.contains("sound off") { return .mute(true) }
            if s.contains("bright") { return .brightnessBy(s.contains("down") || s.contains("low") ? -0.05 : 0.05) }
            if s.contains("vol") { return .volumeBy(s.contains("down") || s.contains("low") ? -0.05 : 0.05) }
            if s.contains("up") { return .adjust(0.05) }
            if s.contains("down") { return .adjust(-0.05) }
            return nil

        case "mute":
            return .mute(true)
        case "unmute":
            return .mute(false)

        case "new":
            if rest(1).contains("tab") { return .newTab }
            return nil

        case "refresh", "reload":
            let r = cleanTarget(rest(1))
            if r.isEmpty || ["tab", "page", "this", "this tab", "this page",
                             "current tab", "current page", "screen", "window", "browser"].contains(r) {
                return .refreshTab
            }
            return nil

        case "next":
            if rest(1).contains("tab") { return .switchTab(true) }
            return nil

        case "previous", "last":
            let r = rest(1)
            if r.contains("tab") { return .previousTab }
            if r.contains("page") { return .history(forward: false) }
            return nil

        case "switch":
            let r = rest(1)
            if r.contains("previous") || r.contains("back") || r.contains("last") { return .previousTab }
            if r.contains("left") { return .switchTab(false) }
            if r == "tab" || r == "tabs" || r == "next tab" || r == "to next tab" || r.contains("right") {
                return .switchTab(true)
            }
            if r.hasSuffix(" tab"), let name = tabName(Array(words.dropFirst(r.hasPrefix("to ") ? 2 : 1))) {
                return .switchToTab(name)
            }
            let trimmed = r.hasPrefix("to ") ? String(r.dropFirst(3)) : r
            let target = cleanTarget(trimmed)
            if !target.isEmpty { return .openApp(target) }
            return nil

        case "start":
            let r = rest(1)
            if r == "calibration" || r == "calibrating" || r == "recalibration" { return .recalibrate }
            let target = cleanTarget(r)
            if !target.isEmpty { return .openApp(target) }
            return nil

        case "undo":
            return .undo

        case "lock":
            if s.contains("screen") || words.count == 1 { return .lock }
            return nil

        case "recenter", "recentre":
            return .recenterGaze

        case "recalibrate", "calibrate":
            let r = rest(1)
            if r.isEmpty || ["gaze", "eyes", "my eyes", "eye tracking", "tracking", "cursor", "pointer", "now", "screen"].contains(r)
                || s.contains("position") || s.contains("current") || s.contains("eye") {
                return .recalibrate
            }
            return nil

        default:
            // Common fast actions even if word order shifted ("brightness down", "volume up").
            if words.count <= 5 {
                if s.contains("brightness") {
                    if s.contains("down") || s.contains("reduce") || s.contains("less") || s.contains("low") || s.contains("dim") {
                        return .brightnessBy(-0.05)
                    }
                    if s.contains("up") || s.contains("increase") || s.contains("more") || s.contains("high") {
                        return .brightnessBy(0.05)
                    }
                }
                if s.contains("volume") || s.contains("sound") {
                    if s.contains("down") || s.contains("reduce") || s.contains("less") || s.contains("low") {
                        return .volumeBy(-0.05)
                    }
                    if s.contains("up") || s.contains("increase") || s.contains("more") || s.contains("high") {
                        return .volumeBy(0.05)
                    }
                }
            }
            return nil
        }
    }

    // MARK: - Helpers

    private static func extractSearchQuery(from raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = s.last, ".!?,".contains(last) { s.removeLast() }
        let lowerPrefixStrips = ["hey june", "hi june", "ok june", "okay june", "june"]
        for p in lowerPrefixStrips where s.lowercased().hasPrefix(p) {
            let after = s.dropFirst(p.count)
            if after.isEmpty || ",. ".contains(after.first!) {
                s = String(after).trimmingCharacters(in: CharacterSet(charactersIn: " ,."))
                break
            }
        }
        let leadIns = [
            "can you ", "could you ", "would you ", "will you ",
            "please ", "just ", "go ahead and ", "go ahead ", "now "
        ]
        var stripped = true
        while stripped {
            stripped = false
            for prefix in leadIns where s.lowercased().hasPrefix(prefix) {
                s = String(s.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                stripped = true
                break
            }
        }
        guard s.lowercased().hasPrefix("search") else { return nil }
        let afterSearch = s.dropFirst(6)
        guard let firstChar = afterSearch.first, " ,.:-".contains(firstChar) else { return nil }
        var q = String(afterSearch).trimmingCharacters(in: CharacterSet(charactersIn: " ,.:-"))
        for prep in ["for ", "about "] where q.lowercased().hasPrefix(prep) {
            q = String(q.dropFirst(prep.count)).trimmingCharacters(in: .whitespaces)
            break
        }
        for tail in [" please", " for me", " right now"] where q.lowercased().hasSuffix(tail) {
            q = String(q.dropLast(tail.count)).trimmingCharacters(in: .whitespaces)
        }
        return q.isEmpty ? nil : q
    }

    private static func tabName(_ words: [String]) -> String? {
        var parts = words
        parts.removeAll {
            ["the", "a", "this", "that", "current", "active", "focused", "tab", "please"].contains($0)
        }
        let name = parts.joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : name
    }

    private static func adjustment(_ s: String) -> Double? {
        let large = ["a lot more", "much more", "a lot less", "much less"]
        let small = ["a bit more", "a little more", "a touch more", "slightly more",
                     "a bit less", "a little less", "a touch less", "slightly less"]

        if large.contains(where: s.contains) {
            return s.contains("less") ? -0.25 : 0.25
        }
        if small.contains(where: s.contains) {
            return s.contains("less") ? -0.05 : 0.05
        }
        if s == "more" || s == "turn it up" { return 0.05 }
        if s == "less" || s == "turn it down" { return -0.05 }
        return nil
    }

    private static func number(in s: String) -> Int? {
        for token in s.split(separator: " ") {
            if let n = Int(token) { return max(0, min(100, n)) }
        }
        let words: [(String, Int)] = [
            ("zero", 0), ("ten", 10), ("twenty", 20), ("thirty", 30), ("forty", 40),
            ("fifty", 50), ("sixty", 60), ("seventy", 70), ("eighty", 80), ("ninety", 90),
            ("one hundred", 100), ("hundred", 100)
        ]
        for (w, n) in words where s.contains(w) { return n }
        return nil
    }
}

// MARK: - Fuzzy matching

enum Fuzzy {

    static func score(_ needle: String, _ haystack: String) -> Int {
        let a = needle.lowercased().trimmingCharacters(in: .whitespaces)
        let b = haystack.lowercased().trimmingCharacters(in: .whitespaces)
        if a.isEmpty { return 0 }
        if a == b { return 1000 }
        if b.hasPrefix(a) { return 820 - min(120, b.count - a.count) }
        if b.contains(a) { return 640 - min(120, b.count - a.count) }

        let d = distance(a, b)
        let closeMatch = (a.count >= 4 && d <= max(2, a.count / 4))
            ? max(0, 920 - d * 90)
            : max(0, 200 - d * 22)

        // Token-level similarity (handles phonetic/misheard words like
        // "bro browser" -> "brave browser" while keeping unrelated words low).
        let at = a.split(separator: " ").map(String.init)
        let bt = b.split(separator: " ").map(String.init)
        if !at.isEmpty, !bt.isEmpty {
            var totalSim = 0.0
            for aTok in at {
                var bestTok = 0.0
                for bTok in bt {
                    if aTok == bTok { bestTok = 1.0; break }
                    if bTok.hasPrefix(aTok) || aTok.hasPrefix(bTok) {
                        bestTok = max(bestTok, 0.85)
                    } else {
                        let td = distance(aTok, bTok)
                        let sameHead = aTok.first == bTok.first
                        if td <= 1 { bestTok = max(bestTok, 0.78) }
                        else if sameHead && td <= 2 && max(aTok.count, bTok.count) >= 4 {
                            bestTok = max(bestTok, 0.68)
                        } else if sameHead && td <= 3 && aTok.count >= 3 && bTok.count >= 4 {
                            bestTok = max(bestTok, 0.56)
                        }
                    }
                }
                totalSim += bestTok
            }
            let avg = totalSim / Double(at.count)
            if avg >= 0.52 {
                let tokenScore = Int((avg * 860).rounded()) - min(90, abs(a.count - b.count) * 2)
                return max(tokenScore, closeMatch)
            }
        }
        return closeMatch
    }

    static func best<T>(_ needle: String, in items: [T], key: (T) -> String) -> (T, Int)? {
        var winner: (T, Int)?
        for item in items {
            let s = score(needle, key(item))
            if s > (winner?.1 ?? 0) { winner = (item, s) }
        }
        return winner
    }

    static func distance(_ a: String, _ b: String) -> Int {
        let x = Array(a), y = Array(b)
        if x.isEmpty { return y.count }
        if y.isEmpty { return x.count }
        var prev = Array(0...y.count)
        var cur = [Int](repeating: 0, count: y.count + 1)
        for i in 1...x.count {
            cur[0] = i
            for j in 1...y.count {
                let cost = x[i - 1] == y[j - 1] ? 0 : 1
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + cost)
            }
            prev = cur
        }
        return prev[y.count]
    }
}
