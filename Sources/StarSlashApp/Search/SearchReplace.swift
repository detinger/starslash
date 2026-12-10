import AppKit
import StarSlashCore

/// Replace in the workspace search (⇧⌘H), and link updates after explorer moves. Open documents
/// are changed in their buffers (one undo step each, left unsaved); other files are rewritten on
/// disk with compare-and-write after a recovery copy. Undo puts back whatever has not changed since.
extension WorkspaceModel {
    func showReplace() {
        search.showsReplace = true
        showSearch()
        if !search.query.isEmpty { search.requestReplaceFocus() }
    }

    /// Replaces every match in the search results, or only in `file`, after a confirmation.
    func replaceInSearchResults(only file: URL? = nil) {
        let search = self.search
        guard !search.query.isEmpty, !search.isSearching, !search.isReplacing else { NSSound.beep(); return }
        let targets = search.results.filter { file == nil || $0.file.url == file }
        guard !targets.isEmpty else { NSSound.beep(); return }
        let query = search.query, options = search.options, replacement = search.replacement
        do {
            _ = try WorkspaceSearch.compile(query, options: options)
        } catch {
            showError("Couldn’t replace", error)
            return
        }
        let template = WorkspaceReplace.template(replacement, options: options)

        let shown = targets.reduce(0) { $0 + $1.matches.count }
        let more = targets.contains(where: \.truncated)
        let occurrences = "\(shown.formatted())\(more ? "+" : "") \(shown == 1 && !more ? "match" : "matches")"
        let place = targets.count == 1 ? "“\(targets[0].file.name)”" : "\(targets.count.formatted()) files"
        let alert = NSAlert()
        alert.messageText = replacement.isEmpty
            ? "Delete \(occurrences) in \(place)?"
            : "Replace \(occurrences) in \(place) with “\(replacement)”?"
        var info = "Open documents change in the editor and stay unsaved. Other files are saved now; "
            + "Edit ▸ Undo Replace puts them back as long as they have not changed since."
        if file == nil, search.summary?.truncated == true {
            info += " The search stopped at a limit, so only the files listed are changed."
        }
        alert.informativeText = info
        alert.addButton(withTitle: replacement.isEmpty ? "Delete" : "Replace")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        rewrite(targets.map(\.file.url), kind: .replace, session: { url in self.allSessions.first { $0.url == url } }) { text, _ in
            guard let regex = try? WorkspaceSearch.compile(query, options: options) else { return (text, 0) }
            return WorkspaceReplace.replacing(in: text, regex: regex, template: template)
        } done: { record in
            self.log("Replaced \(record.count) \(record.count == 1 ? "match" : "matches") of “\(query)” in \(record.fileCount) \(record.fileCount == 1 ? "file" : "files").")
        }
    }

    /// Searches the workspace for `@key` (and not longer keys that start with it).
    func findInWorkspace(citation key: String) {
        search.options.regularExpression = true
        search.options.caseSensitive = true
        search.options.wholeWord = false
        search.query = Citations.searchPattern(for: key)
        // Not showSearch(): that would put the editor's selection in the query.
        sidebarMode = .search
        showSidebar = true
        search.refresh()
    }

    // MARK: Link updates

    /// After files or folders moved in the explorer: offers to update the links that the moves
    /// broke (links into the moved items, and relative links in moved documents).
    func offerLinkUpdates(for moves: [LinkUpdates.Move]) {
        guard !moves.isEmpty, !roots.isEmpty, !search.isReplacing else { return }
        let roots = self.roots
        let open = Dictionary(allSessions.map { ($0.url, $0.text) }, uniquingKeysWith: { a, _ in a })
        Task {
            let affected: [LinkUpdates.Affected]
            do {
                affected = try await Task.detached(priority: .userInitiated) {
                    try LinkUpdates.affected(roots: roots, moves: moves, openDocuments: open)
                }.value
            } catch {
                log("Couldn’t check links after the move: \(error.localizedDescription)", error: true)
                return
            }
            guard !affected.isEmpty else { return }
            let count = affected.reduce(0) { $0 + $1.count }
            let alert = NSAlert()
            let what = moves.count == 1 ? "“\(moves[0].to.lastPathComponent)”" : "the moved items"
            alert.messageText = "Update \(count) \(count == 1 ? "link" : "links") in \(affected.count) \(affected.count == 1 ? "file" : "files")?"
            let names = affected.prefix(6).map(\.url.lastPathComponent).joined(separator: ", ") + (affected.count > 6 ? " …" : "")
            alert.informativeText = "Links to \(what) in \(names) point to the old location. Open documents change in the editor "
                + "and stay unsaved; other files are saved now. Edit ▸ Undo Link Updates puts them back."
            alert.addButton(withTitle: "Update Links")
            alert.addButton(withTitle: "Don’t Update")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            rewrite(affected.map(\.url), kind: .linkUpdate, session: { url in
                let before = LinkUpdates.location(of: url, before: moves)
                return self.allSessions.first { $0.url == url || $0.url == before }
            }) { text, url in
                LinkUpdates.rewrite(text, document: url, moves: moves)
            } done: { record in
                self.log("Updated \(record.count) \(record.count == 1 ? "link" : "links") in \(record.fileCount) \(record.fileCount == 1 ? "file" : "files").")
            }
        }
    }

    // MARK: Rewriting files

    /// Applies `transform` (text and the file's current URL → new text and number of changes) to
    /// each file: in the buffer when `session` finds it open (one undo step, left unsaved),
    /// otherwise on disk with `WorkspaceReplace.rewriteFile`. Recorded for Undo.
    private func rewrite(_ urls: [URL], kind: SearchModel.ReplaceRecord.Kind,
                         session: (URL) -> DocumentSession?,
                         transform: @escaping @Sendable (String, URL) -> (text: String, count: Int),
                         done: @escaping (SearchModel.ReplaceRecord) -> Void) {
        var record = SearchModel.ReplaceRecord(kind: kind)
        var onDisk: [URL] = []
        for url in urls.map(\.standardizedFileURL) {
            if let open = session(url) {
                let before = open.text
                let (after, count) = transform(before, url)
                guard count > 0 else { continue }
                open.replaceText(after)
                record.buffers.append(.init(session: open, before: before, after: after, count: count))
            } else {
                onDisk.append(url)
            }
        }
        search.isReplacing = true
        let files = onDisk
        Task {
            let (changes, problems) = await Task.detached(priority: .userInitiated) {
                var changes: [WorkspaceReplace.Change] = [], problems: [String] = []
                for url in files {
                    do {
                        if let change = try WorkspaceReplace.rewriteFile(url, { transform($0, url) }) { changes.append(change) }
                    } catch {
                        problems.append(Self.describe(error, for: url))
                    }
                }
                return (changes, problems)
            }.value
            record.files = changes
            record.problems = problems
            search.isReplacing = false
            // A rewrite that changed nothing keeps the previous one undoable.
            if record.fileCount > 0 { search.lastReplace = record }
            done(record)
            report(problems, title: "Some files were not changed")
            search.refresh()
        }
    }

    /// Edit ▸ Undo Replace (or Undo Link Updates): open documents and files go back to their
    /// text before the last rewrite, unless edited since (those are listed and left alone).
    func undoLastReplace() {
        guard let record = search.lastReplace, !search.isReplacing else { NSSound.beep(); return }
        search.lastReplace = nil
        var problems: [String] = []
        for change in record.buffers {
            guard let session = change.session, allSessions.contains(where: { $0 === session }) else {
                problems.append("A document changed by the replace has been closed since.")
                continue
            }
            if session.text == change.after {
                session.replaceText(change.before)
            } else {
                problems.append("“\(session.displayName)” was edited after the replace.")
            }
        }
        search.isReplacing = true
        Task {
            let fileProblems = await Task.detached(priority: .userInitiated) {
                var problems: [String] = []
                for change in record.files {
                    do {
                        try WorkspaceReplace.revert(change)
                    } catch FileIOError.conflict {
                        problems.append("“\(change.url.lastPathComponent)” changed after the replace.")
                    } catch {
                        problems.append(Self.describe(error, for: change.url))
                    }
                }
                return problems
            }.value
            search.isReplacing = false
            log("Undid the \(record.kind == .replace ? "replace" : "link updates") in \(record.fileCount - problems.count - fileProblems.count) of \(record.fileCount) files.")
            report(problems + fileProblems, title: "Some files were not put back")
            search.refresh()
        }
    }

    private func report(_ problems: [String], title: String) {
        guard !problems.isEmpty else { return }
        for problem in problems { log(problem, error: true) }
        let shown = problems.prefix(8).joined(separator: "\n")
        let more = problems.count > 8 ? "\n… and \(problems.count - 8) more (see Output)." : ""
        alert = .init(title: title, message: shown + more)
    }

    nonisolated private static func describe(_ error: any Error, for url: URL) -> String {
        if let replaceError = error as? WorkspaceReplace.ReplaceError { return replaceError.localizedDescription }
        if case FileIOError.conflict = error { return "“\(url.lastPathComponent)” changed while it was being replaced; it was left as it is." }
        return "“\(url.lastPathComponent)”: \(error.localizedDescription)"
    }
}
