import AppKit
import StarSlashCore
import SwiftUI

/// The user's shortcuts (Settings ▸ Keyboard). Menus and the command palette read their keys here;
/// the editor reads `bindings` on each key press it could handle itself (`EditorAction`, through
/// `EditorRegistry.keyBindings`), so a change applies at once, in every open document.
///
/// Stored in `keybindings.json` (`KeyBindings.decode`/`encoded`): by default in Application
/// Support; the user may move it to a folder of their choice, e.g. a synced one, since PLAN.md §6
/// counts keybindings as portable settings. Only that folder's path is machine-local (UserDefaults).
/// A file that cannot be read is never overwritten: the defaults apply and Settings says why
/// until the file is fixed or the user resets it explicitly.
@MainActor
@Observable
final class KeyBindingStore {
    private(set) var bindings = KeyBindings()
    /// Entries of the file that are not keys (shown in Settings; their defaults apply).
    private(set) var issues: [KeyBindings.Issue] = []
    /// Why the file could not be read; while set, changes are not saved.
    private(set) var loadError: String?
    private(set) var saveError: String?

    private static let folderKey = "keybindingsFolder"

    var folder: URL {
        #if DEBUG
        // Visual checks run on a keybindings file of their own (DebugSnapshot, DebugKeyScript).
        if let path = ProcessInfo.processInfo.environment["STARSLASH_KEYBINDINGS_FOLDER"], !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        #endif
        return UserDefaults.standard.string(forKey: Self.folderKey).map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? AppPaths.applicationSupport
    }

    var fileURL: URL { folder.appendingPathComponent(KeyBindings.fileName) }
    var usesDefaultFolder: Bool { UserDefaults.standard.string(forKey: Self.folderKey) == nil }

    @ObservationIgnored private var activationObserver: NSObjectProtocol?

    init() {
        load()
        // Picks up edits made in another editor or arriving through sync.
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.load() }
        }
    }

    // MARK: Reading

    func chord(_ id: String) -> KeyChord? { bindings.chord(for: id) }

    func shortcut(_ id: String) -> KeyboardShortcut? { chord(id).flatMap(KeyboardShortcut.init) }

    /// ⇧⌘X, or nil when the command has no shortcut (for the palette).
    func symbols(_ id: String) -> String? { chord(id)?.symbols }

    /// "Explorer (⇧⌘E)", or just "Explorer" without a shortcut (for help tags).
    func label(_ title: String, _ id: String) -> String {
        symbols(id).map { "\(title) (\($0))" } ?? title
    }

    // MARK: Changing

    func set(_ chord: KeyChord?, for id: String) {
        var changed = bindings
        changed.set(chord, for: id)
        apply(changed)
    }

    func reset(_ id: String) {
        var changed = bindings
        changed.overrides[id] = nil
        apply(changed)
    }

    /// Back to the defaults; also the way out of an unreadable file, which is first kept beside
    /// it as `keybindings.json.unreadable-<date>` rather than overwritten.
    func resetAll() {
        if loadError != nil, FileManager.default.fileExists(atPath: fileURL.path) {
            let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
            let kept = fileURL.deletingLastPathComponent()
                .appendingPathComponent("\(KeyBindings.fileName).unreadable-\(stamp)")
            do {
                try FileManager.default.moveItem(at: fileURL, to: kept)
            } catch {
                saveError = "The unreadable file could not be set aside (\(error.localizedDescription)); nothing was changed."
                return
            }
        }
        loadError = nil
        issues = []
        apply(KeyBindings())
    }

    private func apply(_ changed: KeyBindings) {
        bindings = changed
        save()
    }

    // MARK: File

    func load() {
        let url = fileURL
        guard FileManager.default.fileExists(atPath: url.path) else {
            bindings = KeyBindings()
            issues = []
            loadError = nil
            return
        }
        do {
            let (loaded, found) = try KeyBindings.decode(Data(contentsOf: url))
            bindings = loaded
            issues = found
            loadError = nil
        } catch {
            bindings = KeyBindings()
            issues = []
            loadError = "\(url.lastPathComponent) could not be read (\(error.localizedDescription)). "
                + "The default shortcuts apply; the file is left as it is."
        }
    }

    private func save() {
        guard loadError == nil else { return }
        do {
            try AppPaths.ensureDirectory(folder)
            try bindings.encoded().write(to: fileURL, options: .atomic)
            saveError = nil
        } catch {
            saveError = "Shortcuts could not be saved to \(fileURL.path): \(error.localizedDescription)"
        }
    }

    /// Uses `folder` from now on: its keybindings file if it has one, otherwise the current
    /// shortcuts are written there. Nil returns to Application Support (same rule).
    func moveFile(to folder: URL?) {
        if let folder {
            UserDefaults.standard.set(folder.standardizedFileURL.path, forKey: Self.folderKey)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.folderKey)
        }
        let current = bindings
        if FileManager.default.fileExists(atPath: fileURL.path) {
            load()
        } else {
            loadError = nil
            issues = []
            apply(current)
        }
    }
}

extension KeyboardShortcut {
    init?(_ chord: KeyChord) {
        let key: KeyEquivalent
        switch chord.key {
        case .character(let character): key = KeyEquivalent(character)
        case .tab: key = .tab
        case .up: key = .upArrow
        case .down: key = .downArrow
        case .left: key = .leftArrow
        case .right: key = .rightArrow
        case .return: key = .return
        case .escape: key = .escape
        case .delete: key = .delete
        case .space: key = .space
        case .home: key = .home
        case .end: key = .end
        case .pageUp: key = .pageUp
        case .pageDown: key = .pageDown
        case .function(let number):
            guard let scalar = UnicodeScalar(NSF1FunctionKey + number - 1) else { return nil }
            key = KeyEquivalent(Character(scalar))
        }
        var modifiers: EventModifiers = []
        if chord.modifiers.contains(.command) { modifiers.insert(.command) }
        if chord.modifiers.contains(.shift) { modifiers.insert(.shift) }
        if chord.modifiers.contains(.option) { modifiers.insert(.option) }
        if chord.modifiers.contains(.control) { modifiers.insert(.control) }
        self.init(key, modifiers: modifiers)
    }
}

extension KeyChord {
    /// The chord a key press makes, for Settings' recorder and the editor's keys alike (the rule
    /// is `KeyChord(keyCode:characters:unmodified:modifiers:)` in core). The key is the unshifted
    /// character of the current keyboard layout, with ⇧ kept as a modifier: ⇧⌘= rather than ⌘+.
    /// Key-down and key-up events only.
    init?(event: NSEvent) {
        self.init(keyCode: event.keyCode, characters: event.charactersIgnoringModifiers,
                  unmodified: event.characters(byApplyingModifiers: []), modifiers: Modifiers(event.modifierFlags))
    }
}

extension KeyChord.Modifiers {
    init(_ flags: NSEvent.ModifierFlags) {
        self = []
        if flags.contains(.command) { insert(.command) }
        if flags.contains(.shift) { insert(.shift) }
        if flags.contains(.option) { insert(.option) }
        if flags.contains(.control) { insert(.control) }
    }
}

extension View {
    /// The command's current shortcut from Settings ▸ Keyboard, or none.
    func keyboardShortcut(command id: String, in keys: KeyBindingStore) -> some View {
        keyboardShortcut(keys.shortcut(id))
    }
}
