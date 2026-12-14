import AppKit
import StarSlashCore
import SwiftUI

/// The Source Control side bar (⌃⇧G): each repository in the shown workspace with its branch,
/// a commit box, and its changes in Staged Changes and Changes (WORKTREE-SPEC §9). Staging and
/// committing happen only on these buttons (ADR 0008). Click a file to open it; its context menu
/// compares it with the last commit (File ▸ Local History, word by word).
struct SourceControlSidebar: View {
    @Environment(WorkspaceModel.self) private var model

    var body: some View {
        let repositories = model.git.repositories
        List {
            if repositories.isEmpty {
                Text(model.roots.isEmpty ? "No folder open" : "No Git repository in the workspace folders").font(model.settings.font(12))
                    .foregroundStyle(Color.themeSidebarText.opacity(0.6))
            }
            ForEach(repositories, id: \.root) { repository in
                RepositorySection(repository: repository)
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .font(model.settings.font(13))
        .listPaneHeader {
            PaneHeader(title: "Source Control") {
                Button { model.git.refresh(roots: model.roots, delay: .zero) } label: { Image(systemName: "arrow.clockwise") }
                    .help("Refresh")
            }
        }
    }

    /// Entries sorted by path.
    static func sorted(_ entries: [GitChanges.Entry]) -> [GitChanges.Entry] {
        entries.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }
}

private struct RepositorySection: View {
    @Environment(WorkspaceModel.self) private var model
    let repository: GitStatus.Repository

    var body: some View {
        let entries = SourceControlSidebar.sorted(repository.entries)
        let conflicts = entries.filter(\.isConflicted)
        let staged = entries.filter(\.isStaged)
        let unstaged = entries.filter(\.isUnstaged)
        Section {
            if let operation = repository.operation ?? repository.mergeMessage.map({ .merge(message: $0) }) {
                OperationBanner(root: repository.root, operation: operation, conflicts: conflicts.count)
            }
            if repository.upstream != nil || repository.upstreamGone {
                SyncRow(repository: repository)
            }
            CommitBox(root: repository.root, stagedCount: staged.count, merging: repository.mergeMessage, conflicts: conflicts.count,
                      inOperation: repository.operation != nil || repository.mergeMessage != nil)
            if entries.isEmpty {
                Text("No changes").font(model.settings.font(12)).foregroundStyle(Color.themeSidebarText.opacity(0.6))
            }
            if !conflicts.isEmpty {
                GroupHeader(title: "Merge Conflicts", count: conflicts.count)
                ForEach(conflicts, id: \.self) { ChangeRow(entry: $0, staged: false, root: repository.root) }
            }
            if !staged.isEmpty {
                GroupHeader(title: "Staged Changes", count: staged.count) {
                    Button { model.unstage(staged, in: repository.root) } label: { Image(systemName: "minus").font(model.settings.font(12)) }
                        .help("Unstage All")
                }
                ForEach(staged, id: \.self) { ChangeRow(entry: $0, staged: true, root: repository.root) }
            }
            if !unstaged.isEmpty {
                GroupHeader(title: "Changes", count: unstaged.count) {
                    Button { model.stage(unstaged, in: repository.root) } label: { Image(systemName: "plus").font(model.settings.font(12)) }
                        .help("Stage All")
                }
                ForEach(unstaged, id: \.self) { ChangeRow(entry: $0, staged: false, root: repository.root) }
            }
            if let stashes = model.git.stashes[repository.root.path], !stashes.isEmpty {
                GroupHeader(title: "Stashes", count: stashes.count)
                ForEach(stashes) { StashRow(entry: $0, root: repository.root) }
            }
        } header: {
            HStack(spacing: 6) {
                Text(repository.root.lastPathComponent).font(model.settings.font(11, weight: .semibold))
                if let branch = repository.branch {
                    GitLabel(title: branch, size: 11 * model.settings.zoom).font(model.settings.font(11))
                        .labelStyle(.titleAndIcon)
                        .foregroundStyle(Color.themeSidebarText.opacity(0.6))
                }
                Spacer()
                if !entries.isEmpty { Text("\(entries.count)").font(model.settings.font(11)).monospacedDigit() }
                Menu { RepositoryMenu(repository: repository, hasChanges: !entries.isEmpty) } label: { Image(systemName: "ellipsis.circle").font(model.settings.font(13)) }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Branches, history, fetch, pull, push, stash and more")
            }
        }
        .task(id: repository.root) { model.loadRepositoryID(repository.root) }
    }
}

/// The repository's ⋯ menu: everything beyond staging and committing, each an explicit action.
private struct RepositoryMenu: View {
    @Environment(WorkspaceModel.self) private var model
    let repository: GitStatus.Repository
    let hasChanges: Bool

    var body: some View {
        let root = repository.root, busy = model.gitWriting || repository.operation != nil
        Button("Branches…") { model.showBranches(in: root) }
        Button("History…") { model.showHistory(in: root) }
        Divider()
        Button("Fetch") { model.fetch(in: root) }.disabled(model.gitWriting)
        if repository.upstream != nil {
            Button("Pull") { model.pull(in: root) }.disabled(busy)
                .help("Fast-forward only: takes the upstream’s new commits when this branch has none of its own")
            Menu("Pull Differently") {
                Button("Pull, Merging") { model.pull(in: root, mode: .merge) }
                Button("Pull, Rebasing") { model.pull(in: root, mode: .rebase) }
            }
            .disabled(busy)
            Button("Push") { model.push(in: root) }.disabled(busy)
        } else if repository.branch != nil {
            Button("Publish Branch…") { model.publish(in: root) }.disabled(busy)
        }
        Divider()
        Button("Stash Changes…") { model.stashChanges(in: root) }.disabled(!hasChanges || busy)
        Button("Amend Last Commit…") { model.beginAmend(in: root) }
            .disabled(busy || repository.mergeMessage != nil || model.amending[root.path] != nil)
            .help("Change the last commit’s message, and add what is staged to it (only before it is pushed)")
        if let worktree = model.worktree(at: root), let branch = worktree.branch {
            Button("Merge “\(branch)” into…") { model.beginMerge(from: worktree) }.disabled(busy)
        }
        if let operation = repository.operation ?? repository.mergeMessage.map({ .merge(message: $0) }) {
            Divider()
            Button("Abort \(operation.name.capitalized)…") { model.abortOperation(in: root) }
        }
    }
}

/// A merge, rebase, cherry-pick or revert in progress: what it is, what to do, and the way out.
private struct OperationBanner: View {
    @Environment(WorkspaceModel.self) private var model
    let root: URL
    let operation: GitOperation
    let conflicts: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label {
                Text(title)
            } icon: {
                if icon == GitIcon.name { GitIcon(size: 12 * model.settings.zoom) } else { Image(systemName: icon) }
            }
            .font(model.settings.font(12)).foregroundStyle(Color.themeSidebarText)
            Text(advice)
                .fixedSize(horizontal: false, vertical: true)
                .help("Edit each conflicted file to keep what belongs (remove the <<<<<<< ======= >>>>>>> lines) and stage it.")
                .font(model.settings.font(10.5))
                .foregroundStyle(Color.themeSidebarText.opacity(0.6))
            HStack(spacing: 10) {
                if case .merge = operation {} else {
                    Button("Continue") { model.stepOperation(.continue, in: root) }
                        .disabled(conflicts > 0 || model.gitWriting)
                        .opacity(conflicts > 0 ? 0.45 : 1)
                        .help(conflicts > 0 ? "Resolve and stage the conflicted files first" : "Commit the resolution and go on")
                    if operation.canSkip {
                        Button("Skip") { model.stepOperation(.skip, in: root) }
                            .disabled(model.gitWriting)
                            .help("Leave this commit out and go on")
                    }
                }
                Button("Abort…") { model.abortOperation(in: root) }
                    .disabled(model.gitWriting)
            }
            .buttonStyle(.link)
            .font(model.settings.font(10.5))
        }
        .padding(.vertical, 4)
    }

    private var title: String {
        switch operation {
        case .merge(let message): message
        case .cherryPick: "Cherry-picking"
        case .revert: "Reverting"
        case .rebase(let step, let total, let branch):
            "Rebasing\(branch.map { " “\($0)”" } ?? "")\(step.flatMap { step in total.map { " (\(step) of \($0))" } } ?? "")"
        }
    }

    private var icon: String {
        switch operation {
        case .merge: "arrow.triangle.merge"
        case .cherryPick: "arrow.turn.down.right"
        case .revert: "arrow.uturn.backward"
        case .rebase: GitIcon.name
        }
    }

    private var advice: String {
        if case .merge = operation {
            return conflicts == 0 ? "Commit to finish the merge." : "Resolve, stage, commit."
        }
        return conflicts == 0 ? "Continue to commit and go on." : "Resolve, stage, Continue."
    }
}

/// How far the branch is from its upstream (as of the last fetch), with Pull and Push.
private struct SyncRow: View {
    @Environment(WorkspaceModel.self) private var model
    let repository: GitStatus.Repository

    var body: some View {
        let root = repository.root, busy = model.gitWriting || repository.operation != nil
        HStack(spacing: 8) {
            if repository.upstreamGone {
                Text("\(repository.upstream ?? "Upstream") is gone from the remote").font(model.settings.font(12))
                    .help("The branch it tracked was deleted on the remote. Publish it again from ⋯ ▸ Publish Branch, or switch branches.")
            } else {
                Button { model.pull(in: root) } label: {
                    Label("\(repository.behind)", systemImage: "arrow.down").font(model.settings.font(12)).monospacedDigit()
                }
                .disabled(busy)
                .help(repository.behind == 0 ? "Pull (nothing new as of the last fetch)" : "Pull \(repository.behind) commit\(repository.behind == 1 ? "" : "s") from \(repository.upstream ?? "the upstream")")
                Button { model.push(in: root) } label: {
                    Label("\(repository.ahead)", systemImage: "arrow.up").font(model.settings.font(12)).monospacedDigit()
                }
                .disabled(busy || repository.ahead == 0)
                .help(repository.ahead == 0 ? "Nothing to push" : "Push \(repository.ahead) commit\(repository.ahead == 1 ? "" : "s") to \(repository.upstream ?? "the upstream")")
                Text(repository.upstream ?? "").font(model.settings.font(12)).lineLimit(1).truncationMode(.middle)
                    .layoutPriority(-1)
                    .help("The upstream branch; the counts are as of the last fetch")
                Spacer(minLength: 0)
                Button { model.fetch(in: root) } label: { Image(systemName: "arrow.triangle.2.circlepath") }
                    .disabled(model.gitWriting)
                    .help("Fetch: see what is new on the remotes")
            }
        }
        .buttonStyle(.borderless)
        .labelStyle(.titleAndIcon)
        .font(model.settings.font(10.5))
        .foregroundStyle(Color.themeSidebarText.opacity(0.7))
    }
}

/// A stash: Apply keeps it, Pop removes it once applied cleanly, Drop discards it (confirmed).
private struct StashRow: View {
    @Environment(WorkspaceModel.self) private var model
    let entry: GitStash.Entry
    let root: URL

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "tray.and.arrow.down").font(model.settings.font(13)).foregroundStyle(Color.themeIcon)
            Text(Self.title(of: entry.message)).font(model.settings.font(13)).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .foregroundStyle(Color.themeSidebarText)
        .help([entry.message, entry.date.map { $0.formatted(date: .abbreviated, time: .shortened) }, "Right-click to apply, pop or drop"]
            .compactMap { $0 }.joined(separator: "\n"))
        .contextMenu {
            Button("Apply") { model.applyStash(entry, pop: false, in: root) }
            Button("Pop (Apply and Remove)") { model.applyStash(entry, pop: true, in: root) }
            Divider()
            Button("Drop…") { model.dropStash(entry, in: root) }
        }
    }
}

extension StashRow {
    /// "On main: idea" → "idea"; "WIP on main: 1a2b3c4 Subject" → "Subject" (the branch is in the tooltip).
    static func title(of message: String) -> String {
        guard let colon = message.range(of: ": "),
              message.hasPrefix("On ") || message.hasPrefix("WIP on ") else { return message }
        var rest = message[colon.upperBound...]
        if message.hasPrefix("WIP on "), let space = rest.firstIndex(of: " "),
           rest[..<space].allSatisfy(\.isHexDigit) { rest = rest[rest.index(after: space)...] }
        return rest.isEmpty ? message : String(rest)
    }
}

/// The message field and the Commit button (⌘↩), with what happens to hooks said plainly.
private struct CommitBox: View {
    @Environment(WorkspaceModel.self) private var model
    let root: URL
    let stagedCount: Int
    var merging: String?
    var conflicts = 0
    /// A merge, rebase, cherry-pick or revert is in progress: amending ends.
    var inOperation = false

    var body: some View {
        let message = Binding(get: { model.commitMessages[root.path] ?? merging ?? "" },
                              set: { model.commitMessages[root.path] = $0.isEmpty ? nil : $0 })
        let empty = message.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let amend = model.amending[root.path] != nil && !inOperation
        VStack(alignment: .leading, spacing: 6) {
            if amend {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Amending the last commit")
                    Button("Cancel Amending") { model.cancelAmend(in: root) }
                        .buttonStyle(.link)
                }
                .font(model.settings.font(10.5))
                .foregroundStyle(Color.themeSidebarText.opacity(0.6))
            }
            TextField(amend ? "Message (⌘↩ to amend)" : "Message (⌘↩ to commit)", text: message, axis: .vertical)
                .lineLimit(1...6)
                .textFieldStyle(.roundedBorder)
                .font(model.settings.font(13))
                .onSubmit {}  // Return adds a line; ⌘↩ commits.
            Button {
                if model.commitMessages[root.path] == nil, let merging { model.commitMessages[root.path] = merging }
                model.commit(in: root)
            } label: {
                Label(amend ? (stagedCount == 0 ? "Amend Message" : "Amend with \(stagedCount) Staged")
                      : merging != nil ? "Commit Merge" : stagedCount == 0 ? "Commit" : "Commit \(stagedCount) Staged",
                      systemImage: "checkmark")
                    .font(model.settings.font(13))
                    .frame(maxWidth: .infinity)
            }
            .keyboardShortcut(.return, modifiers: .command)
            .disabled((stagedCount == 0 && !amend) || empty || conflicts > 0 || model.gitWriting)
            .help(conflicts > 0 ? "Resolve and stage the conflicted files first"
                  : amend ? "Replace the last commit: this message, with what is staged added"
                  : stagedCount == 0 ? "Stage changes first (+)" : "Commit what is staged")
            if model.repositoryIDs[root.path] != nil, !model.isTrusted(repository: root) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Hooks off: repository not trusted")
                        .help("Git runs this repository’s hooks (pre-commit checks and the like), filters and signing programs only once you trust it.")
                    Button("Trust Repository…") { model.trustFromSourceControl(root) }
                        .buttonStyle(.link)
                }
                .font(model.settings.font(10.5))
                .foregroundStyle(Color.themeSidebarText.opacity(0.6))
            }
            if let last = model.lastCommits[root.path] {
                Text(last)
                    .lineLimit(1).truncationMode(.tail)
                    .font(model.settings.font(10.5))
                    .foregroundStyle(Color.themeSidebarText.opacity(0.6))
            }
        }
        .padding(.vertical, 4)
        .onChange(of: inOperation, initial: true) { _, busy in
            if busy { model.cancelAmend(in: root) }
        }
    }
}

private struct GroupHeader<Actions: View>: View {
    @Environment(WorkspaceModel.self) private var model
    let title: String
    let count: Int
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(spacing: 6) {
            // Small capitals in Obsidianite; as written in the macOS skin, as a Mac sidebar's headings.
            Text(Workbench.native ? title : title.uppercased())
                .font(model.settings.font(Workbench.native ? 11 : 10.5, weight: Workbench.native ? .bold : .semibold))
                .foregroundStyle(Color.themeSidebarText.opacity(0.6))
            Text("\(count)").monospacedDigit()
                .font(model.settings.font(10.5))
                .foregroundStyle(Color.themeSidebarText.opacity(0.45))
            Spacer()
            actions.buttonStyle(.borderless).foregroundStyle(Color.themeIcon)
        }
        .padding(.top, 6)
    }
}

extension GroupHeader where Actions == EmptyView {
    init(title: String, count: Int) {
        self.init(title: title, count: count) { EmptyView() }
    }
}

private struct ChangeRow: View {
    @Environment(WorkspaceModel.self) private var model
    let entry: GitChanges.Entry
    let staged: Bool
    let root: URL
    @State private var hovering = false

    var body: some View {
        let folder = relativeFolder
        let letter = entry.letter(staged: staged)
        HStack(spacing: 6) {
            Image(systemName: isFolder ? "folder" : "doc.text").font(model.settings.font(13))
                .foregroundStyle(Color.themeIcon)
                .frame(width: 16)
            Text(name).font(model.settings.font(13))
                .lineLimit(1)
                .strikethrough(letter == "D")
                .foregroundStyle(Color.themeSidebarText)
            if !folder.isEmpty {
                Text(folder).font(model.settings.font(11))
                    .lineLimit(1)
                    .truncationMode(.head)
                    .foregroundStyle(Color.themeSidebarText.opacity(0.45))
            }
            Spacer(minLength: 4)
            if hovering, !entry.isConflicted {
                Button { toggle() } label: { Image(systemName: staged ? "minus" : "plus").font(model.settings.font(12)) }
                    .buttonStyle(.borderless)
                    .foregroundStyle(Color.themeIcon)
                    .help(staged ? "Unstage" : "Stage")
            }
            Text(letter)
                .font(model.settings.font(11, weight: .semibold).monospaced())
                .foregroundStyle(GitBadge.color(change))
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(perform: open)
        .help("\(GitBadge.description(change))\(staged ? ", staged" : ""): \(relativePath)")
        .contextMenu {
            Button("Open", action: open).disabled(!canOpen)
            Button("Compare with Last Commit") {
                model.openDocument(entry.url) { session in model.localHistorySession = session }
            }
            .disabled(!canOpen || entry.isUntracked || entry.index == "A")
            Divider()
            if entry.isConflicted {
                Button("Mark Resolved (Stage)") { model.stage([entry], in: root) }
            } else {
                Button(staged ? "Unstage" : "Stage") { toggle() }
            }
            Divider()
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([entry.url]) }
                .disabled(letter == "D")
            Button("Copy Relative Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(relativePath, forType: .string)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: "Open", open)
        .accessibilityAction(named: staged ? "Unstage" : "Stage", toggle)
    }

    private var isFolder: Bool { entry.path.hasSuffix("/") }
    private var name: String { (entry.path as NSString).lastPathComponent }
    private var canOpen: Bool { !isFolder && FileManager.default.fileExists(atPath: entry.path) }

    private var change: GitStatus.Change {
        if entry.isConflicted { return .conflicted }
        if entry.isUntracked { return .untracked }
        switch entry.letter(staged: staged) {
        case "A": return .added
        case "D": return .deleted
        case "R", "C": return .renamed
        default: return .modified
        }
    }

    private func toggle() {
        if staged { model.unstage([entry], in: root) } else { model.stage([entry], in: root) }
    }

    private func open() {
        if isFolder {
            NSWorkspace.shared.activateFileViewerSelecting([entry.url])
        } else if canOpen {
            model.openDocument(entry.url)
        }
    }

    private var relativePath: String {
        let rootPath = root.path.hasSuffix("/") ? root.path : root.path + "/"
        return entry.path.hasPrefix(rootPath) ? String(entry.path.dropFirst(rootPath.count)) : entry.path
    }

    private var relativeFolder: String {
        let path = isFolder ? String(relativePath.dropLast()) : relativePath
        let parent = (path as NSString).deletingLastPathComponent
        return parent == "." ? "" : parent
    }
}
