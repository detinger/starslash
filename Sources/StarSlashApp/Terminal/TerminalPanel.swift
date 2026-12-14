import AppKit
import GhosttyTerminal
import StarSlashCore
import SwiftUI

/// Embedded Ghostty terminals (docs/decisions/0005-terminal.md): the shown workspace's terminals as
/// tabs along the top, the active surface below, or two of them side by side (Split Terminal;
/// one above the other when the panel is beside the editor). Opening the panel with no terminal
/// starts one in the current folder; a workspace switched to without terminals offers one instead.
struct TerminalPanel: View {
    @Environment(WorkspaceModel.self) private var model

    var body: some View {
        let terminals = model.terminals
        let split = terminals.split
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(terminals.panelSessions) { session in
                    TerminalTab(session: session, isActive: session.id == terminals.activeID,
                                isInOtherPane: split?.other == session.id, isSplit: split != nil)
                }
                ForEach(terminals.panelStopped) { entry in
                    StoppedTerminalTab(entry: entry, isActive: entry.id == terminals.activeID,
                                       isInOtherPane: split?.other == entry.id)
                }
                Button { terminals.newSession(in: model.currentDirectory) } label: {
                    Image(systemName: "plus").frame(width: 28, height: 24)
                }
                .buttonStyle(.borderless)
                .help("New terminal in the current folder")
                Menu {
                    ForEach(model.terminalProfiles) { profile in
                        Button(profile.name) { model.openTerminal(profile) }
                    }
                } label: {
                    Image(systemName: "chevron.down")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("New terminal with a profile: shell, Claude Code, Codex or your own")
                Spacer()
            }
            .padding(.horizontal, Workbench.native ? 10 : 6)
            .padding(.top, Workbench.native ? 4 : 0)
            .frame(height: (Workbench.native ? 36 : 28) * model.settings.zoom)
            if let split {
                // Side by side under the editor; one above the other beside it, where it is narrow.
                if model.panelPosition == .right {
                    VSplitView { panes(split) }
                } else {
                    HSplitView { panes(split) }
                }
            } else if let active = terminals.active {
                TerminalSurfaceHost(session: active)
            } else if let entry = terminals.activeStopped {
                StoppedTerminalView(entry: entry)
            } else {
                ZStack {
                    Color.themeBackground
                    if terminals.panelSessions.isEmpty {
                        VStack(spacing: 8) {
                            Text(terminals.visibleSessions.isEmpty ? "No terminals in this workspace" : "No terminals in the panel")
                                .foregroundStyle(.secondary)
                            Button("New Terminal") { terminals.newSession(in: model.currentDirectory) }
                        }
                        .font(model.settings.font(12))
                    }
                }
            }
        }
        .onDisappear { terminals.isPanelVisible = false }
        .onAppear {
            terminals.isPanelVisible = true
            if terminals.panelSessions.isEmpty, terminals.panelStopped.isEmpty {
                terminals.newSession(in: model.currentDirectory)
            }
        }
    }

    private func panes(_ split: SplitPanes<UUID>) -> some View {
        ForEach(SplitPane.allCases, id: \.self) { pane in
            TerminalPane(pane: pane, id: split[pane], isFocused: split.focused == pane)
                .frame(minWidth: 160, maxWidth: .infinity, minHeight: 80, maxHeight: .infinity)
        }
    }
}

/// One pane of the split terminal panel: a running terminal, or a stopped one's placeholder. A
/// click into the terminal focuses the pane (its view reports taking the keys); the focused pane
/// has an accent line along its top.
private struct TerminalPane: View {
    @Environment(WorkspaceModel.self) private var model
    let pane: SplitPane
    let id: UUID?
    let isFocused: Bool

    var body: some View {
        let terminals = model.terminals
        Group {
            if let session = terminals.panelSessions.first(where: { $0.id == id }) {
                TerminalSurfaceHost(session: session, takesFocus: isFocused)
            } else if let entry = terminals.panelStopped.first(where: { $0.id == id }) {
                StoppedTerminalView(entry: entry)
                    .simultaneousGesture(TapGesture().onEnded { terminals.focusPane(pane) })
            } else {
                Color.themeBackground
            }
        }
        .overlay(alignment: .top) {
            Rectangle().fill(isFocused ? Color.themeAccent.opacity(0.8) : Color.clear).frame(height: 2)
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(name) terminal pane\(isFocused ? ", focused" : "")")
    }

    private var name: String {
        let beside = model.panelPosition == .right
        return pane == .first ? (beside ? "Top" : "Left") : (beside ? "Bottom" : "Right")
    }
}

/// A terminal remembered from the last run: what it was, and how to start it again.
struct StoppedTerminalView: View {
    @Environment(WorkspaceModel.self) private var model
    let entry: TerminalManager.StoppedTerminal

    var body: some View {
        ZStack {
            Color.themeBackground
            VStack(spacing: 8) {
                Text("A terminal in \((entry.directory as NSString).abbreviatingWithTildeInPath) was open when \(Branding.productName) quit.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Text("Its programs and output are gone; nothing starts by itself.").foregroundStyle(.tertiary)
                HStack {
                    if let profile = model.terminalProfiles.first(where: { $0.id == entry.profileID }) {
                        Button("Start \(profile.name) There") { model.restart(entry, with: profile) }
                            .help("Starts \(profile.name) again in that folder. Its earlier session and output are not restored.")
                    }
                    Button("Start Shell There") { model.terminals.start(entry) }
                    Button("Close") { model.terminals.dismiss(entry) }
                }
            }
            .font(model.settings.font(12))
            .padding(12)
        }
    }
}

private struct TerminalTab: View {
    @Environment(WorkspaceModel.self) private var model
    let session: TerminalSession
    let isActive: Bool
    /// Shown in the split panel's pane without the focus.
    var isInOtherPane = false
    var isSplit = false
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: session.profile.isAgent ? "sparkles" : "terminal").font(model.settings.font(10))
            if let activity = session.activity { ActivityDot(activity: activity) }
            Text(session.title).lineLimit(1).truncationMode(.middle)
        }
        .font(model.settings.font(12))
        .foregroundStyle(isActive || isInOtherPane ? Color.themeText : .secondary)
        .padding(.leading, 10)
        .padding(.trailing, PanelTabClose.reserve(zoom: model.settings.zoom))
        .frame(maxWidth: 220, maxHeight: .infinity, alignment: .leading)
        .overlay(alignment: .trailing) {
            PanelTabClose(title: session.title, isShown: hovering || isActive) { model.terminals.close(session) }
        }
        .background(isActive ? Color.themeHover : isInOtherPane ? Color.themeHover.opacity(0.45) : .clear,
                    in: RoundedRectangle(cornerRadius: 6))
        .overlay(alignment: .bottom) {
            // Split: the focused pane's tab is underlined.
            if isSplit, isActive { Rectangle().fill(Color.themeAccent).frame(height: 2).padding(.horizontal, 6) }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            model.terminals.activate(session)
            model.terminals.markViewed(session)
        }
        .onHover { hovering = $0 }
        .help(session.workingDirectory + (isInOtherPane ? " · shown in the other pane" : ""))
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .contextMenu {
            Button("Move to Editor Area") { model.moveTerminalToEditor(session.id) }
            Divider()
            Button("Close Terminal") { model.terminals.close(session) }
        }
    }
}

/// A panel tab's close button, at the tab's right edge as in the editor's tabs; shown while the
/// tab is active or under the pointer.
private struct PanelTabClose: View {
    @Environment(WorkspaceModel.self) private var model
    let title: String
    let isShown: Bool
    let action: () -> Void

    /// The room the button takes at the tab's right: its width and the space on both sides.
    static func reserve(zoom: CGFloat) -> CGFloat { 10 + 12 * zoom + 6 }

    var body: some View {
        Button(action: action) { Image(systemName: "xmark").font(model.settings.font(9, weight: .bold)) }
            .buttonStyle(.borderless)
            .frame(width: 12 * model.settings.zoom)
            .padding(.trailing, 10)
            .opacity(isShown ? 1 : 0)
            .help("Close")
            .accessibilityLabel("Close \(title)")
    }
}

/// A terminal remembered from the last run, not running.
private struct StoppedTerminalTab: View {
    @Environment(WorkspaceModel.self) private var model
    let entry: TerminalManager.StoppedTerminal
    let isActive: Bool
    var isInOtherPane = false
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "stop.circle").font(model.settings.font(10))
            Text(entry.displayTitle).lineLimit(1).truncationMode(.middle).italic()
        }
        .font(model.settings.font(12))
        .foregroundStyle(isActive || isInOtherPane ? Color.themeText.opacity(0.8) : Color.secondary.opacity(0.7))
        .padding(.leading, 10)
        .padding(.trailing, PanelTabClose.reserve(zoom: model.settings.zoom))
        .frame(maxWidth: 220, maxHeight: .infinity, alignment: .leading)
        .overlay(alignment: .trailing) {
            PanelTabClose(title: entry.displayTitle, isShown: hovering || isActive) { model.terminals.dismiss(entry) }
        }
        .background(isActive ? Color.themeHover : isInOtherPane ? Color.themeHover.opacity(0.45) : .clear,
                    in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .onTapGesture { model.terminals.activeID = entry.id }
        .onHover { hovering = $0 }
        .help("Stopped: \(entry.directory)")
        .contextMenu {
            Button("Move to Editor Area") { model.moveTerminalToEditor(entry.id) }
            Divider()
            Button("Close") { model.terminals.dismiss(entry) }
        }
    }
}

/// Hosts a session's AppTerminalView (the active one's, or one pane's of the split panel);
/// switching tabs or workspaces swaps the view, so each shell keeps running with its scrollback
/// while hidden. A surface out of the panel is marked not visible: the wrapper counts a view without
/// a window as visible and would keep drawing it. A terminal is in one pane at most (`SplitPanes`).
struct TerminalSurfaceHost: NSViewRepresentable {
    let session: TerminalSession
    /// Whether a newly shown terminal takes the keys (false for the split panel's other pane).
    var takesFocus = true

    func makeNSView(context: Context) -> NSView {
        let container = MovableViewContainer()
        install(in: container)
        return container
    }

    func updateNSView(_ container: NSView, context: Context) {
        guard let container = container as? MovableViewContainer else { return }
        install(in: container)
    }

    /// Debug builds: STARSLASH_DEBUG_KEEP_DETACHED_VISIBLE=1 skips hiding detached surfaces, to
    /// measure what hiding saves.
    private static var keepsDetachedVisible: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["STARSLASH_DEBUG_KEEP_DETACHED_VISIBLE"] == "1"
        #else
        false
        #endif
    }

    static func dismantleNSView(_ container: NSView, coordinator: ()) {
        if keepsDetachedVisible { return }
        for case let view as AppTerminalView in container.subviews { view.setSurfaceVisible(false) }
    }

    private func install(in container: MovableViewContainer) {
        // A container on its way out (a split opening or closing) does not take back a surface
        // its successor holds; it would leave it hidden and off screen.
        guard session.claim.mayInstall(in: container, showing: session.id) else { return }
        container.onEnterWindow = { [weak container] in
            if let container { install(in: container) }
        }
        guard let view = session.view, view.superview !== container else { return }
        for old in container.subviews {
            if !Self.keepsDetachedVisible { (old as? AppTerminalView)?.setSurfaceVisible(false) }
            old.removeFromSuperview()
        }
        view.setSurfaceVisible(true)
        view.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            view.topAnchor.constraint(equalTo: container.topAnchor),
            view.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        DispatchQueue.main.async { [takesFocus] in
            if takesFocus { session.focus() }
            // Shown: an attention request is answered.
            session.activity = session.activity?.applying(.viewed)
        }
    }
}

/// Opens the standalone Ghostty app (an extra, not a substitute for the embedded terminal).
enum ExternalTerminal {
    static var ghosttyURL: URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.mitchellh.ghostty")
            ?? ["/Applications/Ghostty.app", NSHomeDirectory() + "/Applications/Ghostty.app"]
                .map(URL.init(fileURLWithPath:))
                .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    @MainActor
    static func open(at directory: URL, model: WorkspaceModel) {
        guard let app = ghosttyURL else {
            model.alert = .init(title: "Ghostty not found", message: "Install Ghostty to use the external terminal fallback.")
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        NSWorkspace.shared.open([directory], withApplicationAt: app, configuration: configuration) { _, error in
            Task { @MainActor in
                if let error {
                    model.log("External Ghostty failed: \(error.localizedDescription)", error: true)
                } else {
                    model.log("Opened external Ghostty (fallback) in \(directory.path)")
                }
            }
        }
    }
}

struct OutputPanel: View {
    @Environment(WorkspaceModel.self) private var model

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(model.output) { line in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(line.date, format: .dateTime.hour().minute().second())
                                .foregroundStyle(.tertiary)
                            Text(line.text)
                                .foregroundStyle(line.isError ? Color.red : Color.primary)
                                .textSelection(.enabled)
                        }
                        .font(.system(size: 11 * model.settings.zoom, design: .monospaced))
                        .id(line.id)
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: model.output.count) {
                if let last = model.output.last { proxy.scrollTo(last.id, anchor: .bottom) }
            }
        }
    }
}

struct BottomPanel: View {
    @Environment(WorkspaceModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            HStack {
                ForEach(BottomPanelTab.allCases) { tab in
                    Button(Workbench.native ? tab.rawValue : tab.rawValue.uppercased()) { model.bottomPanelTab = tab }
                        .buttonStyle(.plain)
                        .font(model.settings.font(Workbench.native ? 12 : 11, weight: .semibold))
                        .tracking(Workbench.native ? 0 : 0.6)
                        .foregroundStyle(model.bottomPanelTab == tab ? Color.themeText : Color.themeSidebarText.opacity(0.6))
                        .padding(.horizontal, 6)
                        .frame(maxHeight: .infinity)
                        .overlay(alignment: .bottom) {
                            if model.bottomPanelTab == tab { Rectangle().fill(Color.themeAccent).frame(height: 1) }
                        }
                }
                Spacer()
                if model.bottomPanelTab == .output {
                    Button("Clear") { model.output.removeAll() }.buttonStyle(.borderless)
                } else {
                    let split = model.terminals.split != nil
                    Button { model.toggleTerminalSplit() } label: {
                        Image(systemName: (model.panelPosition == .right ? "square.split.1x2" : "square.split.2x1") + (split ? ".fill" : ""))
                    }
                    .buttonStyle(.borderless)
                    .help(model.keys.label(split ? "Unsplit Terminal" : "Split Terminal: two terminals side by side", "view.splitTerminal"))
                    .accessibilityLabel(split ? "Unsplit Terminal" : "Split Terminal")
                }
                Button { model.togglePanelPosition() } label: {
                    Image(systemName: model.panelPosition == .right ? "rectangle.bottomthird.inset.filled" : "rectangle.righthalf.inset.filled")
                }
                .buttonStyle(.borderless)
                .help(model.keys.label(model.panelPosition == .right ? "Move panel to the bottom" : "Move panel to the right", "view.panelPosition"))
                Button { model.showBottomPanel = false } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
                    .help(model.keys.label("Hide panel", "view.terminal"))
            }
            .foregroundStyle(Color.themeIcon)
            .padding(.horizontal, Workbench.native ? 14 : 8)
            .frame(height: Workbench.stripHeight * model.settings.zoom)
            Rectangle().fill(Color.themePaneBorder).frame(height: 1)
            switch model.bottomPanelTab {
            case .terminal: TerminalPanel()
            case .output: OutputPanel()
            }
        }
    }
}
