import AppKit
import StarSlashCore
import SwiftUI

/// Merge one worktree's branch into another (WORKTREE-PLAN stage 6), on top of `GitMerge`:
/// inspect what would come in, choose the target and how, merge in the target's worktree. A merge
/// that stops on conflicts stays in progress; Source Control shows it, with Abort Merge… as its
/// own confirmed action. Never forced, never reset (ADR 0008).
struct MergeRequest: Identifiable {
    let id = UUID()
    let source: GitWorktrees.Worktree
    let sourceBranch: String
    /// Worktrees whose checked-out branch can receive the merge.
    let targets: [GitWorktrees.Worktree]
    let git: URL
}

extension WorkspaceModel {
    /// The other worktrees of `worktree`'s repository that have a branch checked out.
    func mergeTargets(for worktree: GitWorktrees.Worktree) -> [GitWorktrees.Worktree] {
        let group = worktreeGroups.first { $0.contains { $0.url == worktree.url } } ?? []
        return group.filter { $0.url != worktree.url && $0.branch != nil && $0.branch != worktree.branch && !$0.isPrunable && !$0.isBare }
    }

    /// Merge “branch” into… for a worktree (the Worktrees section, Source Control).
    func beginMerge(from worktree: GitWorktrees.Worktree) {
        guard let branch = worktree.branch else {
            alert = AlertItem(title: "No branch", message: "“\(worktree.url.lastPathComponent)” has no branch checked out (detached HEAD). Create a branch for its commits first.")
            return
        }
        let targets = mergeTargets(for: worktree)
        guard !targets.isEmpty else {
            alert = AlertItem(title: "Nothing to merge into",
                              message: "No other worktree of this repository has a branch checked out. A merge happens in the worktree of the branch that receives it.")
            return
        }
        Task {
            guard let git = await git.executable() else { return }
            mergeRequest = MergeRequest(source: worktree, sourceBranch: branch, targets: targets, git: git)
        }
    }

    /// The worktree of the repository at `root` (Source Control's repository sections).
    func worktree(at root: URL) -> GitWorktrees.Worktree? {
        let path = GitWorktrees.canonicalPath(root.path) ?? root.path
        return worktreeGroups.joined().first { (GitWorktrees.canonicalPath($0.url.path) ?? $0.url.path) == path }
    }

    func performMerge(_ request: MergeRequest, into target: GitWorktrees.Worktree, method: GitMerge.Method) {
        let targetPath = target.url.standardizedFileURL.path
        let unsaved = unsavedSessions(at: [targetPath.hasSuffix("/") ? targetPath : targetPath + "/"])
        guard unsaved.isEmpty else {
            alert = AlertItem(title: "Save first",
                              message: "\(unsaved.map { "“\($0.displayName)”" }.joined(separator: ", ")) in the target worktree \(unsaved.count == 1 ? "has" : "have") unsaved changes. The merge changes files there; save or close them first.")
            return
        }
        guard !gitWriting else { return }
        gitWriting = true
        Task {
            defer {
                gitWriting = false
                git.refresh(roots: roots, delay: .zero)
            }
            let id = try? await GitWorktrees.commonDirectory(of: target.url, git: request.git)?.path
            var trusted = id.map(isTrusted) ?? false
            var outcome: GitMerge.Outcome?
            while outcome == nil {
                do {
                    let current = trusted
                    outcome = try await Task.detached(priority: .userInitiated) {
                        try await GitMerge.merge(source: request.sourceBranch, into: target.url, method: method, git: request.git, trusted: current)
                    }.value
                } catch let failure as GitMerge.Failure {
                    if case .programsNeedTrust = failure, !trusted, let id,
                       askToTrust(root: target.url, reason: failure.localizedDescription) {
                        setTrusted(id, true)
                        trusted = true
                        continue
                    }
                    if case .programsNeedTrust = failure { return }
                    return showError("Couldn’t merge", failure)
                } catch {
                    return showError("Couldn’t merge", error)
                }
            }
            report(outcome!, of: request, into: target)
        }
    }

    private func report(_ outcome: GitMerge.Outcome, of request: MergeRequest, into target: GitWorktrees.Worktree) {
        let into = "“\(request.sourceBranch)” into “\(target.branch ?? target.url.lastPathComponent)”"
        switch outcome {
        case .merged(let commit):
            alert = AlertItem(title: "Merged \(into)", message: "Merge commit \(commit.hash): \(commit.summary)")
        case .fastForwarded(let commit):
            alert = AlertItem(title: "Merged \(into)", message: "Fast-forwarded to \(commit.hash): \(commit.summary)")
        case .upToDate:
            alert = AlertItem(title: "Already up to date", message: "“\(target.branch ?? "")” already has every commit of “\(request.sourceBranch)”.")
        case .conflicts(let paths):
            let names = paths.map { ($0 as NSString).lastPathComponent }
            let conflict = NSAlert()
            conflict.messageText = "The merge stopped with conflicts"
            conflict.informativeText = "\(names.count) file\(names.count == 1 ? "" : "s") in “\(target.url.lastPathComponent)” need\(names.count == 1 ? "s" : "") your decision: \(names.prefix(8).joined(separator: ", "))\(names.count > 8 ? " …" : ""). Edit each file to keep what belongs, stage it, then commit the merge. Abort Merge… in Source Control undoes the merge instead."
            conflict.addButton(withTitle: "Show Conflicts")
            conflict.addButton(withTitle: "Later")
            if conflict.runModal() == .alertFirstButtonReturn {
                if !isShown(target) { openWorktree(target.url.path) }
                sidebarMode = .sourceControl
                showSidebar = true
                if let first = paths.first { openDocument(URL(fileURLWithPath: first)) }
            }
        }
    }

    /// Abort Merge… (Source Control): its own action, confirmed.
    func abortMerge(in root: URL) {
        let confirm = NSAlert()
        confirm.messageText = "Abort the merge in “\(root.lastPathComponent)”?"
        confirm.informativeText = "The worktree goes back to how it was before the merge started. Conflict resolutions made so far are lost."
        confirm.alertStyle = .warning
        confirm.addButton(withTitle: "Abort Merge")
        confirm.addButton(withTitle: "Cancel")
        guard confirm.runModal() == .alertFirstButtonReturn else { return }
        let rootPath = root.standardizedFileURL.path
        let unsaved = unsavedSessions(at: [rootPath.hasSuffix("/") ? rootPath : rootPath + "/"])
        guard unsaved.isEmpty else {
            alert = AlertItem(title: "Save first", message: "\(unsaved.map { "“\($0.displayName)”" }.joined(separator: ", ")) \(unsaved.count == 1 ? "has" : "have") unsaved changes; aborting the merge rewrites files. Save or close them first.")
            return
        }
        gitWrite(in: root, title: "Couldn’t abort the merge") { git, trusted in
            try await GitMerge.abort(in: root, git: git, trusted: trusted)
        }
    }
}

/// The Merge sheet: target, what would come in, how.
struct MergeSheet: View {
    @Environment(WorkspaceModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let request: MergeRequest
    @State private var targetPath: String
    @State private var method: GitMerge.Method = .mergeCommit
    @State private var preview: GitMerge.Preview?
    @State private var previewError: String?
    @State private var sourceChanges = 0

    init(request: MergeRequest) {
        self.request = request
        let main = request.targets.first(where: \.isMain) ?? request.targets[0]
        _targetPath = State(initialValue: main.url.path)
    }

    private var target: GitWorktrees.Worktree {
        request.targets.first { $0.url.path == targetPath } ?? request.targets[0]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Merge “\(request.sourceBranch)”").font(.title3.weight(.semibold))
            Form {
                Picker("Into", selection: $targetPath) {
                    ForEach(request.targets) { worktree in
                        Text("\(worktree.branch ?? "") — \(worktree.url.lastPathComponent)").tag(worktree.url.path)
                    }
                }
                Picker("How", selection: $method) {
                    Text("Merge commit").tag(GitMerge.Method.mergeCommit)
                    Text("Fast-forward only").tag(GitMerge.Method.fastForwardOnly)
                }
                .pickerStyle(.segmented)
            }
            .formStyle(.columns)

            GroupBox {
                VStack(alignment: .leading, spacing: 6) {
                    if let previewError {
                        Text(previewError).foregroundStyle(.red)
                    } else if let preview {
                        if preview.isUpToDate {
                            Text("“\(target.branch ?? "")” already has every commit of “\(request.sourceBranch)”.")
                        } else {
                            Text("\(preview.commitCount) commit\(preview.commitCount == 1 ? "" : "s"), \(preview.files.count) file\(preview.files.count == 1 ? "" : "s") changed")
                                .font(.headline)
                            ScrollView {
                                VStack(alignment: .leading, spacing: 2) {
                                    ForEach(preview.commits, id: \.hash) { commit in
                                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                                            Text(commit.hash).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                                            Text(commit.summary).lineLimit(1)
                                        }
                                    }
                                    if preview.commitCount > preview.commits.count {
                                        Text("… and \(preview.commitCount - preview.commits.count) more").foregroundStyle(.secondary)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(maxHeight: 140)
                            if !preview.canFastForward, method == .fastForwardOnly {
                                Label("“\(target.branch ?? "")” has commits of its own, so it cannot simply move forward. Use a merge commit.",
                                      systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                            }
                        }
                    } else {
                        ProgressView().controlSize(.small)
                    }
                    if sourceChanges > 0 {
                        Label("“\(request.source.url.lastPathComponent)” has \(sourceChanges) uncommitted change\(sourceChanges == 1 ? "" : "s"); they are not part of the merge. Commit them first to include them.",
                              systemImage: "info.circle").foregroundStyle(.secondary)
                    }
                    Text("The merge runs in “\(target.url.lastPathComponent)”, which must have no uncommitted changes. If it stops on conflicts, you resolve them there; nothing is forced or reset.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Merge") {
                    let chosen = target
                    dismiss()
                    model.performMerge(request, into: chosen, method: method)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(preview == nil || preview?.isUpToDate == true || (method == .fastForwardOnly && preview?.canFastForward == false))
            }
        }
        .padding(20)
        .frame(width: 520)
        .task(id: targetPath) { await load() }
    }

    private func load() async {
        preview = nil
        previewError = nil
        let source = request.sourceBranch, target = self.target.branch ?? "", folder = request.source.url, git = request.git
        do {
            let result = try await Task.detached { try await GitMerge.preview(source: source, target: target, in: folder, git: git) }.value
            preview = result
            if !result.canFastForward, method == .fastForwardOnly { method = .mergeCommit }
        } catch {
            previewError = error.localizedDescription
        }
        let status = try? await GitStatus.status(of: folder, git: git)
        sourceChanges = status?.entries.count ?? 0
    }
}
