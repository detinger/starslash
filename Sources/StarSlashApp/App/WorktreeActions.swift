import AppKit
import StarSlashCore
import SwiftUI

/// What the New Worktree sheet needs about the repository, gathered before it opens.
struct NewWorktreeRequest: Identifiable {
    let id = UUID()
    /// A folder of the repository (the shown workspace's).
    let repository: URL
    let mainWorktree: URL
    /// Canonical common Git directory: the repository's identity, for trust.
    let repositoryID: String
    let branches: [String]
    /// Branches some worktree has checked out (Git refuses a second checkout).
    let checkedOut: Set<String>
    /// The shown worktree's branch, or HEAD.
    let base: String
    let git: URL

    var repositoryName: String { mainWorktree.lastPathComponent }
}

/// Creating and removing worktrees from the UI, on top of `GitWorktrees.add/remove` (stage 1b) and
/// ADR 0008: only on these explicit actions; hooks and filters only for trusted repositories,
/// trust asked for when a repository needs it and revocable in Settings ▸ General.
extension WorkspaceModel {
    func isTrusted(_ repositoryID: String) -> Bool { trustedRepositories.contains(repositoryID) }

    func setTrusted(_ repositoryID: String, _ trusted: Bool) {
        trustedRepositories.removeAll { $0 == repositoryID }
        if trusted { trustedRepositories.append(repositoryID) }
    }

    /// Go ▸ New Worktree… (⌥⌘N): a worktree of the shown workspace's repository.
    func beginNewWorktree() {
        guard let root = roots.first else {
            alert = AlertItem(title: "No repository", message: "Open a folder of a Git repository first.")
            return
        }
        if GitWorktrees.isInICloudDrive(root) {
            showError("Worktrees are not available here", GitWorktrees.ChangeError.inICloudDrive(root))
            return
        }
        Task {
            guard let git = await git.executable() else {
                alert = AlertItem(title: "Git is not available", message: "Install the Xcode Command Line Tools or Git.")
                return
            }
            let found = await Task.detached(priority: .userInitiated) { () -> (String, [GitWorktrees.Worktree], [String])? in
                guard let common = try? await GitWorktrees.commonDirectory(of: root, git: git),
                      let list = try? await GitWorktrees.list(in: root, git: git), !list.isEmpty else { return nil }
                let branches = (try? await GitWorktrees.localBranches(in: root, git: git)) ?? []
                return (common.path, list, branches)
            }.value
            guard let (common, list, branches) = found, let main = list.first(where: \.isMain) else {
                alert = AlertItem(title: "No repository", message: "“\(root.lastPathComponent)” is not in a Git repository.")
                return
            }
            let rootPath = GitWorktrees.canonicalPath(root.path) ?? root.path
            let shown = list.filter { WorkspaceState.isInside(rootPath, GitWorktrees.canonicalPath($0.url.path) ?? $0.url.path) }
                .max { $0.url.path.count < $1.url.path.count }
            newWorktreeRequest = NewWorktreeRequest(
                repository: root, mainWorktree: main.url, repositoryID: common, branches: branches,
                checkedOut: Set(list.compactMap(\.branch)), base: shown?.branch ?? "HEAD", git: git)
        }
    }

    /// Go ▸ Remove Worktree…: removes the shown workspace's worktree after the app's own checks
    /// (unsaved documents, terminals in it) and a confirmation; Git's checks follow
    /// (`GitWorktrees.remove`). The branch is kept. Then the workspace closes.
    func removeShownWorktree() {
        let workspace = workspaceState.active
        guard workspace.roots.count == 1 else {
            alert = AlertItem(title: "Not a worktree", message: "The shown workspace has several folders; worktrees have one.")
            return
        }
        let folder = URL(fileURLWithPath: workspace.roots[0], isDirectory: true)
        let canonical = GitWorktrees.canonicalPath(folder.path) ?? folder.path
        guard let worktree = worktrees.first(where: { (GitWorktrees.canonicalPath($0.url.path) ?? $0.url.path) == canonical }) else {
            alert = AlertItem(title: "Not a worktree", message: "“\(folder.lastPathComponent)” is not a worktree of a repository.")
            return
        }
        if worktree.isMain {
            showError("Can’t remove “\(folder.lastPathComponent)”", GitWorktrees.ChangeError.isMainWorktree)
            return
        }
        let unsaved = allSessions.filter { $0.isDirty && WorkspaceState.isInside($0.url.path, folder.path) }
        if !unsaved.isEmpty {
            alert = AlertItem(title: "Unsaved documents in this worktree",
                              message: "Save or close \(unsaved.map(\.displayName).joined(separator: ", ")) first.")
            return
        }
        // The workspace's own terminals, and any other whose directory is inside the folder.
        let terminalsInside = terminals.sessions.filter {
            $0.workspaceID == workspace.id
                || WorkspaceState.isInside(GitWorktrees.canonicalPath($0.workingDirectory) ?? $0.workingDirectory, canonical)
        }
        if !terminalsInside.isEmpty {
            alert = AlertItem(title: "Terminals are in this worktree",
                              message: "Close the terminals in “\(folder.lastPathComponent)” first (\(terminalsInside.map(\.title).joined(separator: ", "))).")
            return
        }
        let confirm = NSAlert()
        confirm.messageText = "Remove the worktree “\(folder.lastPathComponent)”?"
        confirm.informativeText = "Its folder \(folder.path) is deleted"
            + (worktree.branch.map { "; the branch “\($0)” is kept" } ?? "")
            + ". Git refuses if it has changes that are not committed."
        confirm.addButton(withTitle: "Remove")
        confirm.addButton(withTitle: "Cancel")
        guard confirm.runModal() == .alertFirstButtonReturn else { return }
        performRemove(folder, workspace: workspace.id, deletingIgnoredFiles: false)
    }

    private func performRemove(_ folder: URL, workspace id: UUID, deletingIgnoredFiles: Bool) {
        Task {
            guard let git = await git.executable() else { return }
            do {
                let repository = try await Task.detached(priority: .userInitiated) { () -> URL in
                    // Run Git from the main worktree, not from the folder being removed.
                    guard let list = try await GitWorktrees.list(in: folder, git: git),
                          let main = list.first(where: \.isMain) else { throw GitWorktrees.ChangeError.notAWorktree(folder) }
                    return main.url
                }.value
                let common = try await GitWorktrees.commonDirectory(of: folder, git: git)
                try await GitWorktrees.remove(folder, from: repository, git: git,
                                              trusted: common.map { isTrusted($0.path) } ?? false,
                                              deletingIgnoredFiles: deletingIgnoredFiles)
            } catch GitWorktrees.ChangeError.hasIgnoredFiles(let paths) {
                let again = NSAlert()
                again.messageText = "Also delete the worktree’s ignored files?"
                again.informativeText = "Git deletes ignored files with the worktree: \(paths.joined(separator: ", "))\(paths.count >= 5 ? " …" : "")."
                again.addButton(withTitle: "Delete Them Too")
                again.addButton(withTitle: "Cancel")
                if again.runModal() == .alertFirstButtonReturn {
                    performRemove(folder, workspace: id, deletingIgnoredFiles: true)
                }
                return
            } catch {
                showError("Couldn’t remove “\(folder.lastPathComponent)”", error)
                return
            }
            log("Removed the worktree \(folder.path).")
            // Its tabs are saved (checked above); they close without asking.
            for session in allSessions where workspace(of: session) == id { close(session) }
            if workspaceState.workspaces.count > 1 {
                closeWorkspace(id)
            } else if id == activeWorkspaceID {
                removeRoot(DirectoryCache.key(folder))
            }
            refreshWorktrees()
        }
    }
}

/// Go ▸ New Worktree…: a new branch from a base, or an existing branch, in a folder beside the
/// repository by default. Creating it shows it as a workspace.
struct NewWorktreeSheet: View {
    @Environment(WorkspaceModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let request: NewWorktreeRequest

    private enum Mode: Hashable { case new, existing }
    @State private var mode = Mode.new
    @State private var name = ""
    @State private var base = ""
    @State private var existing = ""
    @State private var chosenFolder: URL?
    /// What to open in the new worktree: nil for nothing, else a terminal profile's ID.
    @AppStorage("newWorktreeOpens") private var opens = ""
    @State private var error: String?
    @State private var working = false

    private var available: [String] { request.branches.filter { !request.checkedOut.contains($0) } }
    private var branchName: String {
        (mode == .new ? name : existing).trimmingCharacters(in: .whitespaces)
    }
    private var folder: URL {
        chosenFolder ?? GitWorktrees.suggestedLocation(mainWorktree: request.mainWorktree, branch: branchName)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                Section {
                    Picker("Branch", selection: $mode) {
                        Text("New branch").tag(Mode.new)
                        Text("Existing branch").tag(Mode.existing)
                    }
                    .pickerStyle(.segmented)
                    if mode == .new {
                        TextField("Name", text: $name, prompt: Text("feature/name"))
                        TextField("Start from", text: $base, prompt: Text("branch, tag or commit"))
                    } else if available.isEmpty {
                        Text("Every local branch is already checked out in a worktree.").foregroundStyle(.secondary)
                    } else {
                        Picker("Branch", selection: $existing) {
                            ForEach(available, id: \.self) { Text($0).tag($0) }
                        }
                    }
                } header: {
                    Text("New worktree of “\(request.repositoryName)”")
                }
                Section {
                    LabeledContent("Folder") {
                        HStack {
                            Text((folder.path as NSString).abbreviatingWithTildeInPath)
                                .lineLimit(1).truncationMode(.head).foregroundStyle(.secondary)
                                .help(folder.path)
                            Button("Choose…") { chooseFolder() }
                        }
                    }
                    Picker("Then open", selection: $opens) {
                        Text("Nothing").tag("")
                        ForEach(model.terminalProfiles) { profile in
                            Text(profile.isAgent ? "\(profile.name) in a terminal" : profile.name).tag(profile.id)
                        }
                    }
                } footer: {
                    Text(model.isTrusted(request.repositoryID)
                         ? "This repository is trusted: its Git hooks and filters run."
                         : "The repository’s Git hooks do not run (it is not trusted).")
                        .foregroundStyle(.secondary)
                }
                if let error {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .formStyle(.grouped)
            HStack {
                if working { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Create") { create(trusted: model.isTrusted(request.repositoryID)) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(working || branchName.isEmpty)
            }
            .padding([.horizontal, .bottom], 20)
        }
        .frame(width: 520)
        .onAppear {
            base = request.base
            existing = available.first ?? ""
        }
    }

    private var choice: GitWorktrees.BranchChoice {
        mode == .new ? .new(name: branchName, base: base.trimmingCharacters(in: .whitespaces).isEmpty ? "HEAD" : base)
                     : .existing(branchName)
    }

    private func create(trusted: Bool) {
        working = true
        error = nil
        let destination = folder, choice = choice, request = request
        Task {
            defer { working = false }
            do {
                let worktree = try await GitWorktrees.add(in: request.repository, at: destination, branch: choice,
                                                          git: request.git, trusted: trusted)
                model.log("Created the worktree \(worktree.url.path).")
                dismiss()
                model.refreshWorktrees()
                model.openWorktree(worktree.url.path)
                // Started in the new worktree; nothing is typed into it (an agent asks for its task).
                if let profile = model.terminalProfiles.first(where: { $0.id == opens }) {
                    model.openTerminal(profile, at: worktree.url)
                }
            } catch GitWorktrees.ChangeError.filtersNeedTrust(let names) {
                if askTrust(filters: names) {
                    model.setTrusted(request.repositoryID, true)
                    create(trusted: true)
                } else {
                    error = GitWorktrees.ChangeError.filtersNeedTrust(names).localizedDescription
                }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func askTrust(filters: [String]) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Trust the repository “\(request.repositoryName)”?"
        alert.informativeText = "Its configuration defines filter programs (\(filters.joined(separator: ", "))) that run when files are checked out. Trusting it also lets its Git hooks run for worktree actions. Trust only repositories whose contents you know; Settings ▸ General can take trust back."
        alert.addButton(withTitle: "Trust and Create")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func chooseFolder() {
        let panel = NSSavePanel()
        panel.title = "Worktree Folder"
        panel.prompt = "Use"
        panel.nameFieldLabel = "Folder name:"
        panel.nameFieldStringValue = folder.lastPathComponent
        panel.directoryURL = folder.deletingLastPathComponent()
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        chosenFolder = url
    }
}

// MARK: The Explorer's Worktrees section

extension WorkspaceModel {
    /// The worktrees of the repository the shown workspace is in (main first), or [] when its
    /// folders are not in a Git repository.
    var shownRepositoryWorktrees: [GitWorktrees.Worktree] {
        let shown = roots.map { GitWorktrees.canonicalPath($0.path) ?? $0.path }
        return worktreeGroups.first { group in
            group.contains { worktree in
                let path = GitWorktrees.canonicalPath(worktree.url.path) ?? worktree.url.path
                return shown.contains { $0 == path || $0.hasPrefix(path + "/") }
            }
        } ?? []
    }

    /// The workspace that shows exactly this worktree, if there is one.
    func workspaceID(of worktree: GitWorktrees.Worktree) -> UUID? {
        let path = GitWorktrees.canonicalPath(worktree.url.path) ?? worktree.url.path
        return workspaceState.workspaces.first { workspace in
            workspace.roots.count == 1 && (GitWorktrees.canonicalPath(workspace.roots[0]) ?? workspace.roots[0]) == path
        }?.id
    }

    func isShown(_ worktree: GitWorktrees.Worktree) -> Bool {
        guard let id = workspaceID(of: worktree) else { return false }
        return id == activeWorkspaceID
    }

    /// Shows the worktree (opening a workspace for it if it has none), then starts `profile` there.
    func openTerminal(_ profile: TerminalProfile, in worktree: GitWorktrees.Worktree) {
        if !isShown(worktree) { openWorktree(worktree.url.path) }
        guard isShown(worktree) else { return }
        openTerminal(profile, at: worktree.url)
    }

    /// Remove Worktree… from the Worktrees section: shows that worktree first, so the checks and
    /// the confirmation are about what is on screen.
    func removeWorktree(_ worktree: GitWorktrees.Worktree) {
        if !isShown(worktree) { openWorktree(worktree.url.path) }
        guard isShown(worktree) else { return }
        removeShownWorktree()
    }
}
