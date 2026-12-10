import Foundation

/// Finds fenced code blocks and leading YAML front matter: the blocks whose extent depends on
/// lines far away, so the editor cannot restyle or interpret a line without knowing them. One
/// linear pass over the UTF-16 code units; the editor runs it on every edit.
///
/// Fences follow CommonMark: at most three spaces of indentation, three or more backticks or
/// tildes, a backtick fence's info string has no backtick, and the closing fence uses the same
/// character, is at least as long and has nothing else on its line. An unclosed fence runs to
/// the end of the document. Front matter is a first line `---` up to a `---` or `...` line; a
/// `---` followed by a blank line, or never closed, is a thematic break instead. Fences inside
/// blockquotes and deeper list indentation are not detected.
public enum MarkdownBlockScanner {
    public struct Region: Hashable, Sendable {
        public enum Kind: Hashable, Sendable { case code, frontMatter }
        /// Whole lines, from the start of the opening line through the closing line's terminator.
        public var range: NSRange
        public var kind: Kind
    }

    public static func regions(in text: NSString) -> [Region] {
        let length = text.length
        guard length > 0 else { return [] }
        var chars = [unichar](repeating: 0, count: length)
        text.getCharacters(&chars, range: NSRange(location: 0, length: length))
        return chars.withUnsafeBufferPointer { buffer in
            if let regions = scan(buffer, frontMatter: true) { return regions }
            // Unclosed front matter: the first "---" was a thematic break after all.
            return scan(buffer, frontMatter: false) ?? []
        }
    }

    /// Where `regions` end up after an edit that left nothing structural changed: regions after
    /// the edit move by `delta`, a region containing it grows or shrinks by `delta`. Compare the
    /// result with a fresh scan; the regions that differ are the text whose styling must change.
    /// `editedRange` is in the edited text (as NSTextStorage reports it).
    public static func shifted(_ regions: [Region], editedRange: NSRange, changeInLength delta: Int) -> [Region] {
        let oldEditEnd = NSMaxRange(editedRange) - delta
        return regions.map { region in
            var region = region
            if NSMaxRange(region.range) <= editedRange.location {
                // Before the edit.
            } else if region.range.location >= oldEditEnd {
                region.range.location += delta
            } else {
                region.range.length = max(0, region.range.length + delta)
            }
            return region
        }
    }

    /// True when the line starting at `lineStart` is inside a code block (below its opening
    /// fence). `regions` must be current for the text.
    public static func isInsideCode(lineStart: Int, regions: [Region]) -> Bool {
        regions.contains { $0.kind == .code && $0.range.location < lineStart && NSMaxRange($0.range) > lineStart }
    }

    private static let lf: unichar = 10, cr: unichar = 13, space: unichar = 32, tab: unichar = 9
    private static let backtick: unichar = 96, tilde: unichar = 126, dash: unichar = 45, dot: unichar = 46

    /// Nil when front matter was opened and never closed.
    private static func scan(_ c: UnsafeBufferPointer<unichar>, frontMatter: Bool) -> [Region]? {
        let length = c.count
        var regions: [Region] = []
        var lineStart = 0, lineIndex = 0
        var frontMatterOpen = false
        var fence: (char: unichar, count: Int, start: Int)?

        while lineStart < length {
            var end = lineStart
            while end < length, c[end] != lf, c[end] != cr { end += 1 }
            var next = end
            if next < length { next += (c[next] == cr && next + 1 < length && c[next + 1] == lf) ? 2 : 1 }
            defer { lineStart = next; lineIndex += 1 }

            if frontMatter && lineIndex == 0 && isOnly(c, lineStart, end, dash) {
                frontMatterOpen = true
                continue
            }
            if frontMatterOpen {
                if isOnly(c, lineStart, end, dash) || isOnly(c, lineStart, end, dot) {
                    regions.append(Region(range: NSRange(location: 0, length: next), kind: .frontMatter))
                    frontMatterOpen = false
                } else if lineIndex == 1 && isBlank(c, lineStart, end) {
                    frontMatterOpen = false  // "---" then a blank line: a thematic break
                }
                continue
            }

            var i = lineStart, spaces = 0
            while i < end, c[i] == space, spaces < 3 { i += 1; spaces += 1 }
            guard i < end, c[i] == backtick || c[i] == tilde else { continue }
            let char = c[i]
            var count = 0
            while i + count < end, c[i + count] == char { count += 1 }
            guard count >= 3 else { continue }
            let rest = i + count
            if let open = fence {
                if char == open.char, count >= open.count, isBlank(c, rest, end) {
                    regions.append(Region(range: NSRange(location: open.start, length: next - open.start), kind: .code))
                    fence = nil
                }
            } else {
                if char == backtick, (rest..<end).contains(where: { c[$0] == backtick }) { continue }  // inline code, not a fence
                fence = (char, count, lineStart)
            }
        }
        if frontMatterOpen { return nil }
        if let open = fence {
            regions.append(Region(range: NSRange(location: open.start, length: length - open.start), kind: .code))
        }
        return regions
    }

    private static func isBlank(_ c: UnsafeBufferPointer<unichar>, _ from: Int, _ to: Int) -> Bool {
        (from..<to).allSatisfy { c[$0] == space || c[$0] == tab }
    }

    /// The line is exactly three of `char`, ignoring surrounding spaces and tabs.
    private static func isOnly(_ c: UnsafeBufferPointer<unichar>, _ from: Int, _ to: Int, _ char: unichar) -> Bool {
        var a = from, b = to
        while a < b, c[a] == space || c[a] == tab { a += 1 }
        while b > a, c[b - 1] == space || c[b - 1] == tab { b -= 1 }
        return b - a == 3 && c[a] == char && c[a + 1] == char && c[a + 2] == char
    }
}
