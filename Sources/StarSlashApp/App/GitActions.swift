import AppKit
import StarSlashCore

/// Branches, fetch/pull/push, stashes, cherry-pick, rebase and operations in progress from the
/// Source Control view, the Branches and History sheets (PLAN P4 Git UI, WORKTREE-SPEC stage 6),
/// on top of `GitBranches`, `GitRemote`, `GitStash`, `GitIntegration` and ADR 0008: only on these
/// explicit actions, one Git write at a time (`gitWrite`), the repository's hooks and programs
/// only once it is trusted (asked for when needed). Commands that rewrite files in a worktree
/// first make sure no open document there has unsaved changes, so nothing the user typed is
/// caught between the editor and Git. Destructive steps (delete a branch, drop a stash, abort)
/// are confirmed one by one.
struct BranchRequest: Identifiable {
    let id = UUID()
    let root: URL
    let git: URL
}

struct HistoryRequest: Identifiable {
    let id = UUID()
    let root: URL
    /// A file's history instead of the repository's.
    var file: URL?
    let git: URL
}

extension WorkspaceModel {
    // MARK: Sheets

    func showBranches(in root: URL) {
        Task {
            guard let git = await git.executable() else { return }
            branchRequest = BranchRequest(root: root, git: git)
        }
    }

    func showHistory(in root: URL, file: URL? = nil) {
        Task {
            guard let git = await git.executable() else { return }
            historyRequest = HistoryRequest(root: root, file: file, git: git)
        }
    }

    /// File ▸ Git History of This File: the active document's commits.
    func showHistoryOfActiveDocument() {
        guard let session = activeSession, let repository = git.repository(for: session.url) else { NSSound.beep(); return }
        showHistory(in: repository.root, file: session.url)
    }

    /// The repository the Source Control menu acts on: the active document's, else the shown
    /// workspace's first.
    var commandRepository: GitStatus.Repository? {
        if let url = activeSession?.url, let repository = git.repository(for: url) { return repository }
        return git.repositories.first
    }

    /// Source Control ▸ Push: publishes a branch that has no upstream yet.
    func pushOrPublish(in repository: GitStatus.Repository) {
        if repository.upstream == nil { publish(in: repository.root) } else { push(in: repository.root) }
    }

    // MARK: Unsaved text

    /// True when no open document under `root` has unsaved changes; otherwise says so and
    /// returns false (the action would change files on disk under the editor's feet).
    func checkSaved(in root: URL, for action: String) -> Bool {
        let path = root.standardizedFileURL.path
        let unsaved = unsavedSessions(at: [path.hasSuffix("/") ? path : path + "/"])
        guard !unsaved.isEmpty else { return true }
        alert = AlertItem(title: "Save first",
                          message: "\(unsaved.map { "“\($0.displayName)”" }.joined(separator: ", ")) \(unsaved.count == 1 ? "has" : "have") unsaved changes. \(action) changes files in “\(root.lastPathComponent)”; save or close \(unsaved.count == 1 ? "it" : "them") first.")
        return false
    }

    // MARK: Remotes

    func fetch(in root: URL) {
        gitWrite(in: root, title: "Couldn’t fetch") { [weak self] git, trusted in
            try await GitRemote.fetch(in: root, git: git, trusted: trusted)
            await self?.note("Fetched “\(root.lastPathComponent)”.")
        }
    }

    func pull(in root: URL, mode: GitRemote.PullMode = .fastForwardOnly) {
        guard checkSaved(in: root, for: "Pulling") else { return }
        gitWrite(in: root, title: "Couldn’t pull") { [weak self] git, trusted in
            let outcome = try await GitRemote.pull(mode, in: root, git: git, trusted: trusted)
            await self?.report(outcome, of: "Pull", in: root)
        }
    }

    /// Push, or publish a branch that has no upstream yet (to its only remote, or one the user picks).
    func push(in root: URL) {
        let repository = git.repositories.first { $0.root == root }
        if repository?.upstream == nil || repository?.upstreamGone == true {
            return publish(in: root)
        }
        gitWrite(in: root, title: "Couldn’t push") { [weak self] git, trusted in
            try await GitRemote.push(in: root, git: git, trusted: trusted)
            await self?.note("Pushed “\(repository?.branch ?? root.lastPathComponent)”.")
        }
    }

    func publish(in root: URL) {
        Task {
            guard let git = await git.executable() else { return }
            let remotes = (try? await GitRemote.remotes(in: root, git: git)) ?? []
            guard !remotes.isEmpty else { return showError("Couldn’t publish", GitOperationFailure.noRemote) }
            let branch = self.git.repositories.first { $0.root == root }?.branch ?? "the branch"
            let alert = NSAlert()
            alert.messageText = "Publish “\(branch)”?"
            alert.informativeText = "Pushes the branch to the remote and makes it its upstream, so Pull and Push work with it from now on."
            let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 220, height: 26))
            picker.addItems(withTitles: remotes)
            if let origin = remotes.firstIndex(of: "origin") { picker.selectItem(at: origin) }
            if remotes.count > 1 { alert.accessoryView = picker }
            alert.addButton(withTitle: "Publish")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            let remote = remotes.count > 1 ? picker.titleOfSelectedItem ?? remotes[0] : remotes[0]
            gitWrite(in: root, title: "Couldn’t publish") { [self] git, trusted in
                try await GitRemote.push(in: root, publishingTo: remote, git: git, trusted: trusted)
                await note("Published “\(branch)” to \(remote).")
            }
        }
    }

    // MARK: Branches

    func switchBranch(_ branch: GitBranches.Branch, in root: URL) {
        guard checkSaved(in: root, for: "Switching branches") else { return }
        gitWrite(in: root, title: "Couldn’t switch to “\(branch.localName)”") { [weak self] git, trusted in
            try await GitBranches.switchTo(branch, in: root, git: git, trusted: trusted)
            await self?.note("Switched to “\(branch.localName)”.")
        }
    }

    func createBranch(_ name: String, from start: String?, switchTo: Bool, in root: URL) {
        if switchTo, !checkSaved(in: root, for: "Switching branches") { return }
        gitWrite(in: root, title: "Couldn’t create “\(name)”") { [weak self] git, trusted in
            try await GitBranches.create(name, from: start, switchTo: switchTo, in: root, git: git, trusted: trusted)
            await self?.note(switchTo ? "Created and switched to “\(name)”." : "Created “\(name)”.")
        }
    }

    func renameBranch(_ name: String, to newName: String, in root: URL) {
        gitWrite(in: root, title: "Couldn’t rename “\(name)”") { [weak self] git, trusted in
            try await GitBranches.rename(name, to: newName, in: root, git: git, trusted: trusted)
            await self?.note("Renamed “\(name)” to “\(newName)”.")
        }
    }

    /// Deletes a local branch after asking; one whose commits are on no other branch asks again,
    /// separately, before it is forced (its commits are then reachable only through the reflog).
    func deleteBranch(_ branch: GitBranches.Branch, in root: URL) {
        let confirm = NSAlert()
        confirm.messageText = "Delete the branch “\(branch.name)”?"
        confirm.informativeText = "Only the branch name goes; files and other branches are not touched. A branch with commits that no other branch has is not deleted without asking again."
        confirm.addButton(withTitle: "Delete Branch")
        confirm.addButton(withTitle: "Cancel")
        guard confirm.runModal() == .alertFirstButtonReturn else { return }
        guard !gitWriting else { return }
        gitWriting = true
        Task {
            defer {
                gitWriting = false
                git.refresh(roots: roots, delay: .zero)
            }
            guard let executable = await git.executable() else { return }
            let trusted = isTrusted(repository: root)
            do {
                try await GitBranches.delete(branch.name, force: false, in: root, git: executable, trusted: trusted)
                note("Deleted “\(branch.name)”.")
            } catch GitOperationFailure.gitFailed(let message) where message.contains("not fully merged") {
                let force = NSAlert()
                force.messageText = "“\(branch.name)” has commits that are on no other branch"
                force.informativeText = "Deleting it anyway leaves those commits without a name; Git keeps them for a while (reflog), but they are easy to lose. Merge or push the branch first to keep them."
                force.alertStyle = .critical
                force.addButton(withTitle: "Cancel")
                force.addButton(withTitle: "Delete Anyway")
                guard force.runModal() == .alertSecondButtonReturn else { return }
                do {
                    try await GitBranches.delete(branch.name, force: true, in: root, git: executable, trusted: trusted)
                    note("Deleted “\(branch.name)” (its commits were on no other branch).")
                } catch {
                    showError("Couldn’t delete “\(branch.name)”", error)
                }
            } catch {
                showError("Couldn’t delete “\(branch.name)”", error)
            }
        }
    }

    /// Tags a commit (History ▸ New Tag Here…): annotated when there is a message. Local only.
    func createTag(_ name: String, at commit: GitHistory.Commit, message: String, in root: URL) {
        let name = name.trimmingCharacters(in: .whitespaces)
        gitWrite(in: root, title: "Couldn’t create the tag “\(name)”") { [weak self] git, trusted in
            try await GitTags.create(name, at: commit.hash, message: message, in: root, git: git, trusted: trusted)
            await self?.note("Tagged \(commit.shortHash) “\(name)”.")
        }
    }

    /// Pushes a tag to a remote (History ▸ Push Tag); never replaces one there.
    func pushTag(_ name: String, to remote: String, in root: URL) {
        gitWrite(in: root, title: "Couldn’t push the tag “\(name)”") { [weak self] git, trusted in
            try await GitTags.push(name, to: remote, in: root, git: git, trusted: trusted)
            await self?.note("Pushed the tag “\(name)” to “\(remote)”.")
        }
    }

    func deleteTag(_ name: String, in root: URL) {
        let confirm = NSAlert()
        confirm.messageText = "Delete the tag “\(name)”?"
        confirm.informativeText = "Only the tag goes; the commit stays. A copy of the tag already pushed stays on the remote."
        confirm.addButton(withTitle: "Delete Tag")
        confirm.addButton(withTitle: "Cancel")
        guard confirm.runModal() == .alertFirstButtonReturn else { return }
        gitWrite(in: root, title: "Couldn’t delete the tag “\(name)”") { [weak self] git, trusted in
            try await GitTags.delete(name, in: root, git: git, trusted: trusted)
            await self?.note("Deleted the tag “\(name)”.")
        }
    }

    /// Merges a branch into the one checked out in `root` (with a merge commit).
    func mergeBranch(_ branch: GitBranches.Branch, into root: URL) {
        guard checkSaved(in: root, for: "Merging") else { return }
        gitWrite(in: root, title: "Couldn’t merge “\(branch.name)”") { [weak self] git, trusted in
            let outcome = try await GitMerge.merge(source: branch.name, into: root, method: .mergeCommit, git: git, trusted: trusted)
            let general: GitIntegrationOutcome = switch outcome {
            case .merged(let commit), .fastForwarded(let commit): .done(hash: commit.hash, summary: commit.summary)
            case .upToDate: .unchanged
            case .conflicts(let paths): .conflicts(paths)
            }
            await self?.report(general, of: "Merge", in: root)
        }
    }

    // MARK: Stashes

    /// Stash Changes…: asks for an optional message and whether new files go too.
    func stashChanges(in root: URL) {
        guard checkSaved(in: root, for: "Stashing") else { return }
        let alert = NSAlert()
        alert.messageText = "Stash the changes in “\(root.lastPathComponent)”?"
        alert.informativeText = "Your uncommitted changes are put aside and the files go back to the last commit. Apply the stash later to get them back."
        let stack = NSStackView(frame: NSRect(x: 0, y: 0, width: 300, height: 54))
        stack.orientation = .vertical
        stack.alignment = .leading
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        field.placeholderString = "Message (optional)"
        let untracked = NSButton(checkboxWithTitle: "Include new files (untracked)", target: nil, action: nil)
        untracked.state = .on
        stack.addArrangedSubview(field)
        stack.addArrangedSubview(untracked)
        field.widthAnchor.constraint(equalToConstant: 300).isActive = true
        alert.accessoryView = stack
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: "Stash")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let message = field.stringValue, includeUntracked = untracked.state == .on
        gitWrite(in: root, title: "Couldn’t stash") { [weak self] git, trusted in
            try await GitStash.push(message: message, includeUntracked: includeUntracked, in: root, git: git, trusted: trusted)
            await self?.note("Stashed the changes in “\(root.lastPathComponent)”.")
        }
    }

    func applyStash(_ entry: GitStash.Entry, pop: Bool, in root: URL) {
        guard checkSaved(in: root, for: "Applying a stash") else { return }
        gitWrite(in: root, title: "Couldn’t apply the stash") { [weak self] git, trusted in
            let outcome = try await GitStash.apply(entry, pop: pop, in: root, git: git, trusted: trusted)
            if case .conflicts = outcome {
                await self?.report(outcome, of: pop ? "Pop Stash (the stash is kept)" : "Apply Stash", in: root)
            } else {
                await self?.note(pop ? "Applied and dropped \(entry.ref)." : "Applied \(entry.ref).")
            }
        }
    }

    func dropStash(_ entry: GitStash.Entry, in root: URL) {
        let confirm = NSAlert()
        confirm.messageText = "Drop the stash “\(entry.message)”?"
        confirm.informativeText = "The changes in it are deleted. This cannot be undone here."
        confirm.alertStyle = .warning
        confirm.addButton(withTitle: "Drop Stash")
        confirm.addButton(withTitle: "Cancel")
        guard confirm.runModal() == .alertFirstButtonReturn else { return }
        gitWrite(in: root, title: "Couldn’t drop the stash") { git, trusted in
            try await GitStash.drop(entry, in: root, git: git, trusted: trusted)
        }
    }

    // MARK: Cherry-pick, rebase, operations in progress

    func cherryPick(_ commit: GitHistory.Commit, into root: URL) {
        guard checkSaved(in: root, for: "Cherry-picking") else { return }
        gitWrite(in: root, title: "Couldn’t cherry-pick \(commit.shortHash)") { [weak self] git, trusted in
            let outcome = try await GitIntegration.cherryPick(commit, into: root, git: git, trusted: trusted)
            await self?.report(outcome, of: "Cherry-pick", in: root)
        }
    }

    /// Rebase the branch in `root` onto `onto`, after saying what it means (and when commits are
    /// already on a remote, that publishing the result would need a force push).
    func rebase(_ root: URL, onto: String) {
        guard checkSaved(in: root, for: "Rebasing") else { return }
        Task {
            guard let executable = await git.executable() else { return }
            let preview: GitIntegration.RebasePreview
            do {
                preview = try await GitIntegration.rebasePreview(of: root, onto: onto, git: executable)
            } catch {
                return showError("Couldn’t rebase", error)
            }
            let branch = git.repositories.first { $0.root == root }?.branch ?? root.lastPathComponent
            if preview.isUpToDate {
                alert = AlertItem(title: "Nothing to rebase", message: "“\(branch)” already contains every commit of “\(onto)”.")
                return
            }
            if preview.mergeCount > 0 { return showError("Couldn’t rebase", GitOperationFailure.branchHasMerges(preview.mergeCount)) }
            let confirm = NSAlert()
            confirm.messageText = "Rebase “\(branch)” onto “\(onto)”?"
            var text = "The branch’s \(preview.commitCount) commit\(preview.commitCount == 1 ? "" : "s") of its own are replayed one by one on top of “\(onto)”, as new commits. If one conflicts, the rebase stops there for you to resolve, skip or abort."
            if preview.publishedCount > 0 {
                text += "\n\n\(preview.publishedCount) of them \(preview.publishedCount == 1 ? "is" : "are") already on a remote. After the rebase the branch no longer matches it, and pushing would need a force push, which \(Branding.productName) does not do."
                confirm.alertStyle = .warning
            }
            confirm.informativeText = text
            confirm.addButton(withTitle: "Rebase")
            confirm.addButton(withTitle: "Cancel")
            guard confirm.runModal() == .alertFirstButtonReturn else { return }
            gitWrite(in: root, title: "Couldn’t rebase") { [self] git, trusted in
                let outcome = try await GitIntegration.rebase(root, onto: onto, git: git, trusted: trusted)
                await report(outcome, of: "Rebase", in: root)
            }
        }
    }

    /// Continue or Skip for the rebase, cherry-pick or revert in progress.
    func stepOperation(_ step: GitIntegration.Step, in root: URL) {
        guard step != .abort else { return abortOperation(in: root) }
        guard checkSaved(in: root, for: step == .skip ? "Skipping" : "Continuing") else { return }
        let name = git.repositories.first { $0.root == root }?.operation?.name ?? "operation"
        gitWrite(in: root, title: "Couldn’t \(step == .skip ? "skip" : "continue") the \(name)") { [weak self] git, trusted in
            let outcome = try await GitIntegration.step(step, in: root, git: git, trusted: trusted)
            await self?.report(outcome, of: name.capitalized, in: root)
        }
    }

    /// Abort, confirmed: back to before the operation started; resolutions made so far are lost.
    func abortOperation(in root: URL) {
        guard let operation = git.repositories.first(where: { $0.root == root })?.operation else { return }
        if case .merge = operation { return abortMerge(in: root) }
        let confirm = NSAlert()
        confirm.messageText = "Abort the \(operation.name) in “\(root.lastPathComponent)”?"
        confirm.informativeText = "The worktree goes back to how it was before the \(operation.name) started. Conflict resolutions made so far are lost."
        confirm.alertStyle = .warning
        confirm.addButton(withTitle: "Abort")
        confirm.addButton(withTitle: "Cancel")
        guard confirm.runModal() == .alertFirstButtonReturn else { return }
        guard checkSaved(in: root, for: "Aborting") else { return }
        gitWrite(in: root, title: "Couldn’t abort the \(operation.name)") { git, trusted in
            _ = try await GitIntegration.step(.abort, in: root, git: git, trusted: trusted)
        }
    }

    // MARK: Reporting

    func note(_ text: String) {
        log(text)
        showStatusNote(text)
    }

    func report(_ outcome: GitIntegrationOutcome, of action: String, in root: URL) {
        switch outcome {
        case .done(let hash, let summary):
            note("\(action): now at \(hash) \(summary)")
        case .unchanged:
            note("\(action): nothing changed (already up to date).")
        case .conflicts(let paths):
            let names = paths.map { ($0 as NSString).lastPathComponent }
            let conflict = NSAlert()
            conflict.messageText = "\(action) stopped with conflicts"
            conflict.informativeText = "\(names.count) file\(names.count == 1 ? "" : "s") in “\(root.lastPathComponent)” need\(names.count == 1 ? "s" : "") your decision: \(names.prefix(8).joined(separator: ", "))\(names.count > 8 ? " …" : ""). Edit each file to keep what belongs (remove the <<<<<<< ======= >>>>>>> lines), stage it, then Continue in Source Control, or Abort there to go back."
            conflict.addButton(withTitle: "Show Conflicts")
            conflict.addButton(withTitle: "Later")
            if conflict.runModal() == .alertFirstButtonReturn {
                sidebarMode = .sourceControl
                showSidebar = true
                if let first = paths.first { openDocument(URL(fileURLWithPath: first)) }
            }
        }
    }
}
