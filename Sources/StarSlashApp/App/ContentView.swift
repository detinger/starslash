import AppKit
import StarSlashCore
import SwiftUI

struct ContentView: View {
    @Environment(WorkspaceModel.self) private var model
    /// macOS skin: the title bar's height, which the workbench reaches up under.
    @State private var titleBar: CGFloat = 52
    /// macOS skin: where the toolbar's buttons are, which the title keeps clear of.
    @State private var toolbarEdges = ToolbarEdges()

    var body: some View {
        @Bindable var model = model
        Group {
            if Workbench.native {
                // Up under the title bar, which has no bar: the workbench puts the title, the
                // sidebar and the status bar itself.
                ZStack {
                    // Laid out below the title bar: where it is in the window is the bar's height.
                    Color.clear
                        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { titleBar = $0 }
                    WorkbenchView(titleBar: titleBar, toolbar: toolbarEdges)
                        .ignoresSafeArea(.container, edges: .top)
                }
                .background(WindowDocumentEdited(isEdited: model.activeSession?.isDirty == true))
            } else {
                VStack(spacing: 0) {
                    WorkbenchView()
                        .padding(.horizontal, Workbench.gap)
                        .padding(.top, 2)
                    StatusBar()
                }
            }
        }
        .background(Workbench.native ? Color.themeBackground : Color.themeWindow)
        .overlay(alignment: .top) {
            if let request = model.palette {
                PaletteView(initialText: request.text).id(request.id)
            }
        }
        // No title text: Obsidianite's tabs and breadcrumb already name the document; the macOS
        // skin draws its own title beside the sidebar (WindowTitle).
        .navigationTitle("")
        .workbenchToolbar(model, edges: $toolbarEdges)
        .alert(item: $model.alert) { item in
            Alert(title: Text(item.title), message: Text(item.message))
        }
        .alert(model.newItemRequest?.isFolder == true ? "New Folder"
               : model.newItemRequest?.template.map { "New File from “\($0.name)”" } ?? "New File",
               isPresented: Binding(get: { model.newItemRequest != nil }, set: { if !$0 { model.newItemRequest = nil } })) {
            TextField("Name", text: Binding(get: { model.newItemRequest?.name ?? "" }, set: { model.newItemRequest?.name = $0 }))
            Button("Create") { if let request = model.newItemRequest { model.createItem(request) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            if let folder = model.newItemRequest?.folder { Text("In “\(folder.lastPathComponent)”") }
        }
        .alert(model.arrangementNameRequest?.arrangement == nil ? "Save Arrangement" : "Rename Arrangement",
               isPresented: Binding(get: { model.arrangementNameRequest != nil },
                                    set: { if !$0 { model.arrangementNameRequest = nil } })) {
            TextField("Name", text: Binding(get: { model.arrangementNameRequest?.name ?? "" },
                                            set: { model.arrangementNameRequest?.name = $0 }))
            Button("Save") {
                guard let request = model.arrangementNameRequest else { return }
                if let id = request.arrangement {
                    model.renameArrangement(id, to: request.name)
                } else {
                    model.saveArrangement(named: request.name)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            if model.arrangementNameRequest?.arrangement == nil {
                Text("The window as it is now: where each pane is, its size, and which show. One with the same name is replaced.")
            }
        }
        .sheet(item: $model.newWorktreeRequest) { request in
            NewWorktreeSheet(request: request).environment(model)
        }
        .sheet(item: $model.mergeRequest) { request in
            MergeSheet(request: request).environment(model)
        }
        .sheet(item: $model.branchRequest) { request in
            BranchSheet(request: request).environment(model)
        }
        .sheet(item: $model.historyRequest) { request in
            HistorySheet(request: request).environment(model)
        }
        .sheet(item: $model.snippetDraft) { draft in
            SnippetEditorSheet(draft: draft).environment(model)
        }
        .sheet(item: $model.localHistorySession) { session in
            LocalHistorySheet(session: session)
        }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            for provider in providers {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in WorkspaceModel.shared.open([url]) }
                }
            }
            return true
        }
    }
}

/// The editor card: tabs, then the active tab (a document's editor, a viewer or a terminal), or
/// the two panes of the split editor. The preview is a pane of its own (`PreviewPane`).
struct EditorArea: View {
    @Environment(WorkspaceModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            // The macOS skin shows tabs from the second on, as Safari and Finder do: the title
            // names the one document.
            if model.tabs.count > (Workbench.native ? 1 : 0) { TabBar() }
            if let split = model.editorSplit {
                ResizableSplit(fraction: $model.splitPanesFraction, minLeading: 220, minTrailing: 220,
                               label: "Editor panes") {
                    EditorPane(pane: .first, tab: split[.first], isFocused: split.focused == .first)
                } trailing: {
                    EditorPane(pane: .second, tab: split[.second], isFocused: split.focused == .second)
                }
            } else if let session = model.activeSession {
                // The macOS skin's title row names the folder instead.
                if !Workbench.native { Breadcrumb(url: session.url) }
                DocumentBanner(session: session)
                EditorView(session: session, registry: model.editors)
            } else if let file = model.activeViewer {
                if !Workbench.native { Breadcrumb(url: file.url) }
                FileViewerView(file: file).id(file.id)
            } else if model.activeTab == .settings {
                SettingsPage()
            } else if let id = model.activeTab?.terminalID {
                TerminalTabContent(id: id)
            } else {
                EmptyEditor()
            }
        }
    }
}

/// The preview card: the active document's preview (one web view, wherever the pane is).
struct PreviewPane: View {
    @Environment(WorkspaceModel.self) private var model

    var body: some View {
        PreviewView(controller: model.preview)
            .overlay(alignment: .top) {
                if let session = model.activeSession { PreviewModeLabel(session: session) }
            }
            // The web view would cover the card's outline (the macOS skin's panes have none).
            .padding(Workbench.native ? 0 : 1)
    }
}

/// Says when the preview is not the live CommonMark preview: Pandoc is rendering, or shows its
/// rendering of the document (until the next edit).
private struct PreviewModeLabel: View {
    @Environment(WorkspaceModel.self) private var model
    let session: DocumentSession

    var body: some View {
        if model.isRenderingWithPandoc || model.preview.pandocSessionID == session.id {
            HStack(spacing: 8) {
                if model.isRenderingWithPandoc {
                    ProgressView().controlSize(.small)
                    Text("Rendering with Pandoc…")
                } else {
                    Text("Pandoc rendering · edit to return to the live preview")
                    Button { model.preview.showLivePreview() } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.borderless)
                        .help("Back to the live preview")
                }
            }
            .font(model.settings.font(11))
            .foregroundStyle(Color.themeText)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(.regularMaterial, in: Capsule())
            .padding(.top, 8)
        }
    }
}

/// Folder path of the active document (or viewer's file) relative to its workspace root, as in Obsidian.
struct Breadcrumb: View {
    @Environment(WorkspaceModel.self) private var model
    let url: URL

    var body: some View {
        HStack(spacing: 6) {
            ForEach(Array(segments.enumerated()), id: \.offset) { index, segment in
                if index > 0 { Text("/").foregroundStyle(.tertiary) }
                Text(segment).foregroundStyle(index == segments.count - 1 ? Color.themeText : .secondary)
            }
            Spacer()
        }
        .font(model.settings.font(12))
        .lineLimit(1)
        .padding(.horizontal, 16)
        .frame(height: 30 * model.settings.zoom)
    }

    private var segments: [String] { Self.segments(of: url, roots: model.roots) }

    /// The file's path from its workspace root (the root's name first), or its folder and name.
    static func segments(of url: URL, roots: [URL]) -> [String] {
        let path = url.standardizedFileURL.path
        if let root = roots.first(where: { path.hasPrefix($0.standardizedFileURL.path + "/") }) {
            let relative = path.dropFirst(root.standardizedFileURL.path.count + 1)
            return [root.lastPathComponent] + relative.split(separator: "/").map(String.init)
        }
        return [url.deletingLastPathComponent().lastPathComponent, url.lastPathComponent]
    }
}

/// One pane of the split editor: its document's path or its terminal's title (a click focuses
/// the pane; the focused one is underlined in the accent colour), then the document's banner and
/// editor, or the terminal. A tab shows in one pane at most: a document has one editor, on its one
/// buffer, and a terminal one surface.
private struct EditorPane: View {
    @Environment(WorkspaceModel.self) private var model
    let pane: SplitPane
    let tab: EditorTab?
    let isFocused: Bool

    private var session: DocumentSession? { tab?.documentID.flatMap { id in model.sessions.first { $0.id == id } } }
    private var file: ViewerFile? { tab?.viewerID.flatMap(model.viewer) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                if let session {
                    Breadcrumb(url: session.url)
                } else if let file {
                    Breadcrumb(url: file.url)
                } else if tab == .settings {
                    Text("Settings").font(model.settings.font(12)).padding(.horizontal, 16)
                    Spacer()
                } else if let id = tab?.terminalID {
                    TerminalTabTitle(id: id)
                        .font(model.settings.font(12))
                        .padding(.horizontal, 16)
                    Spacer()
                } else {
                    Text("Empty").foregroundStyle(.secondary).font(model.settings.font(12)).padding(.horizontal, 16)
                    Spacer()
                }
                Button { model.closeEditorSplit(closing: pane) } label: {
                    Image(systemName: "xmark").font(model.settings.font(9, weight: .bold))
                }
                .buttonStyle(.borderless)
                .foregroundStyle(Color.themeIcon)
                .help("Close this pane; its document stays open as a tab")
                .padding(.trailing, 12)
            }
            .frame(height: 30 * model.settings.zoom)
            .opacity(isFocused ? 1 : 0.6)
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(isFocused ? Color.themeAccent : Color.themePaneBorder.opacity(Workbench.native ? 0.6 : 1))
                    .frame(height: isFocused ? 2 : 1)
            }
            .contentShape(Rectangle())
            .onTapGesture { model.focusEditorPane(pane) }
            if let session {
                DocumentBanner(session: session)
                EditorView(session: session, registry: model.editors, takesFocus: isFocused)
            } else if let file {
                FileViewerView(file: file).id(file.id)
                    .simultaneousGesture(TapGesture().onEnded { if !isFocused { model.focusEditorPane(pane) } })
            } else if tab == .settings {
                SettingsPage()
                    .simultaneousGesture(TapGesture().onEnded { if !isFocused { model.focusEditorPane(pane) } })
            } else if let id = tab?.terminalID {
                TerminalTabContent(id: id, takesFocus: isFocused)
                    .simultaneousGesture(TapGesture().onEnded { if !isFocused { model.focusEditorPane(pane) } })
            } else {
                VStack(spacing: 6) {
                    Text("No document in this pane").foregroundStyle(.secondary)
                    Text("Choose a tab or open a file (\(model.keys.symbols("go.file") ?? "Go to File")) to show it here.")
                        .foregroundStyle(.tertiary)
                }
                .font(model.settings.font(12))
                .multilineTextAlignment(.center)
                .padding(20)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .onTapGesture { model.focusEditorPane(pane) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(pane == .first ? "Left" : "Right") editor pane\(isFocused ? ", focused" : "")")
    }
}

/// With no document open the editor card stays empty.
private struct EmptyEditor: View {
    var body: some View {
        Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct TabBar: View {
    @Environment(WorkspaceModel.self) private var model

    var body: some View {
        let sessions = model.sessions
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 0) {
                ForEach(model.tabs, id: \.self) { tab in
                    let isActive = tab == model.activeTab, isInOtherPane = model.editorSplit?.other == tab
                    switch tab {
                    case .document(let id):
                        if let session = sessions.first(where: { $0.id == id }) {
                            TabItem(session: session, isActive: isActive, isInOtherPane: isInOtherPane)
                        }
                    case .terminal(let id):
                        TerminalTabItem(id: id, isActive: isActive, isInOtherPane: isInOtherPane)
                    case .viewer(let id):
                        if let file = model.viewer(id) {
                            ViewerTabItem(file: file, isActive: isActive, isInOtherPane: isInOtherPane)
                        }
                    case .settings:
                        SettingsTabItem(isActive: isActive, isInOtherPane: isInOtherPane)
                    }
                }
            }
        }
        .padding(.horizontal, Workbench.native ? 6 : 0)
        .frame(height: Workbench.tabBarHeight * model.settings.zoom)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.themePaneBorder.opacity(Workbench.native ? 0.6 : 1)).frame(height: 1) }
    }
}

private struct TabItem: View {
    @Environment(WorkspaceModel.self) private var model
    let session: DocumentSession
    let isActive: Bool
    /// Shown in the split editor's pane without the focus.
    var isInOtherPane = false

    var body: some View {
        TabChrome(
            title: session.displayName,
            icon: nil,
            isActive: isActive,
            isVisible: isInOtherPane,
            isDirty: session.isDirty,
            warning: session.availability == .externalConflict || session.availability == .missingOnDisk,
            help: session.url.path + (isInOtherPane ? " · shown in the other pane" : ""),
            onSelect: { model.activate(session) },
            onClose: { model.close(session) }
        )
        .contextMenu {
            Button("Open to the Side") { model.openToTheSide(session) }
                .disabled(model.editorSplit.map { $0.pane(showing: .document(session.id)) != nil } ?? isActive)
            Divider()
            Button("Close Tab") { model.close(session) }
            Button("Close Other Tabs") { model.closeOthers(than: session) }
                .disabled(model.sessions.count < 2 && model.workspaceViewers.isEmpty)
            Button("Close Tabs to the Right") { model.closeTabs(rightOf: session) }
                .disabled(model.tabs(rightOf: session).isEmpty)
            Button("Close Saved Tabs") { model.closeSavedTabs() }
            Button("Close All Tabs") { model.closeAllTabs() }
            Divider()
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(session.url.path, forType: .string)
            }
            Button("Copy Relative Link") {
                // A Markdown link to this file from the active document, ready to paste.
                let from = model.activeSession?.url.deletingLastPathComponent() ?? session.url.deletingLastPathComponent()
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(MarkdownLinks.link(to: session.url, from: from), forType: .string)
            }
            .disabled(model.activeSession?.id == session.id)
            Button(model.isFavorite(session.url) ? "Remove from Favorites" : "Add to Favorites") { model.toggleFavorite(session.url) }
            Button("Reveal in Explorer") {
                model.showInExplorer(session.url)
                model.sidebarMode = .explorer
                model.showSidebar = true
            }
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([session.url]) }
        }
    }
}

/// The Settings tab (one for the app).
private struct SettingsTabItem: View {
    @Environment(WorkspaceModel.self) private var model
    let isActive: Bool
    var isInOtherPane = false

    var body: some View {
        TabChrome(
            title: "Settings",
            icon: "gearshape",
            isActive: isActive,
            isVisible: isInOtherPane,
            isDirty: false,
            help: "Settings (⌘,)" + (isInOtherPane ? " · shown in the other pane" : ""),
            onSelect: { model.activate(.settings) },
            onClose: { model.closeSettingsTab() }
        )
        .contextMenu {
            Button("Open to the Side") { model.openToTheSide(.settings) }
                .disabled(model.editorSplit.map { $0.pane(showing: .settings) != nil } ?? isActive)
            Button("Open \(SettingsFile.fileName)") { model.openSettingsFile() }
            Divider()
            Button("Close Tab") { model.closeSettingsTab() }
        }
    }
}

/// A viewer's tab: the file's name and kind, and what can be done with it.
private struct ViewerTabItem: View {
    @Environment(WorkspaceModel.self) private var model
    let file: ViewerFile
    let isActive: Bool
    var isInOtherPane = false

    var body: some View {
        TabChrome(
            title: file.displayName,
            icon: file.symbol,
            isActive: isActive,
            isVisible: isInOtherPane,
            isDirty: false,
            help: file.url.path + (isInOtherPane ? " · shown in the other pane" : ""),
            onSelect: { model.activate(.viewer(file.id)) },
            onClose: { model.closeViewer(file.id) }
        )
        .frame(maxWidth: 260)
        .contextMenu {
            Button("Open to the Side") { model.openToTheSide(.viewer(file.id)) }
                .disabled(model.editorSplit.map { $0.pane(showing: .viewer(file.id)) != nil } ?? isActive)
            Button("Open With Default App") { NSWorkspace.shared.open(file.url) }
            Divider()
            Button("Close Tab") { model.closeViewer(file.id) }
            Divider()
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(file.url.path, forType: .string)
            }
            Button("Copy Relative Link") {
                // A Markdown link (`![](…)` for an image) from the document beside it.
                guard let from = model.contextDocument?.url.deletingLastPathComponent() else { return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(MarkdownLinks.link(to: file.url, from: from), forType: .string)
            }
            .disabled(model.contextDocument == nil)
            Button("Reveal in Explorer") {
                model.showInExplorer(file.url)
                model.sidebarMode = .explorer
                model.showSidebar = true
            }
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file.url]) }
        }
    }
}

/// A terminal's editor tab: its title (or the stopped entry's), an activity dot for agents, and
/// what it can do: show beside, go back to the panel, close (which ends its programs).
private struct TerminalTabItem: View {
    @Environment(WorkspaceModel.self) private var model
    let id: UUID
    let isActive: Bool
    var isInOtherPane = false

    var body: some View {
        let terminals = model.terminals
        let session = terminals.session(id), entry = terminals.stoppedEntry(id)
        TabChrome(
            title: session.map { Self.shortTitle($0.title) } ?? entry?.displayTitle ?? "Terminal",
            icon: entry != nil ? "stop.circle" : session?.profile.isAgent == true ? "sparkles" : "terminal",
            isActive: isActive,
            isVisible: isInOtherPane,
            isDirty: false,
            warning: session?.activity == .wantsAttention,
            help: (session?.workingDirectory ?? entry.map { "Stopped: \($0.directory)" } ?? "")
                + (isInOtherPane ? " · shown in the other pane" : ""),
            onSelect: { model.activate(.terminal(id)) },
            onClose: { model.closeTerminalTab(id) }
        )
        .frame(maxWidth: 260)
        .contextMenu {
            Button("Open to the Side") { model.openToTheSide(.terminal(id)) }
                .disabled(model.editorSplit.map { $0.pane(showing: .terminal(id)) != nil } ?? isActive)
            Button("Move to Panel") { model.moveTerminalToPanel(id) }
            Divider()
            Button(session == nil ? "Close" : "Close Terminal") { model.closeTerminalTab(id) }
        }
    }
}

extension TerminalTabItem {
    /// A shell's title is its folder's path: its last folder is enough for a tab (the whole path
    /// is in the tab's help and the pane's header).
    static func shortTitle(_ title: String) -> String {
        title.hasPrefix("/") || title.hasPrefix("~") ? (title as NSString).lastPathComponent : title
    }
}

/// A terminal tab's title in its split pane's header.
private struct TerminalTabTitle: View {
    @Environment(WorkspaceModel.self) private var model
    let id: UUID

    var body: some View {
        let terminals = model.terminals
        HStack(spacing: 6) {
            Image(systemName: terminals.session(id)?.profile.isAgent == true ? "sparkles" : "terminal")
                .foregroundStyle(Color.themeIcon)
            Text(terminals.session(id)?.title ?? terminals.stoppedEntry(id)?.displayTitle ?? "Terminal")
                .foregroundStyle(Color.themeText)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }
}

/// A terminal tab's content: its running terminal, or the stopped entry's placeholder.
private struct TerminalTabContent: View {
    @Environment(WorkspaceModel.self) private var model
    let id: UUID
    /// Whether a newly shown terminal takes the keys (false for the split editor's other pane).
    var takesFocus = true

    var body: some View {
        if let session = model.terminals.session(id) {
            TerminalSurfaceHost(session: session, takesFocus: takesFocus)
        } else if let entry = model.terminals.stoppedEntry(id) {
            StoppedTerminalView(entry: entry)
        } else {
            Color.themeBackground
        }
    }
}

/// One tab, VS Code style: flat, the active one raised with an accent line along its bottom.
private struct TabChrome: View {
    @Environment(WorkspaceModel.self) private var model
    let title: String
    let icon: String?
    let isActive: Bool
    /// On screen without being the active tab (the split editor's other pane).
    var isVisible = false
    let isDirty: Bool
    var warning = false
    let help: String
    let onSelect: () -> Void
    let onClose: () -> Void
    @State private var hovering = false

    var body: some View {
        let closeWidth = 14 * model.settings.zoom
        HStack(spacing: 6) {
            if let icon {
                Image(systemName: icon).foregroundStyle(isActive ? Color.themeAccent : Color.themeIcon)
            }
            Text(title).lineLimit(1)
                .foregroundStyle(isActive || isVisible ? Color.themeText : Color.themeSidebarText.opacity(0.7))
            if warning {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
        }
        .font(model.settings.font(13))
        .padding(.leading, 12)
        .padding(.trailing, 12 + closeWidth + 6)
        .frame(maxHeight: .infinity)
        .frame(minWidth: 120, alignment: .leading)
        // At the tab's right edge however short the title (a tab is at least 120 pt wide).
        .overlay(alignment: .trailing) {
            ZStack {
                if isDirty && !hovering {
                    Circle().frame(width: 7, height: 7).foregroundStyle(Color.themeIcon)
                } else {
                    Button(action: onClose) { Image(systemName: "xmark").font(model.settings.font(9, weight: .bold)) }
                        .buttonStyle(.borderless)
                        .foregroundStyle(Color.themeIcon)
                        .opacity(hovering || isActive ? 1 : 0)
                        .accessibilityLabel("Close \(title)")
                }
            }
            .frame(width: closeWidth)
            .padding(.trailing, 12)
        }
        .modifier(TabBackground(isActive: isActive, isVisible: isVisible, hovering: hovering))
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title)\(isDirty ? ", edited" : "")\(isVisible ? ", in the other pane" : "")")
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}

/// A tab's background. Obsidianite: flat, the active one raised with an accent line along its
/// bottom. macOS: the active tab is a glass capsule, as in Safari and Finder. A tab on screen in
/// the split editor's other pane gets a faint version of the same mark.
private struct TabBackground: ViewModifier {
    let isActive: Bool
    var isVisible = false
    let hovering: Bool

    func body(content: Content) -> some View {
        if AppTheme.skin == .native {
            content
                .background {
                    if isActive {
                        Color.clear.glassPanel(cornerRadius: 9, tint: Color.themeAccent.opacity(0.14))
                            .padding(.vertical, 4).padding(.horizontal, 2)
                    } else if isVisible {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(Color.themeAccent.opacity(0.35), lineWidth: 1)
                            .padding(.vertical, 4).padding(.horizontal, 2)
                    } else if hovering {
                        RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.themeHover)
                            .padding(.vertical, 4).padding(.horizontal, 2)
                    }
                }
        } else {
            content
                .background(isActive ? Color.themeActiveTab : (hovering ? Color.themeHover : Color.clear))
                .overlay(alignment: .bottom) {
                    if isActive {
                        Rectangle().fill(Color.themeAccent).frame(height: 2)
                    } else if isVisible {
                        Rectangle().fill(Color.themeAccent.opacity(0.4)).frame(height: 2)
                    }
                }
                .overlay(alignment: .trailing) { Rectangle().fill(Color.themePaneBorder).frame(width: 1) }
        }
    }
}

/// Shown when the disk and the editor disagree. Both versions are always retained.
private struct DocumentBanner: View {
    @Environment(WorkspaceModel.self) private var model
    let session: DocumentSession

    var body: some View {
        switch session.availability {
        case .externalConflict:
            banner(
                icon: "exclamationmark.triangle.fill",
                text: "“\(session.displayName)” changed on disk while you had unsaved edits. Both versions are kept; choose which one continues.",
                tint: .orange
            ) {
                Button("Compare…") { compare() }
                Button("Use Disk Version") { session.resolveConflictUsingDisk() }
                    .help("Load the disk version. Your text is kept in the local recovery store.")
                Button("Keep My Version") { session.resolveConflictKeepingLocal() }
                    .help("Keep your text; the next save replaces the disk version, which stays in the recovery store.")
            }
        case .missingOnDisk:
            banner(
                icon: "questionmark.folder.fill",
                text: "“\(session.displayName)” was moved or deleted on disk. Your text is still here; saving recreates it at its original location.",
                tint: .orange
            ) {
                Button("Save Here Again") { model.saveActive() }
                Button("Save a Copy As…") { saveCopy() }
            }
        case .error(let message):
            banner(icon: "xmark.octagon.fill", text: message, tint: .red) { EmptyView() }
        case .ready, .saving:
            EmptyView()
        }
    }

    private func banner(icon: String, text: String, tint: Color, @ViewBuilder actions: () -> some View) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(tint)
            Text(text).fixedSize(horizontal: false, vertical: true)
            Spacer()
            actions()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(tint.opacity(0.12))
        .overlay(alignment: .bottom) { Divider() }
    }

    /// Opens both versions in FileMerge when available (Xcode tools), else reveals them in Finder.
    private func compare() {
        guard let external = session.externalText else { return }
        do {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("\(Branding.supportDirectoryName)-compare-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let mine = dir.appendingPathComponent("Mine – \(session.displayName)")
            let disk = dir.appendingPathComponent("Disk – \(session.displayName)")
            try Data(session.text.utf8).write(to: mine)
            try Data(external.utf8).write(to: disk)
            if let opendiff = ExecutableLocator.find("opendiff") {
                Task { _ = try? await ProcessRunner.run(executable: opendiff, arguments: [disk.path, mine.path]) }
            } else {
                NSWorkspace.shared.activateFileViewerSelecting([mine, disk])
            }
        } catch {
            model.alert = .init(title: "Couldn’t prepare comparison", message: error.localizedDescription)
        }
    }

    private func saveCopy() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = session.displayName
        panel.directoryURL = session.url.deletingLastPathComponent()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let text = session.text
        let model = self.model
        Task {
            do {
                try await Task.detached(priority: .userInitiated) {
                    // NSSavePanel already confirmed replacing an existing file.
                    let current = try CoordinatedFileIO.currentState(url)?.1
                    _ = try CoordinatedFileIO.write(Data(text.utf8), to: url, expectedBase: current)
                }.value
                model.openDocument(url)
            } catch {
                model.alert = .init(title: "Couldn’t save copy", message: error.localizedDescription)
            }
        }
    }
}

/// The word count in the status bar ("12 of 3,456 words" with a selection); click for the
/// document's statistics.
private struct StatisticsButton: View {
    @Environment(WorkspaceModel.self) private var model
    let statistics: DocumentStatistics
    let selectedWords: Int?
    @State private var showsDetails = false

    var body: some View {
        Button { showsDetails.toggle() } label: {
            if let selectedWords {
                Text("\(selectedWords.formatted()) of \(statistics.words.formatted()) words")
            } else {
                Text("\(statistics.words.formatted()) words")
            }
        }
        .buttonStyle(.borderless)
        .foregroundStyle(Color.themeStatusText)
        .help("Document statistics")
        .popover(isPresented: $showsDetails, arrowEdge: .top) {
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
                row("Words", statistics.words)
                if let selectedWords { row("Selected words", selectedWords) }
                row("Characters", statistics.characters)
                row("Without spaces", statistics.charactersWithoutSpaces)
                Divider().gridCellUnsizedAxes(.horizontal)
                row("Headings", statistics.headings)
                row("Tables", statistics.tables)
                row("Images", statistics.images)
                row("Citations", statistics.citations)
                Divider().gridCellUnsizedAxes(.horizontal)
                GridRow {
                    Text("Reading time").foregroundStyle(.secondary)
                    Text(statistics.readingMinutes == 0 ? "—" : "\(statistics.readingMinutes) min").gridColumnAlignment(.trailing)
                }
            }
            .font(model.settings.font(12))
            .monospacedDigit()
            .padding(14)
        }
    }

    private func row(_ title: String, _ value: Int) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary)
            Text(value.formatted()).gridColumnAlignment(.trailing)
        }
    }
}

/// The status bar: along the window's bottom in Obsidianite. In the macOS skin it is under the
/// panes beside the sidebar, and quieter: what the title and the toolbar show is left out (Edited,
/// the panel's button), and the encoding and line endings only show when they aren't UTF-8 and LF.
struct StatusBar: View {
    @Environment(WorkspaceModel.self) private var model

    var body: some View {
        let native = Workbench.native
        HStack(spacing: 14) {
            // The shown workspace, when there is more than one to switch to.
            if model.workspaceEntries.count > 1, let workspace = model.activeWorkspaceEntry {
                Button { model.showPalette("~") } label: {
                    Label(workspace.title, systemImage: "square.stack")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(Color.themeStatusText)
                .help(model.keys.label("Switch Workspace", "go.switchWorkspace"))
            }
            if let session = model.activeSession {
                if let branch = model.git.repository(for: session.url)?.branch {
                    GitLabel(title: branch, size: 11 * model.settings.zoom)
                        .help("Git branch of “\(session.displayName)”")
                }
                if let note = model.statusNote {
                    Text(note).lineLimit(1).truncationMode(.tail)
                }
                Spacer()
                let problems = model.problems(for: session).count
                if problems > 0 {
                    Button { model.showProblems() } label: {
                        Label("\(problems)", systemImage: "exclamationmark.triangle")
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(Color.themeStatusText)
                    .help(problems == 1 ? "1 problem in this document: show it in the Outline"
                                        : "\(problems) problems in this document: show them in the Outline")
                }
                stateLabel(session)
                if model.autosave { Text("Autosave") }
                Button("Ln \(model.cursor.line), Col \(model.cursor.column)") { model.showPalette(":") }
                    .buttonStyle(.borderless)
                    .foregroundStyle(Color.themeStatusText)
                    .help(model.keys.label("Go to Line", "go.line"))
                if model.cursor.selectionLength > 0 { Text("\(model.cursor.selectionLength.formatted()) selected") }
                if let stats = model.statistics[session.id] {
                    StatisticsButton(statistics: stats, selectedWords: model.cursor.selectedWords)
                }
                if !native || session.format.encodingName != "UTF-8" || session.format.isGuessedEncoding {
                    Text(session.format.encodingName + (session.format.isGuessedEncoding ? " (guessed)" : ""))
                        .foregroundStyle(session.format.isGuessedEncoding ? Color.orange : Color.themeStatusText)
                }
                if !native || session.format.lineEnding != .lf {
                    Text(session.format.lineEnding.rawValue)
                }
            } else {
                if let root = model.roots.first, let branch = model.git.repository(for: root)?.branch {
                    GitLabel(title: branch, size: 11 * model.settings.zoom)
                        .help("Git branch of “\(root.lastPathComponent)”")
                }
                Spacer()
            }
            UpdateStatusItem()
            if !native {
                Button { model.showBottomPanel.toggle() } label: {
                    Image(systemName: model.panelPosition == .right ? "rectangle.righthalf.inset.filled" : "rectangle.bottomthird.inset.filled")
                }
                .buttonStyle(.borderless)
                .help(model.keys.label("Toggle panel", "view.terminal"))
            }
        }
        .font(model.settings.font(11))
        .foregroundStyle(Color.themeStatusText)
        .lineLimit(1)
        .padding(.horizontal, native ? 14 : 12)
        .frame(height: Workbench.statusBarHeight * model.settings.zoom)
        .overlay(alignment: .top) {
            if native { Rectangle().fill(Color.themePaneBorder).frame(height: 1) }
        }
    }

    @ViewBuilder
    private func stateLabel(_ session: DocumentSession) -> some View {
        switch session.availability {
        case .saving: Text("Saving…")
        case .externalConflict: Text("Conflict").foregroundStyle(.orange)
        case .missingOnDisk: Text("Missing on disk").foregroundStyle(.orange)
        case .error: Text("Error").foregroundStyle(.red)
        case .ready:
            // The macOS skin's title says Edited.
            if !Workbench.native { Text(session.isDirty ? "Edited" : "Saved") }
        }
    }
}
