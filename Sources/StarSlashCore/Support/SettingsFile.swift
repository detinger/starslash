import Foundation

// The app's plain preferences as a file the user can edit (`settings.json` in Application
// Support), flat as VS Code's: `{"editor.fontSize": 18, "terminal.theme": "Dracula"}`. Only
// values that differ from the defaults are written. What runs programs or decides trust
// (terminal profiles, trusted repositories, agent hooks) is not in it; shortcuts have their own
// file (`keybindings.json`).

/// A setting's value as JSON has it.
public enum SettingValue: Equatable, Sendable, CustomStringConvertible {
    case bool(Bool)
    case number(Double)
    case text(String)

    public var bool: Bool? { if case .bool(let value) = self { value } else { nil } }
    public var number: Double? { if case .number(let value) = self { value } else { nil } }
    public var text: String? { if case .text(let value) = self { value } else { nil } }

    public var description: String {
        switch self {
        case .bool(let value): String(value)
        case .number(let value): value == value.rounded() && abs(value) < 1e15 ? String(Int(value)) : String(value)
        case .text(let value): "\"\(value)\""
        }
    }

    /// As JSON text: numbers in their shortest form (0.9, 18), strings escaped.
    func jsonText() throws -> String {
        switch self {
        case .bool(let value): return value ? "true" : "false"
        case .number(let value):
            return value == value.rounded() && abs(value) < 1e15 ? String(Int(value)) : String(value)
        case .text(let value):
            let data = try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .withoutEscapingSlashes])
            return String(decoding: data, as: UTF8.self)
        }
    }
}

/// One setting: its key in the file, where Settings shows it, what it does and what it takes.
public struct SettingDefinition: Sendable, Identifiable {
    public enum Kind: Sendable, Equatable {
        case bool
        case number(ClosedRange<Double>)
        case choice([String])
        case text
    }

    public let key: String
    public let section: String
    public let title: String
    public let summary: String
    public let kind: Kind
    public let defaultValue: SettingValue
    public var id: String { key }

    public init(_ key: String, _ section: String, _ title: String, _ summary: String, _ kind: Kind,
                _ defaultValue: SettingValue) {
        self.key = key
        self.section = section
        self.title = title
        self.summary = summary
        self.kind = kind
        self.defaultValue = defaultValue
    }

    /// `value` as this setting takes it: nil when it is the wrong kind or not one of the choices;
    /// a number out of range is brought into range (`clamped`).
    public func accept(_ value: SettingValue) -> (value: SettingValue, clamped: Bool)? {
        switch (kind, value) {
        case (.bool, .bool): return (value, false)
        case (.number(let range), .number(let number)):
            guard number.isFinite else { return nil }
            let kept = min(max(number, range.lowerBound), range.upperBound)
            return (.number(kept), kept != number)
        case (.choice(let choices), .text(let text)): return choices.contains(text) ? (value, false) : nil
        case (.text, .text): return (value, false)
        default: return nil
        }
    }

    /// What it takes, for messages and agents: "true or false", "10–32", "block, bar or underline".
    public var allowed: String {
        switch kind {
        case .bool: return "true or false"
        case .number(let range):
            return "\(SettingValue.number(range.lowerBound))–\(SettingValue.number(range.upperBound))"
        case .choice(let choices):
            let quoted = choices.map { "\"\($0)\"" }
            return quoted.count > 1 ? quoted.dropLast().joined(separator: ", ") + " or " + quoted.last! : quoted.joined()
        case .text: return "text"
        }
    }
}

public enum SettingsCatalog {
    /// Every setting the file can hold, in the order Settings shows them.
    public static let all: [SettingDefinition] = [
        .init("appearance.look", "Appearance", "Look",
              "obsidianite: dark at all times, flat cards. native: macOS colours, Light or Dark as appearance.mode says.",
              .choice(["obsidianite", "native"]), .text("obsidianite")),
        .init("appearance.mode", "Appearance", "Appearance",
              "The macOS look's Light or Dark: auto follows System Settings. Obsidianite is dark at all times.",
              .choice(["auto", "light", "dark"]), .text("auto")),
        .init("appearance.toolbarPreview", "Appearance", "Toolbar: Preview",
              "The macOS look's Preview button at the top right (the command stays in the View menu).", .bool, .bool(true)),
        .init("appearance.toolbarTerminal", "Appearance", "Toolbar: Terminal",
              "The macOS look's Terminal button at the top right.", .bool, .bool(true)),
        .init("appearance.toolbarArrange", "Appearance", "Toolbar: Arrange",
              "The macOS look's Arrange Workspace button at the top right.", .bool, .bool(true)),
        .init("appearance.toolbarExport", "Appearance", "Toolbar: Export",
              "The macOS look's Export button at the top right.", .bool, .bool(true)),
        .init("appearance.zoom", "Appearance", "Zoom",
              "Scales the editor, preview, terminal and sidebars (1 is 100 %; ⌘+ and ⌘− change it).",
              .number(0.5...2.5), .number(1)),
        .init("editor.fontSize", "Editor", "Font size", "The editor's body text in points; headings scale with it.",
              .number(10...32), .number(16)),
        .init("editor.lineWidth", "Editor", "Line width", "The readable column's width in points.",
              .number(480...1600), .number(760)),
        .init("editor.spellChecking", "Editor", "Check spelling while typing",
              "Marks misspelled words in prose (Croatian and English are told apart).", .bool, .bool(true)),
        .init("editor.lineNumbers", "Editor", "Show line numbers",
              "Numbers each line of the file in the margin left of the text.", .bool, .bool(false)),
        .init("editor.autosave", "Editor", "Autosave",
              "Saves 1.5 s after typing stops, in the background and on close or quit instead of asking.",
              .bool, .bool(true)),
        .init("preview.style", "Preview", "Style",
              "A style from the style library by name; empty for the default (Obsidianite).", .text, .text("")),
        .init("preview.monospacedBody", "Preview", "Use SF Mono for body text",
              "The preview's body text in SF Mono instead of SF Pro.", .bool, .bool(false)),
        .init("export.stylesFolder", "Export", "Styles folder",
              "A folder of your own export styles, beside the built-in ones (one of the same name replaces a built-in style); empty for the default: the Styles folder in Application Support.",
              .text, .text("")),
        .init("terminal.fontSize", "Terminal", "Font size", "Terminal text in points (the zoom applies on top).",
              .number(8...28), .number(19)),
        .init("terminal.theme", "Terminal", "Theme",
              "A Ghostty theme by name; empty to match the app.", .text, .text("")),
        .init("terminal.fontFamily", "Terminal", "Font", "A monospaced font family.", .text, .text("SF Mono")),
        .init("terminal.lineSpacing", "Terminal", "Line spacing", "Extra line height in percent.",
              .number(0...50), .number(15)),
        .init("terminal.cursorStyle", "Terminal", "Cursor", "The terminal cursor's shape.",
              .choice(["block", "bar", "underline"]), .text("bar")),
        .init("terminal.cursorBlink", "Terminal", "Blinking cursor", "Whether the terminal cursor blinks.",
              .bool, .bool(true)),
        .init("terminal.newTerminals", "Layout", "New terminals",
              "Where New Terminal opens one: in the panel, or as an editor tab.",
              .choice(["panel", "editor"]), .text("panel")),
        .init("updates.checkAutomatically", "Updates", "Check for updates automatically",
              "Once a day, asks GitHub whether there is a newer release; a new one shows “Update to …” in the status bar.",
              .bool, .bool(true)),
    ]

    public static func definition(_ key: String) -> SettingDefinition? { byKey[key] }

    private static let byKey = Dictionary(uniqueKeysWithValues: all.map { ($0.key, $0) })

    /// Settings the app had and no longer has: a file that still holds one is read without a word
    /// about it, and the next write leaves it out.
    public static let retired: Set<String> = [
        "editor.liveMode",  // Live editing, removed 2026-12-14
    ]
}

/// An entry of the file that could not be used as it is.
public struct SettingsIssue: Equatable, Sendable, CustomStringConvertible {
    public var key: String
    public var problem: String
    public var description: String { "\(key): \(problem)" }
}

public struct SettingsFile: Equatable, Sendable {
    public static let fileName = "settings.json"

    /// Values that differ from the defaults.
    public private(set) var values: [String: SettingValue] = [:]
    /// Entries that are not settings (an unknown key, a wrong value), kept as they were written so
    /// rewriting the file never drops them.
    private var others: [String: KeptJSON] = [:]

    public init() {}

    /// The value of `key`: the file's, else the default.
    public subscript(key: String) -> SettingValue? {
        values[key] ?? SettingsCatalog.definition(key)?.defaultValue
    }

    /// Sets `key` (nil or the default removes it from the file). A value the setting does not take
    /// is refused (false).
    @discardableResult
    public mutating func set(_ value: SettingValue?, for key: String) -> Bool {
        guard let definition = SettingsCatalog.definition(key) else { return false }
        others[key] = nil
        guard let value else { values[key] = nil; return true }
        guard let accepted = definition.accept(value) else { return false }
        values[key] = accepted.value == definition.defaultValue ? nil : accepted.value
        return true
    }

    /// Reads a settings file. Entries that are not settings, or hold what the setting does not
    /// take, are reported (their defaults apply) and kept for the next write; a number out of range
    /// is brought into range. `lenient`: the file has comments or other JSON5, so the app reads it
    /// but must not rewrite it (the comments would go).
    public static func decode(_ data: Data) throws -> (file: SettingsFile, issues: [SettingsIssue], lenient: Bool) {
        var lenient = false
        let object: Any
        if let strict = try? JSONSerialization.jsonObject(with: data) {
            object = strict
        } else {
            object = try JSONSerialization.jsonObject(with: data, options: .json5Allowed)
            lenient = true
        }
        guard let entries = object as? [String: Any] else { throw CocoaError(.fileReadCorruptFile) }
        var file = SettingsFile()
        var issues: [SettingsIssue] = []
        for (key, raw) in entries where !SettingsCatalog.retired.contains(key) {
            guard let definition = SettingsCatalog.definition(key) else {
                issues.append(.init(key: key, problem: "not a setting; it is left in the file"))
                file.others[key] = KeptJSON(raw)
                continue
            }
            guard let value = SettingValue(json: raw), let accepted = definition.accept(value) else {
                issues.append(.init(key: key, problem: "takes \(definition.allowed); the default is used"))
                file.others[key] = KeptJSON(raw)
                continue
            }
            if accepted.clamped {
                issues.append(.init(key: key, problem: "takes \(definition.allowed); \(accepted.value) is used"))
            }
            if accepted.value != definition.defaultValue { file.values[key] = accepted.value }
        }
        return (file, issues.sorted { $0.key < $1.key }, lenient)
    }

    /// One entry a line, keys sorted, as VS Code writes its settings (`"key": value`), so the file
    /// reads and diffs well. Written here rather than by JSONSerialization, which spells 0.9 as
    /// 0.90000000000000002 and puts a space before each colon.
    public func encoded() throws -> Data {
        var lines: [String: String] = [:]
        for (key, kept) in others { lines[key] = kept.text }
        for (key, value) in values { lines[key] = try value.jsonText() }
        guard !lines.isEmpty else { return Data("{\n}\n".utf8) }
        let entries = try lines.keys.sorted().map { key in "  \(try SettingValue.text(key).jsonText()): \(lines[key]!)" }
        return Data(("{\n" + entries.joined(separator: ",\n") + "\n}\n").utf8)
    }
}

/// As JSON has it: `true`, `18`, `"bar"` (agents send and get settings over the app's socket).
extension SettingValue: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else {
            self = .text(try container.decode(String.self))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .bool(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .text(let value): try container.encode(value)
        }
    }
}

/// Settings an agent asks to change (`starslash mcp`'s `change_settings`), checked as the file's
/// entries are: all or nothing, so a mistake in one leaves every setting as it was.
public enum SettingsChange {
    public struct Checked: Equatable, Sendable {
        /// The values as the settings take them (a number brought into range).
        public var values: [String: SettingValue] = [:]
        /// Numbers that were brought into range.
        public var notes: [String] = []
        /// Why entries were refused; when there are any, nothing is changed.
        public var problems: [String] = []
    }

    public static func check(_ changes: [String: SettingValue]) -> Checked {
        var checked = Checked()
        for key in changes.keys.sorted() {
            guard let value = changes[key] else { continue }
            guard let definition = SettingsCatalog.definition(key) else {
                checked.problems.append("\(key) is not a setting (get_settings lists them)")
                continue
            }
            guard let accepted = definition.accept(value) else {
                checked.problems.append("\(key) takes \(definition.allowed), not \(value)")
                continue
            }
            if accepted.clamped { checked.notes.append("\(key) takes \(definition.allowed); \(accepted.value) is used") }
            checked.values[key] = accepted.value
        }
        return checked
    }
}

extension SettingValue {
    /// From what JSONSerialization read; nil for null, arrays and objects.
    init?(json: Any) {
        if let number = json as? NSNumber {
            // JSON's true and false arrive as NSNumber too; CFBoolean tells them apart.
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                self = .bool(number.boolValue)
            } else {
                self = .number(number.doubleValue)
            }
        } else if let text = json as? String {
            self = .text(text)
        } else {
            return nil
        }
    }
}

/// A JSON value kept as it was read (for entries that are not settings), as JSON text.
private struct KeptJSON: Equatable, Sendable {
    let text: String

    init(_ value: Any) {
        if let scalar = SettingValue(json: value), let text = try? scalar.jsonText() {
            self.text = text
        } else {
            let data = try? JSONSerialization.data(withJSONObject: value,
                                                   options: [.fragmentsAllowed, .sortedKeys, .withoutEscapingSlashes])
            text = data.map { String(decoding: $0, as: UTF8.self) } ?? "null"
        }
    }
}
