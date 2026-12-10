import Foundation
import Testing
@testable import StarSlashCore

@Suite struct MarkdownBlockScannerTests {
    typealias S = MarkdownBlockScanner

    private func regions(_ text: String) -> [(String, S.Region.Kind)] {
        let ns = text as NSString
        return S.regions(in: ns).map { (ns.substring(with: $0.range), $0.kind) }
    }

    @Test func fencedCode() {
        let found = regions("a\n```swift\nlet x = 1\n```\nb\n~~~~\n```\n~~~~\nc")
        #expect(found.map(\.0) == ["```swift\nlet x = 1\n```\n", "~~~~\n```\n~~~~\n"])
        #expect(found.allSatisfy { $0.1 == .code })
    }

    @Test func fenceRules() {
        // A closing fence must be at least as long, use the same character and carry no info string.
        #expect(regions("````\n```\n````").map(\.0) == ["````\n```\n````"])
        #expect(regions("```\n```python\nstill code\n```\n").map(\.0) == ["```\n```python\nstill code\n```\n"])
        // Four spaces is indented code, not a fence; a backtick in the info string means inline code.
        #expect(regions("    ```\nx").isEmpty)
        #expect(regions("```inline``` text\nx").isEmpty)
        #expect(regions("~~~ info with ` backtick\ncode\n~~~").count == 1)
        // An unclosed fence runs to the end.
        #expect(regions("text\n```\ncode").map(\.0) == ["```\ncode"])
        // CRLF line endings.
        #expect(regions("```\r\ncode\r\n```\r\nafter").map(\.0) == ["```\r\ncode\r\n```\r\n"])
    }

    @Test func frontMatter() {
        #expect(regions("---\ntitle: x\n---\n# H").map(\.0) == ["---\ntitle: x\n---\n"])
        #expect(regions("---\ntitle: x\n...\n# H").first?.1 == .frontMatter)
        // "---" then a blank line is a thematic break.
        #expect(regions("---\n\ntext").isEmpty)
        // Never closed: not front matter, so fences below it still count.
        #expect(regions("---\ntext\n```\ncode\n```\n").map(\.1) == [.code])
        // Only on the first line.
        #expect(regions("x\n---\ntitle: y\n---\n").isEmpty)
    }

    @Test func insideCode() {
        let text = "- a\n```\n- b\n```\n- c" as NSString
        let found = S.regions(in: text)
        func line(_ s: String) -> Int { text.range(of: s).location }
        #expect(!S.isInsideCode(lineStart: line("- a"), regions: found))
        #expect(!S.isInsideCode(lineStart: line("```"), regions: found))  // the opening fence line
        #expect(S.isInsideCode(lineStart: line("- b"), regions: found))
        #expect(!S.isInsideCode(lineStart: line("- c"), regions: found))
    }

    /// The highlighter compares a fresh scan with the old regions shifted by the edit; equal means
    /// only the edited paragraph needs restyling.
    @Test func shiftingMatchesARescanWhenStructureIsUnchanged() {
        func check(_ before: String, replacing range: NSRange, with insertion: String, structural: Bool) {
            let old = S.regions(in: before as NSString)
            let after = (before as NSString).replacingCharacters(in: range, with: insertion) as NSString
            let delta = (insertion as NSString).length - range.length
            let edited = NSRange(location: range.location, length: (insertion as NSString).length)
            let shifted = S.shifted(old, editedRange: edited, changeInLength: delta)
            #expect((shifted != S.regions(in: after)) == structural, "\(before.debugDescription) + \(insertion.debugDescription)")
        }
        let doc = "intro\n```\ncode\n```\nmiddle\n~~~\nmore\n~~~\nend"
        check(doc, replacing: NSRange(location: 0, length: 0), with: "typed ", structural: false)        // above
        check(doc, replacing: NSRange(location: 12, length: 0), with: "xx", structural: false)           // inside code
        check(doc, replacing: NSRange(location: 20, length: 3), with: "", structural: false)             // between blocks
        check(doc, replacing: NSRange(location: 25, length: 3), with: "", structural: true)              // breaks the ~~~ fence
        check(doc, replacing: NSRange(location: 0, length: 0), with: "```\n", structural: true)          // opens a block
        check(doc, replacing: NSRange(location: 15, length: 3), with: "", structural: true)              // removes a closing fence
        check(doc, replacing: NSRange(location: 6, length: 0), with: "\n", structural: false)            // newline before a fence
    }
}
