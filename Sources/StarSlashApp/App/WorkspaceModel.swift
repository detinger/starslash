import AppKit
import GhosttyTerminal
import Observation
import StarSlashCore
import SwiftUI
import UniformTypeIdentifiers

enum BottomPanelTab: String, CaseIterable, Identifiable {
    case terminal = "Terminal"
    case output = "Output"
    var id: String { rawValue }
}

struct OutputLine: Identifiable {
    let id = UUID()
    let date = Date()
    let text: String
    let isError: Bool
}

/// Window-level state: workspaces, open documents, panel layout, preview and export.
/// One instance for the main window in P0 (multi-window arrives in P1).
///
/// A workspace (`WorkspaceState`, stored in `workspaces.json`) is a set of folders with its own
/// tabs, active document and search: the folders the user opened, or one worktree of a
/// repository. One is shown at a time; `roots`, `sessions` and `activeSessionID` are the shown
/// one's. Switching changes only what is shown: documents of other workspaces stay open, with
/// their unsaved text, undo and selection; no Git command runs and no process is touched.
@MainActor
@Observable
final class WorkspaceModel {
    /// The earlier bundle identifier's defaults are copied first (ADR 0011): the model's
    /// properties read them as it is made, whoever asks for it first.
    static let shared: WorkspaceModel = {
        DefaultsMigration.run()
        return WorkspaceModel()
    }()

    /// The shown workspace's folders.
    private(set) var roots: [URL] = []
    /// Every open document, of every workspace.
    private(set) var allSessions: [DocumentSession] = []
    /// The workspace each open document belongs to.
    private var sessionOwners: [DocumentSession.ID: UUID] = [:]
    /// The shown workspace's open documents, in tab order (`tabs` has its terminals too).
    var sessions: [DocumentSession] {
        let id = workspaceState.activeWorkspace
        return allSessions.filter { sessionOwners[$0.id] == id }
    }
    /// Every workspace's editor tabs in order: its documents and the terminals that are editor
    /// tabs (`EditorTab`). A document is added when it opens and goes when it closes; a terminal
    /// when it moves in or out of the editor, or ends.
    private(set) var tabOrder: [EditorTab] = []
    /// Every workspace's files open in viewer tabs (images, PDFs, office files: `ViewerKind`).
    private(set) var viewers: [ViewerFile] = []
    /// The shown workspace's tabs, in order.
    var tabs: [EditorTab] {
        let id = workspaceState.activeWorkspace
        return tabOrder.filter { tab in
            switch tab {
            case .document(let document): sessionOwners[document] == id
            case .terminal(let terminal):
                (terminals.session(terminal)?.workspaceID ?? terminals.stoppedEntry(terminal)?.workspaceID) == id
            case .viewer(let viewer): self.viewer(viewer)?.workspaceID == id
            case .settings: settingsTabWorkspace == id
            }
        }
    }
    /// The workspace whose tabs have the Settings tab (there is one for the app).
    private(set) var settingsTabWorkspace: UUID?
    /// The Settings tab's search; kept while the tab is closed.
    var settingsQuery = WorkspaceModel.initialSettingsQuery
    /// A part of the Settings tab to scroll to once it shows (`showSettings(at:)`).
    var settingsJump: SettingsGroup?
    /// The shown workspace's active tab: the focused pane's when the editor is split.
    private(set) var activeTab: EditorTab? {
        didSet { if let id = activeTab?.documentID { lastDocument[activeWorkspaceID] = id } }
    }
    /// The active tab's document; nil when the active tab is a terminal, so document commands
    /// (save, export, format …) are off then.
    var activeSessionID: DocumentSession.ID? { activeTab?.documentID }
    /// The shown workspace's split editor (nil: one editor pane): the tab each pane shows and the
    /// pane with the focus, whose tab is always `activeTab`. A tab shows in one pane at most
    /// (`SplitPanes`): a document has one editor on its one buffer, a terminal one surface. Each
    /// workspace keeps its own split of documents in `workspaceState` (`persistOpenDocuments`).
    private(set) var editorSplit: SplitPanes<EditorTab>?

    private(set) var workspaceState = WorkspaceState() {
        didSet { if workspaceState.workspaces != oldValue.workspaces || workspaceState.activeWorkspace != oldValue.activeWorkspace { updateWorkspaceEntries() } }
    }
    var activeWorkspaceID: UUID { workspaceState.activeWorkspace }
    /// Worktrees of the repositories in the workspaces' folders (`refreshWorktrees`).
    private(set) var worktrees: [GitWorktrees.Worktree] = [] { didSet { updateWorkspaceEntries() } }
    /// The same worktrees, one list per repository (main worktree first).
    private(set) var worktreeGroups: [[GitWorktrees.Worktree]] = []
    /// The switcher's entries (⌃⌘W), kept current rather than computed in views.
    private(set) var workspaceEntries: [WorkspaceSwitcher.Entry] = []
    /// The New Worktree sheet, when shown (WorktreeActions.swift).
    var newWorktreeRequest: NewWorktreeRequest?
    var mergeRequest: MergeRequest?
    /// The Branches and History sheets, when shown (GitActions.swift, GitSheets.swift).
    var branchRequest: BranchRequest?
    var historyRequest: HistoryRequest?
    /// The user's own terminal profiles (Settings ▸ General ▸ Terminal); the built-in ones are
    /// `TerminalProfile.builtIn`. Machine-local.
    var customTerminalProfiles: [TerminalProfile] = WorkspaceModel.loadCustomProfiles() {
        didSet {
            if let data = try? JSONEncoder().encode(customTerminalProfiles) {
                UserDefaults.standard.set(data, forKey: "terminalProfiles")
            }
        }
    }
    /// Programs found for profiles, by name (`ShellProgramLocator`), for this run.
    @ObservationIgnored var locatedPrograms: [String: URL] = [:]
    /// Repositories (canonical common Git directories) whose hooks and filters may run for
    /// worktree actions (ADR 0008, point 3). Machine-local; Settings ▸ General lists them.
    var trustedRepositories: [String] = UserDefaults.standard.stringArray(forKey: "trustedRepositories") ?? [] {
        didSet { UserDefaults.standard.set(trustedRepositories, forKey: "trustedRepositories") }
    }
    /// Source Control: the commit message being written, by repository root path.
    var commitMessages: [String: String] = [:]
    /// The last commit made here, by repository root path ("Committed abc1234 Summary").
    var lastCommits: [String: String] = [:]
    /// Repositories (by root path) whose Commit button amends the last commit (Amend Last
    /// Commit…): the commit being amended, and the message draft it replaced (restored after).
    var amending: [String: Amending] = [:]
    struct Amending { var head: String; var draft: String? }
    /// Canonical common Git directory (trust key) of each repository root, looked up once.
    var repositoryIDs: [String: String] = [:]
    /// A Git write is running (they run one at a time).
    var gitWriting = false
    /// Workspaces whose documents have been reopened (others are, the first time they are shown).
    @ObservationIgnored private var restoredWorkspaces: Set<UUID> = []
    /// Workspaces whose documents are being reopened: their stored tabs are not rewritten meanwhile.
    @ObservationIgnored private var restoringWorkspaces: Set<UUID> = []
    /// Terminals that were editor tabs when the app quit (stopped now), by workspace: they become
    /// tabs after the workspace's documents reopen, so documents keep coming first.
    @ObservationIgnored private var pendingTerminalTabs: [UUID: [UUID]] = [:]
    /// Each workspace's document that was last the active tab (`contextDocument`).
    @ObservationIgnored private var lastDocument: [UUID: DocumentSession.ID] = [:]
    /// Each workspace's active tab and split as last shown in this run, terminal tabs included,
    /// for switching back to it. The store keeps documents only: terminals come back stopped.
    @ObservationIgnored private var tabLayouts: [UUID: (active: EditorTab?, split: SplitPanes<EditorTab>?)] = [:]
    @ObservationIgnored private var storeMustNotSave = false
    @ObservationIgnored private var appearanceObservation: NSKeyValueObservation?
    @ObservationIgnored private var storeSaveFailed = false
    @ObservationIgnored private var worktreeRefresh: Task<Void, Never>?
    /// The repositories' common Git directories (found by `refreshWorktrees`), watched so that
    /// commits and branches made in any worktree refresh the switcher and the Git status.
    @ObservationIgnored private var repositoryDirectories: [URL] = []
    @ObservationIgnored private var watchedPaths: [String] = []

    /// Workbench layout (VS Code-like): activity bar, sidebar card, editor card, bottom card.
    /// Sidebar and preview visibility persist across launches; the bottom panel does not, so a
    /// launch never starts a shell by itself. The sidebar shows one view at a time: files, search,
    /// outline, source control, preview style or export.
    enum SidebarMode: String { case explorer, search, outline, sourceControl, previewStyle, export, snippets, terminals }
    var showSidebar = UserDefaults.standard.object(forKey: "showSidebar") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showSidebar, forKey: "showSidebar") }
    }
    var sidebarMode = UserDefaults.standard.string(forKey: "sidebarMode").flatMap(SidebarMode.init) ?? .explorer {
        didSet { UserDefaults.standard.set(sidebarMode.rawValue, forKey: "sidebarMode") }
    }
    /// The share of the editor card's width the first pane of the split editor has.
    var splitPanesFraction = UserDefaults.standard.object(forKey: "splitPanesFraction") as? Double ?? 0.5 {
        didSet { UserDefaults.standard.set(splitPanesFraction, forKey: "splitPanesFraction") }
    }
    /// Where the sidebar, editor, preview and panel are and how big (`WorkbenchNode`, drawn by
    /// `WorkbenchView`); which of them show is `showSidebar`, `showPreview` and `showBottomPanel`.
    /// Arrange mode, saved arrangements and the dividers change it (Arrangements.swift).
    var workbench: WorkbenchNode = WorkspaceModel.storedWorkbench() {
        didSet { if workbench != oldValue { Self.storeJSON(workbench, forKey: "workbenchLayout") } }
    }
    /// View ▸ Arrangements: saved arrangements, the first four on ⌘1–⌘4 (one list for the app).
    var arrangements: [NamedArrangement] = WorkspaceModel.storedArrangements() {
        didSet { Self.storeJSON(arrangements, forKey: "arrangements") }
    }
    /// Arrange mode: the panes are cards to drag (`ArrangeOverlay`).
    var isArranging = false
    /// The arrangements before each change in arrange mode, for Undo.
    var arrangeHistory: [WorkbenchArrangement] = []
    /// Asks for a name: a new arrangement (nil id) or a new name for one.
    var arrangementNameRequest: ArrangementNameRequest?
    /// Where the terminal/output panel sits: below the editor or beside it.
    enum PanelPosition: String, CaseIterable { case bottom, right }
    /// The panel's width when it was last beside the editor and its height when below, for
    /// moving it there again (⌥⌘J).
    var sidePanelWidth: CGFloat = UserDefaults.standard.object(forKey: "sidePanelWidth") as? CGFloat ?? 480 {
        didSet { UserDefaults.standard.set(sidePanelWidth, forKey: "sidePanelWidth") }
    }
    var bottomPanelHeight: CGFloat = UserDefaults.standard.object(forKey: "bottomPanelHeight") as? CGFloat ?? 260 {
        didSet { UserDefaults.standard.set(bottomPanelHeight, forKey: "bottomPanelHeight") }
    }
    var showPreview = UserDefaults.standard.object(forKey: "showPreview") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showPreview, forKey: "showPreview") }
    }
    var showBottomPanel = false
    var bottomPanelTab: BottomPanelTab = .terminal
    /// On unless turned off: edits are saved 1.5 s after typing stops, when the app goes to the
    /// background, and when a tab closes or the app quits (instead of asking).
    var autosave: Bool { settings.autosave }

    /// File ▸ Open Recent. Kept here rather than read from NSDocumentController so the menu also
    /// works when the app runs unbundled (`swift run`).
    private(set) var recentURLs: [URL] = (UserDefaults.standard.stringArray(forKey: "recentURLs") ?? [])
        .map { URL(fileURLWithPath: $0) }
    static let recentLimit = 15

    /// Pinned files and folders, shown above the workspace folders in the explorer (PLAN.md §2).
    /// Stored as paths; one that no longer exists is shown dimmed until removed.
    private(set) var favorites: [URL] = (UserDefaults.standard.stringArray(forKey: "favorites") ?? [])
        .map { URL(fileURLWithPath: $0) }

    var output: [OutputLine] = []
    var alert: AlertItem?
    /// Tabs from the last session that could not be reopened for a reason that may pass (an
    /// unmounted volume); kept in the saved list for the next launch.
    /// Tabs whose files could not be reopened (unmounted volume …), kept for the next launch.
    @ObservationIgnored private var unavailableDocumentPaths: [UUID: [String]] = [:]
    @ObservationIgnored private var linkCompletionCache: LinkCompletionCache?
    @ObservationIgnored let bibliographies = BibliographyCache()
    @ObservationIgnored private var documentBibliographyCache: (key: CitationCompletionCache.Key, value: DocumentBibliography)?
    @ObservationIgnored private var citationCompletionCache: CitationCompletionCache?
    /// The key of the completion list being prepared off the main actor.
    @ObservationIgnored private var citationCompletionBuild: CitationCompletionCache.Key?
    /// File ▸ Local History…: shown for this document.
    var localHistorySession: DocumentSession?
    /// The Local History sheet opens by asking for a file to compare with (Compare with File…).
    @ObservationIgnored var localHistoryChoosesFile = false
    /// The Local History sheet opens comparing with this file (`starslash diff a.md b.md`).
    @ObservationIgnored var localHistoryCompareURL: URL?
    /// A file or folder to select in the explorer (`starslash reveal`); a new value each time.
    var explorerReveal: ExplorerReveal?
    struct ExplorerReveal: Equatable { let id = UUID(); let url: URL }
    /// Commands from terminals of workspaces that are not shown (`starslash open` from an agent in
    /// the background): carried out when the user switches there, never by switching for them.
    @ObservationIgnored var pendingTerminalCommands: [UUID: [AppCommand]] = [:]
    /// File ▸ Export Again: each document's last export (by path), and whether one is running.
    var lastExports: [String: [LastExport]] = WorkspaceModel.loadLastExports()
    var isExportingAgain = false
    /// The floating palette (Quick Open, commands, go to line/heading); nil when closed.
    var palette: PaletteRequest?
    /// True while View ▸ Preview with Pandoc runs.
    var isRenderingWithPandoc = false
    var styleLibrary: StyleLibrary? = StyleLibrary.discover()
    /// The themes a Marp deck can name (`reloadDeckThemes`).
    var deckThemes = DeckThemeSet()
    /// What export finds of Pandoc, LaTeX and the rest (`checkExportTools`); nil until checked.
    var exportTools: ExportToolStatus?
    /// The style library's style the preview uses; nil for the built-in one.
    var previewStyleName: String? { settings.previewStyle.isEmpty ? nil : settings.previewStyle }
    @ObservationIgnored private var appliedPreviewStyle: String??

    /// Per-session data delivered by the preview renderer.
    var outlines: [DocumentSession.ID: [OutlineItem]] = [:]
    var statistics: [DocumentSession.ID: DocumentStatistics] = [:]
    /// Front matter and citations of each document as of its last render (Outline sidebar).
    var frontMatters: [DocumentSession.ID: FrontMatter] = [:]
    var citationUses: [DocumentSession.ID: [Citations.Use]] = [:]
    /// Attribute identifiers (`{#fig:a}`) of each document, from its last render: link completion.
    @ObservationIgnored var attributeIdentifiers: [DocumentSession.ID: [String]] = [:]
    /// Link, image and footnote problems of each document, as last checked (`checkProblems`).
    var fileProblems: [DocumentSession.ID: [DocumentProblems.Problem]] = [:]
    @ObservationIgnored var problemChecks: [DocumentSession.ID: Task<Void, Never>] = [:]
    /// A short note at the start of the status bar (e.g. the problem Go ▸ Next Problem went to).
    var statusNote: String?
    /// Changes agents made to the settings and the window (`starslash mcp`), the last at the end;
    /// Undo Change (the palette, the banner atop Settings) takes back the last (AgentChanges.swift).
    var agentChanges: [AgentChange] = []
    @ObservationIgnored var statusNoteTask: Task<Void, Never>?
    var cursor = CursorPosition()

    let settings = AppSettings()
    let directoryCache = DirectoryCache()
    let fileIndex = WorkspaceFileIndex()
    let git = GitState()
    let search = SearchModel()
    let backlinks = BacklinksModel()
    let editors = EditorRegistry()
    let preview = PreviewController()
    let terminals = TerminalManager()
    @ObservationIgnored private let clipboardConfirmations = ClipboardConfirmations()
    /// Shortcuts for menus and the palette (Settings ▸ Keyboard).
    let keys = KeyBindingStore()
    /// The user's snippets (the Snippets view), and the one being written in its sheet.
    let snippets = SnippetStore()
    var snippetDraft: SnippetDraft?

    @ObservationIgnored private var watcher: FSEventsWatcher?
    @ObservationIgnored private var autosaveTasks: [DocumentSession.ID: Task<Void, Never>] = [:]
    @ObservationIgnored private var autosaveSuspended: Set<DocumentSession.ID> = []
    /// Documents whose unsaved text ends with an agent's edit the user has not typed after: never
    /// saved without the user (closing or quitting asks about them, Autosave or not).
    @ObservationIgnored private var unseenAgentEdits: Set<DocumentSession.ID> = []

    struct AlertItem: Identifiable {
        let id = UUID()
        let title: String
        let message: String
    }

    struct CursorPosition: Equatable {
        var line = 1
        var column = 1
        var selectionLength = 0
        /// Words in the selection; nil for no selection or a very long one.
        var selectedWords: Int?
    }

    private init() {
        preview.onRendered = { [weak self] id, rendered in
            guard let self else { return }
            outlines[id] = rendered.outline
            statistics[id] = rendered.statistics
            if frontMatters[id] != rendered.frontMatter { frontMatters[id] = rendered.frontMatter }
            if citationUses[id] != rendered.citations { citationUses[id] = rendered.citations }
            attributeIdentifiers[id] = rendered.identifiers
            // Read the bibliography and prepare its completion list before the first "@".
            if let session = allSessions.first(where: { $0.id == id }) {
                prepareCitationCompletions(for: session, frontMatter: rendered.frontMatter)
                checkProblems(in: session)
            }
        }
        preview.onOpenLocalFile = { [weak self] url, fragment in self?.openLinkedFile(url, fragment: fragment) }
        terminals.onEditorTerminalRemoved = { [weak self] id in self?.terminalTabDidGo(id) }
        terminals.onEditorTerminalReplaced = { [weak self] old, new in self?.terminalTab(old, becameTerminal: new) }
        terminals.onEditorTerminalFocus = { [weak self] session in self?.terminalTabDidTakeFocus(session) }
        terminals.isShownInEditor = { [weak self] id in
            guard let self else { return false }
            return activeTab == .terminal(id) || editorSplit?.pane(showing: .terminal(id)) != nil
        }
        terminals.onAttention = { _ in
            // The Dock icon bounces once; what the program said is not shown anywhere.
            if !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
        }
        terminals.onClipboardRequest = { [weak self] session, request in
            guard let self else { return request.respond(allow: false) }
            let elsewhere = session.workspaceID.flatMap { id in
                id == self.activeWorkspaceID ? nil : self.workspaceState.workspaces.first { $0.id == id }?.title
            }
            self.clipboardConfirmations.ask(request, from: session, workspace: elsewhere)
        }
        terminals.onCommand = { [weak self] terminal, command, reply in
            guard let self else { return reply(AppReply(failure: .failed, "\(Branding.productName) is quitting")) }
            perform(command, from: terminal, reply: reply)
        }
        editors.onOpenLink = { [weak self] session, target in self?.follow(target, from: session) }
        search.roots = { [weak self] in self?.roots ?? [] }
        fileIndex.roots = { [weak self] in self?.roots ?? [] }
        search.openDocuments = { [weak self] in
            Dictionary((self?.allSessions ?? []).filter(\.isDirty).map { ($0.url, $0.text) }, uniquingKeysWith: { a, _ in a })
        }
        editors.onTextChange = { [weak self] session in self?.textDidChange(in: session) }
        // Only the focused pane's document drives the status bar and the preview.
        editors.onSelectionChange = { [weak self] session, position in
            guard let self, session.id == activeSessionID else { return }
            cursor = position
        }
        editors.onTopLineChange = { [weak self] session, line in
            guard let self, session.id == activeSessionID else { return }
            preview.scrollToSourceLine(line)
        }
        editors.onFocus = { [weak self] session in self?.editorDidTakeFocus(session) }
        editors.onAttachmentWritten = { [weak self] in self?.preview.reapply() }
        editors.onError = { [weak self] title, error in self?.showError(title, error) }
        editors.workspaceRoots = { [weak self] in self?.roots ?? [] }
        editors.linkCompletions = { [weak self] session, context in self?.linkCompletions(for: session, context) ?? [] }
        editors.prepareLinkCompletions = { [weak self] session, context in await self?.prepareLinkCompletions(for: session, context) }
        editors.citationCompletions = { [weak self] session, partial in self?.citationCompletions(for: session, partial) }
        editors.onOpenCitation = { [weak self] session, key in self?.openCitation(key, from: session) }
        editors.keyBindings = { [weak self] in self?.keys.bindings ?? KeyBindings() }
        bibliographies.onChange = { [weak self] in
            guard let self, let session = activeSession else { return }
            prepareCitationCompletions(for: session, frontMatter: frontMatters[session.id] ?? FrontMatter.split(session.text).0)
        }
        bibliographies.onFailure = { [weak self] url, error in
            self?.log("Couldn’t read the bibliography “\(url.path)”: \(error.localizedDescription)", error: true)
        }
        settings.onChange = { [weak self] in self?.applySettings() }
        settings.onWrite = { [weak self] url in self?.fileWasWritten(url) }
        applySettings()
        appearanceObservation = NSApplication.shared.observe(\.effectiveAppearance) { [weak self] _, _ in
            Task { @MainActor in self?.appearanceDidChange() }
        }
        loadWorkspaces()
        reloadCitationStyles()
    }

    var activeSession: DocumentSession? { sessions.first { $0.id == activeSessionID } }

    /// The document the user is working on: the active tab's; else the other pane's in the split
    /// editor; else, while a terminal or viewer tab is active, the document active before it. An
    /// agent's `selection` and `status` mean this one, so an agent in an editor tab still sees the
    /// document the user was in.
    var contextDocument: DocumentSession? {
        if let session = activeSession { return session }
        let sessions = sessions
        if let id = editorSplit?.other?.documentID, let session = sessions.first(where: { $0.id == id }) { return session }
        guard activeTab != nil, let id = lastDocument[activeWorkspaceID] else { return nil }
        return sessions.first { $0.id == id }
    }

    // MARK: Opening

    func open(_ urls: [URL]) {
        for url in urls {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
                // A cloud-only file may exist only as a placeholder; let the coordinated read try.
                openDocument(url)
                continue
            }
            if isDir.boolValue {
                addRoot(url)
            } else {
                openDocument(url)
            }
        }
    }

    func addRoot(_ url: URL) {
        let url = DirectoryCache.key(url)
        guard !roots.contains(url) else { return }
        setRoots(roots + [url])
        noteRecent(url)
    }

    /// Makes a document visible in the explorer: a file outside every workspace folder brings its
    /// own folder in (removable from the folder's context menu), and the folders above it expand.
    func showInExplorer(_ url: URL) {
        let url = url.standardizedFileURL
        let root = roots.first { Self.isInside(url, $0) } ?? {
            let parent = url.deletingLastPathComponent()
            addRoot(parent)
            return parent.standardizedFileURL
        }()
        var dir = url.deletingLastPathComponent().standardizedFileURL
        var chain: [URL] = []
        while dir.path.count > root.path.count, Self.isInside(dir, root) {
            chain.append(dir)
            dir = dir.deletingLastPathComponent().standardizedFileURL
        }
        for folder in chain.reversed() { directoryCache.expand(folder) }
    }

    static func isInside(_ url: URL, _ folder: URL) -> Bool {
        let folderPath = folder.standardizedFileURL.path
        return url.standardizedFileURL.path.hasPrefix(folderPath.hasSuffix("/") ? folderPath : folderPath + "/")
    }

    func removeRoot(_ url: URL) {
        setRoots(roots.filter { $0 != url })
    }

    /// Changes the shown workspace's folders and stores them.
    private func setRoots(_ urls: [URL]) {
        workspaceState.active.roots = urls.map(\.path)
        saveWorkspaces()
        showRoots(urls)
        refreshWorktrees()
    }

    /// Points the explorer, search, preview, Git status and file watching at `urls`.
    private func showRoots(_ urls: [URL]) {
        roots = urls
        preview.allowedRoots = urls
        preview.styleLibrary = styleLibrary
        reloadDeckThemes()
        watcher?.stop()
        fileIndex.invalidate()
        reloadTemplates()
        git.refresh(roots: urls, delay: .zero)
        rebuildWatcher()
    }

    /// One FSEvents stream over every workspace's folders and the repositories' Git directories;
    /// events are routed by path, so an inactive workspace's changes do not re-index the shown one.
    fileprivate func rebuildWatcher() {
        var paths = Set(workspaceState.workspaces.flatMap(\.roots).filter { FileManager.default.fileExists(atPath: $0) })
        paths.formUnion(roots.map(\.path))
        paths.formUnion(repositoryDirectories.map(\.path))
        let sorted = paths.sorted()
        guard sorted != watchedPaths || watcher == nil else { return }
        watchedPaths = sorted
        watcher?.stop()
        watcher = FSEventsWatcher(paths: sorted.map { URL(fileURLWithPath: $0, isDirectory: true) }) { [weak self] paths in
            Task { @MainActor in self?.filesChanged(paths) }
        }
    }

    private func filesChanged(_ paths: [String]) {
        directoryCache.invalidate(paths: paths)
        reloadViewers(changed: paths)
        // FSEvents reports real paths (/private/tmp/…); a root may be kept through a symbolic
        // link (/tmp/…), so both forms count.
        let shownRoots = roots.flatMap { [$0.path] + (GitWorktrees.canonicalPath($0.path).map { [$0] } ?? []) }
        let inShown = paths.contains { path in shownRoots.contains { WorkspaceState.isInside(path, $0) } }
        let inGit = paths.contains { path in
            path.contains("/.git/") || path.hasSuffix("/.git")
                || repositoryDirectories.contains { WorkspaceState.isInside(path, $0.path) }
        }
        if inShown {
            fileIndex.invalidate()
            // A linked file may have appeared or gone.
            if let session = activeSession { checkProblems(in: session) }
            let templatesPath = "/\(Branding.projectConfigDirectoryName)/templates"
            if paths.contains(where: { $0.contains(templatesPath) }) { reloadTemplates() }
            if paths.contains(where: MarpThemes.mayAffectThemes) {
                preview.themesDidChange()
                reloadDeckThemes()
            }
        }
        // A commit or checkout in another worktree changes the shared refs: the shown status and
        // the switcher's branches follow.
        if inShown || inGit { git.refresh(roots: roots) }
        if inGit { refreshWorktrees(delay: .milliseconds(800)) }
    }

    /// Opens (or switches to) a document; with `line`, also moves the caret there and selects
    /// `length` UTF-16 units from `column` (1-based), e.g. a search match.
    /// `then` runs with the document once it is open and active (opening a file reads it first).
    /// `workspace`: the workspace a new tab belongs to (default: the one whose folders hold the file).
    /// An image, PDF or office file (`ViewerKind`) opens in a viewer tab instead (`then` does not run).
    func openDocument(_ url: URL, line: Int? = nil, column: Int = 1, length: Int = 0, in workspace: UUID? = nil,
                      then: ((DocumentSession) -> Void)? = nil) {
        let url = url.standardizedFileURL
        if let kind = ViewerKind(url: url) {
            openViewer(url, kind: kind, in: workspace)
            return
        }
        if let existing = allSessions.first(where: { $0.url == url }) {
            activate(existing)
            if let line { revealWhenShown(existing, line: line, column: column, length: length) }
            then?(existing)
            return
        }
        // A file in another workspace's folders opens there (and shows that workspace).
        let owner = workspace ?? workspaceState.owner(of: url.path) ?? activeWorkspaceID
        Task {
            do {
                let session = try await DocumentSession.open(url)
                // Another open of the same file may have finished first.
                if let existing = allSessions.first(where: { $0.url == session.url }) {
                    session.close()
                    activate(existing)
                    then?(existing)
                    return
                }
                adopt(session, into: workspaceState[owner] == nil ? activeWorkspaceID : owner)
                activate(session)
                showInExplorer(url)
                noteRecent(url)
                offerRecoveryIfNeeded(for: session)
                if let line { revealWhenShown(session, line: line, column: column, length: length) }
                then?(session)
            } catch {
                alert = AlertItem(title: "Couldn’t open \(url.lastPathComponent)", message: error.localizedDescription)
            }
        }
    }

    /// Shows a document in the focused pane, or focuses the pane of the split editor that
    /// already shows it.
    func activate(_ session: DocumentSession) {
        if let owner = sessionOwners[session.id], owner != activeWorkspaceID, workspaceState[owner] != nil {
            switchWorkspace(to: owner, activatingDocument: false)
        }
        let inOtherPane = editorSplit?.other == .document(session.id)
        editorSplit?.show(.document(session.id))
        activeTab = .document(session.id)
        preview.show(session)
        session.reconcileWithDisk()
        editors.reportSelection(of: session)
        // A document newly in a pane takes the focus when its editor is installed (EditorView).
        if inOtherPane { focusFocusedPane() }
        persistOpenDocuments()
    }

    /// Closes a tab, asking first when it has unsaved changes. False when the user cancelled.
    @discardableResult
    func close(_ session: DocumentSession) -> Bool {
        if session.isDirty, savesWithoutAsking(session) {
            // Autosave: saved instead of asking; the tab stays when it cannot be saved.
            autosaveTasks[session.id]?.cancel()
            autosaveTasks[session.id] = nil
            Task {
                let result = await session.save()
                report(save: result, for: session)
                if case .saved = result { finishClosing(session) }
            }
            return true
        }
        if session.isDirty {
            let alert = NSAlert()
            alert.messageText = "Save changes to “\(session.displayName)”?"
            alert.informativeText = "Your changes will be lost if you don’t save them. A recovery copy is kept locally."
            alert.addButton(withTitle: "Save")
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Don’t Save")
            switch alert.runModal() {
            case .alertFirstButtonReturn:
                Task {
                    let result = await session.save()
                    if case .saved = result { finishClosing(session) } else { report(save: result, for: session) }
                }
                return true
            case .alertSecondButtonReturn:
                return false
            default:
                // Kept as discarded text, not as an unsaved buffer: reopening the file must not
                // offer back text the user chose not to save.
                _ = try? RecoveryStore.save(session.text, for: session.url, kind: .discardedLocal)
                RecoveryStore.removeUnsavedBuffer(for: session.url)
            }
        }
        finishClosing(session)
        return true
    }

    private func finishClosing(_ session: DocumentSession) {
        guard let index = allSessions.firstIndex(where: { $0.id == session.id }) else { return }
        let tab = EditorTab.document(session.id)
        let tabIndex = tabs.firstIndex(of: tab)
        let removal = editorSplit?.removing(tab) ?? .unaffected
        discard(session, at: index)
        tabDidGo(tab, at: tabIndex, removal: removal)
    }

    /// After a tab went (a document closed, a terminal ended or moved to the panel): a pane that
    /// showed it ends the split, keeping the other pane's tab; the active tab's place goes to its
    /// neighbour.
    private func tabDidGo(_ tab: EditorTab, at tabIndex: Int?, removal: SplitPanes<EditorTab>.Removal) {
        var showsNext = activeTab == tab
        if case .unsplit(let remaining) = removal {
            // A pane's tab went: the split ends, the other pane's tab stays.
            editorSplit = nil
            if let remaining, tabs.contains(remaining) {
                activate(remaining)
                return
            }
            showsNext = true
        }
        if showsNext {
            let tabs = tabs
            if let next = tabIndex.flatMap({ tabs.indices.contains($0) ? tabs[$0] : nil }) ?? tabs.last {
                activate(next)
                return
            }
            activeTab = nil
            preview.show(nil)
        }
        persistOpenDocuments()
    }

    // MARK: Split editor (WORKTREE-SPEC stage 6)

    /// View ▸ Split Editor Right (⌘\): a second editor pane to the right, showing the tab after
    /// the active one (empty with a single tab) and taking the focus; again: back to one pane.
    func toggleEditorSplit() {
        if editorSplit == nil { splitEditor() } else { closeEditorSplit() }
    }

    func splitEditor() {
        guard editorSplit == nil else { return }
        showSplit(SplitPanes.splitting(activeTab, among: tabs))
    }

    /// A tab's Open to the Side: the document in the pane that is not focused (splitting the
    /// editor first), which then takes the focus.
    func openToTheSide(_ session: DocumentSession) {
        openToTheSide(.document(session.id))
    }

    /// The same for any tab (a terminal's too).
    func openToTheSide(_ tab: EditorTab) {
        guard var split = editorSplit else {
            if tab == activeTab {
                splitEditor()
            } else {
                showSplit(SplitPanes(first: activeTab, second: tab, focused: .second))
            }
            return
        }
        if split.pane(showing: tab) == nil {
            split.focus(split.focused.other)
            editorSplit = split
        }
        activate(tab)
        focusFocusedPane()
    }

    private func showSplit(_ split: SplitPanes<EditorTab>) {
        editorSplit = split
        activeTab = split.active
        showActiveTabInPreview()
        if let session = activeSession {
            session.reconcileWithDisk()
            editors.reportSelection(of: session)
        } else {
            focusFocusedPane()
        }
        persistOpenDocuments()
    }

    /// The preview follows the active document; a terminal or viewer tab leaves it showing the
    /// document it showed (the other pane's, in the split editor).
    private func showActiveTabInPreview() {
        if let tab = activeTab, tab.documentID == nil {
            if let other = editorSplit?.other?.documentID, let session = sessions.first(where: { $0.id == other }) {
                preview.show(session)
            }
            return
        }
        preview.show(activeSession)
    }

    /// Back to one editor pane. Closing `pane` (default: the one without the focus) keeps the
    /// other pane's document; both documents stay open as tabs.
    func closeEditorSplit(closing pane: SplitPane? = nil) {
        guard let split = editorSplit else { return }
        let remaining = split.remaining(closing: pane ?? split.focused.other)
        editorSplit = nil
        let tabs = tabs
        if let tab = remaining.flatMap({ tabs.contains($0) ? $0 : nil }) ?? activeTab ?? tabs.first {
            activate(tab)
            focusFocusedPane()
        } else {
            activeTab = nil
            preview.show(nil)
            persistOpenDocuments()
        }
    }

    /// Clicking a pane, or Focus Other Pane: its document becomes the active one (preview,
    /// outline, status bar), and keys go to its editor.
    func focusEditorPane(_ pane: SplitPane) {
        guard var split = editorSplit else { return }
        guard split.focused != pane else { focusFocusedPane(); return }
        split.focus(pane)
        editorSplit = split
        activeTab = split.active
        showActiveTabInPreview()
        if let session = activeSession {
            session.reconcileWithDisk()
            editors.reportSelection(of: session)
        }
        focusFocusedPane()
        persistOpenDocuments()
    }

    /// A click into the editor of the pane without the focus focuses that pane.
    private func editorDidTakeFocus(_ session: DocumentSession) {
        guard let split = editorSplit, let pane = split.pane(showing: .document(session.id)), pane != split.focused else { return }
        focusEditorPane(pane)
    }

    /// Keys go to the focused pane's editor or terminal; an empty focused pane takes them from
    /// the other pane (they go nowhere until a tab is shown there).
    func focusFocusedPane() {
        DispatchQueue.main.async { [self] in
            if let session = activeSession {
                editors.focus(session)
            } else if let terminal = activeTab?.terminalID.flatMap(terminals.session) {
                terminal.focus()
            } else if editorSplit != nil, let window = NSApp.keyWindow,
                      window.firstResponder is MarkdownTextView || window.firstResponder is AppTerminalView {
                window.makeFirstResponder(nil)
            }
        }
    }

    /// File ▸ Close Tab (⌘W): the active document, or terminal (asking first when programs run
    /// in it); in the split editor with an empty focused pane, that pane.
    func closeActiveTab() {
        if let session = activeSession {
            close(session)
        } else if let id = activeTab?.terminalID {
            closeTerminalTab(id)
        } else if let id = activeTab?.viewerID {
            closeViewer(id)
        } else if activeTab == .settings {
            closeSettingsTab()
        } else if let split = editorSplit {
            closeEditorSplit(closing: split.focused)
        }
    }

    /// View ▸ Focus Other Pane (⌥⌘\): the other terminal of a split terminal panel when a
    /// terminal has the keys, else the other pane of the split editor (or of the terminals).
    func focusOtherPane() {
        // A terminal of the panel has the keys (one in the editor counts as the editor).
        let responder = NSApp.keyWindow?.firstResponder
        let inTerminal = responder is AppTerminalView
            && !terminals.sessions.contains { $0.view === responder && terminals.inEditor.contains($0.id) }
        if inTerminal, showBottomPanel, bottomPanelTab == .terminal, let split = terminals.split {
            terminals.focusPane(split.focused.other)
        } else if let split = editorSplit {
            focusEditorPane(split.focused.other)
        } else if showBottomPanel, bottomPanelTab == .terminal, let split = terminals.split {
            terminals.focusPane(split.focused.other)
        } else {
            NSSound.beep()
        }
    }

    /// View ▸ Split Terminal (⇧⌘\): two of the shown workspace's terminals side by side (a new
    /// shell when it has one), shown in the panel; again: back to one.
    func toggleTerminalSplit() {
        bottomPanelTab = .terminal
        if terminals.split != nil {
            terminals.closeSplit()
        } else {
            terminals.split(newShellIn: currentDirectory)
        }
        showBottomPanel = true
    }

    // MARK: Terminal tabs

    /// Shows a tab: a document (`activate(_: DocumentSession)`), a terminal or a viewer.
    func activate(_ tab: EditorTab) {
        switch tab {
        case .document(let id):
            if let session = allSessions.first(where: { $0.id == id }) { activate(session) }
        case .terminal(let id):
            activateTerminalTab(id)
        case .viewer(let id):
            activateViewerTab(id)
        case .settings:
            activateSettingsTab()
        }
    }

    /// Shows a terminal tab in the focused pane (or focuses the pane that shows it); the terminal
    /// takes the keys when its view is installed.
    private func activateTerminalTab(_ id: UUID) {
        let workspace = terminals.session(id)?.workspaceID ?? terminals.stoppedEntry(id)?.workspaceID
        if let workspace, workspace != activeWorkspaceID, workspaceState[workspace] != nil {
            switchWorkspace(to: workspace, activatingDocument: false)
        }
        let tab = EditorTab.terminal(id)
        // A remembered terminal tab of a workspace whose tabs have not reopened yet.
        if !tabOrder.contains(tab) { tabOrder.append(tab) }
        let inOtherPane = editorSplit?.other == tab
        editorSplit?.show(tab)
        activeTab = tab
        showActiveTabInPreview()
        if let session = terminals.session(id) { terminals.markViewed(session) }
        if inOtherPane { focusFocusedPane() }
        persistOpenDocuments()
    }

    /// The terminal of the active tab, if it is one and running.
    var activeTerminalTab: TerminalSession? { activeTab?.terminalID.flatMap(terminals.session) }

    /// Move to Editor Area: a panel terminal becomes an editor tab, shown at once. The panel hides
    /// when it had no other terminal.
    func moveTerminalToEditor(_ id: UUID) {
        guard !terminals.inEditor.contains(id) else { activate(.terminal(id)); return }
        terminals.moveToEditor(id)
        if !tabOrder.contains(.terminal(id)) { tabOrder.append(.terminal(id)) }
        if bottomPanelTab == .terminal, terminals.panelSessions.isEmpty, terminals.panelStopped.isEmpty {
            showBottomPanel = false
        }
        activateTerminalTab(id)
    }

    /// Move to Panel: an editor tab's terminal goes back to the panel, shown there.
    func moveTerminalToPanel(_ id: UUID) {
        guard terminals.inEditor.contains(id) else { return }
        let tab = EditorTab.terminal(id)
        let tabIndex = tabs.firstIndex(of: tab)
        let removal = editorSplit?.removing(tab) ?? .unaffected
        tabOrder.removeAll { $0 == tab }
        terminals.moveToPanel(id)
        bottomPanelTab = .terminal
        showBottomPanel = true
        tabDidGo(tab, at: tabIndex, removal: removal)
        if let session = terminals.session(id) { DispatchQueue.main.async { session.focus() } }
    }

    /// The terminal the user is in, for Move Terminal: the one with the keys, else the one that
    /// had them last while it is on screen (the palette's field has the keys while it is open),
    /// else the active editor tab's when the panel is hidden, else the panel's.
    var terminalToMove: (id: UUID, inEditor: Bool)? {
        let responder = NSApp.keyWindow?.firstResponder
        let focused = responder is AppTerminalView
            ? terminals.sessions.first { $0.view === responder }?.id
            : terminals.lastFocusedID.flatMap { isTerminalOnScreen($0) ? $0 : nil }
        if let id = focused { return (id, terminals.inEditor.contains(id)) }
        let panelShown = showBottomPanel && bottomPanelTab == .terminal
        if let id = activeTab?.terminalID, !panelShown { return (id, true) }
        if panelShown, let id = terminals.activeID { return (id, false) }
        return activeTab?.terminalID.map { ($0, true) }
    }

    /// Whether a terminal of the shown workspace is in view: in an editor pane, or in the panel.
    private func isTerminalOnScreen(_ id: UUID) -> Bool {
        if terminals.inEditor.contains(id) {
            return activeTab == .terminal(id) || editorSplit?.pane(showing: .terminal(id)) != nil
        }
        guard showBottomPanel, bottomPanelTab == .terminal else { return false }
        return terminals.activeID == id || terminals.split?.items.contains(id) == true
    }

    /// View ▸ Move Terminal to Editor Area / to Panel.
    func moveTerminal() {
        guard let target = terminalToMove else { NSSound.beep(); return }
        if target.inEditor { moveTerminalToPanel(target.id) } else { moveTerminalToEditor(target.id) }
    }

    /// Closes a terminal tab: a running terminal asks first when programs run in it; a stopped
    /// one just goes. Its tab goes when the terminal is gone (`terminalTabDidGo`).
    func closeTerminalTab(_ id: UUID) {
        if let session = terminals.session(id) {
            terminals.close(session)
        } else if let entry = terminals.stoppedEntry(id) {
            terminals.dismiss(entry)
        }
    }

    /// A new terminal as an editor tab, in `directory` (default: the current folder).
    @discardableResult
    func newTerminalTab(in directory: URL? = nil, command: String? = nil, profile: TerminalProfile = .shell) -> TerminalSession {
        let session = terminals.newSession(in: directory ?? currentDirectory, command: command, profile: profile, inEditor: true)
        tabOrder.append(.terminal(session.id))
        activateTerminalTab(session.id)
        return session
    }

    /// An editor tab's terminal ended or was closed.
    private func terminalTabDidGo(_ id: UUID) {
        let tab = EditorTab.terminal(id)
        guard let position = tabOrder.firstIndex(of: tab) else { return }
        // Its terminal is already gone, so it is no longer in `tabs`: where it was among them is
        // the number of the shown workspace's tabs before it.
        let shown = Set(tabs)
        let tabIndex = tabOrder[..<position].filter(shown.contains).count
        let removal = editorSplit?.removing(tab) ?? .unaffected
        tabOrder.removeAll { $0 == tab }
        tabDidGo(tab, at: tabIndex, removal: removal)
    }

    /// A stopped editor tab was started: the same tab, pane and focus now show the new terminal.
    private func terminalTab(_ old: UUID, becameTerminal new: UUID) {
        guard let index = tabOrder.firstIndex(of: .terminal(old)) else { return }
        tabOrder[index] = .terminal(new)
        editorSplit?.replace(.terminal(old), with: .terminal(new))
        if activeTab == .terminal(old) { activeTab = .terminal(new) }
        persistOpenDocuments()
    }

    /// A click into an editor terminal in the pane without the focus focuses that pane.
    private func terminalTabDidTakeFocus(_ session: TerminalSession) {
        terminals.markViewed(session)
        guard let split = editorSplit, let pane = split.pane(showing: .terminal(session.id)), pane != split.focused else { return }
        focusEditorPane(pane)
    }

    // MARK: Viewer tabs

    func viewer(_ id: UUID) -> ViewerFile? { viewers.first { $0.id == id } }

    /// The file of the active tab, if a viewer shows it.
    var activeViewer: ViewerFile? { activeTab?.viewerID.flatMap(viewer) }

    /// Shows a file in a viewer tab of `workspace` (default: the one whose folders hold it), or
    /// the tab that already shows it. Nothing in the file runs: images and PDFs are drawn, office
    /// files by Quick Look out of process.
    func openViewer(_ url: URL, kind: ViewerKind, in workspace: UUID? = nil) {
        let url = url.standardizedFileURL
        if let existing = viewers.first(where: { $0.url == url }) {
            activateViewerTab(existing.id)
            return
        }
        let owner = workspace ?? workspaceState.owner(of: url.path) ?? activeWorkspaceID
        let file = addViewer(url, kind: kind, into: workspaceState[owner] == nil ? activeWorkspaceID : owner)
        activateViewerTab(file.id)
        showInExplorer(url)
        noteRecent(url)
    }

    @discardableResult
    private func addViewer(_ url: URL, kind: ViewerKind, into workspace: UUID) -> ViewerFile {
        let file = ViewerFile(url: url, kind: kind, workspaceID: workspace)
        viewers.append(file)
        tabOrder.append(.viewer(file.id))
        return file
    }

    /// Shows a viewer tab in the focused pane (or focuses the pane that shows it).
    private func activateViewerTab(_ id: UUID) {
        guard let file = viewer(id) else { return }
        if file.workspaceID != activeWorkspaceID, workspaceState[file.workspaceID] != nil {
            switchWorkspace(to: file.workspaceID, activatingDocument: false)
        }
        let tab = EditorTab.viewer(id)
        let inOtherPane = editorSplit?.other == tab
        editorSplit?.show(tab)
        activeTab = tab
        showActiveTabInPreview()
        if inOtherPane { focusFocusedPane() }
        persistOpenDocuments()
    }

    func closeViewer(_ id: UUID) {
        let tab = EditorTab.viewer(id)
        let tabIndex = tabs.firstIndex(of: tab)
        let removal = editorSplit?.removing(tab) ?? .unaffected
        viewers.removeAll { $0.id == id }
        tabOrder.removeAll { $0 == tab }
        tabDidGo(tab, at: tabIndex, removal: removal)
    }

    // MARK: Settings tab

    /// ⌘, and the gear: the Settings tab, opened after the active tab or shown where it is. It is
    /// the app's, so from another workspace it moves to the shown one. `group`: scrolled to (the
    /// search is cleared, as it would hide the part).
    func showSettings(at group: SettingsGroup? = nil) {
        palette = nil
        if let group {
            settingsQuery = ""
            settingsJump = group
        }
        if settingsTabWorkspace != activeWorkspaceID || !tabOrder.contains(.settings) {
            tabOrder.removeAll { $0 == .settings }
            let index = activeTab.flatMap { tabOrder.firstIndex(of: $0) }.map { $0 + 1 } ?? tabOrder.endIndex
            tabOrder.insert(.settings, at: index)
            settingsTabWorkspace = activeWorkspaceID
        }
        activateSettingsTab()
    }

    private func activateSettingsTab() {
        guard tabOrder.contains(.settings) else { return }
        settingsTabWorkspace = activeWorkspaceID
        let tab = EditorTab.settings
        let inOtherPane = editorSplit?.other == tab
        editorSplit?.show(tab)
        activeTab = tab
        showActiveTabInPreview()
        if inOtherPane { focusFocusedPane() }
        persistOpenDocuments()
    }

    func closeSettingsTab() {
        let tab = EditorTab.settings
        guard tabOrder.contains(tab) else { return }
        let tabIndex = tabs.firstIndex(of: tab)
        let removal = editorSplit?.removing(tab) ?? .unaffected
        tabOrder.removeAll { $0 == tab }
        settingsTabWorkspace = nil
        tabDidGo(tab, at: tabIndex, removal: removal)
    }

    /// Debug builds: STARSLASH_SNAPSHOT_SETTINGS_QUERY=text starts the Settings tab's search with it.
    private static var initialSettingsQuery: String {
        #if DEBUG
        ProcessInfo.processInfo.environment["STARSLASH_SNAPSHOT_SETTINGS_QUERY"] ?? ""
        #else
        ""
        #endif
    }

    /// Files shown in viewers that changed on disk (an export written again) are drawn again.
    private func reloadViewers(changed paths: [String]) {
        guard !viewers.isEmpty else { return }
        // FSEvents reports real paths; a viewer's file may be reached through a symbolic link.
        let changed = Set(paths)
        for file in viewers where changed.contains(file.url.path)
            || GitWorktrees.canonicalPath(file.url.path).map(changed.contains) == true {
            file.reload()
        }
    }

    // MARK: Tab commands

    /// ⌃Tab / ⌃⇧Tab: the next or previous tab, wrapping around.
    func activateAdjacentTab(_ offset: Int) {
        let tabs = tabs
        guard !tabs.isEmpty else { return }
        let current = activeTab.flatMap { tabs.firstIndex(of: $0) } ?? 0
        activate(tabs[(current + offset % tabs.count + tabs.count) % tabs.count])
    }

    /// Closes several tabs; each one with unsaved changes asks first, as Close Tab does, and
    /// Cancel stops the whole command (false).
    @discardableResult
    func close(_ toClose: [DocumentSession]) -> Bool {
        for session in toClose where allSessions.contains(where: { $0.id == session.id }) {
            if !close(session) { return false }
        }
        return true
    }

    /// The shown workspace's viewer tabs, in tab order.
    var workspaceViewers: [UUID] { tabs.compactMap(\.viewerID) }

    /// Close All Tabs: the documents, then the viewers and Settings (nothing to lose in those).
    /// Terminal tabs stay, as closing one can stop its programs.
    func closeAllTabs() {
        guard close(sessions) else { return }
        workspaceViewers.forEach(closeViewer)
        if tabs.contains(.settings) { closeSettingsTab() }
    }

    func closeOthers(than session: DocumentSession) {
        guard close(sessions.filter { $0.id != session.id }) else { return }
        workspaceViewers.forEach(closeViewer)
        if tabs.contains(.settings) { closeSettingsTab() }
    }

    /// The documents and viewers after `session` in the tab bar (Close Tabs to the Right).
    func tabs(rightOf session: DocumentSession) -> [EditorTab] {
        let tabs = tabs
        guard let index = tabs.firstIndex(of: .document(session.id)) else { return [] }
        return tabs[(index + 1)...].filter { $0.terminalID == nil }
    }

    func closeTabs(rightOf session: DocumentSession) {
        let right = tabs(rightOf: session)
        guard close(sessions.filter { right.contains(.document($0.id)) }) else { return }
        right.compactMap(\.viewerID).forEach(closeViewer)
        if right.contains(.settings) { closeSettingsTab() }
    }

    func closeSavedTabs() {
        close(sessions.filter { !$0.isDirty })
    }

    /// Removes a tab and releases its editor, file presenter and per-document state.
    private func discard(_ session: DocumentSession, at index: Int) {
        session.close()
        editors.remove(session)
        autosaveTasks[session.id]?.cancel()
        autosaveTasks[session.id] = nil
        allSessions.remove(at: index)
        tabOrder.removeAll { $0 == .document(session.id) }
        sessionOwners[session.id] = nil
        outlines[session.id] = nil
        statistics[session.id] = nil
        frontMatters[session.id] = nil
        citationUses[session.id] = nil
        attributeIdentifiers[session.id] = nil
        problemChecks[session.id]?.cancel()
        problemChecks[session.id] = nil
        fileProblems[session.id] = nil
    }

    // MARK: New files and folders, Save As

    /// File ▸ New File / New Folder waiting for a name (the name prompt is open).
    struct NewItemRequest: Identifiable {
        let id = UUID()
        let folder: URL
        let isFolder: Bool
        var name: String
        /// File ▸ New from Template: the new file starts with the template's text.
        var template: DocumentTemplates.Template?
        /// File ▸ New Slide Deck: the new file starts with this text (placeholders as a template's).
        var starter: String?
    }
    /// Templates for File ▸ New from Template (`reloadTemplates`).
    var templates: [DocumentTemplates.Template] = []
    /// Format ▸ Citation Style: Zotero's CSL styles (`reloadCitationStyles`).
    var citationStyles: [CitationStyles.Style] = []
    var newItemRequest: NewItemRequest?

    /// Where new files go: the active document's folder when it is in the workspace, else the
    /// first workspace folder.
    var newItemFolder: URL? {
        if let url = activeSession?.url, roots.contains(where: { Self.isInside(url, $0) }) {
            return url.deletingLastPathComponent()
        }
        return roots.first
    }

    /// ⌘N and the explorer's New File…: asks for a name, then creates the file in `folder` (by
    /// default `newItemFolder`) and opens it. With no workspace folder, a save panel picks the place.
    func beginNewFile(in folder: URL? = nil) {
        guard let folder = folder ?? newItemFolder else { newFileWithSavePanel(); return }
        newItemRequest = NewItemRequest(folder: folder, isFolder: false, name: FileNaming.availableName("Untitled.md", in: folder))
    }

    func beginNewFolder(in folder: URL? = nil) {
        guard let folder = folder ?? newItemFolder else { return }
        newItemRequest = NewItemRequest(folder: folder, isFolder: true, name: FileNaming.availableName("New Folder", in: folder))
    }

    /// Creates what `request` describes. Never replaces anything: an existing name is refused.
    /// A file name without an extension gets ".md".
    func createItem(_ request: NewItemRequest) {
        guard let name = FileNaming.newItemName(request.name, isFolder: request.isFolder) else {
            alert = AlertItem(title: "“\(request.name)” isn’t a valid name", message: "Names can’t be empty or contain “/” or “:”.")
            return
        }
        let url = request.folder.appendingPathComponent(name, isDirectory: request.isFolder)
        guard !FileManager.default.fileExists(atPath: url.path) else {
            alert = AlertItem(title: "“\(name)” already exists", message: "Choose a different name.")
            return
        }
        let isFolder = request.isFolder, folder = request.folder, template = request.template, starter = request.starter
        // Coordinated I/O can wait on other processes: off the main actor.
        Task {
            do {
                try await Task.detached(priority: .userInitiated) {
                    if isFolder {
                        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
                    } else {
                        let contents = try template.map { try Self.templateContents($0, fileName: name) }
                            ?? Self.starterContents(starter, fileName: name)
                        _ = try CoordinatedFileIO.write(contents, to: url, expectedBase: nil)
                    }
                }.value
            } catch {
                showError("Couldn’t create “\(name)”", error)
                return
            }
            directoryCache.load(folder, force: true)
            fileIndex.invalidate()
            if isFolder {
                showInExplorer(url)
            } else {
                openDocument(url)
            }
        }
    }

    // MARK: Moving and renaming in the explorer

    /// Items dropped on a folder in the explorer: items from the workspace move there, items
    /// from elsewhere (Finder) are copied. Coordinated and off the main actor; open documents
    /// follow a move. Nothing is ever replaced: a name that exists is reported instead.
    func transfer(_ urls: [URL], into folder: URL) {
        let roots = self.roots
        let plan: [(source: URL, destination: URL, copy: Bool)] = urls.compactMap { url in
            guard let destination = FileOperations.destination(of: url, droppedOn: folder) else { return nil }
            return (url, destination, !roots.contains { Self.isInside(url, $0) })
        }
        guard !plan.isEmpty else { return }
        runFileOperations(plan.map { ($0.source, $0.destination, $0.copy) }, refreshing: [folder], verb: "move")
        directoryCache.expand(folder)
    }

    /// Renames a file or folder in place (Rename… in the explorer).
    func rename(_ url: URL, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != url.lastPathComponent else { return }
        guard !trimmed.isEmpty, !trimmed.contains("/"), !trimmed.contains(":") else {
            alert = AlertItem(title: "“\(trimmed)” isn’t a valid name", message: "Names can’t be empty or contain “/” or “:”.")
            return
        }
        runFileOperations([(url, url.deletingLastPathComponent().appendingPathComponent(trimmed), false)],
                          refreshing: [], verb: "rename")
    }

    private func runFileOperations(_ operations: [(URL, URL, Bool)], refreshing folders: [URL], verb: String) {
        Task {
            let results = await Task.detached(priority: .userInitiated) { () -> [(URL, URL, String?)] in
                operations.map { source, destination, copy in
                    do {
                        if copy { try FileOperations.copy(source, to: destination) } else { try FileOperations.move(source, to: destination) }
                        return (source, destination, nil)
                    } catch {
                        return (source, destination, error.localizedDescription)
                    }
                }
            }.value
            var moves: [LinkUpdates.Move] = []
            for (source, destination, failure) in results where failure == nil {
                let copied = operations.contains { $0.0 == source && $0.2 }
                retargetFavorites(from: source, to: destination, copied: copied)
                if !copied { moves.append(.init(from: source, to: destination)) }
            }
            let parents = Set(results.flatMap { [$0.0.deletingLastPathComponent(), $0.1.deletingLastPathComponent()] } + folders)
            for parent in parents { directoryCache.load(parent, force: true) }
            fileIndex.invalidate()
            let failures = results.filter { $0.2 != nil }
            if let first = failures.first {
                alert = AlertItem(
                    title: failures.count == 1 ? "Couldn’t \(verb) “\(first.0.lastPathComponent)”" : "Couldn’t \(verb) \(failures.count) items",
                    message: failures.map { failures.count == 1 ? $0.2 ?? "" : "\($0.0.lastPathComponent): \($0.2 ?? "")" }.joined(separator: "\n"))
            }
            persistOpenDocuments()  // open documents may have moved
            offerLinkUpdates(for: moves)
        }
    }

    /// Favorites inside a moved item point to its new place.
    private func retargetFavorites(from source: URL, to destination: URL, copied: Bool) {
        guard !copied else { return }
        let old = source.standardizedFileURL.path, new = destination.standardizedFileURL.path
        let updated = favorites.map { favorite -> URL in
            let path = favorite.path
            if path == old { return URL(fileURLWithPath: new) }
            if path.hasPrefix(old + "/") { return URL(fileURLWithPath: new + path.dropFirst(old.count)) }
            return favorite
        }
        guard updated != favorites else { return }
        favorites = updated
        UserDefaults.standard.set(favorites.map(\.path), forKey: "favorites")
    }

    /// Loads the file URLs of a drop and transfers them into `folder`.
    func acceptDrop(_ providers: [NSItemProvider], into folder: URL) -> Bool {
        let providers = providers.filter { $0.canLoadObject(ofClass: URL.self) }
        guard !providers.isEmpty else { return false }
        for provider in providers {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url, url.isFileURL else { return }
                Task { @MainActor in WorkspaceModel.shared.transfer([url], into: folder) }
            }
        }
        return true
    }

    private static var markdownType: UTType { UTType("net.daringfireball.markdown") ?? UTType(filenameExtension: "md") ?? .plainText }

    private func savePanel(name: String, in folder: URL?) -> NSSavePanel {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.directoryURL = folder
        panel.allowedContentTypes = [Self.markdownType]
        panel.allowsOtherFileTypes = true
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        return panel
    }

    func newFileWithSavePanel(template: DocumentTemplates.Template? = nil, starter: String? = nil, name: String = "Untitled.md") {
        let panel = savePanel(name: template.map { "\($0.name).md" } ?? name, in: nil)
        panel.prompt = "Create"
        guard panel.runModal() == .OK, let url = panel.url?.standardizedFileURL else { return }
        guard !allSessions.contains(where: { $0.url == url }) else {
            alert = AlertItem(title: "“\(url.lastPathComponent)” is open in a tab", message: "Choose another name.")
            return
        }
        Task {
            do {
                try await Task.detached(priority: .userInitiated) {
                    let contents = try template.map { try Self.templateContents($0, fileName: url.lastPathComponent) }
                        ?? Self.starterContents(starter, fileName: url.lastPathComponent)
                    // NSSavePanel already confirmed replacing an existing file.
                    let current = try CoordinatedFileIO.currentState(url)?.1
                    _ = try CoordinatedFileIO.write(contents, to: url, expectedBase: current)
                }.value
            } catch {
                showError("Couldn’t create “\(url.lastPathComponent)”", error)
                return
            }
            openDocument(url)
        }
    }

    /// File ▸ Save As… (⇧⌘S): writes the active document, with its encoding and line endings, to
    /// a new file and continues editing there in the same tab. The original file keeps what was
    /// last saved to it.
    func saveActiveAs() {
        guard let session = activeSession, session.availability != .saving else { return }
        let panel = savePanel(name: session.displayName, in: session.url.deletingLastPathComponent())
        guard panel.runModal() == .OK, let target = panel.url?.standardizedFileURL else { return }
        if target == session.url {
            saveActive()
            return
        }
        guard !allSessions.contains(where: { $0.url == target }) else {
            alert = AlertItem(title: "“\(target.lastPathComponent)” is open in another tab",
                              message: "Close that tab first, or choose another name.")
            return
        }
        let text = session.text, format = session.format, revision = session.revision
        let position = cursor
        Task {
            let replacement: DocumentSession
            do {
                try await Task.detached(priority: .userInitiated) {
                    let data = try TextFileCodec.encode(text, format: format)
                    // NSSavePanel already confirmed replacing an existing file.
                    let current = try CoordinatedFileIO.currentState(target)?.1
                    _ = try CoordinatedFileIO.write(data, to: target, expectedBase: current)
                }.value
                replacement = try await DocumentSession.open(target)
            } catch {
                showError("Couldn’t save “\(target.lastPathComponent)”", error)
                return
            }
            // Typing that happened while the file was written carries over, unsaved.
            if session.revision != revision { replacement.replaceText(session.text) }
            let wasActive = activeSessionID == session.id
            let owner = sessionOwners[session.id] ?? activeWorkspaceID
            if let index = allSessions.firstIndex(where: { $0.id == session.id }) {
                let tabIndex = tabOrder.firstIndex(of: .document(session.id)) ?? tabOrder.endIndex
                discard(session, at: index)
                allSessions.insert(replacement, at: index)
                tabOrder.insert(.document(replacement.id), at: min(tabIndex, tabOrder.endIndex))
                sessionOwners[replacement.id] = owner
            } else {
                adopt(replacement, into: owner)
            }
            // The pane that showed the old file shows the new one.
            editorSplit?.replace(.document(session.id), with: .document(replacement.id))
            // The old file's unsaved text now lives in the new file; reopening the old file must
            // not offer it back.
            RecoveryStore.removeUnsavedBuffer(for: session.url)
            fileIndex.invalidate()
            noteRecent(target)
            if wasActive || activeTab == nil {
                activate(replacement)
                showInExplorer(target)
                revealWhenShown(replacement, line: position.line, column: position.column, length: 0)
            } else {
                persistOpenDocuments()
            }
        }
    }

    // MARK: Restoring the previous session

    /// Records each workspace's tabs, and the shown one's active tab and search, so the next
    /// launch reopens them (PLAN.md §10). Unsaved text is not stored here; it is in the
    /// RecoveryStore and offered when the file reopens.
    func persistOpenDocuments() {
        for index in workspaceState.workspaces.indices {
            let id = workspaceState.workspaces[index].id
            let terminalRecords = terminals.records(of: id)
            workspaceState.workspaces[index].terminals = terminalRecords.isEmpty ? nil : terminalRecords
            if id == activeWorkspaceID { workspaceState.workspaces[index].arrangement = currentArrangement }
            // Not yet reopened, or being reopened: what is stored is still the truth.
            guard restoredWorkspaces.contains(id), !restoringWorkspaces.contains(id) else { continue }
            // Documents and viewers' files, in tab order.
            let open = tabOrder.compactMap { tab in path(of: tab).flatMap { owner(of: tab) == id ? $0 : nil } }
            let kept = (unavailableDocumentPaths[id] ?? []).filter { !open.contains($0) }
            workspaceState.workspaces[index].openDocuments = open + kept
            if id == activeWorkspaceID {
                tabLayouts[id] = (activeTab, editorSplit)
                // With a terminal tab active, the document the user was in.
                workspaceState.workspaces[index].activeDocument = activeViewer?.url.path ?? contextDocument?.url.path
                // A split with a terminal is not stored: terminals come back stopped, as tabs.
                let files = editorSplit.map { $0.items.allSatisfy { $0.terminalID == nil } } ?? false
                workspaceState.workspaces[index].split = files ? editorSplit?.map(path(of:)) : nil
                workspaceState.workspaces[index].searchQuery = search.query.isEmpty ? nil : search.query
            }
        }
        saveWorkspaces()
    }

    /// The file a document or viewer tab shows (nil for a terminal).
    private func path(of tab: EditorTab) -> String? {
        switch tab {
        case .document(let id): allSessions.first { $0.id == id }?.url.path
        case .viewer(let id): viewer(id)?.url.path
        case .terminal, .settings: nil
        }
    }

    /// The workspace a document or viewer tab belongs to.
    private func owner(of tab: EditorTab) -> UUID? {
        switch tab {
        case .document(let id): sessionOwners[id]
        case .viewer(let id): viewer(id)?.workspaceID
        case .terminal, .settings: nil
        }
    }

    /// The shown workspace's document or viewer tab of a stored path.
    private func shownTab(forPath path: String) -> EditorTab? {
        if let session = sessions.first(where: { $0.url.path == path }) { return .document(session.id) }
        return viewers.first { $0.workspaceID == activeWorkspaceID && $0.url.path == path }.map { .viewer($0.id) }
    }

    /// Reopens the shown workspace's tabs from the previous launch. Call once, after launch;
    /// other workspaces reopen theirs when first shown.
    func restoreOpenDocuments() {
        restoreDocuments(of: activeWorkspaceID)
    }

    /// Reopens a workspace's stored tabs in their order. Files that are gone are skipped; if
    /// unsaved text exists for one, the user is offered to save it elsewhere.
    private func restoreDocuments(of id: UUID) {
        guard !restoredWorkspaces.contains(id), let workspace = workspaceState[id] else { return }
        restoredWorkspaces.insert(id)
        let paths = workspace.openDocuments
        guard !paths.isEmpty else {
            addPendingTerminalTabs(of: id)
            if id == activeWorkspaceID, activeTab == nil, editorSplit == nil { showStoredDocuments(of: workspace) }
            return
        }
        restoringWorkspaces.insert(id)
        Task {
            for path in paths {
                let url = URL(fileURLWithPath: path).standardizedFileURL
                guard !allSessions.contains(where: { $0.url == url }) else { continue }
                if let kind = ViewerKind(url: url) {
                    guard workspaceState[id] != nil else { break }
                    guard !viewers.contains(where: { $0.url == url }) else { continue }
                    if FileManager.default.fileExists(atPath: url.path) {
                        addViewer(url, kind: kind, into: id)
                    } else if Self.isGone(url) {
                        log("Not reopened: \(path): the file is gone.")
                    } else {
                        unavailableDocumentPaths[id, default: []].append(url.path)
                    }
                    continue
                }
                do {
                    let session = try await DocumentSession.open(url)
                    // Closed meanwhile: its documents are not reopened anywhere else.
                    guard workspaceState[id] != nil else { session.close(); break }
                    guard !allSessions.contains(where: { $0.url == session.url }) else { session.close(); continue }
                    adopt(session, into: id)
                    offerRecoveryIfNeeded(for: session)
                } catch {
                    log("Not reopened: \(path): \(error.localizedDescription)", error: true)
                    if Self.isGone(url) {
                        offerOrphanedRecovery(for: url)
                    } else {
                        // Unmounted volume, permissions, iCloud …: try again next launch.
                        unavailableDocumentPaths[id, default: []].append(url.path)
                    }
                }
            }
            restoringWorkspaces.remove(id)
            addPendingTerminalTabs(of: id)
            // A document opened meanwhile (Finder, CLI) stays in front.
            if id == activeWorkspaceID, activeTab == nil, editorSplit == nil {
                showStoredDocuments(of: workspace)
                if let active = activeSession { showInExplorer(active.url) }
            }
            persistOpenDocuments()
        }
    }

    /// A workspace's terminals that were editor tabs at the last quit, after its documents.
    private func addPendingTerminalTabs(of workspace: UUID) {
        for id in pendingTerminalTabs.removeValue(forKey: workspace) ?? []
        where terminals.stoppedEntry(id) != nil && !tabOrder.contains(.terminal(id)) {
            tabOrder.append(.terminal(id))
        }
    }

    /// Whether a file that could not be opened is really gone. A file on a volume that is not
    /// mounted, or one that exists but could not be read (permissions, iCloud), is not.
    nonisolated static func isGone(_ url: URL) -> Bool {
        let fm = FileManager.default
        let components = url.standardizedFileURL.pathComponents
        if components.count > 2, components[1] == "Volumes", !fm.fileExists(atPath: "/Volumes/" + components[2]) { return false }
        return !fm.fileExists(atPath: url.path)
    }

    /// The file of a previously open tab is gone, but its unsaved text is in the recovery store.
    private func offerOrphanedRecovery(for url: URL) {
        guard let snapshot = RecoveryStore.unsavedBuffer(for: url) else { return }
        let alert = NSAlert()
        alert.messageText = "“\(url.lastPathComponent)” no longer exists"
        alert.informativeText = "\(Branding.productName) has unsaved text for it from \(snapshot.savedAt.formatted()). Save it to a new file, or keep it in the local recovery store for now."
        alert.addButton(withTitle: "Save As…")
        alert.addButton(withTitle: "Keep for Later")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = url.lastPathComponent
        panel.directoryURL = url.deletingLastPathComponent()
        guard panel.runModal() == .OK, let target = panel.url else { return }
        let text = snapshot.text
        Task {
            do {
                try await Task.detached(priority: .userInitiated) {
                    // NSSavePanel already confirmed replacing an existing file.
                    let current = try CoordinatedFileIO.currentState(target)?.1
                    _ = try CoordinatedFileIO.write(Data(text.utf8), to: target, expectedBase: current)
                    RecoveryStore.removeUnsavedBuffer(for: url)
                }.value
                openDocument(target)
            } catch {
                showError("Couldn’t save “\(target.lastPathComponent)”", error)
            }
        }
    }

    func showError(_ title: String, _ error: any Error) {
        alert = AlertItem(title: title, message: error.localizedDescription)
    }

    /// Feeds File ▸ Open Recent (folders and documents, newest first) and the Dock menu.
    func noteRecent(_ url: URL) {
        let url = url.standardizedFileURL
        recentURLs = Array(([url] + recentURLs.filter { $0.standardizedFileURL != url }).prefix(Self.recentLimit))
        UserDefaults.standard.set(recentURLs.map(\.path), forKey: "recentURLs")
        NSDocumentController.shared.noteNewRecentDocumentURL(url)
    }

    func isFavorite(_ url: URL) -> Bool {
        favorites.contains(url.standardizedFileURL)
    }

    func toggleFavorite(_ url: URL) {
        let url = url.standardizedFileURL
        if isFavorite(url) { favorites.removeAll { $0 == url } } else { favorites.append(url) }
        UserDefaults.standard.set(favorites.map(\.path), forKey: "favorites")
    }

    /// A favorite was clicked: a file opens; a folder is revealed and expanded in the explorer.
    func openFavorite(_ url: URL) {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            alert = AlertItem(title: "“\(url.lastPathComponent)” no longer exists",
                              message: "It was moved or deleted. Remove it from Favorites with its context menu.")
            return
        }
        if isDirectory.boolValue {
            let url = url.standardizedFileURL
            if roots.contains(where: { $0.standardizedFileURL == url }) {
                // A workspace folder: its section is already in the explorer.
            } else if roots.contains(where: { Self.isInside(url, $0) }) {
                showInExplorer(url)  // expands the folders above it
                directoryCache.expand(url)
            } else {
                addRoot(url)
            }
            sidebarMode = .explorer
            showSidebar = true
        } else {
            openDocument(url)
        }
    }

    func clearRecents() {
        recentURLs = []
        UserDefaults.standard.removeObject(forKey: "recentURLs")
        NSDocumentController.shared.clearRecentDocuments(nil)
    }

    private func offerRecoveryIfNeeded(for session: DocumentSession) {
        guard let snapshot = RecoveryStore.unsavedBuffer(for: session.url), snapshot.text != session.text else { return }
        let alert = NSAlert()
        alert.messageText = "Recover unsaved changes to “\(session.displayName)”?"
        alert.informativeText = "\(Branding.productName) found unsaved text from \(snapshot.savedAt.formatted()). Restoring puts it in the editor (unsaved); the file on disk is unchanged until you save."
        alert.addButton(withTitle: "Restore")
        alert.addButton(withTitle: "Keep Disk Version")
        if alert.runModal() == .alertFirstButtonReturn {
            session.replaceText(snapshot.text)
        } else {
            _ = try? RecoveryStore.save(snapshot.text, for: session.url, kind: .discardedLocal)
            RecoveryStore.removeUnsavedBuffer(for: session.url)
        }
    }

    // MARK: Editing and saving

    private func textDidChange(in session: DocumentSession) {
        session.noteEdited()
        if session.id == activeSessionID { preview.textDidChange(in: session) }
        if autosaveSuspended.contains(session.id) {
            unseenAgentEdits.insert(session.id)
        } else {
            unseenAgentEdits.remove(session.id)
            if autosave { scheduleAutosave(session) }
        }
    }

    /// Whether closing or quitting saves `session` instead of asking: with Autosave on, unless an
    /// agent's edit is the last change or the file cannot be written now.
    func savesWithoutAsking(_ session: DocumentSession) -> Bool {
        autosave && session.availability == .ready && !unseenAgentEdits.contains(session.id)
    }

    /// Saves the edits Autosave is about to save (the app is going to the background).
    func flushAutosaves() {
        for id in Array(autosaveTasks.keys) {
            autosaveTasks[id]?.cancel()
            autosaveTasks[id] = nil
            guard let session = allSessions.first(where: { $0.id == id }), session.isDirty,
                  savesWithoutAsking(session) else { continue }
            Task { report(save: await session.save(), for: session) }
        }
    }

    /// Makes `change` (an agent's edit from a terminal) without Autosave saving it: the user sees
    /// it first. A save the user's typing has already scheduled is dropped too; their next edit,
    /// or a save, saves both.
    func withoutAutosave<T>(_ session: DocumentSession, _ change: () -> T) -> T {
        autosaveTasks[session.id]?.cancel()
        autosaveTasks[session.id] = nil
        autosaveSuspended.insert(session.id)
        defer { autosaveSuspended.remove(session.id) }
        return change()
    }

    private func scheduleAutosave(_ session: DocumentSession) {
        autosaveTasks[session.id]?.cancel()
        autosaveTasks[session.id] = Task { [weak self, weak session] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled, let session, session.isDirty, session.availability == .ready else { return }
            let result = await session.save()
            self?.report(save: result, for: session)
        }
    }

    func saveActive() {
        guard let session = activeSession else { return }
        Task {
            let result = await session.save()
            report(save: result, for: session)
        }
    }

    func saveAll() async -> Bool {
        await save(allSessions)
    }

    /// Saves the dirty ones of `sessions`; false when one could not be saved.
    func save(_ sessions: [DocumentSession]) async -> Bool {
        var ok = true
        for session in sessions where session.isDirty {
            let result = await session.save()
            report(save: result, for: session)
            if case .saved = result {} else { ok = false }
        }
        return ok
    }

    func report(save result: DocumentSession.SaveResult, for session: DocumentSession) {
        switch result {
        case .saved:
            unseenAgentEdits.remove(session.id)
            settingsFileWasSaved(session)
        case .conflict:
            log("Not saved: \(session.displayName) changed on disk. Resolve the conflict banner first.", error: true)
        case .failed(let message):
            log("Save failed for \(session.displayName): \(message)", error: true)
            alert = AlertItem(title: "Couldn’t save “\(session.displayName)”", message: message)
        }
    }

    func toggleAutosave() {
        settings.autosave.toggle()
    }

    func toggleLineNumbers() {
        settings.lineNumbers.toggle()
    }

    /// The app wrote `url` itself (settings.json): a tab showing it reads it again, as it would
    /// after another program's change (a tab with unsaved edits shows the conflict instead).
    private func fileWasWritten(_ url: URL) {
        let path = url.standardizedFileURL.path
        for session in allSessions where session.url.standardizedFileURL.path == path { session.reconcileWithDisk() }
    }

    /// A settings file saved in the app applies at once (other programs' edits apply when the app
    /// becomes active).
    private func settingsFileWasSaved(_ session: DocumentSession) {
        let path = session.url.standardizedFileURL.path
        if path == settings.fileURL.standardizedFileURL.path {
            let hadError = settings.loadError != nil
            settings.load()
            if let error = settings.loadError {
                log(error, error: true)
            } else if !settings.issues.isEmpty {
                log("\(SettingsFile.fileName): " + settings.issues.map(\.description).joined(separator: "; "), error: true)
            } else if hadError {
                log("\(SettingsFile.fileName) can be read again; its settings apply.")
            }
        } else if path == keys.fileURL.standardizedFileURL.path {
            keys.load()
            if let error = keys.loadError { log(error, error: true) }
        }
    }

    /// FSEvents can coalesce or drop events; rescan when the app becomes active.
    func reconcileAll() {
        for session in allSessions { session.reconcileWithDisk() }
        directoryCache.reloadLoaded()
        reloadTemplates()
        reloadCitationStyles()
        git.refresh(roots: roots, delay: .zero)
        refreshWorktrees()
    }

    // MARK: Settings

    /// Pushes Settings (and the app zoom) into the editor, preview and terminal.
    func applySettings() {
        let zoom = settings.zoom
        MarkdownHighlighter.scale = CGFloat(settings.editorFontSize / 16 * zoom)
        SessionEditor.maxColumnWidth = CGFloat(settings.editorColumnWidth * zoom)
        EditorRegistry.spellChecking = settings.spellChecking
        EditorRegistry.lineNumbers = settings.lineNumbers
        editors.applySettings()
        preview.zoom = CGFloat(zoom)
        preview.monospaced = settings.previewMonospaced
        terminals.setFontSize(Float(settings.terminalFontSize * zoom))
        let skin = AppSkin(rawValue: settings.skin) ?? .obsidianite
        let mode = AppearanceMode(rawValue: settings.appearanceMode) ?? .auto
        if skin != AppTheme.skin {
            AppTheme.skin = skin
            AppTheme.mode = mode
            AppTheme.applyAppearance()
            editors.applySettings()  // re-highlight with the new colours
        } else if mode != AppTheme.mode {
            // The new appearance redraws what follows it (appearanceDidChange).
            AppTheme.mode = mode
            AppTheme.applyAppearance()
        }
        preview.look = lookKey
        let library = StyleLibrary.discover(setting: settings.stylesFolder)
        if library != styleLibrary {
            styleLibrary = library
            preview.styleLibrary = library
            reloadDeckThemes()
            applyPreviewStyle()
        }
        if appliedPreviewStyle != .some(previewStyleName) { applyPreviewStyle() }
        terminals.setAppearance(.init(skin: skin, theme: settings.terminalTheme, fontFamily: settings.terminalFontFamily,
                                      lineSpacing: Int(settings.terminalLineSpacing),
                                      cursorStyle: settings.terminalCursorStyle, cursorBlink: settings.terminalCursorBlink))
    }

    /// settings.json in an editor tab (written first when there is none yet). Saving it applies it.
    func openSettingsFile() {
        let url = settings.fileURL
        if !FileManager.default.fileExists(atPath: url.path) {
            settings.writeFile()
            guard FileManager.default.fileExists(atPath: url.path) else {
                alert = AlertItem(title: "Couldn’t make \(SettingsFile.fileName)",
                                  message: settings.saveError ?? settings.loadError ?? url.path)
                return
            }
        }
        openDocument(url)
    }

    /// What the preview page depends on beyond its style: the skin and, in the macOS skin, whether
    /// the system is light or dark (Mermaid diagrams are themed when the page loads).
    private var lookKey: String {
        guard AppTheme.skin == .native else { return AppTheme.skin.rawValue }
        let dark = NSApplication.shared.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return "native-" + (dark ? "dark" : "light")
    }

    /// The system switched between Light and Dark: in the macOS skin the editor's computed colours
    /// and the preview's diagrams follow. Dynamic colours elsewhere follow by themselves.
    private func appearanceDidChange() {
        guard AppTheme.skin == .native else { return }
        editors.applySettings()
        preview.look = lookKey
    }

    // MARK: Preview style

    func setPreviewStyle(_ name: String?) {
        settings.previewStyle = name ?? ""
    }

    private func applyPreviewStyle() {
        appliedPreviewStyle = .some(previewStyleName)
        preview.styleCSS = previewStyleName.flatMap { styleLibrary?.style(named: $0)?.css }
    }

    // MARK: Output panel

    /// `show`: an error brings the Output panel forward, unless whoever asked already hears of it
    /// (a terminal's `starslash` command).
    func log(_ text: String, error: Bool = false, show: Bool = true) {
        output.append(OutputLine(text: text, isError: error))
        if output.count > 2000 { output.removeFirst(output.count - 2000) }
        if error, show {
            bottomPanelTab = .output
            showBottomPanel = true
        }
    }

    // MARK: Local history

    func showLocalHistory(choosingFile: Bool = false) {
        guard let session = activeSession else { NSSound.beep(); return }
        localHistoryChoosesFile = choosingFile
        localHistorySession = session
    }

    /// Puts `text` (a local history version, described by `source`) in the buffer as one
    /// undoable edit, after keeping the current text in the recovery store.
    func restore(_ text: String, from source: String, in session: DocumentSession) {
        let current = session.text, url = session.url
        Task {
            do {
                try await Task.detached(priority: .userInitiated) {
                    _ = try RecoveryStore.save(current, for: url, kind: .discardedLocal)
                }.value
            } catch {
                showError("Couldn’t keep the current text before restoring", error)
                return
            }
            guard session.text == current else {
                alert = .init(title: "Nothing restored", message: "“\(session.displayName)” changed while the version was being restored. Try again.")
                return
            }
            session.replaceText(text)
            log("Restored \(session.displayName) from local history (\(source)).")
        }
    }

    // MARK: Following links

    /// Go ▸ Open Link: the link at the caret in the active document.
    func openLinkAtCaret() {
        if let session = activeSession, editors.openLinkAtCaret(in: session) { return }
        NSSound.beep()
    }

    func follow(_ target: MarkdownLinks.Target, from session: DocumentSession) {
        switch target {
        case .web(let url):
            NSWorkspace.shared.open(url)
        case .heading(let anchor):
            guard session.id == activeSessionID,
                  let heading = outlines[session.id]?.first(where: { $0.anchor == anchor }) else {
                log("No heading “#\(anchor)” in \(session.displayName).", error: true)
                NSSound.beep()
                return
            }
            reveal(line: heading.line)
        case .file(let url, let fragment):
            openLinkedFile(url, fragment: fragment)
        }
    }

    /// A local file a link points to: Markdown and text open here (at the heading after `#`),
    /// images, PDFs and office files in a viewer tab, other documents in their default app, and
    /// anything that could run something is only revealed in Finder (`FileOpening`).
    func openLinkedFile(_ url: URL, fragment: String? = nil) {
        let markdown = ["md", "markdown", "mdown", "mkd", "qmd", "rmd", "txt"]
        guard FileManager.default.fileExists(atPath: url.path) else {
            log("The link points to a missing file: \(url.path)", error: true)
            NSSound.beep()
            return
        }
        if markdown.contains(url.pathExtension.lowercased()) {
            guard let fragment else { openDocument(url); return }
            let openText = allSessions.first(where: { $0.url == url.standardizedFileURL })?.text
            Task {
                let line = await Task.detached(priority: .userInitiated) { () -> Int? in
                    var text = openText
                    if text == nil, let data = try? CoordinatedFileIO.read(url).0 { text = try? TextFileCodec.decode(data).text }
                    return text.flatMap { MarkdownPreviewRenderer.render($0).outline.first { $0.anchor == fragment }?.line }
                }.value
                openDocument(url, line: line)
            }
        } else if let kind = ViewerKind(url: url) {
            openViewer(url, kind: kind)
        } else if FileOpening.isSafeToOpen(url) {
            NSWorkspace.shared.open(url.resolvingSymlinksInPath())
        } else {
            log("Revealed \(url.lastPathComponent) in Finder instead of opening it from a link.")
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    /// Rescans the files that link to the active document (Outline sidebar ▸ Linked From).
    func refreshBacklinks() async {
        guard let session = activeSession else { return }
        await backlinks.scan(session.url, roots: roots, openDocuments: search.openDocuments())
    }

    // MARK: Outline navigation

    func reveal(line: Int) {
        guard let session = activeSession else { return }
        editors.reveal(line: line, in: session)
        preview.scrollToSourceLine(line)
    }

    /// The editor of a document that was just opened or switched to is installed by SwiftUI on
    /// the next update; scroll once it is in its window.
    private func revealWhenShown(_ session: DocumentSession, line: Int, column: Int, length: Int) {
        Task {
            for _ in 0..<20 {
                try? await Task.sleep(for: .milliseconds(25))
                if editors.editor(for: session).textView.window != nil { break }
            }
            guard session.id == activeSessionID else { return }
            editors.editor(for: session).reveal(line: line, column: column, length: length)
            preview.scrollToSourceLine(line)
        }
    }

    /// View ▸ Preview with Pandoc: the active document as Pandoc and the export's Lua filter
    /// render it (footnotes, divs, citations …), shown in the preview until the next edit.
    func previewWithPandoc() {
        guard let session = activeSession, !isRenderingWithPandoc else { return }
        showPreview = true
        isRenderingWithPandoc = true
        let text = session.text, url = session.url, revision = session.revision, library = styleLibrary
        Task {
            defer { isRenderingWithPandoc = false }
            do {
                let output = try await PandocCheck.render(text, sourceURL: url, library: library)
                for line in output.log.split(separator: "\n") { log("Pandoc: \(line)") }
                preview.showPandocRendering(output.html, for: session, revision: revision)
            } catch {
                log("Pandoc preview failed for \(session.displayName): \(error.localizedDescription)", error: true)
                showError("Couldn’t preview with Pandoc", error)
            }
        }
    }

    /// Format menu: inline markers toggled around the selection, or the word at the caret.
    enum InlineFormat: CaseIterable, Identifiable {
        case bold, italic, strikethrough, code

        var id: Self { self }
        var marker: String {
            switch self {
            case .bold: "**"
            case .italic: "*"
            case .strikethrough: "~~"
            case .code: "`"
            }
        }
        var title: String {
            switch self {
            case .bold: "Bold"
            case .italic: "Italic"
            case .strikethrough: "Strikethrough"
            case .code: "Inline Code"
            }
        }
    }

    func toggle(_ format: InlineFormat) {
        guard let session = activeSession else { return }
        if !editors.format(in: session, { MarkdownFormatting.toggle(format.marker, in: $0, selection: $1) }) { NSSound.beep() }
    }

    /// Line commands (Format menu, palette): move lines (also the editor's own ⌥↑/⌥↓ keys,
    /// `EditorAction`), Toggle Task, Toggle Comment (⌘/),
    /// Heading levels (⌥⌘0–⌥⌘6).
    func editLines(_ command: @escaping (NSString, NSRange) -> MarkdownFormatting.Edit?) {
        guard let session = activeSession else { return }
        if !editors.format(in: session, command) { NSSound.beep() }
    }

    func moveLines(down: Bool) { editLines { MarkdownLineEditing.moveLines(in: $0, selection: $1, down: down) } }
    func toggleTask() { editLines { MarkdownLineEditing.toggleTask(in: $0, selection: $1) } }
    func toggleComment() { editLines { MarkdownLineEditing.toggleComment(in: $0, selection: $1) } }
    func setHeading(_ level: Int) { editLines { MarkdownLineEditing.setHeading(level, in: $0, selection: $1) } }

    /// Format ▸ Move Section Up/Down (⌃⌘↑ ⌃⌘↓): the section at the caret, or the one whose
    /// heading is on `line` (the Outline's context menu), swapped with its sibling.
    func moveSection(down: Bool, line: Int? = nil) {
        editLines { text, selection in
            var location = selection.location
            if let line {
                location = 0
                for _ in 1..<max(line, 1) where location < text.length {
                    location = NSMaxRange(text.lineRange(for: NSRange(location: location, length: 0)))
                }
            }
            return MarkdownSections.move(in: text, at: location, down: down, selection: selection)
        }
    }

    /// Format ▸ Insert Footnote: `[^n]` at the caret and its definition after the paragraph,
    /// with the caret there to write the note.
    func insertFootnote() { editLines { MarkdownFootnotes.insert(in: $0, selection: $1) } }
    func insertTable() { editLines { MarkdownTables.insert(in: $0, selection: $1) } }

    /// Format ▸ Link (⌘K): a link around the selection, to the URL on the clipboard if there is one.
    func insertLink() {
        guard let session = activeSession else { return }
        let clipboard = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines)
        if !editors.format(in: session, { MarkdownFormatting.link(in: $0, selection: $1, url: clipboard) }) { NSSound.beep() }
    }

    /// Edit ▸ Paste as Markdown (⌥⌘V): rich text on the clipboard (HTML, else RTF) converted by
    /// Pandoc and inserted at the selection; plain text is pasted as it is.
    func pasteAsMarkdown() {
        guard let session = activeSession else { return }
        let pasteboard = NSPasteboard.general
        let source: RichTextToMarkdown.Source
        if let html = pasteboard.data(forType: .html) {
            source = .html(html)
        } else if let rtf = pasteboard.data(forType: .rtf) {
            source = .rtf(rtf)
        } else if let text = pasteboard.string(forType: .string) {
            insert(text, in: session)
            return
        } else {
            NSSound.beep()
            return
        }
        Task {
            do {
                insert(try await RichTextToMarkdown.convert(source), in: session)
            } catch {
                showError("Couldn’t paste as Markdown", error)
            }
        }
    }

    /// Replaces the selection in `session`'s editor as one undo step.
    private func insert(_ text: String, in session: DocumentSession) {
        let inserted = editors.format(in: session) { _, selection in
            .init(range: selection, replacement: text,
                  selection: NSRange(location: selection.location + (text as NSString).length, length: 0))
        }
        if !inserted { NSSound.beep() }
    }

    /// Format ▸ Format Table (⌥⇧F): the table at the caret, or every table in the document.
    func formatTables() {
        guard let session = activeSession else { return }
        if !editors.formatTables(in: session) { NSSound.beep() }
    }

    /// Link completion in the editor: headings of the document after "#", otherwise workspace
    /// files (only images in `![…](`), relative to the document.
    private func linkCompletions(for session: DocumentSession, _ context: MarkdownLinks.DestinationContext) -> [String] {
        if let linked = linkedDocument(session, context) {
            // Another document's headings: from its tab when it is open, else as last read
            // (`prepareLinkCompletions` reads it off the main actor).
            let open = allSessions.first { $0.url == linked.url }.flatMap { outlines[$0.id]?.map(\.anchor) }
            let anchors = open ?? LinkedAnchors.shared.cachedAnchors(of: linked.url) ?? []
            let ranked = linked.query.isEmpty ? anchors : FuzzyMatch.rank(linked.query, anchors, limit: 50) { $0 }.map(\.item)
            return ranked.prefix(50).map { linked.path + "#" + $0 }
        }
        if context.partial.hasPrefix("#") {
            let query = String(context.partial.dropFirst())
            let anchors = (outlines[session.id] ?? []).map(\.anchor) + (attributeIdentifiers[session.id] ?? [])
            let ranked = query.isEmpty ? anchors : FuzzyMatch.rank(query, anchors, limit: 50) { $0 }.map(\.item)
            return ranked.prefix(50).map { "#" + $0 }
        }
        fileIndex.refreshIfNeeded(roots: roots)
        // The files from this document, prepared once per document and file list; the text view
        // asks more than once per keystroke, so the last answer is kept too.
        let key = LinkCompletionCache.Key(document: session.url, isImage: context.isImage, generation: fileIndex.generation)
        if linkCompletionCache?.key != key {
            let files = fileIndex.entries.map(\.file.url).filter {
                $0.standardizedFileURL != session.url && (!context.isImage || MarkdownLinks.isImage($0))
            }
            linkCompletionCache = LinkCompletionCache(
                key: key, files: MarkdownLinks.FileCompletions(files: files, from: session.url.deletingLastPathComponent()))
        }
        guard var cache = linkCompletionCache else { return [] }
        if let last = cache.last, last.partial == context.partial { return last.result }
        let result = cache.files.completions(for: context.partial)
        cache.last = (context.partial, result)
        linkCompletionCache = cache
        return result
    }

    /// A link destination naming another Markdown document and a heading (`notes.md#uv`): the
    /// document, the path as typed and what follows "#".
    private func linkedDocument(_ session: DocumentSession, _ context: MarkdownLinks.DestinationContext)
        -> (url: URL, path: String, query: String)? {
        guard !context.isImage, let hash = context.partial.firstIndex(of: "#"), hash != context.partial.startIndex else { return nil }
        let path = String(context.partial[..<hash])
        let destination = path.hasPrefix("<") ? String(path.dropFirst()) : path
        guard case .file(let url, _)? = MarkdownLinks.target(of: destination, from: session.url),
              ["md", "markdown", "mdown", "mkd", "qmd", "rmd"].contains(url.pathExtension.lowercased()) else { return nil }
        return (url, path, String(context.partial[context.partial.index(after: hash)...]))
    }

    /// Reads the linked document's headings off the main actor, unless its tab has them.
    func prepareLinkCompletions(for session: DocumentSession, _ context: MarkdownLinks.DestinationContext) async {
        guard let linked = linkedDocument(session, context), !allSessions.contains(where: { $0.url == linked.url }) else { return }
        let url = linked.url
        _ = await Task.detached(priority: .userInitiated) { LinkedAnchors.shared.anchors(of: url) }.value
    }

    /// Citation completion: the keys of the bibliography the front matter names (and of its
    /// `references:`), ranked by what was typed after `@`.
    /// Nil when the document names no bibliography (the editor then offers its usual words).
    private func citationCompletions(for session: DocumentSession, _ partial: String) -> [String]? {
        guard let key = prepareCitationCompletions(for: session, frontMatter: FrontMatter.split(session.text).0) else { return nil }
        guard var cache = citationCompletionCache, cache.key == key else {
            // A large bibliography is still being prepared: keys that start with what was typed.
            let typed = partial.lowercased()
            var entries = (key.references.map(Citations.cslYAMLEntries(in:)) ?? []) + bibliographies.entries(for: key.files)
            entries = entries.filter { $0.key.lowercased().hasPrefix(typed) }
            return Array(Citations.Completions(Array(entries.prefix(500))).completions(for: "").prefix(50))
        }
        if let last = cache.last, last.partial == partial { return last.result }
        let result = cache.completions.completions(for: partial)
        cache.last = (partial, result)
        citationCompletionCache = cache
        return result
    }

    /// Makes the citation completion list for the document's bibliography current: at once for a
    /// small one, off the main actor for a large one (thousands of entries take a moment to
    /// prepare). Returns the list's key; nil when the document names no bibliography.
    @discardableResult
    func prepareCitationCompletions(for session: DocumentSession, frontMatter: FrontMatter?) -> CitationCompletionCache.Key? {
        let files = Citations.bibliographyFiles(in: frontMatter, documentFolder: session.url.deletingLastPathComponent())
        let references = frontMatter?.block(for: "references")
        guard !files.isEmpty || references != nil else { return nil }
        bibliographies.refresh(files)
        let key = CitationCompletionCache.Key(files: files, references: references, generation: bibliographies.generation)
        guard citationCompletionCache?.key != key, citationCompletionBuild != key else { return key }
        let entries = (references.map(Citations.cslYAMLEntries(in:)) ?? []) + bibliographies.entries(for: files)
        if entries.count <= 1000 {
            citationCompletionCache = CitationCompletionCache(key: key, completions: Citations.Completions(entries))
            citationCompletionBuild = nil
            return key
        }
        citationCompletionBuild = key
        Task {
            let completions = await Task.detached(priority: .userInitiated) { Citations.Completions(entries) }.value
            guard citationCompletionBuild == key else { return }
            citationCompletionBuild = nil
            citationCompletionCache = CitationCompletionCache(key: key, completions: completions)
        }
        return key
    }

    /// The bibliography of a document: each key's entry and where it is (nil: the front matter's
    /// `references:`). Reads the cache only; files not loaded yet start loading.
    struct DocumentBibliography {
        var files: [URL] = []
        var hasReferences = false
        var entries: [String: (entry: Citations.Entry, file: URL?)] = [:]
        /// False while a file is still loading, or when one is in a format not read here (RIS,
        /// EndNote): a key not in `entries` may still be in it, so none is reported missing.
        var isComplete = true
        var isEmpty: Bool { files.isEmpty && !hasReferences }
        /// Whether `key` is known to be missing (as Pandoc would leave it unresolved).
        func lacks(_ key: String) -> Bool { !isEmpty && isComplete && entries[key] == nil }
    }

    func bibliography(for session: DocumentSession) -> DocumentBibliography {
        let frontMatter = frontMatters[session.id] ?? FrontMatter.split(session.text).0
        let files = Citations.bibliographyFiles(in: frontMatter, documentFolder: session.url.deletingLastPathComponent())
        let references = frontMatter?.block(for: "references")
        guard !files.isEmpty || references != nil else { return DocumentBibliography() }
        bibliographies.refresh(files)
        let key = CitationCompletionCache.Key(files: files, references: references, generation: bibliographies.generation)
        if let cached = documentBibliographyCache, cached.key == key { return cached.value }
        var result = DocumentBibliography(files: files, hasReferences: references != nil,
                                          isComplete: bibliographies.isLoaded(files) && files.allSatisfy { Citations.Format(url: $0) != nil })
        for url in files.reversed() {
            for entry in bibliographies.entries(for: [url]) { result.entries[entry.key] = (entry, url) }
        }
        for entry in references.map(Citations.cslYAMLEntries(in:)) ?? [] { result.entries[entry.key] = (entry, nil) }
        documentBibliographyCache = (key, result)
        return result
    }

    /// ⌘-click on `@key`: the entry in the bibliography file (or the front matter's references).
    func openCitation(_ key: String, from session: DocumentSession) {
        let bibliography = bibliography(for: session)
        guard let found = bibliography.entries[key] else {
            log(bibliography.isEmpty
                ? "“\(session.displayName)” has no bibliography: add `bibliography: file.bib` to its front matter."
                : "No entry “\(key)” in the bibliography of “\(session.displayName)”.", error: true)
            NSSound.beep()
            return
        }
        if let file = found.file {
            openDocument(file, line: max(found.entry.line, 1))
        } else {
            // `references:` in the front matter: entry lines count from the line after `---`.
            openDocument(session.url, line: found.entry.line + 1)
        }
    }

    struct CitationCompletionCache {
        struct Key: Equatable {
            var files: [URL]
            var references: String?
            var generation: Int
        }
        var key: Key
        var completions: Citations.Completions
        var last: (partial: String, result: [String])?
    }

    struct LinkCompletionCache {
        struct Key: Equatable {
            var document: URL
            var isImage: Bool
            var generation: Int
        }
        var key: Key
        var files: MarkdownLinks.FileCompletions
        var last: (partial: String, result: [String])?
    }

    func showPalette(_ text: String) {
        palette = PaletteRequest(text: text)
    }

    // MARK: Panels

    /// Activity bar behaviour: clicking the active view hides the sidebar, another view switches to it.
    func toggleSidebar(_ mode: SidebarMode) {
        if showSidebar && sidebarMode == mode {
            showSidebar = false
        } else {
            sidebarMode = mode
            showSidebar = true
        }
    }

    /// ⇧⌘F: shows the Search sidebar and focuses its field. A single-line editor selection
    /// becomes the query, as in VS Code.
    func showSearch() {
        if let session = activeSession, let selected = editors.selectedText(in: session),
           !selected.isEmpty, selected.count <= 200, !selected.contains("\n") {
            search.query = selected
        }
        sidebarMode = .search
        showSidebar = true
        search.requestFocus()
    }

    /// Opens the Export view in the sidebar (menu command ⇧⌘X: always shows it, never hides it).
    func showExport() {
        sidebarMode = .export
        showSidebar = true
    }

    func toggleTerminal() {
        if showBottomPanel && bottomPanelTab == .terminal {
            showBottomPanel = false
        } else {
            bottomPanelTab = .terminal
            showBottomPanel = true
        }
    }

    func openFolderPanel() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Open"
        if panel.runModal() == .OK { open(panel.urls) }
    }

    /// New Terminal: in the panel, or as an editor tab (Settings ▸ General ▸ New terminals).
    func openTerminal(at directory: URL?) {
        if settings.newTerminalsInEditor {
            newTerminalTab(in: directory ?? currentDirectory)
            return
        }
        terminals.newSession(in: directory ?? currentDirectory)
        bottomPanelTab = .terminal
        showBottomPanel = true
    }

    var terminalProfiles: [TerminalProfile] { TerminalProfile.builtIn + customTerminalProfiles }

    static func loadCustomProfiles() -> [TerminalProfile] {
        guard let data = UserDefaults.standard.data(forKey: "terminalProfiles") else { return [] }
        return (try? JSONDecoder().decode([TerminalProfile].self, from: data)) ?? []
    }

    /// Opens a terminal running `profile` in the shown workspace (its first folder unless
    /// `directory` is given). An agent program is looked up in the user's shell environment first;
    /// a second agent in the same workspace asks, since they would share its files and Git index.
    /// `replacing`: a stopped terminal whose place (tab or pane) the new one takes once it starts;
    /// cancelled or failed, the stopped terminal stays.
    func openTerminal(_ profile: TerminalProfile, at directory: URL? = nil, inEditor: Bool? = nil,
                      replacing entry: TerminalManager.StoppedTerminal? = nil) {
        let inEditor = inEditor ?? settings.newTerminalsInEditor
        let folder = directory ?? roots.first ?? currentDirectory
        if profile.isAgent {
            let others = terminals.visibleSessions.filter { $0.profile.isAgent && $0.activity != .exited }
            if !others.isEmpty {
                let alert = NSAlert()
                alert.messageText = "Another agent is already running in this workspace"
                alert.informativeText = "Agents in one worktree share its files and its Git index, and can undo each other’s work. For independent tasks, give each agent its own worktree (New Worktree…). Worktrees are not a sandbox: agents can still reach other folders."
                alert.addButton(withTitle: "Open Anyway")
                alert.addButton(withTitle: "Cancel")
                guard alert.runModal() == .alertFirstButtonReturn else { return }
            }
        }
        Task {
            var executable: URL?
            if let name = profile.programName {
                if let known = locatedPrograms[name], FileManager.default.isExecutableFile(atPath: known.path) {
                    executable = known
                } else {
                    do {
                        executable = try await ShellProgramLocator.locate(name)
                        locatedPrograms[name] = executable
                    } catch {
                        showError("Can’t start \(profile.name)", error)
                        return
                    }
                }
            }
            let command = profile.command(executable: executable, shell: ShellProgramLocator.userShell)
            if profile.kind != .shell, command == nil {
                alert = AlertItem(title: "Can’t start \(profile.name)", message: "The profile has no command.")
                return
            }
            if let entry, terminals.stoppedEntry(entry.id) != nil {
                showTerminal(terminals.start(entry, command: command, profile: profile, in: folder))
                return
            }
            if inEditor {
                newTerminalTab(in: folder, command: command, profile: profile)
                return
            }
            terminals.newSession(in: folder, command: command, profile: profile)
            bottomPanelTab = .terminal
            showBottomPanel = true
        }
    }

    /// Starts the profile a stopped terminal ran (an agent, a command) where it ran, when the user
    /// asks; a folder that is gone falls back to the workspace's first folder.
    func restart(_ entry: TerminalManager.StoppedTerminal, with profile: TerminalProfile) {
        if entry.workspaceID != activeWorkspaceID { switchWorkspace(to: entry.workspaceID) }
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: entry.directory, isDirectory: &isDirectory) && isDirectory.boolValue
        // In its place (an editor tab or the panel's), or where it was if it is closed meanwhile.
        openTerminal(profile, at: exists ? URL(fileURLWithPath: entry.directory, isDirectory: true) : nil,
                     inEditor: terminals.inEditor.contains(entry.id), replacing: entry)
    }

    /// Shows a terminal wherever it is: its workspace, the panel, the tab; answers its attention request.
    func showTerminal(_ session: TerminalSession) {
        if let workspace = session.workspaceID, workspace != activeWorkspaceID { switchWorkspace(to: workspace) }
        if terminals.inEditor.contains(session.id) {
            activate(.terminal(session.id))
            terminals.markViewed(session)
            return
        }
        bottomPanelTab = .terminal
        showBottomPanel = true
        terminals.activate(session)
        terminals.markViewed(session)
    }

    /// Directory for terminal actions: the active document's folder, the active terminal tab's,
    /// else the first root.
    var currentDirectory: URL? {
        activeSession?.url.deletingLastPathComponent()
            ?? activeTerminalTab.map { URL(fileURLWithPath: $0.workingDirectory, isDirectory: true) }
            ?? roots.first
    }
}

// MARK: - Workspaces

extension WorkspaceModel {
    static var workspaceStoreURL: URL {
        #if DEBUG
        // Visual checks run on a store of their own (DebugSnapshot).
        if let path = ProcessInfo.processInfo.environment["STARSLASH_WORKSPACES_FILE"], !path.isEmpty {
            return URL(fileURLWithPath: path)
        }
        #endif
        return AppPaths.applicationSupport.appendingPathComponent(WorkspaceState.fileName)
    }

    /// Reads `workspaces.json`; on the first launch with it, takes over the folders and tabs kept
    /// in UserDefaults before (which are left in place).
    fileprivate func loadWorkspaces() {
        let loaded = WorkspaceState.load(from: Self.workspaceStoreURL)
        storeMustNotSave = loaded.mustNotSave
        if let problem = loaded.problem { log(problem, error: true) }
        if let state = loaded.state {
            // DocumentSession's URLs are standardized (which also drops a leading /private).
            workspaceState = state.mappingPaths { URL(fileURLWithPath: $0).standardizedFileURL.path }
        } else if loaded.problem == nil {
            let defaults = UserDefaults.standard
            workspaceState = WorkspaceState.migrated(
                roots: (defaults.array(forKey: "roots") as? [String]) ?? [],
                openDocuments: defaults.stringArray(forKey: "openDocuments") ?? [],
                activeDocument: defaults.string(forKey: "activeDocument"))
            saveWorkspaces()
        }
        for workspace in workspaceState.workspaces {
            if let records = workspace.terminals {
                // Terminals that were editor tabs come back as stopped editor tabs.
                pendingTerminalTabs[workspace.id] = terminals.restoreStopped(records, in: workspace.id)
            }
        }
        showRoots(existingRoots(of: workspaceState.active))
        terminals.shownWorkspace = activeWorkspaceID
        if let arrangement = workspaceState.active.arrangement { show(arrangement, restoring: true, atLaunch: true) }
        keepArrangements()
        search.query = workspaceState.active.searchQuery ?? ""
        updateWorkspaceEntries()
        refreshWorktrees()
    }

    fileprivate func saveWorkspaces() {
        guard !storeMustNotSave else { return }
        do {
            try workspaceState.save(to: Self.workspaceStoreURL)
            storeSaveFailed = false
        } catch {
            // Once per failure streak, not on every tab click.
            if !storeSaveFailed { log("Couldn’t save the workspaces: \(error.localizedDescription)", error: true) }
            storeSaveFailed = true
        }
    }

    /// A workspace's folders that exist now (an unmounted volume's are kept in the store).
    private func existingRoots(of workspace: WorkspaceState.Workspace) -> [URL] {
        workspace.roots.map { DirectoryCache.key(URL(fileURLWithPath: $0)) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    fileprivate func adopt(_ session: DocumentSession, into workspace: UUID) {
        allSessions.append(session)
        tabOrder.append(.document(session.id))
        sessionOwners[session.id] = workspace
    }

    func workspace(of session: DocumentSession) -> UUID? { sessionOwners[session.id] }

    /// Shows another workspace: its folders, tabs, active document and search. Its documents
    /// reopen the first time it is shown. Nothing else changes: other workspaces' documents
    /// stay open, terminals keep running, no Git command runs.
    func switchWorkspace(to id: UUID, activatingDocument: Bool = true) {
        guard id != activeWorkspaceID, workspaceState[id] != nil else { return }
        let started = ContinuousClock.now
        endArranging()
        persistOpenDocuments()
        workspaceState.activeWorkspace = id
        showActiveWorkspace(activatingDocument: activatingDocument)
        #if DEBUG
        FileHandle.standardError.write(Data("switch: \(started.duration(to: .now))\n".utf8))
        log("Switched to workspace “\(workspaceState.active.title)” in \(started.duration(to: .now).formatted(.units(allowed: [.milliseconds], fractionalPart: .show(length: 1))))")
        #else
        _ = started
        #endif
    }

    private func showActiveWorkspace(activatingDocument: Bool) {
        let workspace = workspaceState.active
        let layout = tabLayouts[workspace.id]
        editorSplit = nil
        activeTab = nil
        let available = existingRoots(of: workspace)
        if available.isEmpty, let missing = workspace.roots.first {
            // Deleted outside the app, or on a disk that is not attached: open documents stay
            // (with their unsaved text), nothing is pruned or recreated.
            alert = AlertItem(title: "“\(workspace.title)” is not available",
                              message: "\(missing) does not exist now (deleted, or on a disk that is not attached). Its open documents are kept; close the workspace when it is no longer needed.")
        }
        showRoots(available)
        terminals.shownWorkspace = workspace.id
        // Its own arrangement, as it was last shown (a new workspace keeps the window as it is).
        if let arrangement = workspace.arrangement { show(arrangement, restoring: true) }
        if showBottomPanel, bottomPanelTab == .terminal, let terminal = terminals.active {
            DispatchQueue.main.async { terminal.focus() }
        }
        let query = workspace.searchQuery ?? ""
        if search.query == query { search.refresh() } else { search.query = query }
        if restoredWorkspaces.contains(workspace.id) {
            if activatingDocument {
                showStoredDocuments(of: workspace, layout: layout)
            } else {
                // The caller activates a tab of this workspace next, in its split if it has one.
                editorSplit = storedSplit(of: workspace, layout: layout)
            }
        } else {
            preview.show(nil)
            restoreDocuments(of: workspace.id)
        }
        saveWorkspaces()
        if let pending = pendingTerminalCommands.removeValue(forKey: workspace.id) {
            // After the workspace's own tabs, so what a terminal asked for ends up in front.
            Task {
                try? await Task.sleep(for: .milliseconds(100))
                for command in pending where workspace.id == activeWorkspaceID { carryOut(command, in: workspace.id) }
            }
        }
    }

    /// A workspace's split editor as last shown in this run (`layout`), else as stored, over its
    /// open tabs: nil when it is not split, or when a pane's tab is no longer open (closing it
    /// ended the split). A pane left empty stays empty.
    private func storedSplit(of workspace: WorkspaceState.Workspace,
                             layout: (active: EditorTab?, split: SplitPanes<EditorTab>?)?) -> SplitPanes<EditorTab>? {
        if let layout {
            let tabs = tabs
            guard let split = layout.split, split.items.allSatisfy(tabs.contains) else { return nil }
            return split
        }
        guard let stored = workspace.split else { return nil }
        let split = stored.map(shownTab(forPath:))
        guard !split.items.isEmpty, split.items.count == stored.items.count else { return nil }
        return split
    }

    /// Shows a shown workspace's split and active tab as last shown in this run (`layout`), else
    /// as stored; its first tab when that is not open.
    private func showStoredDocuments(of workspace: WorkspaceState.Workspace,
                                     layout: (active: EditorTab?, split: SplitPanes<EditorTab>?)? = nil) {
        let tabs = tabs
        editorSplit = storedSplit(of: workspace, layout: layout)
        if let split = editorSplit {
            if let active = split.active, tabs.contains(active) {
                activate(active)
            } else {
                // Its focused pane is empty.
                preview.show(nil)
            }
        } else if let active = layout?.active, tabs.contains(active) {
            activate(active)
        } else if let active = workspace.activeDocument.flatMap(shownTab(forPath:)) ?? tabs.first {
            activate(active)
        } else {
            preview.show(nil)
        }
    }

    /// ⌥⌘→ / ⌥⌘←.
    func switchToAdjacentWorkspace(_ offset: Int) {
        guard workspaceState.workspaces.count > 1 else { NSSound.beep(); return }
        switchWorkspace(to: workspaceState.neighbour(offset))
    }

    /// Shows the workspace of the worktree at `path`, creating it the first time.
    func openWorktree(_ path: String) {
        let canonical = GitWorktrees.canonicalPath(path) ?? path
        if let existing = workspaceState.workspaces.first(where: { workspace in
            workspace.roots.count == 1 && (GitWorktrees.canonicalPath(workspace.roots[0]) ?? workspace.roots[0]) == canonical
        }) {
            switchWorkspace(to: existing.id)
            return
        }
        guard FileManager.default.fileExists(atPath: canonical) else {
            alert = AlertItem(title: "The worktree is not available", message: "\(canonical) does not exist (an unmounted disk, or it was deleted).")
            return
        }
        let workspace = WorkspaceState.Workspace(roots: [DirectoryCache.key(URL(fileURLWithPath: canonical)).path])
        workspaceState.workspaces.append(workspace)
        restoredWorkspaces.insert(workspace.id)
        switchWorkspace(to: workspace.id)
    }

    /// Closes a workspace, its tabs (each unsaved one asks first; Cancel stops) and its terminals
    /// (asked once if programs run in them), then shows a neighbour. Its folders and files are not
    /// touched; the last workspace cannot be closed.
    func closeWorkspace(_ id: UUID) {
        guard workspaceState.workspaces.count > 1, workspaceState[id] != nil else { NSSound.beep(); return }
        let ownsTerminals = !terminals.sessions(of: id).isEmpty
        if allSessions.contains(where: { sessionOwners[$0.id] == id }) || ownsTerminals {
            // Unsaved tabs and running programs ask in their own workspace.
            switchWorkspace(to: id)
            let running = terminals.sessions(of: id).flatMap { $0.runningProgramNames() }
            if !running.isEmpty {
                let alert = NSAlert()
                alert.messageText = "Close the workspace and stop its terminal programs?"
                alert.informativeText = "Still running: \(Array(Set(running)).sorted().joined(separator: ", "))."
                alert.addButton(withTitle: "Close Workspace")
                alert.addButton(withTitle: "Cancel")
                guard alert.runModal() == .alertFirstButtonReturn else { return }
            }
            for session in sessions {
                if !close(session) { return }
            }
            _ = terminals.closeAll(of: id, confirming: false)
        }
        // Stopped terminals remembered from the last run go too, and its viewers.
        _ = terminals.closeAll(of: id, confirming: false)
        let closedViewers = Set(viewers.filter { $0.workspaceID == id }.map { EditorTab.viewer($0.id) })
        viewers.removeAll { $0.workspaceID == id }
        tabOrder.removeAll(where: closedViewers.contains)
        if settingsTabWorkspace == id {
            tabOrder.removeAll { $0 == .settings }
            settingsTabWorkspace = nil
        }
        // A tab whose save is still running closes when it finishes; it is no longer shown.
        unavailableDocumentPaths[id] = nil
        restoredWorkspaces.remove(id)
        pendingTerminalTabs[id] = nil
        tabLayouts[id] = nil
        lastDocument[id] = nil
        let wasShown = id == activeWorkspaceID
        workspaceState.remove(id)
        if wasShown { showActiveWorkspace(activatingDocument: true) } else { saveWorkspaces() }
    }

    /// Lists the worktrees of every repository in the workspaces' folders (read-only, ADR 0007).
    func refreshWorktrees(delay: Duration = .zero) {
        worktreeRefresh?.cancel()
        let folders = Array(Set(workspaceState.workspaces.flatMap(\.roots)))
            .filter { FileManager.default.fileExists(atPath: $0) }
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
        worktreeRefresh = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let git = await git.executable() else { return }
            let (groups, directories) = await Task.detached(priority: .utility) { () -> ([[GitWorktrees.Worktree]], [URL]) in
                var repositories: [URL] = []
                var result: [[GitWorktrees.Worktree]] = []
                for folder in folders {
                    guard !Task.isCancelled,
                          let common = try? await GitWorktrees.commonDirectory(of: folder, git: git),
                          !repositories.contains(common),
                          let list = try? await GitWorktrees.list(in: folder, git: git) else { continue }
                    repositories.append(common)
                    result.append(list)
                }
                return (result, repositories)
            }.value
            guard !Task.isCancelled else { return }
            if groups != worktreeGroups { worktreeGroups = groups }
            let found = groups.flatMap { $0 }
            if found != worktrees { worktrees = found }
            if directories != repositoryDirectories {
                repositoryDirectories = directories
                rebuildWatcher()
            }
        }
    }

    fileprivate func updateWorkspaceEntries() {
        let entries = WorkspaceSwitcher.entries(workspaceState, worktrees: worktrees) { GitWorktrees.canonicalPath($0) ?? $0 }
        if entries != workspaceEntries { workspaceEntries = entries }
    }

    /// The shown workspace's entry, for the status bar.
    var activeWorkspaceEntry: WorkspaceSwitcher.Entry? {
        workspaceEntries.first(where: \.isActive)
    }
}
