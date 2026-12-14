import AppKit
import StarSlashCore
import SwiftUI

/// Branches of a repository (Source Control ▸ ⋯ ▸ Branches…): local ones with how far they are
/// from their upstream and where they are checked out, and remote-tracking ones. Switching,
/// creating, renaming, deleting, merging into the current branch and rebasing it onto another
/// are explicit buttons (GitActions.swift); nothing happens on selection.
struct BranchSheet: View {
    @Environment(WorkspaceModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let request: BranchRequest

    @State private var branches: [GitBranches.Branch]?
    @State private var loadError: String?
    @State private var selection: GitBranches.Branch.ID?
    @State private var filter = ""
    @State private var newName = ""
    @State private var renaming: GitBranches.Branch?
    @State private var renameTo = ""

    private var selected: GitBranches.Branch? { branches?.first { $0.id == selection } }
    private var current: GitBranches.Branch? { branches?.first(where: \.isCurrent) }

    private var shown: [GitBranches.Branch] {
        let all = branches ?? []
        let query = filter.trimmingCharacters(in: .whitespaces)
        return query.isEmpty ? all : all.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Branches of “\(request.root.lastPathComponent)”").font(.title3.bold())
                Spacer()
                if let current { GitLabel(title: current.name, size: 13).foregroundStyle(.secondary) }
            }
            TextField("Filter", text: $filter).textFieldStyle(.roundedBorder)
            Group {
                if let loadError {
                    Text(loadError).foregroundStyle(.red).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if branches == nil {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(selection: $selection) {
                        let local = shown.filter { !$0.isRemote }, remote = shown.filter(\.isRemote)
                        if !local.isEmpty {
                            Section("Local") { ForEach(local) { row($0) } }
                        }
                        if !remote.isEmpty {
                            Section("Remote") { ForEach(remote) { row($0) } }
                        }
                    }
                    .contextMenu(forSelectionType: GitBranches.Branch.ID.self) { _ in } primaryAction: { ids in
                        if let id = ids.first, let branch = branches?.first(where: { $0.id == id }) { switchTo(branch) }
                    }
                }
            }
            .frame(minHeight: 280)

            HStack(spacing: 8) {
                TextField("New branch name", text: $newName).textFieldStyle(.roundedBorder).frame(maxWidth: 220)
                Button("Create") { create(switchTo: false) }.disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
                Button("Create and Switch") { create(switchTo: true) }.disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
                Text(selected.map { "from “\($0.name)”" } ?? "from the current commit").font(.caption).foregroundStyle(.secondary)
            }

            HStack {
                Button("Switch") { if let selected { switchTo(selected) } }
                    .disabled(selected == nil || selected?.isCurrent == true || (selected?.worktreePath != nil && selected?.isRemote == false))
                    .help("Check out the selected branch here (a remote branch gets a local branch that tracks it)")
                Button("Merge into “\(current?.name ?? "current")”") {
                    if let selected { dismiss(); model.mergeBranch(selected, into: request.root) }
                }
                .disabled(selected == nil || selected?.isCurrent == true || current == nil)
                Button("Rebase “\(current?.name ?? "current")” onto It…") {
                    if let selected { dismiss(); model.rebase(request.root, onto: selected.name) }
                }
                .disabled(selected == nil || selected?.isCurrent == true || current == nil)
                Spacer()
                Button("Rename…") { if let selected { renaming = selected; renameTo = selected.name } }
                    .disabled(selected == nil || selected?.isRemote == true)
                Button("Delete…") { if let selected { model.deleteBranch(selected, in: request.root); reloadSoon() } }
                    .disabled(selected == nil || selected?.isRemote == true || selected?.isCurrent == true || selected?.worktreePath != nil)
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(minWidth: 720, idealWidth: 780, minHeight: 480, idealHeight: 540)
        .task { await load() }
        .onChange(of: model.gitWriting) { _, writing in if !writing { Task { await load() } } }
        .alert("Rename “\(renaming?.name ?? "")”", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("New name", text: $renameTo)
            Button("Rename") {
                if let renaming, renameTo != renaming.name { model.renameBranch(renaming.name, to: renameTo, in: request.root) }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func row(_ branch: GitBranches.Branch) -> some View {
        HStack(spacing: 8) {
            Group {
                if branch.isCurrent || branch.isRemote {
                    Image(systemName: branch.isCurrent ? "checkmark.circle.fill" : "cloud")
                } else {
                    GitIcon(size: 13)
                }
            }
                .foregroundStyle(branch.isCurrent ? Color.accentColor : .secondary)
                .frame(width: 16)
            Text(branch.name).fontWeight(branch.isCurrent ? .semibold : .regular)
            if branch.ahead > 0 { Text("↑\(branch.ahead)").monospacedDigit().foregroundStyle(.secondary).help("\(branch.ahead) commit(s) not on \(branch.upstream ?? "the upstream")") }
            if branch.behind > 0 { Text("↓\(branch.behind)").monospacedDigit().foregroundStyle(.secondary).help("\(branch.behind) commit(s) on \(branch.upstream ?? "the upstream") not here") }
            if branch.upstreamGone { Text("upstream gone").font(.caption).foregroundStyle(.orange) }
            if let path = branch.worktreePath, !branch.isCurrent {
                Label((path as NSString).lastPathComponent, systemImage: "folder").font(.caption).foregroundStyle(.secondary)
                    .help("Checked out in the worktree \(path)")
            }
            Spacer()
            Text(branch.summary).lineLimit(1).foregroundStyle(.secondary).frame(maxWidth: 260, alignment: .trailing)
            if let date = branch.date {
                Text(date, format: .relative(presentation: .numeric)).font(.caption).foregroundStyle(.secondary).frame(width: 90, alignment: .trailing)
            }
        }
        .tag(branch.id)
    }

    private func switchTo(_ branch: GitBranches.Branch) {
        guard !branch.isCurrent else { return }
        dismiss()
        model.switchBranch(branch, in: request.root)
    }

    private func create(switchTo: Bool) {
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        model.createBranch(name, from: selected?.name, switchTo: switchTo, in: request.root)
        newName = ""
        if switchTo { dismiss() }
    }

    private func reloadSoon() {
        Task { try? await Task.sleep(for: .milliseconds(300)); await load() }
    }

    private func load() async {
        let root = request.root, git = request.git
        do {
            branches = try await Task.detached { try await GitBranches.list(in: root, git: git) }.value
            loadError = nil
        } catch {
            loadError = error.localizedDescription
        }
    }
}

/// Git history (Source Control ▸ ⋯ ▸ History…, or a file's own): commits newest first, the files
/// each changed, and the change to the selected file, word by word. Read-only (ADR 0007); a
/// commit's context menu offers Cherry-Pick into the current branch (or another worktree's) and
/// a new branch at it, as explicit actions.
struct HistorySheet: View {
    @Environment(WorkspaceModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let request: HistoryRequest

    @State private var commits: [GitHistory.Commit] = []
    @State private var loading = true
    @State private var hasMore = false
    @State private var loadError: String?
    @State private var selection: GitHistory.Commit.ID?
    @State private var files: [GitHistory.FileChange] = []
    @State private var fileSelection: GitHistory.FileChange.ID?
    @State private var diff: [LineDiff.Line]?
    @State private var diffNote: String?
    @State private var newBranchAt: GitHistory.Commit?
    @State private var newBranchName = ""
    @State private var newTagAt: GitHistory.Commit?
    @State private var newTagName = ""
    @State private var newTagMessage = ""
    @State private var remotes: [String] = []

    private static let page = 200
    private var selected: GitHistory.Commit? { commits.first { $0.id == selection } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(request.file.map { "History of “\($0.lastPathComponent)”" } ?? "History of “\(request.root.lastPathComponent)”").font(.title3.bold())
                Text("Commits newest first. Select one to see what it changed.").font(.callout).foregroundStyle(.secondary)
            }
            HSplitView {
                commitList.frame(minWidth: 300, idealWidth: 380)
                VSplitView {
                    fileList.frame(minHeight: 90, idealHeight: 140)
                    changes.frame(minHeight: 200)
                }
                .frame(minWidth: 420)
            }
            HStack {
                if let selected {
                    Text("\(selected.shortHash) · \(selected.author) · \(selected.date.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(minWidth: 900, idealWidth: 1040, minHeight: 560, idealHeight: 660)
        .task { await loadCommits(reset: true) }
        .task {
            let root = request.root, git = request.git
            remotes = (try? await Task.detached { try await GitRemote.remotes(in: root, git: git) }.value) ?? []
        }
        .task(id: selection) { await loadFiles() }
        .task(id: fileSelection) { await loadDiff() }
        .alert("New Branch at \(newBranchAt?.shortHash ?? "")", isPresented: Binding(get: { newBranchAt != nil }, set: { if !$0 { newBranchAt = nil } })) {
            TextField("Branch name", text: $newBranchName)
            Button("Create") {
                if let commit = newBranchAt, !newBranchName.isEmpty {
                    model.createBranch(newBranchName, from: commit.hash, switchTo: false, in: request.root)
                }
                newBranchName = ""
            }
            Button("Cancel", role: .cancel) { newBranchName = "" }
        }
        .alert("New Tag at \(newTagAt?.shortHash ?? "")", isPresented: Binding(get: { newTagAt != nil }, set: { if !$0 { newTagAt = nil } })) {
            TextField("Tag name", text: $newTagName)
            TextField("Message (optional: makes an annotated tag)", text: $newTagMessage)
            Button("Create") {
                if let commit = newTagAt, !newTagName.trimmingCharacters(in: .whitespaces).isEmpty {
                    model.createTag(newTagName, at: commit, message: newTagMessage, in: request.root)
                }
                newTagName = ""; newTagMessage = ""
            }
            Button("Cancel", role: .cancel) { newTagName = ""; newTagMessage = "" }
        } message: {
            Text("The tag stays on this Mac until you push it (Push Tag in the commit's menu).")
        }
        // A branch or tag made from here shows on its commit once the write is done.
        .onChange(of: model.gitWriting) { _, writing in
            if !writing { Task { await loadCommits(reset: true, keeping: commits.count) } }
        }
    }

    @ViewBuilder
    private var commitList: some View {
        if let loadError {
            Text(loadError).foregroundStyle(.red).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if commits.isEmpty, loading {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if commits.isEmpty {
            ContentUnavailableView("No Commits", systemImage: "clock", description: Text("Nothing has been committed here yet."))
        } else {
            List(selection: $selection) {
                ForEach(commits) { commit in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(commit.subject).lineLimit(1)
                            ForEach(commit.refs.prefix(3), id: \.self) { ref in
                                Text(ref.replacingOccurrences(of: "HEAD -> ", with: ""))
                                    .font(.caption2).padding(.horizontal, 4).padding(.vertical, 1)
                                    .background(Capsule().fill(Color.accentColor.opacity(0.2)))
                            }
                        }
                        HStack(spacing: 6) {
                            Text(commit.shortHash).font(.system(.caption, design: .monospaced))
                            Text(commit.author)
                            Text(commit.date, format: .relative(presentation: .numeric))
                            if commit.isMerge { Text("merge") }
                        }
                        .font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                    .tag(commit.id)
                    .contextMenu { menu(for: commit) }
                }
                if hasMore {
                    Button("Load More") { Task { await loadCommits(reset: false) } }
                        .buttonStyle(.link)
                }
            }
        }
    }

    @ViewBuilder
    private func menu(for commit: GitHistory.Commit) -> some View {
        let branch = model.git.repositories.first { $0.root == request.root }?.branch
        Button("Cherry-Pick into “\(branch ?? "current branch")”") { dismiss(); model.cherryPick(commit, into: request.root) }
            .disabled(commit.isMerge || branch == nil)
        let others = (model.worktree(at: request.root).map { model.mergeTargets(for: $0) } ?? [])
        if !others.isEmpty {
            Menu("Cherry-Pick into Worktree") {
                ForEach(others) { worktree in
                    Button("\(worktree.branch ?? "") — \(worktree.url.lastPathComponent)") {
                        dismiss()
                        model.cherryPick(commit, into: worktree.url)
                    }
                }
            }
            .disabled(commit.isMerge)
        }
        Button("New Branch Here…") { newBranchAt = commit }
        Button("New Tag Here…") { newTagAt = commit }
        let tags = GitTags.names(in: commit.refs)
        if !tags.isEmpty {
            Divider()
            ForEach(tags, id: \.self) { tag in
                if remotes.count == 1, let remote = remotes.first {
                    Button("Push Tag “\(tag)” to “\(remote)”") { model.pushTag(tag, to: remote, in: request.root) }
                } else if remotes.count > 1 {
                    Menu("Push Tag “\(tag)”") {
                        ForEach(remotes, id: \.self) { remote in
                            Button("To “\(remote)”") { model.pushTag(tag, to: remote, in: request.root) }
                        }
                    }
                }
                Button("Delete Tag “\(tag)”…") { model.deleteTag(tag, in: request.root) }
            }
        }
        Divider()
        Button("Copy Commit Hash") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(commit.hash, forType: .string)
        }
    }

    @ViewBuilder
    private var fileList: some View {
        if selection == nil {
            Color.clear
        } else {
            List(files, selection: $fileSelection) { file in
                HStack(spacing: 6) {
                    Text(String(file.status)).font(.system(.caption, design: .monospaced).weight(.semibold))
                        .foregroundStyle(color(of: file.status)).frame(width: 14)
                    Text((file.path as NSString).lastPathComponent)
                    Text((file.path as NSString).deletingLastPathComponent).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                    if let original = file.originalPath { Text("← \(original)").font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                }
                .tag(file.id)
                .contextMenu {
                    Button("Open Current Version") {
                        let url = request.root.appendingPathComponent(file.path)
                        if FileManager.default.fileExists(atPath: url.path) { dismiss(); model.openDocument(url) } else { NSSound.beep() }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var changes: some View {
        if let diffNote {
            ContentUnavailableView(diffNote, systemImage: "doc.text.magnifyingglass")
        } else if let diff {
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(diff.enumerated()), id: \.offset) { _, line in DiffLineRow(line: line) }
                }
                .padding(.vertical, 4)
            }
            .background(Color.themeBackground)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.themePaneBorder))
        } else if fileSelection != nil {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Color.clear
        }
    }

    private func color(of status: Character) -> Color {
        switch status {
        case "A": .green
        case "D": .red
        case "R", "C": .blue
        default: .orange
        }
    }

    /// The next page, or (`reset`) the first again, as many commits as `keeping` at least.
    private func loadCommits(reset: Bool, keeping: Int = 0) async {
        loading = true
        defer { loading = false }
        let root = request.root, file = request.file, git = request.git, skip = reset ? 0 : commits.count
        let limit = max(Self.page, keeping)
        do {
            let page = try await Task.detached {
                try await GitHistory.log(in: root, file: file, limit: limit, skip: skip, git: git)
            }.value
            commits = reset ? page : commits + page
            hasMore = page.count == limit
            loadError = nil
            if selection == nil { selection = commits.first?.id }
        } catch {
            loadError = error.localizedDescription
        }
    }

    private func loadFiles() async {
        files = []
        fileSelection = nil
        diff = nil
        diffNote = nil
        guard let commit = selected else { return }
        let root = request.root, git = request.git
        let found = (try? await Task.detached { try await GitHistory.files(of: commit, in: root, git: git) }.value) ?? []
        guard selection == commit.id else { return }
        files = found
        // A file's history: show that file's change right away.
        if let path = commit.path, let match = found.first(where: { $0.path == path }) {
            fileSelection = match.id
        } else {
            fileSelection = found.first?.id
        }
    }

    private func loadDiff() async {
        diff = nil
        diffNote = nil
        guard let commit = selected, let file = files.first(where: { $0.id == fileSelection }) else { return }
        let root = request.root, git = request.git
        let lines = try? await Task.detached(priority: .userInitiated) { () -> [LineDiff.Line]?? in
            let texts = try await GitHistory.change(of: file, in: commit, root: root, git: git)
            guard let lines = LineDiff.diff(texts.before, texts.after) else { return .some(nil) }
            return LineDiff.highlightingWords(LineDiff.hunks(lines))
        }.value
        guard !Task.isCancelled, fileSelection == file.id else { return }
        switch lines {
        case .some(.some(let hunks)):
            if hunks.isEmpty { diffNote = file.status == "R" ? "Renamed, content unchanged" : "No text changes (binary, or only metadata)" }
            diff = hunks
        case .some(.none):
            diffNote = "Too many changes to show line by line"
        case .none:
            diffNote = "Could not read this change"
        }
    }
}
