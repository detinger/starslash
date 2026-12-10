import Foundation

/// A key with modifiers, as written in the keybindings file (`cmd+shift+x`, `ctrl+tab`, `shift+f8`)
/// and shown in menus (⇧⌘X). Settings ▸ Keyboard (TODO.md "Keybindings in Settings").
public struct KeyChord: Hashable, Sendable, CustomStringConvertible {
    public struct Modifiers: OptionSet, Hashable, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let control = Modifiers(rawValue: 1)
        public static let option = Modifiers(rawValue: 2)
        public static let shift = Modifiers(rawValue: 4)
        public static let command = Modifiers(rawValue: 8)
    }

    public enum Key: Hashable, Sendable {
        /// A printable key, lowercased: `a`, `1`, `/`, `` ` ``, `+`, `-`.
        case character(Character)
        case tab, up, down, left, right, `return`, escape, delete, space, home, end, pageUp, pageDown
        /// F1–F20.
        case function(Int)
    }

    public var key: Key
    public var modifiers: Modifiers

    public init(_ key: Key, _ modifiers: Modifiers = .command) {
        self.key = key
        self.modifiers = modifiers
    }

    /// `KeyChord("x", [.command, .shift])`
    public init(_ character: Character, _ modifiers: Modifiers = .command) {
        self.init(.character(Character(character.lowercased())), modifiers)
    }

    // MARK: Text form (the file)

    private static let modifierNames: [(Modifiers, [String])] = [
        (.control, ["ctrl", "control", "⌃"]),
        (.option, ["opt", "option", "alt", "⌥"]),
        (.shift, ["shift", "⇧"]),
        (.command, ["cmd", "command", "⌘"]),
    ]

    private static let keyNames: [(Key, String)] = [
        (.tab, "tab"), (.up, "up"), (.down, "down"), (.left, "left"), (.right, "right"),
        (.return, "return"), (.escape, "escape"), (.delete, "delete"), (.space, "space"),
        (.home, "home"), (.end, "end"), (.pageUp, "pageup"), (.pageDown, "pagedown"),
        (.character("+"), "plus"), (.character("-"), "minus"),
    ]

    /// Parses `cmd+shift+x`. Case-insensitive; modifiers in any order; `+` and `-` are written
    /// `plus` and `minus`. Nil for anything else.
    public init?(_ text: String) {
        let parts = text.lowercased().split(separator: "+", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard let last = parts.last, !last.isEmpty else { return nil }
        var modifiers: Modifiers = []
        for part in parts.dropLast() {
            guard let modifier = Self.modifierNames.first(where: { $0.1.contains(part) })?.0,
                  !modifiers.contains(modifier) else { return nil }
            modifiers.insert(modifier)
        }
        let key: Key
        if let named = Self.keyNames.first(where: { $0.1 == last }) {
            key = named.0
        } else if last.hasPrefix("f"), let number = Int(last.dropFirst()), (1...20).contains(number) {
            key = .function(number)
        } else if last.count == 1, let character = last.first, !character.isWhitespace, character != "+" {
            key = .character(character)
        } else if last == "esc" {
            key = .escape
        } else {
            return nil
        }
        self.init(key, modifiers)
    }

    /// The file form: modifiers in macOS order, then the key (`ctrl+shift+tab`).
    public var description: String {
        var parts = Self.modifierNames.filter { modifiers.contains($0.0) }.map { $0.1[0] }
        if let named = Self.keyNames.first(where: { $0.0 == key }) {
            parts.append(named.1)
        } else if case .function(let number) = key {
            parts.append("f\(number)")
        } else if case .character(let character) = key {
            parts.append(String(character))
        }
        return parts.joined(separator: "+")
    }

    // MARK: Display (menus, palette, Settings)

    /// ⌃⌥⇧⌘ then the key, as macOS menus show it: ⇧⌘X, ⌃⇥, ⇧F8, ⌘−.
    public var symbols: String {
        var text = ""
        if modifiers.contains(.control) { text += "⌃" }
        if modifiers.contains(.option) { text += "⌥" }
        if modifiers.contains(.shift) { text += "⇧" }
        if modifiers.contains(.command) { text += "⌘" }
        switch key {
        case .character("-"): text += "−"
        case .character(let character): text += character.uppercased()
        case .tab: text += "⇥"
        case .up: text += "↑"
        case .down: text += "↓"
        case .left: text += "←"
        case .right: text += "→"
        case .return: text += "↩"
        case .escape: text += "⎋"
        case .delete: text += "⌫"
        case .space: text += "Space"
        case .home: text += "↖"
        case .end: text += "↘"
        case .pageUp: text += "⇞"
        case .pageDown: text += "⇟"
        case .function(let number): text += "F\(number)"
        }
        return text
    }

    /// Whether this can be a shortcut: a function key, or a key with ⌘, ⌃ or ⌥ (a plain or
    /// shifted character would stop that key from typing).
    public var isUsableAsShortcut: Bool {
        if case .function = key { return true }
        return !modifiers.intersection([.command, .control, .option]).isEmpty
    }

    // MARK: Key presses

    /// The chord a key press makes, from what AppKit's NSEvent reports for it: `keyCode`, the
    /// layout-independent virtual key code (Esc, Space); `characters`, its
    /// `charactersIgnoringModifiers`, which carry the named keys (NSUpArrowFunctionKey …, ↩, ⇥,
    /// ⇧⇥, ⌫); and `unmodified`, its `characters(byApplyingModifiers: [])`, the key's own
    /// character on the current keyboard layout, with ⇧ kept as a modifier (⇧⌘= rather than ⌘+).
    ///
    /// Settings' recorder and the editor both read key presses through this one rule, so the chord
    /// recorded is the chord the editor matches. Nil for keys a chord cannot name (Help, Insert, a
    /// dead key on its own). `unmodified` is only asked for a character key.
    public init?(keyCode: UInt16, characters: String?, unmodified: @autoclosure () -> String?, modifiers: Modifiers) {
        if let scalar = characters?.unicodeScalars.first?.value {
            if let named = Self.namedKeyCharacters[scalar] {
                self.init(named, modifiers)
                return
            }
            if (Self.firstFunctionKey...Self.firstFunctionKey + 19).contains(scalar) {
                self.init(.function(Int(scalar - Self.firstFunctionKey) + 1), modifiers)
                return
            }
            if (0xF700...0xF8FF).contains(scalar) { return nil }   // another function key (Help, Insert …)
        }
        if keyCode == 53 { self.init(.escape, modifiers); return }
        if keyCode == 49 { self.init(.space, modifiers); return }
        guard let base = unmodified()?.lowercased(), base.count == 1, let character = base.first,
              !character.isWhitespace,
              character.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value != 0x7F && !(0xF700...0xF8FF).contains($0.value) })
        else { return nil }
        self.init(.character(character), modifiers)
    }

    /// Whether `typed` (a chord made from a key press, which names the unshifted character)
    /// presses this one. `+` and `=` share a key, as do `-` and `_`: for a chord on one of them
    /// either character counts, with or without Shift, so ⌘+ is ⌘= or ⇧⌘= on a US keyboard.
    public func isPressed(by typed: KeyChord) -> Bool {
        if typed == self { return true }
        let partners: [Character: Character] = ["+": "=", "=": "+", "-": "_", "_": "-"]
        guard case .character(let bound) = key, let partner = partners[bound],
              case .character(let pressed) = typed.key, pressed == bound || pressed == partner else { return false }
        return typed.modifiers.subtracting(.shift) == modifiers.subtracting(.shift)
    }

    /// NSF1FunctionKey; F1–F20 follow it.
    private static let firstFunctionKey: UInt32 = 0xF704

    /// NSEvent's characters for named keys: the arrow and page function keys, forward delete, and
    /// the control characters of Return, keypad Enter, Tab, Shift-Tab (backtab) and Delete.
    private static let namedKeyCharacters: [UInt32: Key] = [
        0xF700: .up, 0xF701: .down, 0xF702: .left, 0xF703: .right,
        0xF729: .home, 0xF72B: .end, 0xF72C: .pageUp, 0xF72D: .pageDown, 0xF728: .delete,
        0x0D: .return, 0x03: .return, 0x0A: .return, 0x09: .tab, 0x19: .tab, 0x7F: .delete,
    ]
}

/// A command that can have a shortcut: menus and the command palette read their keys from here,
/// and the editor reads the keys it handles itself (`Category.editor`, `EditorAction`).
public struct KeyCommand: Identifiable, Hashable, Sendable {
    public enum Category: String, CaseIterable, Sendable {
        case file = "File", edit = "Edit", go = "Go", format = "Format", view = "View"
        case sourceControl = "Source Control"
        /// Keys the editor handles itself, not menu commands (`EditorAction`).
        case editor = "Editor"
    }

    /// Stable identifier used in the keybindings file (`file.save`). Never rename one.
    public let id: String
    public let title: String
    public let category: Category
    public let defaultChord: KeyChord?

    init(_ id: String, _ title: String, _ category: Category, _ defaultChord: KeyChord?) {
        self.id = id
        self.title = title
        self.category = category
        self.defaultChord = defaultChord
    }

    /// What the editor does for this command's key; nil for menu and palette commands.
    public var editorAction: EditorAction? { EditorAction(rawValue: id) }

    /// Whether `chord` may be this command's key: one with ⌘, ⌃ or ⌥, or an F-key
    /// (`isUsableAsShortcut`), or the command's own default even when that key types (Return,
    /// Tab and ⇧Tab for the editor's list and table keys; see `EditorAction`). No command takes
    /// any other key that types, so a binding can never stop a letter, Space or Return from typing.
    public func accepts(_ chord: KeyChord) -> Bool {
        chord.isUsableAsShortcut || chord == defaultChord
    }

    /// Whether the two may have the same key without clashing: editor actions for different
    /// places (Tab moves between table cells and nests list items). Anything else that shares a
    /// key clashes, a menu command and an editor action included.
    public func canShareKey(with other: KeyCommand) -> Bool {
        guard let a = editorAction?.place, let b = other.editorAction?.place else { return false }
        return a != b && a != .anywhere && b != .anywhere
    }
}

/// A key the editor handles itself rather than through a menu: moving lines, and Return, Tab
/// and ⇧Tab in lists, quotes and pipe tables. Settings ▸ Keyboard lists them under Editor; the
/// IDs are their keybindings-file names. Each acts only where it applies (the selected lines, a
/// list item or quote, a table) and otherwise leaves the key to the text view, so the key then
/// does what it does in any Mac text field. The list and table keys never act inside fenced
/// code, and none acts while an input method is composing (ARCHITECTURE.md, Editor).
///
/// Return, Tab and ⇧Tab are defaults although they type: in a list or table they do what the
/// editor always did, and everywhere else they type as usual. Such a key can be turned off
/// (no key: Return then only breaks the line, Tab inserts a tab) or moved to a chord with ⌘, ⌃
/// or ⌥, which then does it instead and the plain key types; it can be set back, but no command
/// can take another key that types (`KeyCommand.accepts`). PLAN.md §2 (Keyboard behavior: resolve
/// conflicts with native text editing explicitly).
public enum EditorAction: String, CaseIterable, Sendable {
    case moveLinesUp = "editor.moveLinesUp"
    case moveLinesDown = "editor.moveLinesDown"
    case continueList = "editor.continueList"
    case nestListItem = "editor.nestListItem"
    case unnestListItem = "editor.unnestListItem"
    case nextTableCell = "editor.nextTableCell"
    case previousTableCell = "editor.previousTableCell"

    /// Where an action applies. Actions for different places may share a key; the earlier place
    /// is tried first (a table before a list item, as before keybindings existed).
    public enum Place: Int, Comparable, Sendable {
        case table, list, anywhere
        public static func < (a: Place, b: Place) -> Bool { a.rawValue < b.rawValue }
    }

    public var place: Place {
        switch self {
        case .moveLinesUp, .moveLinesDown: .anywhere
        case .continueList, .nestListItem, .unnestListItem: .list
        case .nextTableCell, .previousTableCell: .table
        }
    }
}

extension KeyCommand {
    /// Every command with a configurable shortcut. The defaults are the app's keys before
    /// keybindings existed (VS Code's where PLAN.md §2 asks for them).
    public static let catalog: [KeyCommand] = {
        typealias C = KeyChord
        let cmd: C.Modifiers = .command, shiftCmd: C.Modifiers = [.shift, .command]
        let optCmd: C.Modifiers = [.option, .command], ctrl: C.Modifiers = .control
        var list: [KeyCommand] = [
            .init("file.newFile", "New File…", .file, C("n", cmd)),
            .init("file.newFolder", "New Folder…", .file, C("n", shiftCmd)),
            .init("file.open", "Open…", .file, C("o", cmd)),
            .init("file.save", "Save", .file, C("s", cmd)),
            .init("file.saveAs", "Save As…", .file, C("s", shiftCmd)),
            .init("file.saveAll", "Save All", .file, C("s", optCmd)),
            .init("file.closeTab", "Close Tab", .file, C("w", cmd)),
            .init("file.closeAllTabs", "Close All Tabs", .file, C("w", optCmd)),
            .init("file.export", "Export…", .file, C("x", shiftCmd)),
            .init("file.exportAgain", "Export Again", .file, C("x", [.option, .shift, .command])),
            .init("file.exportSlides", "Export Slides as PDF…", .file, nil),
            .init("file.exportSlidesHTML", "Export Slides as HTML…", .file, nil),
            .init("file.localHistory", "Local History…", .file, nil),
            .init("file.compareWithFile", "Compare with File…", .file, nil),

            .init("edit.copyAsRichText", "Copy as Rich Text", .edit, C("c", [.option, .shift, .command])),
            .init("edit.pasteAsMarkdown", "Paste as Markdown", .edit, C("v", optCmd)),

            .init("go.file", "Go to File…", .go, C("p", cmd)),
            .init("go.nextTab", "Next Tab", .go, C(.tab, ctrl)),
            .init("go.previousTab", "Previous Tab", .go, C(.tab, [.control, .shift])),
            .init("go.commandPalette", "Command Palette…", .go, C("p", shiftCmd)),
            .init("go.line", "Go to Line…", .go, C("g", ctrl)),
            .init("go.heading", "Go to Heading…", .go, nil),
            .init("go.headingInWorkspace", "Go to Heading in Workspace…", .go, C("t", cmd)),
            .init("go.openLink", "Open Link at Caret", .go, nil),
            .init("go.nextProblem", "Next Problem", .go, C(.function(8), [])),
            .init("go.previousProblem", "Previous Problem", .go, C(.function(8), .shift)),
            .init("go.switchWorkspace", "Switch Workspace…", .go, C("w", [.control, .command])),
            .init("go.nextWorkspace", "Next Workspace", .go, C(.right, [.option, .command])),
            .init("go.previousWorkspace", "Previous Workspace", .go, C(.left, [.option, .command])),
            .init("go.newWorktree", "New Worktree…", .go, C("n", optCmd)),
            .init("go.removeWorktree", "Remove Worktree…", .go, nil),

            .init("format.bold", "Bold", .format, C("b", shiftCmd)),
            .init("format.italic", "Italic", .format, C("i", cmd)),
            .init("format.strikethrough", "Strikethrough", .format, nil),
            .init("format.inlineCode", "Inline Code", .format, nil),
            .init("format.bodyText", "Body Text", .format, C("0", optCmd)),
        ]
        for level in 1...6 {
            list.append(.init("format.heading\(level)", "Heading \(level)", .format, C(Character(String(level)), optCmd)))
        }
        list += [
            .init("format.moveSectionUp", "Move Section Up", .format, C(.up, [.control, .command])),
            .init("format.moveSectionDown", "Move Section Down", .format, C(.down, [.control, .command])),
            .init("format.toggleTask", "Toggle Task", .format, nil),
            .init("format.toggleComment", "Toggle Comment", .format, C("/", cmd)),
            .init("format.link", "Link", .format, C("k", cmd)),
            .init("format.insertFootnote", "Insert Footnote", .format, nil),
            .init("format.insertTable", "Insert Table", .format, nil),
            .init("format.formatTable", "Format Table", .format, C("f", [.option, .shift])),

            .init("view.sidebar", "Show/Hide Sidebar", .view, C("b", cmd)),
            .init("view.explorer", "Explorer", .view, C("e", shiftCmd)),
            .init("view.search", "Search", .view, C("f", shiftCmd)),
            .init("view.sourceControl", "Source Control", .view, C("g", [.control, .shift])),
            .init("view.replace", "Replace in Workspace", .view, C("h", shiftCmd)),
            .init("view.preview", "Show/Hide Preview", .view, C("v", shiftCmd)),
            .init("view.previewWithPandoc", "Preview with Pandoc", .view, nil),
            .init("view.lineNumbers", "Show/Hide Line Numbers", .view, nil),
            .init("view.liveMode", "Live Editing/Source", .view, nil),
            .init("view.outline", "Outline", .view, C("o", shiftCmd)),
            .init("view.terminal", "Show/Hide Terminal", .view, C("`", ctrl)),
            .init("view.newTerminal", "New Terminal", .view, C("`", [.control, .shift])),
            .init("view.moveTerminal", "Move Terminal to Editor Area/Panel", .view, nil),
            .init("view.panelPosition", "Move Panel Right/Bottom", .view, C("j", [.command, .option])),
            .init("view.arrange", "Arrange Workspace", .view, C("a", [.control, .command])),
            .init("view.splitEditor", "Split Editor Right/Unsplit", .view, C("\\", cmd)),
            .init("view.splitTerminal", "Split Terminal/Unsplit", .view, C("\\", shiftCmd)),
            .init("view.focusOtherPane", "Focus Other Pane", .view, C("\\", optCmd)),
            .init("view.zoomIn", "Zoom In", .view, C("+", cmd)),
            .init("view.zoomOut", "Zoom Out", .view, C("-", cmd)),
            .init("view.actualSize", "Actual Size", .view, C("0", cmd)),
        ]
        // The first four saved arrangements (View ▸ Arrangements); the ids are older than the name.
        for number in 1...4 {
            list.append(.init("view.layout\(number)", "Arrangement \(number)", .view, C(Character(String(number)), cmd)))
        }
        list += [
            .init("git.branches", "Branches…", .sourceControl, nil),
            .init("git.history", "Repository History…", .sourceControl, nil),
            .init("git.fileHistory", "Git History of This File", .sourceControl, nil),
            .init("git.fetch", "Fetch", .sourceControl, nil),
            .init("git.pull", "Pull", .sourceControl, nil),
            .init("git.push", "Push", .sourceControl, nil),
            .init("git.stash", "Stash Changes…", .sourceControl, nil),
        ]
        // Keys the editor handles itself (EditorAction); Tab and ⇧Tab are shared by places.
        list += [
            .init(EditorAction.moveLinesUp.rawValue, "Move Lines Up", .editor, C(.up, .option)),
            .init(EditorAction.moveLinesDown.rawValue, "Move Lines Down", .editor, C(.down, .option)),
            .init(EditorAction.continueList.rawValue, "Continue List or Quote", .editor, C(.return, [])),
            .init(EditorAction.nestListItem.rawValue, "Nest List Item", .editor, C(.tab, [])),
            .init(EditorAction.unnestListItem.rawValue, "Un-nest List Item", .editor, C(.tab, .shift)),
            .init(EditorAction.nextTableCell.rawValue, "Next Table Cell", .editor, C(.tab, [])),
            .init(EditorAction.previousTableCell.rawValue, "Previous Table Cell", .editor, C(.tab, .shift)),
        ]
        return list
    }()

    public static func named(_ id: String) -> KeyCommand? { catalog.first { $0.id == id } }
}

/// The user's changes to the default shortcuts, and what they resolve to.
public struct KeyBindings: Equatable, Sendable {
    /// Command ID → chord, or nil for "no shortcut". Commands not listed keep their default.
    /// IDs this version does not know are kept, so a newer version's file survives a round trip.
    public var overrides: [String: KeyChord?] = [:]

    public init(overrides: [String: KeyChord?] = [:]) {
        self.overrides = overrides
    }

    public func chord(for id: String) -> KeyChord? {
        if let override = overrides[id] { return override }
        return KeyCommand.named(id)?.defaultChord
    }

    private func chord(for command: KeyCommand) -> KeyChord? {
        if let override = overrides[command.id] { return override }
        return command.defaultChord
    }

    public func isCustomized(_ id: String) -> Bool {
        guard let override = overrides[id] else { return false }
        return override != KeyCommand.named(id)?.defaultChord
    }

    /// Sets a command's chord; setting it back to the default removes the override.
    public mutating func set(_ chord: KeyChord?, for id: String) {
        if chord == KeyCommand.named(id)?.defaultChord {
            overrides[id] = nil
        } else {
            overrides[id] = .some(chord)
        }
    }

    /// Chords on which known commands clash, with the IDs of the commands that clash there
    /// (catalog order). Editor actions for different places share a key without clashing
    /// (`KeyCommand.canShareKey`).
    public var conflicts: [KeyChord: [String]] {
        var users: [KeyChord: [KeyCommand]] = [:]
        for command in KeyCommand.catalog {
            if let chord = chord(for: command) { users[chord, default: []].append(command) }
        }
        var result: [KeyChord: [String]] = [:]
        for (chord, commands) in users where commands.count > 1 {
            let clashing = commands.filter { a in commands.contains { b in b.id != a.id && !a.canShareKey(with: b) } }
            if !clashing.isEmpty { result[chord] = clashing.map(\.id) }
        }
        return result
    }

    /// The commands that clash with `id` on its key, in catalog order (Settings' warning).
    public func conflicts(of id: String) -> [String] {
        guard let command = KeyCommand.named(id), let key = chord(for: command) else { return [] }
        return KeyCommand.catalog
            .filter { $0.id != id && chord(for: $0) == key && !command.canShareKey(with: $0) }
            .map(\.id)
    }

    // MARK: Editor keys

    /// The editor actions a key press triggers, in the order to try them (a table's before a
    /// list's); the first that applies at the caret takes the key, and when none does the text
    /// view gets it as usual.
    ///
    /// Empty when a menu or palette command has the chord too: NSApplication offers a key to the
    /// main menu's key equivalents before the text view's `keyDown`, and the menu keeps it even
    /// while its item is disabled, so the key is the menu's. This makes that rule explicit rather
    /// than left to event order: one key press never runs a menu command and an editor action
    /// both, and Settings shows the clash.
    public func editorActions(for chord: KeyChord) -> [EditorAction] {
        var actions: [(index: Int, action: EditorAction)] = []
        for command in KeyCommand.catalog where self.chord(for: command) == chord {
            guard let action = command.editorAction else { return [] }
            actions.append((actions.count, action))
        }
        return actions.sorted { ($0.action.place, $0.index) < ($1.action.place, $1.index) }.map(\.action)
    }

    /// What macOS (or the standard Edit, Window and Help menus) already uses this chord for; a
    /// warning, not a refusal.
    public static func reservedUse(of chord: KeyChord) -> String? {
        reserved[chord]
    }

    private static let reserved: [KeyChord: String] = {
        let cmd: KeyChord.Modifiers = .command, shiftCmd: KeyChord.Modifiers = [.shift, .command]
        return [
            KeyChord("q", cmd): "Quit", KeyChord("h", cmd): "Hide StarSlash",
            KeyChord("h", [.option, .command]): "Hide Others", KeyChord("m", cmd): "Minimize",
            KeyChord(",", cmd): "Settings", KeyChord("`", cmd): "Cycle Windows",
            KeyChord("w", shiftCmd): "Close Window", KeyChord(.tab, cmd): "Switch Apps (macOS)",
            KeyChord(.space, cmd): "Spotlight (macOS)", KeyChord("q", [.control, .command]): "Lock Screen (macOS)",
            KeyChord("f", [.control, .command]): "Full Screen",
            KeyChord("3", shiftCmd): "Screenshot (macOS)", KeyChord("4", shiftCmd): "Screenshot (macOS)",
            KeyChord("5", shiftCmd): "Screenshot (macOS)",
            KeyChord("c", cmd): "Copy", KeyChord("v", cmd): "Paste", KeyChord("x", cmd): "Cut",
            KeyChord("a", cmd): "Select All", KeyChord("z", cmd): "Undo", KeyChord("z", shiftCmd): "Redo",
            KeyChord("f", cmd): "Find", KeyChord("g", cmd): "Find Next", KeyChord("g", shiftCmd): "Find Previous",
            KeyChord("e", cmd): "Use Selection for Find", KeyChord("/", shiftCmd): "Help",
        ]
    }()

    // MARK: File

    /// The keybindings file: `{"version": 1, "bindings": {"file.save": "cmd+s", "view.sidebar": "none"}}`.
    /// Only changes from the defaults are written; `"none"` removes a shortcut.
    public static let fileName = "keybindings.json"
    public static let formatVersion = 1

    public struct Issue: Equatable, Sendable, CustomStringConvertible {
        public var command: String
        public var value: String
        /// The value is a key, but one that types, which the command may not take
        /// (`KeyCommand.accepts`).
        public var typesText = false
        public var description: String {
            typesText
                ? "“\(value)” for \(command) is a key that types; a shortcut needs ⌘, ⌃ or ⌥ (or an F-key). The default is used."
                : "“\(value)” for \(command) is not a key; the default is used."
        }
    }

    /// Reads a keybindings file. Entries that cannot be read, and keys that type given to a
    /// command that may not take them (`"format.bold": "b"`), are reported and ignored (the
    /// default applies); a file that is not a keybindings file at all throws.
    public static func decode(_ data: Data) throws -> (KeyBindings, [Issue]) {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let bindings = object["bindings"] as? [String: Any] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var result = KeyBindings()
        var issues: [Issue] = []
        for (id, value) in bindings {
            guard let text = value as? String else {
                issues.append(Issue(command: id, value: "\(value)"))
                continue
            }
            if text.trimmingCharacters(in: .whitespaces).lowercased() == "none" {
                result.overrides[id] = .some(nil)
            } else if let chord = KeyChord(text) {
                if let command = KeyCommand.named(id), !command.accepts(chord) {
                    issues.append(Issue(command: id, value: text, typesText: true))
                } else {
                    result.overrides[id] = .some(chord)
                }
            } else {
                issues.append(Issue(command: id, value: text))
            }
        }
        return (result, issues.sorted { $0.command < $1.command })
    }

    /// Pretty-printed, keys sorted, so the file diffs well in a synced or versioned folder.
    public func encoded() throws -> Data {
        var bindings: [String: String] = [:]
        for (id, chord) in overrides { bindings[id] = chord?.description ?? "none" }
        let object: [String: Any] = ["version": Self.formatVersion, "bindings": bindings]
        return try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
    }
}
