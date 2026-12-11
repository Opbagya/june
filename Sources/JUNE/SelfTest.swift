import Foundation

/// Tiny dependency-free test runner. `JUNE --self-test` exercises the grammar,
/// dictation phrases and matching helpers without touching the microphone,
/// the screen or TCC.
enum SelfTest {

    private static var failures = 0
    private static var checks = 0

    static func run() -> Bool {
        grammar()
        dictation()
        fuzzy()
        values()
        print("")
        print(failures == 0 ? "PASS \(checks) checks" : "FAIL \(failures)/\(checks) checks")
        return failures == 0
    }

    // MARK: - Grammar

    private static func grammar() {
        section("grammar")

        expectIntent("open Safari") {
            if case .openApp("safari") = $0 { return true }
            return false
        }
        expectIntent("Open Google Chrome.") {
            if case .openApp("google chrome") = $0 { return true }
            return false
        }
        expectIntent("launch visual studio code") {
            if case .openApp("visual studio code") = $0 { return true }
            return false
        }
        expectIntent("hey june open mail") {
            if case .openApp("mail") = $0 { return true }
            return false
        }

        for phrase in ["close the linkedin tab", "close linkedin tab",
                       "end the linkedin tab", "leave youtube alone, end the linkedin tab"] {
            expectIntent(phrase) {
                if case .closeTab(let name) = $0 { return name == "linkedin" }
                return false
            }
        }

        expectIntent("close window") { if case .closeWindow = $0 { return true }; return false }
        expectIntent("new tab") { if case .newTab = $0 { return true }; return false }
        expectIntent("open a new tab") { if case .newTab = $0 { return true }; return false }
        expectIntent("next tab") { if case .switchTab(true) = $0 { return true }; return false }
        expectIntent("previous tab") { if case .switchTab(false) = $0 { return true }; return false }

        expectIntent("brighter") {
            if case .brightnessBy(let d) = $0 { return abs(d - 0.12) < 0.001 }
            return false
        }
        expectIntent("brightness 60") {
            if case .brightnessTo(let v) = $0 { return abs(v - 0.6) < 0.001 }
            return false
        }
        expectIntent("volume 40") {
            if case .volumeTo(let v) = $0 { return abs(v - 0.4) < 0.001 }
            return false
        }
        expectIntent("louder") {
            if case .volumeBy(let d) = $0 { return abs(d - 0.10) < 0.001 }
            return false
        }
        expectIntent("mute") { if case .mute(true) = $0 { return true }; return false }
        expectIntent("unmute") { if case .mute(false) = $0 { return true }; return false }

        expectIntent("more") {
            if case .adjust(let d) = $0 { return abs(d - 0.10) < 0.001 }
            return false
        }
        expectIntent("a bit less") {
            if case .adjust(let d) = $0 { return abs(d + 0.05) < 0.001 }
            return false
        }
        expectIntent("a lot more") {
            if case .adjust(let d) = $0 { return abs(d - 0.25) < 0.001 }
            return false
        }

        expectIntent("type hello world") {
            if case .typeText(let t) = $0 { return t == "hello world" }
            return false
        }
        expectIntent("type mode") { if case .dictate(true) = $0 { return true }; return false }
        expectIntent("stop dictating") { if case .dictate(false) = $0 { return true }; return false }
        expectIntent("undo") { if case .undo = $0 { return true }; return false }
        expectIntent("lock the screen") { if case .lock = $0 { return true }; return false }
        expectIntent("click the file menu") {
            if case .clickMenu(let name, let openOnly) = $0 { return name == "file" && openOnly }
            return false
        }

        check("conversation is not a command", Grammar.parse("what is the weather tomorrow") == nil)
        check("normalize strips wake word", Grammar.normalize("Hey June, open Safari.") == "open safari")
        check("number words", Grammar.parse("volume fifty") != nil)
        check("punctuation is tolerated", Grammar.parse("Close the LinkedIn tab!") != nil)
    }

    // MARK: - Dictation

    private static func dictation() {
        section("dictation")

        expectEdit("scratch that") { if case .back = $0 { return true }; return false }
        expectEdit("Scratch that.") { if case .back = $0 { return true }; return false }
        expectEdit("delete the last word") { if case .word = $0 { return true }; return false }
        expectEdit("backspace a word") { if case .word = $0 { return true }; return false }
        expectEdit("delete the last sentence") { if case .sentence = $0 { return true }; return false }
        expectEdit("delete everything") { if case .all = $0 { return true }; return false }
        expectEdit("new line") { if case .newline = $0 { return true }; return false }
        expectEdit("new paragraph") { if case .paragraph = $0 { return true }; return false }
        expectEdit("undo") { if case .undo = $0 { return true }; return false }
        expectEdit("comma") { if case .punctuation(",") = $0 { return true }; return false }
        expectEdit("question mark") { if case .punctuation("?") = $0 { return true }; return false }

        check("ordinary speech is not an edit", Dictation.edit(for: "the meeting is at four") == nil)
        check("trailing word", Dictation.trailingWordLength("hello brave world") == 5)
        check("trailing word with space", Dictation.trailingWordLength("hello world ") == 6)
        check("trailing sentence", Dictation.trailingSentenceLength("One. Two!") == 5)
        check("trailing sentence without stop", Dictation.trailingSentenceLength("One. Two three") == 10)
    }

    // MARK: - Fuzzy

    private static func fuzzy() {
        section("fuzzy")
        check("exact", Fuzzy.score("safari", "safari") == 1000)
        check("prefix", Fuzzy.score("safa", "safari") > 600)
        check("substring", Fuzzy.score("chrome", "google chrome") > 500)
        check("token overlap", Fuzzy.score("code", "visual studio code") > 400)
        check("typo", Fuzzy.score("safri", "safari") > 100)
    }

    // MARK: - Values

    private static func values() {
        section("values")
        let brightness = Display.brightness
        print("  brightness: \(brightness.map { String(format: "%.0f%%", $0 * 100) } ?? "n/a")")
        print("  volume:     \(Audio.volume.map { String(format: "%.0f%%", $0 * 100) } ?? "n/a")")
        print("  muted:      \(Audio.isMuted)")
    }

    // MARK: - Assertions

    private static func section(_ name: String) {
        print("\n\(name)")
    }

    private static func check(_ name: String, _ condition: Bool) {
        checks += 1
        if condition { print("  ok   \(name)") } else { fail(name) }
    }

    private static func expectIntent(_ name: String, _ matches: (Intent) -> Bool) {
        checks += 1
        guard let parsed = Grammar.parse(name), matches(parsed) else {
            fail("\(name)  ->  \(String(describing: Grammar.parse(name)))")
            return
        }
    }

    private static func expectEdit(_ name: String, _ matches: (Dictation.Edit) -> Bool) {
        checks += 1
        guard let edit = Dictation.edit(for: name), matches(edit) else {
            fail(name)
            return
        }
    }

    private static func fail(_ name: String) {
        failures += 1
        print("  FAIL \(name)")
    }
}
