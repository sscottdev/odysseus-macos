import Foundation

/// Left-toolbar tools (web: editor/build/toolbar.js). AI tools open the AI panel on their tool.
enum EditorTool: String, CaseIterable, Identifiable {
    case move, crop, brush, eraser, clone, lasso, wand, sam, inpaint, rembg, sharpen, enhance

    var id: String { rawValue }

    var label: String {
        switch self {
        case .sam: "SAM"
        case .rembg: "Bg Remove"
        case .enhance: "Enhance"
        default: rawValue.capitalized
        }
    }

    var symbol: String {
        switch self {
        case .move: "arrow.up.and.down.and.arrow.left.and.right"
        case .crop: "crop"
        case .brush: "paintbrush.pointed"
        case .eraser: "eraser"
        case .clone: "square.on.square.dashed"
        case .lasso: "lasso"
        case .wand: "wand.and.stars"
        case .sam: "scope"
        case .inpaint: "paintbrush"
        case .rembg: "scissors"
        case .sharpen: "diamond"
        case .enhance: "sparkles"
        }
    }

    /// Single-key shortcut (web toolKeyMap).
    var key: String? {
        switch self {
        case .move: "v"
        case .crop: "c"
        case .brush: "b"
        case .eraser: "e"
        case .clone: "k"
        case .lasso: "l"
        case .wand: "w"
        case .inpaint: "m"
        case .sharpen: "s"
        default: nil
        }
    }

    var isAI: Bool { [.sam, .inpaint, .rembg, .sharpen, .enhance].contains(self) }
    /// Tools that drag a brush over the canvas.
    var paints: Bool { self == .brush || self == .eraser || self == .inpaint || self == .clone }

    /// Toolbar groups, separated by a rule.
    static let groups: [[EditorTool]] = [[.move, .crop], [.brush, .eraser, .clone], [.lasso, .wand, .sam],
                                         [.inpaint, .rembg, .sharpen, .enhance]]
}

enum EditorCommand: Equatable {
    case undo, redo, deselect, selectAll, invertSelection, newLayer
    case copy, cut, paste, deleteSelection
    case save, saveCopy, export
    case tool(EditorTool)
    case brushSmaller, brushBigger
    case confirm, cancel
    case zoomIn, zoomOut, zoomFit, zoomActual
    case toggleShortcuts
    case transform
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
            case ("t", .option): return .transform
            case ("c", []): return .copy
            case ("x", []): return .cut
            case ("v", []): return .paste
            case ("s", []): return .save
            case ("s", .shift): return .saveCopy
            case ("e", .shift): return .export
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
        default: return EditorTool.allCases.first { $0.key == key }.map(EditorCommand.tool)
        }
    }

    /// The cheatsheet (web: editor/shortcuts-popover.js).
    static let cheatsheet: [(keys: String, action: String)] = [
        ("⌘Z / ⇧⌘Z", "Undo / redo"),
        ("V C B E K", "Move, crop, brush, eraser, clone"),
        ("⌥-click (clone)", "Set the clone source"),
        ("⌥⌘T", "Transform layer"),
        ("L W", "Lasso, magic wand"),
        ("M S", "Inpaint, sharpen"),
        ("[ / ]", "Brush size −/+ 10%"),
        ("⌘C / ⌘X / ⌘V", "Copy, cut, paste"),
        ("⌘A / ⇧⌘D", "Select all / deselect"),
        ("⌥⌘I", "Invert selection"),
        ("⌫", "Delete selected pixels"),
        ("⌥⌘J", "New layer"),
        ("↩ / ⎋", "Apply / cancel crop"),
        ("⌘= ⌘- ⌘0 ⌘1", "Zoom in, out, fit, 100%"),
        ("⌘-drag (move)", "Snap to edges and centres"),
        ("⇧-click / ⌥-click", "Wand: add / subtract"),
        ("⌘S / ⇧⌘S", "Save / save as copy"),
        ("⇧⌘E", "Export PNG or JPEG"),
        ("?", "This list"),
    ]
}
