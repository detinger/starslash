import Foundation
import Testing
@testable import StarSlashCore

@Suite struct WorkspaceReplaceTests {
    typealias R = WorkspaceReplace
    init() { TestEnvironment.prepare() }

    private func replace(_ text: String, _ query: String, with replacement: String,
                         _ options: WorkspaceSearch.Options = .init()) throws -> (String, Int) {
        let regex = try WorkspaceSearch.compile(query, options: options)
        let result = R.replacing(in: text, regex: regex, template: R.template(replacement, options: options))
        return (result.text, result.count)
    }

    @Test func literalReplacementIsLiteral() throws {
        #expect(try replace("cost $5 and $5", "$5", with: "$1 \\n") == ("cost $1 \\n and $1 \\n", 2))
        #expect(try replace("Šuma šuma", "šuma", with: "les") == ("les les", 2))
        #expect(try replace("Šuma šuma", "šuma", with: "les", .init(caseSensitive: true)) == ("Šuma les", 1))
        #expect(try replace("cat category", "cat", with: "dog", .init(wholeWord: true)) == ("dog category", 1))
        #expect(try replace("nothing here", "zzz", with: "x") == ("nothing here", 0))
    }

    @Test func regularExpressionsUseGroupsAndEscapes() throws {
        let regex = WorkspaceSearch.Options(regularExpression: true)
        #expect(try replace("Smith, John", #"(\w+), (\w+)"#, with: "$2 $1", regex) == ("John Smith", 1))
        #expect(try replace("a;b", ";", with: #"\n"#, regex) == ("a\nb", 1))
        #expect(try replace("a;b", ";", with: #"\t"#, regex) == ("a\tb", 1))
        #expect(try replace("a;b", ";", with: #"\$1\\"#, regex) == (#"a$1\b"#, 1))
        // Empty matches are skipped, as the search skips them.
        #expect(try replace("aab", "a*", with: "x", regex) == ("xb", 1))
        // Line anchors work per line.
        #expect(try replace("# A\n# B", "^# ", with: "## ", regex) == ("## A\n## B", 2))
    }

    @Test func previewOfOneMatch() throws {
        let options = WorkspaceSearch.Options(regularExpression: true)
        let regex = try WorkspaceSearch.compile(#"(\d+) kg"#, options: options)
        let template = R.template("$1 kilograms", options: options)
        #expect(R.preview(of: NSRange(location: 4, length: 4), inLine: "was 12 kg", regex: regex, template: template) == nil)
        #expect(R.preview(of: NSRange(location: 4, length: 5), inLine: "was 12 kg", regex: regex, template: template) == "12 kilograms")
        // A lookbehind looks before the match.
        let behind = try WorkspaceSearch.compile(#"(?<=id: )\w+"#, options: options)
        #expect(R.preview(of: NSRange(location: 4, length: 3), inLine: "id: abc", regex: behind, template: "X") == "X")
    }

    @Test func replacesInAFileAndUndoes() throws {
        let dir = try TemporaryDirectory()
        let url = try dir.write("notes.md", "Zagreb and zagreb\n")
        let regex = try WorkspaceSearch.compile("zagreb", options: .init())
        let change = try #require(try R.replaceInFile(url, regex: regex, template: "Pula"))
        #expect(change.count == 2)
        #expect(try String(contentsOf: url, encoding: .utf8) == "Pula and Pula\n")
        // The text before is in the recovery store.
        #expect(RecoveryStore.snapshots(for: url).contains { $0.kind == .beforeReplace && $0.text == "Zagreb and zagreb\n" })
        try R.revert(change)
        #expect(try String(contentsOf: url, encoding: .utf8) == "Zagreb and zagreb\n")
        // Nothing to replace: the file is not touched.
        #expect(try R.replaceInFile(url, regex: try WorkspaceSearch.compile("Rijeka", options: .init()), template: "x") == nil)
    }

    @Test func keepsEncodingBOMAndLineEndings() throws {
        let dir = try TemporaryDirectory()
        let url = dir.file("legacy.txt")
        // CP1250 with CRLF, as an old Windows file in Croatian would be.
        try "Čakovec\r\nčak\r\n".data(using: .windowsCP1250)!.write(to: url)
        let regex = try WorkspaceSearch.compile("čak", options: .init(caseSensitive: true))
        _ = try R.replaceInFile(url, regex: regex, template: "već")
        #expect(try Data(contentsOf: url) == "Čakovec\r\nveć\r\n".data(using: .windowsCP1250)!)

        let bom = dir.file("bom.md")
        try Data([0xEF, 0xBB, 0xBF] + Array("one\n".utf8)).write(to: bom)
        _ = try R.replaceInFile(bom, regex: try WorkspaceSearch.compile("one", options: .init()), template: "two")
        #expect(try Data(contentsOf: bom) == Data([0xEF, 0xBB, 0xBF] + Array("two\n".utf8)))
    }

    @Test func refusesFilesThatWouldChangeElsewhere() throws {
        let dir = try TemporaryDirectory()
        let url = dir.file("mixed.md")
        let mixed = Data("a\r\nb\nc\r\n".utf8)
        try mixed.write(to: url)
        #expect(throws: R.ReplaceError.wouldNormalize("mixed.md")) {
            _ = try R.replaceInFile(url, regex: try WorkspaceSearch.compile("b", options: .init()), template: "x")
        }
        #expect(try Data(contentsOf: url) == mixed)

        // A replacement CP1250 cannot hold fails without touching the file.
        let legacy = dir.file("legacy.txt")
        let original = "Čakovec\n".data(using: .windowsCP1250)!
        try original.write(to: legacy)
        #expect(throws: (any Error).self) {
            _ = try R.replaceInFile(legacy, regex: try WorkspaceSearch.compile("Čakovec", options: .init()), template: "Čakovec 😀")
        }
        #expect(try Data(contentsOf: legacy) == original)
    }

    @Test func undoLeavesALaterEditAlone() throws {
        let dir = try TemporaryDirectory()
        let url = try dir.write("a.md", "old\n")
        let change = try #require(try R.replaceInFile(url, regex: try WorkspaceSearch.compile("old", options: .init()), template: "new"))
        try Data("new, then edited\n".utf8).write(to: url)
        #expect(throws: (any Error).self) { try R.revert(change) }
        #expect(try String(contentsOf: url, encoding: .utf8) == "new, then edited\n")
    }
}
