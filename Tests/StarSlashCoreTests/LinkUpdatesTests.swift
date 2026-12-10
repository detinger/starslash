import Foundation
import Testing
@testable import StarSlashCore

@Suite struct LinkUpdatesTests {
    typealias L = LinkUpdates
    init() { TestEnvironment.prepare() }
    private func url(_ path: String) -> URL { URL(fileURLWithPath: "/w/" + path) }
    private func rewrite(_ text: String, in document: String, _ moves: [(String, String)]) -> String {
        L.rewrite(text, document: url(document), moves: moves.map { L.Move(from: url($0.0), to: url($0.1)) }).text
    }

    @Test func renameInPlace() {
        let moves = [("notes/old.md", "notes/new.md")]
        #expect(rewrite("[a](old.md) [b](old.md#uvod \"T\") [c](other.md)", in: "notes/index.md", moves)
                == "[a](new.md) [b](new.md#uvod \"T\") [c](other.md)")
        #expect(rewrite("[a](notes/old.md)", in: "top.md", moves) == "[a](notes/new.md)")
        // Nothing to do: the count is zero and the text is the same object of thought.
        #expect(L.rewrite("[c](other.md)", document: url("notes/index.md"), moves: moves.map { L.Move(from: url($0.0), to: url($0.1)) }).count == 0)
    }

    @Test func styleIsKept() {
        let moves = [("notes/old file.md", "notes/new file.md")]
        #expect(rewrite("[a](<old file.md>)", in: "notes/i.md", moves) == "[a](<new file.md>)")
        #expect(rewrite("[a](old%20file.md#x)", in: "notes/i.md", moves) == "[a](new%20file.md#x)")
        #expect(rewrite("[a](./old%20file.md)", in: "notes/i.md", moves) == "[a](./new%20file.md)")
        #expect(rewrite("[a](/w/notes/old%20file.md)", in: "notes/i.md", moves) == "[a](/w/notes/new%20file.md)")
        // A plain destination that now needs brackets gets them.
        #expect(rewrite("[a](x.md)", in: "notes/i.md", [("notes/x.md", "notes/x y.md")]) == "[a](<x y.md>)")
        #expect(rewrite("[ref]: <old file.md> \"Title\"", in: "notes/i.md", moves) == "[ref]: <new file.md> \"Title\"")
    }

    @Test func leavesOtherLinksAlone() {
        let moves = [("notes/old.md", "notes/new.md")]
        let text = "`[a](old.md)`\n```\n[b](old.md)\n```\n[c](https://x.org/old.md) [d](file:///w/notes/old.md) [e](#old)"
        #expect(rewrite(text, in: "notes/i.md", moves) == text)
    }

    @Test func movedDocumentKeepsItsOwnLinks() {
        // notes/a.md moved to notes/archive/a.md; the text is the moved document's.
        let moves = [("notes/a.md", "notes/archive/a.md")]
        #expect(rewrite("![p](images/p.png) [b](b.md) [self](#top) [w](https://x.org)", in: "notes/archive/a.md", moves)
                == "![p](../images/p.png) [b](../b.md) [self](#top) [w](https://x.org)")
        // And a link to itself from inside stays right.
        #expect(rewrite("[me](a.md#top)", in: "notes/archive/a.md", moves) == "[me](a.md#top)")
    }

    @Test func folderRenameAndMove() {
        let rename = [("notes", "bilješke")]
        #expect(rewrite("[a](notes/sub/a.md) [n](notesx/a.md)", in: "index.md", rename) == "[a](bilješke/sub/a.md) [n](notesx/a.md)")
        // Inside the folder, links among its files and out of it are still right.
        #expect(rewrite("[b](b.md) [x](../x.md)", in: "bilješke/a.md", rename) == "[b](b.md) [x](../x.md)")

        let deeper = [("notes", "archive/notes")]
        #expect(rewrite("[b](b.md) [x](../x.md) [s](sub/s.md)", in: "archive/notes/a.md", deeper)
                == "[b](b.md) [x](../../x.md) [s](sub/s.md)")
        #expect(rewrite("[a](notes/a.md)", in: "index.md", deeper) == "[a](archive/notes/a.md)")
        // Case and normalization differences in the link text still match (APFS).
        #expect(rewrite("[a](Notes/A.md)", in: "index.md", deeper) == "[a](archive/notes/A.md)")
    }

    @Test func findsAffectedFilesOnDisk() throws {
        let dir = try TemporaryDirectory()
        let fm = FileManager.default
        try fm.createDirectory(at: dir.file("notes"), withIntermediateDirectories: true)
        try dir.write("index.md", "[a](notes/a.md) and [a again](notes/a.md#x)")
        try dir.write("notes/a.md", "[i](../index.md)")
        try dir.write("unrelated.md", "[u](index.md)")
        try dir.write("open.md", "on disk: no links")
        try fm.moveItem(at: dir.file("notes"), to: dir.file("archive"))
        let moves = [L.Move(from: dir.file("notes"), to: dir.file("archive"))]
        let open = [dir.file("open.md").standardizedFileURL: "unsaved [a](notes/a.md)"]
        let affected = try L.affected(roots: [dir.url], moves: moves, openDocuments: open)
        #expect(Set(affected.map(\.url.lastPathComponent)) == ["index.md", "open.md"])
        #expect(affected.first { $0.url.lastPathComponent == "index.md" }?.count == 2)

        // Rewriting a file on disk goes through the same safeguards as Replace.
        let change = try #require(try WorkspaceReplace.rewriteFile(dir.file("index.md")) {
            L.rewrite($0, document: dir.file("index.md"), moves: moves)
        })
        #expect(change.count == 2)
        #expect(try String(contentsOf: dir.file("index.md"), encoding: .utf8) == "[a](archive/a.md) and [a again](archive/a.md#x)")
    }
}
