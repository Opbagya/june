import AppKit

/// Dictation mode. Speech is inserted as you speak, but editing is spoken too:
/// "scratch that", "delete the last word", "new line" are commands, not text.
/// Only our own inserted stream is tracked, so nothing is ever read back from
/// the field.
final class Dictation {

    enum Edit {
        case back, word, sentence, all, newline, paragraph, undo
        case punctuation(String)
    }

    enum TypingAction: Equatable {
        case stop(prefix: String)
        case search(prefix: String)
        case nextBox(forward: Bool)
    }

    /// Everything JUNE has typed in this dictation session (memory only).
    private var buffer = ""
    private var lastInsert: String?

    // MARK: - Routing

    /// Returns a message when the utterance was an edit command, nil when it is
    /// ordinary text that should be typed.
    func consume(_ raw: String) -> String? {
        guard let edit = Dictation.edit(for: raw) else { return nil }

        switch edit {
        case .back:
            return scratch()

        case .word:
            guard !buffer.isEmpty else {
                Keys.backspace(1)
                return "Backspaced"
            }
            let n = Dictation.trailingWordLength(buffer)
            guard n > 0 else { return "Nothing to delete" }
            Keys.backspace(min(n, 400))
            buffer = String(buffer.dropLast(n))
            lastInsert = nil
            return "Deleted the last word"

        case .sentence:
            guard !buffer.isEmpty else { return "Nothing to delete" }
            let n = Dictation.trailingSentenceLength(buffer)
            guard n > 0 else { return "Nothing to delete" }
            Keys.backspace(min(n, 400))
            buffer = String(buffer.dropLast(n))
            lastInsert = nil
            return "Deleted the last sentence"

        case .all:
            guard !buffer.isEmpty else { return "Nothing to clear" }
            Keys.selectAll()
            Keys.backspace(1)
            buffer = ""
            lastInsert = nil
            return "Cleared it"

        case .newline:
            Keys.returnKey()
            buffer += "\n"
            lastInsert = nil
            return "New line"

        case .paragraph:
            Keys.returnKey()
            Keys.returnKey()
            buffer += "\n\n"
            lastInsert = nil
            return "New paragraph"

        case .undo:
            Keys.undoKeystroke()
            lastInsert = nil
            return "Undid that"

        case .punctuation(let p):
            let message = insert(p, autoSpace: false, announce: false)
            return message.isEmpty ? "Inserted \(p)" : message
        }
    }

    /// Speech-to-text insertion. Returns a short confirmation for the HUD.
    func insert(_ text: String, autoSpace: Bool = true, announce: Bool = true) -> String {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return announce ? "Nothing heard" : "" }

        if autoSpace,
           let last = buffer.last, !last.isWhitespace,
           let first = value.first, !",.!?;:%)]}\u{2019}\u{201D}".contains(first) {
            value = " " + value
        }

        Typing.insert(value)
        buffer += value
        lastInsert = value

        guard announce else { return "" }
        let preview = value.count > 36 ? String(value.prefix(36)) + "\u{2026}" : value
        return preview.trimmingCharacters(in: .whitespaces)
    }

    func reset() {
        buffer = ""
        lastInsert = nil
    }

    /// Recognizes spoken control cues while typing ("ok", "ok search this",
    /// "no next box") so they act as box controls instead of literal text.
    static func typingCommand(for raw: String) -> TypingAction? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let s = normalize(trimmed)

        if ["no next box", "next box", "go to next box", "move to next box", "switch box"].contains(s) {
            return .nextBox(forward: true)
        }
        if ["previous box", "go to previous box", "no previous box"].contains(s) {
            return .nextBox(forward: false)
        }

        let searchTriggers = [
            "ok search this", "okay search this", "search this",
            "ok search it", "okay search it",
            "ok search", "okay search",
            "ok submit", "okay submit", "ok enter", "okay enter"
        ]
        for trigger in searchTriggers {
            if s == trigger { return .search(prefix: "") }
            if s.hasSuffix(" " + trigger) {
                let prefix = stripTrailingPhrase(trimmed, wordCount: trigger.split(separator: " ").count)
                return .search(prefix: prefix)
            }
        }

        let stopTriggers = [
            "stop dictating", "stop typing", "finish typing", "done typing",
            "command mode", "commands", "stop listening",
            "ok", "okay", "done"
        ]
        for trigger in stopTriggers {
            if s == trigger { return .stop(prefix: "") }
            if (trigger == "ok" || trigger == "okay"), s.hasSuffix(" " + trigger) {
                let prefix = stripTrailingPhrase(trimmed, wordCount: 1)
                return .stop(prefix: prefix)
            }
        }
        return nil
    }

    private static func stripTrailingPhrase(_ raw: String, wordCount: Int) -> String {
        let parts = raw.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count > wordCount else { return "" }
        return parts.dropLast(wordCount).joined(separator: " ")
    }

    // MARK: - Edit phrases

    private func scratch() -> String {
        let previous = lastInsert
        let count: Int
        if let previous, !previous.isEmpty {
            count = previous.count
        } else if !buffer.isEmpty {
            count = Dictation.trailingWordLength(buffer)
        } else {
            Keys.backspace(1)
            return "Backspaced"
        }
        guard count > 0 else { return "Nothing to scratch" }
        Keys.backspace(min(count, 400))
        buffer = String(buffer.dropLast(min(count, buffer.count)))
        lastInsert = nil
        return "Scratched that"
    }

    static func edit(for raw: String) -> Edit? {
        let s = normalize(raw)
        guard !s.isEmpty else { return nil }

        switch s {
        case "scratch that", "delete that", "undo that", "delete the last thing",
             "scratch the last one", "delete the last bit":
            return .back

        case "delete the last word", "delete last word", "backspace a word",
             "backspace the word", "remove the last word", "delete a word", "backspace":
            return .word

        case "delete the last sentence", "delete that sentence", "remove the last sentence":
            return .sentence

        case "delete everything", "clear everything", "clear that", "select all and delete",
             "delete it all":
            return .all

        case "new line", "line break", "next line":
            return .newline

        case "new paragraph", "paragraph break":
            return .paragraph

        case "undo", "undo that edit":
            return .undo

        default:
            return punctuation[s].map { .punctuation($0) }
        }
    }

    private static let punctuation: [String: String] = [
        "period": ".", "full stop": ".", "comma": ",",
        "question mark": "?", "exclamation mark": "!", "exclamation point": "!",
        "colon": ":", "semicolon": ";", "semi colon": ";",
        "dash": " \u{2014} ", "hyphen": "-", "underscore": "_",
        "open bracket": "(", "close bracket": ")", "open paren": "(", "close paren": ")",
        "open quote": "\u{201C}", "close quote": "\u{201D}",
        "apostrophe": "'", "slash": "/", "backslash": "\\",
        "at sign": "@", "hashtag": "#", "hash": "#",
        "percent": "%", "dollar sign": "$", "plus": "+", "equals": "=",
        "asterisk": "*", "ampersand": "&", "pipe": "|", "tilde": "~",
        "ellipsis": "\u{2026}"
    ]

    private static func normalize(_ raw: String) -> String {
        var s = raw.lowercased()
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        for wake in ["hey june", "ok june", "okay june", "june,"] where s.hasPrefix(wake) {
            s.removeFirst(wake.count)
        }
        if s.hasPrefix("june ") { s.removeFirst(5) }
        while let last = s.last, ".,!?;:".contains(last) {
            s.removeLast()
        }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " '\\-"))
        s = String(s.unicodeScalars.filter { allowed.contains($0) })
        while s.contains("  ") { s = s.replacingOccurrences(of: "  ", with: " ") }
        return s.trimmingCharacters(in: .whitespaces)
    }

    // MARK: - Counting

    static func trailingWordLength(_ s: String) -> Int {
        let chars = Array(s)
        var i = chars.count
        while i > 0, chars[i - 1].isWhitespace { i -= 1 }
        while i > 0, !chars[i - 1].isWhitespace { i -= 1 }
        return chars.count - i
    }

    static func trailingSentenceLength(_ s: String) -> Int {
        let chars = Array(s)
        var i = chars.count
        while i > 0, chars[i - 1].isWhitespace { i -= 1 }
        // If we are sitting on the stop itself, step over it to find the
        // previous sentence boundary.
        if i > 0, ".!?\n".contains(chars[i - 1]) { i -= 1 }
        while i > 0 {
            let c = chars[i - 1]
            if c == "." || c == "!" || c == "?" || c == "\n" { break }
            i -= 1
        }
        return chars.count - i
    }
}

/// Raw text injection, straight into whatever has keyboard focus.
enum Typing {

    static func insert(_ text: String) {
        guard !text.isEmpty else { return }
        var chunk = ""
        for character in text {
            chunk.append(character)
            if chunk.count >= 20 {
                post(chunk)
                chunk = ""
            }
        }
        if !chunk.isEmpty { post(chunk) }
    }

    private static func post(_ text: String) {
        let utf16 = Array(text.utf16)
        guard !utf16.isEmpty else { return }
        let source = CGEventSource(stateID: .hidSystemState)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) else {
            return
        }
        utf16.withUnsafeBufferPointer { buffer in
            down.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: buffer.baseAddress)
            up.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: buffer.baseAddress)
        }
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }
}
