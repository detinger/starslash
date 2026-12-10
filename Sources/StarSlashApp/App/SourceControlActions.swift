import AppKit
import StarSlashCore

/// Stage, unstage and commit from the Source Control view (WORKTREE-PLAN stage 6), on top of
/// `GitChanges` and ADR 0008: only on these explicit actions, one Git write at a time, hooks and
/// the repository's own programs only when it is trusted (asked for when a repository needs it).
/// Unsaved editor text is never committed silently: the user is told, and chooses.
extension WorkspaceModel {
    /// The repository's trust key, looked up once per root.
    func loadRepositoryID(_ root: URL) {
        guard repositoryIDs[root.path] == nil else { return }
        Task {
            guard let git = await git.executable(),
                  let common = try? await GitWorktrees.commonDirectory(of: root, git: git) else { return }
            repositoryIDs[root.path] = common.path
        }
    }

    func isTrusted(repository root: URL) -> Bool {
        repositoryIDs[root.path].map(isTrusted) ?? false
    }

    /// Documents with unsaved changes at these paths (files, or anything under a folder path).
    func unsavedSessions(at paths: [String]) -> [DocumentSession] {
        allSessions.filter { session in
            guard session.isDirty else { return false }
            let path = session.url.standardizedFileURL.path
            return paths.contains { $0 == path || ($0.hasSuffix("/") && path.hasPrefix($0)) }
        }
    }

    func stage(_ entries: [GitChanges.Entry], in root: URL) {
        let paths = entries.map(\.path)
        guard !paths.isEmpty else { return }
        // A conflicted file still holding <<<<<<< / >>>>>>> lines is probably not resolved yet.
        let marked = entries.filter(\.isConflicted).filter { entry in
            let text = allSessions.first { $0.url.standardizedFileURL.path == entry.path }?.text
                ?? (try? String(contentsOfFile: entry.path, encoding: .utf8)) ?? ""
            return GitMerge.hasConflictMarkers(text)
        }
        if !marked.isEmpty {
            let alert = NSAlert()
            alert.messageText = "Stage with conflict markers?"
            alert.informativeText = "\(marked.map { "“\(($0.path as NSString).lastPathComponent)”" }.joined(separator: ", ")) still \(marked.count == 1 ? "contains" : "contain") <<<<<<< or >>>>>>> lines. Staging marks the conflict resolved as the file is."
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Stage Anyway")
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        let unsaved = unsavedSessions(at: paths)
        if !unsaved.isEmpty {
            let alert = NSAlert()
            alert.messageText = unsaved.count == 1 ? "“\(unsaved[0].displayName)” has unsaved changes."
                : "\(unsaved.count) documents have unsaved changes."
            alert.informativeText = "Git stages the files as they are on disk. Save first to stage what you see in the editor."
            alert.addButton(withTitle: "Save and Stage")
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Stage Saved Version")
            switch alert.runModal() {
            case .alertFirstButtonReturn:
                Task {
                    for session in unsaved {
                        let result = await session.save()
                        guard case .saved = result else { return report(save: result, for: session) }
                    }
                    gitWrite(in: root, title: "Couldn’t stage") { git, trusted in
                        try await GitChanges.stage(paths, in: root, git: git, trusted: trusted)
                    }
                }
                return
            case .alertThirdButtonReturn: break
            default: return
            }
        }
        gitWrite(in: root, title: "Couldn’t stage") { git, trusted in
            try await GitChanges.stage(paths, in: root, git: git, trusted: trusted)
        }
    }

    func unstage(_ entries: [GitChanges.Entry], in root: URL) {
        guard !entries.isEmpty else { return }
        gitWrite(in: root, title: "Couldn’t unstage") { git, trusted in
            try await GitChanges.unstage(entries, in: root, git: git, trusted: trusted)
        }
    }

    func commit(in root: URL) {
        let message = (commitMessages[root.path] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { return showError("Couldn’t commit", GitChanges.Failure.emptyMessage) }
        let rootPath = root.standardizedFileURL.path
        let unsaved = unsavedSessions(at: [rootPath.hasSuffix("/") ? rootPath : rootPath + "/"])
        if !unsaved.isEmpty {
            let alert = NSAlert()
            alert.messageText = "Commit without the unsaved changes?"
            alert.informativeText = "\(unsaved.map { "“\($0.displayName)”" }.joined(separator: ", ")) \(unsaved.count == 1 ? "has" : "have") unsaved changes. A commit contains only what is staged; unsaved text is not part of it."
            alert.addButton(withTitle: "Commit")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        let amend = amending[root.path]
        if amend != nil, let repository = git.repositories.first(where: { $0.root == root }),
           let operation = repository.operation ?? repository.mergeMessage.map({ .merge(message: $0) }) {
            // Amending would fold the operation's commit into the last one (GitChanges refuses it too).
            cancelAmend(in: root)
            return showError("Couldn’t amend the last commit", GitChanges.Failure.amendDuringOperation(operation.name))
        }
        gitWrite(in: root, title: amend != nil ? "Couldn’t amend the last commit" : "Couldn’t commit") { [weak self] git, trusted in
            let commit = try await GitChanges.commit(message: message, in: root, git: git, trusted: trusted, amend: amend?.head)
            await MainActor.run {
                self?.commitMessages[root.path] = amend?.draft
                self?.amending[root.path] = nil
                self?.lastCommits[root.path] = "\(amend != nil ? "Amended" : "Committed") \(commit.hash) \(commit.summary)"
            }
        }
    }

    /// Amend Last Commit…: the last commit's message goes into the message field (a draft there
    /// is kept for afterwards) and the Commit button amends that commit, adding what is staged or
    /// only changing the message, until it is used or amending is cancelled. A commit a remote
    /// branch already has, or one in the middle of an operation, is refused here, before any
    /// typing; `GitChanges.commit` checks again, and that HEAD is still the same commit.
    func beginAmend(in root: URL) {
        Task {
            guard let executable = await git.executable() else {
                alert = AlertItem(title: "Git is not available", message: "Install the Xcode Command Line Tools or Git.")
                return
            }
            do {
                let amendable = try await GitChanges.amendable(in: root, git: executable)
                if let upstream = amendable.unknownUpstream {
                    let confirm = NSAlert()
                    confirm.messageText = "Is the last commit already pushed?"
                    confirm.informativeText = "This branch tracks “\(upstream)”, but Git has no copy of it here (Fetch updates it), so whether the last commit is already on the remote is not known. If it is, the amended commit could only be pushed by force, which \(Branding.productName) never does."
                    confirm.addButton(withTitle: "Amend Anyway")
                    confirm.addButton(withTitle: "Cancel")
                    guard confirm.runModal() == .alertFirstButtonReturn else { return }
                }
                let others = amendable.branches.map { "“\($0)”" } + amendable.tags.map { "the tag “\($0)”" }
                if !others.isEmpty {
                    let names = others.prefix(3).joined(separator: ", ") + (others.count > 3 ? " and \(others.count - 3) more" : "")
                    let confirm = NSAlert()
                    confirm.messageText = "Amend a commit that other branches or tags have?"
                    confirm.informativeText = "The last commit is also on \(names). Amending replaces it here only; \(others.count == 1 ? "that one keeps" : "those keep") the old commit, and the two then differ."
                    confirm.addButton(withTitle: "Amend Here")
                    confirm.addButton(withTitle: "Cancel")
                    guard confirm.runModal() == .alertFirstButtonReturn else { return }
                }
                let draft = amending[root.path].map(\.draft) ?? commitMessages[root.path]
                amending[root.path] = Amending(head: amendable.head, draft: draft)
                commitMessages[root.path] = amendable.message
            } catch {
                showError("Can’t amend the last commit", error)
            }
        }
    }

    func cancelAmend(in root: URL) {
        guard let amend = amending.removeValue(forKey: root.path) else { return }
        commitMessages[root.path] = amend.draft
    }

    /// Runs one Git write for the repository at `root`, then refreshes the status. A repository
    /// whose own programs need trust is asked about once; the action is retried if trusted.
    func gitWrite(in root: URL, title: String,
                  _ body: @escaping @Sendable (_ git: URL, _ trusted: Bool) async throws -> Void) {
        guard !gitWriting else { return }
        gitWriting = true
        Task {
            defer {
                gitWriting = false
                git.refresh(roots: roots, delay: .zero)
            }
            guard let executable = await git.executable() else {
                alert = AlertItem(title: "Git is not available", message: "Install the Xcode Command Line Tools or Git.")
                return
            }
            let id = try? await GitWorktrees.commonDirectory(of: root, git: executable)?.path
            if let id { repositoryIDs[root.path] = id }
            let trusted = id.map(isTrusted) ?? false
            do {
                try await Task.detached(priority: .userInitiated) { try await body(executable, trusted) }.value
            } catch let failure as GitOperationFailure {
                guard case .programsNeedTrust = failure else { return showError(title, failure) }
                guard let id, askToTrust(root: root, reason: failure.localizedDescription) else { return }
                setTrusted(id, true)
                do {
                    try await Task.detached(priority: .userInitiated) { try await body(executable, true) }.value
                } catch {
                    showError(title, error)
                }
            } catch let failure as GitChanges.Failure {
                switch failure {
                case .filtersNeedTrust, .signingProgramsNeedTrust:
                    guard let id, askToTrust(root: root, reason: failure.localizedDescription) else { return }
                    setTrusted(id, true)
                    do {
                        try await Task.detached(priority: .userInitiated) { try await body(executable, true) }.value
                    } catch {
                        showError(title, error)
                    }
                default:
                    showError(title, failure)
                }
            } catch {
                showError(title, error)
            }
        }
    }

    /// Trust is the user's decision, explained each time it is asked for.
    func askToTrust(root: URL, reason: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = "Trust “\(root.lastPathComponent)”?"
        alert.informativeText = reason + "\n\nTrusting the repository lets Git run its hooks, filters, signing and transport programs for the actions you start in \(Branding.productName) (stage, commit, branches, pull and push, worktrees). Only trust repositories whose contents you know. You can take it back in Settings ▸ General."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Trust and Continue")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    func trustFromSourceControl(_ root: URL) {
        guard let id = repositoryIDs[root.path] else { return }
        if askToTrust(root: root, reason: "Commits made here then run its hooks (pre-commit checks and the like).") {
            setTrusted(id, true)
        }
    }
}
