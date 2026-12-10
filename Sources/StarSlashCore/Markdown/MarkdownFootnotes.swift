import Foundation

/// Pandoc footnotes (`text[^1]` and a `[^1]: note` definition): inserting one, and jumping
/// between a reference and its definition. Offsets are UTF-16, like NSTextView. Labels inside
/// code (fenced, indented or spans), front matter, math and HTML comments or tags do not count.
public enum MarkdownFootnotes {
    public struct Marker: Sendable, Equatable {
        public var label: String
        /// `[^label]` (without the definition's colon).
        public var range: NSRange
        public var isDefinition: Bool
    }

    /// References and definitions, in order.
    public static func markers(in text: NSString) -> [Marker] {
        markers(in: text, blocks: nil)
    }

    /// `blocks`: `PandocBlocks.lines` of `text`, when the caller has it.
    static func markers(in text: NSString, blocks: (() -> PandocBlocks.Lines)?) -> [Marker] {
        let regions = MarkdownBlockScanner.regions(in: text)
        var result: [Marker] = []
        let whole = NSRange(location: 0, length: text.length)
        let matches = pattern.matches(in: text as String, range: whole)
        guard !matches.isEmpty else { return [] }
        // Literal text, where Pandoc reads no footnote: HTML comments and display math (which can
        // span lines), and per line code spans, math and HTML tags.
        let spanning = Citations.notCitations(inText: text)
        let indentedCode = (blocks?() ?? PandocBlocks.lines(of: text, code: regions)).indentedCodeStarts
        var literal: [Int: [NSRange]] = [:]
        for match in matches {
            let range = match.range(at: 1)
            let lineRange = text.lineRange(for: NSRange(location: range.location, length: 0))
            let lineStart = lineRange.location
            guard !regions.contains(where: { NSLocationInRange(range.location, $0.range) && ($0.kind == .frontMatter || $0.range.location < lineStart) }),
                  !indentedCode.contains(lineStart),
                  !spanning.contains(where: { NSLocationInRange(range.location, $0) })
            else { continue }
            let inLine = literal[lineStart] ?? {
                let line = text.substring(with: lineRange)
                let spans = MarkdownLinks.codeSpans(in: line as NSString)
                let ranges = spans + Citations.literalRanges(inLine: line, codeSpans: spans)
                literal[lineStart] = ranges
                return ranges
            }()
            guard !inLine.contains(where: { NSLocationInRange(range.location - lineStart, $0) }) else { continue }
            // A definition starts its line (up to three spaces before it).
            let prefix = text.substring(with: NSRange(location: lineStart, length: range.location - lineStart))
            let startsLine = prefix.count <= 3 && prefix.allSatisfy { $0 == " " }
            let isDefinition = match.range(at: 3).location != NSNotFound && startsLine
            result.append(Marker(label: text.substring(with: match.range(at: 2)), range: range, isDefinition: isDefinition))
        }
        return result
    }

    /// `[^label]` followed by `:` for a definition. Labels have no spaces or brackets.
    private static let pattern = try! NSRegularExpression(pattern: #"(\[\^([^\]\s\[]+)\])(:)?"#)

    /// The next free numeric label: one more than the largest number used, or 1. Numbers of ten
    /// digits or more are not counted (and cannot overflow).
    public static func nextLabel(in text: NSString) -> String {
        let numbers = markers(in: text).compactMap { $0.label.count < 10 ? Int($0.label) : nil }
        return String((numbers.max() ?? 0) + 1)
    }

    /// Inserts `[^n]` at the caret (after a selection) and `[^n]: ` after the paragraph, and puts
    /// the caret there to write the note. Nil inside code (fenced, its fence lines too, or indented) or front
    /// matter. The paragraph ends at a blank line or where fenced code starts.
    public static func insert(in text: NSString, selection: NSRange) -> MarkdownFormatting.Edit? {
        let at = NSMaxRange(selection)
        let lineStart = text.lineRange(for: NSRange(location: at, length: 0)).location
        let regions = MarkdownBlockScanner.regions(in: text)
        func inRegion(_ location: Int) -> Bool { regions.contains { NSLocationInRange(location, $0.range) } }
        if inRegion(lineStart) || PandocBlocks.lines(of: text, code: regions).indentedCodeStarts.contains(lineStart) { return nil }
        let label = nextLabel(in: text)
        let reference = "[^\(label)]"
        // The end of the paragraph: the end of the last non-blank line before a blank one.
        var end = at
        var line = text.lineRange(for: NSRange(location: at, length: 0))
        var codeFollows = false
        while true {
            let content = text.substring(with: line)
            if content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { break }
            if line.location != lineStart, inRegion(line.location) {
                codeFollows = true
                break
            }
            end = max(end, line.location + (content.trimmingCharacters(in: .newlines) as NSString).length)
            guard NSMaxRange(line) < text.length else { break }
            line = text.lineRange(for: NSRange(location: NSMaxRange(line), length: 0))
        }
        let between = text.substring(with: NSRange(location: at, length: end - at))
        let definition = "\n\n[^\(label)]: "
        let replacement = reference + between + definition
        // Code right after the paragraph gets a blank line after the note.
        return MarkdownFormatting.Edit(range: NSRange(location: at, length: end - at), replacement: replacement + (codeFollows ? "\n" : ""),
                                       selection: NSRange(location: at + (replacement as NSString).length, length: 0))
    }

    /// For a reference at `offset`, its definition; for a definition, the first reference to it.
    /// The range of that marker's `[^label]`, or nil.
    public static func counterpart(at offset: Int, in text: NSString) -> NSRange? {
        let all = markers(in: text)
        guard let here = all.first(where: { $0.range.location <= offset && offset < NSMaxRange($0.range) }) else { return nil }
        return all.first { $0.label == here.label && $0.isDefinition != here.isDefinition }?.range
    }
}
