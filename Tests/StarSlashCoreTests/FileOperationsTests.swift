import Foundation
import Testing
@testable import StarSlashCore

@MainActor
@Suite struct FileOperationsTests {
    let tmp: TemporaryDirectory

    init() throws {
        TestEnvironment.prepare()
        tmp = try TemporaryDirectory()
    }

    @Test func movesAndRefusesToReplace() throws {
        let a = try tmp.write("a.md", "A")
        try tmp.write("b.md", "B")
        let folder = tmp.file("sub")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        try FileOperations.move(a, to: folder.appendingPathComponent("a.md"))
        #expect(try String(contentsOf: folder.appendingPathComponent("a.md"), encoding: .utf8) == "A")
        #expect(!FileManager.default.fileExists(atPath: a.path))

        // Renaming onto an existing name fails and changes nothing.
        let moved = folder.appendingPathComponent("a.md")
        #expect(throws: FileOperations.OperationError.destinationExists("b.md")) {
            try FileOperations.move(moved, to: tmp.file("b.md"))
        }
        #expect(try String(contentsOf: tmp.file("b.md"), encoding: .utf8) == "B")
        #expect(FileManager.default.fileExists(atPath: moved.path))
    }

    @Test func renamesWhenOnlyTheCaseChanges() throws {
        let source = try tmp.write("notes.md", "text")
        try FileOperations.move(source, to: tmp.file("Notes.md"))
        let names = try FileManager.default.contentsOfDirectory(atPath: tmp.url.path)
        #expect(names.contains("Notes.md"))
        #expect(!names.contains("notes.md"))
        // A different file with that name is still refused.
        try tmp.write("other.md", "other")
        #expect(throws: FileOperations.OperationError.destinationExists("Notes.md")) {
            try FileOperations.move(tmp.file("other.md"), to: tmp.file("Notes.md"))
        }
    }

    @Test func refusesToMoveAFolderIntoItself() throws {
        let folder = tmp.file("Folder")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Inner"), withIntermediateDirectories: true)
        #expect(throws: FileOperations.OperationError.intoItself("Folder")) {
            try FileOperations.move(folder, to: folder.appendingPathComponent("Inner/Folder"))
        }
        #expect(FileOperations.destination(of: folder, droppedOn: tmp.url) == nil)
        #expect(FileOperations.destination(of: folder, droppedOn: folder.appendingPathComponent("Inner"))?.lastPathComponent == "Folder")
    }

    @Test func copiesWithoutTouchingTheSource() throws {
        let source = try tmp.write("x.png", "PNG")
        let folder = tmp.file("images")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileOperations.copy(source, to: folder.appendingPathComponent("x.png"))
        #expect(try String(contentsOf: folder.appendingPathComponent("x.png"), encoding: .utf8) == "PNG")
        #expect(try String(contentsOf: source, encoding: .utf8) == "PNG")
        #expect(throws: FileOperations.OperationError.self) { try FileOperations.copy(source, to: folder.appendingPathComponent("x.png")) }
    }

    /// An open document follows a coordinated move (rename in the explorer, or drag to a folder),
    /// so its next save goes to the new place instead of recreating the old file.
    @Test func openDocumentFollowsAMove() async throws {
        let url = try tmp.write("note.md", "text")
        let session = try await DocumentSession.open(url)
        defer { session.close() }
        let target = tmp.file("renamed.md")
        try await Task.detached { try FileOperations.move(url, to: target) }.value
        #expect(await waitUntil { session.url == target.standardizedFileURL })
        session.replaceText("text, edited")
        let result = await session.save()
        guard case .saved = result else { Issue.record("save: \(result)"); return }
        #expect(try String(contentsOf: target, encoding: .utf8) == "text, edited")
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }
}
