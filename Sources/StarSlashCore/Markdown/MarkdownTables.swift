import Foundation

/// Formatting of pipe tables (GFM and Pandoc `pipe_tables`): cells padded to their column's
/// width, outer pipes added, the delimiter row rewritten with its alignment colons. Only
/// whitespace changes, never cell content. Widths count East Asian wide characters and emoji as
/// two columns, to line up in the editor's monospaced font.
///
/// A `|` that is escaped (`\|`) or inside a code span does not separate cells, so formatting
/// never inserts spaces into code.
public enum MarkdownTables {
    public enum Alignment: Equatable, Sendable { case unaligned, left, center, right }

    /// Content ranges (trimmed, UTF-16) of a row's cells, without the outer pipes.
    public static func cellRanges(_ line: String) -> [NSRange] {
        let chars = Array(line.utf16)
        return cellRanges(withSeparators: separators(chars), in: chars)
    }

    /// UTF-16 offsets of the pipes that separate cells (not escaped, not in a code span).
    static func separators(_ chars: [UInt16]) -> [Int] {
        var separators: [Int] = []
        var i = 0, codeRun = 0
        while i < chars.count {
            let c = chars[i]
            if c == 0x5C, codeRun == 0 { i += 2; continue }  // "\" escapes the next character
            if c == 0x60 {  // backtick run: opens or closes a code span of the same length
                var run = 0
                while i < chars.count, chars[i] == 0x60 { run += 1; i += 1 }
                if codeRun == 0 { codeRun = run } else if run == codeRun { codeRun = 0 }
                continue
            }
            if c == 0x7C, codeRun == 0 { separators.append(i) }
            i += 1
        }
        // An unclosed backtick run is literal text, not a code span: split on every pipe again.
        return codeRun != 0 ? plainSeparators(chars) : separators
    }

    private static func plainSeparators(_ chars: [UInt16]) -> [Int] {
        var result: [Int] = [], i = 0
        while i < chars.count {
            if chars[i] == 0x5C { i += 2; continue }
            if chars[i] == 0x7C { result.append(i) }
            i += 1
        }
        return result
    }

    private static func isSpace(_ c: UInt16) -> Bool { c == 0x20 || c == 0x09 }

    private static func cellRanges(withSeparators separators: [Int], in chars: [UInt16]) -> [NSRange] {
        var bounds: [(Int, Int)] = []
        var start = 0
        for separator in separators {
            bounds.append((start, separator))
            start = separator + 1
        }
        bounds.append((start, chars.count))
        // Outer pipes: drop the empty piece before a leading pipe and after a trailing one.
        if let first = separators.first, (0..<first).allSatisfy({ isSpace(chars[$0]) }) { bounds.removeFirst() }
        if let last = separators.last, !bounds.isEmpty, (last + 1..<chars.count).allSatisfy({ isSpace(chars[$0]) }) { bounds.removeLast() }
        return bounds.map { lower, upper in
            var a = lower, b = upper
            while a < b, isSpace(chars[a]) { a += 1 }
            while b > a, isSpace(chars[b - 1]) { b -= 1 }
            return NSRange(location: a, length: b - a)
        }
    }

    static func cells(_ line: String) -> [String] {
        let ns = line as NSString
        return cellRanges(line).map { ns.substring(with: $0) }
    }

    static func alignment(ofDelimiter cell: String) -> Alignment? {
        guard cell.count >= 1, cell.allSatisfy({ $0 == "-" || $0 == ":" }), cell.contains("-"),
              !cell.dropFirst().dropLast().contains(":") else { return nil }
        switch (cell.hasPrefix(":"), cell.hasSuffix(":") && cell.count > 1) {
        case (true, true): return .center
        case (true, false): return .left
        case (false, true): return .right
        case (false, false): return .unaligned
        }
    }

    static func delimiterAlignments(_ line: String) -> [Alignment]? {
        guard line.contains("-") else { return nil }
        let cells = cells(line)
        guard !cells.isEmpty else { return nil }
        // A delimiter row without pipes must still have one, or it is a setext heading or a rule.
        if cells.count == 1 && !line.contains("|") { return nil }
        let alignments = cells.map(alignment(ofDelimiter:))
        return alignments.contains(nil) ? nil : alignments.compactMap { $0 }
    }

    static func isRow(_ line: String) -> Bool {
        !line.allSatisfy { $0 == " " || $0 == "\t" } && line.contains("|")
    }

    /// The lines `[start, end)` of the table that contains line `index`: a header row, a delimiter
    /// row with the same number of cells, then rows up to a blank or pipe-less line.
    public static func tableRange(containing index: Int, in lines: [String]) -> Range<Int>? {
        guard lines.indices.contains(index), isRow(lines[index]) else { return nil }
        var start = index
        while start > 0, isRow(lines[start - 1]) { start -= 1 }
        var end = index + 1
        while end < lines.count, isRow(lines[end]) { end += 1 }
        // The block may begin with pipe lines that are not part of the table (e.g. a paragraph).
        for header in start..<max(start, end - 1) {
            if let alignments = delimiterAlignments(lines[header + 1]), alignments.count == cells(lines[header]).count {
                return header <= index ? header..<end : nil
            }
        }
        return nil
    }

    /// The formatted lines of a table (header, delimiter, rows); nil if they are not a table.
    /// Rows with fewer cells are padded with empty ones; rows with more cells add columns, so no
    /// content is hidden.
    /// Nil as well for lines indented four columns or more: that is an indented code block,
    /// whose whitespace is content.
    public static func format(_ lines: [String]) -> [String]? {
        guard lines.count >= 2, indentColumns(lines[0]) < 4, let alignments = delimiterAlignments(lines[1]),
              alignments.count == cells(lines[0]).count else { return nil }
        let indent = String(lines[0].prefix { $0 == " " || $0 == "\t" })
        let rows = lines.enumerated().filter { $0.offset != 1 }.map { cells($0.element) }
        let columns = max(alignments.count, rows.map(\.count).max() ?? 0)
        let aligns = alignments + Array(repeating: Alignment.unaligned, count: columns - alignments.count)
        var widths = Array(repeating: 3, count: columns)
        for row in rows { for (c, cell) in row.enumerated() { widths[c] = max(widths[c], displayWidth(cell)) } }

        func render(_ row: [String]) -> String {
            let padded = (0..<columns).map { c -> String in
                let cell = c < row.count ? row[c] : ""
                let gap = widths[c] - displayWidth(cell)
                switch aligns[c] {
                case .right: return String(repeating: " ", count: gap) + cell
                case .center: return String(repeating: " ", count: gap / 2) + cell + String(repeating: " ", count: gap - gap / 2)
                case .unaligned, .left: return cell + String(repeating: " ", count: gap)
                }
            }
            return indent + "| " + padded.joined(separator: " | ") + " |"
        }
        let delimiter = indent + "| " + (0..<columns).map { c -> String in
            let w = widths[c]
            switch aligns[c] {
            case .unaligned: return String(repeating: "-", count: w)
            case .left: return ":" + String(repeating: "-", count: w - 1)
            case .right: return String(repeating: "-", count: w - 1) + ":"
            case .center: return ":" + String(repeating: "-", count: w - 2) + ":"
            }
        }.joined(separator: " | ") + " |"
        var result = rows.map(render)
        result.insert(delimiter, at: 1)
        return result
    }

    /// Formats every table in `text`, skipping fenced code and front matter. Returns nil when
    /// nothing changes.
    public static func formatAll(_ text: String) -> String? {
        let ns = text as NSString
        let regions = MarkdownBlockScanner.regions(in: ns)
        var lines = text.components(separatedBy: "\n")
        var lineStarts: [Int] = []
        var offset = 0
        for line in lines { lineStarts.append(offset); offset += (line as NSString).length + 1 }
        func skipped(_ i: Int) -> Bool {
            regions.contains { NSLocationInRange(lineStarts[i], $0.range) }
        }
        var changed = false
        var i = 0
        while i < lines.count {
            guard !skipped(i), let range = tableRange(containing: i, in: lines), range.lowerBound == i,
                  !range.contains(where: skipped) else { i += 1; continue }
            if let formatted = format(Array(lines[range])), formatted != Array(lines[range]) {
                lines.replaceSubrange(range, with: formatted)
                changed = true
            }
            i = range.upperBound
        }
        return changed ? lines.joined(separator: "\n") : nil
    }

    // MARK: Inserting

    /// Format ▸ Insert Table. With selected lines whose cells are separated by tabs (as copied
    /// from a spreadsheet), those lines become a table, the first one its header (a `|` in a
    /// cell is escaped). Otherwise an empty table of `columns` × one row goes in at the caret,
    /// after the caret's paragraph if it has text, with the caret in the first header cell (Tab
    /// moves on). Blank lines around the table are added where needed. Nil in fenced code or
    /// front matter.
    public static func insert(in text: NSString, selection: NSRange, columns: Int = 2) -> MarkdownFormatting.Edit? {
        let regions = MarkdownBlockScanner.regions(in: text)
        let caretLine = text.lineRange(for: NSRange(location: selection.location, length: 0))
        if regions.contains(where: { NSLocationInRange(caretLine.location, $0.range) }) { return nil }

        if selection.length > 0 {
            let lineRange = text.lineRange(for: selection)
            var block = text.substring(with: lineRange)
            let endsWithNewline = block.hasSuffix("\n")
            if endsWithNewline { block.removeLast() }
            let rows = block.components(separatedBy: "\n")
            guard rows.contains(where: { $0.contains("\t") }) else { return nil }
            let cells = rows.map { $0.components(separatedBy: "\t").map { $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "|", with: "\\|") } }
            let width = cells.map(\.count).max() ?? 1
            func row(_ cells: [String]) -> String { "| " + (cells + Array(repeating: "", count: width - cells.count)).joined(separator: " | ") + " |" }
            var lines = [row(cells[0]), "|" + String(repeating: " --- |", count: width)] + cells.dropFirst().map(row)
            lines = format(lines) ?? lines
            let table = lines.joined(separator: "\n") + (endsWithNewline ? "\n" : "")
            return MarkdownFormatting.Edit(range: lineRange, replacement: table,
                                           selection: NSRange(location: lineRange.location + (table as NSString).length, length: 0))
        }

        let lines = format(["|" + String(repeating: " |", count: columns), "|" + String(repeating: " --- |", count: columns),
                            "|" + String(repeating: " |", count: columns)]) ?? []
        let table = lines.joined(separator: "\n")
        // Where it goes: a blank line stays; otherwise after the paragraph at the caret.
        var location: Int
        if text.substring(with: caretLine).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            location = caretLine.location
        } else {
            var line = caretLine
            while NSMaxRange(line) < text.length {
                let next = text.lineRange(for: NSRange(location: NSMaxRange(line), length: 0))
                if text.substring(with: next).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { break }
                line = next
            }
            location = NSMaxRange(line)
        }
        /// Whether the line that ends just before `location` (with its newline) is blank.
        func isBlankLine(before location: Int) -> Bool {
            guard location > 0 else { return true }
            let line = text.lineRange(for: NSRange(location: location - 1, length: 0))
            return text.substring(with: line).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        var before = ""
        if location > 0, text.character(at: location - 1) != 0x0A { before = "\n\n" }
        else if !isBlankLine(before: location) { before = "\n" }
        // Replace a blank caret line's own whitespace, and keep a blank line after the table.
        var replaced = NSRange(location: location, length: 0)
        if location == caretLine.location, text.substring(with: caretLine).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            var contentsEnd = 0, start = 0, end = 0
            text.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: caretLine)
            replaced = NSRange(location: start, length: contentsEnd - start)
        }
        let rest = text.substring(from: NSMaxRange(replaced))
        let after: String
        if rest.isEmpty { after = "\n" }
        else if rest.hasPrefix("\n\n") || (rest.hasPrefix("\n") && rest.dropFirst().allSatisfy({ $0 == " " || $0 == "\t" })) { after = "" }
        else if rest.hasPrefix("\n") { after = "\n" }
        else { after = "\n\n" }
        let replacement = before + table + after
        // The caret: in the first header cell, after "| ".
        let caret = NSRange(location: replaced.location + (before as NSString).length + 2, length: 0)
        return MarkdownFormatting.Edit(range: replaced, replacement: replacement, selection: caret)
    }

    // MARK: Moving between cells

    /// Tab (or Shift-Tab, `backward`) in a table: formats the table and selects the next (or
    /// previous) cell's text, row by row; Tab in the last cell adds a row. The caret goes to an
    /// empty cell's start. Nil outside a table, or with a selection over more than one line.
    /// When the table is already formatted the edit replaces nothing and only moves the selection.
    public static func moveToCell(in text: NSString, selection: NSRange, backward: Bool) -> MarkdownFormatting.Edit? {
        var lineStart = 0, lineEnd = 0, contentsEnd = 0
        text.getLineStart(&lineStart, end: &lineEnd, contentsEnd: &contentsEnd, for: NSRange(location: selection.location, length: 0))
        guard NSMaxRange(selection) <= contentsEnd else { return nil }

        // The pipe lines around the caret's line, as (start, text).
        func line(at start: Int) -> (start: Int, end: Int, text: String) {
            var s = 0, e = 0, c = 0
            text.getLineStart(&s, end: &e, contentsEnd: &c, for: NSRange(location: start, length: 0))
            return (s, e, text.substring(with: NSRange(location: s, length: c - s)))
        }
        var block = [line(at: lineStart)]
        guard isRow(block[0].text) else { return nil }
        while block[0].start > 0 {
            let previous = line(at: block[0].start - 1)
            guard isRow(previous.text) else { break }
            block.insert(previous, at: 0)
        }
        let caretIndex = block.count - 1
        while block[block.count - 1].end < text.length, block[block.count - 1].end > block[block.count - 1].start {
            let next = line(at: block[block.count - 1].end)
            guard isRow(next.text), next.start < text.length else { break }
            block.append(next)
        }
        // A last line without a newline has end == its contents' end.
        guard let range = tableRange(containing: caretIndex, in: block.map(\.text)),
              var lines = format(block[range].map(\.text)) else { return nil }

        let columns = cells(lines[0]).count
        let row = caretIndex - range.lowerBound
        let column = cellIndex(at: selection.location - lineStart, in: block[caretIndex].text, columns: columns)
        var target: (row: Int, column: Int)
        if backward {
            if row == 1 { target = (0, columns - 1) }
            else if column > 0 { target = (row, column - 1) }
            else if row == 0 { target = (0, 0) }
            else { target = (row - 1 == 1 ? 0 : row - 1, columns - 1) }
        } else {
            if row == 1 { target = (2, 0) }
            else if column + 1 < columns { target = (row, column + 1) }
            else { target = (row == 0 ? 2 : row + 1, 0) }
        }
        if target.row >= lines.count {
            // Past the last row: a new empty one.
            lines.append("|" + String(repeating: " |", count: columns))
            lines = format(lines) ?? lines
            target.row = lines.count - 1
        }

        let tableStart = block[range.lowerBound].start
        let last = block[range.upperBound - 1]
        let tableEnd = last.start + (last.text as NSString).length
        let replacement = lines.joined(separator: "\n")
        var offset = tableStart
        for index in 0..<target.row { offset += (lines[index] as NSString).length + 1 }
        let targetLine = lines[target.row]
        let cell = cellRanges(targetLine)[min(target.column, cellRanges(targetLine).count - 1)]
        let pipes = separators(Array(targetLine.utf16))
        let cellStart = cell.length > 0 || target.column >= pipes.count ? cell.location : pipes[target.column] + 2
        let newSelection = NSRange(location: offset + cellStart, length: cell.length)

        let old = NSRange(location: tableStart, length: tableEnd - tableStart)
        if text.substring(with: old) == replacement {
            return MarkdownFormatting.Edit(range: NSRange(location: newSelection.location, length: 0), replacement: "", selection: newSelection)
        }
        return MarkdownFormatting.Edit(range: old, replacement: replacement, selection: newSelection)
    }

    /// The cell (0-based) that UTF-16 `offset` in `line` is in, by the pipes before it.
    static func cellIndex(at offset: Int, in line: String, columns: Int) -> Int {
        let chars = Array(line.utf16)
        let pipes = separators(chars)
        let leadingPipe = pipes.first.map { first in (0..<first).allSatisfy { isSpace(chars[$0]) } } ?? false
        let before = pipes.filter { $0 < offset }.count - (leadingPipe ? 1 : 0)
        return min(max(before, 0), max(columns - 1, 0))
    }

    /// Leading whitespace in columns (a tab reaches the next multiple of four).
    static func indentColumns(_ line: String) -> Int {
        var columns = 0
        for c in line {
            if c == " " { columns += 1 } else if c == "\t" { columns += 4 - columns % 4 } else { break }
        }
        return columns
    }

    /// Columns `s` takes in a monospaced font: wide (East Asian) characters and emoji count two.
    public static func displayWidth(_ s: String) -> Int {
        s.reduce(0) { total, character in
            guard let scalar = character.unicodeScalars.first else { return total }
            let v = scalar.value
            let wide = scalar.properties.isEmojiPresentation
                || (0x1100...0x115F).contains(v) || (0x2E80...0xA4CF).contains(v) || (0xAC00...0xD7A3).contains(v)
                || (0xF900...0xFAFF).contains(v) || (0xFE30...0xFE4F).contains(v) || (0xFF00...0xFF60).contains(v)
                || (0xFFE0...0xFFE6).contains(v) || (0x20000...0x3FFFD).contains(v)
            return total + (wide ? 2 : 1)
        }
    }
}
