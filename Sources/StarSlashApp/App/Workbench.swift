import AppKit
import StarSlashCore
import SwiftUI

// The workbench chrome. Obsidianite, after VS Code: an activity bar on the window background, and
// the sidebar, editor and bottom panel as rounded cards with a thin outline and small gaps. The
// macOS skin, after Xcode on macOS 26: a solid sidebar in the window's grey, flush with the window's
// edges and up under its buttons, its views as a row of icons along its top; the editor, preview and
// panel edge to edge with hairlines between; a title bar with no bar, its buttons floating on glass.

enum Workbench {
    static var native: Bool { AppTheme.skin == .native }
    /// Cards: Obsidianite's panes, and every pane in arrange mode.
    static var cornerRadius: CGFloat { native ? 12 : 8 }
    /// Between the cards in arrange mode.
    static var gap: CGFloat { native ? 10 : 6 }
    /// Between the panes in use: the macOS skin's touch, with a hairline between.
    static var paneGap: CGFloat { native ? 0 : 6 }
    /// The rounding of AppKit content (editor, preview, terminal): none where panes touch.
    static var contentRadius: CGFloat { native ? 0 : 8 }
    /// The macOS skin is roomier: taller strips, wider margins (sizes at 100 % zoom).
    static var stripHeight: CGFloat { native ? 40 : 34 }
    static var tabBarHeight: CGFloat { native ? 40 : 35 }
    static var stripPadding: CGFloat { native ? 18 : 14 }
    /// The status bar's height at 100 % zoom.
    static var statusBarHeight: CGFloat { native ? 22 : 24 }
}

extension View {
    /// A workbench pane: rounded, outlined, on its own background.
    func paneCard(_ background: Color) -> some View {
        let shape = RoundedRectangle(cornerRadius: Workbench.cornerRadius, style: .continuous)
        return self
            .background(background)
            .clipShape(shape)
            .overlay(shape.strokeBorder(Color.themePaneBorder, lineWidth: 1))
    }

    /// A workbench pane in the current skin: `sidebar` is the activity bar and sidebar panel.
    @ViewBuilder
    func workbenchCard(sidebar: Bool = false) -> some View {
        if AppTheme.skin == .native {
            if sidebar {
                // Solid, in the window's grey, as Xcode's navigator is; its edge is NativeSidebarCard's.
                self.background(Color.themeWindow).clipped()
            } else {
                // Edge to edge: the hairlines between are the dividers' (WorkbenchDividerView).
                self.background(Color.themeBackground).clipped()
            }
        } else {
            paneCard(Color.themeBackground)
        }
    }

    /// Liquid Glass in `shape` (macOS 26+), else the regular material with a hairline edge.
    @ViewBuilder
    func glassPanel(cornerRadius: CGFloat, tint: Color? = nil) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(macOS 26, *) {
            self.glassEffect(Glass.regular.tint(tint), in: shape)
        } else {
            self.background(.regularMaterial, in: shape)
                .overlay(shape.strokeBorder(Color.themePaneBorder.opacity(0.6), lineWidth: 0.5))
        }
    }

    /// The window toolbar: Obsidianite paints it the editor's dark; the macOS skin has no bar at
    /// all, the content running up under it and its buttons floating on glass (`NativeToolbar`).
    @ViewBuilder
    func workbenchToolbar(_ model: WorkspaceModel, edges: Binding<ToolbarEdges>) -> some View {
        if AppTheme.skin == .native {
            self.toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
                .toolbar { NativeToolbar(model: model, edges: edges) }
                .modifier(NoTopScrollEdgeEffect())
        } else {
            self.toolbarBackground(Color.themeBackground, for: .windowToolbar)
                .toolbarBackgroundVisibility(.visible, for: .windowToolbar)
        }
    }
}

/// No scroll edge effect under the title bar (macOS 26): the panes' content stays below it, so
/// there is nothing to blur behind the toolbar's buttons.
private struct NoTopScrollEdgeEffect: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            content.scrollEdgeEffectHidden(true, for: .top)
        } else {
            content
        }
    }
}

/// Container for AppKit content (editor, preview, terminal) inside a card. Its layer is rounded
/// and clips, so Metal and web content cannot draw over the card's rounded corners. The content
/// has the card's background, so the rounding only shows where it meets a card corner.
class RoundedContainerView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = Workbench.contentRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}

/// The container of a view that moves between places: a document's editor or a terminal's
/// surface, which exist once and can be in one container at a time. When a split opens or closes,
/// SwiftUI can update the container on its way out after making its successor; taking the view
/// back then would leave it in a container about to be released, off screen. So the latest claim
/// wins (`ViewClaim`).
final class MovableViewContainer: RoundedContainerView {
    /// What it shows (a document or terminal ID), to tell a new claim from a repeated update.
    fileprivate(set) var shownID: AnyHashable?
    /// Runs when it enters a window: the claimant takes its view if another container had it.
    var onEnterWindow: (() -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { onEnterWindow?() }
    }
}

/// Which container may hold a movable view: the one that claimed it last, by being made or by
/// starting to show it; any container once that one is released.
@MainActor
final class ViewClaim {
    private weak var holder: MovableViewContainer?

    /// Whether `container`, which is to show `id`, may install the view now (and claims it when
    /// it is new or showed something else).
    func mayInstall(in container: MovableViewContainer, showing id: AnyHashable) -> Bool {
        if container.shownID != id {
            container.shownID = id
            holder = container
            return true
        }
        if holder == nil { holder = container }
        return holder === container
    }
}

// MARK: Activity bar

/// Obsidianite's activity bar, as VS Code's: the sidebar's views, the views' switches, arranging
/// and Settings, down the sidebar's side of the window. The macOS skin has the sidebar's views as
/// a row in the sidebar (`NavigatorBar`) and the rest in the toolbar (`NativeToolbar`).
struct ActivityBar: View {
    @Environment(WorkspaceModel.self) private var model

    var body: some View {
        let zoom = model.settings.zoom
        VStack(spacing: 2 * zoom) {
            ActivityItem(icon: "doc.on.doc", help: model.keys.label("Explorer", "view.explorer"),
                         isActive: model.showSidebar && model.sidebarMode == .explorer) {
                model.toggleSidebar(.explorer)
            }
            ActivityItem(icon: "magnifyingglass", help: model.keys.label("Search", "view.search"),
                         isActive: model.showSidebar && model.sidebarMode == .search) {
                if model.showSidebar && model.sidebarMode == .search {
                    model.showSidebar = false
                } else {
                    model.showSearch()
                }
            }
            ActivityItem(icon: "list.bullet.indent", help: model.keys.label("Outline", "view.outline"),
                         isActive: model.showSidebar && model.sidebarMode == .outline) {
                model.toggleSidebar(.outline)
            }
            if !model.git.repositories.isEmpty {
                let changes = model.git.repositories.reduce(0) { $0 + $1.changes.count + $1.untrackedFolders.count }
                ActivityItem(icon: .sourceControl, help: model.keys.label("Source Control", "view.sourceControl"),
                             isActive: model.showSidebar && model.sidebarMode == .sourceControl, badge: changes) {
                    model.toggleSidebar(.sourceControl)
                }
            }
            ActivityItem(icon: "paintpalette", help: "Preview Style",
                         isActive: model.showSidebar && model.sidebarMode == .previewStyle) {
                model.toggleSidebar(.previewStyle)
            }
            ActivityItem(icon: "square.and.arrow.up", help: model.keys.label("Export", "file.export"),
                         isActive: model.showSidebar && model.sidebarMode == .export) {
                model.toggleSidebar(.export)
            }
            ActivityItem(icon: "text.badge.plus", help: "Snippets",
                         isActive: model.showSidebar && model.sidebarMode == .snippets) {
                model.toggleSidebar(.snippets)
            }
            ActivityItem(icon: "doc.richtext", help: model.keys.label("Preview", "view.preview"), isActive: model.showPreview) {
                model.showPreview.toggle()
            }
            ActivityItem(icon: "rectangle.stack", help: "Terminals of all workspaces",
                         isActive: model.showSidebar && model.sidebarMode == .terminals,
                         badge: model.terminals.attentionCount, badgeNoun: ("wants attention", "want attention")) {
                model.toggleSidebar(.terminals)
            }
            ActivityItem(icon: "terminal", help: model.keys.label("Terminal", "view.terminal"),
                         isActive: model.showBottomPanel && model.bottomPanelTab == .terminal) {
                model.toggleTerminal()
            }
            Spacer()
            // Arrange mode without remembering ⌃⌘A; lit while arranging, again: done.
            ActivityItem(icon: "rectangle.3.group",
                         help: model.keys.label(model.isArranging ? "Done Arranging" : "Arrange Workspace", "view.arrange"),
                         isActive: model.isArranging) {
                model.toggleArranging()
            }
            ActivityItem(icon: "gearshape", help: "Settings (⌘,)", isActive: model.activeTab == .settings) {
                model.showSettings()
            }
        }
        .padding(.vertical, 6)
        .frame(width: 48 * zoom)
    }
}

/// An activity-bar icon: an SF Symbol (written as a string literal) or one of the app's own glyphs.
enum ActivityIcon: ExpressibleByStringLiteral {
    case symbol(String)
    case sourceControl

    init(stringLiteral name: String) { self = .symbol(name) }
}

/// Source Control: three hollow nodes, a trunk and a branch curving into it (a Git graph), drawn on
/// a 24-unit grid so it sits with the 18 pt SF Symbols around it.
struct SourceControlGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        let unit = min(rect.width, rect.height) / 24
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.midX + (x - 12) * unit, y: rect.midY + (y - 12) * unit)
        }
        let r = 2.6 * unit
        var path = Path()
        for (x, y) in [(7.0, 5.0), (7.0, 19.0), (17.0, 7.0)] {
            path.addEllipse(in: CGRect(x: p(x, y).x - r, y: p(x, y).y - r, width: 2 * r, height: 2 * r))
        }
        // Trunk between the two left nodes.
        path.move(to: p(7, 5 + 2.6))
        path.addLine(to: p(7, 19 - 2.6))
        // Branch from the right node down into the trunk.
        path.move(to: p(17, 7 + 2.6))
        path.addCurve(to: p(7, 16.4), control1: p(17, 13.5), control2: p(7, 11.5))
        return path
    }
}

/// Git, wherever the app shows it (a branch, a repository, Source Control): `SourceControlGlyph`,
/// the size an SF Symbol would be in text of `size` points.
struct GitIcon: View {
    /// What a palette item or command gives as its icon for this one (the rest are SF Symbols).
    static let name = "starslash.git"
    let size: CGFloat

    var body: some View {
        let side = (size * 1.35).rounded()
        SourceControlGlyph()
            .stroke(style: StrokeStyle(lineWidth: max(1, side * 0.07), lineCap: .round))
            .frame(width: side, height: side)
            .accessibilityHidden(true)
    }
}

/// A branch's name (or another Git name) after the Git icon.
struct GitLabel: View {
    let title: String
    /// The text's size in points.
    let size: CGFloat

    var body: some View {
        Label { Text(title) } icon: { GitIcon(size: size) }
    }
}

private struct ActivityItem: View {
    @Environment(WorkspaceModel.self) private var model
    let icon: ActivityIcon
    let help: String
    let isActive: Bool
    /// A count shown on the icon (changed files), as in VS Code; none when 0.
    var badge = 0
    /// What the badge counts, singular and plural.
    var badgeNoun = ("change", "changes")
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let zoom = model.settings.zoom
        Button(action: action) {
            Group {
                switch icon {
                case .symbol(let name):
                    Image(systemName: name).font(.system(size: 18 * zoom, weight: .regular))
                case .sourceControl:
                    SourceControlGlyph()
                        .stroke(style: StrokeStyle(lineWidth: 1.75 * zoom, lineCap: .round))
                        .frame(width: 25 * zoom, height: 25 * zoom)
                }
            }
                .foregroundStyle(isActive ? Color.themeText : (hovering ? Color.themeIcon : Color.themeRibbonIcon))
                .frame(width: 48 * zoom, height: 42 * zoom)
                .overlay(alignment: .leading) {
                    if isActive {
                        Capsule().fill(Color.themeAccent).frame(width: 2, height: 22 * zoom)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if badge > 0 {
                        Text(badge > 99 ? "99+" : "\(badge)")
                            .font(.system(size: 9 * zoom, weight: .semibold).monospacedDigit())
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 4 * zoom)
                            .frame(minWidth: 15 * zoom, minHeight: 15 * zoom)
                            .background(Color.themeAccent, in: Capsule())
                            .offset(x: -8 * zoom, y: -7 * zoom)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(badge > 0 ? "\(help): \(badge) \(badge == 1 ? badgeNoun.0 : badgeNoun.1)" : help)
        .accessibilityLabel(badge > 0 ? "\(help), \(badge) \(badge == 1 ? badgeNoun.0 : badgeNoun.1)" : help)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}

// MARK: Navigator bar

/// The macOS skin's sidebar views: a row of icons along the sidebar's top, as Xcode's navigators.
/// What the activity bar has besides (the preview, the terminal, export, arranging) is a group at
/// the toolbar's trailing end (`NativeToolbar`); Settings is in the app menu (⌘,).
struct NavigatorBar: View {
    @Environment(WorkspaceModel.self) private var model

    var body: some View {
        HStack(spacing: 2) {
            item("doc.on.doc", model.keys.label("Explorer", "view.explorer"), .explorer)
            item("magnifyingglass", model.keys.label("Search", "view.search"), .search) { model.showSearch() }
            item("list.bullet.indent", model.keys.label("Outline", "view.outline"), .outline)
            if !model.git.repositories.isEmpty {
                let changes = model.git.repositories.reduce(0) { $0 + $1.changes.count + $1.untrackedFolders.count }
                item(.sourceControl, model.keys.label("Source Control", "view.sourceControl"), .sourceControl, badge: changes)
            }
            item("paintpalette", "Preview Style", .previewStyle)
            item("text.badge.plus", "Snippets", .snippets)
            item("rectangle.stack", "Terminals of all workspaces", .terminals,
                 badge: model.terminals.attentionCount, badgeNoun: ("wants attention", "want attention"))
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 6)
        .frame(height: 34 * model.settings.zoom)
    }

    /// The row's width with every icon at its full size (Source Control's too), which the sidebar
    /// never gets narrower than.
    static func fullWidth(zoom: CGFloat) -> CGFloat {
        let items: CGFloat = 7
        return items * 30 * zoom + (items - 1) * 2 + 2 * 6
    }

    private func item(_ icon: ActivityIcon, _ help: String, _ mode: WorkspaceModel.SidebarMode, badge: Int = 0,
                      badgeNoun: (String, String) = ("change", "changes"),
                      action: (() -> Void)? = nil) -> some View {
        NavigatorItem(icon: icon, help: help, isActive: model.sidebarMode == mode, badge: badge, badgeNoun: badgeNoun) {
            if let action { action() } else { model.sidebarMode = mode }
        }
    }
}

private struct NavigatorItem: View {
    @Environment(WorkspaceModel.self) private var model
    let icon: ActivityIcon
    let help: String
    let isActive: Bool
    let badge: Int
    let badgeNoun: (String, String)
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let zoom = model.settings.zoom
        Button(action: action) {
            Group {
                switch icon {
                case .symbol(let name):
                    Image(systemName: name).font(.system(size: 14 * zoom, weight: .regular))
                case .sourceControl:
                    SourceControlGlyph()
                        .stroke(style: StrokeStyle(lineWidth: 1.4 * zoom, lineCap: .round))
                        .frame(width: 20 * zoom, height: 20 * zoom)
                }
            }
            .foregroundStyle(isActive ? Color.themeAccent : (hovering ? Color.themeText : Color.themeIcon))
            .frame(minWidth: 22 * zoom, idealWidth: 30 * zoom, maxWidth: 30 * zoom)
            .frame(height: 26 * zoom)
            .background {
                if hovering && !isActive {
                    RoundedRectangle(cornerRadius: 7 * zoom, style: .continuous).fill(Color.themeHover)
                }
            }
            .overlay(alignment: .topTrailing) {
                if badge > 0 {
                    Text(badge > 99 ? "99+" : "\(badge)")
                        .font(.system(size: 8 * zoom, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 3 * zoom)
                        .frame(minWidth: 13 * zoom, minHeight: 13 * zoom)
                        .background(Color.themeAccent, in: Capsule())
                        .offset(x: 3 * zoom, y: -1 * zoom)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(badge > 0 ? "\(help): \(badge) \(badge == 1 ? badgeNoun.0 : badgeNoun.1)" : help)
        .accessibilityLabel(badge > 0 ? "\(help), \(badge) \(badge == 1 ? badgeNoun.0 : badgeNoun.1)" : help)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}

// MARK: Sidebar

struct SidebarPane: View {
    @Environment(WorkspaceModel.self) private var model

    var body: some View {
        Group {
            switch model.sidebarMode {
            case .explorer: ExplorerView()
            case .search: SearchSidebar()
            case .outline: OutlineSidebar()
            case .sourceControl: SourceControlSidebar()
            case .previewStyle: PreviewStyleSidebar()
            case .export: ExportPane()
            case .snippets: SnippetsSidebar()
            case .terminals: TerminalsSidebar()
            }
        }
        // Everything follows the zoom: text outside lists through this default font, native
        // controls by size steps (a popup's title is drawn in its items' font, which their views
        // set). Inside a `.sidebar` list this font does not reach rows: the list style gives
        // their text the system sidebar size unless each Text and Image sets its own font, so
        // every row text and icon in these panes carries `model.settings.font(…)`.
        .font(model.settings.font(13))
        .controlSize(model.settings.controlSize)
    }
}

/// A pane's title and its actions. Obsidianite: a strip along the pane's top, the title in small
/// capitals as in VS Code's side bar. The macOS skin: no title (the navigator bar names the view),
/// the actions in a bar along the sidebar's bottom, as Xcode's navigators have; nothing when there
/// are no actions. A pane puts it first in Obsidianite and last in the macOS skin
/// (`Workbench.headerOnTop`), or with `listPaneHeader` when it is one list.
struct PaneHeader<Accessory: View>: View {
    @Environment(WorkspaceModel.self) private var model
    let title: String
    @ViewBuilder var accessory: () -> Accessory

    var body: some View {
        if Workbench.native {
            if Accessory.self != EmptyView.self {
                HStack(spacing: 16) {
                    accessory()
                    Spacer(minLength: 0)
                }
                .font(model.settings.font(13))
                .buttonStyle(.borderless)
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .foregroundStyle(Color.themeIcon)
                .tint(Color.themeIcon)
                .padding(.horizontal, 12)
                .frame(height: 30 * model.settings.zoom)
                .accessibilityElement(children: .contain)
                .accessibilityLabel(title)
            }
        } else {
            HStack(spacing: 12) {
                Text(title.uppercased())
                    .font(model.settings.font(11, weight: .semibold))
                    .tracking(0.6)
                    .foregroundStyle(Color.themeSidebarText)
                Spacer()
                accessory()
            }
            .buttonStyle(.borderless)
            .foregroundStyle(Color.themeIcon)
            .padding(.horizontal, Workbench.stripPadding)
            .frame(height: Workbench.stripHeight * model.settings.zoom)
        }
    }
}

extension Workbench {
    /// Whether a pane's header (`PaneHeader`) goes above its content: Obsidianite's; the macOS
    /// skin's actions go below.
    static var headerOnTop: Bool { !native }
}

extension View {
    /// The header of a pane that is one list: the list scrolls under it in Obsidianite; in the
    /// macOS skin its actions are a bar below the list.
    @ViewBuilder
    func listPaneHeader<Header: View>(@ViewBuilder _ header: () -> Header) -> some View {
        if Workbench.native {
            VStack(spacing: 0) {
                self
                header()
            }
        } else {
            safeAreaInset(edge: .top, spacing: 0) { header() }
        }
    }
}

/// The active document's properties (front matter), headings and citations, and the files
/// that link to it.
private struct OutlineSidebar: View {
    @Environment(WorkspaceModel.self) private var model

    var body: some View {
        let items = model.activeSession.flatMap { model.outlines[$0.id] } ?? []
        let backlinks = model.backlinks
        List {
            if let session = model.activeSession, let frontMatter = model.frontMatters[session.id], !frontMatter.properties.isEmpty {
                Section {
                    ForEach(frontMatter.properties, id: \.key) { field in
                        PropertyRow(field: field) {
                            if let line = frontMatter.line(of: field.key) { model.reveal(line: line) }
                        }
                    }
                } header: {
                    Text("Properties").font(model.settings.font(11, weight: .semibold))
                }
            }
            if let session = model.activeSession {
                ProblemsSection(session: session)
            }
            Section {
                if items.isEmpty {
                    Text(model.activeSession == nil ? "No document open" : "No headings").font(model.settings.font(12))
                        .foregroundStyle(Color.themeSidebarText.opacity(0.6))
                }
                ForEach(items) { item in
                    Button { model.reveal(line: item.line) } label: {
                        HStack(spacing: 6) {
                            Text(item.title).font(model.settings.font(13))
                                .lineLimit(1)
                                .padding(.leading, CGFloat(item.level - 1) * 12)
                                .fontWeight(item.level <= 2 ? .semibold : .regular)
                                .foregroundStyle(item.level == 1 ? Color.themeH1 : Color.themeSidebarText)
                            Spacer(minLength: 4)
                            if item.words > 0 {
                                Text(item.words.formatted())
                                    .font(model.settings.font(10.5).monospacedDigit())
                                    .foregroundStyle(Color.themeSidebarText.opacity(0.45))
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("\(item.words.formatted()) \(item.words == 1 ? "word" : "words") in this section")
                    .contextMenu {
                        Button("Move Section Up") { model.moveSection(down: false, line: item.line) }
                        Button("Move Section Down") { model.moveSection(down: true, line: item.line) }
                    }
                }
            } header: {
                Text("Headings").font(model.settings.font(11, weight: .semibold))
            }
            if let session = model.activeSession, let uses = model.citationUses[session.id], !uses.isEmpty {
                ReferencesSection(session: session, uses: uses)
            }
            if model.activeSession != nil {
                Section {
                    if let error = backlinks.errorMessage {
                        Text(error).font(model.settings.font(12)).foregroundStyle(.orange)
                    } else if backlinks.results.isEmpty {
                        Text(backlinks.isScanning ? "Looking for links…" : "No links to this document").font(model.settings.font(12))
                            .foregroundStyle(Color.themeSidebarText.opacity(0.6))
                    }
                    ForEach(backlinks.results) { result in
                        BacklinkFileRow(result: result)
                        ForEach(result.references) { reference in
                            BacklinkRow(reference: reference) {
                                model.openDocument(result.file.url, line: reference.line, column: reference.column,
                                                   length: reference.range.length)
                            }
                        }
                    }
                } header: {
                    HStack {
                        Text("Linked From").font(model.settings.font(11, weight: .semibold))
                        Spacer()
                        if backlinks.isScanning {
                            ProgressView().controlSize(.mini)
                        } else if backlinks.count > 0 {
                            Text("\(backlinks.count)").font(model.settings.font(11)).monospacedDigit()
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .font(model.settings.font(13))
        .listPaneHeader {
            PaneHeader(title: "Outline") {
                Button { Task { await model.refreshBacklinks() } } label: { Image(systemName: "arrow.clockwise") }
                    .help("Look for Links Again")
                    .disabled(model.activeSession == nil || backlinks.isScanning)
            }
        }
        .task(id: model.activeSession?.url) { await model.refreshBacklinks() }
    }
}

/// Links to missing files or headings, footnotes without notes, citations the bibliography lacks
/// (`DocumentProblems`); shown only when there are some.
private struct ProblemsSection: View {
    @Environment(WorkspaceModel.self) private var model
    let session: DocumentSession

    var body: some View {
        let problems = model.problems(for: session)
        if !problems.isEmpty {
            Section {
                ForEach(problems) { problem in
                    Button {
                        model.openDocument(session.url, line: problem.line, column: problem.column, length: problem.length)
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Image(systemName: Self.symbol(problem.kind)).font(model.settings.font(12))
                                .foregroundStyle(.orange)
                                .frame(width: 14)
                            Text(problem.message).font(model.settings.font(12))
                                .lineLimit(2)
                                .foregroundStyle(Color.themeSidebarText)
                            Spacer(minLength: 4)
                            Text("\(problem.line)")
                                .font(model.settings.font(10.5).monospacedDigit())
                                .foregroundStyle(Color.themeSidebarText.opacity(0.45))
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("\(problem.message) (line \(problem.line))")
                }
            } header: {
                HStack {
                    Text("Problems").font(model.settings.font(11, weight: .semibold))
                    Spacer()
                    Text("\(problems.count)").font(model.settings.font(11)).monospacedDigit().foregroundStyle(.orange)
                }
            }
        }
    }

    static func symbol(_ kind: DocumentProblems.Problem.Kind) -> String {
        switch kind {
        case .missingFile: "doc.questionmark"
        case .missingAnchor, .duplicateAnchor: "number"
        case .footnote: "note.text"
        case .citation: "quote.opening"
        }
    }
}

private struct PropertyRow: View {
    @Environment(WorkspaceModel.self) private var model
    let field: FrontMatter.Field
    let open: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(field.key).font(model.settings.font(12))
                .lineLimit(1)
                .foregroundStyle(Color.themeSidebarText.opacity(0.6))
            Text(field.value).font(model.settings.font(12))
                .lineLimit(2)
                .foregroundStyle(Color.themeSidebarText)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
        .help("\(field.key): \(field.value)")
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: "Show in Editor", open)
    }
}

/// The citations in the document, each key once with its bibliography entry; keys the
/// bibliography lacks are marked, as Pandoc would leave them unresolved.
private struct ReferencesSection: View {
    @Environment(WorkspaceModel.self) private var model
    let session: DocumentSession
    let uses: [Citations.Use]

    var body: some View {
        let bibliography = model.bibliography(for: session)
        let keys = Self.grouped(uses)
        let missing = keys.filter { bibliography.lacks($0.first.key) }.count
        Section {
            if bibliography.isEmpty {
                Text("No bibliography: add `bibliography: file.bib` to the front matter.").font(model.settings.font(12))
                    .foregroundStyle(Color.themeSidebarText.opacity(0.6))
            }
            ForEach(keys, id: \.first.key) { group in
                CitationRow(key: group.first.key, count: group.count, entry: bibliography.entries[group.first.key]?.entry,
                            isMissing: bibliography.lacks(group.first.key)) {
                    model.openDocument(session.url, line: group.first.line, column: group.first.column, length: group.first.length)
                } goToEntry: {
                    model.openCitation(group.first.key, from: session)
                } findUses: {
                    model.findInWorkspace(citation: group.first.key)
                }
            }
        } header: {
            HStack {
                Text("References").font(model.settings.font(11, weight: .semibold))
                Spacer()
                if missing > 0 {
                    Text("\(missing) missing").font(model.settings.font(11)).foregroundStyle(.orange)
                }
                Text("\(keys.count)").font(model.settings.font(11)).monospacedDigit()
            }
        }
    }

    /// Each key's first use and number of uses, in order of first use.
    static func grouped(_ uses: [Citations.Use]) -> [(first: Citations.Use, count: Int)] {
        var order: [String] = [], groups: [String: (first: Citations.Use, count: Int)] = [:]
        for use in uses {
            if let group = groups[use.key] {
                groups[use.key] = (group.first, group.count + 1)
            } else {
                order.append(use.key)
                groups[use.key] = (use, 1)
            }
        }
        return order.compactMap { groups[$0] }
    }
}

private struct CitationRow: View {
    @Environment(WorkspaceModel.self) private var model
    let key: String
    let count: Int
    let entry: Citations.Entry?
    let isMissing: Bool
    let open: () -> Void
    let goToEntry: () -> Void
    let findUses: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 6) {
                Text("@" + key).font(model.settings.font(12)).lineLimit(1)
                    .foregroundStyle(Color(nsColor: AppTheme.accentBright))
                Spacer(minLength: 4)
                if count > 1 {
                    Text("\(count)")
                        .font(model.settings.font(10, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Color.themeText)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Color.themePaneBorder, in: Capsule())
                }
            }
            if let entry {
                Text(entry.summary.isEmpty ? "No details" : entry.summary)
                    .lineLimit(2)
                    .font(model.settings.font(11))
                    .foregroundStyle(Color.themeSidebarText.opacity(0.6))
            } else if isMissing {
                Text("Not in the bibliography")
                    .font(model.settings.font(11))
                    .foregroundStyle(.orange)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
        .help(count == 1 ? "Cited once; click to show it" : "Cited \(count) times; click to show the first")
        .contextMenu {
            Button("Show First Citation", action: open)
            Button("Go to Bibliography Entry", action: goToEntry).disabled(entry == nil)
            Button("Find Citations in Workspace", action: findUses)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: "Show First Citation", open)
    }
}

private struct BacklinkFileRow: View {
    @Environment(WorkspaceModel.self) private var model
    let result: Backlinks.FileResult

    var body: some View {
        let folder = (result.file.displayPath as NSString).deletingLastPathComponent
        HStack(spacing: 6) {
            Image(systemName: "doc.text").font(model.settings.font(13)).foregroundStyle(Color.themeSidebarText.opacity(0.7))
            Text(result.file.name).font(model.settings.font(13)).lineLimit(1).foregroundStyle(Color.themeSidebarText)
            Text(folder).lineLimit(1).truncationMode(.head)
                .font(model.settings.font(11))
                .foregroundStyle(Color.themeSidebarText.opacity(0.5))
        }
        .help(result.file.url.path)
    }
}

private struct BacklinkRow: View {
    @Environment(WorkspaceModel.self) private var model
    let reference: Backlinks.Reference
    let open: () -> Void

    var body: some View {
        Text(preview).font(model.settings.font(12)).lineLimit(1)
            .foregroundStyle(Color.themeSidebarText.opacity(0.85))
            .padding(.leading, 20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture(perform: open)
            .help("Line \(reference.line)")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(named: "Open", open)
    }

    private var preview: AttributedString {
        var text = AttributedString(reference.preview)
        if let range = Range(reference.highlight, in: reference.preview), let attributed = Range(range, in: text) {
            text[attributed].foregroundColor = Color(nsColor: AppTheme.link)
        }
        return text
    }
}

/// The preview's look: the default theme or an mdx export style's CSS, as cards showing each.
private struct PreviewStyleSidebar: View {
    @Environment(WorkspaceModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            // A deck's look is its Marp theme, which the deck names itself. (No header in the
            // macOS skin: there are no actions.)
            if model.activeDeckTheme != nil {
                PaneHeader(title: "Deck Theme") { EmptyView() }
                deckThemes
            } else {
                PaneHeader(title: "Preview Style") { EmptyView() }
                cards
            }
        }
    }

    private var deckThemes: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Choosing a theme writes it into the deck’s front matter (theme:), so the slides, their exports and other Marp tools all use it.")
                        .font(model.settings.font(12))
                        .foregroundStyle(Color.themeSidebarText.opacity(0.75))
                        .fixedSize(horizontal: false, vertical: true)
                    DeckThemeGrid()
                }
                .padding(10)
            }
            .onAppear { proxy.scrollTo(StyleCardChoice.cardID(model.activeDeckTheme), anchor: .center) }
        }
        .scrollContentBackground(.hidden)
    }

    private var cards: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    StyleCardGrid(choices: StyleCardChoice.preview(in: model.styleLibrary), selected: model.previewStyleName) { style in
                        model.setPreviewStyle(style)
                        // Picking a style is meant to be seen.
                        model.showPreview = true
                    }
                    StylesFolderNote()
                }
                .padding(10)
            }
            // The chosen style's card in view, however far down the list it is.
            .onAppear { proxy.scrollTo(StyleCardChoice.cardID(model.previewStyleName), anchor: .center) }
        }
        .scrollContentBackground(.hidden)
    }
}
