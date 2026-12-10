import AppKit
import GhosttyTerminal
import GhosttyTheme
import Observation
import StarSlashCore

/// TerminalAdapter (PLAN.md §5, docs/decisions/0005-terminal.md): embedded Ghostty surfaces whose
/// `.exec` backend owns the PTY and the login shell. The host owns lifecycle, cwd, environment,
/// the colour theme, close confirmation and the teardown backstop (SessionReaper).
///
/// Each terminal belongs to the workspace it was opened in (WORKTREE-PLAN stage 3). The panel shows
/// the shown workspace's terminals; the others keep running, with their scrollback, and are not
/// drawn (`setSurfaceVisible(false)` while detached). Switching workspaces never signals a process.
///
/// The panel can show two of a workspace's terminals side by side (WORKTREE-SPEC stage 6, `split`).
/// A terminal has one surface, which owns its PTY, so it shows in one pane at most; splitting,
/// unsplitting and focusing panes only move views, as switching tabs does.
///
/// A terminal can also be a tab of the editor (`inEditor`), among the documents: the panel then
/// leaves it out (its tabs, its split, its active terminal), and WorkspaceModel shows it. Moving a
/// terminal between the two moves its view; the shell keeps running.
@MainActor
@Observable
final class TerminalManager {
    /// Every terminal, of every workspace.
    private(set) var sessions: [TerminalSession] = []
    /// The workspace whose terminals the panel shows (set by WorkspaceModel).
    var shownWorkspace: UUID?
    private var activeByWorkspace: [UUID: TerminalSession.ID] = [:]
    /// Each workspace's split panel (none: one terminal shows). Items are terminal or stopped-entry
    /// IDs, as tabs are; the focused pane's is the workspace's active terminal.
    private var splits: [UUID: SplitPanes<UUID>] = [:]
    /// Active terminal of a session without workspace (none are created that way today).
    private var activeWithoutWorkspace: TerminalSession.ID?
    /// Terminals (and stopped entries) that are editor tabs rather than panel tabs.
    private(set) var inEditor: Set<UUID> = []

    /// Terminals remembered from the last run (WorkspaceState.TerminalRecord): shown as stopped
    /// tabs until the user starts a shell there or closes them. Never started automatically.
    struct StoppedTerminal: Identifiable {
        let id = UUID()
        let workspaceID: UUID
        let title: String
        let directory: String
        /// The profile it ran (`TerminalProfile.id`), nil for a shell.
        var profileID: String?
        /// A path title (a shell's default) shows as its last folder.
        var displayTitle: String {
            let title = WorkspaceState.TerminalRecord.cleanTitle(title)
            return title.hasPrefix("/") || title.hasPrefix("~") ? (title as NSString).lastPathComponent : title
        }
    }
    private(set) var stopped: [StoppedTerminal] = []

    @ObservationIgnored private var _controller: TerminalController?

    var visibleStopped: [StoppedTerminal] { stopped.filter { $0.workspaceID == shownWorkspace } }
    var activeStopped: StoppedTerminal? { panelStopped.first { $0.id == activeID } }

    /// The shown workspace's terminals and stopped entries in the panel (not editor tabs).
    var panelSessions: [TerminalSession] { visibleSessions.filter { !inEditor.contains($0.id) } }
    var panelStopped: [StoppedTerminal] { visibleStopped.filter { !inEditor.contains($0.id) } }

    func session(_ id: UUID) -> TerminalSession? { sessions.first { $0.id == id } }
    func stoppedEntry(_ id: UUID) -> StoppedTerminal? { stopped.first { $0.id == id } }

    /// Remembered terminals of a workspace, as stopped tabs; returns the IDs of those that were
    /// editor tabs (WorkspaceModel puts them back among its tabs).
    @discardableResult
    func restoreStopped(_ records: [WorkspaceState.TerminalRecord], in workspace: UUID) -> [UUID] {
        let added = records.map { StoppedTerminal(workspaceID: workspace, title: $0.title, directory: $0.directory, profileID: $0.profile) }
        stopped += added
        let editorIDs = zip(records, added).filter { $0.0.editor == true }.map(\.1.id)
        inEditor.formUnion(editorIDs)
        if activeByWorkspace[workspace] == nil {
            activeByWorkspace[workspace] = added.first { !inEditor.contains($0.id) }?.id
        }
        return editorIDs
    }

    // MARK: Editor tabs

    /// WorkspaceModel: an editor tab's terminal ended or was closed (its tab goes).
    @ObservationIgnored var onEditorTerminalRemoved: ((UUID) -> Void)?
    /// WorkspaceModel: a stopped editor tab was started; its tab shows the new terminal.
    @ObservationIgnored var onEditorTerminalReplaced: ((_ old: UUID, _ new: UUID) -> Void)?
    /// WorkspaceModel: a terminal in the editor took the keys (a click into it).
    @ObservationIgnored var onEditorTerminalFocus: ((TerminalSession) -> Void)?
    /// WorkspaceModel: whether the editor shows this terminal now (its active tab or a pane).
    @ObservationIgnored var isShownInEditor: ((UUID) -> Bool)?
    /// The terminal that last took the keys, in the editor or the panel (it may be gone since).
    @ObservationIgnored private(set) var lastFocusedID: UUID?

    /// The terminal (or stopped entry) becomes an editor tab: out of the panel's tabs and split;
    /// the panel shows another of its terminals.
    func moveToEditor(_ id: UUID) {
        guard !inEditor.contains(id) else { return }
        let workspace = session(id)?.workspaceID ?? stoppedEntry(id)?.workspaceID
        let siblings = panelItems(of: workspace)
        let position = siblings.firstIndex(of: id) ?? 0
        inEditor.insert(id)
        if endSplit(of: workspace, removing: id) { return }
        if let workspace, activeByWorkspace[workspace] == id {
            let rest = panelItems(of: workspace)
            activeByWorkspace[workspace] = rest.indices.contains(position) ? rest[position] : rest.last
        }
    }

    /// An editor tab's terminal goes back to the panel, as its active terminal.
    func moveToPanel(_ id: UUID) {
        guard inEditor.remove(id) != nil else { return }
        let workspace = session(id)?.workspaceID ?? stoppedEntry(id)?.workspaceID
        setActive(id, in: workspace)
    }

    /// The panel's terminals and stopped entries of a workspace, in tab order.
    private func panelItems(of workspace: UUID?) -> [UUID] {
        sessions(of: workspace).map(\.id).filter { !inEditor.contains($0) }
            + stopped.filter { $0.workspaceID == workspace && !inEditor.contains($0.id) }.map(\.id)
    }

    /// Starts a stopped terminal again in the same place: its panel tab or pane, or its editor
    /// tab. A shell in its folder (home if that is gone) unless `profile`, `command` and
    /// `directory` are given (Start <profile> There).
    @discardableResult
    func start(_ entry: StoppedTerminal, command: String? = nil, profile: TerminalProfile = .shell,
               in directory: URL? = nil) -> TerminalSession {
        stopped.removeAll { $0.id == entry.id }
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: entry.directory, isDirectory: &isDirectory) && isDirectory.boolValue
        let session = makeSession(in: entry.workspaceID,
                                  directory: directory?.path ?? (exists ? entry.directory : NSHomeDirectory()),
                                  command: command, profile: profile)
        if inEditor.remove(entry.id) != nil {
            inEditor.insert(session.id)
            onEditorTerminalReplaced?(entry.id, session.id)
        } else {
            // It starts in the pane that showed the stopped entry.
            splits[entry.workspaceID]?.replace(entry.id, with: session.id)
            setActive(session.id, in: entry.workspaceID)
        }
        watch()
        return session
    }

    func dismiss(_ entry: StoppedTerminal) {
        let rest = stopped.filter { $0.workspaceID == entry.workspaceID && $0.id != entry.id }
        stopped.removeAll { $0.id == entry.id }
        if inEditor.remove(entry.id) != nil {
            onEditorTerminalRemoved?(entry.id)
            return
        }
        if endSplit(of: entry.workspaceID, removing: entry.id) { return }
        if activeByWorkspace[entry.workspaceID] == entry.id {
            activeByWorkspace[entry.workspaceID] = sessions(of: entry.workspaceID).last { !inEditor.contains($0.id) }?.id
                ?? rest.first { !inEditor.contains($0.id) }?.id
        }
    }

    /// What to remember of a workspace's terminals at quit: running ones and still-stopped ones.
    func records(of workspace: UUID) -> [WorkspaceState.TerminalRecord] {
        // An agent is remembered by its profile's name: its live title can carry the task.
        sessions(of: workspace).map { session in
            session.profile.kind == .shell
                ? .init(title: session.title, directory: session.workingDirectory, editor: inEditor.contains(session.id))
                : .init(title: session.profile.isAgent ? session.profile.name : session.title,
                        directory: session.workingDirectory, profile: session.profile.id, editor: inEditor.contains(session.id))
        }
            + stopped.filter { $0.workspaceID == workspace }.map {
                .init(title: $0.title, directory: $0.directory, profile: $0.profileID, editor: inEditor.contains($0.id))
            }
    }

    /// The shown workspace's terminals, in order.
    var visibleSessions: [TerminalSession] { sessions(of: shownWorkspace) }

    func sessions(of workspace: UUID?) -> [TerminalSession] {
        sessions.filter { $0.workspaceID == workspace }
    }

    /// The shown workspace's active terminal.
    var activeID: TerminalSession.ID? {
        get { shownWorkspace.flatMap { activeByWorkspace[$0] } ?? (shownWorkspace == nil ? activeWithoutWorkspace : nil) }
        set { setActive(newValue, in: shownWorkspace) }
    }

    var active: TerminalSession? { visibleSessions.first { $0.id == activeID } }

    /// Shows a terminal in the focused pane, or focuses the pane that already shows it.
    private func setActive(_ id: TerminalSession.ID?, in workspace: UUID?) {
        guard let workspace else { activeWithoutWorkspace = id; return }
        splits[workspace]?.show(id)
        activeByWorkspace[workspace] = id
    }

    // MARK: Split panel (WORKTREE-SPEC stage 6)

    /// The shown workspace's split: the terminals side by side and the pane with the focus.
    var split: SplitPanes<UUID>? { shownWorkspace.flatMap { splits[$0] } }

    /// Whether the panel shows this terminal (or stopped entry): the active one, or the other pane's.
    func isShown(_ id: UUID) -> Bool {
        !inEditor.contains(id) && (id == activeID || split?.pane(showing: id) != nil)
    }

    /// Split Terminal: the active terminal and another of the shown workspace's side by side, the
    /// next tab or else a new shell in `directory`; the new pane takes the focus.
    func split(newShellIn directory: URL?) {
        guard let workspace = shownWorkspace, splits[workspace] == nil else { return }
        if activeID == nil {
            if let first = panelSessions.first?.id ?? panelStopped.first?.id {
                setActive(first, in: workspace)
            } else {
                newSession(in: directory)
            }
        }
        var split = SplitPanes.splitting(activeID, among: panelSessions.map(\.id) + panelStopped.map(\.id))
        if split.active == nil {
            let shell = newSession(in: directory)
            split = SplitPanes(first: split.first, second: shell.id, focused: .second)
        }
        splits[workspace] = split
        activeByWorkspace[workspace] = split.active
        focusActive()
    }

    /// Back to one terminal: closing `pane` (default: the one without the focus) keeps the other
    /// pane's terminal. Both keep running.
    func closeSplit(closing pane: SplitPane? = nil) {
        guard let workspace = shownWorkspace, let split = splits[workspace] else { return }
        splits[workspace] = nil
        activeByWorkspace[workspace] = split.remaining(closing: pane ?? split.focused.other)
        focusActive()
    }

    /// Clicking a pane (its terminal takes the keys) or Focus Other Pane.
    func focusPane(_ pane: SplitPane) {
        guard let workspace = shownWorkspace, var split = splits[workspace] else { return }
        if split.focused != pane {
            split.focus(pane)
            splits[workspace] = split
            activeByWorkspace[workspace] = split.active
        }
        focusActive()
    }

    /// A terminal took the keys (a click into it): the pane that shows it becomes the focused one.
    fileprivate func terminalDidTakeFocus(_ session: TerminalSession) {
        lastFocusedID = session.id
        if inEditor.contains(session.id) {
            onEditorTerminalFocus?(session)
            return
        }
        guard let workspace = session.workspaceID, var split = splits[workspace],
              let pane = split.pane(showing: session.id), pane != split.focused else { return }
        split.focus(pane)
        splits[workspace] = split
        activeByWorkspace[workspace] = session.id
        markViewed(session)
    }

    private func focusActive() {
        guard let session = active else { return }
        DispatchQueue.main.async { session.focus() }
        markViewed(session)
    }

    /// A shown terminal (or stopped entry) went away: the split ends and the other pane's stays
    /// active. False when no pane showed it.
    private func endSplit(of workspace: UUID?, removing id: UUID) -> Bool {
        guard let workspace, let split = splits[workspace], case .unsplit(let remaining) = split.removing(id) else { return false }
        splits[workspace] = nil
        guard let remaining else { return false }
        activeByWorkspace[workspace] = remaining
        return true
    }

    /// How terminals look (Settings ▸ Terminal); changes apply to running terminals.
    struct Appearance: Equatable {
        var skin = AppSkin.obsidianite
        var theme = ""
        var fontFamily = "SF Mono"
        var lineSpacing = Int(AppSettings.defaultTerminalLineSpacing)
        var cursorStyle = AppSettings.defaultTerminalCursorStyle
        var cursorBlink = true
    }
    @ObservationIgnored private var appearance = Appearance()

    func setAppearance(_ new: Appearance) {
        guard new != appearance else { return }
        appearance = new
        guard let controller = _controller else { return }
        controller.setTheme(Self.theme(for: new))
        controller.setTerminalConfiguration(Self.overrides(for: new))
    }

    /// The colours: a Ghostty theme by name, else the app's own. They go in the theme because the
    /// wrapper applies its theme on top of the base config, overriding colours set there.
    private static func theme(for appearance: Appearance) -> TerminalTheme {
        if !appearance.theme.isEmpty, let theme = GhosttyThemeCatalog.theme(named: appearance.theme) {
            return theme.toTerminalTheme()
        }
        // The macOS skin: Terminal.app-like system colours, light or dark with the system.
        if appearance.skin == .native, let light = GhosttyThemeCatalog.theme(named: "Apple System Colors Light"),
           let dark = GhosttyThemeCatalog.theme(named: "Apple System Colors") {
            return TerminalTheme(light: light.toTerminalConfiguration(), dark: dark.toTerminalConfiguration())
        }
        let colors = TerminalConfiguration { builder in
            builder.withBackground("#0f0e16")
            builder.withForeground("#bebebe")
            builder.withCursorColor("#0fb6d6")
            builder.withSelectionBackground("#263d92")
            builder.withSelectionForeground("#ffffff")
            for (index, color) in palette.enumerated() { builder.withPalette(index, color: color) }
        }
        return TerminalTheme(light: colors, dark: colors)
    }

    private static func overrides(for appearance: Appearance) -> TerminalConfiguration {
        TerminalConfiguration { builder in
            let family = appearance.fontFamily.trimmingCharacters(in: .whitespaces)
            builder.withFontFamily(family.isEmpty ? "SF Mono" : family)
            builder.withCursorStyle(TerminalCursorStyle(rawValue: appearance.cursorStyle) ?? .block)
            builder.withCursorStyleBlink(appearance.cursorBlink)
            if appearance.lineSpacing != 0 { builder.withCustom("adjust-cell-height", "\(appearance.lineSpacing)%") }
        }
    }

    /// One Ghostty app/config for all surfaces, created on first use so a hidden terminal panel
    /// costs nothing at launch.
    private var controller: TerminalController {
        if let _controller { return _controller }
        let controller = TerminalController(
            configSource: .generated(TerminalConfiguration(startingFrom: .default) { builder in
                builder.withFontSize(13)
                builder.withWindowPaddingX(10)
                builder.withWindowPaddingY(6)
                builder.withCustom("mouse-hide-while-typing", "true")
                // OSC 52 and similar: terminal programs must ask before touching the clipboard (PLAN §12).
                builder.withCustom("clipboard-read", "ask")
                builder.withCustom("clipboard-write", "ask")
                builder.withCustom("confirm-close-surface", "false") // the host confirms instead
            }.rendered),
            theme: Self.theme(for: appearance),
            terminalConfiguration: Self.overrides(for: appearance))
        if let issue = controller.lastConfigurationIssue {
            NSLog("%@ terminal config issue: %@", Branding.productName, issue)
        }
        _controller = controller
        return controller
    }

    /// ANSI colours derived from the app theme (Obsidianite palette, Dracula code colours).
    static let palette = [
        "#181620", "#f4569d", "#50fa7b", "#f9ea6b", "#7c9ecb", "#bb9af7", "#0fb6d6", "#bebebe",
        "#5e6565", "#ff79c6", "#69ff94", "#ffffa5", "#6bcafb", "#dcb9fc", "#3dd7fb", "#ffffff",
    ]

    /// Called when a terminal that is not on screen rings the bell or posts a notification
    /// (WorkspaceModel bounces the Dock icon; the text is never shown, it may be private).
    @ObservationIgnored var onAttention: ((TerminalSession) -> Void)?
    /// A program asks for the clipboard, or a paste looks unsafe: the user decides (WorkspaceModel asks).
    /// Requests the user allowed for that terminal's life are answered without asking.
    @ObservationIgnored var onClipboardRequest: ((TerminalSession, TerminalClipboardConfirmationRequest) -> Void)?
    /// Whether the terminal panel is on screen with the shown workspace's terminals (set by the panel).
    @ObservationIgnored var isPanelVisible = false
    @ObservationIgnored private var watchTimer: Timer?
    /// Where agents' hooks report to (`starslash agent-event`) and `starslash` sends commands
    /// from; started with the first terminal.
    @ObservationIgnored private var agentEvents: AppSocketServer?
    /// A command from `starslash` in one of the terminals (WorkspaceModel carries it out).
    /// `reply` must be called once.
    @ObservationIgnored var onCommand: ((TerminalSession, AppCommand, @escaping @Sendable (AppReply) -> Void) -> Void)?
    @ObservationIgnored private var watchTicks = 0

    /// Agent terminals that want attention, in every workspace (for the activity bar badge).
    var attentionCount: Int { sessions.filter { $0.activity == .wantsAttention }.count }

    /// Terminal font size in points (Settings size × app zoom); new sessions start at it.
    @ObservationIgnored private(set) var fontSize = Float(AppSettings.defaultTerminalFontSize)

    func setFontSize(_ points: Float) {
        let points = (points * 2).rounded() / 2
        guard points != fontSize else { return }
        fontSize = points
        for session in sessions { session.setFontSize(points) }
    }

    /// A new terminal in the shown workspace: the panel's active one, or (`inEditor`) one for an
    /// editor tab, which WorkspaceModel then shows.
    @discardableResult
    func newSession(in directory: URL?, command: String? = nil, profile: TerminalProfile = .shell,
                    inEditor editorTab: Bool = false) -> TerminalSession {
        let session = makeSession(in: shownWorkspace, directory: directory?.path ?? NSHomeDirectory(),
                                  command: command, profile: profile)
        if editorTab { inEditor.insert(session.id) } else { activeID = session.id }
        watch()
        return session
    }

    /// A new terminal session, added to `sessions`: with the socket `starslash` and agents'
    /// hooks reach the app on, attention and clipboard requests.
    private func makeSession(in workspace: UUID?, directory: String, command: String?, profile: TerminalProfile) -> TerminalSession {
        let bridge = agentEventServer().map { TerminalSession.Bridge(socket: $0.path, token: AgentBridge.newToken(), cli: Self.cliPath) }
        let session = TerminalSession(controller: controller, workspaceID: workspace, workingDirectory: directory,
                                      fontSize: fontSize, command: command, profile: profile, bridge: bridge) { [weak self] closed in
            self?.shellDidExit(closed)
        }
        if let bridge { agentEvents?.register(token: bridge.token, for: session.id) }
        session.onTakeFocus = { [weak self] session in self?.terminalDidTakeFocus(session) }
        session.onAttention = { [weak self, weak session] in
            guard let self, let session else { return }
            self.attention(from: session)
        }
        session.onClipboardRequest = { [weak self, weak session] request in
            guard let session, let ask = self?.onClipboardRequest else { return request.respond(allow: false) }
            if session.clipboardAllowed.contains(request.kind) { return request.respond(allow: true) }
            ask(session, request)
        }
        sessions.append(session)
        return session
    }

    /// An agent's bell or notification: noted unless the user is looking at that terminal.
    private func attention(from session: TerminalSession) {
        let shown = inEditor.contains(session.id) ? isShownInEditor?(session.id) == true : isPanelVisible && isShown(session.id)
        let onScreen = shown && session.workspaceID == shownWorkspace && NSApp.isActive
        guard !onScreen, session.activity != nil else { return }
        session.activity = session.activity?.applying(.attention)
        onAttention?(session)
    }

    /// The socket agents' hooks and `starslash` reach the app on, started once (nil if it cannot
    /// be: terminals then work as before, without reported states or commands).
    private func agentEventServer() -> AppSocketServer? {
        if let agentEvents { return agentEvents }
        AppSocketServer.removeStale()
        let server = AppSocketServer(path: AgentBridge.socketPath()) { [weak self] terminal, request, reply in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return reply(AppReply(failure: .failed, "\(Branding.productName) is quitting")) }
                    self.received(request, from: terminal, reply: reply)
                }
            }
        }
        do { try server.start() } catch { return nil }
        agentEvents = server
        return server
    }

    /// The `starslash` CLI of this app: StarSlash.app/Contents/Helpers, or next to a development build.
    static let cliPath: String? = {
        let bundle = Bundle.main.bundleURL
        if bundle.pathExtension == "app" {
            let helper = bundle.appendingPathComponent("Contents/Helpers/\(Branding.cliName)").path
            return FileManager.default.isExecutableFile(atPath: helper) ? helper : nil
        }
        // Not in a bundle (swift build): the CLI is built into the same folder.
        let sibling = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent(Branding.cliName).path
        return sibling.flatMap { FileManager.default.isExecutableFile(atPath: $0) ? $0 : nil }
    }()

    private func received(_ request: AppRequest, from terminal: UUID, reply: @escaping @Sendable (AppReply) -> Void) {
        if let state = request.state {
            received(state, for: terminal)
            return reply(AppReply())
        }
        guard let command = request.command, let session = sessions.first(where: { $0.id == terminal }) else {
            return reply(AppReply(failure: .unknownTerminal, "unknown terminal (it was closed)"))
        }
        guard let onCommand else { return reply(AppReply(failure: .refused, "commands are not available")) }
        onCommand(session, command, reply)
    }

    /// What an agent's hook reported. Kept apart from what is inferred and labelled as reported.
    private func received(_ report: AgentReport, for terminal: UUID) {
        guard let session = sessions.first(where: { $0.id == terminal }), session.activity != .exited else { return }
        if report == .ended {
            session.reported = nil
            if !session.profile.isAgent { session.activity = nil }
            return
        }
        session.reported = .init(state: report, at: Date())
        // An agent started by hand in a shell terminal is an agent too, from its first report.
        if session.activity == nil { session.activity = .running }
        if report.wantsAttention {
            attention(from: session)
        } else if session.activity == .wantsAttention {
            session.activity = .running  // It went on working: the earlier request was answered.
        }
    }

    /// The user looked at a terminal: its attention request is answered.
    func markViewed(_ session: TerminalSession) {
        session.activity = session.activity?.applying(.viewed)
    }

    /// Runs while any terminal exists, every half second.
    ///
    /// Ghostty hands over bells, notifications, titles and exits through its app mailbox, which
    /// empties only when the app is ticked. The terminal library ticks only while a surface is in
    /// a window and the app is active (checked 2026-12-09), so a terminal in a hidden workspace, or
    /// any terminal while another app is in front, reported nothing until it was shown again, and
    /// a full mailbox would stall its program's output. In those cases the tick is done here.
    /// Every fourth time, agent programs are checked (the tty's processes; a cheap sysctl).
    private func watch() {
        guard watchTimer == nil else { return }
        watchTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.watchTick() }
        }
    }

    private func watchTick() {
        guard !sessions.isEmpty, let controller = _controller else {
            watchTimer?.invalidate()
            watchTimer = nil
            return
        }
        if !NSApp.isActive || !sessions.contains(where: { $0.view?.window != nil }) {
            controller.tick()
        }
        watchTicks += 1
        if watchTicks % 4 == 0 {
            for session in sessions where session.profile.isAgent && session.activity != .exited {
                session.checkProgram()
            }
        }
    }

    /// The panel shows it (a panel terminal) and it takes the keys.
    func activate(_ session: TerminalSession) {
        if !inEditor.contains(session.id) { setActive(session.id, in: session.workspaceID) }
        session.focus()
    }

    /// Close one terminal, asking first if programs other than the shell are running in it.
    func close(_ session: TerminalSession) {
        let running = session.runningProgramNames()
        if !running.isEmpty {
            let alert = NSAlert()
            alert.messageText = "Close this terminal?"
            alert.informativeText = "These programs are still running and will be stopped: \(running.joined(separator: ", "))."
            alert.addButton(withTitle: "Close Terminal")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        remove(session)
    }

    /// Names of non-shell programs running in any terminal (for the quit confirmation).
    func runningProgramNames() -> [String] {
        sessions.flatMap { $0.runningProgramNames() }
    }

    /// Closes a workspace's terminals, asking once if programs other than shells run in them.
    /// False when the user cancelled (nothing is closed then).
    func closeAll(of workspace: UUID, confirming: Bool = true) -> Bool {
        let owned = sessions(of: workspace)
        let running = owned.flatMap { $0.runningProgramNames() }
        if confirming, !running.isEmpty {
            let alert = NSAlert()
            alert.messageText = "Close the workspace’s terminals?"
            alert.informativeText = "These programs are still running and will be stopped: \(Array(Set(running)).sorted().joined(separator: ", "))."
            alert.addButton(withTitle: "Close Terminals")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return false }
        }
        splits[workspace] = nil
        for session in owned { remove(session) }
        for entry in stopped where entry.workspaceID == workspace && inEditor.remove(entry.id) != nil {
            onEditorTerminalRemoved?(entry.id)
        }
        stopped.removeAll { $0.workspaceID == workspace }
        activeByWorkspace[workspace] = nil
        return true
    }

    func terminateAll() {
        for session in sessions { session.destroy() }
        agentEvents?.stop()
        sessions.removeAll()
        splits.removeAll()
        activeByWorkspace.removeAll()
        activeWithoutWorkspace = nil
        inEditor.removeAll()
    }

    private func shellDidExit(_ session: TerminalSession) {
        // The shell ended (exit / Ctrl-D): close its tab like VS Code and Ghostty do.
        remove(session)
    }

    private func remove(_ session: TerminalSession) {
        guard let index = sessions.firstIndex(where: { $0.id == session.id }) else { return }
        let siblings = sessions(of: session.workspaceID).filter { !inEditor.contains($0.id) }
        let position = siblings.firstIndex { $0.id == session.id } ?? 0
        let wasActive = (session.workspaceID.flatMap { activeByWorkspace[$0] } ?? activeWithoutWorkspace) == session.id
        if let token = session.bridge?.token { agentEvents?.unregister(token: token) }
        session.destroy()
        sessions.remove(at: index)
        if inEditor.remove(session.id) != nil {
            onEditorTerminalRemoved?(session.id)
            return
        }
        if endSplit(of: session.workspaceID, removing: session.id) { return }
        if wasActive {
            let rest = sessions(of: session.workspaceID).filter { !inEditor.contains($0.id) }
            setActive((rest.indices.contains(position) ? rest[position] : rest.last)?.id, in: session.workspaceID)
        }
    }
}

@MainActor
@Observable
final class TerminalSession: Identifiable {
    let id = UUID()
    /// The workspace it was opened in; it stays there.
    let workspaceID: UUID?
    let profile: TerminalProfile
    let startedAt = Date()
    /// For agent profiles: what can be inferred about the program (nil for other terminals).
    var activity: AgentActivity?
    /// What the agent's own hook last reported (`starslash agent-event`), and when.
    struct Reported: Equatable { let state: AgentReport; let at: Date }
    var reported: Reported?
    /// The socket, this terminal's token and the CLI, handed to its programs in the environment.
    struct Bridge { let socket: String; let token: String; let cli: String? }
    @ObservationIgnored let bridge: Bridge?

    /// The report to show: only while the program runs.
    var shownReport: Reported? { activity == .exited ? nil : reported }

    /// The state to show: a report while the program runs, else what is inferred.
    var statusLabel: String? {
        guard let activity else { return nil }
        return shownReport?.state.label ?? activity.label
    }

    /// For a tooltip: where the state comes from.
    var statusExplanation: String? {
        guard let activity else { return nil }
        if let reported = shownReport {
            let when = reported.at.formatted(.relative(presentation: .named))
            return "Reported by the agent’s own hook \(when) (Settings ▸ Agents). The app has not checked it."
        }
        return activity.explanation
    }
    @ObservationIgnored var onAttention: (() -> Void)?
    @ObservationIgnored var onClipboardRequest: ((TerminalClipboardConfirmationRequest) -> Void)?
    /// The terminal took the keys (a click into it).
    @ObservationIgnored var onTakeFocus: ((TerminalSession) -> Void)?
    /// Clipboard requests the user allowed for the rest of this terminal's life (never pastes).
    @ObservationIgnored var clipboardAllowed: Set<TerminalClipboardRequestKind> = []
    @ObservationIgnored private var programSeen = false
    private(set) var title: String
    private(set) var workingDirectory: String
    @ObservationIgnored private(set) var view: AppTerminalView?
    /// The panel container that may show the surface (TerminalSurfaceHost).
    @ObservationIgnored let claim = ViewClaim()
    @ObservationIgnored private let onShellExit: (TerminalSession) -> Void
    @ObservationIgnored private var delegateProxy: TerminalDelegateProxy?

    /// Process names that count as "just the shell" for close confirmation.
    private static let shellNames: Set<String> = ["login", "zsh", "-zsh", "bash", "-bash", "fish", "-fish", "sh"]

    init(controller: TerminalController, workspaceID: UUID?, workingDirectory: String, fontSize: Float,
         command: String? = nil, profile: TerminalProfile = .shell, bridge: Bridge? = nil,
         onShellExit: @escaping (TerminalSession) -> Void) {
        self.workspaceID = workspaceID
        self.bridge = bridge
        self.profile = profile
        self.activity = profile.isAgent ? .running : nil
        self.workingDirectory = workingDirectory
        self.title = profile.kind == .shell ? (workingDirectory as NSString).lastPathComponent : profile.name
        self.onShellExit = onShellExit

        var environment = ["COLORTERM": "truecolor", "STARSLASH_TERMINAL": "1"]
        if let bridge {
            environment[AgentBridge.socketVariable] = bridge.socket
            environment[AgentBridge.tokenVariable] = bridge.token
            environment[AgentBridge.terminalVariable] = id.uuidString
            environment[AgentBridge.workspaceVariable] = workspaceID?.uuidString
            environment[AgentBridge.cliVariable] = bridge.cli
        }
        let view = PanelTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 260))
        view.onFocus = { [weak self] in
            guard let self else { return }
            self.onTakeFocus?(self)
        }
        let proxy = TerminalDelegateProxy(session: self)
        delegateProxy = proxy
        view.delegate = proxy
        view.configuration = TerminalSurfaceOptions(
            backend: .exec,
            fontSize: fontSize,
            workingDirectory: workingDirectory,
            envVars: environment,
            command: command,
            // An agent's last screen stays readable after it exits; the tab closes on a key.
            waitAfterCommand: command != nil && profile.kind != .shell
        )
        view.controller = controller
        self.view = view
    }

    func setFontSize(_ points: Float) {
        view?.performBindingAction("set_font_size:\(points)")
    }

    func focus() {
        guard let view else { return }
        view.window?.makeFirstResponder(view)
    }

    /// For agents: whether the program still runs. Before it has been seen (login and the
    /// shell's exec take a moment), only a long absence counts as gone.
    func checkProgram() {
        let running = !runningProgramNames().isEmpty
        if running {
            programSeen = true
        } else if programSeen || Date().timeIntervalSince(startedAt) > 15 {
            activity = activity?.applying(.processGone)
        }
    }

    func runningProgramNames() -> [String] {
        let members = SessionReaper.members(ofTTY: view?.ttyName)
        let names = members.map(\.name).filter { !Self.shellNames.contains($0) }
        return Array(Set(names)).sorted()
    }

    /// Frees the Ghostty surface (hangs up the PTY), then reaps anything left on the tty: background
    /// jobs otherwise survive because Ghostty's hangup to setuid /usr/bin/login is refused.
    func destroy() {
        guard let view else { return }
        let members = SessionReaper.members(ofTTY: view.ttyName)
        view.controller = nil
        view.removeFromSuperview()
        self.view = nil
        SessionReaper.reap(members)
    }

    fileprivate func didChangeTitle(_ title: String) {
        // An agent keeps its profile's name in front; its own title follows.
        guard !title.isEmpty else { return }
        self.title = profile.isAgent && !title.localizedCaseInsensitiveContains(profile.name) ? "\(profile.name): \(title)" : title
    }
    fileprivate func didRequestAttention() { onAttention?() }
    fileprivate func didRequestClipboard(_ request: TerminalClipboardConfirmationRequest) {
        if let onClipboardRequest { onClipboardRequest(request) } else { request.respond(allow: false) }
    }
    fileprivate func didChangeDirectory(_ path: String) { workingDirectory = path }
    fileprivate func didClose() { onShellExit(self) }
}

/// The panel's terminal view: says when it takes the keys, so the split panel focuses its pane.
final class PanelTerminalView: AppTerminalView {
    var onFocus: (() -> Void)?

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { onFocus?() }
        return accepted
    }
}

/// Ghostty's delegate callbacks, forwarded to the session.
@MainActor
private final class TerminalDelegateProxy: NSObject,
    TerminalSurfaceCloseDelegate, TerminalSurfaceTitleDelegate, TerminalSurfacePwdDelegate,
    TerminalSurfaceBellDelegate, TerminalSurfaceDesktopNotificationDelegate,
    TerminalSurfaceClipboardConfirmationDelegate
{
    weak var session: TerminalSession?
    init(session: TerminalSession) { self.session = session }

    func terminalDidClose(processAlive: Bool) {
        // Defer: the surface is mid-callback; tearing it down synchronously is unsafe.
        DispatchQueue.main.async { [weak session] in
            MainActor.assumeIsolated { session?.didClose() }
        }
    }
    func terminalDidChangeTitle(_ title: String) { session?.didChangeTitle(title) }
    func terminalDidChangeWorkingDirectory(_ path: String) { session?.didChangeDirectory(path) }
    func terminalDidRingBell() {
        session?.didRequestAttention()
    }
    // The title and body are not kept or shown: they may quote private prompts or output.
    func terminalDidRequestDesktopNotification(title: String, body: String) { session?.didRequestAttention() }
    /// OSC 52 reads and writes (`clipboard-read/write = ask`) and pastes paste protection flags.
    /// Without this the library denies all of them, a paste the user started included.
    func terminalDidRequestClipboardConfirmation(_ request: TerminalClipboardConfirmationRequest) {
        guard let session else { return request.respond(allow: false) }
        session.didRequestClipboard(request)
    }
}
