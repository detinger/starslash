import AppKit
import StarSlashCore
import SwiftUI

/// The Explorer's Worktrees section (WORKTREE-SPEC §10): every worktree of the shown folder's
/// repository, made by the app, by an agent or with `git worktree add`, with its branch, unsaved
/// documents, terminals and agent state. Clicking one shows it; nothing about Git changes.
struct WorktreesSection: View {
    @Environment(WorkspaceModel.self) private var model
    @AppStorage("explorerWorktreesExpanded") private var isExpanded = true

    var body: some View {
        let worktrees = model.shownRepositoryWorktrees.filter { !$0.isBare }
        if !worktrees.isEmpty {
            Section(isExpanded: $isExpanded) {
                ForEach(worktrees) { WorktreeRow(worktree: $0) }
            } header: {
                HStack(spacing: 6) {
                    Text("Worktrees").font(model.settings.font(11, weight: .semibold))
                    if !isExpanded { Text("\(worktrees.count)").foregroundStyle(.secondary).font(model.settings.font(11)) }
                    Spacer()
                    Button { model.refreshWorktrees() } label: { Image(systemName: "arrow.clockwise").font(model.settings.font(11)) }
                        .buttonStyle(.borderless).help("Refresh the worktree list")
                    Button { model.beginNewWorktree() } label: { Image(systemName: "plus").font(model.settings.font(11)) }
                        .buttonStyle(.borderless).help(model.keys.label("New Worktree…", "go.newWorktree"))
                }
            }
        }
    }
}

private struct WorktreeRow: View {
    @Environment(WorkspaceModel.self) private var model
    let worktree: GitWorktrees.Worktree

    var body: some View {
        let workspace = model.workspaceID(of: worktree)
        let shown = workspace != nil && workspace == model.activeWorkspaceID
        let unsaved = workspace.map { id in model.allSessions.filter { $0.isDirty && model.workspace(of: $0) == id }.count } ?? 0
        let terminals = workspace.map { model.terminals.sessions(of: $0) } ?? []
        let agents = terminals.filter { $0.profile.isAgent }
        let wantsAttention = agents.contains { $0.activity == .wantsAttention }
        let missing = worktree.isPrunable || !FileManager.default.fileExists(atPath: worktree.url.path)

        HStack(spacing: 6) {
            Group {
                if shown {
                    Image(systemName: "checkmark.circle.fill").font(model.settings.font(12))
                } else {
                    GitIcon(size: 12 * model.settings.zoom)
                }
            }
                .foregroundStyle(shown ? Color.themeAccent : Color.themeIcon)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 4) {
                    Text(worktree.url.lastPathComponent).font(model.settings.font(13)).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(missing ? Color.themeSidebarText.opacity(0.5) : Color.themeSidebarText)
                    if worktree.isMain { Text("main worktree").font(model.settings.font(10)).foregroundStyle(.secondary) }
                }
                Text(branchLabel + (missing ? " · folder missing" : ""))
                    .font(model.settings.font(11))
                    .foregroundStyle(Color.themeSidebarText.opacity(0.55))
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if worktree.isLocked {
                Image(systemName: "lock.fill").font(model.settings.font(10)).foregroundStyle(Color.themeSidebarText.opacity(0.6))
                    .help("Locked\(worktree.lockReason.map { $0.isEmpty ? "" : ": \($0)" } ?? "")")
            }
            if unsaved > 0 {
                Text("\(unsaved)").font(model.settings.font(10.5, weight: .semibold)).foregroundStyle(.orange)
                    .help("\(unsaved) unsaved document\(unsaved == 1 ? "" : "s")")
            }
            if !terminals.isEmpty {
                HStack(spacing: 2) {
                    if !agents.isEmpty {
                        Image(systemName: "circle.fill").font(.system(size: 6))
                            .foregroundStyle(wantsAttention ? Color.orange : agents.contains { $0.activity == .running } ? Color.green : Color.gray)
                    }
                    Image(systemName: "terminal").font(model.settings.font(10))
                    Text("\(terminals.count)").font(model.settings.font(10.5))
                }
                .foregroundStyle(Color.themeSidebarText.opacity(0.6))
                .help(terminalHelp(terminals: terminals.count, agents: agents.count, wantsAttention: wantsAttention))
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { if !shown { model.openWorktree(worktree.url.path) } }
        .help(worktree.url.path)
        .contextMenu {
            Button("Show") { model.openWorktree(worktree.url.path) }.disabled(shown || missing)
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([worktree.url]) }.disabled(missing)
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(worktree.url.path, forType: .string)
            }
            Divider()
            ForEach(model.terminalProfiles) { profile in
                Button("New Terminal: \(profile.name)") { model.openTerminal(profile, in: worktree) }
            }
            .disabled(missing)
            Divider()
            if let branch = worktree.branch {
                Button("Merge “\(branch)” into…") { model.beginMerge(from: worktree) }.disabled(missing)
            }
            Button("Refresh") { model.refreshWorktrees() }
            if !worktree.isMain {
                Button("Remove Worktree…") { model.removeWorktree(worktree) }.disabled(missing)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(shown ? .isSelected : [])
    }

    private var branchLabel: String {
        if let branch = worktree.branch { return branch }
        if worktree.isDetached, let head = worktree.head { return "detached at \(head.prefix(7))" }
        return "no branch"
    }

    private func terminalHelp(terminals: Int, agents: Int, wantsAttention: Bool) -> String {
        var text = "\(terminals) terminal\(terminals == 1 ? "" : "s")"
        if agents > 0 { text += ", \(agents) agent\(agents == 1 ? "" : "s")" }
        if wantsAttention { text += "; an agent wants attention" }
        return text
    }
}
