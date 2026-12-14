import AppKit
import Foundation
import Observation
import StarSlashCore
import SwiftUI

/// User preferences, kept in `settings.json` (`SettingsFile` in core; its keys and what each takes
/// are `SettingsCatalog`). Settings shows and changes them; the user or an agent may edit the
/// file too: it is read again whenever the app becomes active and after it is saved in the app.
/// WorkspaceModel applies them to the editor, preview and terminal through `onChange`.
///
/// Like `keybindings.json`, an entry the app cannot use is listed in Settings and its default
/// applies, and a file that cannot be read is never overwritten: the settings stay as they were
/// until it is fixed. A file with comments is read but not rewritten (they would be lost).
@MainActor
@Observable
final class AppSettings {
    static let zoomRange: ClosedRange<Double> = 0.5...2.5
    static let zoomStep = 0.1
    /// Terminal defaults: 19 pt, 15% extra line height, a bar cursor.
    nonisolated static let defaultTerminalFontSize = 19.0
    nonisolated static let defaultTerminalLineSpacing = 15.0
    nonisolated static let defaultTerminalCursorStyle = "bar"

    // Each property is one key of the file (`key(of:)` below); the starting values are replaced
    // by the file's, or the catalog's defaults, in `init`.

    /// Whole-app zoom, like VS Code: ⌘+ / ⌘− / ⌘0.
    var zoom = 1.0 { didSet { changed("appearance.zoom") } }
    /// The app's look: `AppSkin` raw value.
    var skin = AppSkin.obsidianite.rawValue { didSet { changed("appearance.look") } }
    /// The macOS look's Light or Dark: `AppearanceMode` raw value.
    var appearanceMode = AppearanceMode.auto.rawValue { didSet { changed("appearance.mode") } }
    /// The macOS look's buttons at the toolbar's top right, each shown or not.
    var toolbarPreview = true { didSet { changed("appearance.toolbarPreview") } }
    var toolbarTerminal = true { didSet { changed("appearance.toolbarTerminal") } }
    var toolbarArrange = true { didSet { changed("appearance.toolbarArrange") } }
    var toolbarExport = true { didSet { changed("appearance.toolbarExport") } }
    /// Editor body size at 100% zoom; headings scale with it.
    var editorFontSize = 16.0 { didSet { changed("editor.fontSize") } }
    /// Readable column width at 100% zoom, in points.
    var editorColumnWidth = 760.0 { didSet { changed("editor.lineWidth") } }
    var spellChecking = true { didSet { changed("editor.spellChecking") } }
    /// Line numbers in the editor's left margin.
    var lineNumbers = false { didSet { changed("editor.lineNumbers") } }
    /// Edits are saved 1.5 s after typing stops, when the app goes to the background, and when a
    /// tab closes or the app quits (instead of asking).
    var autosave = true { didSet { changed("editor.autosave") } }
    /// A style of the style library by name; "" for the built-in one.
    var previewStyle = "" { didSet { changed("preview.style") } }
    /// The folder of the user's own export styles; "" for the default (Application Support's Styles).
    var stylesFolder = "" { didSet { changed("export.stylesFolder") } }
    /// Preview body font: SF Mono instead of SF Pro.
    var previewMonospaced = false { didSet { changed("preview.monospacedBody") } }
    var terminalFontSize = defaultTerminalFontSize { didSet { changed("terminal.fontSize") } }
    /// A Ghostty theme by name, or "" for the app's own colours.
    var terminalTheme = "" { didSet { changed("terminal.theme") } }
    var terminalFontFamily = "SF Mono" { didSet { changed("terminal.fontFamily") } }
    /// Extra line height in percent (Ghostty's adjust-cell-height).
    var terminalLineSpacing = defaultTerminalLineSpacing { didSet { changed("terminal.lineSpacing") } }
    /// block, bar or underline.
    var terminalCursorStyle = defaultTerminalCursorStyle { didSet { changed("terminal.cursorStyle") } }
    var terminalCursorBlink = true { didSet { changed("terminal.cursorBlink") } }
    /// New terminals open as editor tabs instead of in the panel.
    var newTerminalsInEditor = false { didSet { changed("terminal.newTerminals") } }
    /// Once a day, ask GitHub for a newer release (ADR 0012).
    var checkForUpdates = true { didSet { changed("updates.checkAutomatically") } }

    /// Entries of the file the app could not use as written (their defaults apply).
    private(set) var issues: [SettingsIssue] = []
    /// Why the file could not be read; while set, changes are not written.
    private(set) var loadError: String?
    private(set) var saveError: String?
    /// The file has comments or other JSON5: read, but changes made in the app are not written.
    private(set) var isReadOnly = false

    @ObservationIgnored var onChange: (() -> Void)?
    /// The app has written the file (an open tab of it reads it again).
    @ObservationIgnored var onWrite: ((URL) -> Void)?
    @ObservationIgnored private var file = SettingsFile()
    /// True while values from the file are shown: they are not written back.
    @ObservationIgnored private var showingFile = false
    /// `-editor.fontSize 18` on the command line: used, never written.
    @ObservationIgnored private var overrides: [String: SettingValue]
    @ObservationIgnored private var activationObserver: NSObjectProtocol?

    init() {
        overrides = Self.launchOverrides()
        migrateFromUserDefaults()
        load()
        // Picks up edits made in another editor, or by an agent.
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.load() }
        }
    }

    func zoomIn() { setZoom(zoom + Self.zoomStep) }
    func zoomOut() { setZoom(zoom - Self.zoomStep) }
    func resetZoom() { setZoom(1) }

    func setZoom(_ value: Double) {
        let clamped = min(max(value, Self.zoomRange.lowerBound), Self.zoomRange.upperBound)
        let rounded = (clamped * 10).rounded() / 10
        if rounded != zoom { zoom = rounded }
    }

    /// Every setting back to its default; entries that are not settings stay in the file. An
    /// unreadable file is first kept beside it as `settings.json.unreadable-<date>`.
    func restoreDefaults() {
        if loadError != nil, FileManager.default.fileExists(atPath: fileURL.path) {
            let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
            let kept = fileURL.deletingLastPathComponent()
                .appendingPathComponent("\(SettingsFile.fileName).unreadable-\(stamp)")
            do {
                try FileManager.default.moveItem(at: fileURL, to: kept)
            } catch {
                saveError = "The unreadable file could not be set aside (\(error.localizedDescription)); nothing was changed."
                return
            }
            file = SettingsFile()
            loadError = nil
            isReadOnly = false
        }
        for definition in SettingsCatalog.all { file.set(nil, for: definition.key) }
        issues.removeAll { SettingsCatalog.definition($0.key) != nil }
        overrides = [:]
        show(file)
        write()
    }

    // MARK: The file

    static var folder: URL {
        #if DEBUG
        // Visual checks run on a settings file of their own.
        if let path = ProcessInfo.processInfo.environment["STARSLASH_SETTINGS_FOLDER"], !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        #endif
        return AppPaths.applicationSupport
    }

    var fileURL: URL { Self.folder.appendingPathComponent(SettingsFile.fileName) }

    /// Reads the file and shows what it says; no file: the defaults.
    func load() {
        let url = fileURL
        guard FileManager.default.fileExists(atPath: url.path) else {
            file = SettingsFile()
            issues = []
            loadError = nil
            isReadOnly = false
            show(file)
            return
        }
        do {
            let (read, found, lenient) = try SettingsFile.decode(Data(contentsOf: url))
            file = read
            issues = found
            loadError = nil
            isReadOnly = lenient
            show(file)
        } catch {
            // The settings stay as they were (a half-typed edit must not reset the font size).
            loadError = "\(url.lastPathComponent) could not be read (\(Self.describe(error))). "
                + "The settings stay as they were, and changes are not saved, until the file is fixed."
        }
    }

    /// Writes the file now (Open settings.json makes one when there is none).
    func writeFile() { write() }

    private func write() {
        guard loadError == nil else {
            saveError = "Not saved: \(SettingsFile.fileName) could not be read; fix it, or Restore Defaults to set it aside."
            return
        }
        guard !isReadOnly else {
            saveError = "Not saved: \(SettingsFile.fileName) has comments, which writing it would remove. Change the setting in the file."
            return
        }
        do {
            try AppPaths.ensureDirectory(Self.folder)
            try file.encoded().write(to: fileURL, options: .atomic)
            saveError = nil
            onWrite?(fileURL)
        } catch {
            saveError = "Settings could not be saved to \(fileURL.path): \(error.localizedDescription)"
        }
    }

    /// The JSON parser's message names the line ("around line 3, column 5"); Cocoa's own does not.
    private static func describe(_ error: Error) -> String {
        let nsError = error as NSError
        return (nsError.userInfo[NSDebugDescriptionErrorKey] as? String) ?? nsError.localizedDescription
    }

    /// A setting changed in the app: written to the file, then applied.
    private func changed(_ key: String) {
        guard !showingFile, let value = value(of: key) else { return }
        overrides[key] = nil
        issues.removeAll { $0.key == key }
        file.set(value, for: key)
        write()
        onChange?()
    }

    /// Shows `file`'s values (and the command line's), without writing them back.
    private func show(_ file: SettingsFile) {
        showingFile = true
        var changed = false
        for definition in SettingsCatalog.all {
            let value = overrides[definition.key] ?? file[definition.key] ?? definition.defaultValue
            if self.value(of: definition.key) != value {
                assign(value, to: definition.key)
                changed = true
            }
        }
        showingFile = false
        if changed { onChange?() }
    }

    // MARK: Keys

    /// What `key` is now, as the app uses it (an agent's `get_settings`).
    func currentValue(_ key: String) -> SettingValue? { value(of: key) }

    /// Changes `key` as Settings does (written to the file, then applied). The value must be one
    /// the setting takes (`SettingDefinition.accept`).
    func set(_ value: SettingValue, for key: String) {
        guard self.value(of: key) != value else { return }
        assign(value, to: key)
    }

    /// Why a change would not be written now: the file cannot be read, or has comments.
    var writeBlocker: String? {
        if loadError != nil { return "\(SettingsFile.fileName) could not be read; it has to be fixed first (\(fileURL.path))" }
        if isReadOnly { return "\(SettingsFile.fileName) has comments, which writing it would remove; change it in the file (\(fileURL.path))" }
        return nil
    }

    private func value(of key: String) -> SettingValue? {
        switch key {
        case "appearance.look": .text(skin)
        case "appearance.mode": .text(appearanceMode)
        case "appearance.toolbarPreview": .bool(toolbarPreview)
        case "appearance.toolbarTerminal": .bool(toolbarTerminal)
        case "appearance.toolbarArrange": .bool(toolbarArrange)
        case "appearance.toolbarExport": .bool(toolbarExport)
        case "appearance.zoom": .number(zoom)
        case "editor.fontSize": .number(editorFontSize)
        case "editor.lineWidth": .number(editorColumnWidth)
        case "editor.spellChecking": .bool(spellChecking)
        case "editor.lineNumbers": .bool(lineNumbers)
        case "editor.autosave": .bool(autosave)
        case "preview.style": .text(previewStyle)
        case "preview.monospacedBody": .bool(previewMonospaced)
        case "export.stylesFolder": .text(stylesFolder)
        case "terminal.fontSize": .number(terminalFontSize)
        case "terminal.theme": .text(terminalTheme)
        case "terminal.fontFamily": .text(terminalFontFamily)
        case "terminal.lineSpacing": .number(terminalLineSpacing)
        case "terminal.cursorStyle": .text(terminalCursorStyle)
        case "terminal.cursorBlink": .bool(terminalCursorBlink)
        case "terminal.newTerminals": .text(newTerminalsInEditor ? "editor" : "panel")
        case "updates.checkAutomatically": .bool(checkForUpdates)
        default: nil
        }
    }

    private func assign(_ value: SettingValue, to key: String) {
        switch key {
        case "appearance.look": skin = value.text ?? skin
        case "appearance.mode": appearanceMode = value.text ?? appearanceMode
        case "appearance.toolbarPreview": toolbarPreview = value.bool ?? toolbarPreview
        case "appearance.toolbarTerminal": toolbarTerminal = value.bool ?? toolbarTerminal
        case "appearance.toolbarArrange": toolbarArrange = value.bool ?? toolbarArrange
        case "appearance.toolbarExport": toolbarExport = value.bool ?? toolbarExport
        case "appearance.zoom": zoom = value.number ?? zoom
        case "editor.fontSize": editorFontSize = value.number ?? editorFontSize
        case "editor.lineWidth": editorColumnWidth = value.number ?? editorColumnWidth
        case "editor.spellChecking": spellChecking = value.bool ?? spellChecking
        case "editor.lineNumbers": lineNumbers = value.bool ?? lineNumbers
        case "editor.autosave": autosave = value.bool ?? autosave
        case "preview.style": previewStyle = value.text ?? previewStyle
        case "preview.monospacedBody": previewMonospaced = value.bool ?? previewMonospaced
        case "export.stylesFolder": stylesFolder = value.text ?? stylesFolder
        case "terminal.fontSize": terminalFontSize = value.number ?? terminalFontSize
        case "terminal.theme": terminalTheme = value.text ?? terminalTheme
        case "terminal.fontFamily": terminalFontFamily = value.text ?? terminalFontFamily
        case "terminal.lineSpacing": terminalLineSpacing = value.number ?? terminalLineSpacing
        case "terminal.cursorStyle": terminalCursorStyle = value.text ?? terminalCursorStyle
        case "terminal.cursorBlink": terminalCursorBlink = value.bool ?? terminalCursorBlink
        case "terminal.newTerminals": newTerminalsInEditor = value.text == "editor"
        case "updates.checkAutomatically": checkForUpdates = value.bool ?? checkForUpdates
        default: break
        }
    }

    /// The UserDefaults keys the settings had before settings.json.
    private static let earlierKeys: [(old: String, key: String)] = [
        ("skin", "appearance.look"), ("zoom", "appearance.zoom"), ("editorFontSize", "editor.fontSize"),
        ("editorColumnWidth", "editor.lineWidth"), ("spellChecking", "editor.spellChecking"),
        ("autosave", "editor.autosave"), ("previewStyle", "preview.style"),
        ("previewMonospaced", "preview.monospacedBody"), ("terminalFontSize", "terminal.fontSize"),
        ("terminalTheme", "terminal.theme"), ("terminalFontFamily", "terminal.fontFamily"),
        ("terminalLineSpacing", "terminal.lineSpacing"), ("terminalCursorStyle", "terminal.cursorStyle"),
        ("terminalCursorBlink", "terminal.cursorBlink"), ("newTerminalsInEditor", "terminal.newTerminals"),
    ]

    /// `value` as `definition` takes it, from a UserDefaults value or a command-line string.
    private static func settingValue(_ raw: Any, for definition: SettingDefinition) -> SettingValue? {
        if definition.key == "terminal.newTerminals" {
            // Kept as a switch before settings.json.
            if let editor = raw as? Bool { return .text(editor ? "editor" : "panel") }
        }
        switch definition.kind {
        case .bool:
            if let string = raw as? String {
                switch string.lowercased() {
                case "yes", "true", "1": return .bool(true)
                case "no", "false", "0": return .bool(false)
                default: return nil
                }
            }
            return (raw as? Bool).map(SettingValue.bool)
        case .number:
            if let string = raw as? String { return Double(string).map(SettingValue.number) }
            return (raw as? NSNumber).map { .number($0.doubleValue) }
        case .choice, .text:
            return (raw as? String).map(SettingValue.text)
        }
    }

    /// Once: the settings as they were kept in UserDefaults become the first settings.json.
    /// Those defaults are left in place, so an earlier build still finds them.
    private func migrateFromUserDefaults() {
        let marker = "settingsFileMigrated"
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: marker) else { return }
        defaults.set(true, forKey: marker)
        guard !FileManager.default.fileExists(atPath: fileURL.path) else { return }
        // The app's own domain only: not the command line's `-key value` arguments.
        let domain = Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName
        let stored = defaults.persistentDomain(forName: domain) ?? [:]
        var migrated = SettingsFile()
        for (old, key) in Self.earlierKeys {
            guard let raw = stored[old], let definition = SettingsCatalog.definition(key),
                  let value = Self.settingValue(raw, for: definition) else { continue }
            migrated.set(value, for: key)
        }
        guard !migrated.values.isEmpty else { return }
        file = migrated
        write()
    }

    /// `-appearance.zoom 1` (or an earlier key, `-zoom 1`) on the command line.
    private static func launchOverrides() -> [String: SettingValue] {
        let arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        var overrides: [String: SettingValue] = [:]
        let names = SettingsCatalog.all.map { ($0.key, $0.key) } + earlierKeys.map { ($0.old, $0.key) }
        for (name, key) in names {
            guard let raw = arguments[name], let definition = SettingsCatalog.definition(key),
                  let value = settingValue(raw, for: definition), let accepted = definition.accept(value) else { continue }
            overrides[key] = accepted.value
        }
        return overrides
    }
}

extension AppSettings {
    /// App chrome font scaled by the zoom (sizes are macOS points at 100%).
    func font(_ size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
        .system(size: size * zoom, weight: weight, design: design)
    }

    /// Native controls (popups, buttons, text fields) come in a few sizes only: the one nearest
    /// the zoom, so they grow and shrink with the text around them.
    var controlSize: ControlSize {
        switch zoom {
        case ..<0.85: .small
        case ..<1.2: .regular
        case ..<1.3: .large
        default: .extraLarge
        }
    }
}
