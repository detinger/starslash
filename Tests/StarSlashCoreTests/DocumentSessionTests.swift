import Foundation
import Testing
@testable import StarSlashCore

@MainActor
@Suite struct DocumentSessionTests {
    let tmp: TemporaryDirectory

    init() throws {
        TestEnvironment.prepare()
        tmp = try TemporaryDirectory()
    }

    private func open(_ text: String, name: String = "doc.md") async throws -> (DocumentSession, URL) {
        let url = try tmp.write(name, text)
        let session = try await DocumentSession.open(url)
        return (session, url)
    }

    private func disk(_ url: URL) throws -> String { try String(contentsOf: url, encoding: .utf8) }

    private func snapshots(_ session: DocumentSession, _ kind: RecoveryStore.Kind) -> [String] {
        RecoveryStore.snapshots(for: session.url).filter { $0.kind == kind }.map(\.text)
    }

    /// Simulates another app or agent replacing the file (uncoordinated, like most CLI tools).
    private func externalWrite(_ text: String, to url: URL) throws {
        try Data(text.utf8).write(to: url, options: .atomic)
    }

    // MARK: Open / edit / save

    @Test func openEditSave() async throws {
        let (session, url) = try await open("# Naslov\n\nTekst čćž.\n")
        defer { session.close() }
        #expect(session.text == "# Naslov\n\nTekst čćž.\n")
        #expect(session.displayName == "doc.md")
        #expect(!session.isDirty)
        #expect(session.availability == .ready)
        #expect(session.base?.digest == Digest.sha256Hex("# Naslov\n\nTekst čćž.\n"))

        session.replaceText("# Naslov\n\nNovi tekst.\n")
        #expect(session.isDirty)
        #expect(try disk(url) == "# Naslov\n\nTekst čćž.\n")

        let result = await session.save()
        guard case .saved = result else { Issue.record("expected .saved, got \(result)"); return }
        #expect(try disk(url) == "# Naslov\n\nNovi tekst.\n")
        #expect(!session.isDirty)
        #expect(session.availability == .ready)
        #expect(session.base?.digest == Digest.sha256Hex("# Naslov\n\nNovi tekst.\n"))
        #expect(RecoveryStore.unsavedBuffer(for: session.url) == nil)

        // A second save uses the new base.
        session.replaceText("again\n")
        guard case .saved = await session.save() else { Issue.record("second save failed"); return }
        #expect(try disk(url) == "again\n")
    }

    @Test func noteEditedAfterDirectBufferEdit() async throws {
        let (session, url) = try await open("one")
        defer { session.close() }
        let buffer = StringTextBuffer(session.text)
        session.attach(buffer: buffer)
        buffer.replaceContents(with: "one two")
        session.noteEdited()
        #expect(session.isDirty)
        #expect(session.text == "one two")
        guard case .saved = await session.save() else { Issue.record("save failed"); return }
        #expect(try disk(url) == "one two")
    }

    @Test func savePreservesBOMAndCRLF() async throws {
        let url = tmp.file("crlf.md")
        let original = Data([0xEF, 0xBB, 0xBF]) + Data("a\r\nb\r\n".utf8)
        try original.write(to: url)
        let session = try await DocumentSession.open(url)
        defer { session.close() }
        #expect(session.text == "a\nb\n")
        #expect(session.format.hasBOM)
        #expect(session.format.lineEnding == .crlf)
        session.replaceText("a\nb\nc\n")
        guard case .saved = await session.save() else { Issue.record("save failed"); return }
        #expect(try Data(contentsOf: url) == Data([0xEF, 0xBB, 0xBF]) + Data("a\r\nb\r\nc\r\n".utf8))
    }

    @Test func unencodableSaveFailsWithoutTouchingDisk() async throws {
        let url = tmp.file("legacy.md")
        let cp1250 = Data([0xE8, 0xE6, 0x9E, 0x0A]) // "čćž\n"
        try cp1250.write(to: url)
        let session = try await DocumentSession.open(url)
        defer { session.close() }
        #expect(session.format.isGuessedEncoding)
        session.replaceText("čćž 🚀\n")
        guard case .failed = await session.save() else { Issue.record("expected failure"); return }
        if case .error = session.availability {} else { Issue.record("expected .error, got \(session.availability)") }
        #expect(try Data(contentsOf: url) == cp1250)
        #expect(session.isDirty)
    }

    // MARK: External changes

    @Test func externalChangeWhileCleanReloads() async throws {
        let (session, url) = try await open("original\n")
        defer { session.close() }
        try externalWrite("changed by agent\n", to: url)
        session.reconcileWithDisk()
        #expect(await waitUntil { session.text == "changed by agent\n" })
        #expect(!session.isDirty)
        #expect(session.availability == .ready)
        #expect(session.externalText == nil)
        #expect(session.base?.digest == Digest.sha256Hex("changed by agent\n"))
        // And the reloaded state saves cleanly.
        session.replaceText("mine\n")
        guard case .saved = await session.save() else { Issue.record("save failed"); return }
        #expect(try disk(url) == "mine\n")
    }

    @Test func reconcileWithUnchangedDiskDoesNothing() async throws {
        let (session, _) = try await open("same\n")
        defer { session.close() }
        session.replaceText("dirty\n")
        session.reconcileWithDisk()
        try await Task.sleep(for: .milliseconds(200))
        #expect(session.availability == .ready)
        #expect(session.text == "dirty\n")
        #expect(session.isDirty)
    }

    @Test func externalChangeWhileDirtyIsAConflictKeepingBothVersions() async throws {
        let (session, url) = try await open("base\n")
        defer { session.close() }
        session.replaceText("local edit\n")
        try externalWrite("external edit\n", to: url)
        session.reconcileWithDisk()
        #expect(await waitUntil { session.availability == .externalConflict })
        #expect(session.text == "local edit\n")
        #expect(session.externalText == "external edit\n")
        #expect(session.isDirty)
        #expect(snapshots(session, .externalVersion) == ["external edit\n"])
        #expect(snapshots(session, .unsavedBuffer) == ["local edit\n"])

        // Saving is refused while the conflict is open.
        guard case .conflict = await session.save() else { Issue.record("expected .conflict"); return }
        #expect(try disk(url) == "external edit\n")

        // Repeated reconciles do not duplicate the external snapshot.
        session.reconcileWithDisk()
        try await Task.sleep(for: .milliseconds(200))
        #expect(snapshots(session, .externalVersion).count == 1)
    }

    @Test func resolveKeepingLocalThenSaveOverwrites() async throws {
        let (session, url) = try await open("base\n")
        defer { session.close() }
        session.replaceText("local\n")
        try externalWrite("external\n", to: url)
        session.reconcileWithDisk()
        #expect(await waitUntil { session.availability == .externalConflict })

        session.resolveConflictKeepingLocal()
        #expect(session.availability == .ready)
        #expect(session.externalText == nil)
        #expect(session.isDirty)
        guard case .saved = await session.save() else { Issue.record("save failed"); return }
        #expect(try disk(url) == "local\n")
        #expect(!session.isDirty)
        // The overwritten external version is still recoverable.
        #expect(snapshots(session, .externalVersion) == ["external\n"])
    }

    @Test func resolveKeepingLocalWhenBufferIsCleanStillSaves() async throws {
        let (session, url) = try await open("base\n")
        defer { session.close() }
        session.replaceText("local\n")
        guard case .saved = await session.save() else { Issue.record("save failed"); return }
        // Conflict detected by a save of a clean buffer (another app wrote in between).
        try externalWrite("external\n", to: url)
        guard case .conflict = await session.save() else { Issue.record("expected conflict"); return }
        #expect(session.availability == .externalConflict)
        session.resolveConflictKeepingLocal()
        #expect(session.isDirty, "keeping local must leave something to save")
        guard case .saved = await session.save() else { Issue.record("save failed"); return }
        #expect(try disk(url) == "local\n")
    }

    @Test func resolveUsingDiskKeepsDiscardedLocalInRecovery() async throws {
        let (session, url) = try await open("base\n")
        defer { session.close() }
        session.replaceText("local work\n")
        try externalWrite("external\n", to: url)
        session.reconcileWithDisk()
        #expect(await waitUntil { session.availability == .externalConflict })

        session.resolveConflictUsingDisk()
        #expect(session.text == "external\n")
        #expect(!session.isDirty)
        #expect(session.availability == .ready)
        #expect(snapshots(session, .discardedLocal) == ["local work\n"])
        #expect(RecoveryStore.unsavedBuffer(for: session.url) == nil)

        session.replaceText("external + more\n")
        guard case .saved = await session.save() else { Issue.record("save failed"); return }
        #expect(try disk(url) == "external + more\n")
    }

    @Test func saveAfterUnnoticedExternalEditNeverOverwrites() async throws {
        let (session, url) = try await open("base\n")
        defer { session.close() }
        session.replaceText("local\n")
        try externalWrite("external\n", to: url) // no reconcile: the save itself must notice
        guard case .conflict = await session.save() else { Issue.record("expected conflict"); return }
        #expect(try disk(url) == "external\n")
        #expect(session.availability == .externalConflict)
        #expect(session.externalText == "external\n")
        #expect(session.text == "local\n")
        #expect(session.isDirty)
        #expect(snapshots(session, .externalVersion) == ["external\n"])
    }

    @Test func conflictClearsWhenDiskReturnsToBase() async throws {
        let (session, url) = try await open("base\n")
        defer { session.close() }
        session.replaceText("local\n")
        try externalWrite("external\n", to: url)
        session.reconcileWithDisk()
        #expect(await waitUntil { session.availability == .externalConflict })

        try externalWrite("base\n", to: url) // e.g. `git checkout` reverted the file
        session.reconcileWithDisk()
        #expect(await waitUntil { session.availability == .ready })
        #expect(session.externalText == nil)
        #expect(session.text == "local\n")
        guard case .saved = await session.save() else { Issue.record("save failed"); return }
        #expect(try disk(url) == "local\n")
        #expect(snapshots(session, .externalVersion) == ["external\n"])
    }

    @Test func secondExternalVersionDuringConflictIsTracked() async throws {
        let (session, url) = try await open("base\n")
        defer { session.close() }
        session.replaceText("local\n")
        try externalWrite("external 1\n", to: url)
        session.reconcileWithDisk()
        #expect(await waitUntil { session.externalText == "external 1\n" })
        try externalWrite("external 2\n", to: url)
        session.reconcileWithDisk()
        #expect(await waitUntil { session.externalText == "external 2\n" })
        #expect(Set(snapshots(session, .externalVersion)) == ["external 1\n", "external 2\n"])
        session.resolveConflictKeepingLocal()
        guard case .saved = await session.save() else { Issue.record("save failed"); return }
        #expect(try disk(url) == "local\n")
    }

    // MARK: Deletion

    @Test func deletedFileBecomesMissingOnDisk() async throws {
        let (session, url) = try await open("base\n")
        defer { session.close() }
        session.replaceText("unsaved\n")
        try FileManager.default.removeItem(at: url)
        session.reconcileWithDisk()
        #expect(await waitUntil { session.availability == .missingOnDisk })
        #expect(session.text == "unsaved\n")
        #expect(session.isDirty)
    }

    @Test func saveDetectsDeletionThenRecreatesOnExplicitSave() async throws {
        let (session, url) = try await open("base\n")
        defer { session.close() }
        session.replaceText("unsaved\n")
        try FileManager.default.removeItem(at: url)
        guard case .conflict = await session.save() else { Issue.record("expected conflict"); return }
        #expect(session.availability == .missingOnDisk)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(snapshots(session, .unsavedBuffer) == ["unsaved\n"])

        // The user saves again: the file is recreated.
        guard case .saved = await session.save() else { Issue.record("save failed"); return }
        #expect(try disk(url) == "unsaved\n")
        #expect(session.availability == .ready)
        #expect(!session.isDirty)
    }

    @Test func recreatingRefusesIfSomethingAppearedAtThePath() async throws {
        let (session, url) = try await open("base\n")
        defer { session.close() }
        session.replaceText("unsaved\n")
        try FileManager.default.removeItem(at: url)
        session.reconcileWithDisk()
        #expect(await waitUntil { session.availability == .missingOnDisk })
        try externalWrite("someone recreated it\n", to: url)
        guard case .conflict = await session.save() else { Issue.record("expected conflict"); return }
        #expect(try disk(url) == "someone recreated it\n")
        #expect(session.availability == .externalConflict)
        #expect(session.externalText == "someone recreated it\n")
    }

    @Test func fileReappearingRestoresReadyState() async throws {
        let (session, url) = try await open("base\n")
        defer { session.close() }
        try FileManager.default.removeItem(at: url)
        session.reconcileWithDisk()
        #expect(await waitUntil { session.availability == .missingOnDisk })
        try externalWrite("base\n", to: url)
        session.reconcileWithDisk()
        #expect(await waitUntil { session.availability == .ready })
    }

    // MARK: Races

    /// Reconciles queued around saves must never revert the buffer to pre-save disk contents.
    @Test func reconcileRacingWithSaveNeverRevertsBuffer() async throws {
        let (session, url) = try await open("v0\n")
        defer { session.close() }
        for i in 1...25 {
            session.replaceText("v\(i)\n")
            session.reconcileWithDisk()
            guard case .saved = await session.save() else { Issue.record("save \(i) failed"); return }
            #expect(session.text == "v\(i)\n")
        }
        try await Task.sleep(for: .milliseconds(300))
        #expect(session.text == "v25\n")
        #expect(!session.isDirty)
        #expect(session.availability == .ready)
        #expect(try disk(url) == "v25\n")
    }

    @Test func closeRemovesUnsavedBufferOnlyWhenClean() async throws {
        let (dirty, _) = try await open("a", name: "a.md")
        dirty.replaceText("dirty")
        try RecoveryStore.save("dirty", for: dirty.url, kind: .unsavedBuffer)
        dirty.close()
        #expect(RecoveryStore.unsavedBuffer(for: dirty.url)?.text == "dirty")

        let (clean, _) = try await open("b", name: "b.md")
        try RecoveryStore.save("stale", for: clean.url, kind: .unsavedBuffer)
        clean.close()
        #expect(RecoveryStore.unsavedBuffer(for: clean.url) == nil)
    }
}
