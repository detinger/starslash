import Foundation

/// One of the two panes of a `SplitPanes`.
public enum SplitPane: String, Codable, Sendable, CaseIterable {
    /// Left (or top).
    case first
    /// Right (or bottom).
    case second

    public var other: SplitPane { self == .first ? .second : .first }
}

/// Two panes side by side, each showing one item of a workspace's list (WORKTREE-SPEC §12,
/// stage 6): the split editor shows two of the workspace's open documents, the split terminal
/// panel two of its terminals. The focused pane's item is the active one (the preview, outline and
/// status bar follow it; keys go to it).
///
/// An item shows in at most one pane. Each open document has exactly one editor, a text view on
/// the session's one buffer (AGENTS.md invariant 2), and each terminal exactly one Ghostty
/// surface, which owns its PTY; a view can be in one place only. Showing an item the other pane
/// shows therefore focuses that pane instead of putting it in both.
///
/// A pane may be empty (a split made with a single tab). When the item a pane shows goes away
/// (its tab or terminal is closed), the split ends and the other pane's item is shown alone.
public struct SplitPanes<Item: Hashable & Sendable>: Equatable, Sendable {
    public typealias Pane = SplitPane

    public private(set) var first: Item?
    public private(set) var second: Item?
    public private(set) var focused: Pane

    /// An item given for both panes is kept in the first only.
    public init(first: Item?, second: Item?, focused: Pane = .first) {
        self.first = first
        self.second = second == first ? nil : second
        self.focused = focused
    }

    /// Splitting a view that shows `active` among `items` (tab order): the new second pane shows
    /// the item after `active` (before it, for the last one), or nothing when there is no other,
    /// and takes the focus, as a new split does in VS Code.
    public static func splitting(_ active: Item?, among items: [Item]) -> SplitPanes {
        var next: Item?
        if let active, let index = items.firstIndex(of: active) {
            next = items[(index + 1)...].first ?? items[..<index].last
        } else {
            next = items.first { $0 != active }
        }
        return SplitPanes(first: active, second: next, focused: .second)
    }

    public subscript(pane: Pane) -> Item? {
        pane == .first ? first : second
    }

    /// Callers have checked that the other pane does not show `item`.
    private mutating func put(_ item: Item?, in pane: Pane) {
        if pane == .first { first = item } else { second = item }
    }

    /// The focused pane's item.
    public var active: Item? { self[focused] }
    /// The other pane's item.
    public var other: Item? { self[focused.other] }
    /// What the panes show, first pane first.
    public var items: [Item] { [first, second].compactMap { $0 } }

    public func pane(showing item: Item) -> Pane? {
        if first == item { return .first }
        if second == item { return .second }
        return nil
    }

    /// Shows `item` in the focused pane, or focuses the pane that already shows it. Nil empties
    /// the focused pane.
    public mutating func show(_ item: Item?) {
        if let item, let pane = pane(showing: item) {
            focused = pane
        } else {
            put(item, in: focused)
        }
    }

    public mutating func focus(_ pane: Pane) {
        focused = pane
    }

    /// `old` became `new` (a document saved under another name, a stopped terminal started again):
    /// the pane that showed `old` shows `new`.
    public mutating func replace(_ old: Item, with new: Item) {
        guard let pane = pane(showing: old), self.pane(showing: new) == nil else { return }
        put(new, in: pane)
    }

    /// What closing `item` (its tab or terminal) does to the split.
    public enum Removal: Equatable, Sendable {
        /// No pane shows it: the split stays as it is.
        case unaffected
        /// A pane showed it: the split ends and the other pane's item, if any, is shown alone.
        case unsplit(remaining: Item?)
    }

    public func removing(_ item: Item) -> Removal {
        guard let pane = pane(showing: item) else { return .unaffected }
        return .unsplit(remaining: self[pane.other])
    }

    /// The item shown alone after closing `pane` (the pane goes, its item stays open): the other
    /// pane's, or this one's when the other is empty.
    public func remaining(closing pane: Pane) -> Item? {
        self[pane.other] ?? self[pane]
    }

    /// The same split over other items (paths for storing, open documents when restoring). An item
    /// `transform` has no counterpart for leaves its pane empty.
    public func map<T: Hashable & Sendable>(_ transform: (Item) -> T?) -> SplitPanes<T> {
        SplitPanes<T>(first: first.flatMap(transform), second: second.flatMap(transform), focused: focused)
    }
}

extension SplitPanes: Codable where Item: Codable {
    private enum CodingKeys: String, CodingKey { case first, second, focused }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // Through the initializer, so a hand edit naming one item twice cannot show it twice.
        self.init(first: try container.decodeIfPresent(Item.self, forKey: .first),
                  second: try container.decodeIfPresent(Item.self, forKey: .second),
                  focused: try container.decodeIfPresent(Pane.self, forKey: .focused) ?? .first)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(first, forKey: .first)
        try container.encodeIfPresent(second, forKey: .second)
        try container.encode(focused, forKey: .focused)
    }
}
