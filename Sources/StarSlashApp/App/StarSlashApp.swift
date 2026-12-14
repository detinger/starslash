import AppKit
import StarSlashCore
import SwiftUI

@main
struct StarSlashApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    // Made when SwiftUI first needs it (State's initial value for an @Observable class is taken
    // lazily), after NSApplication exists: the model's settings may set NSApp.appearance.
    @State private var model = WorkspaceModel.shared

    var body: some Scene {
        Window(Branding.productName, id: "main") {
            // A new look rebuilds the window's views, so every colour is resolved again.
            ContentView().id(model.settings.skin)
                .environment(model)
                .tint(Color.themeAccent)
                .frame(minWidth: 760, minHeight: 480)
                .containerBackground(Color.themeBackground, for: .window)
        }
        // The title area stays (it is what pushes the toolbar items to the trailing edge), but the
        // title itself is empty: see ContentView.
        .windowToolbarStyle(.unified(showsTitle: true))
        .defaultSize(width: 1280, height: 820)
        .commands { WorkspaceCommands(model: model) }

        Window("About \(Branding.productName)", id: "about") {
            AboutView()
                .tint(Color.themeAccent)
                .containerBackground(Color.themeBackground, for: .window)
        }
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)
        .restorationBehavior(.disabled)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        Self.applyDevelopmentIconIfUnbundled()
        AppTheme.applyAppearance()
        installZoomShortcuts()
        NSApp.activate()
        WorkspaceModel.shared.restoreOpenDocuments()
        UpdateController.shared.launched()
        // `swift run` passes paths as plain arguments; Finder/CLI opens arrive via application(_:open:).
        let args = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("-") }
        let urls = args.map { URL(fileURLWithPath: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
        if !urls.isEmpty { WorkspaceModel.shared.open(urls) }
        #if DEBUG
        DebugSnapshot.scheduleIfRequested()
        DebugBenchmark.scheduleIfRequested()
        DebugKeyScript.runIfRequested()
        #endif
    }

    /// `swift run` starts a bare executable with no bundle, so the Dock and the About window would
    /// show the generic icon. In that case only, load the icon from the source tree, from the same
    /// places Scripts/build-app.sh copies it from. The built app uses its bundled icon.
    private static func applyDevelopmentIconIfUnbundled() {
        let iconFile = "\(Branding.productName).icns"
        guard Bundle.main.url(forResource: Branding.productName, withExtension: "icns") == nil else { return }
        // <repo>/Sources/StarSlashApp/App/StarSlashApp.swift → <repo>
        let repo = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        for candidate in [repo.appendingPathComponent("Resources/App/\(iconFile)"), repo.appendingPathComponent(iconFile)] {
            if let image = NSImage(contentsOf: candidate) {
                NSApp.applicationIconImage = image
                return
            }
        }
    }

    /// ⌘+ / ⌘= / ⌘− / ⌘0 on any keyboard layout, and before the terminal sees them (Ghostty
    /// would otherwise zoom only itself). The View menu shows the same commands.
    /// The zoom commands' keys (Settings ▸ Keyboard), caught before the focused view: a terminal
    /// would take ⌘+ and ⌘− for its own font size. A command without a key is left alone.
    private func installZoomShortcuts() {
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard let typed = KeyChord(event: event) else { return event }
            let model = WorkspaceModel.shared
            let settings = model.settings
            let commands: [(String, () -> Void)] = [
                ("view.zoomIn", settings.zoomIn), ("view.zoomOut", settings.zoomOut), ("view.actualSize", settings.resetZoom),
            ]
            for (id, action) in commands where model.keys.chord(id)?.isPressed(by: typed) == true {
                action()
                return nil
            }
            return event
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        WorkspaceModel.shared.open(urls)
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        WorkspaceModel.shared.reconcileAll()
        UpdateController.shared.checkIfDue()
    }

    func applicationDidResignActive(_ notification: Notification) {
        WorkspaceModel.shared.flushAutosaves()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        WorkspaceModel.shared.persistOpenDocuments()
        WorkspaceModel.shared.terminals.terminateAll()
        UpdateController.shared.installAtQuit()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let running = WorkspaceModel.shared.terminals.runningProgramNames()
        if !running.isEmpty {
            let alert = NSAlert()
            alert.messageText = "Quit and stop running terminal programs?"
            alert.informativeText = "Still running: \(Array(Set(running)).sorted().joined(separator: ", "))."
            alert.addButton(withTitle: "Quit")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        }
        let model = WorkspaceModel.shared
        let dirty = model.allSessions.filter(\.isDirty)
        guard !dirty.isEmpty else { return .terminateNow }
        // Always keep recovery copies first, whatever the user chooses.
        for session in dirty { _ = try? RecoveryStore.save(session.text, for: session.url, kind: .unsavedBuffer) }
        // With Autosave on, the user's own edits are saved without asking; an agent's edit the
        // user has not typed after still asks. A failed save keeps the app open.
        let quiet = dirty.filter(model.savesWithoutAsking)
        let asking = dirty.filter { !model.savesWithoutAsking($0) }
        if asking.isEmpty {
            Task { sender.reply(toApplicationShouldTerminate: await model.save(quiet)) }
            return .terminateLater
        }

        let alert = NSAlert()
        alert.messageText = asking.count == 1
            ? "Save changes to “\(asking[0].displayName)” before quitting?"
            : "You have unsaved changes in \(asking.count) documents."
        alert.informativeText = "If you quit without saving, \(Branding.productName) offers to restore the unsaved text next time you open these files."
        alert.addButton(withTitle: "Save All")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Quit Without Saving")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            Task { sender.reply(toApplicationShouldTerminate: await model.saveAll()) }
            return .terminateLater
        case .alertSecondButtonReturn:
            return .terminateCancel
        default:
            guard !quiet.isEmpty else { return .terminateNow }
            Task { sender.reply(toApplicationShouldTerminate: await model.save(quiet)) }
            return .terminateLater
        }
    }
}

struct WorkspaceCommands: Commands {
    let model: WorkspaceModel
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About \(Branding.productName)") { openWindow(id: "about") }
            Button("Check for Updates…") { UpdateActions.checkNow() }
            Divider()
            Button("Install Command Line Tool…") { CommandLineToolActions.show() }
        }
        // Settings is a tab of the main window (SettingsPage), not a window of its own.
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { model.showSettings() }
                .keyboardShortcut(",", modifiers: .command)
        }
        CommandGroup(replacing: .newItem) {
            Button("New File…") { model.beginNewFile() }
                .keyboardShortcut(command: "file.newFile", in: model.keys)
            Button("New Folder…") { model.beginNewFolder() }
                .keyboardShortcut(command: "file.newFolder", in: model.keys)
                .disabled(model.newItemFolder == nil)
            Button("New Slide Deck…") { model.beginNewSlideDeck() }
            Menu("New from Template") {
                ForEach(model.templates) { template in
                    Button(template.name) { model.beginNewFile(from: template) }
                        .help(template.url.path)
                }
                if model.templates.isEmpty {
                    Button("No Templates") {}.disabled(true)
                }
                Divider()
                Button("Open Templates Folder") { model.openTemplatesFolder() }
            }
            Divider()
            Button("Open…") { model.openFolderPanel() }
                .keyboardShortcut(command: "file.open", in: model.keys)
            Menu("Open Recent") {
                ForEach(model.recentURLs, id: \.self) { url in
                    Button(url.lastPathComponent) { model.open([url]) }
                        .help(url.path)
                }
                if !model.recentURLs.isEmpty { Divider() }
                Button("Clear Menu") { model.clearRecents() }
                    .disabled(model.recentURLs.isEmpty)
            }
        }
        // ⌘P is Quick Open (PLAN.md §2); the app has nothing to print.
        CommandGroup(replacing: .printItem) {}
        CommandMenu("Go") {
            Button("Go to File…") { model.showPalette("") }
                .keyboardShortcut(command: "go.file", in: model.keys)
            Button("Next Tab") { model.activateAdjacentTab(1) }
                .keyboardShortcut(command: "go.nextTab", in: model.keys)
                .disabled(model.tabs.count < 2)
            Button("Previous Tab") { model.activateAdjacentTab(-1) }
                .keyboardShortcut(command: "go.previousTab", in: model.keys)
                .disabled(model.tabs.count < 2)
            Button("Command Palette…") { model.showPalette(">") }
                .keyboardShortcut(command: "go.commandPalette", in: model.keys)
            Divider()
            Button("Switch Workspace…") { model.showPalette("~") }
                .keyboardShortcut(command: "go.switchWorkspace", in: model.keys)
            Button("Next Workspace") { model.switchToAdjacentWorkspace(1) }
                .keyboardShortcut(command: "go.nextWorkspace", in: model.keys)
                .disabled(model.workspaceState.workspaces.count < 2)
            Button("Previous Workspace") { model.switchToAdjacentWorkspace(-1) }
                .keyboardShortcut(command: "go.previousWorkspace", in: model.keys)
                .disabled(model.workspaceState.workspaces.count < 2)
            Button("Close Workspace") { model.closeWorkspace(model.activeWorkspaceID) }
                .disabled(model.workspaceState.workspaces.count < 2)
            Button("New Worktree…") { model.beginNewWorktree() }
                .keyboardShortcut(command: "go.newWorktree", in: model.keys)
                .disabled(model.roots.isEmpty)
            Button("Remove Worktree…") { model.removeShownWorktree() }
                .keyboardShortcut(command: "go.removeWorktree", in: model.keys)
                .disabled(model.activeWorkspaceEntry?.branch == nil)
            Divider()
            Button("Go to Line…") { model.showPalette(":") }
                .keyboardShortcut(command: "go.line", in: model.keys)
                .disabled(model.activeSession == nil)
            Button("Go to Heading…") { model.showPalette("@") }
                .keyboardShortcut(command: "go.heading", in: model.keys)
                .disabled(model.activeSession == nil)
            Button("Go to Heading in Workspace…") { model.showPalette("#") }
                .keyboardShortcut(command: "go.headingInWorkspace", in: model.keys)
                .disabled(model.roots.isEmpty)
            Button("Open Link at Caret") { model.openLinkAtCaret() }
                .keyboardShortcut(command: "go.openLink", in: model.keys)
                .disabled(model.activeSession == nil)
            Divider()
            // F8 and ⇧F8, as in VS Code.
            Button("Next Problem") { model.goToProblem(next: true) }
                .keyboardShortcut(command: "go.nextProblem", in: model.keys)
                .disabled(model.activeSession == nil)
            Button("Previous Problem") { model.goToProblem(next: false) }
                .keyboardShortcut(command: "go.previousProblem", in: model.keys)
                .disabled(model.activeSession == nil)
        }
        CommandGroup(replacing: .saveItem) {
            Button("Save") { model.saveActive() }
                .keyboardShortcut(command: "file.save", in: model.keys)
                .disabled(model.activeSession == nil)
            Button("Save As…") { model.saveActiveAs() }
                .keyboardShortcut(command: "file.saveAs", in: model.keys)
                .disabled(model.activeSession == nil)
            Button("Save All") { Task { _ = await model.saveAll() } }
                .keyboardShortcut(command: "file.saveAll", in: model.keys)
                .disabled(!model.sessions.contains(where: \.isDirty))
            Button("Close Tab") { model.closeActiveTab() }
                .keyboardShortcut(command: "file.closeTab", in: model.keys)
                .disabled(model.activeTab == nil && model.editorSplit == nil)
            Button("Close All Tabs") { model.closeAllTabs() }
                .keyboardShortcut(command: "file.closeAllTabs", in: model.keys)
                .disabled(model.sessions.isEmpty && model.workspaceViewers.isEmpty)
            Divider()
            Button("Export…") { model.showExport() }
                .keyboardShortcut(command: "file.export", in: model.keys)
                .disabled(model.activeSession == nil)
            Button("Export Again") { model.exportAgain() }
                .keyboardShortcut(command: "file.exportAgain", in: model.keys)
                .disabled(!model.canExportAgain)
            Button("Export Slides as PDF…") { model.exportSlidesAsPDF() }
                .keyboardShortcut(command: "file.exportSlides", in: model.keys)
                .disabled(!model.activeIsMarp)
            Button("Export Slides as HTML…") { model.exportSlidesAsHTML() }
                .keyboardShortcut(command: "file.exportSlidesHTML", in: model.keys)
                .disabled(!model.activeIsMarp)
            Button("Local History…") { model.showLocalHistory() }
                .keyboardShortcut(command: "file.localHistory", in: model.keys)
                .disabled(model.activeSession == nil)
            Button("Compare with File…") { model.showLocalHistory(choosingFile: true) }
                .keyboardShortcut(command: "file.compareWithFile", in: model.keys)
                .disabled(model.activeSession == nil)
            Toggle("Autosave", isOn: Binding(get: { model.autosave }, set: { _ in model.toggleAutosave() }))
        }
        CommandGroup(after: .pasteboard) {
            Button("Copy as Rich Text") { model.copyAsRichText() }
                .keyboardShortcut(command: "edit.copyAsRichText", in: model.keys)
                .disabled(model.activeSession == nil)
            Button("Paste as Markdown") { model.pasteAsMarkdown() }
                .keyboardShortcut(command: "edit.pasteAsMarkdown", in: model.keys)
                .disabled(model.activeSession == nil)
        }
        CommandGroup(after: .undoRedo) {
            Button("Undo \(model.search.lastReplace?.title ?? "Replace")") { model.undoLastReplace() }
                .disabled(model.search.lastReplace == nil || model.search.isReplacing)
        }
        TextEditingCommands()
        // ⌘B stays Toggle Sidebar (VS Code keys, PLAN.md §2), so Bold is ⇧⌘B.
        CommandMenu("Source Control") {
            let repository = model.commandRepository
            let busy = model.gitWriting || repository?.operation != nil
            Button("Branches…") { if let repository { model.showBranches(in: repository.root) } }
                .keyboardShortcut(command: "git.branches", in: model.keys)
                .disabled(repository == nil)
            Button("Repository History…") { if let repository { model.showHistory(in: repository.root) } }
                .keyboardShortcut(command: "git.history", in: model.keys)
                .disabled(repository == nil)
            Button("Git History of This File") { model.showHistoryOfActiveDocument() }
                .keyboardShortcut(command: "git.fileHistory", in: model.keys)
                .disabled(model.activeSession.flatMap { model.git.repository(for: $0.url) } == nil)
            Divider()
            Button("Fetch") { if let repository { model.fetch(in: repository.root) } }
                .keyboardShortcut(command: "git.fetch", in: model.keys)
                .disabled(repository == nil || model.gitWriting)
            Button("Pull") { if let repository { model.pull(in: repository.root) } }
                .keyboardShortcut(command: "git.pull", in: model.keys)
                .disabled(repository?.upstream == nil || busy)
            Button(repository != nil && repository?.upstream == nil ? "Publish Branch…" : "Push") {
                if let repository { model.pushOrPublish(in: repository) }
            }
            .keyboardShortcut(command: "git.push", in: model.keys)
            .disabled(repository?.branch == nil || busy)
            Divider()
            Button("Stash Changes…") { if let repository { model.stashChanges(in: repository.root) } }
                .keyboardShortcut(command: "git.stash", in: model.keys)
                .disabled(repository?.entries.isEmpty != false || busy)
            Button("Show Source Control") { model.sidebarMode = .sourceControl; model.showSidebar = true }
        }
        CommandMenu("Format") {
            Group {
                Button("Bold") { model.toggle(.bold) }
                    .keyboardShortcut(command: "format.bold", in: model.keys)
                Button("Italic") { model.toggle(.italic) }
                    .keyboardShortcut(command: "format.italic", in: model.keys)
                Button("Strikethrough") { model.toggle(.strikethrough) }
                    .keyboardShortcut(command: "format.strikethrough", in: model.keys)
                Button("Inline Code") { model.toggle(.code) }
                    .keyboardShortcut(command: "format.inlineCode", in: model.keys)
                Divider()
                Menu("Heading") {
                    Button("Body Text") { model.setHeading(0) }
                        .keyboardShortcut(command: "format.bodyText", in: model.keys)
                    ForEach(1...6, id: \.self) { level in
                        Button("Heading \(level)") { model.setHeading(level) }
                            .keyboardShortcut(command: "format.heading\(level)", in: model.keys)
                    }
                }
                Button("Move Section Up") { model.moveSection(down: false) }
                    .keyboardShortcut(command: "format.moveSectionUp", in: model.keys)
                Button("Move Section Down") { model.moveSection(down: true) }
                    .keyboardShortcut(command: "format.moveSectionDown", in: model.keys)
                Button("Toggle Task") { model.toggleTask() }
                    .keyboardShortcut(command: "format.toggleTask", in: model.keys)
                Button("Toggle Comment") { model.toggleComment() }
                    .keyboardShortcut(command: "format.toggleComment", in: model.keys)
                Divider()
                Button("Link") { model.insertLink() }
                    .keyboardShortcut(command: "format.link", in: model.keys)
                Button("Insert Footnote") { model.insertFootnote() }
                    .keyboardShortcut(command: "format.insertFootnote", in: model.keys)
                Button("Bibliography File…") { model.chooseBibliography() }
                CitationStyleMenu(model: model)
                Divider()
                Button("Insert Table") { model.insertTable() }
                    .keyboardShortcut(command: "format.insertTable", in: model.keys)
                Button("Format Table") { model.formatTables() }
                    .keyboardShortcut(command: "format.formatTable", in: model.keys)
            }
            .disabled(model.activeSession == nil)
        }
        CommandGroup(after: .sidebar) {
            Button(model.showSidebar ? "Hide Sidebar" : "Show Sidebar") { model.showSidebar.toggle() }
                .keyboardShortcut(command: "view.sidebar", in: model.keys)
            Button("Explorer") { model.toggleSidebar(.explorer) }
                .keyboardShortcut(command: "view.explorer", in: model.keys)
            Button("Search") { model.showSearch() }
                .keyboardShortcut(command: "view.search", in: model.keys)
            Button("Source Control") { model.toggleSidebar(.sourceControl) }
                .keyboardShortcut(command: "view.sourceControl", in: model.keys)
            Button("Replace in Workspace") { model.showReplace() }
                .keyboardShortcut(command: "view.replace", in: model.keys)
            Button(model.showPreview ? "Hide Preview" : "Show Preview") { model.showPreview.toggle() }
                .keyboardShortcut(command: "view.preview", in: model.keys)
            Button("Preview with Pandoc") { model.previewWithPandoc() }
                .keyboardShortcut(command: "view.previewWithPandoc", in: model.keys)
                .disabled(model.activeSession == nil || model.isRenderingWithPandoc)
            Button(model.settings.lineNumbers ? "Hide Line Numbers" : "Show Line Numbers") { model.toggleLineNumbers() }
                .keyboardShortcut(command: "view.lineNumbers", in: model.keys)
            Toggle("Live Editing", isOn: Binding(get: { model.settings.liveMode }, set: { model.settings.liveMode = $0 }))
                .keyboardShortcut(command: "view.liveMode", in: model.keys)
            Button(model.isArranging ? "Done Arranging" : "Arrange Workspace") { model.toggleArranging() }
                .keyboardShortcut(command: "view.arrange", in: model.keys)
            Menu("Arrangements") {
                ForEach(Array(model.arrangements.enumerated()), id: \.element.id) { index, saved in
                    if index < 4 {
                        Button(saved.name) { model.apply(saved) }
                            .keyboardShortcut(command: "view.layout\(index + 1)", in: model.keys)
                    } else {
                        Button(saved.name) { model.apply(saved) }
                    }
                }
                Divider()
                Button("Save Arrangement…") { model.arrangementNameRequest = .init(arrangement: nil, name: "") }
                Menu("Update Arrangement") {
                    ForEach(model.arrangements) { saved in
                        Button(saved.name) { model.updateArrangement(saved.id) }
                    }
                }
                .disabled(model.arrangements.isEmpty)
            }
            Button(model.editorSplit == nil ? "Split Editor Right" : "Unsplit Editor") { model.toggleEditorSplit() }
                .keyboardShortcut(command: "view.splitEditor", in: model.keys)
                .disabled(model.editorSplit == nil && model.tabs.isEmpty)
            Button("Focus Other Pane") { model.focusOtherPane() }
                .keyboardShortcut(command: "view.focusOtherPane", in: model.keys)
                .disabled(model.editorSplit == nil && model.terminals.split == nil)
            Button("Outline") { model.toggleSidebar(.outline) }
                .keyboardShortcut(command: "view.outline", in: model.keys)
            Button(model.showBottomPanel ? "Hide Terminal" : "Show Terminal") { model.toggleTerminal() }
                .keyboardShortcut(command: "view.terminal", in: model.keys)
            Button("New Terminal") { model.openTerminal(at: nil) }
                .keyboardShortcut(command: "view.newTerminal", in: model.keys)
            Button(model.terminalToMove?.inEditor == true ? "Move Terminal to Panel" : "Move Terminal to Editor Area") { model.moveTerminal() }
                .keyboardShortcut(command: "view.moveTerminal", in: model.keys)
                .disabled(model.terminalToMove == nil)
            Button(model.terminals.split == nil ? "Split Terminal" : "Unsplit Terminal") { model.toggleTerminalSplit() }
                .keyboardShortcut(command: "view.splitTerminal", in: model.keys)
            Button(model.panelPosition == .right ? "Move Panel to the Bottom" : "Move Panel to the Right") { model.togglePanelPosition() }
                .keyboardShortcut(command: "view.panelPosition", in: model.keys)
            Divider()
            Button("Zoom In") { model.settings.zoomIn() }
                .keyboardShortcut(command: "view.zoomIn", in: model.keys)
            Button("Zoom Out") { model.settings.zoomOut() }
                .keyboardShortcut(command: "view.zoomOut", in: model.keys)
            Button("Actual Size") { model.settings.resetZoom() }
                .keyboardShortcut(command: "view.actualSize", in: model.keys)
            Divider()
        }
    }
}

/// Format ▸ Citation Style: Pandoc's default, Zotero's styles (a checkmark on the document's),
/// the document's own style when it is not one of them, and Other….
private struct CitationStyleMenu: View {
    let model: WorkspaceModel

    var body: some View {
        Menu("Citation Style") {
            Toggle("Default (Chicago Author-Date)", isOn: Binding(get: { model.currentCitationStyle == nil },
                                                                  set: { _ in model.useCitationStyle(nil) }))
            if let other = model.otherCitationStyle {
                Toggle(other, isOn: .constant(true)).disabled(true)
            }
            Divider()
            if model.citationStyles.isEmpty {
                Button("No Styles in ~/Zotero/styles") {}.disabled(true)
            }
            ForEach(model.citationStyles) { style in
                Toggle(style.title, isOn: Binding(get: { model.isCurrentCitationStyle(style) },
                                                  set: { _ in model.useCitationStyle(style.url) }))
            }
            Divider()
            Button("Other…") { model.chooseCitationStyle() }
        }
    }
}
