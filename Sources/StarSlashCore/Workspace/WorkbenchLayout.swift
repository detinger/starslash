import CoreGraphics
import Foundation

// How the window's four big panes are arranged (TODO ▸ Arranging the workspace): a tree of
// splits whose leaves are the panes, each pane once. The app draws every pane at the frame the
// tree gives it, so a pane that moves keeps its views; arrange mode and saved arrangements change
// only the tree. Coordinates are SwiftUI's: y grows downward.

/// The four big panes an arrangement places.
public enum WorkbenchPane: String, Codable, CaseIterable, Sendable {
    case sidebar, editor, preview, panel

    /// The editor and the preview take the window's spare room; the sidebar and the panel keep
    /// their size when the window grows, as in VS Code.
    public var grows: Bool { self == .editor || self == .preview }

    /// The smallest size along an axis, in points.
    public func minimum(_ axis: WorkbenchAxis) -> Double {
        switch (self, axis) {
        case (.sidebar, .horizontal): 180
        case (.sidebar, .vertical): 120
        case (.editor, .horizontal): 280
        case (.editor, .vertical): 160
        case (.preview, .horizontal): 240
        case (.preview, .vertical): 120
        case (.panel, .horizontal): 260
        case (.panel, .vertical): 100
        }
    }

    /// The size a pane that keeps its size has until it is resized.
    public func standardSize(_ axis: WorkbenchAxis) -> Double {
        switch (self, axis) {
        case (.sidebar, .horizontal): 260
        case (.sidebar, .vertical): 240
        case (.panel, .horizontal): 480
        case (.panel, .vertical): 260
        case (_, .horizontal): 480
        case (_, .vertical): 300
        }
    }
}

public enum WorkbenchAxis: String, Codable, Sendable {
    /// Side by side.
    case horizontal
    /// One above the other.
    case vertical
}

public enum WorkbenchEdge: String, Codable, CaseIterable, Sendable {
    case leading, trailing, top, bottom

    public var axis: WorkbenchAxis { self == .leading || self == .trailing ? .horizontal : .vertical }
    /// Whether a pane put at this edge is the first side of its split.
    public var isFirst: Bool { self == .leading || self == .top }
}

/// One step from a split into one of its sides; a path of them names a node from the root.
public enum WorkbenchSide: Sendable, Hashable { case first, second }
public typealias WorkbenchPath = [WorkbenchSide]

public indirect enum WorkbenchNode: Equatable, Sendable {
    case pane(WorkbenchPane)
    case split(WorkbenchSplit)
}

public struct WorkbenchSplit: Codable, Equatable, Sendable {
    public var axis: WorkbenchAxis
    public var first: WorkbenchNode
    public var second: WorkbenchNode
    /// The first side's share of the room when both sides grow, or neither does.
    public var fraction: Double
    /// The size along the axis of the side that keeps its size beside one that grows (the
    /// sidebar or the panel beside the editor); nil: that side's standard size.
    public var fixedSize: Double?

    public init(_ axis: WorkbenchAxis, _ first: WorkbenchNode, _ second: WorkbenchNode,
                fraction: Double = 0.5, fixedSize: Double? = nil) {
        self.axis = axis
        self.first = first
        self.second = second
        self.fraction = fraction
        self.fixedSize = fixedSize
    }

    subscript(side: WorkbenchSide) -> WorkbenchNode {
        get { side == .first ? first : second }
        set { if side == .first { first = newValue } else { second = newValue } }
    }
}

/// Where a moved pane goes beside: one pane, the whole window, or the largest part of the
/// window that holds one pane and not another (the panel beside the editor and the preview,
/// leaving the sidebar its full height).
public enum WorkbenchTarget: Equatable, Sendable {
    case pane(WorkbenchPane)
    case window
    case group(WorkbenchPane, without: WorkbenchPane)
}

/// What dropping a dragged pane does in arrange mode.
public enum WorkbenchDrop: Equatable, Sendable {
    /// The two panes change places.
    case swap(WorkbenchPane)
    /// The pane goes beside the target, at that edge of it.
    case dock(WorkbenchTarget, WorkbenchEdge)
}

// MARK: The tree

extension WorkbenchNode {
    /// The usual window: the sidebar along the leading edge, the editor with the preview beside it,
    /// and the panel below them (or beside them).
    public static func standard(panel: WorkbenchEdge = .bottom, sidebarWidth: Double? = nil,
                                panelSize: Double? = nil, previewFraction: Double = 0.5) -> WorkbenchNode {
        let editor = WorkbenchNode.split(.init(.horizontal, .pane(.editor), .pane(.preview), fraction: previewFraction))
        let main = WorkbenchNode.split(.init(panel.axis, panel.isFirst ? .pane(.panel) : editor,
                                             panel.isFirst ? editor : .pane(.panel), fixedSize: panelSize))
        return .split(.init(.horizontal, .pane(.sidebar), main, fixedSize: sidebarWidth))
    }

    /// The panes, leading and top first.
    public var panes: [WorkbenchPane] {
        switch self {
        case .pane(let pane): [pane]
        case .split(let split): split.first.panes + split.second.panes
        }
    }

    public func contains(_ pane: WorkbenchPane) -> Bool {
        switch self {
        case .pane(let shown): shown == pane
        case .split(let split): split.first.contains(pane) || split.second.contains(pane)
        }
    }

    public func path(of pane: WorkbenchPane) -> WorkbenchPath? {
        switch self {
        case .pane(let shown): return shown == pane ? [] : nil
        case .split(let split):
            if let path = split.first.path(of: pane) { return [.first] + path }
            if let path = split.second.path(of: pane) { return [.second] + path }
            return nil
        }
    }

    public subscript(path: WorkbenchPath) -> WorkbenchNode? {
        guard let step = path.first else { return self }
        guard case .split(let split) = self else { return nil }
        return split[step][Array(path.dropFirst())]
    }

    /// Puts `node` at `path` (which must exist).
    mutating func replace(at path: WorkbenchPath, with node: WorkbenchNode) {
        guard let step = path.first else { self = node; return }
        guard case .split(var split) = self else { return }
        split[step].replace(at: Array(path.dropFirst()), with: node)
        self = .split(split)
    }

    /// The split at `path`, changed by `change`.
    mutating func updateSplit(at path: WorkbenchPath, _ change: (inout WorkbenchSplit) -> Void) {
        guard case .split(var split)? = self[path] else { return }
        change(&split)
        replace(at: path, with: .split(split))
    }

    /// Without `pane`: its split gives way to the other side. Nil when the node is that pane.
    public func removing(_ pane: WorkbenchPane) -> WorkbenchNode? {
        switch self {
        case .pane(let shown):
            return shown == pane ? nil : self
        case .split(var split):
            guard let first = split.first.removing(pane) else { return split.second }
            guard let second = split.second.removing(pane) else { return first }
            split.first = first
            split.second = second
            return .split(split)
        }
    }

    /// `a` and `b` change places; every split keeps its sizes.
    public func swapping(_ a: WorkbenchPane, _ b: WorkbenchPane) -> WorkbenchNode {
        switch self {
        case .pane(let pane):
            return .pane(pane == a ? b : pane == b ? a : pane)
        case .split(var split):
            split.first = split.first.swapping(a, b)
            split.second = split.second.swapping(a, b)
            return .split(split)
        }
    }

    /// `pane` moved beside `target`, at its `edge`. `fixedSize` is its size there when it keeps
    /// its size (nil: its standard size).
    public func docking(_ pane: WorkbenchPane, beside target: WorkbenchTarget, at edge: WorkbenchEdge,
                        fixedSize: Double? = nil) -> WorkbenchNode {
        if target == .pane(pane) { return self }
        guard let rest = removing(pane), let path = rest.path(of: target) else { return self }
        let moved = WorkbenchNode.pane(pane)
        let beside = rest[path] ?? rest
        var result = rest
        result.replace(at: path, with: .split(.init(edge.axis, edge.isFirst ? moved : beside,
                                                    edge.isFirst ? beside : moved, fixedSize: fixedSize)))
        return result
    }

    /// The node a target names.
    public func path(of target: WorkbenchTarget) -> WorkbenchPath? {
        switch target {
        case .pane(let pane):
            return path(of: pane)
        case .window:
            return []
        case .group(let pane, let excluded):
            guard contains(pane) else { return nil }
            var path: WorkbenchPath = []
            var node = self
            while node.contains(excluded), case .split(let split) = node {
                let side: WorkbenchSide = split.first.contains(pane) ? .first : .second
                path.append(side)
                node = split[side]
            }
            return path
        }
    }

    /// The tree after a drop in arrange mode.
    public func applying(_ drop: WorkbenchDrop, moving pane: WorkbenchPane, fixedSize: Double? = nil) -> WorkbenchNode {
        switch drop {
        case .swap(let other): swapping(pane, other)
        case .dock(let target, let edge): docking(pane, beside: target, at: edge, fixedSize: fixedSize)
        }
    }

    /// Which edge of its neighbour `pane` is at (the panel below the editor: `.bottom`).
    public func edge(of pane: WorkbenchPane) -> WorkbenchEdge? {
        guard let path = path(of: pane), let last = path.last,
              case .split(let split)? = self[Array(path.dropLast())] else { return nil }
        switch split.axis {
        case .horizontal: return last == .first ? .leading : .trailing
        case .vertical: return last == .first ? .top : .bottom
        }
    }

    /// The size kept for `pane` beside a side that grows, and the axis it is along.
    public func keptSize(of pane: WorkbenchPane) -> (axis: WorkbenchAxis, size: Double)? {
        guard let path = path(of: pane), !path.isEmpty,
              case .split(let split)? = self[Array(path.dropLast())], let size = split.fixedSize else { return nil }
        return (split.axis, size)
    }

    /// Back to the standard size: half each, or the standard size of the side that keeps it.
    public mutating func resetSize(at path: WorkbenchPath) {
        updateSplit(at: path) { split in
            split.fraction = 0.5
            split.fixedSize = nil
        }
    }

    /// Which side of the window `pane` is on: from the outermost side-by-side split above it.
    public func horizontalSide(of pane: WorkbenchPane) -> WorkbenchEdge {
        guard let path = path(of: pane) else { return .leading }
        var node = self
        for step in path {
            guard case .split(let split) = node else { break }
            if split.axis == .horizontal { return step == .first ? .leading : .trailing }
            node = split[step]
        }
        return .leading
    }

    /// The same tree with each pane exactly once and sizes in range: a hand-edited or older
    /// store never shows a pane twice or loses one.
    public func normalized() -> WorkbenchNode {
        var seen = Set<WorkbenchPane>()
        func clean(_ node: WorkbenchNode) -> WorkbenchNode? {
            switch node {
            case .pane(let pane):
                return seen.insert(pane).inserted ? node : nil
            case .split(var split):
                let first = clean(split.first)
                let second = clean(split.second)
                guard let first else { return second }
                guard let second else { return first }
                split.first = first
                split.second = second
                split.fraction = split.fraction.isFinite ? min(max(split.fraction, 0.05), 0.95) : 0.5
                if let size = split.fixedSize, !size.isFinite || size < 0 { split.fixedSize = nil }
                return .split(split)
            }
        }
        var node = clean(self) ?? .pane(.editor)
        for pane in WorkbenchPane.allCases where !node.contains(pane) {
            switch pane {
            case .editor: node = node.docking(.editor, beside: .window, at: .trailing)
            case .sidebar: node = node.docking(.sidebar, beside: .window, at: .leading)
            case .preview: node = node.docking(.preview, beside: .pane(.editor), at: .trailing)
            case .panel: node = node.docking(.panel, beside: .group(.editor, without: .sidebar), at: .bottom)
            }
        }
        return node
    }
}

extension WorkbenchNode: Codable {
    private enum CodingKeys: String, CodingKey { case pane, split }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let pane = try container.decodeIfPresent(WorkbenchPane.self, forKey: .pane) {
            self = .pane(pane)
        } else {
            self = .split(try container.decode(WorkbenchSplit.self, forKey: .split))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .pane(let pane): try container.encode(pane, forKey: .pane)
        case .split(let split): try container.encode(split, forKey: .split)
        }
    }
}

// MARK: Frames

/// Where each shown pane is, and the dividers between them.
public struct WorkbenchFrames: Equatable, Sendable {
    public var panes: [WorkbenchPane: CGRect] = [:]
    public var dividers: [WorkbenchDivider] = []
}

/// The gap between the two sides of a split, which resizes them when dragged.
public struct WorkbenchDivider: Equatable, Sendable {
    public enum Sizing: Sendable { case fraction, firstFixed, secondFixed }
    /// The split it divides.
    public var path: WorkbenchPath
    public var axis: WorkbenchAxis
    /// Where it is grabbed: the gap between the sides.
    public var rect: CGRect
    /// The first side's size along the axis, and the sizes it may take.
    public var firstSize: Double
    public var firstRange: ClosedRange<Double>
    /// The room for both sides, without the gap.
    public var room: Double
    public var sizing: Sizing
}

extension WorkbenchNode {
    /// The frames of the panes in `visible`, in `rect`, with `gap` between neighbours. A pane
    /// left out gives its room to the other side of its split. `minimumWidths` raises a pane's
    /// smallest width (the macOS skin's sidebar, which must hold the toolbar's buttons above it).
    public func frames(in rect: CGRect, showing visible: Set<WorkbenchPane>, gap: Double,
                       minimumWidths: [WorkbenchPane: Double] = [:]) -> WorkbenchFrames {
        var frames = WorkbenchFrames()
        let sizes = Minimums(visible: visible, gap: gap, widths: minimumWidths)
        place(in: rect, path: [], sizes: sizes, into: &frames)
        return frames
    }

    /// The tree with a divider moved: the first side `firstSize` long (kept in its range).
    public mutating func resize(_ divider: WorkbenchDivider, firstSize: Double) {
        let size = min(max(firstSize, divider.firstRange.lowerBound), divider.firstRange.upperBound)
        updateSplit(at: divider.path) { split in
            switch divider.sizing {
            case .fraction: split.fraction = divider.room > 0 ? size / divider.room : 0.5
            case .firstFixed: split.fixedSize = size.rounded()
            case .secondFixed: split.fixedSize = (divider.room - size).rounded()
            }
        }
    }

    func shows(_ visible: Set<WorkbenchPane>) -> Bool {
        switch self {
        case .pane(let pane): visible.contains(pane)
        case .split(let split): split.first.shows(visible) || split.second.shows(visible)
        }
    }

    func grows(_ visible: Set<WorkbenchPane>) -> Bool {
        switch self {
        case .pane(let pane): pane.grows && visible.contains(pane)
        case .split(let split): split.first.grows(visible) || split.second.grows(visible)
        }
    }

    /// What `place` lays out by: the shown panes, the gap between them, and raised minimum widths.
    private struct Minimums {
        let visible: Set<WorkbenchPane>
        let gap: Double
        let widths: [WorkbenchPane: Double]

        func of(_ pane: WorkbenchPane, _ axis: WorkbenchAxis) -> Double {
            let own = pane.minimum(axis)
            return axis == .horizontal ? max(own, widths[pane] ?? 0) : own
        }
    }

    /// The smallest size of the shown panes along `axis`, gaps included.
    private func minimum(_ axis: WorkbenchAxis, _ sizes: Minimums) -> Double {
        switch self {
        case .pane(let pane):
            return sizes.visible.contains(pane) ? sizes.of(pane, axis) : 0
        case .split(let split):
            let first = split.first.minimum(axis, sizes)
            let second = split.second.minimum(axis, sizes)
            guard split.first.shows(sizes.visible), split.second.shows(sizes.visible) else { return max(first, second) }
            return split.axis == axis ? first + sizes.gap + second : max(first, second)
        }
    }

    /// The standard size of a side that keeps its size: its first shown pane's.
    func standardSize(_ axis: WorkbenchAxis, _ visible: Set<WorkbenchPane>) -> Double {
        (panes.first(where: visible.contains) ?? panes[0]).standardSize(axis)
    }

    private func place(in rect: CGRect, path: WorkbenchPath, sizes: Minimums, into frames: inout WorkbenchFrames) {
        let visible = sizes.visible, gap = sizes.gap
        switch self {
        case .pane(let pane):
            if visible.contains(pane) { frames.panes[pane] = rect }
        case .split(let split):
            let showsFirst = split.first.shows(visible)
            let showsSecond = split.second.shows(visible)
            guard showsFirst, showsSecond else {
                if showsFirst { split.first.place(in: rect, path: path + [.first], sizes: sizes, into: &frames) }
                if showsSecond { split.second.place(in: rect, path: path + [.second], sizes: sizes, into: &frames) }
                return
            }
            let horizontal = split.axis == .horizontal
            let length = Double(horizontal ? rect.width : rect.height)
            let room = max(0, length - gap)
            let minFirst = split.first.minimum(split.axis, sizes)
            let minSecond = split.second.minimum(split.axis, sizes)
            let growsFirst = split.first.grows(visible)
            let growsSecond = split.second.grows(visible)
            let sizing: WorkbenchDivider.Sizing = growsFirst == growsSecond ? .fraction
                : growsFirst ? .secondFixed : .firstFixed
            var size: Double
            switch sizing {
            case .fraction: size = split.fraction * room
            case .firstFixed: size = split.fixedSize ?? split.first.standardSize(split.axis, visible)
            case .secondFixed: size = room - (split.fixedSize ?? split.second.standardSize(split.axis, visible))
            }
            // Too small a window for both minimums: each side shrinks in proportion.
            let range: ClosedRange<Double> = minFirst + minSecond <= room
                ? minFirst...(room - minSecond)
                : { let share = minFirst + minSecond > 0 ? room * minFirst / (minFirst + minSecond) : room / 2
                    return share...share }()
            size = min(max(size, range.lowerBound), range.upperBound).rounded()
            let firstRect: CGRect
            let gapRect: CGRect
            let secondRect: CGRect
            if horizontal {
                firstRect = CGRect(x: rect.minX, y: rect.minY, width: size, height: rect.height)
                gapRect = CGRect(x: rect.minX + size, y: rect.minY, width: min(gap, length), height: rect.height)
                secondRect = CGRect(x: rect.minX + size + gap, y: rect.minY, width: max(0, room - size), height: rect.height)
            } else {
                firstRect = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: size)
                gapRect = CGRect(x: rect.minX, y: rect.minY + size, width: rect.width, height: min(gap, length))
                secondRect = CGRect(x: rect.minX, y: rect.minY + size + gap, width: rect.width, height: max(0, room - size))
            }
            frames.dividers.append(WorkbenchDivider(path: path, axis: split.axis, rect: gapRect, firstSize: size,
                                                    firstRange: range, room: room, sizing: sizing))
            split.first.place(in: firstRect, path: path + [.first], sizes: sizes, into: &frames)
            split.second.place(in: secondRect, path: path + [.second], sizes: sizes, into: &frames)
        }
    }
}

// MARK: Arrange mode

extension WorkbenchNode {
    /// What dropping `pane` at `point` would do, from the panes' frames as they are: within
    /// `edgeBand` of the window's edge, the pane goes along that edge; on another pane, its middle
    /// swaps the two and its outer thirds put the pane beside it on that side. Nil over the pane
    /// itself or outside every pane.
    public static func drop(of pane: WorkbenchPane, at point: CGPoint, frames: [WorkbenchPane: CGRect],
                            bounds: CGRect, edgeBand: Double = 28) -> WorkbenchDrop? {
        guard bounds.contains(point) else { return nil }
        let edges: [(WorkbenchEdge, Double)] = [
            (.leading, Double(point.x - bounds.minX)), (.trailing, Double(bounds.maxX - point.x)),
            (.top, Double(point.y - bounds.minY)), (.bottom, Double(bounds.maxY - point.y)),
        ]
        if let nearest = edges.min(by: { $0.1 < $1.1 }), nearest.1 < edgeBand {
            return .dock(.window, nearest.0)
        }
        guard let hit = frames.first(where: { $0.value.contains(point) }), hit.key != pane,
              hit.value.width > 0, hit.value.height > 0 else { return nil }
        let (target, frame) = (hit.key, hit.value)
        let x = Double((point.x - frame.minX) / frame.width)
        let y = Double((point.y - frame.minY) / frame.height)
        let sides: [(WorkbenchEdge, Double)] = [(.leading, x), (.trailing, 1 - x), (.top, y), (.bottom, 1 - y)]
        let nearest = sides.min { $0.1 < $1.1 }!
        return nearest.1 < 1.0 / 3 ? .dock(.pane(target), nearest.0) : .swap(target)
    }
}

// MARK: Arrangements

/// A whole arrangement: the tree, which panes show, and what the sidebar and the panel show (the
/// app's names for its views, kept as text).
public struct WorkbenchArrangement: Codable, Equatable, Sendable {
    public var layout: WorkbenchNode
    /// Panes not shown; never the editor.
    public var hidden: Set<WorkbenchPane>
    public var sidebarView: String?
    public var panelView: String?

    public init(layout: WorkbenchNode, hidden: Set<WorkbenchPane> = [], sidebarView: String? = nil,
                panelView: String? = nil) {
        self.layout = layout.normalized()
        self.hidden = hidden.subtracting([.editor])
        self.sidebarView = sidebarView
        self.panelView = panelView
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(layout: try container.decode(WorkbenchNode.self, forKey: .layout),
                  hidden: Set(try container.decodeIfPresent([WorkbenchPane].self, forKey: .hidden) ?? []),
                  sidebarView: try container.decodeIfPresent(String.self, forKey: .sidebarView),
                  panelView: try container.decodeIfPresent(String.self, forKey: .panelView))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(layout, forKey: .layout)
        // In a stable order, so an unchanged arrangement writes the same file.
        try container.encode(WorkbenchPane.allCases.filter(hidden.contains), forKey: .hidden)
        try container.encodeIfPresent(sidebarView, forKey: .sidebarView)
        try container.encodeIfPresent(panelView, forKey: .panelView)
    }

    private enum CodingKeys: String, CodingKey { case layout, hidden, sidebarView, panelView }
}

/// A saved arrangement: View ▸ Arrangements, the first four on ⌘1–⌘4.
public struct NamedArrangement: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var arrangement: WorkbenchArrangement

    public init(id: UUID = UUID(), name: String, arrangement: WorkbenchArrangement) {
        self.id = id
        self.name = name
        self.arrangement = arrangement
    }

    /// The four the app starts with (the layouts ⌘1–⌘4 always had), on `layout`: Writing (the
    /// editor alone), Research (explorer and preview), Publishing (outline and preview) and Agent
    /// (explorer and terminal, the panel at `agentPanel` of the editor).
    public static func defaults(on layout: WorkbenchNode, agentPanel: WorkbenchEdge = .trailing) -> [NamedArrangement] {
        let agentLayout = layout.edge(of: .panel) == agentPanel ? layout
            : layout.docking(.panel, beside: .group(.editor, without: .sidebar), at: agentPanel)
        return [
            NamedArrangement(name: "Writing", arrangement: .init(layout: layout, hidden: [.sidebar, .preview, .panel])),
            NamedArrangement(name: "Research", arrangement: .init(layout: layout, hidden: [.panel], sidebarView: "explorer")),
            NamedArrangement(name: "Publishing", arrangement: .init(layout: layout, hidden: [.panel], sidebarView: "outline")),
            NamedArrangement(name: "Agent", arrangement: .init(layout: agentLayout, hidden: [.preview],
                                                                sidebarView: "explorer", panelView: "terminal")),
        ]
    }
}
