import Foundation

/// Editing rules for Markdown lists and blockquotes (PLAN.md §3, "list continuation"), as pure
/// functions over line text so the editor stays thin and the behaviour is testable.
///
/// - Return in a list item continues the list: same indentation and bullet, the next number for
///   ordered items, an unchecked `[ ]` for task items, and `> ` for blockquotes.
/// - Return on an item with no text ends the list (the marker is removed).
/// - Tab nests an item under the previous one, Shift-Tab moves it out one level. Nesting aligns
///   the item with the text of its new parent, which Pandoc requires (Fixtures/README.md, "List
///   nesting"), rather than a fixed four spaces.
///
/// Nothing applies inside fenced code blocks or on thematic breaks such as `* * *`. Offsets are
/// UTF-16, like NSString and NSTextView.
public enum MarkdownListEditing {
    /// A parsed list item or blockquote line.
    public struct LinePrefix: Equatable, Sendable {
        public enum Kind: Equatable, Sendable {
            case bullet(Character)
            /// Number and delimiter ("." or ")").
            case ordered(Int, Character)
            case quote
        }
        public var kind: Kind
        /// Leading whitespace before the marker (or the whole `> > ` run for quotes).
        public var indent: String
        /// Whitespace between the marker and the text (at least one character for list items).
        public var spacing: String
        /// `[ ]`, `[x]` … including its trailing space, or nil.
        public var task: String?
        /// UTF-16 offset where the item's text starts (after marker, spacing and task box).
        public var contentStart: Int
        /// True when nothing but whitespace follows the prefix.
        public var isEmpty: Bool

        /// Width of indent + marker + spacing: where nested content must start.
        public var contentColumn: Int { (indent as NSString).length + (marker as NSString).length + (spacing as NSString).length }

        public var marker: String {
            switch kind {
            case .bullet(let c): String(c)
            case .ordered(let n, let d): "\(n)\(d)"
            case .quote: ""
            }
        }
    }

    public enum NewlineAction: Equatable, Sendable {
        /// Insert this text at the caret instead of a plain newline.
        case insert(String)
        /// Replace the whole line (without its newline) with this text: ends the list or quote.
        case replaceLine(String)
    }

    public struct LineEdit: Equatable, Sendable {
        /// The line's new text.
        public var text: String
        /// How far the caret moves (UTF-16), so it stays on the same character.
        public var caretDelta: Int
    }

    static let listPattern = try! NSRegularExpression(pattern: #"^([ \t]*)([-*+]|\d{1,9}[.)])([ \t]+|$)(\[[ xX]\](?:[ \t]+|$))?"#)
    static let quotePattern = try! NSRegularExpression(pattern: #"^([ \t]*(?:>[ \t]?)+)"#)
    static let thematicBreak = try! NSRegularExpression(pattern: #"^[ \t]{0,3}([-*_])(?:[ \t]*\1){2,}[ \t]*$"#)

    /// Parses a line (without its trailing newline) as a list item or blockquote.
    public static func parse(_ line: String) -> LinePrefix? {
        let ns = line as NSString
        let full = NSRange(location: 0, length: ns.length)
        if thematicBreak.firstMatch(in: line, range: full) != nil { return nil }
        if let m = listPattern.firstMatch(in: line, range: full) {
            let indent = ns.substring(with: m.range(at: 1))
            let markerText = ns.substring(with: m.range(at: 2))
            var spacing = ns.substring(with: m.range(at: 3))
            if spacing.isEmpty { spacing = " " }  // "-" alone at the end of a line
            let task = m.range(at: 4).location == NSNotFound ? nil : ns.substring(with: m.range(at: 4))
            let kind: LinePrefix.Kind
            if let first = markerText.first, "-*+".contains(first) {
                kind = .bullet(first)
            } else {
                kind = .ordered(Int(markerText.dropLast()) ?? 1, markerText.last ?? ".")
            }
            let end = m.range.location + m.range.length
            let rest = ns.substring(from: end)
            return LinePrefix(kind: kind, indent: indent, spacing: spacing,
                              task: task.map { $0.hasSuffix(" ") || $0.hasSuffix("\t") ? $0 : $0 + " " },
                              contentStart: end, isEmpty: rest.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        if let m = quotePattern.firstMatch(in: line, range: full) {
            let prefix = ns.substring(with: m.range(at: 1))
            let rest = ns.substring(from: m.range.length)
            return LinePrefix(kind: .quote, indent: prefix, spacing: "", task: nil,
                              contentStart: m.range.length, isEmpty: rest.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        return nil
    }

    /// What Return should do with the caret at `caret` (UTF-16 offset into `line`). Nil means a
    /// plain newline: not a list line, or the caret is inside the marker.
    public static func newline(in line: String, caret: Int) -> NewlineAction? {
        guard let prefix = parse(line), caret >= prefix.contentStart || (prefix.isEmpty && caret >= (prefix.indent as NSString).length) else { return nil }
        if prefix.isEmpty {
            // An empty quote line ends the quote; an empty item ends the list.
            return .replaceLine("")
        }
        switch prefix.kind {
        case .quote:
            return .insert("\n" + prefix.indent.trimmingTrailingWhitespace() + " ")
        case .bullet(let c):
            return .insert("\n" + prefix.indent + String(c) + prefix.spacing + (prefix.task != nil ? "[ ] " : ""))
        case .ordered(let n, let d):
            return .insert("\n" + prefix.indent + "\(n + 1)\(d)" + prefix.spacing + (prefix.task != nil ? "[ ] " : ""))
        }
    }

    /// Tab on a list item: nest it under the previous item. `previousLines` are the lines above,
    /// nearest last. Returns nil when the line is not a list item or has nothing to nest under.
    public static func indent(_ line: String, previousLines: [String]) -> LineEdit? {
        guard let prefix = parse(line), prefix.kind != .quote else { return nil }
        let ownIndent = (prefix.indent as NSString).length
        // The new parent is the nearest item above at the same level.
        guard let parent = itemsAbove(previousLines).first(where: { ($0.indent as NSString).length <= ownIndent }),
              (parent.indent as NSString).length == ownIndent
        else { return nil }
        let newIndent = String(repeating: " ", count: parent.contentColumn)
        var marker = prefix.marker
        if case .ordered(_, let d) = prefix.kind { marker = "1\(d)" }  // a nested ordered list starts at 1
        let rest = (line as NSString).substring(from: ownIndent + (prefix.marker as NSString).length)
        let text = newIndent + marker + rest
        return LineEdit(text: text, caretDelta: (text as NSString).length - (line as NSString).length)
    }

    /// Shift-Tab on a list item: move it out to its parent's level.
    public static func outdent(_ line: String, previousLines: [String]) -> LineEdit? {
        guard let prefix = parse(line), prefix.kind != .quote else { return nil }
        let ownIndent = (prefix.indent as NSString).length
        guard ownIndent > 0 else { return nil }
        let parent = itemsAbove(previousLines).first(where: { ($0.indent as NSString).length < ownIndent })
        let newIndent = parent?.indent ?? ""
        let rest = (line as NSString).substring(from: ownIndent)
        let text = newIndent + rest
        return LineEdit(text: text, caretDelta: (text as NSString).length - (line as NSString).length)
    }

    /// Renumbers the ordered items that follow an item numbered `number` at `indent` (same
    /// delimiter), so the list counts up again after an item was inserted. `following` are the
    /// lines below that item. Returns the lines up to the end of the list with numbers fixed, or
    /// nil when nothing changes. Nested items and continuation lines are left alone.
    public static func renumber(_ following: [String], after number: Int, indent: String, delimiter: Character) -> [String]? {
        let level = (indent as NSString).length
        var next = number + 1
        var result: [String] = []
        var changed = false
        var lastChange = 0
        for line in following {
            if let item = parse(line), item.kind != .quote {
                let itemLevel = (item.indent as NSString).length
                if itemLevel > level {
                    result.append(line)
                    continue
                }
                guard itemLevel == level, case .ordered(let n, let d) = item.kind, d == delimiter else { break }
                if n != next {
                    let rest = (line as NSString).substring(from: itemLevel + (item.marker as NSString).length)
                    result.append(item.indent + "\(next)\(d)" + rest)
                    changed = true
                    lastChange = result.count
                } else {
                    result.append(line)
                }
                next += 1
                continue
            }
            let isBlank = line.allSatisfy { $0 == " " || $0 == "\t" }
            if !isBlank, let first = line.first, first != " ", first != "\t" { break }
            result.append(line)
        }
        return changed ? Array(result.prefix(lastChange)) : nil
    }

    /// List items above the current line, nearest first, up to the paragraph that ends the list
    /// (a non-blank, unindented line that is not an item).
    static func itemsAbove(_ previousLines: [String]) -> [LinePrefix] {
        var items: [LinePrefix] = []
        for line in previousLines.reversed() {
            if let item = parse(line) {
                if item.kind != .quote { items.append(item) }
                continue
            }
            let isBlank = line.allSatisfy { $0 == " " || $0 == "\t" }
            if !isBlank, let first = line.first, first != " ", first != "\t" { break }
        }
        return items
    }

    /// True when `location` lies inside a fenced code block (below its opening fence), where list
    /// rules do not apply. Scans the whole text; the editor uses its cached
    /// `MarkdownBlockScanner` regions instead.
    public static func isInsideFencedCode(_ text: NSString, at location: Int) -> Bool {
        let lineStart = text.lineRange(for: NSRange(location: min(max(location, 0), text.length), length: 0)).location
        return MarkdownBlockScanner.isInsideCode(lineStart: lineStart, regions: MarkdownBlockScanner.regions(in: text))
    }
}

private extension String {
    func trimmingTrailingWhitespace() -> String {
        var s = self
        while let last = s.last, last == " " || last == "\t" { s.removeLast() }
        return s
    }
}
