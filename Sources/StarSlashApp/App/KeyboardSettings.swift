import AppKit
import StarSlashCore
import SwiftUI

/// Settings ▸ Keyboard Shortcuts: every command with a configurable shortcut (KeyCommand.catalog),
/// grouped like the menus, then the keys the editor handles itself (Editor). Click a shortcut and
/// press keys to change it; Delete removes it, Esc cancels. Clashes with another command or with
/// macOS are shown, not refused. The Settings tab's search matches a title, a shortcut or a
/// group's name.
struct KeyboardSettings: View {
    @Environment(WorkspaceModel.self) private var model
    @Environment(\.settingsSearch) private var search
    @State private var confirmReset = false

    var body: some View {
        let keys = model.keys
        // "keyboard" or "shortcuts" shows them all.
        let showsAll = search.matches("Keyboard Shortcuts", ["keys", "keybindings"])
        Group {
            if let error = keys.loadError ?? keys.saveError {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("Reload") { keys.load() }
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([keys.fileURL]) }
                    }
                }
            }
            if !keys.issues.isEmpty {
                Section("Entries that were ignored") {
                    ForEach(keys.issues, id: \.command) { issue in
                        Text(issue.description).foregroundStyle(.secondary)
                    }
                }
            }

            ForEach(KeyCommand.Category.allCases, id: \.self) { category in
                let commands = KeyCommand.catalog.filter { $0.category == category && (showsAll || matches($0)) }
                if !commands.isEmpty {
                    Section {
                        ForEach(commands) { command in
                            KeyCommandRow(command: command)
                        }
                    } header: {
                        // Alone among other sections while searching: say what they are.
                        Text(search.isEmpty ? category.rawValue : "\(category.rawValue) shortcuts")
                    } footer: {
                        if category == .editor {
                            Text("Keys the editor handles itself. Each acts only where it applies (the selected lines; a list item, quote or table outside fenced code); elsewhere the key does what it does in any text field. Turn Return, Tab or ⇧Tab off (Delete while recording) and it only types; move it to a key with ⌘, ⌃ or ⌥ and that key does it instead. A key a menu command also has stays the menu’s.")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            SettingsSection("Keyboard shortcuts file",
                            terms: [KeyBindings.fileName, "folder", "sync", "restore defaults", "reset", "keys", "shortcuts"]) {
                LabeledContent("Saved in") {
                    Text((keys.fileURL.path as NSString).abbreviatingWithTildeInPath)
                        .lineLimit(1)
                        .truncationMode(.head)
                        .foregroundStyle(.secondary)
                        .help(keys.fileURL.path)
                }
                HStack {
                    Button("Choose Folder…") { chooseFolder() }
                    if !keys.usesDefaultFolder {
                        Button("Use Application Support") { keys.moveFile(to: nil) }
                    }
                    Spacer()
                    Button("Restore All Defaults") { confirmReset = true }
                        .disabled(keys.bindings.overrides.isEmpty && keys.loadError == nil)
                }
            } footer: {
                Text("Only your changes are saved. Put the file in a synced folder to use the same shortcuts on another Mac; a folder that already has one switches to it.")
                    .foregroundStyle(.secondary)
            }
        }
        .confirmationDialog("Restore all default shortcuts?", isPresented: $confirmReset) {
            Button("Restore Defaults", role: .destructive) { keys.resetAll() }
        } message: {
            Text(keys.loadError == nil
                 ? "Your changed shortcuts are removed."
                 : "The unreadable file is kept beside the new one as keybindings.json.unreadable-<date>.")
        }
    }

    /// Every word of the search in the command's title or group, or the search is its shortcut
    /// (typed as symbols, ⇧⌘E, or as letters, E).
    private func matches(_ command: KeyCommand) -> Bool {
        guard !search.isEmpty else { return true }
        if search.matches([command.title, command.category.rawValue]) { return true }
        guard let symbols = model.keys.symbols(command.id) else { return false }
        let query = search.words.joined()
        return symbols.localizedCaseInsensitiveContains(query) || symbols.contains(query.uppercased())
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Use Folder"
        panel.message = "Keep \(KeyBindings.fileName) in this folder. If it already has one, its shortcuts are used."
        panel.directoryURL = model.keys.folder
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.keys.moveFile(to: url)
    }
}

private struct KeyCommandRow: View {
    @Environment(WorkspaceModel.self) private var model
    let command: KeyCommand

    var body: some View {
        let keys = model.keys
        let chord = keys.chord(command.id)
        LabeledContent {
            HStack(spacing: 6) {
                if keys.bindings.isCustomized(command.id) {
                    Button { keys.reset(command.id) } label: { Image(systemName: "arrow.uturn.backward") }
                        .buttonStyle(.borderless)
                        .help("Use the default" + (command.defaultChord.map { " (\($0.symbols))" } ?? " (none)"))
                }
                ShortcutRecorder(command: command, chord: chord) { keys.set($0, for: command.id) }
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(command.title)
                if let warning = warning(for: chord) {
                    Text(warning).font(.caption).foregroundStyle(.orange)
                }
            }
        }
    }

    private func warning(for chord: KeyChord?) -> String? {
        guard let chord else { return nil }
        let others = model.keys.bindings.conflicts(of: command.id).compactMap(KeyCommand.named)
        if !others.isEmpty {
            let names = others.map(\.title).joined(separator: ", ")
            // A menu command and an editor key on one chord: the menu takes it (KeyBindings.editorActions).
            if command.editorAction == nil, others.allSatisfy({ $0.editorAction != nil }) {
                return "The editor’s \(names) has this key too; this command takes it."
            }
            if command.editorAction != nil, others.contains(where: { $0.editorAction == nil }) {
                return "Also used by \(names); the menu command takes the key."
            }
            return "Also used by \(names); only one of them will work."
        }
        if let reserved = KeyBindings.reservedUse(of: chord) {
            return "macOS uses \(chord.symbols) for \(reserved)."
        }
        return nil
    }
}

/// A shortcut field: shows the chord; click it, then press the new keys. Delete removes the
/// shortcut (for an editor key: turns it off), Esc (or clicking again) cancels. A key without ⌘,
/// ⌃ or ⌥ (other than F-keys) is refused, since it would stop that key from typing; the one
/// exception is the command's own default, so Return, Tab and ⇧Tab can be given back to the
/// editor's list and table keys (`KeyCommand.accepts`).
private struct ShortcutRecorder: View {
    let command: KeyCommand
    let chord: KeyChord?
    let onChange: (KeyChord?) -> Void
    @State private var recording = false
    @State private var monitor: Any?
    @State private var refused = false

    var body: some View {
        Button {
            recording ? stop() : start()
        } label: {
            Text(recording ? (refused ? refusedHint : "Type shortcut…") : (chord?.symbols ?? noneText))
                .monospacedDigit()
                .foregroundStyle(recording ? Color.accentColor : (chord == nil ? Color.secondary : Color.primary))
                .frame(minWidth: 110)
        }
        .accessibilityLabel(recording ? "Recording shortcut" : "Shortcut \(chord?.symbols ?? noneText.lowercased())")
        .onDisappear { stop() }
    }

    /// An editor key without a key is off: the key it had only types.
    private var noneText: String { command.editorAction == nil ? "None" : "Off" }

    private var refusedHint: String {
        guard let own = command.defaultChord, !own.isUsableAsShortcut else { return "Add ⌘, ⌃ or ⌥" }
        return "Add ⌘, ⌃ or ⌥, or \(own.symbols)"
    }

    private func start() {
        stop()
        recording = true
        refused = false
        // A local monitor sees the keys before the menus do, so ⌘S is recorded instead of saving.
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated { handle(event) }
            return nil
        }
    }

    private func handle(_ event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if flags.isEmpty, event.keyCode == 53 { stop(); return }                       // Esc
        if flags.isEmpty, event.keyCode == 51 || event.keyCode == 117 {                // Delete
            onChange(nil)
            stop()
            return
        }
        guard let chord = KeyChord(event: event), command.accepts(chord) else {
            refused = true
            NSSound.beep()
            return
        }
        onChange(chord)
        stop()
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = false
    }
}
