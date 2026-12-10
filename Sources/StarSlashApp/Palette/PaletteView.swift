import AppKit
import StarSlashCore
import SwiftUI

/// What the palette is asked to show when it opens; a new request replaces an open palette.
struct PaletteRequest: Identifiable, Equatable {
    let id = UUID()
    /// "" opens Quick Open, ">" the command palette, ":" go to line, "@" go to heading, "#" go to
    /// a heading in any workspace document, "~" the workspace switcher.
    let text: String
}

/// The mode follows the query's first character, as in VS Code.
enum PaletteMode: Equatable {
    case files, commands, line, heading, workspaceHeading, workspaces

    static func parse(_ query: String) -> (mode: PaletteMode, text: String) {
        switch query.first {
        case ">": (.commands, String(query.dropFirst()))
        case ":": (.line, String(query.dropFirst()))
        case "@": (.heading, String(query.dropFirst()))
        case "#": (.workspaceHeading, String(query.dropFirst()))
        case "~": (.workspaces, String(query.dropFirst()))
        default: (.files, query)
        }
    }
}

struct PaletteCommand {
    let title: String
    let icon: String
    var shortcut: String?
    var isEnabled = true
    /// Commands that switch the palette's mode keep it open.
    var keepsPaletteOpen = false
    let action: @MainActor () -> Void
}

struct PaletteItem: Identifiable {
    let id: String
    let icon: String
    let title: AttributedString
    var subtitle: AttributedString?
    var detail: String?
    var isEnabled = true
    var keepsPaletteOpen = false
    let action: @MainActor () -> Void
}

/// Quick Open (⌘P), the command palette (⇧⌘P), go to line (⌃G) and go to heading, in one
/// floating panel at the top of the window (PLAN.md §2). Drawn in the app's colours and scaled
/// with the app zoom like the rest of the workbench.
struct PaletteView: View {
    @Environment(WorkspaceModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @State private var query: String
    @State private var items: [PaletteItem] = []
    @State private var selection = 0
    @State private var message: String?

    static let fileResultLimit = 60

    init(initialText: String) {
        _query = State(initialValue: initialText)
    }

    var body: some View {
        let zoom = model.settings.zoom
        let mode = PaletteMode.parse(query).mode
        ZStack(alignment: .top) {
            // Clicking anywhere outside the panel closes it.
            Color.black.opacity(0.001)
                .contentShape(Rectangle())
                .onTapGesture { dismiss() }

            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: icon(for: mode))
                        .font(.system(size: 15 * zoom))
                        .foregroundStyle(Color.themeIcon)
                    PaletteTextField(
                        text: $query,
                        placeholder: placeholder(for: mode),
                        fontSize: 16 * zoom,
                        onMove: move,
                        onSubmit: { run(selection) },
                        onCancel: dismiss
                    )
                    .frame(height: 22 * zoom)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)

                Rectangle().fill(Color.themePaneBorder).frame(height: 1)

                if items.isEmpty {
                    Text(message ?? "")
                        .font(model.settings.font(12))
                        .foregroundStyle(Color.themeSidebarText.opacity(0.6))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                } else {
                    results(zoom: zoom)
                    if let message {
                        Rectangle().fill(Color.themePaneBorder).frame(height: 1)
                        Text(message)
                            .font(model.settings.font(11))
                            .foregroundStyle(Color.themeSidebarText.opacity(0.6))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 6)
                    }
                }
            }
            .frame(maxWidth: 640 * zoom)
            .modifier(PalettePanel())
            .padding(.horizontal, 40)
            .padding(.top, 8)
        }
        .task(id: TaskKey(query: query, files: model.fileIndex.entries.count, loading: model.fileIndex.isLoading)) {
            await update()
        }
        .onAppear {
            model.fileIndex.refreshIfNeeded(roots: model.roots)
            if PaletteMode.parse(query).mode == .workspaces { model.refreshWorktrees() }
        }
        .accessibilityAddTraits(.isModal)
    }

    private struct TaskKey: Hashable {
        let query: String
        let files: Int
        let loading: Bool
    }

    // MARK: Results list

    private func results(zoom: Double) -> some View {
        let rowHeight = 30 * zoom
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        row(item, selected: index == selection, height: rowHeight)
                            .id(item.id)
                            .onTapGesture { run(index) }
                    }
                }
                .padding(.vertical, 4)
            }
            .frame(height: min(CGFloat(items.count) * rowHeight + 8, 12 * rowHeight + 8))
            .onChange(of: selection) { _, index in
                guard items.indices.contains(index) else { return }
                proxy.scrollTo(items[index].id)
            }
        }
    }

    private func row(_ item: PaletteItem, selected: Bool, height: CGFloat) -> some View {
        HStack(spacing: 8) {
            Image(systemName: item.icon)
                .foregroundStyle(selected ? Color.themeAccent : Color.themeIcon)
                .frame(width: 18 * model.settings.zoom)
            Text(item.title).lineLimit(1)
            if let subtitle = item.subtitle {
                Text(subtitle)
                    .font(model.settings.font(11.5))
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            Spacer(minLength: 12)
            if let detail = item.detail {
                Text(detail)
                    .font(model.settings.font(11.5).monospacedDigit())
                    .foregroundStyle(Color.themeSidebarText.opacity(0.6))
            }
        }
        .font(model.settings.font(13))
        .foregroundStyle(item.isEnabled ? Color.themeText : Color.themeText.opacity(0.4))
        .padding(.horizontal, 12)
        .frame(height: height)
        .background(selected ? Color.themeAccent.opacity(0.18) : .clear,
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .padding(.horizontal, 6)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
    }

    // MARK: Keyboard

    private func move(_ delta: Int) {
        guard !items.isEmpty else { return }
        selection = min(max(selection + delta, 0), items.count - 1)
    }

    private func run(_ index: Int) {
        guard items.indices.contains(index) else { return }
        let item = items[index]
        guard item.isEnabled else { return }
        if item.id.hasPrefix("cmd:") { Self.noteRecentCommand(String(item.id.dropFirst(4))) }
        if item.keepsPaletteOpen {
            item.action()
            return
        }
        dismiss()
        // Let the palette disappear before a command shows a panel or moves the focus.
        DispatchQueue.main.async { item.action() }
    }

    /// Titles of the commands run from the palette, most recent first (at most 8).
    static var recentCommands: [String] {
        UserDefaults.standard.stringArray(forKey: "recentPaletteCommands") ?? []
    }

    static func noteRecentCommand(_ title: String) {
        let recent = [title] + recentCommands.filter { $0 != title }
        UserDefaults.standard.set(Array(recent.prefix(8)), forKey: "recentPaletteCommands")
    }

    private func dismiss() {
        model.palette = nil
        if let session = model.activeSession { model.editors.focus(session) }
    }

    // MARK: Building results

    private func update() async {
        let (mode, text) = PaletteMode.parse(query)
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        var newItems: [PaletteItem] = []
        var newMessage: String?
        switch mode {
        case .files:
            (newItems, newMessage) = await fileItems(trimmed)
            if Task.isCancelled { return }
        case .commands:
            var ranked = FuzzyMatch.rank(trimmed, commands(), limit: 200) { $0.title }
            if trimmed.isEmpty {
                // Recently used commands first, most recent at the top, as in VS Code.
                let recent = Self.recentCommands
                let first = recent.compactMap { title in ranked.first { $0.item.title == title } }
                ranked = first + ranked.filter { !recent.contains($0.item.title) }
            }
            newItems = ranked.map { command, result in
                PaletteItem(id: "cmd:" + command.title, icon: command.icon,
                            title: highlighted(command.title, result.positions),
                            detail: command.shortcut, isEnabled: command.isEnabled,
                            keepsPaletteOpen: command.keepsPaletteOpen, action: command.action)
            }
            if newItems.isEmpty { newMessage = "No matching commands" }
        case .line:
            (newItems, newMessage) = lineItems(trimmed)
        case .heading:
            (newItems, newMessage) = headingItems(trimmed)
        case .workspaceHeading:
            // The first search reads every Markdown file; later ones only changed files.
            if items.isEmpty, !trimmed.isEmpty { message = "Reading headings…" }
            (newItems, newMessage) = await workspaceHeadingItems(trimmed)
            if Task.isCancelled { return }
        case .workspaces:
            (newItems, newMessage) = workspaceItems(trimmed)
        }
        items = newItems
        message = newMessage
        selection = 0
    }

    /// The switcher (⌃⌘W): workspaces, then worktrees without one. With an empty query the shown
    /// workspace comes last, so Return goes to another one.
    private func workspaceItems(_ text: String) -> ([PaletteItem], String?) {
        var entries = model.workspaceEntries
        if text.isEmpty, let index = entries.firstIndex(where: \.isActive) {
            entries.append(entries.remove(at: index))
        }
        // Ranking would reorder an empty query too (shortest first).
        let ranked: [(item: WorkspaceSwitcher.Entry, result: FuzzyMatch.Result?)] = text.isEmpty
            ? entries.map { ($0, nil) }
            : FuzzyMatch.rank(text, entries, limit: 200) { [$0.title, $0.branch].compactMap { $0 }.joined(separator: " ") }.map { ($0.item, $0.result) }
        var items = ranked.map { entry, result -> PaletteItem in
            let titleCount = entry.title.count
            var terminalCount: String?
            if case .workspace(let id) = entry.target {
                let count = model.terminals.sessions(of: id).count
                if count > 0 { terminalCount = count == 1 ? "1 terminal" : "\(count) terminals" }
            }
            var subtitle = AttributedString([entry.isAvailable ? nil : "folder missing", entry.branch,
                                             entry.lockReason.map { $0.isEmpty ? "locked" : "locked: \($0)" }, terminalCount]
                .compactMap { $0 }.joined(separator: " · "))
            subtitle.foregroundColor = Color.themeSidebarText.opacity(0.55)
            let detail: String
            switch entry.target {
            case .workspace: detail = entry.isActive ? "current" : ""
            case .worktree: detail = "worktree"
            }
            return PaletteItem(
                id: entry.id,
                icon: entry.branch == nil ? "folder" : "arrow.triangle.branch",
                title: highlighted(entry.title, (result?.positions ?? []).filter { $0 < titleCount }),
                subtitle: subtitle, detail: detail.isEmpty ? nil : detail,
                isEnabled: !entry.isActive
            ) {
                switch entry.target {
                case .workspace(let id): model.switchWorkspace(to: id)
                case .worktree(let path): model.openWorktree(path)
                }
            }
        }
        if !model.worktrees.isEmpty, text.isEmpty || "new worktree".localizedCaseInsensitiveContains(text) {
            items.append(PaletteItem(id: "action:newWorktree", icon: "plus", title: AttributedString("New Worktree…"),
                                     detail: model.keys.symbols("go.newWorktree")) { model.beginNewWorktree() })
        }
        if items.isEmpty { return ([], text.isEmpty ? nil : "No matching workspace") }
        let note = model.worktrees.isEmpty
            ? "Worktrees of the repositories in your folders appear here; create them with git worktree add."
            : nil
        return (items, note)
    }

    private func fileItems(_ text: String) async -> ([PaletteItem], String?) {
        let index = model.fileIndex
        guard !model.roots.isEmpty else {
            return (recentItems(), model.recentURLs.isEmpty ? model.keys.label("Open a folder", "file.open") + " to search its files." : nil)
        }
        if text.isEmpty {
            let recent = recentItems()
            return (recent, recent.isEmpty ? "Type to search \(index.entries.count.formatted()) files." : nil)
        }
        let entries = index.entries
        let query = FuzzyMatch.Query(text)
        let limit = Self.fileResultLimit
        let worker = Task.detached(priority: .userInitiated) {
            FuzzyMatch.rank(query, entries, limit: limit) { $0.candidate }
                .map { (file: $0.item.file, result: $0.result) }
        }
        let ranked = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        let items = ranked.map { fileItem($0.file, $0.result) }
        var note: String?
        if index.isLoading { note = entries.isEmpty ? "Listing workspace files…" : "Updating the file list…" }
        else if items.isEmpty { note = "No matching files" }
        else if index.truncated { note = "Only the first \(entries.count.formatted()) files are searched." }
        return (items, note)
    }

    /// Open tabs (most useful first) and recently opened files, for an empty query.
    private func recentItems() -> [PaletteItem] {
        var seen = Set<URL>()
        var urls: [URL] = []
        let tabs = model.sessions.filter { $0.id != model.activeSessionID }.map(\.url)
        for url in tabs + model.recentURLs where seen.insert(url.standardizedFileURL).inserted {
            guard !model.directoryCache.isDirectory(url), FileManager.default.fileExists(atPath: url.path) else { continue }
            urls.append(url)
        }
        return urls.prefix(20).map { url in
            let isOpen = model.sessions.contains { $0.url == url.standardizedFileURL }
            return PaletteItem(
                id: "recent:" + url.path, icon: "doc.text",
                title: AttributedString(url.lastPathComponent),
                subtitle: dimmed(abbreviated(url.deletingLastPathComponent())),
                detail: isOpen ? "open" : "recent",
                action: { [model] in model.openDocument(url) }
            )
        }
    }

    private func fileItem(_ file: WorkspaceFile, _ result: FuzzyMatch.Result) -> PaletteItem {
        let chars = Array(file.displayPath)
        let nameStart = (chars.lastIndex(of: "/") ?? -1) + 1
        let name = String(chars[nameStart...])
        let folder = nameStart > 0 ? String(chars[..<(nameStart - 1)]) : ""
        let namePositions = result.positions.filter { $0 >= nameStart }.map { $0 - nameStart }
        let folderPositions = result.positions.filter { $0 < nameStart - 1 }
        var subtitle = highlighted(folder, folderPositions)
        subtitle.foregroundColor = Color.themeSidebarText.opacity(0.55)
        return PaletteItem(
            id: "file:" + file.url.path,
            icon: file.isMarkdown ? "doc.text" : "doc",
            title: highlighted(name, namePositions),
            subtitle: subtitle,
            detail: file.cloudStatus == .notDownloaded ? "iCloud" : nil,
            action: { [model] in
                // Images, PDFs and office files open in a viewer tab (`openDocument`).
                if file.isMarkdown || Self.isText(file.url) || ViewerKind(url: file.url) != nil {
                    model.openDocument(file.url)
                } else {
                    NSWorkspace.shared.open(file.url)
                }
            }
        )
    }

    private func lineItems(_ text: String) -> ([PaletteItem], String?) {
        guard let session = model.activeSession else { return ([], "Open a document to go to a line.") }
        let lineCount = session.text.utf8.reduce(1) { $1 == UInt8(ascii: "\n") ? $0 + 1 : $0 }
        guard let line = Int(text), line >= 1 else {
            return ([], "Type a line number between 1 and \(lineCount.formatted()). Current line: \(model.cursor.line).")
        }
        let target = min(line, lineCount)
        return ([PaletteItem(id: "line", icon: "arrow.right.to.line", title: AttributedString("Go to line \(target)"),
                             detail: "of \(lineCount.formatted())",
                             action: { [model] in model.reveal(line: target) })], nil)
    }

    private func headingItems(_ text: String) -> ([PaletteItem], String?) {
        guard let session = model.activeSession else { return ([], "Open a document to go to a heading.") }
        let outline = model.outlines[session.id] ?? []
        guard !outline.isEmpty else { return ([], "This document has no headings.") }
        let ranked: [(item: OutlineItem, result: FuzzyMatch.Result)] = text.isEmpty
            ? outline.map { ($0, FuzzyMatch.Result(score: 0, positions: [])) }
            : FuzzyMatch.rank(text, outline, limit: 200) { $0.title }
        let items = ranked.map { heading, result in
            var title = AttributedString(String(repeating: "  ", count: max(0, heading.level - 1)))
            title.append(highlighted(heading.title, result.positions))
            return PaletteItem(id: "heading:\(heading.line):\(heading.anchor)", icon: "number",
                               title: title, detail: "Ln \(heading.line)",
                               action: { [model] in model.reveal(line: heading.line) })
        }
        return (items, items.isEmpty ? "No matching headings" : nil)
    }

    /// Go to Heading in Workspace (⌘T, "#"): the headings of every Markdown file in the
    /// workspace, each file read off the main actor once per change (`LinkedAnchors`); an open
    /// document's headings come from its tab, unsaved changes included.
    private func workspaceHeadingItems(_ text: String) async -> ([PaletteItem], String?) {
        guard !model.roots.isEmpty else { return ([], model.keys.label("Open a folder", "file.open") + " to search its headings.") }
        let files = model.fileIndex.entries.map(\.file).filter { $0.isMarkdown && $0.cloudStatus != .notDownloaded }
        guard !text.isEmpty else {
            return ([], "Type to search the headings of \(files.count.formatted()) Markdown files.")
        }
        var open: [URL: [OutlineItem]] = [:]
        for session in model.sessions { if let outline = model.outlines[session.id] { open[session.url] = outline } }
        let worker = Task.detached(priority: .userInitiated) { () -> [(file: WorkspaceFile, item: OutlineItem, result: FuzzyMatch.Result)] in
            var headings: [(file: WorkspaceFile, item: OutlineItem)] = []
            for file in files {
                if Task.isCancelled { return [] }
                let outline = open[file.url.standardizedFileURL] ?? LinkedAnchors.shared.outline(of: file.url) ?? []
                headings += outline.map { (file, $0) }
            }
            return FuzzyMatch.rank(text, headings, limit: 100) { $0.item.title }
                .map { (file: $0.item.file, item: $0.item.item, result: $0.result) }
        }
        let ranked = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        let items = ranked.map { file, heading, result in
            let folder = (file.displayPath as NSString).deletingLastPathComponent
            return PaletteItem(id: "wheading:\(file.url.path):\(heading.line)", icon: "number",
                               title: highlighted(heading.title, result.positions),
                               subtitle: dimmed(folder.isEmpty ? file.url.lastPathComponent : folder + "/" + file.url.lastPathComponent),
                               detail: "Ln \(heading.line)",
                               action: { [model] in model.openDocument(file.url, line: heading.line) })
        }
        var note: String?
        if model.fileIndex.isLoading { note = "Updating the file list…" } else if items.isEmpty { note = "No matching headings" }
        return (items, note)
    }

    // MARK: Commands

    private func commands() -> [PaletteCommand] {
        let model = model
        let session = model.activeSession
        let hasDocument = session != nil
        var list: [PaletteCommand] = [
            .init(title: "Go to File…", icon: "doc.text.magnifyingglass", shortcut: model.keys.symbols("go.file"), keepsPaletteOpen: true) { query = "" },
            .init(title: "Go to Line…", icon: "arrow.right.to.line", shortcut: model.keys.symbols("go.line"), isEnabled: hasDocument, keepsPaletteOpen: true) { query = ":" },
            .init(title: "Go to Heading…", icon: "number", shortcut: model.keys.symbols("go.heading"), isEnabled: hasDocument, keepsPaletteOpen: true) { query = "@" },
            .init(title: "Go to Heading in Workspace…", icon: "number", shortcut: model.keys.symbols("go.headingInWorkspace"), keepsPaletteOpen: true) { query = "#" },
            .init(title: "Switch Workspace…", icon: "square.stack", shortcut: model.keys.symbols("go.switchWorkspace"), keepsPaletteOpen: true) {
                query = "~"
                model.refreshWorktrees()
            },
            .init(title: "Next Workspace", icon: "chevron.right.square", shortcut: model.keys.symbols("go.nextWorkspace"),
                  isEnabled: model.workspaceState.workspaces.count > 1) { model.switchToAdjacentWorkspace(1) },
            .init(title: "Previous Workspace", icon: "chevron.left.square", shortcut: model.keys.symbols("go.previousWorkspace"),
                  isEnabled: model.workspaceState.workspaces.count > 1) { model.switchToAdjacentWorkspace(-1) },
            .init(title: "Close Workspace", icon: "xmark.rectangle", isEnabled: model.workspaceState.workspaces.count > 1) {
                model.closeWorkspace(model.activeWorkspaceID)
            },
            .init(title: "Terminals of All Workspaces", icon: "rectangle.stack") { model.toggleSidebar(.terminals) },
            .init(title: "New Worktree…", icon: "plus.square.on.square", shortcut: model.keys.symbols("go.newWorktree"),
                  isEnabled: !model.roots.isEmpty) { model.beginNewWorktree() },
            .init(title: "Remove Worktree…", icon: "minus.square", shortcut: model.keys.symbols("go.removeWorktree"),
                  isEnabled: model.activeWorkspaceEntry?.branch != nil) { model.removeShownWorktree() },
            .init(title: "New File…", icon: "square.and.pencil", shortcut: model.keys.symbols("file.newFile")) { model.beginNewFile() },
            .init(title: "New Slide Deck…", icon: "rectangle.on.rectangle") { model.beginNewSlideDeck() },
            .init(title: "New Snippet…", icon: "text.badge.plus") { model.beginNewSnippet() },
            .init(title: "Show Snippets", icon: "text.badge.plus") { model.sidebarMode = .snippets; model.showSidebar = true },
            .init(title: "New Folder…", icon: "folder.badge.plus", shortcut: model.keys.symbols("file.newFolder"), isEnabled: model.newItemFolder != nil) { model.beginNewFolder() },
            .init(title: "Open Templates Folder", icon: "doc.on.doc") { model.openTemplatesFolder() },
            .init(title: "Open Folder or File…", icon: "folder", shortcut: model.keys.symbols("file.open")) { model.openFolderPanel() },
            .init(title: "Save", icon: "square.and.arrow.down", shortcut: model.keys.symbols("file.save"), isEnabled: hasDocument) { model.saveActive() },
            .init(title: "Save As…", icon: "square.and.arrow.down.on.square", shortcut: model.keys.symbols("file.saveAs"), isEnabled: hasDocument) { model.saveActiveAs() },
            .init(title: "Save All", icon: "square.and.arrow.down.on.square", shortcut: model.keys.symbols("file.saveAll"),
                  isEnabled: model.allSessions.contains(where: \.isDirty)) { Task { _ = await model.saveAll() } },
            .init(title: "Close Tab", icon: "xmark", shortcut: model.keys.symbols("file.closeTab"),
                  isEnabled: model.activeTab != nil || model.editorSplit != nil) { model.closeActiveTab() },
            .init(title: "Close Other Tabs", icon: "xmark.square", isEnabled: model.sessions.count > 1 || model.activeSession != nil && !model.workspaceViewers.isEmpty) {
                if let session = model.activeSession { model.closeOthers(than: session) }
            },
            .init(title: "Close All Tabs", icon: "xmark.square.fill", shortcut: model.keys.symbols("file.closeAllTabs"), isEnabled: !model.sessions.isEmpty || !model.workspaceViewers.isEmpty) { model.closeAllTabs() },
            .init(title: "Next Tab", icon: "arrow.right.square", shortcut: model.keys.symbols("go.nextTab"), isEnabled: model.tabs.count > 1) { model.activateAdjacentTab(1) },
            .init(title: "Previous Tab", icon: "arrow.left.square", shortcut: model.keys.symbols("go.previousTab"), isEnabled: model.tabs.count > 1) { model.activateAdjacentTab(-1) },
            .init(title: "Export Slides as PDF…", icon: "rectangle.on.rectangle", shortcut: model.keys.symbols("file.exportSlides"),
                  isEnabled: model.activeIsMarp) { model.exportSlidesAsPDF() },
            .init(title: "Export Slides as HTML…", icon: "rectangle.on.rectangle.angled", shortcut: model.keys.symbols("file.exportSlidesHTML"),
                  isEnabled: model.activeIsMarp) { model.exportSlidesAsHTML() },
            .init(title: "Local History…", icon: "clock.arrow.circlepath", shortcut: model.keys.symbols("file.localHistory"), isEnabled: hasDocument) { model.showLocalHistory() },
            .init(title: "Compare with Saved", icon: "doc.badge.clock", isEnabled: hasDocument) { model.showLocalHistory() },
            .init(title: "Compare with File…", icon: "doc.on.doc", shortcut: model.keys.symbols("file.compareWithFile"), isEnabled: hasDocument) { model.showLocalHistory(choosingFile: true) },
            .init(title: "Export…", icon: "square.and.arrow.up", shortcut: model.keys.symbols("file.export"), isEnabled: hasDocument) { model.showExport() },
            .init(title: "Export Again", icon: "arrow.clockwise.square", shortcut: model.keys.symbols("file.exportAgain"), isEnabled: model.canExportAgain) { model.exportAgain() },
            .init(title: "Bold", icon: "bold", shortcut: model.keys.symbols("format.bold"), isEnabled: hasDocument) { model.toggle(.bold) },
            .init(title: "Italic", icon: "italic", shortcut: model.keys.symbols("format.italic"), isEnabled: hasDocument) { model.toggle(.italic) },
            .init(title: "Strikethrough", icon: "strikethrough", shortcut: model.keys.symbols("format.strikethrough"), isEnabled: hasDocument) { model.toggle(.strikethrough) },
            .init(title: "Inline Code", icon: "chevron.left.forwardslash.chevron.right", shortcut: model.keys.symbols("format.inlineCode"), isEnabled: hasDocument) { model.toggle(.code) },
            .init(title: "Insert Link", icon: "link", shortcut: model.keys.symbols("format.link"), isEnabled: hasDocument) { model.insertLink() },
            .init(title: "Insert Footnote", icon: "text.append", shortcut: model.keys.symbols("format.insertFootnote"), isEnabled: hasDocument) { model.insertFootnote() },
            .init(title: "Toggle Task", icon: "checkmark.square", shortcut: model.keys.symbols("format.toggleTask"), isEnabled: hasDocument) { model.toggleTask() },
            .init(title: "Toggle Comment", icon: "text.bubble", shortcut: model.keys.symbols("format.toggleComment"), isEnabled: hasDocument) { model.toggleComment() },
            .init(title: "Move Line Up", icon: "arrow.up", shortcut: model.keys.symbols(EditorAction.moveLinesUp.rawValue), isEnabled: hasDocument) { model.moveLines(down: false) },
            .init(title: "Move Line Down", icon: "arrow.down", shortcut: model.keys.symbols(EditorAction.moveLinesDown.rawValue), isEnabled: hasDocument) { model.moveLines(down: true) },
            .init(title: "Move Section Up", icon: "arrow.up.to.line", shortcut: model.keys.symbols("format.moveSectionUp"), isEnabled: hasDocument) { model.moveSection(down: false) },
            .init(title: "Move Section Down", icon: "arrow.down.to.line", shortcut: model.keys.symbols("format.moveSectionDown"), isEnabled: hasDocument) { model.moveSection(down: true) },
            .init(title: "Body Text", icon: "text.alignleft", shortcut: model.keys.symbols("format.bodyText"), isEnabled: hasDocument) { model.setHeading(0) },
            .init(title: "Heading 1", icon: "textformat.size.larger", shortcut: model.keys.symbols("format.heading1"), isEnabled: hasDocument) { model.setHeading(1) },
            .init(title: "Heading 2", icon: "textformat.size", shortcut: model.keys.symbols("format.heading2"), isEnabled: hasDocument) { model.setHeading(2) },
            .init(title: "Heading 3", icon: "textformat.size.smaller", shortcut: model.keys.symbols("format.heading3"), isEnabled: hasDocument) { model.setHeading(3) },
            .init(title: "Copy as Rich Text", icon: "doc.richtext", shortcut: model.keys.symbols("edit.copyAsRichText"), isEnabled: hasDocument) { model.copyAsRichText() },
            .init(title: "Paste as Markdown", icon: "doc.on.clipboard", shortcut: model.keys.symbols("edit.pasteAsMarkdown"), isEnabled: hasDocument) { model.pasteAsMarkdown() },
            .init(title: "Open Link at Caret", icon: "arrow.up.forward.square", shortcut: model.keys.symbols("go.openLink"), isEnabled: hasDocument) { model.openLinkAtCaret() },
            .init(title: "Insert Table", icon: "tablecells.badge.ellipsis", shortcut: model.keys.symbols("format.insertTable"), isEnabled: hasDocument) { model.insertTable() },
            .init(title: "Format Table", icon: "tablecells", shortcut: model.keys.symbols("format.formatTable"), isEnabled: hasDocument) { model.formatTables() },
            .init(title: model.showSidebar ? "Hide Sidebar" : "Show Sidebar", icon: "sidebar.left", shortcut: model.keys.symbols("view.sidebar")) { model.showSidebar.toggle() },
            .init(title: "Show Explorer", icon: "doc.on.doc", shortcut: model.keys.symbols("view.explorer")) { model.sidebarMode = .explorer; model.showSidebar = true },
            .init(title: "Show Outline", icon: "list.bullet.indent", shortcut: model.keys.symbols("view.outline")) { model.sidebarMode = .outline; model.showSidebar = true },
            .init(title: "Show Problems", icon: "exclamationmark.triangle") { model.showProblems() },
            .init(title: "Show Source Control", icon: "arrow.triangle.branch", shortcut: model.keys.symbols("view.sourceControl")) { model.sidebarMode = .sourceControl; model.showSidebar = true },
            .init(title: "Branches…", icon: "arrow.triangle.branch", shortcut: model.keys.symbols("git.branches"),
                  isEnabled: model.commandRepository != nil) { if let root = model.commandRepository?.root { model.showBranches(in: root) } },
            .init(title: "Repository History…", icon: "clock", shortcut: model.keys.symbols("git.history"),
                  isEnabled: model.commandRepository != nil) { if let root = model.commandRepository?.root { model.showHistory(in: root) } },
            .init(title: "Git History of This File", icon: "clock", shortcut: model.keys.symbols("git.fileHistory"),
                  isEnabled: model.activeSession.flatMap { model.git.repository(for: $0.url) } != nil) { model.showHistoryOfActiveDocument() },
            .init(title: "Fetch", icon: "arrow.triangle.2.circlepath", shortcut: model.keys.symbols("git.fetch"),
                  isEnabled: model.commandRepository != nil && !model.gitWriting) { if let root = model.commandRepository?.root { model.fetch(in: root) } },
            .init(title: "Pull", icon: "arrow.down", shortcut: model.keys.symbols("git.pull"),
                  isEnabled: model.commandRepository?.upstream != nil && !model.gitWriting) { if let root = model.commandRepository?.root { model.pull(in: root) } },
            .init(title: model.commandRepository.map { $0.upstream == nil ? "Publish Branch…" : "Push" } ?? "Push", icon: "arrow.up", shortcut: model.keys.symbols("git.push"),
                  isEnabled: model.commandRepository?.branch != nil && !model.gitWriting) { if let repository = model.commandRepository { model.pushOrPublish(in: repository) } },
            .init(title: "Stash Changes…", icon: "tray.and.arrow.down", shortcut: model.keys.symbols("git.stash"),
                  isEnabled: model.commandRepository?.entries.isEmpty == false && !model.gitWriting) { if let root = model.commandRepository?.root { model.stashChanges(in: root) } },
            .init(title: "Go to Next Problem", icon: "arrow.down.to.line", shortcut: model.keys.symbols("go.nextProblem")) { model.goToProblem(next: true) },
            .init(title: "Go to Previous Problem", icon: "arrow.up.to.line", shortcut: model.keys.symbols("go.previousProblem")) { model.goToProblem(next: false) },
            .init(title: "Search in Workspace", icon: "magnifyingglass", shortcut: model.keys.symbols("view.search")) { model.showSearch() },
            .init(title: "Replace in Workspace", icon: "arrow.left.arrow.right", shortcut: model.keys.symbols("view.replace")) { model.showReplace() },
            .init(title: "Undo \(model.search.lastReplace?.title ?? "Replace")", icon: "arrow.uturn.backward",
                  isEnabled: model.search.lastReplace != nil && !model.search.isReplacing) { model.undoLastReplace() },
            .init(title: model.showPreview ? "Hide Preview" : "Show Preview", icon: "doc.richtext", shortcut: model.keys.symbols("view.preview")) { model.showPreview.toggle() },
            .init(title: "Preview with Pandoc", icon: "doc.text.magnifyingglass", shortcut: model.keys.symbols("view.previewWithPandoc"), isEnabled: hasDocument) { model.previewWithPandoc() },
            .init(title: model.settings.lineNumbers ? "Hide Line Numbers" : "Show Line Numbers", icon: "list.number",
                  shortcut: model.keys.symbols("view.lineNumbers")) { model.toggleLineNumbers() },
            .init(title: model.settings.liveMode ? "Source Mode" : "Live Editing", icon: "text.viewfinder",
                  shortcut: model.keys.symbols("view.liveMode")) { model.toggleLiveMode() },
            .init(title: model.showBottomPanel ? "Hide Panel" : "Show Terminal", icon: "terminal", shortcut: model.keys.symbols("view.terminal")) { model.toggleTerminal() },
            .init(title: "New Terminal", icon: "plus.rectangle", shortcut: model.keys.symbols("view.newTerminal")) { model.openTerminal(at: nil) },
            .init(title: "New Terminal in Editor Area", icon: "plus.rectangle.on.rectangle") { model.newTerminalTab() },
            .init(title: model.terminalToMove?.inEditor == true ? "Move Terminal to Panel" : "Move Terminal to Editor Area",
                  icon: "arrow.up.and.down.square", shortcut: model.keys.symbols("view.moveTerminal"),
                  isEnabled: model.terminalToMove != nil) { model.moveTerminal() },
            .init(title: model.terminals.split == nil ? "Split Terminal" : "Unsplit Terminal", icon: "square.split.2x1",
                  shortcut: model.keys.symbols("view.splitTerminal")) { model.toggleTerminalSplit() },
            .init(title: model.editorSplit == nil ? "Split Editor Right" : "Unsplit Editor", icon: "rectangle.split.2x1",
                  shortcut: model.keys.symbols("view.splitEditor"), isEnabled: model.editorSplit != nil || !model.tabs.isEmpty) {
                model.toggleEditorSplit()
            },
            .init(title: "Focus Other Pane", icon: "arrow.left.arrow.right.square", shortcut: model.keys.symbols("view.focusOtherPane"),
                  isEnabled: model.editorSplit != nil || model.terminals.split != nil) { model.focusOtherPane() },
            .init(title: model.panelPosition == .right ? "Move Panel to the Bottom" : "Move Panel to the Right",
                  icon: model.panelPosition == .right ? "rectangle.bottomthird.inset.filled" : "rectangle.righthalf.inset.filled",
                  shortcut: model.keys.symbols("view.panelPosition")) { model.togglePanelPosition() },
            .init(title: "Show Output", icon: "text.alignleft") { model.bottomPanelTab = .output; model.showBottomPanel = true },
            .init(title: model.autosave ? "Turn Autosave Off" : "Turn Autosave On", icon: "clock.arrow.circlepath") { model.toggleAutosave() },
            .init(title: "Zoom In", icon: "plus.magnifyingglass", shortcut: model.keys.symbols("view.zoomIn")) { model.settings.zoomIn() },
            .init(title: "Zoom Out", icon: "minus.magnifyingglass", shortcut: model.keys.symbols("view.zoomOut")) { model.settings.zoomOut() },
            .init(title: "Actual Size", icon: "1.magnifyingglass", shortcut: model.keys.symbols("view.actualSize")) { model.settings.resetZoom() },
            .init(title: "Collapse All Folders", icon: "chevron.up.chevron.down") { model.directoryCache.collapseAll() },
            .init(title: "Settings", icon: "gearshape", shortcut: "⌘,") { model.showSettings() },
            .init(title: "Keyboard Shortcuts", icon: "keyboard") { model.showSettings(at: .keyboard) },
            .init(title: "Open Settings File (settings.json)", icon: "curlybraces") { model.openSettingsFile() },
            .init(title: model.agentChanges.last.map { "Undo Change by \($0.who): \($0.summary)" } ?? "Undo Change by an Agent",
                  icon: "arrow.uturn.backward", isEnabled: !model.agentChanges.isEmpty) { model.undoAgentChange() },
            .init(title: "About \(Branding.productName)", icon: "info.circle") { openWindow(id: "about") },
        ]
        if let url = session?.url {
            list += [
                .init(title: model.isFavorite(url) ? "Remove Active File from Favorites" : "Add Active File to Favorites", icon: "star") { model.toggleFavorite(url) },
                .init(title: "Reveal Active File in Finder", icon: "finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) },
                .init(title: "Reveal Active File in Explorer", icon: "sidebar.left") {
                    model.showInExplorer(url)
                    model.sidebarMode = .explorer
                    model.showSidebar = true
                },
                .init(title: "Copy Path of Active File", icon: "doc.on.clipboard") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(url.path, forType: .string)
                },
                .init(title: "Open Terminal in Active File’s Folder", icon: "terminal") { model.openTerminal(at: url.deletingLastPathComponent()) },
            ]
        }
        list.append(.init(title: model.isArranging ? "Done Arranging" : "Arrange Workspace", icon: "rectangle.3.group",
                          shortcut: model.keys.symbols("view.arrange")) { model.toggleArranging() })
        for (index, saved) in model.arrangements.enumerated() {
            list.append(.init(title: "Arrangement: \(saved.name)", icon: "rectangle.3.group",
                              shortcut: index < 4 ? model.keys.symbols("view.layout\(index + 1)") : nil) { model.apply(saved) })
        }
        list.append(.init(title: "Save Arrangement…", icon: "rectangle.3.group") {
            model.arrangementNameRequest = .init(arrangement: nil, name: "")
        })
        for snippet in model.snippets.list {
            list.append(.init(title: "Insert Snippet: \(snippet.name)", icon: "text.badge.plus",
                              isEnabled: model.activeSession != nil) { model.insertSnippet(snippet) })
        }
        for template in model.templates {
            list.append(.init(title: "New from Template: \(template.name)", icon: "doc.badge.plus") { model.beginNewFile(from: template) })
        }
        if model.activeSession != nil {
            list.append(.init(title: "Citation Style: Default (Chicago Author-Date)", icon: "quote.opening") { model.useCitationStyle(nil) })
            for style in model.citationStyles {
                list.append(.init(title: "Citation Style: \(style.title)", icon: "quote.opening") { model.useCitationStyle(style.url) })
            }
            list.append(.init(title: "Citation Style: Other…", icon: "quote.opening") { model.chooseCitationStyle() })
            list.append(.init(title: "Set Bibliography File…", icon: "books.vertical") { model.chooseBibliography() })
        }
        list.append(.init(title: "Preview Style: Default", icon: "paintpalette") { model.setPreviewStyle(nil) })
        for style in model.styleLibrary?.styles().filter({ $0.css != nil }) ?? [] {
            list.append(.init(title: "Preview Style: \(style.name)", icon: "paintpalette") { model.setPreviewStyle(style.name) })
        }
        for profile in model.terminalProfiles where profile.kind != .shell {
            list.append(.init(title: "New Terminal: \(profile.name)", icon: profile.isAgent ? "sparkles" : "terminal") {
                model.openTerminal(profile)
            })
        }
        return list
    }

    // MARK: Helpers

    private func icon(for mode: PaletteMode) -> String {
        switch mode {
        case .files: "magnifyingglass"
        case .commands: "chevron.right"
        case .line: "arrow.right.to.line"
        case .heading, .workspaceHeading: "number"
        case .workspaces: "square.stack"
        }
    }

    private func placeholder(for mode: PaletteMode) -> String {
        switch mode {
        case .files: "Search files by name  ( > commands   : line   @ heading   # heading in workspace   ~ workspace )"
        case .commands: "Type a command"
        case .line: "Line number"
        case .heading: "Heading"
        case .workspaceHeading: "Heading in any document"
        case .workspaces: "Workspace or worktree"
        }
    }

    /// Matched characters in the accent colour and semibold.
    private func highlighted(_ text: String, _ positions: [Int]) -> AttributedString {
        guard !positions.isEmpty else { return AttributedString(text) }
        let marks = Set(positions)
        var result = AttributedString()
        for (index, character) in text.enumerated() {
            var piece = AttributedString(String(character))
            if marks.contains(index) {
                piece.foregroundColor = Color.themeAccent
                piece.font = model.settings.font(13, weight: .semibold)
            }
            result.append(piece)
        }
        return result
    }

    private func dimmed(_ text: String) -> AttributedString {
        var result = AttributedString(text)
        result.foregroundColor = Color.themeSidebarText.opacity(0.55)
        return result
    }

    private func abbreviated(_ url: URL) -> String {
        (url.path as NSString).abbreviatingWithTildeInPath
    }

    /// Non-Markdown files the editor opens as text rather than handing them to another app.
    static func isText(_ url: URL) -> Bool {
        ["txt", "css", "json", "yaml", "yml", "toml", "bib", "tex", "lua", "csv", "html", "xml", "sh"]
            .contains(url.pathExtension.lowercased())
    }
}

/// The palette's panel: Obsidianite's dark card, or Liquid Glass in the macOS skin (as Spotlight).
private struct PalettePanel: ViewModifier {
    func body(content: Content) -> some View {
        if AppTheme.skin == .native {
            content
                .glassPanel(cornerRadius: 18)
                .shadow(color: .black.opacity(0.18), radius: 20, y: 8)
        } else {
            content
                .background(Color.themeDeep, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.themePaneBorder, lineWidth: 1))
                .shadow(color: .black.opacity(0.5), radius: 24, y: 10)
        }
    }
}
