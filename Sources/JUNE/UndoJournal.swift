import Foundation

/// Inverse operations for destructive actions, so nothing needs a confirmation
/// prompt. A journal entry knows how to put the world back.
final class UndoJournal {
    private struct Entry {
        let label: String
        let run: () -> String?
    }

    private var stack: [Entry] = []
    private let keep = 30

    var isEmpty: Bool { stack.isEmpty }

    func record(_ label: String, undo: @escaping () -> String?) {
        stack.append(Entry(label: label, run: undo))
        if stack.count > keep { stack.removeFirst(stack.count - keep) }
    }

    /// Returns a human sentence, or nil when there is nothing to undo.
    func undo() -> String? {
        guard let entry = stack.popLast() else { return nil }
        return entry.run() ?? "Undid \(entry.label)"
    }
}
