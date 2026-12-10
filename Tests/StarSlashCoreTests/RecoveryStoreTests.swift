import Foundation
import Testing
@testable import StarSlashCore

@Suite struct RecoveryStoreTests {
    init() { TestEnvironment.prepare() }

    /// A document URL unique to this test; nothing needs to exist on disk.
    private func documentURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("doc-\(UUID().uuidString).md")
    }

    @Test func recoveryDirectoryIsOverriddenForTests() {
        #expect(AppPaths.recovery == TestEnvironment.recoveryDirectory)
        #expect(!AppPaths.recovery.path.contains("Application Support"))
    }

    @Test func saveAndList() throws {
        let doc = documentURL()
        let file = try RecoveryStore.save("unsaved čćž", for: doc, kind: .unsavedBuffer)
        #expect(file.deletingLastPathComponent().standardizedFileURL == AppPaths.recovery.standardizedFileURL)
        try RecoveryStore.save("from disk", for: doc, kind: .externalVersion)

        let snapshots = RecoveryStore.snapshots(for: doc)
        #expect(snapshots.count == 2)
        #expect(Set(snapshots.map(\.kind)) == [.unsavedBuffer, .externalVersion])
        #expect(snapshots.allSatisfy { $0.originalPath == doc.standardizedFileURL.path })
        #expect(snapshots.allSatisfy { !$0.fileName.isEmpty })
        #expect(RecoveryStore.unsavedBuffer(for: doc)?.text == "unsaved čćž")
        // Newest first.
        #expect(snapshots.first?.kind == .externalVersion)
        #expect(RecoveryStore.allUnsavedBuffers().contains { $0.originalPath == doc.standardizedFileURL.path && $0.text == "unsaved čćž" })
        // Other documents are not mixed in.
        #expect(RecoveryStore.snapshots(for: documentURL()).isEmpty)
    }

    @Test func unsavedBufferIsOverwrittenNotAccumulated() throws {
        let doc = documentURL()
        try RecoveryStore.save("one", for: doc, kind: .unsavedBuffer)
        try RecoveryStore.save("two", for: doc, kind: .unsavedBuffer)
        let buffers = RecoveryStore.snapshots(for: doc).filter { $0.kind == .unsavedBuffer }
        #expect(buffers.count == 1)
        #expect(buffers.first?.text == "two")
    }

    @Test func removeUnsavedBufferKeepsOtherKinds() throws {
        let doc = documentURL()
        try RecoveryStore.save("buffer", for: doc, kind: .unsavedBuffer)
        try RecoveryStore.save("external", for: doc, kind: .externalVersion)
        try RecoveryStore.save("discarded", for: doc, kind: .discardedLocal)
        RecoveryStore.removeUnsavedBuffer(for: doc)
        #expect(RecoveryStore.unsavedBuffer(for: doc) == nil)
        #expect(Set(RecoveryStore.snapshots(for: doc).map(\.kind)) == [.externalVersion, .discardedLocal])
        // Removing again is harmless.
        RecoveryStore.removeUnsavedBuffer(for: doc)
    }

    @Test func rapidSnapshotsOfTheSameKindAreAllKept() throws {
        let doc = documentURL()
        for i in 0..<5 { try RecoveryStore.save("external \(i)", for: doc, kind: .externalVersion) }
        let texts = Set(RecoveryStore.snapshots(for: doc).map(\.text))
        #expect(texts == Set((0..<5).map { "external \($0)" }))
    }

    @Test func pruneKeepsNewestAndNeverTheUnsavedBuffer() throws {
        let doc = documentURL()
        try RecoveryStore.save("buffer", for: doc, kind: .unsavedBuffer)
        let total = RecoveryStore.retainedPerDocument + 5
        for i in 0..<total { try RecoveryStore.save("v\(i)", for: doc, kind: .externalVersion) }
        let snapshots = RecoveryStore.snapshots(for: doc)
        let versions = snapshots.filter { $0.kind == .externalVersion }
        #expect(versions.count == RecoveryStore.retainedPerDocument)
        #expect(Set(versions.map(\.text)) == Set((5..<total).map { "v\($0)" }))
        #expect(RecoveryStore.unsavedBuffer(for: doc)?.text == "buffer")
    }

    @Test func pathsAreStandardised() throws {
        let doc = documentURL()
        let messy = doc.deletingLastPathComponent().appendingPathComponent("./x/../\(doc.lastPathComponent)")
        try RecoveryStore.save("same doc", for: messy, kind: .unsavedBuffer)
        #expect(RecoveryStore.unsavedBuffer(for: doc)?.text == "same doc")
    }
}
