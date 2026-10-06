import Foundation

/// Editor tools (web: editor/build/toolbar.js). Raw value = shortcut key.
enum EditorTool: String, CaseIterable, Identifiable {
    case move = "v", crop = "c", brush = "b", eraser = "e", lasso = "l", wand = "w"

    var id: String { rawValue }
    var label: String { "\(self)".capitalized }
    var symbol: String {
        switch self {
        case .move: "arrow.up.and.down.and.arrow.left.and.right"
        case .crop: "crop"
        case .brush: "paintbrush.pointed"
        case .eraser: "eraser"
        case .lasso: "lasso"
        case .wand: "wand.and.stars"
        }
    }
    var paints: Bool { self == .brush || self == .eraser }
}

enum EditorCommand: Equatable {
    case undo, redo, deselect, selectAll, invertSelection, newLayer
    case copy, cut, paste, deleteSelection
    case save, export
    case tool(EditorTool)
    case brushSmaller, brushBigger
    case confirm, cancel
    case zoomIn, zoomOut, zoomFit, zoomActual
    case toggleShortcuts
}

/// Key → command map (web: editor/keyboard-shortcuts.js), kept pure so it's testable.
enum EditorShortcuts {
    struct Modifiers: OptionSet, Hashable {
        let rawValue: Int
        static let command = Modifiers(rawValue: 1)
        static let shift = Modifiers(rawValue: 2)
        static let option = Modifiers(rawValue: 4)
    }

    /// `key` is the lowercased character ignoring modifiers, or "delete", "return", "escape".
    static func command(key: String, modifiers m: Modifiers) -> EditorCommand? {
        if m.contains(.command) {
            switch (key, m.subtracting(.command)) {
            case ("z", []): return .undo
            case ("z", .shift): return .redo
            case ("d", .shift): return .deselect
            case ("a", []), ("a", .option): return .selectAll
            case ("i", .option): return .invertSelection
            case ("j", .option): return .newLayer
            case ("c", []): return .copy
            case ("x", []): return .cut
            case ("v", []): return .paste
            case ("s", []): return .save
            case ("s", .shift), ("e", .shift): return .export
            case ("=", _), ("+", _): return .zoomIn
            case ("-", []): return .zoomOut
            case ("0", []): return .zoomFit
            case ("1", []): return .zoomActual
            default: return nil
            }
        }
        guard m.subtracting(.shift).isEmpty else { return nil }
        switch key {
        case "[": return .brushSmaller
        case "]": return .brushBigger
        case "?": return .toggleShortcuts
        case "delete": return .deleteSelection
        case "return": return .confirm
        case "escape": return .cancel
        default: return EditorTool(rawValue: key).map(EditorCommand.tool)
        }
    }

    /// The cheatsheet (web: editor/shortcuts-popover.js).
    static let cheatsheet: [(keys: String, action: String)] = [
        ("⌘Z / ⇧⌘Z", "Undo / redo"),
        ("V C B E L W", "Move, crop, brush, eraser, lasso, wand"),
        ("[ / ]", "Brush size"),
        ("⌘C / ⌘X / ⌘V", "Copy, cut, paste"),
        ("⌘A / ⇧⌘D", "Select all / deselect"),
        ("⌥⌘I", "Invert selection"),
        ("⌫", "Delete selected pixels"),
        ("⌥⌘J", "New layer"),
        ("↩ / ⎋", "Apply / cancel crop"),
        ("⌘= ⌘- ⌘0 ⌘1", "Zoom in, out, fit, 100%"),
        ("⌘-drag (move)", "Snap to edges and centres"),
        ("⌘S / ⇧⌘S", "Save to gallery / export file"),
        ("?", "This list"),
    ]
}
