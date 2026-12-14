import AppKit
import StarSlashCore
import SwiftUI

/// The window's panes, each at the frame the arrangement gives it (`WorkbenchNode.frames`): the
/// activity bar along the sidebar's side of the window, the sidebar, editor, preview and panel as
/// cards, and the dividers between them. Every pane keeps its place in the view tree wherever it
/// is shown, so moving one keeps its views (the editor's text view, the one preview, terminals).
/// In arrange mode the panes are cards to drag instead (`ArrangeLayer`).
///
/// The macOS skin's workbench reaches up under the title bar (ContentView lets it): the solid
/// sidebar goes up under the window's buttons when it runs the window's height, the document's title
/// goes in the title bar's row, and the status bar is under the editor's side only.
struct WorkbenchView: View {
    @Environment(WorkspaceModel.self) private var model
    /// The height of the title bar it reaches up under (the macOS skin's; 0 in Obsidianite).
    var titleBar: CGFloat = 0
    /// Where the macOS skin's toolbar buttons are; the title keeps clear of them.
    var toolbar = ToolbarEdges()

    var body: some View {
        GeometryReader { geometry in
            let native = Workbench.native
            let layout = WorkbenchGeometry(model: model, size: geometry.size, titleBar: native ? titleBar : 0,
                                           toolbar: toolbar)
            ZStack(alignment: .topLeading) {
                if model.isArranging {
                    if !native {
                        ActivityBar()
                            .workbenchCard(sidebar: true)
                            .disabled(true)
                            .opacity(0.5)
                            .place(layout.activityBar)
                    }
                    ArrangeLayer(frames: layout.frames.panes, bounds: layout.tree)
                } else {
                    if native {
                        if let card = layout.sidebarCard {
                            NativeSidebarCard(topInset: layout.sidebarTopInset,
                                              edge: layout.merged ? layout.side : nil)
                                .place(card)
                        }
                    } else if layout.merged, let sidebar = layout.frames.panes[.sidebar] {
                        // One card, as the activity bar and sidebar always were at the window's edge.
                        SidebarCard(side: layout.side)
                            .place(layout.activityBar.union(sidebar))
                    } else {
                        ActivityBar()
                            .workbenchCard(sidebar: true)
                            .place(layout.activityBar)
                        if let sidebar = layout.frames.panes[.sidebar] {
                            SidebarPane()
                                .workbenchCard(sidebar: true)
                                .place(sidebar)
                        }
                    }
                    if let editor = layout.frames.panes[.editor] {
                        EditorArea().workbenchCard().place(editor)
                    }
                    if let preview = layout.frames.panes[.preview] {
                        PreviewPane().workbenchCard().place(preview)
                    }
                    if let panel = layout.frames.panes[.panel] {
                        BottomPanel().workbenchCard().place(panel)
                    }
                }
                ForEach(layout.frames.dividers, id: \.path) { divider in
                    WorkbenchDividerView(divider: divider, showsLine: layout.showsLine(divider))
                }
                if native {
                    WindowTitle()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .allowsHitTesting(false)
                        .place(layout.titleRow)
                    StatusBar().place(layout.statusBar)
                }
            }
            .coordinateSpace(.named(WorkbenchGeometry.space))
            .overlay(alignment: .topLeading) {
                if model.isArranging {
                    ArrangeBar()
                        .place(layout.arrangeBar)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
        }
    }
}

/// Where the activity bar and the panes go in a window of `size`.
struct WorkbenchGeometry {
    static let space = "workbench"
    /// Arrange mode's bar, above the cards.
    static let arrangeBarHeight: CGFloat = 52
    /// The side of the window the sidebar is on (Obsidianite's activity bar with it).
    let side: WorkbenchEdge
    /// Obsidianite's activity bar; empty in the macOS skin, which has none.
    let activityBar: CGRect
    /// The sidebar spans the window's height at its side: Obsidianite puts the activity bar and
    /// the sidebar in one card, the macOS skin takes the sidebar up under the window's buttons.
    let merged: Bool
    /// Where the arrangement's panes go.
    let tree: CGRect
    let frames: WorkbenchFrames
    /// Arrange mode's bar.
    let arrangeBar: CGRect
    /// The macOS skin's sidebar: its pane, or the window's height at its side when `merged`.
    var sidebarCard: CGRect?
    /// How far down the sidebar its content starts: below the window's buttons when it reaches
    /// the window's top.
    var sidebarTopInset: CGFloat = 0
    /// The macOS skin's title, in the title bar's row beside the sidebar.
    var titleRow: CGRect = .zero
    /// The macOS skin's status bar, under the panes beside the sidebar.
    var statusBar: CGRect = .zero
    /// The panes touch, with hairlines between (the macOS skin, but for arrange mode's cards).
    var panesTouch = false

    /// `titleBar`: the height of the title bar the macOS skin's workbench reaches up under;
    /// `toolbar`: where its toolbar buttons are.
    @MainActor
    init(model: WorkspaceModel, size: CGSize, titleBar: CGFloat = 0, toolbar: ToolbarEdges = ToolbarEdges()) {
        let side = model.workbench.horizontalSide(of: .sidebar)
        let visible = model.shownPanes
        self.side = side
        if Workbench.native {
            let arranging = model.isArranging
            let gap = arranging ? Workbench.gap : Workbench.paneGap
            let margin = arranging ? Workbench.gap : 0
            let bottom = size.height - Workbench.statusBarHeight * model.settings.zoom
            // A point below the title bar: a scroll view touching it (the tab bar's) would reach
            // up under it, for the scroll edge effect there is no need of.
            let top = titleBar + 1 + (arranging ? Self.arrangeBarHeight : 0)
            let tree = CGRect(x: margin, y: top, width: max(0, size.width - 2 * margin),
                              height: max(0, bottom - top - margin))
            // The sidebar is never narrower than its row of icons at full size, nor, at the
            // window's top, than the toolbar's buttons over it (they would else hang over the editor).
            let hasButtons = !NativeToolbar.shownButtons(model.settings).isEmpty
            var minimum = Double(NavigatorBar.fullWidth(zoom: model.settings.zoom))
            var frames = model.workbench.frames(in: tree, showing: visible, gap: Double(gap),
                                                minimumWidths: [.sidebar: minimum])
            if let sidebar = frames.panes[.sidebar], sidebar.minY <= tree.minY + 0.5 {
                // The window's and the sidebar's buttons over a sidebar on the left; Preview,
                // Terminal, Arrange and Export over one on the right.
                var buttons: CGFloat = 0
                if side == .leading, sidebar.minX <= tree.minX + 0.5 {
                    buttons = toolbar.leadingEnd + 12 - sidebar.minX
                } else if side == .trailing, sidebar.maxX >= tree.maxX - 0.5, hasButtons,
                          let start = toolbar.trailingStart {
                    buttons = sidebar.maxX - start + 12
                }
                if Double(buttons) > minimum {
                    minimum = Double(buttons)
                    frames = model.workbench.frames(in: tree, showing: visible, gap: Double(gap),
                                                    minimumWidths: [.sidebar: minimum])
                }
            }
            var merged = false
            var card: CGRect?
            if !arranging, let sidebar = frames.panes[.sidebar] {
                let atLeft = sidebar.minX <= tree.minX + 0.5, atRight = sidebar.maxX >= tree.maxX - 0.5
                let atTop = sidebar.minY <= tree.minY + 0.5, atBottom = sidebar.maxY >= tree.maxY - 0.5
                merged = (side == .leading ? atLeft : atRight) && atTop && atBottom
                // The window's height when it runs the tree's, beside the title and the status bar,
                // as Xcode's navigator does; else its pane, as any other.
                card = merged ? CGRect(x: sidebar.minX, y: 0, width: sidebar.width, height: size.height) : sidebar
            }
            self.merged = merged
            self.tree = tree
            self.frames = frames
            self.activityBar = .zero
            self.arrangeBar = CGRect(x: Workbench.gap, y: titleBar, width: max(0, size.width - 2 * Workbench.gap),
                                     height: Self.arrangeBarHeight - Workbench.gap)
            self.sidebarCard = card
            self.panesTouch = !arranging
            self.sidebarTopInset = merged ? titleBar : 0
            // Beside the sidebar when it reaches the top, and after the sidebar's button by the
            // window's; before the buttons at the window's other end and a sidebar there.
            let leadingCard = merged && side == .leading ? card : nil
            let trailingCard = merged && side == .trailing ? card : nil
            let titleStart = max(leadingCard.map { $0.maxX + 16 } ?? 0, toolbar.leadingEnd + 16)
            let buttonsStart = hasButtons ? toolbar.trailingStart ?? size.width - 200 : size.width
            var titleEnd = min(trailingCard.map { $0.minX } ?? size.width, buttonsStart) - 16
            // And before the command center in the middle.
            if let center = toolbar.centerStart, center > titleStart { titleEnd = min(titleEnd, center - 16) }
            self.titleRow = CGRect(x: titleStart, y: 0, width: max(0, titleEnd - titleStart), height: titleBar)
            let statusStart = leadingCard.map { $0.maxX } ?? 0
            let statusEnd = trailingCard.map { $0.minX } ?? size.width
            self.statusBar = CGRect(x: statusStart, y: bottom, width: max(0, statusEnd - statusStart),
                                    height: size.height - bottom)
            return
        }
        let bar = 48 * model.settings.zoom
        let gap = Workbench.gap
        // In one card: the bar and the line before the sidebar; alone: the bar in its own card and a gap.
        let mergedInset = bar + 1
        let top = model.isArranging ? Self.arrangeBarHeight : 0
        func rect(inset: CGFloat) -> CGRect {
            CGRect(x: side == .leading ? inset : 0, y: top, width: max(0, size.width - inset), height: max(0, size.height - top))
        }
        var tree = rect(inset: mergedInset)
        var frames = model.workbench.frames(in: tree, showing: visible, gap: Double(gap))
        var merged = false
        if !model.isArranging, let sidebar = frames.panes[.sidebar] {
            let atEdge = side == .leading ? sidebar.minX <= tree.minX + 0.5 : sidebar.maxX >= tree.maxX - 0.5
            merged = atEdge && sidebar.minY <= tree.minY + 0.5 && sidebar.maxY >= tree.maxY - 0.5
        }
        if !merged {
            tree = rect(inset: bar + gap)
            frames = model.workbench.frames(in: tree, showing: visible, gap: Double(gap))
        }
        let barWidth = merged ? mergedInset : bar
        self.merged = merged
        self.tree = tree
        self.frames = frames
        self.activityBar = CGRect(x: side == .leading ? 0 : size.width - barWidth, y: 0, width: barWidth, height: size.height)
        let barInset = side == .leading ? barWidth + gap : 0
        self.arrangeBar = CGRect(x: barInset, y: 0, width: max(0, size.width - barWidth - gap),
                                 height: Self.arrangeBarHeight - gap)
    }

    /// Whether a divider draws a hairline (the macOS skin's panes touch): not along a sidebar that
    /// runs the window's height, which draws its own edge from the window's top to its bottom.
    /// (One that only ends at the sidebar, as between the editor and a panel below it, does.)
    func showsLine(_ divider: WorkbenchDivider) -> Bool {
        guard panesTouch, !frames.panes.isEmpty else { return false }
        guard merged, let sidebar = frames.panes[.sidebar] else { return true }
        let sideBySide = divider.axis == .horizontal
        let overlap = divider.rect.insetBy(dx: sideBySide ? -1 : 0, dy: sideBySide ? 0 : -1).intersection(sidebar)
        return (sideBySide ? overlap.height : overlap.width) <= 1
    }
}

extension View {
    /// Puts the view at `rect` of the workbench.
    func place(_ rect: CGRect) -> some View {
        frame(width: max(0, rect.width), height: max(0, rect.height))
            .position(x: rect.midX, y: rect.midY)
    }
}

/// The activity bar and the sidebar in one card, the bar on the window's side (Obsidianite).
private struct SidebarCard: View {
    let side: WorkbenchEdge

    var body: some View {
        HStack(spacing: 0) {
            if side == .trailing {
                SidebarPane().frame(maxWidth: .infinity)
                line
                ActivityBar()
            } else {
                ActivityBar()
                line
                SidebarPane().frame(maxWidth: .infinity)
            }
        }
        // The editor's dark, told apart only by the outline, as in VS Code.
        .workbenchCard(sidebar: true)
    }

    private var line: some View {
        Rectangle().fill(Color.themePaneBorder).frame(width: 1)
    }
}

/// The macOS skin's sidebar: solid, in the window's grey, its views as icons along its top. When
/// it runs the window's height (`edge` is its side) its top is under the window's buttons, its
/// content starts below, and a hairline runs the window's height where it meets the panes, as
/// Xcode's navigator does.
private struct NativeSidebarCard: View {
    let topInset: CGFloat
    var edge: WorkbenchEdge?

    var body: some View {
        VStack(spacing: 0) {
            NavigatorBar()
            SidebarPane().frame(maxHeight: .infinity)
        }
        .padding(.top, topInset)
        .padding(.horizontal, 4)
        .padding(.bottom, 6)
        .workbenchCard(sidebar: true)
        .overlay(alignment: edge == .trailing ? .leading : .trailing) {
            if edge != nil {
                Rectangle().fill(Color.themePaneBorder).frame(width: 1)
            }
        }
    }
}

/// The gap between two panes: drag it to resize them, double-click it for their first sizes.
/// An accent grip shows while the pointer is on it.
struct WorkbenchDividerView: View {
    @Environment(WorkspaceModel.self) private var model
    let divider: WorkbenchDivider
    /// A hairline between panes that touch (the macOS skin).
    var showsLine = false
    @State private var start: WorkbenchDivider?
    @State private var hovering = false

    var body: some View {
        let sideBySide = divider.axis == .horizontal
        let active = hovering || start != nil
        // A little wider than the gap, so it is easy to catch.
        let rect = divider.rect.insetBy(dx: sideBySide ? -1.5 : 0, dy: sideBySide ? 0 : -1.5)
        ZStack {
            Color.clear
            if showsLine {
                Rectangle()
                    .fill(Color.themePaneBorder)
                    .frame(width: sideBySide ? 1 : nil, height: sideBySide ? nil : 1)
            }
            Capsule()
                .fill(Color.themeAccent)
                .frame(width: sideBySide ? 4 : 36, height: sideBySide ? 36 : 4)
                .opacity(active ? 1 : 0)
                .animation(.easeOut(duration: 0.12), value: active)
        }
        .contentShape(Rectangle())
        .pointerStyle(sideBySide ? .columnResize : .rowResize)
        .onHover { hovering = $0 }
        .onTapGesture(count: 2) { model.workbench.resetSize(at: divider.path) }
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { drag in
                    let origin = start ?? divider
                    start = origin
                    let delta = Double(sideBySide ? drag.translation.width : drag.translation.height)
                    model.workbench.resize(origin, firstSize: origin.firstSize + delta)
                }
                .onEnded { _ in start = nil }
        )
        .accessibilityElement()
        .accessibilityLabel(sideBySide ? "Divider between panes side by side" : "Divider between panes above and below")
        .accessibilityValue("\(Int(divider.firstSize)) points")
        .accessibilityAdjustableAction { direction in
            let step = direction == .increment ? 20.0 : -20.0
            model.workbench.resize(divider, firstSize: divider.firstSize + step)
        }
        .place(rect)
    }
}

// MARK: Arrange mode

extension WorkbenchPane {
    var title: String {
        switch self {
        case .sidebar: "Sidebar"
        case .editor: "Editor"
        case .preview: "Preview"
        case .panel: "Panel"
        }
    }

    var symbol: String {
        switch self {
        case .sidebar: "sidebar.left"
        case .editor: "doc.text"
        case .preview: "doc.richtext"
        case .panel: "terminal"
        }
    }
}

extension WorkbenchEdge {
    var title: String {
        switch self {
        case .leading: "Left"
        case .trailing: "Right"
        case .top: "Top"
        case .bottom: "Bottom"
        }
    }
}

extension WorkbenchDrop {
    /// What the drop does, for the placeholder and VoiceOver.
    var title: String {
        switch self {
        case .swap(let pane): "Swap with \(pane.title)"
        case .dock(.window, let edge): "Along the window’s \(edge.title.lowercased()) edge"
        case .dock(.pane(let pane), let edge):
            switch edge {
            case .leading: "Left of \(pane.title)"
            case .trailing: "Right of \(pane.title)"
            case .top: "Above \(pane.title)"
            case .bottom: "Below \(pane.title)"
            }
        case .dock(.group, _): "Beside the editor"
        }
    }
}

/// The panes as cards (all four, hidden ones dimmed), which wiggle as icons on the iPhone's home
/// screen do. Drag one: over another's middle the two swap, over its outer thirds the card goes
/// beside it, near the window's edge along that edge; a placeholder shows where it would land.
private struct ArrangeLayer: View {
    @Environment(WorkspaceModel.self) private var model
    let frames: [WorkbenchPane: CGRect]
    let bounds: CGRect
    @State private var dragged: WorkbenchPane?
    @State private var translation: CGSize = .zero
    @State private var location: CGPoint?

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(WorkbenchPane.allCases, id: \.self) { pane in
                if let frame = frames[pane] {
                    ArrangeCard(pane: pane, isDragged: dragged == pane)
                        .offset(dragged == pane ? translation : .zero)
                        .gesture(drag(pane))
                        .place(frame)
                        .zIndex(dragged == pane ? 2 : 0)
                }
            }
            if let dragged, let drop = currentDrop,
               let target = model.arrangedLayout(moving: dragged, drop)
                .frames(in: bounds, showing: Set(WorkbenchPane.allCases), gap: Double(Workbench.gap)).panes[dragged] {
                DropPlaceholder(title: drop.title)
                    .place(target)
                    .zIndex(1)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .animation(.smooth(duration: 0.2), value: currentDrop)
    }

    private var currentDrop: WorkbenchDrop? {
        guard let dragged, let location else { return nil }
        return WorkbenchNode.drop(of: dragged, at: location, frames: frames, bounds: bounds)
    }

    private func drag(_ pane: WorkbenchPane) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named(WorkbenchGeometry.space))
            .onChanged { value in
                dragged = pane
                translation = value.translation
                location = value.location
            }
            .onEnded { value in
                let drop = WorkbenchNode.drop(of: pane, at: value.location, frames: frames, bounds: bounds)
                if let drop { model.drop(pane, drop) }
                withAnimation(.smooth(duration: 0.3)) {
                    dragged = nil
                    translation = .zero
                    location = nil
                }
            }
    }
}

private struct ArrangeCard: View {
    @Environment(WorkspaceModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let pane: WorkbenchPane
    let isDragged: Bool
    @State private var wiggle = false

    var body: some View {
        let shown = model.isShown(pane)
        let zoom = model.settings.zoom
        let shape = RoundedRectangle(cornerRadius: Workbench.cornerRadius + 2, style: .continuous)
        VStack(spacing: 6 * zoom) {
            Image(systemName: pane.symbol)
                .font(.system(size: 30 * zoom, weight: .light))
                .foregroundStyle(shown ? Color.themeAccent : Color.themeIcon)
            Text(pane.title).font(model.settings.font(15, weight: .semibold))
            Text(subtitle).font(model.settings.font(11)).foregroundStyle(.secondary)
        }
        .foregroundStyle(Color.themeText)
        .opacity(shown ? 1 : 0.5)
        .multilineTextAlignment(.center)
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(shape.fill(Color.themeBackground))
        .overlay(shape.strokeBorder(isDragged ? Color.themeAccent : Color.themePaneBorder,
                                    style: StrokeStyle(lineWidth: isDragged ? 2 : 1, dash: shown ? [] : [6, 4])))
        .overlay(alignment: .topTrailing) {
            if pane != .editor {
                Button { model.setShown(pane, !shown) } label: {
                    Image(systemName: shown ? "eye" : "eye.slash")
                        .font(model.settings.font(13))
                        .frame(width: 28 * zoom, height: 24 * zoom)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .foregroundStyle(Color.themeIcon)
                .help(shown ? "Hide the \(pane.title.lowercased())" : "Show the \(pane.title.lowercased())")
                .padding(6)
            }
        }
        .contentShape(shape)
        .scaleEffect(isDragged ? 1.02 : 0.97)
        .rotationEffect(.degrees(reduceMotion || isDragged ? 0 : (wiggle ? angle : -angle)))
        .shadow(color: .black.opacity(isDragged ? 0.35 : 0.15), radius: isDragged ? 16 : 4, y: isDragged ? 6 : 1)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: period).repeatForever(autoreverses: true)) { wiggle = true }
        }
        .contextMenu { moveMenu }
        .pointerStyle(.grabIdle)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(pane.title) pane, \(shown ? "shown" : "hidden"). \(subtitle)")
        .accessibilityHint("Drag onto another pane to swap, or onto its edge to put it beside. More moves in the actions.")
        .accessibilityActions {
            ForEach(WorkbenchPane.allCases.filter { $0 != pane }, id: \.self) { other in
                Button("Swap with \(other.title)") { model.drop(pane, .swap(other)) }
            }
            ForEach(WorkbenchEdge.allCases, id: \.self) { edge in
                Button("Move along the window’s \(edge.title.lowercased()) edge") { model.drop(pane, .dock(.window, edge)) }
            }
            if pane != .editor {
                Button(shown ? "Hide" : "Show") { model.setShown(pane, !shown) }
            }
        }
    }

    /// The wiggle: a small turn, smaller for a big card; each pane at its own pace.
    private var angle: Double { 0.5 }
    private var period: Double {
        switch pane {
        case .sidebar: 0.13
        case .editor: 0.15
        case .preview: 0.14
        case .panel: 0.12
        }
    }

    private var subtitle: String {
        let what: String
        switch pane {
        case .sidebar: what = model.sidebarMode.title
        case .editor: what = "Tabs and documents"
        case .preview: what = "The document as it will look"
        case .panel: what = model.bottomPanelTab.rawValue
        }
        return model.isShown(pane) ? what : "Hidden · \(what)"
    }

    @ViewBuilder private var moveMenu: some View {
        Menu("Swap With") {
            ForEach(WorkbenchPane.allCases.filter { $0 != pane }, id: \.self) { other in
                Button(other.title) { model.drop(pane, .swap(other)) }
            }
        }
        Menu("Move Beside") {
            ForEach(WorkbenchPane.allCases.filter { $0 != pane }, id: \.self) { other in
                Menu(other.title) {
                    Button("Left") { model.drop(pane, .dock(.pane(other), .leading)) }
                    Button("Right") { model.drop(pane, .dock(.pane(other), .trailing)) }
                    Button("Above") { model.drop(pane, .dock(.pane(other), .top)) }
                    Button("Below") { model.drop(pane, .dock(.pane(other), .bottom)) }
                }
            }
        }
        Menu("Move Along the Window") {
            ForEach(WorkbenchEdge.allCases, id: \.self) { edge in
                Button("\(edge.title) Edge") { model.drop(pane, .dock(.window, edge)) }
            }
        }
        if pane != .editor {
            Divider()
            Button(model.isShown(pane) ? "Hide \(pane.title)" : "Show \(pane.title)") { model.setShown(pane, !model.isShown(pane)) }
        }
    }
}

/// Where the dragged pane would land.
private struct DropPlaceholder: View {
    @Environment(WorkspaceModel.self) private var model
    let title: String

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Workbench.cornerRadius + 2, style: .continuous)
        Text(title)
            .font(model.settings.font(12, weight: .medium))
            .foregroundStyle(Color.themeAccent)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(.regularMaterial, in: Capsule())
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(shape.fill(Color.themeAccent.opacity(0.14)))
            .overlay(shape.strokeBorder(Color.themeAccent, style: StrokeStyle(lineWidth: 2, dash: [8, 5])))
    }
}

/// Arrange mode's bar: what to do, Undo, the saved arrangements, Save, Done.
private struct ArrangeBar: View {
    @Environment(WorkspaceModel.self) private var model

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Workbench.cornerRadius, style: .continuous)
        HStack(spacing: 12) {
            Image(systemName: "rectangle.3.group").foregroundStyle(Color.themeAccent)
            VStack(alignment: .leading, spacing: 1) {
                Text("Arrange Workspace").font(model.settings.font(12, weight: .semibold))
                Text("Drag a pane onto another to swap them, onto its edge to put it beside, or to the window’s edge")
                    .font(model.settings.font(11)).foregroundStyle(Color.themeText.opacity(0.65))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .layoutPriority(-1)
            Spacer(minLength: 8)
            Button("Undo") { model.undoArrangement() }
                .keyboardShortcut("z", modifiers: .command)
                .disabled(model.arrangeHistory.isEmpty)
            Menu("Arrangements") {
                ForEach(Array(model.arrangements.enumerated()), id: \.element.id) { index, saved in
                    Button(index < 4 ? "\(saved.name)  ⌘\(index + 1)" : saved.name) { model.apply(saved) }
                }
                Divider()
                Button("Save as New…") { model.arrangementNameRequest = .init(arrangement: nil, name: "") }
                if !model.arrangements.isEmpty {
                    Menu("Update with This Arrangement") {
                        ForEach(model.arrangements) { saved in
                            Button(saved.name) { model.updateArrangement(saved.id) }
                        }
                    }
                }
            }
            .fixedSize()
            Button("Save…") { model.arrangementNameRequest = .init(arrangement: nil, name: "") }
            Button("Done") { model.endArranging() }
                .keyboardShortcut(.defaultAction)
            // Esc leaves too: what was moved stays moved (Undo takes it back first).
            Button("") { model.endArranging() }
                .keyboardShortcut(.cancelAction)
                .frame(width: 0, height: 0)
                .opacity(0)
                .accessibilityHidden(true)
        }
        .font(model.settings.font(12))
        .foregroundStyle(Color.themeText)
        .controlSize(.small)
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(shape.fill(Color.themeBackground))
        .overlay(shape.strokeBorder(Color.themeAccent.opacity(0.6), lineWidth: 1))
    }
}
