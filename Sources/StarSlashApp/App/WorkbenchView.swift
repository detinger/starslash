import AppKit
import StarSlashCore
import SwiftUI

/// The window's panes, each at the frame the arrangement gives it (`WorkbenchNode.frames`): the
/// activity bar along the sidebar's side of the window, the sidebar, editor, preview and panel as
/// cards, and the dividers between them. Every pane keeps its place in the view tree wherever it
/// is shown, so moving one keeps its views (the editor's text view, the one preview, terminals).
/// In arrange mode the panes are cards to drag instead (`ArrangeLayer`).
struct WorkbenchView: View {
    @Environment(WorkspaceModel.self) private var model

    var body: some View {
        GeometryReader { geometry in
            let layout = WorkbenchGeometry(model: model, size: geometry.size)
            ZStack(alignment: .topLeading) {
                if model.isArranging {
                    ActivityBar()
                        .padding(Workbench.native ? 6 : 0)
                        .workbenchCard(sidebar: true)
                        .disabled(true)
                        .opacity(0.5)
                        .place(layout.activityBar)
                    ArrangeLayer(frames: layout.frames.panes, bounds: layout.tree)
                } else {
                    if layout.merged, let sidebar = layout.frames.panes[.sidebar] {
                        // One card, as the activity bar and sidebar always were at the window's edge.
                        SidebarCard(side: layout.side)
                            .place(layout.activityBar.union(sidebar))
                    } else {
                        ActivityBar()
                            .padding(Workbench.native ? 6 : 0)
                            .workbenchCard(sidebar: true)
                            .place(layout.activityBar)
                        if let sidebar = layout.frames.panes[.sidebar] {
                            SidebarPane()
                                .padding(Workbench.native ? 6 : 0)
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
                    WorkbenchDividerView(divider: divider)
                }
            }
            .coordinateSpace(.named(WorkbenchGeometry.space))
            .overlay(alignment: .top) {
                if model.isArranging {
                    ArrangeBar()
                        .frame(height: WorkbenchGeometry.arrangeBarHeight - Workbench.gap)
                        .padding(.leading, layout.side == .leading ? layout.activityBar.width + Workbench.gap : 0)
                        .padding(.trailing, layout.side == .trailing ? layout.activityBar.width + Workbench.gap : 0)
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
    /// The side of the window the activity bar is on: the sidebar's.
    let side: WorkbenchEdge
    let activityBar: CGRect
    /// The activity bar and the sidebar in one card: the sidebar spans the window's height at the
    /// activity bar's side.
    let merged: Bool
    /// Where the arrangement's panes go.
    let tree: CGRect
    let frames: WorkbenchFrames

    @MainActor
    init(model: WorkspaceModel, size: CGSize) {
        let native = Workbench.native
        let bar = 48 * model.settings.zoom
        let gap = Workbench.gap
        let side = model.workbench.horizontalSide(of: .sidebar)
        let visible = model.shownPanes
        // In one card: the bar, the card's padding and the line before the sidebar; alone: the
        // bar in its own card and a gap.
        let mergedInset = bar + (native ? 6 : 0) + (native ? 0.5 : 1)
        let aloneWidth = bar + (native ? 12 : 0)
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
            tree = rect(inset: aloneWidth + gap)
            frames = model.workbench.frames(in: tree, showing: visible, gap: Double(gap))
        }
        let barWidth = merged ? mergedInset : aloneWidth
        self.side = side
        self.merged = merged
        self.tree = tree
        self.frames = frames
        self.activityBar = CGRect(x: side == .leading ? 0 : size.width - barWidth, y: 0, width: barWidth, height: size.height)
    }
}

extension View {
    /// Puts the view at `rect` of the workbench.
    func place(_ rect: CGRect) -> some View {
        frame(width: max(0, rect.width), height: max(0, rect.height))
            .position(x: rect.midX, y: rect.midY)
    }
}

/// The activity bar and the sidebar in one card, the bar on the window's side.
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
        // Obsidianite: the editor's dark, told apart only by the outline, as in VS Code. macOS:
        // a floating glass panel, its content inset from the glass edge.
        .padding(Workbench.native ? 6 : 0)
        .workbenchCard(sidebar: true)
    }

    @ViewBuilder private var line: some View {
        if Workbench.native {
            Rectangle().fill(Color.themePaneBorder.opacity(0.5)).frame(width: 0.5).padding(.vertical, 12)
        } else {
            Rectangle().fill(Color.themePaneBorder).frame(width: 1)
        }
    }
}

/// The gap between two panes: drag it to resize them, double-click it for their first sizes.
/// An accent grip shows while the pointer is on it.
struct WorkbenchDividerView: View {
    @Environment(WorkspaceModel.self) private var model
    let divider: WorkbenchDivider
    @State private var start: WorkbenchDivider?
    @State private var hovering = false

    var body: some View {
        let sideBySide = divider.axis == .horizontal
        let active = hovering || start != nil
        // A little wider than the gap, so it is easy to catch.
        let rect = divider.rect.insetBy(dx: sideBySide ? -1.5 : 0, dy: sideBySide ? 0 : -1.5)
        ZStack {
            Color.clear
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
