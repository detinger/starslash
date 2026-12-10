import AppKit
import StarSlashCore

/// Commands `starslash` sends from the app's own terminals (`AppSocketServer`): open, reveal,
/// preview, diff, export, status, and (for `starslash mcp`) read, selection and edit, each for the
/// calling terminal's workspace, and the app's settings and window arrangement (AgentChanges.swift:
/// each change listed and undoable; the window only while the terminal's workspace is on screen).
/// They are untrusted
/// input: paths are checked again here, nothing runs but what the same menu command would run,
/// and a workspace that is not on screen is never switched to for a terminal: what it asked to
/// show waits until the user goes there.
extension WorkspaceModel {
    func perform(_ command: AppCommand, from terminal: TerminalSession, reply: @escaping @Sendable (AppReply) -> Void) {
        let command = command.clamped
        // Reading and editing documents only for a terminal that belongs to a workspace: one
        // opened with none would otherwise reach whichever workspace is on screen.
        if [.read, .selection, .edit].contains(command.action), terminal.workspaceID == nil {
            return reply(AppReply(failure: .refused, "this terminal belongs to no workspace"))
        }
        let workspaceID = terminal.workspaceID ?? activeWorkspaceID
        guard let workspace = workspaceState[workspaceID] else {
            return reply(AppReply(failure: .refused, "the terminal’s workspace was closed"))
        }
        var urls: [URL] = []
        for path in command.paths + [command.against].compactMap({ $0 }) {
            guard path.hasPrefix("/") else { return reply(AppReply(failure: .malformed, "not an absolute path: \(path)")) }
            let url = URL(fileURLWithPath: path).standardizedFileURL
            guard FileManager.default.fileExists(atPath: url.path) else {
                return reply(AppReply(failure: .notFound, "no such file or folder: \(path)"))
            }
            if path != command.against { urls.append(url) }
        }
        switch command.action {
        case .status:
            let status = status(of: workspaceID)
            let repositories = workspaceID == activeWorkspaceID ? git.repositories : []
            guard !repositories.isEmpty else {
                var answer = AppReply()
                answer.status = status
                return reply(answer)
            }
            let git = git
            Task {
                var answer = AppReply()
                answer.status = status
                answer.status?.repositories = await Self.describe(repositories, git: await git.executable())
                reply(answer)
            }
            return
        case .export:
            return exportForTerminal(command, urls: urls, reply: reply)
        case .read:
            guard urls.count == 1 else { return reply(AppReply(failure: .malformed, "one document expected")) }
            guard let session = allSessions.first(where: { $0.url.standardizedFileURL == urls[0] && self.workspace(of: $0) == workspaceID }) else {
                return reply(AppReply(failure: .notFound, "“\(urls[0].lastPathComponent)” is not open in “\(workspace.title)”; read the file itself"))
            }
            var answer = AppReply()
            answer.document = AppDocument(path: session.url.path, text: session.text, unsaved: session.isDirty)
            return reply(answer)
        case .selection:
            guard workspaceID == activeWorkspaceID, let session = contextDocument else {
                return reply(AppReply(failure: .notFound, workspaceID == activeWorkspaceID
                    ? "no document is open in “\(workspace.title)”"
                    : "“\(workspace.title)” is not on screen, so it has no selection"))
            }
            let text = session.text
            var answer = AppReply()
            answer.document = AppDocument(path: session.url.path, text: text, unsaved: session.isDirty,
                                          selection: editors.selectedRange(in: session).flatMap { AppDocument.Selection.of($0, in: text) })
            return reply(answer)
        case .edit:
            return editForTerminal(command, urls: urls, workspaceID: workspaceID, terminal: terminal, reply: reply)
        case .settings:
            return reply(settingsForAgent())
        case .changeSettings:
            return reply(changeSettingsForAgent(command.settings ?? [:], who: who(terminal)))
        case .arrangements:
            return reply(arrangementsForAgent())
        case .applyArrangement, .saveArrangement:
            guard let name = command.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty,
                  name.count <= MCPServer.maximumName else {
                return reply(AppReply(failure: .malformed, "an arrangement name expected"))
            }
            return reply(command.action == .applyArrangement
                ? applyArrangementForAgent(named: name, who: who(terminal), workspaceID: workspaceID)
                : saveArrangementForAgent(named: name, who: who(terminal), workspaceID: workspaceID))
        case .showPanes:
            guard let panes = command.panes, !panes.isEmpty else { return reply(AppReply(failure: .malformed, "nothing to show or hide")) }
            return reply(showPanesForAgent(panes, who: who(terminal), workspaceID: workspaceID))
        case .open, .reveal, .preview, .diff:
            break
        }
        if command.action != .open, urls.count != 1 {
            return reply(AppReply(failure: .malformed, "one path expected"))
        }
        if command.action == .preview || command.action == .diff, urls.contains(where: isFolder) {
            return reply(AppReply(failure: .refused, "\(urls[0].lastPathComponent) is a folder, not a document"))
        }
        let names = urls.map { "“\($0.lastPathComponent)”" }.joined(separator: ", ")
        guard workspaceID == activeWorkspaceID else {
            pendingTerminalCommands[workspaceID, default: []].append(command)
            let who = terminal.profile.isAgent ? terminal.profile.name : "A terminal"
            showStatusNote("\(who) in “\(workspace.title)” asked to show \(names); switch there to see it.")
            return reply(AppReply(message: "“\(workspace.title)” is not on screen; \(names) will be shown when the user switches to it."))
        }
        carryOut(command, in: workspaceID)
        let verb = switch command.action {
        case .open: "Opened"
        case .reveal: "Revealed"
        case .preview: "Previewing"
        case .diff: "Showing the changes of"
        case .export, .status, .read, .selection, .edit, .settings, .changeSettings, .arrangements, .applyArrangement,
             .saveArrangement, .showPanes: ""
        }
        reply(AppReply(message: urls.isEmpty ? "Nothing to open." : "\(verb) \(names)."))
    }

    /// Shows what a terminal asked for, in its workspace (which is the shown one).
    func carryOut(_ command: AppCommand, in workspace: UUID) {
        let urls = command.paths.map { URL(fileURLWithPath: $0).standardizedFileURL }
        switch command.action {
        case .open:
            for url in urls {
                if isFolder(url) {
                    if roots.contains(where: { $0 == url || Self.isInside(url, $0) }) { reveal(url) } else { addRoot(url) }
                } else {
                    openDocument(url, line: command.line, column: command.column ?? 1, in: workspace)
                }
            }
        case .reveal:
            guard let url = urls.first else { return }
            reveal(url)
        case .preview:
            guard let url = urls.first else { return }
            showPreview = true
            openDocument(url, line: command.line, column: command.column ?? 1, in: workspace) { [weak self] _ in
                if command.pandoc == true { self?.previewWithPandoc() }
            }
        case .diff:
            guard let url = urls.first else { return }
            let other = command.against.map { URL(fileURLWithPath: $0).standardizedFileURL }
            openDocument(url, line: command.line, column: command.column ?? 1, in: workspace) { [weak self] session in
                guard let self else { return }
                localHistoryCompareURL = other
                localHistoryChoosesFile = false
                localHistorySession = session
            }
        case .export, .status, .read, .selection, .edit, .settings, .changeSettings, .arrangements, .applyArrangement,
             .saveArrangement, .showPanes:
            break
        }
    }

    /// How a change is credited: the agent's name, or "A terminal".
    private func who(_ terminal: TerminalSession) -> String {
        terminal.profile.isAgent ? terminal.profile.name : "A terminal"
    }

    /// Selects a file or folder in the explorer, expanding the folders above it.
    func reveal(_ url: URL) {
        showInExplorer(url)
        if isFolder(url) { directoryCache.expand(url) }
        sidebarMode = .explorer
        showSidebar = true
        explorerReveal = ExplorerReveal(url: url)
    }

    private func isFolder(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    private func status(of workspaceID: UUID) -> AppStatus {
        let workspace = workspaceState[workspaceID]
        let shown = workspaceID == activeWorkspaceID
        let open = allSessions.filter { self.workspace(of: $0) == workspaceID }
        let active = shown ? contextDocument?.url.path : workspace?.activeDocument
        var documents = open.map { AppStatus.Document(path: $0.url.path, unsaved: $0.isDirty, active: $0.url.path == active) }
        // Tabs of a workspace not shown since launch are not open yet; they hold no unsaved text.
        for path in workspace?.openDocuments ?? [] where !documents.contains(where: { $0.path == path }) {
            documents.append(.init(path: path, unsaved: false, active: path == active))
        }
        return AppStatus(workspace: workspace?.title ?? "", workspaceID: workspaceID.uuidString, shown: shown,
                         folders: workspace?.roots ?? [], documents: documents)
    }

    /// `edit` (`starslash mcp`'s `edit_document`): one replacement in a document open in the
    /// terminal's workspace, made in its editor as one undoable edit; the document is then unsaved
    /// and nothing is written (Autosave too waits for the user's next edit or save). A document that is not open is refused (the agent edits the file
    /// itself, and the editor notices).
    private func editForTerminal(_ command: AppCommand, urls: [URL], workspaceID: UUID, terminal: TerminalSession,
                                 reply: @escaping @Sendable (AppReply) -> Void) {
        guard urls.count == 1, let edit = command.edit, !edit.oldText.isEmpty else {
            return reply(AppReply(failure: .malformed, "one document and the text to replace expected"))
        }
        let title = workspaceState[workspaceID]?.title ?? ""
        guard let session = allSessions.first(where: { $0.url.standardizedFileURL == urls[0] && self.workspace(of: $0) == workspaceID }) else {
            return reply(AppReply(failure: .notFound, "“\(urls[0].lastPathComponent)” is not open in “\(title)”; edit the file itself"))
        }
        let who = terminal.profile.isAgent ? terminal.profile.name : "Terminal"
        let name = session.displayName
        let editor = editors.editor(for: session)
        let outcome = withoutAutosave(session) { editor.replaceOnce(edit.oldText, with: edit.newText, actionName: "Edit by \(who)") }
        switch outcome {
        case .replaced(let line):
            if workspaceID == activeWorkspaceID {
                showStatusNote("\(who) edited “\(name)” at line \(line); Edit ▸ Undo takes it back.")
            }
            reply(AppReply(message: "Replaced in “\(name)” at line \(line), in the editor: not saved; the user can undo it."))
        case .notFound:
            reply(AppReply(failure: .notFound, "the text to replace is not in “\(name)” as the editor has it (read_document shows it)"))
        case .ambiguous:
            reply(AppReply(failure: .refused, "the text to replace occurs more than once in “\(name)”; include more of the text around it"))
        case .refused:
            reply(AppReply(failure: .refused, "the editor did not accept the change to “\(name)”"))
        }
    }

    /// The repositories as the app has their status, with their worktrees (`git worktree list`,
    /// read-only).
    nonisolated private static func describe(_ repositories: [GitStatus.Repository], git: URL?) async -> [AppStatus.Repository] {
        var result: [AppStatus.Repository] = []
        for repository in repositories {
            var worktrees: [AppStatus.Worktree] = []
            if let git, let list = try? await GitWorktrees.list(in: repository.root, git: git) {
                let root = GitWorktrees.canonicalPath(repository.root.path) ?? repository.root.path
                worktrees = list.filter { !$0.isBare }.map { worktree in
                    // The current one as the workspace names it (Git's path has links resolved).
                    let current = (GitWorktrees.canonicalPath(worktree.url.path) ?? worktree.url.path) == root
                    return AppStatus.Worktree(path: current ? repository.root.path : worktree.url.path, branch: worktree.branch, current: current)
                }
            }
            result.append(AppStatus.Repository(
                root: repository.root.path, branch: repository.branch, upstream: repository.upstream,
                ahead: repository.ahead, behind: repository.behind, changedFiles: repository.entries.count,
                operation: repository.operation?.name, worktrees: worktrees))
        }
        return result
    }

    /// `starslash export --app`: the document as the app has it (unsaved text included), with its
    /// last export from the app filling in what the command leaves out. An existing destination is
    /// replaced only with --force. The export shows in the Output panel like any other.
    private func exportForTerminal(_ command: AppCommand, urls: [URL], reply: @escaping @Sendable (AppReply) -> Void) {
        guard urls.count == 1, let source = urls.first, !isFolder(source) else {
            return reply(AppReply(failure: .malformed, "one document expected"))
        }
        let options = command.export ?? .init()
        // The app's last export of it: the entry of the format asked for, else its first.
        let lastSet = lastExports[source.path] ?? []
        let format = options.format ?? lastSet.first?.format ?? .pdf
        let last = lastSet.first { $0.format == format }
        let sameFormat = last != nil
        let output: URL = if let path = options.output {
            URL(fileURLWithPath: path).standardizedFileURL
        } else if let folder = options.outDirectory {
            URL(fileURLWithPath: folder).appendingPathComponent(source.deletingPathExtension().lastPathComponent)
                .appendingPathExtension(format.fileExtension)
        } else if let last, sameFormat {
            URL(fileURLWithPath: last.outputPath)
        } else {
            ExportRequest.defaultOutputURL(for: source, format: format)
        }
        let session = allSessions.first { $0.url == source }
        let request = ExportRequest(
            sourceURL: source,
            sourceText: session?.text,
            format: format,
            styleName: options.style ?? (sameFormat ? last?.styleName : nil),
            pdfEngine: options.engine ?? (sameFormat ? last?.engine : nil) ?? .environmentDefault,
            outputURL: output,
            overwrite: options.force,
            timeout: .seconds(options.timeoutSeconds)
        )
        let library = styleLibrary
        let name = session?.displayName ?? source.lastPathComponent
        log("Exporting “\(name)” for a terminal (\(format.rawValue)) to \(output.path)…")
        Task {
            do {
                let prepared = try await Task.detached { try PandocExporter.prepare(request, library: library) }.value
                log("$ \(prepared.displayCommand)")
                let outcome = try await PandocExporter.run(prepared)
                if !outcome.log.isEmpty { log(outcome.log) }
                rememberExport(request)
                log("Exported \(outcome.outputURL.path)")
                var answer = AppReply(message: session?.isDirty == true ? "Exported with the unsaved changes in the editor." : nil)
                answer.output = PandocExporter.filesystemPath(outcome.outputURL)
                answer.warnings = outcome.warnings.isEmpty ? nil : outcome.warnings
                reply(answer)
            } catch let error as ExportError {
                log(error.localizedDescription, error: true, show: false)
                let failure: AppReply.Failure = switch error {
                case .destinationExists: .destinationExists
                case .missingTool, .noStyleLibrary: .missingDependency
                case .invalidInput: .notFound
                default: .exportFailed
                }
                reply(AppReply(failure: failure, error.localizedDescription))
            } catch {
                log(error.localizedDescription, error: true, show: false)
                reply(AppReply(failure: .exportFailed, error.localizedDescription))
            }
        }
    }
}
