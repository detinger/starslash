import Foundation
import Testing
@testable import StarSlashCore

@Suite struct SnippetsTests {
    @Test func vsCodeFilesAreReadAndWrittenBack() throws {
        let file = """
        {
          // VS Code allows comments and trailing commas.
          "Table": { "prefix": "table", "body": ["| a | b |", "|---|---|"], "description": "Two columns", },
          "Note": { "prefix": ["note", "n"], "body": "> **Note:** $0", "scope": "markdown" },
        }
        """
        let snippets = try Snippets.decode(Data(file.utf8))
        #expect(snippets.map(\.name) == ["Note", "Table"])
        #expect(snippets[1].body == "| a | b |\n|---|---|")
        #expect(snippets[1].description == "Two columns")
        #expect(snippets[0].prefixes == ["note", "n"])
        #expect(snippets[0].other == ["scope": "markdown"])

        // Written as VS Code reads it, and read back the same.
        let written = Snippets.encode(snippets)
        let text = String(decoding: written, as: UTF8.self)
        #expect(text.contains(#""body" : ["#))
        #expect(text.contains(#""scope" : "markdown""#))
        #expect(try Snippets.decode(written) == snippets)
    }

    @Test func aFileThatCannotBeReadSaysWhy() {
        #expect(throws: Snippets.Failure.notAnObject) { try Snippets.decode(Data("[1, 2]".utf8)) }
        #expect(throws: Snippets.Failure.entry("Table")) { try Snippets.decode(Data(#"{"Table": {"prefix": "t"}}"#.utf8)) }
        #expect(throws: (any Error).self) { try Snippets.decode(Data("{".utf8)) }
    }

    @Test func namesAreChecked() {
        let list = [Snippet(name: "Table", body: "")]
        #expect(Snippets.problem(naming: "  ", among: list) != nil)
        #expect(Snippets.problem(naming: "table", among: list) != nil)
        #expect(Snippets.problem(naming: String(repeating: "a", count: 101), among: list) != nil)
        #expect(Snippets.problem(naming: "Tables", among: list) == nil)
    }

    @Test func tabstopsAndPlaceholdersExpand() {
        let table = Snippets.expand("| ${1:Column} | b |\n$0")
        #expect(table.text == "| Column | b |\n")
        #expect(table.selection == NSRange(location: 2, length: 6))

        // The first tabstop is $1 wherever it is; $0 only without others.
        #expect(Snippets.expand("a $2 b ${1:x} c $0").selection == NSRange(location: 5, length: 1))
        #expect(Snippets.expand("ab$0cd").selection == NSRange(location: 2, length: 0))
        #expect(Snippets.expand("plain").selection == NSRange(location: 5, length: 0))
        // A choice gives its first option; nested placeholders expand; escapes stay literal.
        #expect(Snippets.expand("${1|one,two|}").text == "one")
        #expect(Snippets.expand("${1:a ${2:b} c}").text == "a b c")
        #expect(Snippets.expand(#"cost \$5 and \} and $"#).text == "cost $5 and } and $")
        // Not a tabstop or variable: as written.
        #expect(Snippets.expand("${:x}").text == "${:x}")
        #expect(Snippets.expand("$ 5").text == "$ 5")
        // In UTF-16, as NSTextView counts.
        #expect(Snippets.expand("č ${1:ž}").selection == NSRange(location: 2, length: 1))
    }

    @Test func variablesComeFromTheDocument() throws {
        let date = try #require(ISO8601DateFormatter().date(from: "2026-12-10T09:05:00Z"))
        let context = Snippets.Context(selectedText: "print(1)", fileName: "notes.md", date: date,
                                       timeZone: TimeZone(identifier: "UTC")!)
        #expect(Snippets.expand("```python\n${TM_SELECTED_TEXT}$0\n```", context: context).text == "```python\nprint(1)\n```")
        #expect(Snippets.expand("$CURRENT_YEAR-$CURRENT_MONTH-$CURRENT_DATE $CURRENT_HOUR:$CURRENT_MINUTE", context: context).text
                == "2026-12-10 09:05")
        #expect(Snippets.expand("${1:$TM_FILENAME_BASE}", context: context).text == "notes")
        #expect(Snippets.expand("${TM_SELECTED_TEXT:nothing}", context: Snippets.Context()).text == "nothing")
        #expect(Snippets.expand("${TM_SELECTED_TEXT:nothing}", context: context).text == "print(1)")
        // Unknown: the name stays.
        #expect(Snippets.expand("$UNKNOWN and ${OTHER}").text == "UNKNOWN and OTHER")
    }

    @Test func theDefaultsAreWellFormed() throws {
        let names = Snippets.defaults.map(\.name)
        #expect(Set(names).count == names.count)
        #expect(names.contains("Front matter: book"))
        #expect(names.contains("Front matter: Marp deck"))
        #expect(names.contains("Mermaid diagram"))
        #expect(names.contains("Table"))
        #expect(names.contains("Python code"))
        let deck = Snippets.expand(try #require(Snippets.defaults.first { $0.name == "Front matter: Marp deck" }).body)
        #expect(FrontMatter.split(deck.text).0?.isMarp == true)
        #expect((deck.text as NSString).substring(with: deck.selection) == "default")
        #expect(try Snippets.decode(Snippets.encode(Snippets.defaults)) == Snippets.defaults)
    }
}
