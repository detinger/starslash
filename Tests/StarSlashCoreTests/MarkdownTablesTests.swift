import Foundation
import Testing
@testable import StarSlashCore

@Suite struct MarkdownTablesTests {
    typealias T = MarkdownTables

    @Test func splitsCells() {
        #expect(T.cells("| a | b |") == ["a", "b"])
        #expect(T.cells("a|b") == ["a", "b"])
        #expect(T.cells("| a | |") == ["a", ""])
        #expect(T.cells("| `a|b` | c |") == ["`a|b`", "c"])          // no split inside code
        #expect(T.cells(#"| a \| b | c |"#) == [#"a \| b"#, "c"])     // escaped pipe
        #expect(T.cells("| ``x`|`y`` | z |") == ["``x`|`y``", "z"])   // longer code fence
        #expect(T.cells("| `open | b |") == ["`open", "b"])          // unclosed backtick is literal
    }

    @Test func formatsWithAlignment() {
        let table = ["|a|b|c|d|", "|-|:-:|--:|:--|", "|long cell|x|1|y|"]
        #expect(T.format(table) == [
            "| a         |  b  |   c | d   |",
            "| --------- | :-: | --: | :-- |",
            "| long cell |  x  |   1 | y   |",
        ])
    }

    @Test func keepsIndentationAndUnicodeWidths() {
        let table = ["  | Ime | 日本 |", "  |---|---|", "  | Šibenik 🌊 | x |"]
        #expect(T.format(table) == [
            "  | Ime        | 日本 |",
            "  | ---------- | ---- |",
            "  | Šibenik 🌊 | x    |",
        ])
    }

    @Test func raggedRowsKeepTheirContent() {
        #expect(T.format(["| a | b |", "|---|---|", "| 1 |", "| 1 | 2 | 3 |"]) == [
            "| a   | b   |     |",
            "| --- | --- | --- |",
            "| 1   |     |     |",
            "| 1   | 2   | 3   |",
        ])
    }

    @Test func recognisesTables() {
        let lines = ["Intro text", "", "a | b", "--|--", "1 | 2", "", "not | a table", "plain"]
        #expect(T.tableRange(containing: 4, in: lines) == 2..<5)
        #expect(T.tableRange(containing: 2, in: lines) == 2..<5)
        #expect(T.tableRange(containing: 6, in: lines) == nil)
        #expect(T.tableRange(containing: 0, in: lines) == nil)
        // Header and delimiter must have the same number of cells.
        #expect(T.tableRange(containing: 0, in: ["| a | b |", "|---|"]) == nil)
        // A paragraph line with a pipe directly above the header is not part of the table.
        #expect(T.tableRange(containing: 1, in: ["x | y said", "| a |", "|---|", "| 1 |"]) == 1..<4)
        #expect(T.tableRange(containing: 0, in: ["x | y said", "| a |", "|---|", "| 1 |"]) == nil)
    }

    @Test func formatAllSkipsCodeAndLeavesNonTablesAlone() {
        let text = "| a | b |\n|-|-|\n| 1 | 2 |\n\n```\n|x|y|\n|-|-|\n```\n\nno | table\n"
        #expect(T.formatAll(text) == "| a   | b   |\n| --- | --- |\n| 1   | 2   |\n\n```\n|x|y|\n|-|-|\n```\n\nno | table\n")
        #expect(T.formatAll("| a   | b   |\n| --- | --- |\n") == nil)
        #expect(T.formatAll("just text") == nil)
    }

    @Test func formattingOnlyChangesWhitespace() {
        let table = ["|`a|b`|c \\| d|**x**|", "|:-|-:|-|", "|1|2|3|"]
        let formatted = T.format(table)!
        func squeeze(_ s: [String]) -> String { s.joined().filter { $0 != " " && $0 != "-" && $0 != ":" } }
        #expect(squeeze(formatted) == squeeze(table))
    }

    @Test func leavesIndentedCodeAlone() {
        let code = "Example:\n\n    |a|b|\n    |-|-|\n    |1|2|\n\n\t|c|d|\n\t|-|-|\n"
        #expect(MarkdownTables.formatAll(code) == nil)
        #expect(MarkdownTables.format(["    |a|b|", "    |-|-|"]) == nil)
        // Up to three spaces is still a table.
        #expect(MarkdownTables.format(["   |a|b|", "   |-|-|"]) == ["   | a   | b   |", "   | --- | --- |"])
    }

    // MARK: Moving between cells

    /// Tab (or Shift-Tab) at the "‸" marker (removed first): the resulting text, the selected
    /// text, and the selection's line and column (1-based).
    private func tab(_ marked: String, backward: Bool = false) -> (text: String, selected: String, line: Int, column: Int)? {
        let caret = (marked as NSString).range(of: "‸").location
        let text = marked.replacingOccurrences(of: "‸", with: "")
        guard let edit = MarkdownTables.moveToCell(in: text as NSString, selection: NSRange(location: caret, length: 0), backward: backward)
        else { return nil }
        let result = (text as NSString).replacingCharacters(in: edit.range, with: edit.replacement) as NSString
        let before = result.substring(to: edit.selection.location)
        let line = before.components(separatedBy: "\n").count
        let column = (before.components(separatedBy: "\n").last! as NSString).length + 1
        return (result as String, result.substring(with: edit.selection), line, column)
    }

    @Test func tabMovesToTheNextCellAndFormats() throws {
        let next = try #require(tab("Uvod\n\n|a|b|\n|-|-|\n|1‸|22|\n\nKraj"))
        #expect(next.text == "Uvod\n\n| a   | b   |\n| --- | --- |\n| 1   | 22  |\n\nKraj")
        #expect(next.selected == "22" && next.line == 5 && next.column == 9)
        // From the last cell to the next row's first.
        let wrap = try #require(tab("| a | b |\n|---|---|\n| 1 | 2‸ |\n| 3 | 4 |"))
        #expect(wrap.selected == "3" && wrap.line == 4 && wrap.column == 3)
        // From the header over the delimiter row.
        let header = try #require(tab("| a | b‸ |\n|---|---|\n| 1 | 2 |"))
        #expect(header.selected == "1" && header.line == 3)
    }

    @Test func tabInTheLastCellAddsARow() throws {
        let added = try #require(tab("| a | b |\n|---|---|\n| 1 | 2‸ |\n\nText"))
        #expect(added.text == "| a   | b   |\n| --- | --- |\n| 1   | 2   |\n|     |     |\n\nText")
        #expect(added.selected == "" && added.line == 4 && added.column == 3)
        let atEnd = try #require(tab("| a | b |\n|---|---|\n| 1 | 2‸ |"))
        #expect(atEnd.text == "| a   | b   |\n| --- | --- |\n| 1   | 2   |\n|     |     |")
    }

    @Test func shiftTabMovesBack() throws {
        let back = try #require(tab("| a | b |\n|---|---|\n| 1 | ‸2 |", backward: true))
        #expect(back.selected == "1" && back.line == 3)
        let up = try #require(tab("| a | b |\n|---|---|\n| ‸1 | 2 |", backward: true))
        #expect(up.selected == "b" && up.line == 1)
        let first = try #require(tab("| ‸a | b |\n|---|---|", backward: true))
        #expect(first.selected == "a" && first.line == 1)
    }

    @Test func formattedTableOnlyMovesTheSelection() throws {
        let text = "| a   | b   |\n| --- | --- |\n| 1   | 2   |" as NSString
        let edit = try #require(MarkdownTables.moveToCell(in: text, selection: NSRange(location: 2, length: 1), backward: false))
        #expect(edit.replacement.isEmpty && edit.range.length == 0)
        #expect(text.substring(with: edit.selection) == "b")
    }

    @Test func noTableNoMove() {
        #expect(MarkdownTables.moveToCell(in: "Just text | with a pipe" as NSString, selection: NSRange(location: 3, length: 0), backward: false) == nil)
        #expect(MarkdownTables.moveToCell(in: "- item" as NSString, selection: NSRange(location: 3, length: 0), backward: false) == nil)
        // A selection over two lines is not a cell.
        #expect(MarkdownTables.moveToCell(in: "| a | b |\n|---|---|" as NSString, selection: NSRange(location: 2, length: 12), backward: false) == nil)
    }

    // MARK: Inserting

    private func insert(_ marked: String) -> (text: String, caret: Int)? {
        let ns = marked as NSString
        let open = ns.range(of: "«"), close = ns.range(of: "»")
        var text = marked, selection: NSRange
        if open.location != NSNotFound {
            text = marked.replacingOccurrences(of: "«", with: "").replacingOccurrences(of: "»", with: "")
            selection = NSRange(location: open.location, length: close.location - open.location - 1)
        } else {
            let caret = ns.range(of: "‸").location
            text = marked.replacingOccurrences(of: "‸", with: "")
            selection = NSRange(location: caret, length: 0)
        }
        guard let edit = MarkdownTables.insert(in: text as NSString, selection: selection) else { return nil }
        return ((text as NSString).replacingCharacters(in: edit.range, with: edit.replacement), edit.selection.location)
    }

    let empty = "|     |     |\n| --- | --- |\n|     |     |"

    @Test func insertsAnEmptyTable() throws {
        let afterParagraph = try #require(insert("Pa‸ra one\ncontinues.\n\nNext"))
        #expect(afterParagraph.text == "Para one\ncontinues.\n\n\(empty)\n\nNext")
        #expect(afterParagraph.caret == ("Para one\ncontinues.\n\n" as NSString).length + 2)
        #expect(try #require(insert("Para‸")).text == "Para\n\n\(empty)\n")
        #expect(try #require(insert("‸")).text == "\(empty)\n")
        #expect(try #require(insert("A\n‸\nB")).text == "A\n\n\(empty)\n\nB")
        #expect(try #require(insert("A\n\n‸\n\nB")).text == "A\n\n\(empty)\n\nB")
        #expect(insert("```\nco‸de\n```") == nil)
    }

    @Test func convertsTabSeparatedLines() throws {
        let converted = try #require(insert("Uvod\n\n«Ime\tBodovi\nAna\t12\nIvo|x\t9»\n\nKraj"))
        #expect(converted.text == "Uvod\n\n| Ime    | Bodovi |\n| ------ | ------ |\n| Ana    | 12     |\n| Ivo\\|x | 9      |\n\nKraj")
        // Lines without tabs are not a table.
        #expect(insert("«just text\nmore»") == nil)
    }
}
