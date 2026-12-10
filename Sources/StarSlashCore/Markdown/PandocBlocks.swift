import Foundation

/// What Pandoc's block structure makes of each line, as far as finding literal text needs it:
/// which lines are indented code (at the top level, inside list items and inside block quotes)
/// and where list items start. Fenced code and front matter come from `MarkdownBlockScanner`
/// and `FrontMatter`. Lines end at "\n" (a "\r" before it is not part of the line).
///
/// The rules follow Pandoc 3.14's Markdown reader: indented code is four columns past the content
/// column of the open list item, after a blank line or a block that is not a paragraph; a
/// paragraph goes on over `>`, headings and rules (only an underline under its first line makes
/// a setext heading); a line after a block quote's line is more of the quote, without its
/// indentation; an empty line ends block quotes; a list cannot interrupt a paragraph; and a
/// definition (`:` or `~`) follows its term; a footnote's later paragraphs are indented 4
/// columns, like a list item's. Checked against Pandoc in `CitationsTests`, and by
/// a randomised comparison over documents mixing these. Setext headings over indented code
/// (Pandoc lets the underline win) are not followed.
public enum PandocBlocks {
    public struct ListItemStart: Sendable {
        /// 0-based line index.
        public var line: Int
        /// UTF-16 offset in the line where the marker starts.
        public var offset: Int
        /// The line from the marker on.
        public var text: String
        /// Whether a blank line or another list item comes right before it.
        public var followsBlankOrItem: Bool
    }

    public struct Lines: Sendable {
        /// Each line, without its "\n" or "\r\n".
        public var ranges: [NSRange]
        /// The indices of the lines that are indented code.
        public var indentedCode: Set<Int>
        /// Where those lines start (UTF-16).
        public var indentedCodeStarts: Set<Int>
        public var listItems: [ListItemStart]
    }

    /// The lines of `text`, with the front matter's (`FrontMatter.split`) and fenced code
    /// (`MarkdownBlockScanner`) left out of the block structure.
    public static func lines(of text: NSString, code: [MarkdownBlockScanner.Region]? = nil) -> Lines {
        let skippedLines = text.hasPrefix("---") ? FrontMatter.split(text as String).0?.lineCount ?? 0 : 0
        return lines(of: text, skippingLines: skippedLines, code: code ?? MarkdownBlockScanner.regions(in: text))
    }

    public static func lines(of ns: NSString, skippingLines skippedLines: Int, code: [MarkdownBlockScanner.Region]) -> Lines {
        var lines: [NSRange] = []
        var location = 0
        while location <= ns.length {
            let newline = ns.range(of: "\n", options: .literal, range: NSRange(location: location, length: ns.length - location))
            let end = newline.location == NSNotFound ? ns.length : newline.location
            let carriageReturn = end > location && ns.character(at: end - 1) == 0x0D ? 1 : 0
            lines.append(NSRange(location: location, length: end - location - carriageReturn))
            if newline.location == NSNotFound { break }
            location = end + 1
        }
        var indentedCode = Set<Int>(), items: [ListItemStart] = []
        // previousBlank: blank where the line is (a lone `>` too); previousEmpty: an empty line.
        // previousParagraph: the line before is a paragraph's (its first, when firstParagraphLine).
        var previousBlank = true, previousEmpty = true, previousParagraph = false, firstParagraphLine = false
        // term: where the paragraph before the blank line was (quote depth, open list items), which
        // a definition after the blank line must share.
        var previousListItem = false, inCode = false, term: (depth: Int, level: Int)?
        // The open list items (their content columns), innermost last, at each block quote depth.
        var lists: [[ListItem]] = [[]]
        // The last line of a fenced block found here (in a quote, or deep in a list item).
        var fencedUntil = -1
        for (index, range) in lines.enumerated() {
            if index <= fencedUntil {
                indentedCode.insert(index)
                previousBlank = false; previousEmpty = false; previousParagraph = false; previousListItem = false
                continue
            }
            if index < skippedLines || MarkdownBlockScanner.isInsideCode(lineStart: range.location, regions: code) {
                previousBlank = index < skippedLines; previousEmpty = previousBlank
                previousParagraph = false; previousListItem = false; inCode = false
                continue
            }
            let whole = ns.substring(with: range) as NSString
            guard (0..<whole.length).contains(where: { whole.character(at: $0) != 0x20 && whole.character(at: $0) != 0x09 }) else {
                if previousParagraph { term = (lists.count - 1, lists[lists.count - 1].count) }
                previousBlank = true; previousEmpty = true; previousParagraph = false
                // An empty line ends block quotes; a `>` after it starts a new one.
                if lists.count > 1 { lists.removeSubrange(1...); inCode = false }
                continue
            }
            // Inside block quotes, the text after the markers is what counts.
            let quote = quoteContent(of: whole, indentLimit: (lists[0].last?.column ?? 0) + 3)
            if quote.depth > lists.count - 1, previousParagraph {
                // Right after a paragraph's line, `>` is more of the paragraph (as Pandoc reads it).
                previousBlank = false; previousEmpty = false; previousListItem = false; firstParagraphLine = false
                continue
            }
            if quote.depth > 0, previousEmpty {
                // A quote left of a list item's content ends the item.
                let markerIndent = indentation(of: whole.substring(to: quote.offset))
                while let last = lists[0].last?.column, markerIndent < last { lists[0].removeLast() }
            }
            // A line right after a quote's line, with fewer markers, is more of the quote, read
            // without its indentation (Pandoc's lazy lines).
            let lazy = quote.depth < lists.count - 1 && !previousEmpty
            var offset = quote.offset
            if lazy {
                while offset < whole.length, whole.character(at: offset) == 0x20 || whole.character(at: offset) == 0x09 { offset += 1 }
            } else if quote.depth != lists.count - 1 {
                // A quote's content starts afresh.
                previousBlank = true
                while lists.count - 1 > quote.depth { lists.removeLast() }
                while lists.count - 1 < quote.depth { lists.append([]) }
                inCode = false; previousListItem = false
            }
            previousEmpty = false
            let line = whole.substring(from: offset)
            guard !line.allSatisfy({ $0 == " " || $0 == "\t" }) else {
                if previousParagraph { term = (lists.count - 1, lists[lists.count - 1].count) }
                previousBlank = true; previousParagraph = false
                continue
            }
            let depth = lists.count - 1
            let indent = indentation(of: line)
            if previousBlank { while let last = lists[depth].last?.column, indent < last { lists[depth].removeLast() } }
            let afterTerm = (previousParagraph && (firstParagraphLine || !lists[depth].isEmpty))
                || (previousBlank && term.map { $0.depth == depth && $0.level == lists[depth].count } == true)
            term = nil
            let base = lists[depth].last?.column ?? 0
            if indent >= base + 4 {
                // Code, unless it follows a paragraph's line (whose next line it is).
                if inCode || previousBlank || !previousParagraph { inCode = true; indentedCode.insert(index) }
                previousParagraph = !inCode; firstParagraphLine = false
            } else {
                inCode = false
                let leading = line.prefix { $0 == " " || $0 == "\t" }.utf16.count
                let trimmed = String(line.dropFirst(line.prefix { $0 == " " || $0 == "\t" }.count))
                let trimmedRange = NSRange(location: 0, length: (trimmed as NSString).length)
                // Fenced code that the block scanner does not see (in a quote, or indented 4 or
                // more in a list item), when it is closed: Pandoc reads an unclosed fence as text.
                if depth > 0 || indent >= 4, let fence = fenceOpening(trimmed),
                   let end = closingFence(fence, after: index, lines: lines, in: ns, depth: depth, indentLimit: base + 3) {
                    for line in index...end { indentedCode.insert(line) }
                    fencedUntil = end
                    previousBlank = false; previousParagraph = false; previousListItem = false
                    continue
                }
                // A list cannot interrupt a paragraph (but items follow items, and a sublist an item);
                // a definition (`:` or `~`) follows its term.
                let canStartItem = !previousParagraph || !lists[depth].isEmpty
                if !previousParagraph, trimmed.hasPrefix("["),
                   footnoteDefinition.firstMatch(in: trimmed, range: trimmedRange) != nil {
                    // A note's later paragraphs are indented 4 columns past its container's.
                    while let last = lists[depth].last?.column, last > indent { lists[depth].removeLast() }
                    lists[depth].append(ListItem(column: (lists[depth].last?.column ?? 0) + 4, isDefinition: false))
                    previousListItem = false; previousParagraph = true; firstParagraphLine = true; previousBlank = false
                    continue
                }
                var item = mayStartListItem(trimmed) ? listMarker.firstMatch(in: trimmed, range: trimmedRange) : nil
                var startsParagraph = !previousParagraph
                if let marker = trimmed.first, marker == ":" || marker == "~" {
                    if item != nil, previousParagraph, indent < base, lists[depth].last?.isDefinition == false {
                        // Left of a list item's content, Pandoc ends the item: a paragraph, no term.
                        while let last = lists[depth].last?.column, indent < last { lists[depth].removeLast() }
                        item = nil
                        startsParagraph = true
                    } else if !afterTerm {
                        item = nil
                    }
                } else if !canStartItem {
                    item = nil
                }
                if let item {
                    while let last = lists[depth].last?.column, last > indent { lists[depth].removeLast() }
                    let markerEnd = indent + item.range.length
                    var column = markerEnd + contentGap(after: item.range.length, in: trimmed, column: markerEnd)
                    // An example item's content is read as if it started at most 4 columns in.
                    if trimmed.hasPrefix("(@") || trimmed.hasPrefix("@") { column = min(column, 4) }
                    lists[depth].append(ListItem(column: column, isDefinition: trimmed.first == ":" || trimmed.first == "~"))
                    items.append(ListItemStart(line: index, offset: offset + leading, text: trimmed,
                                               followsBlankOrItem: previousBlank || previousListItem))
                }
                previousListItem = item != nil
                if item != nil {
                    previousParagraph = true; firstParagraphLine = true
                } else if !startsParagraph {
                    // Pandoc's paragraphs go on over headings, rules and quotes; only an underline
                    // under the first line makes a (setext) heading.
                    if firstParagraphLine, isSetextUnderline(trimmed) { previousParagraph = false }
                    firstParagraphLine = false
                } else {
                    previousParagraph = !isHeadingOrRule(trimmed); firstParagraphLine = previousParagraph
                }
            }
            previousBlank = false
        }

        return Lines(ranges: lines, indentedCode: indentedCode,
                     indentedCodeStarts: Set(indentedCode.map { lines[$0].location }), listItems: items)
    }

    /// A fence that opens a code block: three or more backticks (no backtick after them) or tildes.
    private static func fenceOpening(_ line: String) -> (mark: Character, count: Int)? {
        guard let mark = line.first, mark == "`" || mark == "~" else { return nil }
        let count = line.prefix { $0 == mark }.count
        guard count >= 3, mark == "~" || !line.dropFirst(count).contains("`") else { return nil }
        return (mark, count)
    }

    /// The line that closes `fence` (at quote depth `depth`), before an empty line ends the quote
    /// (or, outside quotes, the document ends). Lines without the quote's markers may come between.
    private static func closingFence(_ fence: (mark: Character, count: Int), after start: Int, lines: [NSRange],
                                     in text: NSString, depth: Int, indentLimit: Int) -> Int? {
        var index = start + 1
        while index < lines.count {
            let whole = text.substring(with: lines[index]) as NSString
            let quote = quoteContent(of: whole, indentLimit: indentLimit)
            let content = whole.substring(from: quote.offset)
            if depth > 0, content.allSatisfy({ $0 == " " || $0 == "\t" }), quote.depth == 0 { return nil }
            if quote.depth == depth, indentation(of: content) <= (depth > 0 ? 3 : indentLimit) {
                let trimmed = content.trimmingCharacters(in: .whitespaces)
                if trimmed.count >= fence.count, trimmed.allSatisfy({ $0 == fence.mark }) { return index }
            }
            index += 1
        }
        return nil
    }

    /// An open list item: the column its content starts at, and whether it is a definition.
    private struct ListItem {
        var column: Int
        var isDefinition: Bool
    }

    /// Whether `line` can start with a list marker (`listMarker`), checked cheaply first.
    private static func mayStartListItem(_ line: String) -> Bool {
        var characters = line.unicodeScalars.drop { $0 == " " || $0 == "\t" }.makeIterator()
        guard let first = characters.next() else { return false }
        if "-*+:~#(@".unicodeScalars.contains(first) || ("0"..."9").contains(first) { return true }
        guard first.isASCII, first.properties.isAlphabetic, let second = characters.next() else { return false }
        if second == "." || second == ")" { return true }
        // Roman numerals: ii., xiv)
        let roman = "ivxlcdmIVXLCDM".unicodeScalars
        guard roman.contains(first) else { return false }
        var next: Unicode.Scalar? = second
        while let scalar = next, roman.contains(scalar) { next = characters.next() }
        return next == "." || next == ")"
    }

    /// Whether `line` (without leading white space) starts no paragraph: an ATX heading or a rule
    /// (`---`, `***`, `___`, spaced or not).
    private static func isHeadingOrRule(_ line: String) -> Bool {
        if line.hasPrefix("#") {
            let hashes = line.prefix { $0 == "#" }
            return hashes.count <= 6 && (line.count == hashes.count || line.dropFirst(hashes.count).first?.isWhitespace == true)
        }
        let marks = line.filter { $0 != " " && $0 != "\t" }
        guard let mark = marks.first, "-*_".contains(mark), marks.allSatisfy({ $0 == mark }) else { return false }
        return marks.count >= 3
    }

    /// Whether `line` (without leading white space) underlines a setext heading: `=`s or `-`s.
    private static func isSetextUnderline(_ line: String) -> Bool {
        let marks = line.trimmingCharacters(in: .whitespaces)
        guard let mark = marks.first, mark == "=" || mark == "-" else { return false }
        return marks.allSatisfy { $0 == mark }
    }

    /// The block quote depth of `line` and the UTF-16 offset of the text inside its `>` markers.
    /// The first marker may follow up to `indentLimit` spaces, the others up to 3; each takes one
    /// space after it.
    private static func quoteContent(of line: NSString, indentLimit: Int) -> (depth: Int, offset: Int) {
        var depth = 0, offset = 0, position = 0
        while true {
            var spaces = 0
            while position + spaces < line.length, line.character(at: position + spaces) == 0x20 { spaces += 1 }
            guard spaces <= (depth == 0 ? indentLimit : 3), position + spaces < line.length,
                  line.character(at: position + spaces) == 0x3E else { break }  // >
            depth += 1
            position += spaces + 1
            if position < line.length, line.character(at: position) == 0x20 { position += 1 }
            offset = position
        }
        return (depth, offset)
    }

    /// The columns from a list marker's end (at `column`) to its item's content: the white space
    /// after it (a tab reaching the next multiple of 4), or 1 when there is none or more than 4
    /// (the content is then indented code).
    private static func contentGap(after markerLength: Int, in line: String, column: Int) -> Int {
        let rest = String(line.utf16.dropFirst(markerLength)) ?? ""
        var end = column
        for character in rest {
            if character == " " { end += 1 } else if character == "\t" { end += 4 - end % 4 } else { break }
        }
        let gap = end - column
        return rest.allSatisfy({ $0 == " " || $0 == "\t" }) || gap > 4 ? 1 : gap
    }

    /// Leading white space in columns, a tab counting as 4.
    private static func indentation(of line: String) -> Int {
        var columns = 0
        for character in line {
            if character == " " { columns += 1 } else if character == "\t" { columns += 4 - columns % 4 } else { break }
        }
        return columns
    }

    /// A footnote's definition: `[^label]:`.
    private static let footnoteDefinition = try! NSRegularExpression(pattern: #"^\[\^[^\]\s]+\]:"#)

    /// A list item's marker: bullets, numbers, letters and well-formed Roman numerals, `#.`,
    /// `(1)`, example labels, and
    /// definition markers.
    private static let listMarker = try! NSRegularExpression(
        pattern: #"^\s{0,3}(?:[-*+:~]|\d+[.)]|#[.)]|\(\d+\)|[A-Za-z][.)]|(?=[ivxlcdmIVXLCDM]{2})(?:m{0,4}(?:cm|cd|d?c{0,3})(?:xc|xl|l?x{0,3})(?:ix|iv|v?i{0,3})|M{0,4}(?:CM|CD|D?C{0,3})(?:XC|XL|L?X{0,3})(?:IX|IV|V?I{0,3}))[.)]|\(@[\p{L}\p{N}_-]*\)|@[\p{L}\p{N}_-]*[.)])(?=\s|$)"#)
}
