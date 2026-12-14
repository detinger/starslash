import AppKit
import GhosttyTheme
import StarSlashCore
import SwiftUI

/// Settings ▸ General: the sections of the Settings tab before Keyboard Shortcuts.
struct GeneralSettings: View {
    @Environment(WorkspaceModel.self) private var model

    private static var glassNote: String {
        if #available(macOS 26, *) { return "" }
        return " (on macOS 26 and later; translucent materials here)"
    }

    var body: some View {
        @Bindable var settings = model.settings
        @Bindable var model = model
        Group {
            if let error = settings.loadError ?? settings.saveError {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("Open \(SettingsFile.fileName)") { model.openSettingsFile() }
                        Button("Reload") { settings.load() }
                    }
                }
            }
            if !settings.issues.isEmpty {
                Section("Entries of \(SettingsFile.fileName) that were not used") {
                    ForEach(settings.issues, id: \.key) { issue in
                        Text(issue.description).foregroundStyle(.secondary)
                    }
                }
            }

            SettingsSection("Appearance", terms: ["skin", "theme", "dark", "light", "auto", "mode", "Liquid Glass", "toolbar", "buttons"], catalog: "Appearance") {
                Picker("Look", selection: $settings.skin) {
                    ForEach(AppSkin.allCases) { Text($0.title).tag($0.rawValue) }
                }
                if settings.skin == AppSkin.native.rawValue {
                    Picker("Appearance", selection: $settings.appearanceMode) {
                        ForEach(AppearanceMode.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    .pickerStyle(.segmented)
                    LabeledContent("Toolbar") {
                        HStack(spacing: 14) {
                            Toggle("Preview", isOn: $settings.toolbarPreview)
                            Toggle("Terminal", isOn: $settings.toolbarTerminal)
                            Toggle("Arrange", isOn: $settings.toolbarArrange)
                            Toggle("Export", isOn: $settings.toolbarExport)
                        }
                        .toggleStyle(.checkbox)
                    }
                }
                LabeledContent("Zoom") {
                    HStack(spacing: 8) {
                        Text(settings.zoom, format: .percent.precision(.fractionLength(0)))
                            .monospacedDigit()
                        Stepper("Zoom", value: Binding(get: { settings.zoom }, set: { settings.setZoom($0) }),
                                in: AppSettings.zoomRange, step: AppSettings.zoomStep)
                            .labelsHidden()
                        Button("Reset") { settings.resetZoom() }
                            .disabled(settings.zoom == 1)
                    }
                }
            } footer: {
                Text("Obsidianite is dark at all times. macOS is Light or Dark, or follows System Settings (Auto), and uses Liquid Glass\(Self.glassNote); Toolbar picks the buttons at its top right (their commands stay in the View and File menus). Zoom scales the editor, preview, terminal and sidebar. Keys: \(model.keys.label("in", "view.zoomIn")), \(model.keys.label("out", "view.zoomOut")), \(model.keys.label("actual size", "view.actualSize")).")
                    .foregroundStyle(.secondary)
            }

            SettingsSection("Editor", terms: ["Croatian", "dictionary", "spelling"], catalog: "Editor") {
                LabeledContent("Font size") {
                    HStack(spacing: 8) {
                        Text("\(Int(settings.editorFontSize)) pt").monospacedDigit()
                        Stepper("Font size", value: $settings.editorFontSize, in: 10...32, step: 1).labelsHidden()
                    }
                }
                LabeledContent("Line width") {
                    HStack(spacing: 8) {
                        // No `step:`: on macOS that draws a tick mark per step. Values snap to 20 pt.
                        Slider(value: Binding(get: { settings.editorColumnWidth },
                                              set: { settings.editorColumnWidth = ($0 / 20).rounded() * 20 }),
                               in: 480...1600)
                            .labelsHidden()
                            .frame(width: 180)
                        Text("\(Int(settings.editorColumnWidth)) pt")
                            .monospacedDigit()
                            .frame(width: 56, alignment: .trailing)
                    }
                }
                Toggle("Check spelling while typing", isOn: $settings.spellChecking)
                Toggle("Show line numbers", isOn: $settings.lineNumbers)
                LabeledContent("Croatian spelling") {
                    if Self.hasCroatianSpelling {
                        Text("Installed").foregroundStyle(.secondary)
                    } else {
                        HStack(spacing: 8) {
                            Text("Not installed").foregroundStyle(.secondary)
                            Button("Show Spelling Folder") { Self.showSpellingFolder() }
                        }
                    }
                }
                Toggle("Autosave", isOn: Binding(get: { model.autosave }, set: { _ in model.toggleAutosave() }))
            } footer: {
                Text(Self.hasCroatianSpelling
                     ? "The editor uses SF Mono throughout. Spelling detects Croatian and English text by itself."
                     : "The editor uses SF Mono throughout. macOS has no Croatian dictionary: put a Hunspell hr_HR.dic and hr_HR.aff (e.g. from LibreOffice’s dictionaries) in the Spelling folder and reopen the app; if macOS does not use it, check it under Spelling ▸ Set Up… in System Settings ▸ Keyboard ▸ Text Input.")
                    .foregroundStyle(.secondary)
            }

            SettingsSection("Layout", terms: ["panel", "below", "beside", "editor tabs", "move"], catalog: "Layout") {
                Picker("Panel", selection: $model.panelPosition) {
                    Text("Below the editor").tag(WorkspaceModel.PanelPosition.bottom)
                    Text("Beside the editor").tag(WorkspaceModel.PanelPosition.right)
                }
                Picker("New terminals", selection: $settings.newTerminalsInEditor) {
                    Text("In the panel").tag(false)
                    Text("As editor tabs").tag(true)
                }
            } footer: {
                Text("The terminal and output panel. Moving it (⌥⌘J, or the button in its header) keeps every terminal running. A terminal can also be a tab among the documents, and move between the editor and the panel (its tab's menu, or View ▸ Move Terminal); its programs keep running.")
                    .foregroundStyle(.secondary)
            }

            ArrangementSettings()

            SettingsSection("Preview", terms: ["style library", "CSS"], catalog: "Preview") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Style")
                    StyleCardGrid(choices: StyleCardChoice.preview(in: model.styleLibrary), selected: model.previewStyleName,
                                  minimumWidth: 160) { model.setPreviewStyle($0) }
                }
                Toggle("Use SF Mono for body text", isOn: $settings.previewMonospaced)
            }

            SettingsSection("Export", terms: ["styles", "folder", "mdx", "footer", "built-in", "Pandoc"], catalog: "Export") {
                StylesFolderSettings()
            } footer: {
                Text("Export styles are the app’s own (built in) and those in your styles folder: a folder of style folders, each with a style.css (HTML and the preview), style.tex (PDF) or reference.docx (Word), or an mdx library with a styles folder. A style of yours with a built-in style’s name replaces it. Copy a built-in style to start one. The built-in styles show a document’s footer: (front matter) at the bottom of each page.")
                    .foregroundStyle(.secondary)
            }

            SettingsSection("Terminal", terms: ["Ghostty", "import", "profiles", "command", "agent", "Claude Code", "Codex", "shell"], catalog: "Terminal") {
                LabeledContent("Font size") {
                    HStack(spacing: 8) {
                        Text("\(Int(settings.terminalFontSize)) pt").monospacedDigit()
                        Stepper("Font size", value: $settings.terminalFontSize, in: 8...28, step: 1).labelsHidden()
                    }
                }
                Picker("Theme", selection: $settings.terminalTheme) {
                    Text("Match the App").tag("")
                    Divider()
                    ForEach(TerminalThemes.names, id: \.self) { Text($0).tag($0) }
                }
                TextField("Font", text: $settings.terminalFontFamily, prompt: Text("SF Mono"))
                LabeledContent("Line spacing") {
                    HStack(spacing: 8) {
                        Text("\(Int(settings.terminalLineSpacing)) %").monospacedDigit()
                        Stepper("Line spacing", value: $settings.terminalLineSpacing, in: 0...50, step: 5).labelsHidden()
                    }
                }
                Picker("Cursor", selection: $settings.terminalCursorStyle) {
                    Text("Block").tag("block")
                    Text("Bar").tag("bar")
                    Text("Underline").tag("underline")
                }
                Toggle("Blinking cursor", isOn: $settings.terminalCursorBlink)
                GhosttyImportRow()
                LabeledContent("Profiles") {
                    Text(TerminalProfile.builtIn.map(\.name).joined(separator: ", ")).foregroundStyle(.secondary)
                }
                ForEach($model.customTerminalProfiles) { $profile in
                    HStack {
                        TextField("Name", text: $profile.name).frame(width: 120)
                        TextField("Command", text: Binding(
                            get: { profile.arguments.first ?? "" },
                            set: { profile.arguments = [$0] }), prompt: Text("swift test"))
                            .font(.system(.body, design: .monospaced))
                        Toggle("Agent", isOn: $profile.isAgent).toggleStyle(.checkbox)
                            .help("Track it in Terminals: running, wants attention, exited")
                        Button {
                            model.customTerminalProfiles.removeAll { $0.id == profile.id }
                        } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                    }
                }
                Button("Add Profile") {
                    model.customTerminalProfiles.append(TerminalProfile(name: "Command", kind: .custom, arguments: [""]))
                }
            } footer: {
                Text("A profile’s command runs in your login shell (\(ShellProgramLocator.userShell) -lc …) in the workspace’s folder. Claude Code and Codex are looked up in your shell’s PATH; nothing is passed to them, and their approval prompts stay as they are.")
                    .foregroundStyle(.secondary)
            }

            SettingsSection("Trusted repositories", terms: ["trust", "Git hooks", "filters", "worktree"]) {
                if model.trustedRepositories.isEmpty {
                    Text("None").foregroundStyle(.secondary)
                }
                ForEach(model.trustedRepositories, id: \.self) { repository in
                    LabeledContent {
                        Button("Don’t Trust") { model.setTrusted(repository, false) }
                    } label: {
                        Text((repository as NSString).abbreviatingWithTildeInPath)
                            .lineLimit(1).truncationMode(.head)
                            .help(repository)
                    }
                }
            } footer: {
                Text("Creating or removing a worktree runs a trusted repository’s Git hooks and filter programs; for other repositories hooks are off and filters must be trusted first. Trust is kept on this Mac only.")
                    .foregroundStyle(.secondary)
            }

            SettingsSection("Updates", terms: ["version", "GitHub", "release", "download", "check", "install"], catalog: "Updates") {
                UpdateSettings()
            } footer: {
                Text("Once a day \(Branding.productName) asks GitHub (api.github.com) whether there is a newer release; nothing about you or your documents is sent. A newer one shows “Update to …” in the status bar: clicking it downloads the release, checks that it is signed with \(Branding.productName)’s key, and installs it when the app restarts or quits.")
                    .foregroundStyle(.secondary)
            }

            SettingsSection("Settings file", terms: [SettingsFile.fileName, "JSON", "restore defaults", "reset"]) {
                LabeledContent("Saved in") {
                    Text((settings.fileURL.path as NSString).abbreviatingWithTildeInPath)
                        .lineLimit(1)
                        .truncationMode(.head)
                        .foregroundStyle(.secondary)
                        .help(settings.fileURL.path)
                }
                HStack {
                    Button("Open \(SettingsFile.fileName)") { model.openSettingsFile() }
                    Spacer()
                    Button("Restore Defaults") { settings.restoreDefaults() }
                }
            } footer: {
                Text("These settings are a file you can edit too, by hand or with an agent: only what differs from the defaults is in it, and a change applies when it is saved. Arrangements, terminal profiles and trusted repositories are kept on this Mac, outside it.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// Whether macOS has a Croatian spelling dictionary (a Hunspell one in ~/Library/Spelling
    /// shows up as `hr_HR`).
    static var hasCroatianSpelling: Bool {
        NSSpellChecker.shared.availableLanguages.contains { $0 == "hr" || $0.hasPrefix("hr_") }
    }

    /// ~/Library/Spelling in Finder (made if missing), where Hunspell dictionaries go.
    static func showSpellingFolder() {
        let folder = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Spelling", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(folder)
    }
}

/// Ghostty's built-in themes by name, sorted. The catalog's full list is not public; an empty
/// search returns it, and in case that ever changes every name contains a letter or a digit.
enum TerminalThemes {
    static let names: [String] = {
        var themes = GhosttyThemeCatalog.search("")
        if themes.isEmpty { themes = "abcdefghijklmnopqrstuvwxyz0123456789".flatMap { GhosttyThemeCatalog.search(String($0)) } }
        return Set(themes.map(\.name)).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }()
}

/// Settings ▸ General ▸ Terminal ▸ Import from Ghostty: takes the look of the user's Ghostty app
/// (theme, font, size, line spacing, cursor) once, and says what it left out and why.
private struct GhosttyImportRow: View {
    @Environment(WorkspaceModel.self) private var model
    @State private var report: String?

    var body: some View {
        LabeledContent("Ghostty") {
            VStack(alignment: .trailing, spacing: 4) {
                Button("Import from Ghostty") { importSettings() }
                    .help("Use the theme, font, size, line spacing and cursor of the Ghostty app. Nothing else is taken.")
                if let report {
                    Text(report).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                        .textSelection(.enabled)
                }
            }
        }
    }

    private func importSettings() {
        let files = GhosttyConfigImport.configFiles()
        let (result, read) = GhosttyConfigImport.read(files) { GhosttyThemeCatalog.theme(named: $0) != nil }
        guard !read.isEmpty else {
            report = "No Ghostty config found (looked in ~/.config/ghostty and ~/Library/Application Support/com.mitchellh.ghostty)."
            return
        }
        let settings = model.settings
        var taken: [String] = []
        if let theme = result.theme { settings.terminalTheme = theme; taken.append("theme \(theme)") }
        if let family = result.fontFamily { settings.terminalFontFamily = family; taken.append("font \(family)") }
        if let size = result.fontSize { settings.terminalFontSize = min(max(size.rounded(), 8), 28); taken.append("size \(Int(size))") }
        if let percent = result.cellHeightPercent { settings.terminalLineSpacing = Double(min(max(percent, 0), 50)); taken.append("line spacing \(percent) %") }
        if let style = result.cursorStyle { settings.terminalCursorStyle = style; taken.append("\(style) cursor") }
        if let blink = result.cursorBlink { settings.terminalCursorBlink = blink; taken.append(blink ? "blinking" : "not blinking") }
        var lines = [taken.isEmpty ? "Nothing to take from \(read.map(\.lastPathComponent).joined(separator: ", "))." : "Took " + taken.joined(separator: ", ") + "."]
        if !result.notTaken.isEmpty { lines.append("Left out: " + result.notTaken.joined(separator: "; ") + ".") }
        report = lines.joined(separator: "\n")
    }
}

/// Settings ▸ General ▸ Arrangements: the saved arrangements in order (the first four on ⌘1–⌘4).
private struct ArrangementSettings: View {
    @Environment(WorkspaceModel.self) private var model
    @State private var deleting: NamedArrangement?
    @State private var confirmRestore = false
    @State private var newName = ""

    var body: some View {
        SettingsSection("Arrangements", terms: ["layout", "arrange", "workspace", "window", "⌘1", "panes"]) {
            ForEach(Array(model.arrangements.enumerated()), id: \.element.id) { index, saved in
                HStack(spacing: 8) {
                    Text(index < 4 ? model.keys.symbols("view.layout\(index + 1)") ?? "" : "")
                        .foregroundStyle(.secondary)
                        .frame(width: 30, alignment: .leading)
                    TextField("Name", text: Binding(get: { saved.name }, set: { name in
                        if !name.trimmingCharacters(in: .whitespaces).isEmpty { model.renameArrangement(saved.id, to: name) }
                    }))
                    .textFieldStyle(.plain)
                    .accessibilityLabel("Name of arrangement \(index + 1)")
                    Button("Show") { model.apply(saved) }
                    Menu {
                        Button("Update with the Window as It Is") { model.updateArrangement(saved.id) }
                        Divider()
                        Button("Move Up") { model.moveArrangements(from: [index], to: index - 1) }
                            .disabled(index == 0)
                        Button("Move Down") { model.moveArrangements(from: [index], to: index + 2) }
                            .disabled(index == model.arrangements.count - 1)
                        Divider()
                        Button("Delete…", role: .destructive) { deleting = saved }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                }
            }
            HStack {
                TextField("New arrangement", text: $newName, prompt: Text("Name"))
                    .onSubmit(save)
                Button("Save the Window as It Is", action: save)
                    .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            HStack {
                Button("Arrange Workspace") { model.beginArranging() }
                Spacer()
                Button("Restore Defaults…") { confirmRestore = true }
            }
        } footer: {
            Text("Where the sidebar, editor, preview and panel are, their sizes, and which show. Click a name to rename it. View ▸ Arrange Workspace (\(model.keys.symbols("view.arrange") ?? "no key")) lets you drag the panes into place; the first four arrangements are on ⌘1–⌘4. Each workspace comes back as it was last arranged.")
                .foregroundStyle(.secondary)
        }
        .confirmationDialog("Delete the arrangement “\(deleting?.name ?? "")”?",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Delete", role: .destructive) { if let deleting { model.deleteArrangement(deleting.id) } }
        } message: {
            Text("The window stays as it is; only the saved arrangement goes.")
        }
        .confirmationDialog("Restore Writing, Research, Publishing and Agent?", isPresented: $confirmRestore) {
            Button("Restore") { model.restoreDefaultArrangements() }
        } message: {
            Text("They come back first, made from the window as it is now, replacing arrangements with those names. Your other arrangements stay.")
        }
    }

    private func save() {
        guard !newName.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        model.saveArrangement(named: newName)
        newName = ""
    }
}
