import AppKit
import StarSlashCore
import SwiftUI

// The macOS skin's window chrome: the title bar has no bar (the workbench runs up under it), its
// buttons float on glass (macOS 26), and the title is drawn beside the sidebar. Obsidianite has
// none of these: its title bar is painted the editor's dark and its buttons are the activity bar's.

/// Where the macOS skin's toolbar buttons are, in window points, so the title (`WindowTitle`)
/// starts after the leading ones and ends before the trailing ones.
struct ToolbarEdges: Equatable {
    /// Where the leading buttons end (the window's buttons and the sidebar's); until measured,
    /// about there.
    var leadingEnd: CGFloat = 116
    /// Where the trailing buttons start (Preview, Terminal, Arrange and Export).
    var trailingStart: CGFloat?
    /// Where the command center in the middle starts; nil while the toolbar has no room for it.
    var centerStart: CGFloat?
}

/// The macOS skin's toolbar, as Safari's: only the sidebar's button by the window's buttons, the
/// command center in the middle, and Preview, Terminal, Arrange and Export together at the
/// window's other end. They do what the activity bar's icons do in Obsidianite.
struct NativeToolbar: ToolbarContent {
    let model: WorkspaceModel
    @Binding var edges: ToolbarEdges

    var body: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button { model.showSidebar.toggle() } label: {
                Label("Sidebar", systemImage: model.workbench.horizontalSide(of: .sidebar) == .trailing
                      ? "sidebar.right" : "sidebar.left")
            }
            .help(model.keys.label(model.showSidebar ? "Hide Sidebar" : "Show Sidebar", "view.sidebar"))
            .background { WindowEdgeProbe(edge: .maxX) { if let end = $0 { edges.leadingEnd = end } } }
        }
        ToolbarItem(placement: .principal) {
            CommandCenter(model: model)
                .background { WindowEdgeProbe(edge: .minX) { edges.centerStart = $0 } }
        }
        ToolbarItemGroup(placement: .primaryAction) { viewButtons }
    }

    /// The buttons at the top right that Settings shows (`appearance.toolbar…`), in this order.
    enum ViewButton: CaseIterable { case preview, terminal, arrange, export }

    static func shownButtons(_ settings: AppSettings) -> [ViewButton] {
        ViewButton.allCases.filter {
            switch $0 {
            case .preview: settings.toolbarPreview
            case .terminal: settings.toolbarTerminal
            case .arrange: settings.toolbarArrange
            case .export: settings.toolbarExport
            }
        }
    }

    /// Preview, Terminal, Arrange and Export (those Settings shows), one group; the probe on the
    /// first tells the title where they start. (One leaving, as the first is hidden, says nothing:
    /// its word could come after the new first's.)
    @ViewBuilder
    private var viewButtons: some View {
        let shown = Self.shownButtons(model.settings)
        ForEach(shown, id: \.self) { button in
            viewButton(button)
                .background {
                    if button == shown.first {
                        WindowEdgeProbe(edge: .minX) { if let start = $0 { edges.trailingStart = start } }
                    }
                }
        }
    }

    @ViewBuilder
    private func viewButton(_ button: ViewButton) -> some View {
        switch button {
        case .preview:
            switchButton("Preview", "doc.richtext", help: model.keys.label("Preview", "view.preview"),
                         isOn: model.showPreview) { model.showPreview.toggle() }
        case .terminal:
            switchButton("Terminal", "terminal", help: model.keys.label("Terminal", "view.terminal"),
                         isOn: model.showBottomPanel && model.bottomPanelTab == .terminal) { model.toggleTerminal() }
        case .arrange:
            switchButton("Arrange", "rectangle.3.group",
                         help: model.keys.label(model.isArranging ? "Done Arranging" : "Arrange Workspace", "view.arrange"),
                         isOn: model.isArranging) { model.toggleArranging() }
        case .export:
            switchButton("Export", "square.and.arrow.up", help: model.keys.label("Export", "file.export"),
                         isOn: model.showSidebar && model.sidebarMode == .export) { model.toggleSidebar(.export) }
        }
    }

    /// A toolbar button that shows whether its view is on, as a Mac toolbar's toggles do.
    private func switchButton(_ title: String, _ symbol: String, help: String, isOn: Bool,
                              action: @escaping () -> Void) -> some View {
        Toggle(isOn: Binding(get: { isOn }, set: { _ in action() })) {
            Label(title, systemImage: symbol)
        }
        .toggleStyle(.button)
        .help(help)
    }
}

/// Reports where the view it is behind is in its window: its left (`.minX`) or right (`.maxX`)
/// edge, in window points, or nil when it leaves the window (an item the toolbar has no room
/// for). Toolbar items are laid out by AppKit, out of SwiftUI's sight; this is how the title
/// learns where they end. Measured again when the window resizes or goes full screen (where the
/// window's buttons hide and the items move).
struct WindowEdgeProbe: NSViewRepresentable {
    enum Edge { case minX, maxX }
    let edge: Edge
    let report: (CGFloat?) -> Void

    func makeNSView(context: Context) -> Probe { Probe() }

    func updateNSView(_ view: Probe, context: Context) {
        view.edge = edge
        view.report = report
        view.measureSoon()
    }

    final class Probe: NSView {
        var edge = Edge.maxX
        var report: ((CGFloat?) -> Void)?
        private var reported: CGFloat?
        private var observers: [NSObjectProtocol] = []

        // Out of its window (window nil) the observers go too.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            for observer in observers { NotificationCenter.default.removeObserver(observer) }
            observers = []
            guard let window else {
                if reported != nil {
                    reported = nil
                    DispatchQueue.main.async { [weak self] in self?.report?(nil) }
                }
                return
            }
            for name in [NSWindow.didResizeNotification, NSWindow.didEnterFullScreenNotification,
                         NSWindow.didExitFullScreenNotification] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) {
                    [weak self] _ in MainActor.assumeIsolated { self?.measureSoon() }
                })
            }
            measureSoon()
        }

        override func layout() {
            super.layout()
            measureSoon()
        }

        /// After the toolbar's layout pass: the item's place is AppKit's to give.
        func measureSoon() {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window != nil else { return }
                let frame = self.convert(self.bounds, to: nil)
                let value = (self.edge == .minX ? frame.minX : frame.maxX).rounded()
                guard value != self.reported else { return }
                self.reported = value
                self.report?(value)
            }
        }
    }
}

/// The macOS skin's command center, in the middle of the title bar as Safari has its address
/// field and VS Code its command center: the workspace's name, and a click opens the palette as
/// Go to File (⌘P) does, where `>` turns to commands.
struct CommandCenter: View {
    let model: WorkspaceModel

    var body: some View {
        Button { model.showPalette("") } label: {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                Text(model.activeWorkspaceEntry?.title ?? "Go to File or Command")
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity)
                if let key = model.keys.symbols("go.file") {
                    Text(key).foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 8)
            .frame(minWidth: 180, idealWidth: 360, maxWidth: 420)
        }
        .help(model.keys.label("Go to File or Command", "go.file"))
    }
}

/// The macOS skin's title, in the title bar's row: the active tab's name, "Edited" while it has
/// changes to save, and its folder below (the breadcrumb Obsidianite shows above the text).
struct WindowTitle: View {
    @Environment(WorkspaceModel.self) private var model

    var body: some View {
        let title = content
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 0) {
                Text(title.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(.primary)
                    .layoutPriority(1)
                if title.edited {
                    Text(" — Edited").font(.system(size: 13)).foregroundStyle(.secondary)
                }
            }
            if let folder = title.folder {
                Text(folder).font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        .lineLimit(1)
        .truncationMode(.middle)
        .accessibilityElement(children: .combine)
    }

    private var content: (name: String, folder: String?, edited: Bool) {
        func folder(of url: URL) -> String? {
            let segments = Breadcrumb.segments(of: url, roots: model.roots).dropLast()
            return segments.isEmpty ? nil : segments.joined(separator: " › ")
        }
        switch model.activeTab {
        case .document:
            guard let session = model.activeSession else { break }
            return (session.displayName, folder(of: session.url), session.isDirty)
        case .viewer:
            guard let file = model.activeViewer else { break }
            return (file.url.lastPathComponent, folder(of: file.url), false)
        case .settings:
            return ("Settings", nil, false)
        case .terminal(let id):
            let terminals = model.terminals
            return (terminals.session(id)?.title ?? terminals.stoppedEntry(id)?.displayTitle ?? "Terminal", nil, false)
        case nil:
            break
        }
        return (model.activeWorkspaceEntry?.title ?? Branding.productName, nil, false)
    }
}

/// Marks the window as having changes to save (the dot in its close button), as a Mac document
/// window does.
struct WindowDocumentEdited: NSViewRepresentable {
    let isEdited: Bool

    func makeNSView(context: Context) -> MarkerView { MarkerView() }

    func updateNSView(_ view: MarkerView, context: Context) { view.isEdited = isEdited }

    final class MarkerView: NSView {
        var isEdited = false {
            didSet { window?.isDocumentEdited = isEdited }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.isDocumentEdited = isEdited
        }

        // Another look (Obsidianite) rebuilds the window's views without it: no dot then.
        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil { window?.isDocumentEdited = false }
            super.viewWillMove(toWindow: newWindow)
        }
    }
}
