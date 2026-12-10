import Foundation
import Testing
@testable import StarSlashCore

@Suite struct WorkspaceSearchTests {
    private func find(_ query: String, in text: String, _ options: WorkspaceSearch.Options = .init(), limit: Int = 100) throws -> [WorkspaceSearch.Match] {
        let regex = try WorkspaceSearch.compile(query, options: options)
        return WorkspaceSearch.matches(in: text, regex: regex, limit: limit).matches
    }

    @Test func literalQueriesAreEscaped() throws {
        #expect(try find("a.b", in: "a.b axb").count == 1)
        #expect(try find("(x)", in: "f(x) = (x)").count == 2)
        #expect(try find("$x$", in: "math $x$ here").count == 1)
    }

    @Test func caseSensitivity() throws {
        #expect(try find("markdown", in: "Markdown MARKDOWN markdown").count == 3)
        #expect(try find("markdown", in: "Markdown MARKDOWN markdown", .init(caseSensitive: true)).count == 1)
        // Case-insensitive matching covers Croatian letters.
        #expect(try find("čvor", in: "ČVOR Čvor").count == 2)
    }

    @Test func wholeWord() throws {
        let options = WorkspaceSearch.Options(wholeWord: true)
        #expect(try find("cat", in: "cat concatenate cat.", options).count == 2)
        #expect(try find("#tag", in: "a #tag here, #tagged", options).count == 1)
    }

    @Test func regularExpressionsAndErrors() throws {
        let options = WorkspaceSearch.Options(regularExpression: true)
        #expect(try find("^## ", in: "## A\ntext ## no\n## B", options).map(\.line) == [1, 3])
        #expect(try find("\\d{4}", in: "year 2026, not 12", options).count == 1)
        #expect(throws: WorkspaceSearch.SearchError.self) { try WorkspaceSearch.compile("(unclosed", options: options) }
        // Empty matches are ignored instead of reporting every position.
        #expect(try find("x*", in: "abc", options).isEmpty)
    }

    @Test func linesAndUTF16ColumnsMatchTheEditor() throws {
        let text = "first\n  Čvor 👩‍💻 target\nlast target"
        let matches = try find("target", in: text)
        #expect(matches.map(\.line) == [2, 3])
        let ns = text as NSString
        let lineStart = ns.range(of: "  Čvor").location
        let expectedColumn = ns.range(of: "target").location - lineStart + 1
        #expect(matches[0].column == expectedColumn)
        #expect(matches[0].length == 6)
        // The preview drops leading whitespace; the highlight still covers "target".
        let preview = matches[0].preview as NSString
        #expect(preview.substring(with: matches[0].highlight) == "target")
        #expect(!matches[0].preview.hasPrefix(" "))
    }

    @Test func longLinesArePreviewedAroundTheMatch() throws {
        let line = String(repeating: "lorem ipsum ", count: 100) + "NEEDLE" + String(repeating: " dolor sit", count: 100)
        let match = try #require(try find("needle", in: line).first)
        #expect(match.preview.hasPrefix("…"))
        #expect(match.preview.hasSuffix("…"))
        #expect((match.preview as NSString).length <= WorkspaceSearch.previewLimit + 2)
        #expect((match.preview as NSString).substring(with: match.highlight) == "NEEDLE")
    }

    @Test func multilineMatchIsClippedToItsFirstLine() throws {
        let match = try #require(try find("end\\nnext", in: "line end\nnext line", .init(regularExpression: true)).first)
        #expect(match.line == 1)
        #expect(match.length == 3)
    }

    @Test func perFileLimit() throws {
        let regex = try WorkspaceSearch.compile("a", options: .init())
        let result = WorkspaceSearch.matches(in: String(repeating: "a", count: 50), regex: regex, limit: 10)
        #expect(result.matches.count == 10)
        #expect(result.truncated)
    }

    @Test func binaryDetection() {
        #expect(WorkspaceSearch.looksBinary(Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x01])))
        #expect(!WorkspaceSearch.looksBinary(Data("plain text".utf8)))
        #expect(!WorkspaceSearch.looksBinary(Data([0xFF, 0xFE, 0x61, 0x00])))
    }

    // MARK: Whole searches

    private func collect(_ request: WorkspaceSearch.Request) async throws -> ([WorkspaceSearch.FileResult], WorkspaceSearch.Summary?) {
        var results: [WorkspaceSearch.FileResult] = []
        var summary: WorkspaceSearch.Summary?
        for try await update in WorkspaceSearch.stream(request) {
            switch update {
            case .results(let batch): results += batch
            case .finished(let s): summary = s
            }
        }
        return (results, summary)
    }

    @Test func searchesTextFilesInOrderAndSkipsTheRest() async throws {
        let tmp = try TemporaryDirectory()
        let fm = FileManager.default
        try fm.createDirectory(at: tmp.file("notes/sub"), withIntermediateDirectories: true)
        try fm.createDirectory(at: tmp.file(".git"), withIntermediateDirectories: true)
        try tmp.write("notes/b.md", "needle one\nno\nneedle two")
        try tmp.write("notes/a.md", "x needle")
        try tmp.write("notes/sub/c.txt", "Needle in text")
        try tmp.write("notes/style.css", "/* needle */")
        try tmp.write(".git/config", "needle")
        try tmp.write(".hidden.md", "needle")
        try tmp.write("notes/data.bin", "needle")
        try Data([0x6E, 0x00, 0x65, 0x65]).write(to: tmp.file("notes/binary.md"))
        // CRLF files are searched in their decoded form, so line numbers match the editor.
        try Data("first\r\nsecond needle\r\n".utf8).write(to: tmp.file("notes/crlf.md"))

        let (results, summary) = try await collect(.init(query: "needle", roots: [tmp.url]))
        let root = tmp.url.lastPathComponent
        #expect(results.map(\.file.displayPath) == [
            "\(root)/notes/a.md", "\(root)/notes/b.md", "\(root)/notes/crlf.md",
            "\(root)/notes/style.css", "\(root)/notes/sub/c.txt",
        ])
        #expect(results.first { $0.file.name == "b.md" }?.matches.map(\.line) == [1, 3])
        #expect(results.first { $0.file.name == "crlf.md" }?.matches.first?.line == 2)
        let s = try #require(summary)
        #expect(s.matches == 6)
        #expect(s.filesWithMatches == 5)
        #expect(!s.truncated)
    }

    @Test func openDocumentsAreSearchedAsTheEditorHasThem() async throws {
        let tmp = try TemporaryDirectory()
        let edited = try tmp.write("edited.md", "needle on disk")
        try tmp.write("closed.md", "needle")
        let open = [edited.standardizedFileURL: "line one\nunsaved needle, needle"]
        let (results, _) = try await collect(.init(query: "needle", roots: [tmp.url], openDocuments: open))
        let matches = try #require(results.first { $0.file.name == "edited.md" }?.matches)
        #expect(matches.map(\.line) == [2, 2])
        #expect(matches.map(\.column) == [9, 17])
        #expect(results.first { $0.file.name == "closed.md" }?.matches.count == 1)
    }

    @Test func stopsAtTheTotalLimit() async throws {
        let tmp = try TemporaryDirectory()
        for i in 0..<5 { try tmp.write("f\(i).md", String(repeating: "hit\n", count: 10)) }
        var limits = WorkspaceSearch.Limits()
        limits.maxMatches = 25
        let (results, summary) = try await collect(.init(query: "hit", roots: [tmp.url], limits: limits))
        #expect(results.reduce(0) { $0 + $1.matches.count } == 25)
        #expect(summary?.truncated == true)
    }

    @Test func skipsLargeFiles() async throws {
        let tmp = try TemporaryDirectory()
        try tmp.write("big.md", String(repeating: "needle ", count: 1000))
        try tmp.write("small.md", "needle")
        var limits = WorkspaceSearch.Limits()
        limits.maxFileSize = 1000
        let (results, summary) = try await collect(.init(query: "needle", roots: [tmp.url], limits: limits))
        #expect(results.map(\.file.name) == ["small.md"])
        #expect(summary?.skippedLarge == 1)
    }

    @Test func invalidPatternEndsTheStreamWithAnError() async throws {
        let tmp = try TemporaryDirectory()
        await #expect(throws: WorkspaceSearch.SearchError.self) {
            _ = try await collect(.init(query: "[", options: .init(regularExpression: true), roots: [tmp.url]))
        }
    }
}
