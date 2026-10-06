import Foundation

/// Labelled undo/redo stacks (web: _saveState/undo/redo + editor/history-panel.js).
/// `record` runs before every mutation with the state about to change.
struct EditorHistory<State> {
    struct Entry {
        var label: String
        var date: Date
        var state: State
    }

    static var limit: Int { 20 }   // web MAX_HISTORY
    private(set) var undoStack: [Entry] = []
    private(set) var redoStack: [Entry] = []

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    mutating func record(_ label: String, _ state: State, at date: Date = .now) {
        undoStack.append(Entry(label: label, date: date, state: state))
        if undoStack.count > Self.limit { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    /// Returns the state to restore, or nil when there's nothing to undo.
    mutating func undo(current: State) -> State? {
        guard let entry = undoStack.popLast() else { return nil }
        redoStack.append(Entry(label: entry.label, date: entry.date, state: current))
        return entry.state
    }

    mutating func redo(current: State) -> State? {
        guard let entry = redoStack.popLast() else { return nil }
        undoStack.append(Entry(label: entry.label, date: entry.date, state: current))
        return entry.state
    }

    /// Steps back (negative) or forward (positive) through history; the history panel's click.
    mutating func jump(_ offset: Int, current: State) -> State {
        var state = current
        for _ in 0..<abs(offset) {
            guard let next = offset < 0 ? undo(current: state) : redo(current: state) else { break }
            state = next
        }
        return state
    }
}
