import AppKit
import StarSlashCore
import SwiftUI

/// A name asked for in View ▸ Arrangements: Save Arrangement… (no arrangement yet) or Rename….
struct ArrangementNameRequest: Identifiable {
    let id = UUID()
    var arrangement: UUID?
    var name: String
}

// How the window is arranged (`WorkbenchNode` in core): the panes shown, moving them in arrange
// mode, and saved arrangements. One list for the app; each workspace keeps the arrangement it
// was last shown in (`WorkspaceState.Workspace.arrangement`).
extension WorkspaceModel {
    // MARK: Stored

    static func storedWorkbench() -> WorkbenchNode {
        if let layout: WorkbenchNode = storedJSON(forKey: "workbenchLayout") { return layout.normalized() }
        // Before arrangements the panel's place and each size were kept on their own.
        let defaults = UserDefaults.standard
        let right = defaults.string(forKey: "panelPosition") == PanelPosition.right.rawValue
        return .standard(panel: right ? .trailing : .bottom,
                         sidebarWidth: defaults.object(forKey: "sidebarWidth") as? Double,
                         panelSize: defaults.object(forKey: right ? "sidePanelWidth" : "bottomPanelHeight") as? Double,
                         previewFraction: defaults.object(forKey: "editorPreviewFraction") as? Double ?? 0.5)
    }

    /// The saved arrangements; the first time, the four layouts ⌘1–⌘4 always had, on the window
    /// as it is (the Agent one with its panel where Settings put it).
    static func storedArrangements() -> [NamedArrangement] {
        if let list: [NamedArrangement] = storedJSON(forKey: "arrangements") { return list }
        let agentBelow = UserDefaults.standard.string(forKey: "agentLayoutPanelPosition") == PanelPosition.bottom.rawValue
        return NamedArrangement.defaults(on: storedWorkbench(), agentPanel: agentBelow ? .bottom : .trailing)
    }

    /// Keeps the first list, so the defaults stay as they were made.
    func keepArrangements() {
        if UserDefaults.standard.data(forKey: "arrangements") == nil { Self.storeJSON(arrangements, forKey: "arrangements") }
    }

    static func storeJSON<T: Encodable>(_ value: T, forKey key: String) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        if let data = try? encoder.encode(value) { UserDefaults.standard.set(data, forKey: key) }
    }

    static func storedJSON<T: Decodable>(forKey key: String) -> T? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    // MARK: Shown panes

    /// The panes on screen: the editor always, the preview only beside a document; all four
    /// while arranging.
    var shownPanes: Set<WorkbenchPane> {
        if isArranging { return Set(WorkbenchPane.allCases) }
        var panes: Set<WorkbenchPane> = [.editor]
        if showSidebar { panes.insert(.sidebar) }
        if showPreview, activeSession != nil || editorSplit?.items.contains(where: { $0.documentID != nil }) == true {
            panes.insert(.preview)
        }
        if showBottomPanel { panes.insert(.panel) }
        return panes
    }

    func isShown(_ pane: WorkbenchPane) -> Bool {
        switch pane {
        case .sidebar: showSidebar
        case .editor: true
        case .preview: showPreview
        case .panel: showBottomPanel
        }
    }

    /// The window as it is now.
    var currentArrangement: WorkbenchArrangement {
        WorkbenchArrangement(layout: workbench, hidden: Set(WorkbenchPane.allCases.filter { !isShown($0) }),
                             sidebarView: sidebarMode.rawValue, panelView: bottomPanelTab.rawValue.lowercased())
    }

    /// Shows `arrangement`. A workspace's own, shown again (`restoring`), opens the terminal panel
    /// only when that starts no shell by itself (AGENTS.md invariant 5), and never at launch.
    func show(_ arrangement: WorkbenchArrangement, restoring: Bool = false, atLaunch: Bool = false) {
        workbench = arrangement.layout
        showSidebar = !arrangement.hidden.contains(.sidebar)
        showPreview = !arrangement.hidden.contains(.preview)
        if let mode = arrangement.sidebarView.flatMap(SidebarMode.init) { sidebarMode = mode }
        let tab = arrangement.panelView.flatMap { view in
            BottomPanelTab.allCases.first { $0.rawValue.lowercased() == view.lowercased() }
        } ?? bottomPanelTab
        var showsPanel = !arrangement.hidden.contains(.panel)
        if atLaunch {
            showsPanel = false
        } else if restoring, showsPanel, tab == .terminal, !(showBottomPanel && bottomPanelTab == .terminal),
                  terminals.panelSessions.isEmpty, terminals.panelStopped.isEmpty {
            // Opening the terminal panel with no terminal in it starts one.
            showsPanel = false
        }
        if showsPanel { bottomPanelTab = tab }
        showBottomPanel = showsPanel
    }

    // MARK: Saved arrangements

    /// ⌘1–⌘4 and View ▸ Arrangements.
    func apply(_ named: NamedArrangement) {
        if isArranging { arrangeHistory.append(currentArrangement) }
        withAnimation(.smooth(duration: 0.25)) { show(named.arrangement) }
    }

    /// The arrangement on ⌘`number` (1–4); a beep when the list is shorter.
    func applyArrangement(number: Int) {
        guard arrangements.indices.contains(number - 1) else { NSSound.beep(); return }
        apply(arrangements[number - 1])
    }

    /// Save Arrangement…: the window as it is, under `name`; one of that name is replaced.
    func saveArrangement(named name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { NSSound.beep(); return }
        if let index = arrangements.firstIndex(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) {
            arrangements[index].arrangement = currentArrangement
        } else {
            arrangements.append(NamedArrangement(name: name, arrangement: currentArrangement))
        }
        log("Saved the arrangement “\(name)”.")
    }

    /// Replaces a saved arrangement with the window as it is.
    func updateArrangement(_ id: UUID) {
        guard let index = arrangements.firstIndex(where: { $0.id == id }) else { return }
        arrangements[index].arrangement = currentArrangement
        log("Updated the arrangement “\(arrangements[index].name)”.")
    }

    func renameArrangement(_ id: UUID, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let index = arrangements.firstIndex(where: { $0.id == id }) else { NSSound.beep(); return }
        arrangements[index].name = name
    }

    func deleteArrangement(_ id: UUID) {
        arrangements.removeAll { $0.id == id }
    }

    func moveArrangements(from offsets: IndexSet, to destination: Int) {
        arrangements.move(fromOffsets: offsets, toOffset: destination)
    }

    /// Puts Writing, Research, Publishing and Agent back at the top (on the window as it is),
    /// replacing those of the same name; other saved arrangements stay after them.
    func restoreDefaultArrangements() {
        let defaults = NamedArrangement.defaults(on: workbench)
        let names = Set(defaults.map { $0.name.lowercased() })
        arrangements = defaults + arrangements.filter { !names.contains($0.name.lowercased()) }
    }

    /// The saved arrangement the window shows now, if any (sizes aside).
    var matchingArrangement: NamedArrangement? {
        let current = currentArrangement
        return arrangements.first { saved in
            saved.arrangement.hidden == current.hidden && saved.arrangement.layout.panes == current.layout.panes
                && saved.arrangement.layout.edge(of: .panel) == current.layout.edge(of: .panel)
                && (current.hidden.contains(.sidebar) || saved.arrangement.sidebarView == current.sidebarView)
        }
    }

    // MARK: The panel's place

    /// Below the editor, or beside it (on either side).
    var panelPosition: PanelPosition {
        get { workbench.edge(of: .panel)?.axis == .horizontal ? .right : .bottom }
        set { movePanel(to: newValue) }
    }

    /// Puts the panel below or beside the editor and preview, at the size it last had there.
    func movePanel(to position: PanelPosition) {
        guard position != panelPosition else { return }
        rememberPanelSize()
        let edge: WorkbenchEdge = position == .right ? .trailing : .bottom
        workbench = workbench.docking(.panel, beside: .group(.editor, without: .sidebar), at: edge,
                                      fixedSize: Double(position == .right ? sidePanelWidth : bottomPanelHeight))
    }

    /// View ▸ Move Panel Right/Bottom (⌥⌘J). Terminals keep running: only their views move.
    func togglePanelPosition() {
        panelPosition = panelPosition == .bottom ? .right : .bottom
        showBottomPanel = true
    }

    private func rememberPanelSize() {
        guard let kept = workbench.keptSize(of: .panel) else { return }
        if kept.axis == .horizontal { sidePanelWidth = kept.size } else { bottomPanelHeight = kept.size }
    }

    /// The size `pane` had along `axis`, for putting it somewhere new.
    private func rememberedSize(of pane: WorkbenchPane, along axis: WorkbenchAxis) -> Double? {
        if let kept = workbench.keptSize(of: pane), kept.axis == axis { return kept.size }
        guard pane == .panel else { return nil }
        return Double(axis == .horizontal ? sidePanelWidth : bottomPanelHeight)
    }

    // MARK: Arrange mode

    /// View ▸ Arrange Workspace (⌃⌘A): the panes become cards that can be dragged, again: done.
    func toggleArranging() {
        if isArranging { endArranging() } else { beginArranging() }
    }

    func beginArranging() {
        guard !isArranging else { return }
        palette = nil
        arrangeHistory = []
        withAnimation(.smooth(duration: 0.2)) { isArranging = true }
    }

    func endArranging() {
        guard isArranging else { return }
        withAnimation(.smooth(duration: 0.2)) { isArranging = false }
        arrangeHistory = []
        persistOpenDocuments()
        focusFocusedPane()
    }

    /// A change made in arrange mode, which Undo takes back.
    func arrange(_ change: () -> Void) {
        let before = currentArrangement
        withAnimation(.smooth(duration: 0.3)) { change() }
        if isArranging, currentArrangement != before { arrangeHistory.append(before) }
    }

    func undoArrangement() {
        guard let last = arrangeHistory.popLast() else { NSSound.beep(); return }
        withAnimation(.smooth(duration: 0.3)) { show(last) }
    }

    /// The arrangement after dropping `pane` (where arrange mode shows it would land).
    func arrangedLayout(moving pane: WorkbenchPane, _ drop: WorkbenchDrop) -> WorkbenchNode {
        var size: Double?
        if case .dock(_, let edge) = drop { size = rememberedSize(of: pane, along: edge.axis) }
        return workbench.applying(drop, moving: pane, fixedSize: size)
    }

    /// Drops `pane` in arrange mode.
    func drop(_ pane: WorkbenchPane, _ drop: WorkbenchDrop) {
        let layout = arrangedLayout(moving: pane, drop)
        if pane == .panel { rememberPanelSize() }
        arrange { workbench = layout }
    }

    /// Shows or hides a pane in arrange mode (the editor always shows).
    func setShown(_ pane: WorkbenchPane, _ shown: Bool) {
        arrange {
            switch pane {
            case .sidebar: showSidebar = shown
            case .editor: break
            case .preview: showPreview = shown
            case .panel: showBottomPanel = shown
            }
        }
    }
}

extension WorkspaceModel.SidebarMode {
    var title: String {
        switch self {
        case .explorer: "Explorer"
        case .search: "Search"
        case .outline: "Outline"
        case .sourceControl: "Source Control"
        case .previewStyle: "Preview Style"
        case .export: "Export"
        case .snippets: "Snippets"
        case .terminals: "Terminals"
        }
    }
}
