import Foundation
import Testing
@testable import StarSlashCore

/// Stage 6: merging one worktree's branch into another on real temporary repositories.
@Suite struct GitMergeTests {
    typealias Fixture = GitWorktreeChangesTests.Fixture

    /// `repo` on trunk plus a worktree `feature` on branch `feature`, identity set.
    private func setUp() async throws -> (Fixture, URL)? {
        guard let fixture = try await Fixture() else { return nil }
        fixture.run(["config", "user.name", "Test"])
        fixture.run(["config", "user.email", "test@example.com"])
        let worktree = try await fixture.add("feature", .new(name: "feature", base: "trunk"))
        return (fixture, worktree.url)
    }

    private func commit(_ text: String, to name: String, in folder: URL, _ fixture: Fixture, message: String) throws {
        try text.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
        fixture.run(["add", "--", name], in: folder)
        fixture.run(["commit", "-q", "-m", message], in: folder)
    }

    private func failure(_ body: () async throws -> Void) async -> GitMerge.Failure? {
        do { try await body(); return nil } catch let error as GitMerge.Failure { return error } catch {
            Issue.record("unexpected \(error)")
            return nil
        }
    }

    @Test func previewsThenMergesWithACommitOrFastForward() async throws {
        guard let (fixture, feature) = try await setUp() else { return }
        try commit("one\n", to: "one.md", in: feature, fixture, message: "Add one")
        try commit("two\n", to: "two.md", in: feature, fixture, message: "Add two")

        let preview = try await GitMerge.preview(source: "feature", target: "trunk", in: fixture.repo, git: fixture.git)
        #expect(preview.commitCount == 2 && preview.commits.map(\.summary) == ["Add two", "Add one"])
        #expect(Set(preview.files) == ["one.md", "two.md"] && preview.canFastForward)

        let ff = try await GitMerge.merge(source: "feature", into: fixture.repo, method: .fastForwardOnly, git: fixture.git, trusted: false)
        guard case .fastForwarded(let head) = ff else { Issue.record("\(ff)"); return }
        #expect(head.summary == "Add two")
        let again = try await GitMerge.merge(source: "feature", into: fixture.repo, method: .mergeCommit, git: fixture.git, trusted: false)
        #expect(again == .upToDate)

        try commit("three\n", to: "three.md", in: feature, fixture, message: "Add three")
        let merged = try await GitMerge.merge(source: "feature", into: fixture.repo, method: .mergeCommit, git: fixture.git, trusted: false)
        guard case .merged(let mergeCommit) = merged else { Issue.record("\(merged)"); return }
        #expect(mergeCommit.summary.contains("feature"))
        #expect(FileManager.default.fileExists(atPath: fixture.repo.appendingPathComponent("three.md").path))

        // Trunk moves on; feature cannot be fast-forwarded into it any more.
        try commit("t\n", to: "t.md", in: fixture.repo, fixture, message: "Trunk only")
        try commit("four\n", to: "four.md", in: feature, fixture, message: "Add four")
        let refused = await failure {
            _ = try await GitMerge.merge(source: "feature", into: fixture.repo, method: .fastForwardOnly, git: fixture.git, trusted: false)
        }
        #expect(refused == .cannotFastForward)
    }

    @Test func conflictsStayInProgressUntilAborted() async throws {
        guard let (fixture, feature) = try await setUp() else { return }
        try commit("feature\n", to: "a.txt", in: feature, fixture, message: "Feature edit")
        try commit("trunk\n", to: "a.txt", in: fixture.repo, fixture, message: "Trunk edit")

        let outcome = try await GitMerge.merge(source: "feature", into: fixture.repo, method: .mergeCommit, git: fixture.git, trusted: false)
        #expect(outcome == .conflicts([fixture.repo.appendingPathComponent("a.txt").standardizedFileURL.path]))
        let inProgress = try await GitMerge.isInProgress(in: fixture.repo, git: fixture.git)
        #expect(inProgress)
        let text = try String(contentsOf: fixture.repo.appendingPathComponent("a.txt"), encoding: .utf8)
        #expect(GitMerge.hasConflictMarkers(text))
        let second = await failure {
            _ = try await GitMerge.merge(source: "feature", into: fixture.repo, method: .mergeCommit, git: fixture.git, trusted: false)
        }
        #expect(second == .mergeInProgress)

        try await GitMerge.abort(in: fixture.repo, git: fixture.git, trusted: false)
        let stillInProgress = try await GitMerge.isInProgress(in: fixture.repo, git: fixture.git)
        #expect(!stillInProgress)
        #expect(try String(contentsOf: fixture.repo.appendingPathComponent("a.txt"), encoding: .utf8) == "trunk\n")
    }

    @Test func refusesADirtyTargetAndUntrustedPrograms() async throws {
        guard let (fixture, feature) = try await setUp() else { return }
        try commit("x\n", to: "x.md", in: feature, fixture, message: "Add x")
        try "edited\n".write(to: fixture.repo.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        let dirty = await failure {
            _ = try await GitMerge.merge(source: "feature", into: fixture.repo, method: .mergeCommit, git: fixture.git, trusted: false)
        }
        #expect(dirty == .targetHasChanges(["a.txt"]))
        fixture.run(["checkout", "-q", "--", "a.txt"])

        let pwned = fixture.base.appendingPathComponent("pwned")
        fixture.run(["config", "merge.evil.driver", "touch '\(pwned.path)'; false"])
        let untrusted = await failure {
            _ = try await GitMerge.merge(source: "feature", into: fixture.repo, method: .mergeCommit, git: fixture.git, trusted: false)
        }
        #expect(untrusted == .programsNeedTrust(["merge.evil.driver"]))
        #expect(!FileManager.default.fileExists(atPath: pwned.path))
    }

    @Test func conflictMarkers() {
        #expect(GitMerge.hasConflictMarkers("a\n<<<<<<< HEAD\nb\n=======\nc\n>>>>>>> feature\n"))
        #expect(!GitMerge.hasConflictMarkers("a\n<<<<<<<< not a marker\n== heading ==\n"))
    }
}
