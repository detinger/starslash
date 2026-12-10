import Foundation

/// Sections: an ATX heading (`#` … `######`) and everything up to the next heading of the same or
/// a higher level (subsections included). Moving a section swaps it with its sibling before or
/// after it, as one edit. Headings in fenced code and front matter do not count; setext headings
/// (underlined with `===`/`---`) are not recognized.
public enum MarkdownSections {
    public struct Heading: Sendable, Equatable {
        /// UTF-16 offset of the heading line's start.
        public var location: Int
        public var level: Int
    }

    public static func headings(in text: NSString) -> [Heading] {
        let regions = MarkdownBlockScanner.regions(in: text)
        var result: [Heading] = []
        var location = 0
        while location < text.length {
            let line = text.lineRange(for: NSRange(location: location, length: 0))
            defer { location = NSMaxRange(line) }
            guard text.character(at: line.location) == 0x23 || text.character(at: line.location) == 0x20 else { continue }
            if regions.contains(where: { NSLocationInRange(line.location, $0.range) && ($0.kind == .frontMatter || $0.range.location < line.location) }) {
                continue
            }
            let content = text.substring(with: line)
            if let match = atx.firstMatch(in: content, range: NSRange(location: 0, length: (content as NSString).length)) {
                result.append(Heading(location: line.location, level: match.range(at: 1).length))
            }
        }
        return result
    }

    private static let atx = try! NSRegularExpression(pattern: #"^ {0,3}(#{1,6})(?:[ \t]|$)"#, options: [.anchorsMatchLines])

    /// The section around `location` (its nearest heading at or before it) moved before the
    /// previous sibling section or after the next one. Nil when there is none (the first or last
    /// under its parent heading). `selection` follows the text it was on.
    public static func move(in text: NSString, at location: Int, down: Bool, selection: NSRange) -> MarkdownFormatting.Edit? {
        let headings = headings(in: text)
        guard let index = headings.lastIndex(where: { $0.location <= location }) else { return nil }
        func end(of i: Int) -> Int {
            headings[(i + 1)...].first { $0.level <= headings[i].level }?.location ?? text.length
        }
        let first: (start: Int, end: Int), second: (start: Int, end: Int)
        let level = headings[index].level
        if down {
            let next = end(of: index)
            guard let j = headings.firstIndex(where: { $0.location == next }), headings[j].level == level else { return nil }
            first = (headings[index].location, next)
            second = (next, end(of: j))
        } else {
            // The previous heading of the same level, with no parent heading in between.
            guard let k = headings[..<index].lastIndex(where: { $0.level <= level }), headings[k].level == level else { return nil }
            first = (headings[k].location, headings[index].location)
            second = (headings[index].location, end(of: index))
        }
        var a = text.substring(with: NSRange(location: first.start, length: first.end - first.start))
        var b = text.substring(with: NSRange(location: second.start, length: second.end - second.start))
        // `b` comes first now: it must end with a blank line before `a`'s heading (Pandoc needs
        // one). `a` may become the last text: it keeps what `b` ended with.
        let bEndedText = !b.hasSuffix("\n")
        if bEndedText { b += "\n" }
        if !b.hasSuffix("\n\n") { b += "\n" }
        if bEndedText, a.hasSuffix("\n") {
            // The document ended without a newline; so does it after the move.
            a.removeLast()
            if a.hasSuffix("\n") { a.removeLast() }
        }
        let replacement = b + a
        let range = NSRange(location: first.start, length: second.end - first.start)
        let bLength = (b as NSString).length
        // Positions in `b` move to the start; positions in `a` move after `b`.
        func map(_ position: Int) -> Int {
            if position >= second.start, position <= second.end { return min(first.start + (position - second.start), first.start + bLength) }
            if position >= first.start, position < first.end { return first.start + bLength + (position - first.start) }
            if position >= second.end { return position + (replacement as NSString).length - range.length }
            return position
        }
        let start = map(selection.location)
        let stop = max(start, map(NSMaxRange(selection)))
        return MarkdownFormatting.Edit(range: range, replacement: replacement,
                                       selection: NSRange(location: start, length: selection.length == 0 ? 0 : stop - start))
    }
}
