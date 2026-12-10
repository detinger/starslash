import Foundation
import Testing
@testable import StarSlashCore

@Suite struct CoordinatedFileIOTests {
    /// Runs `body` and returns the conflict payload, or records an issue if it did not throw a conflict.
    private func expectConflict(
        _ body: () throws -> DiskState,
        sourceLocation: SourceLocation = #_sourceLocation
    ) -> (current: Data?, state: DiskState?)? {
        do {
            _ = try body()
            Issue.record("expected FileIOError.conflict, write succeeded", sourceLocation: sourceLocation)
        } catch FileIOError.conflict(let current, let state) {
            return (current, state)
        } catch {
            Issue.record("expected FileIOError.conflict, got \(error)", sourceLocation: sourceLocation)
        }
        return nil
    }

    @Test func readReturnsDataAndState() throws {
        let tmp = try TemporaryDirectory()
        let url = try tmp.write("a.md", "hello")
        let (data, state) = try CoordinatedFileIO.read(url)
        #expect(data == Data("hello".utf8))
        #expect(state == DiskState(data: data, modificationDate: state.modificationDate))
        #expect(state.size == 5)
        #expect(state.digest == Digest.sha256Hex("hello"))
        #expect(state.modificationDate != nil)
    }

    @Test func currentStateOfMissingFileIsNil() throws {
        let tmp = try TemporaryDirectory()
        #expect(try CoordinatedFileIO.currentState(tmp.file("missing.md")) == nil)
    }

    @Test func writeWithMatchingBaseSucceeds() throws {
        let tmp = try TemporaryDirectory()
        let url = try tmp.write("a.md", "v1")
        let (_, base) = try CoordinatedFileIO.read(url)
        let newState = try CoordinatedFileIO.write(Data("v2".utf8), to: url, expectedBase: base)
        #expect(try Data(contentsOf: url) == Data("v2".utf8))
        #expect(newState.digest == Digest.sha256Hex("v2"))
        // The returned state is a valid base for the next save.
        _ = try CoordinatedFileIO.write(Data("v3".utf8), to: url, expectedBase: newState)
        #expect(try String(contentsOf: url, encoding: .utf8) == "v3")
    }

    @Test func externalModificationIsAConflictWithCurrentData() throws {
        let tmp = try TemporaryDirectory()
        let url = try tmp.write("a.md", "base")
        let (_, base) = try CoordinatedFileIO.read(url)
        try Data("external edit".utf8).write(to: url)

        let conflict = expectConflict { try CoordinatedFileIO.write(Data("mine".utf8), to: url, expectedBase: base) }
        #expect(conflict?.current == Data("external edit".utf8))
        #expect(conflict?.state?.digest == Digest.sha256Hex("external edit"))
        // Nothing was overwritten.
        #expect(try String(contentsOf: url, encoding: .utf8) == "external edit")
    }

    @Test func sameSizeExternalModificationIsDetected() throws {
        let tmp = try TemporaryDirectory()
        let url = try tmp.write("a.md", "aaaa")
        let (_, base) = try CoordinatedFileIO.read(url)
        try Data("bbbb".utf8).write(to: url)
        let conflict = expectConflict { try CoordinatedFileIO.write(Data("cccc".utf8), to: url, expectedBase: base) }
        #expect(conflict?.current == Data("bbbb".utf8))
        #expect(try String(contentsOf: url, encoding: .utf8) == "bbbb")
    }

    @Test func deletedFileWithBaseIsAConflictWithoutCurrent() throws {
        let tmp = try TemporaryDirectory()
        let url = try tmp.write("a.md", "base")
        let (_, base) = try CoordinatedFileIO.read(url)
        try FileManager.default.removeItem(at: url)

        let conflict = expectConflict { try CoordinatedFileIO.write(Data("mine".utf8), to: url, expectedBase: base) }
        #expect(conflict != nil)
        #expect(conflict?.current == nil)
        #expect(conflict?.state == nil)
        // The deleted file was not silently recreated.
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func nilBaseWhenFileExistsIsAConflict() throws {
        let tmp = try TemporaryDirectory()
        let url = try tmp.write("a.md", "someone else's file")
        let conflict = expectConflict { try CoordinatedFileIO.write(Data("mine".utf8), to: url, expectedBase: nil) }
        #expect(conflict?.current == Data("someone else's file".utf8))
        #expect(try String(contentsOf: url, encoding: .utf8) == "someone else's file")
    }

    @Test func nilBaseCreatesNewFile() throws {
        let tmp = try TemporaryDirectory()
        let url = tmp.file("new file čćž.md")
        let state = try CoordinatedFileIO.write(Data("fresh".utf8), to: url, expectedBase: nil)
        #expect(try String(contentsOf: url, encoding: .utf8) == "fresh")
        #expect(state.digest == Digest.sha256Hex("fresh"))
        #expect(state.size == 5)
    }

    @Test func replacePreservesPOSIXPermissions() throws {
        let tmp = try TemporaryDirectory()
        let url = try tmp.write("perm.md", "v1")
        let fm = FileManager.default
        try fm.setAttributes([.posixPermissions: 0o640], ofItemAtPath: url.path)
        let (_, base) = try CoordinatedFileIO.read(url)
        _ = try CoordinatedFileIO.write(Data("v2".utf8), to: url, expectedBase: base)
        let perms = try fm.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        #expect(perms == 0o640)
        #expect(try String(contentsOf: url, encoding: .utf8) == "v2")
    }

    @Test func replaceLeavesNoTemporaryFilesBehind() throws {
        let tmp = try TemporaryDirectory()
        let url = try tmp.write("a.md", "v1")
        let (_, base) = try CoordinatedFileIO.read(url)
        _ = try CoordinatedFileIO.write(Data("v2".utf8), to: url, expectedBase: base)
        let names = try FileManager.default.contentsOfDirectory(atPath: tmp.url.path)
        #expect(names == ["a.md"])
    }

    @Test func conflictErrorDescriptions() {
        #expect(FileIOError.conflict(current: nil, state: nil).errorDescription?.contains("removed") == true)
        let state = DiskState(data: Data("x".utf8), modificationDate: nil)
        #expect(FileIOError.conflict(current: Data("x".utf8), state: state).errorDescription?.contains("changed") == true)
    }
}
