import Foundation

/// Commands that work on whole lines (the lines the selection touches): moving them up or down
/// (⌥↑ ⌥↓, as in VS Code), toggling task boxes, commenting out with `<!-- -->` (⌘/), and setting
/// the heading level. Pure functions returning one edit and the selection after it; offsets are
/// UTF-16 like NSTextView.
public enum MarkdownLineEditing {
    public typealias Edit = MarkdownFormatting.Edit

    /// The lines the selection touches, with the last one's newline. A selection that ends at
    /// the start of a line does not include that line.
    public static func lineBlock(in text: NSString, selection: NSRange) -> NSRange {
        let first = text.lineRange(for: NSRange(location: selection.location, length: 0))
        let lastCharacter = selection.length > 0 ? NSMaxRange(selection) - 1 : selection.location
        let last = text.lineRange(for: NSRange(location: lastCharacter, length: 0))
        return NSUnionRange(first, last)
    }

    // MARK: Moving lines

    /// Swaps the selected lines with the line above (or below). Nil at the start (end) of the text.
    public static func moveLines(in text: NSString, selection: NSRange, down: Bool) -> Edit? {
        let block = lineBlock(in: text, selection: selection)
        let blockText = text.substring(with: block)
        if down {
            guard NSMaxRange(block) < text.length else { return nil }
            let next = text.lineRange(for: NSRange(location: NSMaxRange(block), length: 0))
            let nextText = text.substring(with: next)
            let replacement: String, shift: Int
            if nextText.hasSuffix("\n") {
                replacement = nextText + blockText
                shift = next.length
            } else {
                // The next line is the last one, without a newline: the block becomes the last line.
                replacement = nextText + "\n" + withoutNewline(blockText)
                shift = next.length + 1
            }
            return Edit(range: NSRange(location: block.location, length: block.length + next.length), replacement: replacement,
                        selection: NSRange(location: selection.location + shift, length: selection.length))
        }
        guard block.location > 0 else { return nil }
        let previous = text.lineRange(for: NSRange(location: block.location - 1, length: 0))
        let previousText = text.substring(with: previous)
        let replacement = blockText.hasSuffix("\n")
            ? blockText + previousText
            : blockText + "\n" + withoutNewline(previousText)
        return Edit(range: NSRange(location: previous.location, length: previous.length + block.length), replacement: replacement,
                    selection: NSRange(location: previous.location + selection.location - block.location, length: selection.length))
    }

    // MARK: Tasks

    /// Each line: a list item gets a task box, `[ ]` becomes `[x]` and `[x]` becomes `[ ]`;
    /// other non-empty lines become `- [ ] ` items (inside a blockquote, after the `>`).
    public static func toggleTask(in text: NSString, selection: NSRange) -> Edit {
        lineEdits(in: text, selection: selection) { line in taskEdit(line) }
    }

    /// The task edit for one line; inside a blockquote, for the text after the `>`.
    static func taskEdit(_ line: String) -> (NSRange, String)? {
        let ns = line as NSString
        guard let prefix = MarkdownListEditing.parse(line) else {
            let indent = line.prefix { $0 == " " || $0 == "\t" }
            guard indent.count < line.count else { return nil }
            return (NSRange(location: (String(indent) as NSString).length, length: 0), "- [ ] ")
        }
        if case .quote = prefix.kind {
            guard !prefix.isEmpty else { return nil }
            let quoteLength = (prefix.indent as NSString).length
            guard let (range, replacement) = taskEdit(ns.substring(from: quoteLength)) else { return nil }
            return (NSRange(location: quoteLength + range.location, length: range.length), replacement)
        }
        let boxStart = prefix.contentColumn
        if let task = prefix.task {
            let checked = task.contains("x") || task.contains("X")
            return (NSRange(location: boxStart, length: 3), checked ? "[ ]" : "[x]")
        }
        // "-" alone at the end of a line has no spacing yet.
        if boxStart > ns.length { return (NSRange(location: ns.length, length: 0), " [ ] ") }
        return (NSRange(location: boxStart, length: 0), "[ ] ")
    }

    // MARK: Comments

    /// Wraps the selected lines in `<!-- … -->` (hidden in the preview and the export), or
    /// removes the markers when the lines are one comment. Nil when the lines contain other
    /// comment markers: HTML comments do not nest, so wrapping would end at the first `-->`.
    public static func toggleComment(in text: NSString, selection: NSRange) -> Edit? {
        let block = lineBlock(in: text, selection: selection)
        let hasNewline = text.substring(with: block).hasSuffix("\n")
        let content = NSRange(location: block.location, length: block.length - (hasNewline ? 1 : 0))
        let inner = text.substring(with: content)
        let trimmed = inner.trimmingCharacters(in: .whitespaces)
        let isOneComment = trimmed.hasPrefix("<!--") && trimmed.hasSuffix("-->") && trimmed.count >= 7
            && trimmed.dropFirst(4).dropLast(3).range(of: "-->") == nil && trimmed.dropFirst(4).range(of: "<!--") == nil
        if !isOneComment, inner.contains("<!--") || inner.contains("-->") { return nil }
        if isOneComment {
            let ns = inner as NSString
            var open = ns.range(of: "<!--")
            var close = ns.range(of: "-->", options: .backwards)
            if open.location + open.length < ns.length, ns.character(at: NSMaxRange(open)) == 0x20 { open.length += 1 }
            if close.location > NSMaxRange(open), ns.character(at: close.location - 1) == 0x20 { close.location -= 1; close.length += 1 }
            let uncommented = ns.substring(to: open.location)
                + ns.substring(with: NSRange(location: NSMaxRange(open), length: close.location - NSMaxRange(open)))
                + ns.substring(from: NSMaxRange(close))
            let length = (uncommented as NSString).length
            let selectionAfter = selection.length == 0
                ? NSRange(location: min(max(selection.location - open.length, content.location), content.location + length), length: 0)
                : NSRange(location: content.location, length: length)
            return Edit(range: content, replacement: uncommented, selection: selectionAfter)
        }
        let commented = "<!-- " + inner + " -->"
        let selectionAfter = selection.length == 0
            ? NSRange(location: selection.location + 5, length: 0)
            : NSRange(location: content.location, length: (commented as NSString).length)
        return Edit(range: content, replacement: commented, selection: selectionAfter)
    }

    // MARK: Headings

    /// Makes the selected lines headings of `level` (1–6), or body text for 0. Blank lines and
    /// list items are left alone.
    public static func setHeading(_ level: Int, in text: NSString, selection: NSRange) -> Edit {
        let level = min(max(level, 0), 6)
        return lineEdits(in: text, selection: selection) { line in
            let ns = line as NSString
            let existing = headingPrefix(line)
            guard existing > 0 || (!line.trimmingCharacters(in: .whitespaces).isEmpty && MarkdownListEditing.parse(line) == nil)
            else { return nil }
            let marker = level == 0 ? "" : String(repeating: "#", count: level) + " "
            let range = NSRange(location: 0, length: existing > 0 ? existing : min(ns.length, line.prefix { $0 == " " }.count))
            if ns.substring(with: range) == marker { return nil }
            return (range, marker)
        }
    }

    /// Length (UTF-16) of an ATX heading's `#…# ` prefix including up to three leading spaces, or 0.
    static func headingPrefix(_ line: String) -> Int {
        let pattern = try? NSRegularExpression(pattern: #"^ {0,3}#{1,6}(?:[ \t]+|$)"#)
        return pattern?.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length))?.range.length ?? 0
    }

    // MARK: Helpers

    /// Applies `edit` (a range within the line, without its newline, and its replacement) to each
    /// selected line, as one edit over the lines. The selection follows the text it was on.
    static func lineEdits(in text: NSString, selection: NSRange, _ edit: (String) -> (NSRange, String)?) -> Edit {
        let block = lineBlock(in: text, selection: selection)
        var changes: [(NSRange, String)] = []   // absolute ranges in `text`
        var location = block.location
        repeat {
            let line = text.lineRange(for: NSRange(location: location, length: 0))
            var contents = line
            if contents.length > 0, text.character(at: NSMaxRange(contents) - 1) == 0x0A { contents.length -= 1 }
            if let (range, replacement) = edit(text.substring(with: contents)) {
                changes.append((NSRange(location: contents.location + range.location, length: range.length), replacement))
            }
            location = NSMaxRange(line)
        } while location < NSMaxRange(block)

        let result = NSMutableString(string: text.substring(with: block))
        for (range, replacement) in changes.reversed() {
            result.replaceCharacters(in: NSRange(location: range.location - block.location, length: range.length), with: replacement)
        }
        // An insertion exactly at a caret or a selection's end pushes it along (the caret stays on
        // its character); at a selection's start it is taken into the selection.
        func map(_ position: Int, pushedByInsertions: Bool) -> Int {
            var shift = 0
            for (range, replacement) in changes {
                let delta = (replacement as NSString).length - range.length
                if range.length == 0, position == range.location {
                    if pushedByInsertions { shift += delta }
                } else if position >= NSMaxRange(range) {
                    shift += delta
                } else if position > range.location {
                    return range.location + shift + (replacement as NSString).length
                }
            }
            return position + shift
        }
        let start = map(selection.location, pushedByInsertions: selection.length == 0)
        let end = selection.length == 0 ? start : map(NSMaxRange(selection), pushedByInsertions: true)
        return Edit(range: block, replacement: result as String, selection: NSRange(location: start, length: end - start))
    }

    static func withoutNewline(_ text: String) -> String {
        text.hasSuffix("\n") ? (text as NSString).substring(to: (text as NSString).length - 1) : text
    }
}
