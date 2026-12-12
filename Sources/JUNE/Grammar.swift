import Foundation

enum Intent {
    case openApp(String)
    case quitApp(String)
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
    case switchTab(Bool)
    case switchToTab(String)
    case dictate(Bool)
    case typeText(String)
    case undo
    case lock
    case recenterGaze
    case unknown
}

/// A closed grammar. No language model: the command set is matched, not inferred.
enum Grammar {

    static let verbs: Set<String> = [
        "open", "launch", "start", "go", "quit", "close", "end", "click", "show", "hide",
        "brighter", "darker", "dim", "louder", "quieter", "softer", "mute", "unmute",
        "increase", "raise", "decrease", "lower",
        "new", "next", "previous", "switch", "type", "dictate",
        "stop", "undo", "lock", "recenter", "recentre", "volume", "brightness", "turn", "more", "less"
    ]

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

        // Continuous adjustment: "more", "a bit less", "turn it up".
        if let delta = adjustment(s) { return .adjust(delta) }

        switch first {
        case "open", "launch":
            let rawTarget = rest(1)
            if s.hasSuffix(" tab") || s.contains("new tab") {
                if let name = tabName(Array(words.dropFirst())),
                   !["new", "blank", "another", "empty"].contains(name) {
                    return .switchToTab(name)
                }
                return .newTab
            }
            let target = cleanTarget(rawTarget)
            if target.isEmpty { return nil }
            return .openApp(target)

        case "go":
            let rawTarget = rest(1)
            let trimmed = rawTarget.hasPrefix("to ") ? String(rawTarget.dropFirst(3)) : rawTarget
            if trimmed.hasSuffix(" tab"), let name = tabName(Array(words.dropFirst(rawTarget.hasPrefix("to ") ? 2 : 1))) {
                return .switchToTab(name)
            }
            let target = cleanTarget(trimmed)
            if target.isEmpty { return nil }
            return .openApp(target)

        case "quit":
            let target = cleanTarget(rest(1))
            guard !target.isEmpty else { return nil }
            return .quitApp(target)

        case "close":
            let target = rest(1)
            if target.isEmpty || target == "window" || target == "this window"
                || target == "the window" || target == "this" {
                return .closeWindow
            }
            if target == "tab" || target == "this tab" || target == "the tab" {
                return .closeTab(nil)
            }
            if target.hasSuffix("tab") {
                return .closeTab(tabName(Array(words.dropFirst())))
            }
            if target.hasSuffix("window") { return .closeWindow }
            return .closeAppOrTab(cleanTarget(target))

        case "click":
            let target = rest(1)
            guard !target.isEmpty else { return nil }
            let openOnly = target.hasSuffix(" menu")
            var name = openOnly ? String(target.dropLast(5)) : target
            name = cleanTarget(name)
            return .clickMenu(name, openOnly: openOnly)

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
            if s.contains("up") { return .brightnessBy(0.12) }
            if s.contains("down") { return .brightnessBy(-0.12) }
            if let n = number(in: s) { return .brightnessTo(Double(n) / 100.0) }
            return nil

        case "brighter":
            if let n = number(in: s) { return .brightnessBy(Double(n) / 100.0) }
            return .brightnessBy(0.12)

        case "darker", "dim":
            if let n = number(in: s) { return .brightnessBy(-Double(n) / 100.0) }
            return .brightnessBy(-0.12)

        case "louder":
            if let n = number(in: s) { return .volumeBy(Double(n) / 100.0) }
            return .volumeBy(0.10)

        case "quieter", "softer":
            if let n = number(in: s) { return .volumeBy(-Double(n) / 100.0) }
            return .volumeBy(-0.10)

        case "increase", "raise":
            if s.contains("bright") { return .brightnessBy(0.12) }
            if s.contains("vol") || s.contains("sound") || s.contains("audio") { return .volumeBy(0.10) }
            return nil

        case "decrease", "lower":
            if s.contains("bright") { return .brightnessBy(-0.12) }
            if s.contains("vol") || s.contains("sound") || s.contains("audio") { return .volumeBy(-0.10) }
            return nil

        case "volume":
            if s.contains("unmute") { return .mute(false) }
            if s.contains("mute") { return .mute(true) }
            if s.contains("up") { return .volumeBy(0.10) }
            if s.contains("down") { return .volumeBy(-0.10) }
            if let n = number(in: s) { return .volumeTo(Double(n) / 100.0) }
            return nil

        case "turn":
            if s.contains("unmute") || s.contains("sound on") { return .mute(false) }
            if s.contains("mute") || s.contains("sound off") { return .mute(true) }
            if s.contains("bright") { return .brightnessBy(s.contains("down") ? -0.12 : 0.12) }
            if s.contains("vol") { return .volumeBy(s.contains("down") ? -0.10 : 0.10) }
            if s.contains("up") { return .adjust(0.10) }
            if s.contains("down") { return .adjust(-0.10) }
            return nil

        case "mute":
            return .mute(true)
        case "unmute":
            return .mute(false)

        case "new":
            if rest(1).contains("tab") { return .newTab }
            return nil

        case "next":
            if rest(1).contains("tab") { return .switchTab(true) }
            return nil

        case "previous", "last":
            if rest(1).contains("tab") { return .switchTab(false) }
            return nil

        case "switch":
            let r = rest(1)
            if r.contains("previous") || r.contains("back") { return .switchTab(false) }
            if r == "tab" || r == "tabs" || r == "next tab" || r == "to next tab" { return .switchTab(true) }
            if r.hasSuffix(" tab"), let name = tabName(Array(words.dropFirst(r.hasPrefix("to ") ? 2 : 1))) {
                return .switchToTab(name)
            }
            let trimmed = r.hasPrefix("to ") ? String(r.dropFirst(3)) : r
            let target = cleanTarget(trimmed)
            if !target.isEmpty { return .openApp(target) }
            return nil

        case "dictate":
            return .dictate(true)

        case "type":
            let target = rest(1)
            if target == "mode" || target == "dictation" { return .dictate(true) }
            guard !target.isEmpty else { return nil }
            return .typeText(target)

        case "start":
            let r = rest(1)
            if r.contains("dictat") || r.contains("typing") || r == "type" { return .dictate(true) }
            if r.contains("listen") { return .dictate(false) }
            let target = cleanTarget(r)
            if !target.isEmpty { return .openApp(target) }
            return nil

        case "stop":
            if s.contains("dictat") || s.contains("typing") { return .dictate(false) }
            if s.contains("listen") { return .dictate(false) }
            return nil

        case "undo":
            return .undo

        case "lock":
            if s.contains("screen") || words.count == 1 { return .lock }
            return nil

        case "recenter", "recentre":
            return .recenterGaze

        default:
            return nil
        }
    }

    // MARK: - Helpers

    private static func tabName(_ words: [String]) -> String? {
        var parts = words
        parts.removeAll { ["the", "a", "this", "that", "tab", "please"].contains($0) }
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
        if s == "more" || s == "turn it up" { return 0.10 }
        if s == "less" || s == "turn it down" { return -0.10 }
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

        // Token overlap, so "brave browser" beats "browser brave".
        let at = Set(a.split(separator: " "))
        let bt = Set(b.split(separator: " "))
        let overlap = at.intersection(bt)
        if !overlap.isEmpty {
            let tokenScore = 400 + overlap.count * 60 - min(120, abs(a.count - b.count) * 2)
            return max(tokenScore, closeMatch)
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
