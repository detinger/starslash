import StarSlashCore
import SwiftUI

/// The Terminals view in the sidebar (WORKTREE-SPEC §7, §10): every terminal of every workspace,
/// running in the background or not, with its workspace, branch, what is known about an agent
/// (inferred, and labelled so), how long it has run, and unsaved documents in its workspace.
/// Clicking one shows its workspace and focuses it.
struct TerminalsSidebar: View {
    @Environment(WorkspaceModel.self) private var model

    var body: some View {
        let terminals = model.terminals
        VStack(spacing: 0) {
            if Workbench.headerOnTop { header }
            if terminals.sessions.isEmpty && terminals.stopped.isEmpty {
                Text("No terminals. Start one with + (a shell, Claude Code, Codex or your own command); each belongs to the workspace it starts in.")
                    .font(model.settings.font(12))
                    .foregroundStyle(Color.themeSidebarText.opacity(0.6))
                    .padding(14)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(model.workspaceState.workspaces) { workspace in
                            let live = terminals.sessions(of: workspace.id)
                            let stopped = terminals.stopped.filter { $0.workspaceID == workspace.id }
                            if !live.isEmpty || !stopped.isEmpty {
                                WorkspaceHeader(workspace: workspace)
                                ForEach(live) { TerminalRow(session: $0) }
                                ForEach(stopped) { entry in
                                    StoppedRow(entry: entry, workspace: workspace.id)
                                }
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
                Text("Agent states are inferred from the program running and from its bell or notifications. States marked “reported” come from the agent’s own hooks (Settings ▸ Agents).")
                    .font(model.settings.font(10.5))
                    .foregroundStyle(Color.themeSidebarText.opacity(0.5))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
            }
            // The macOS skin's actions, along the bottom (PaneHeader).
            if !Workbench.headerOnTop { header }
        }
    }

    private var header: some View {
        PaneHeader(title: "Terminals") {
            Menu {
                ForEach(model.terminalProfiles) { profile in
                    Button(profile.name) { model.openTerminal(profile) }
                }
            } label: {
                Image(systemName: "plus")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("New terminal in this workspace")
        }
    }
}

private struct WorkspaceHeader: View {
    @Environment(WorkspaceModel.self) private var model
    let workspace: WorkspaceState.Workspace

    var body: some View {
        let entry = model.workspaceEntries.first { $0.target == .workspace(workspace.id) }
        let unsaved = model.allSessions.filter { $0.isDirty && model.workspace(of: $0) == workspace.id }.count
        HStack(spacing: 6) {
            Text(workspace.title).font(model.settings.font(11.5, weight: .semibold))
            if let branch = entry?.branch {
                GitLabel(title: branch, size: 11 * model.settings.zoom).labelStyle(.titleAndIcon)
                    .font(model.settings.font(11))
                    .foregroundStyle(Color.themeSidebarText.opacity(0.6))
            }
            Spacer()
            if unsaved > 0 {
                Text("\(unsaved) unsaved").font(model.settings.font(10.5)).foregroundStyle(.orange)
                    .help("Documents with unsaved changes in this workspace")
            }
            if workspace.id == model.activeWorkspaceID {
                Text("shown").font(model.settings.font(10.5)).foregroundStyle(Color.themeSidebarText.opacity(0.5))
            }
        }
        .foregroundStyle(Color.themeSidebarText)
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 2)
    }
}

private struct TerminalRow: View {
    @Environment(WorkspaceModel.self) private var model
    let session: TerminalSession
    @State private var hovering = false

    var body: some View {
        Button { model.showTerminal(session) } label: {
            HStack(spacing: 8) {
                Image(systemName: session.profile.isAgent ? "sparkles" : "terminal")
                    .foregroundStyle(Color.themeIcon)
                    .frame(width: 16)
                VStack(alignment: .leading, spacing: 1) {
                    Text(session.title).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(Color.themeText)
                    HStack(spacing: 4) {
                        if let activity = session.activity, let status = session.statusLabel {
                            ActivityDot(activity: activity)
                            Text(status)
                        }
                        TimelineView(.periodic(from: .now, by: 10)) { context in
                            if session.shownReport != nil {
                                Text("· reported")  // When: in the tooltip.
                            } else {
                                Text((session.activity == nil ? "" : "· ") + "started " + session.startedAt.formatted(.relative(presentation: .numeric, unitsStyle: .abbreviated)))
                            }
                        }
                    }
                    .font(model.settings.font(10.5))
                    .foregroundStyle(Color.themeSidebarText.opacity(0.6))
                    .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 4)
            .background(hovering ? Color.themeHover : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .font(model.settings.font(12.5))
        .onHover { hovering = $0 }
        .help([session.statusExplanation, session.workingDirectory, "Click to show it"].compactMap { $0 }.joined(separator: "\n"))
    }
}

private struct StoppedRow: View {
    @Environment(WorkspaceModel.self) private var model
    let entry: TerminalManager.StoppedTerminal
    let workspace: UUID

    var body: some View {
        Button {
            if workspace != model.activeWorkspaceID { model.switchWorkspace(to: workspace) }
            if model.terminals.inEditor.contains(entry.id) {
                model.activate(.terminal(entry.id))
                return
            }
            model.terminals.activeID = entry.id
            model.bottomPanelTab = .terminal
            model.showBottomPanel = true
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "stop.circle").foregroundStyle(Color.themeIcon.opacity(0.6)).frame(width: 16)
                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.displayTitle).italic().lineLimit(1)
                    Text("stopped when the app quit").font(model.settings.font(10.5)).opacity(0.6)
                }
                .foregroundStyle(Color.themeSidebarText.opacity(0.8))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .font(model.settings.font(12.5))
    }
}

/// Green: running; orange: wants attention; grey: exited.
struct ActivityDot: View {
    let activity: AgentActivity
    var body: some View {
        // A symbol, not a Shape: shapes in the sidebar list rendered nearly white.
        Image(systemName: "circle.fill")
            .font(.system(size: 6))
            .foregroundStyle(Color(nsColor: activity == .wantsAttention ? .systemOrange : activity == .running ? .systemGreen : .systemGray))
            .accessibilityLabel(activity.label)
    }
}
