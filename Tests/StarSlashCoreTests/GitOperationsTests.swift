import Foundation
import Testing
@testable import StarSlashCore

/// Branches, remotes, stashes, history, cherry-pick and rebase on real temporary repositories.
@Suite struct GitOperationsTests {
    typealias Fixture = GitWorktreeChangesTests.Fixture

    /// The fixture with an identity in its config (commands under test make commits) and a bare
    /// `origin` that has `trunk`.
    private func setUp(remote: Bool = false) async throws -> Fixture? {
        guard let fixture = try await Fixture() else { return nil }
        fixture.run(["config", "user.name", "Test"])
        fixture.run(["config", "user.email", "test@example.com"])
        if remote {
            let origin = fixture.url("origin.git")
            fixture.run(["init", "-q", "--bare", "-b", "trunk", origin.path], in: fixture.base)
            fixture.run(["remote", "add", "origin", origin.path])
            fixture.run(["push", "-q", "-u", "origin", "trunk"])
        }
        return fixture
    }

    private func commit(_ text: String, to name: String, in folder: URL, _ fixture: Fixture, message: String) throws {
        try text.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
        fixture.run(["add", "--", name], in: folder)
        fixture.run(["commit", "-q", "-m", message], in: folder)
    }

    private func failure(_ body: () async throws -> Void) async -> GitOperationFailure? {
        do { try await body(); return nil } catch let error as GitOperationFailure { return error } catch {
            Issue.record("unexpected \(error)")
            return nil
        }
    }

    private func status(_ fixture: Fixture, _ folder: URL? = nil) async throws -> GitStatus.Repository {
        try #require(try await GitStatus.status(of: folder ?? fixture.repo, git: fixture.git))
    }

    @Test func trackingHeaders() {
        #expect(GitStatus.tracking("main...origin/main [ahead 1, behind 2]") == ("origin/main", 1, 2, false))
        #expect(GitStatus.tracking("main...origin/main") == ("origin/main", 0, 0, false))
        #expect(GitStatus.tracking("main...origin/main [behind 3]") == ("origin/main", 0, 3, false))
        #expect(GitStatus.tracking("feature...origin/feature [gone]") == ("origin/feature", 0, 0, true))
        #expect(GitStatus.tracking("main") == (nil, 0, 0, false))
        #expect(GitStatus.tracking("No commits yet on main") == (nil, 0, 0, false))
        #expect(GitStatus.tracking("HEAD (no branch)") == (nil, 0, 0, false))
    }

    @Test func branchesAreCreatedSwitchedRenamedAndDeleted() async throws {
        guard let f = try await setUp() else { return }
        try await GitBranches.create("side", switchTo: false, in: f.repo, git: f.git, trusted: false)
        var branches = try await GitBranches.list(in: f.repo, git: f.git)
        #expect(branches.map(\.name) == ["trunk", "side"] && branches[0].isCurrent && branches[0].worktreePath == f.repo.path)
        #expect(f.run(["symbolic-ref", "--short", "HEAD"]) == "trunk")

        try await GitBranches.create("from-side", from: "side", switchTo: true, in: f.repo, git: f.git, trusted: false)
        branches = try await GitBranches.list(in: f.repo, git: f.git)
        #expect(branches.first?.name == "from-side" && branches.first?.isCurrent == true && branches.first?.summary == "init")
    }

    @Test func branchNamesAreValidatedAndCheckoutsAreSafe() async throws {
        guard let f = try await setUp() else { return }
        for bad in ["-x", "a b", "a..b", "@{-1}", ""] {
            await #expect(throws: (any Error).self) { try await GitBranches.create(bad, switchTo: true, in: f.repo, git: f.git, trusted: false) }
        }
        try await GitBranches.create("feature/ü", switchTo: true, in: f.repo, git: f.git, trusted: false)
        #expect(try await status(f).branch == "feature/ü")
        try commit("f\n", to: "f.md", in: f.repo, f, message: "On feature")

        // Uncommitted changes that a switch would overwrite: Git refuses, nothing is lost.
        let trunk = try await GitBranches.list(in: f.repo, git: f.git).first { $0.name == "trunk" }!
        try "mine\n".write(to: f.repo.appendingPathComponent("f.md"), atomically: true, encoding: .utf8)
        await #expect(throws: GitOperationFailure.self) { try await GitBranches.switchTo(trunk, in: f.repo, git: f.git, trusted: false) }
        #expect(try String(contentsOf: f.repo.appendingPathComponent("f.md"), encoding: .utf8) == "mine\n")
        f.run(["checkout", "-q", "--", "f.md"])

        try await GitBranches.switchTo(trunk, in: f.repo, git: f.git, trusted: false)
        #expect(try await status(f).branch == "trunk")
        #expect(!FileManager.default.fileExists(atPath: f.repo.appendingPathComponent("f.md").path))

        // Not merged: a plain delete is refused; forcing is a separate choice.
        await #expect(throws: GitOperationFailure.self) { try await GitBranches.delete("feature/ü", force: false, in: f.repo, git: f.git, trusted: false) }
        try await GitBranches.rename("feature/ü", to: "done", in: f.repo, git: f.git, trusted: false)
        try await GitBranches.delete("done", force: true, in: f.repo, git: f.git, trusted: false)
        #expect(try await GitBranches.list(in: f.repo, git: f.git).map(\.name) == ["trunk"])

        // Checking out runs no filter an untrusted repository's config names.
        f.run(["config", "filter.evil.smudge", "touch \(f.base.path)/pwned"])
        f.run(["branch", "other"])
        let other = try await GitBranches.list(in: f.repo, git: f.git).first { $0.name == "other" }!
        let refused = await failure { try await GitBranches.switchTo(other, in: f.repo, git: f.git, trusted: false) }
        #expect(refused == .programsNeedTrust(["filter.evil"]))
    }

    @Test func fetchPullAndPushWithARemote() async throws {
        guard let f = try await setUp(remote: true) else { return }
        // A second clone moves the remote ahead.
        let other = f.url("other")
        f.run(["clone", "-q", f.url("origin.git").path, other.path], in: f.base)
        try commit("remote\n", to: "r.md", in: other, f, message: "Remote change")
        f.run(["push", "-q"], in: other)

        try await GitRemote.fetch(in: f.repo, git: f.git, trusted: false)
        var repository = try await status(f)
        #expect(repository.upstream == "origin/trunk" && repository.behind == 1 && repository.ahead == 0)
        let branches = try await GitBranches.list(in: f.repo, git: f.git)
        #expect(branches.contains { $0.isRemote && $0.name == "origin/trunk" })
        #expect(branches.first { $0.name == "trunk" }?.behind == 1)

        let pulled = try await GitRemote.pull(.fastForwardOnly, in: f.repo, git: f.git, trusted: false)
        guard case .done(_, let summary) = pulled else { Issue.record("\(pulled)"); return }
        #expect(summary == "Remote change")

        // Both sides move: fast-forward only refuses, a merge pull works.
        try commit("mine\n", to: "m.md", in: f.repo, f, message: "Local change")
        try commit("theirs\n", to: "t.md", in: other, f, message: "Their change")
        f.run(["pull", "-q", "--ff-only"], in: other)
        f.run(["push", "-q"], in: other)
        // origin is a folder on this Mac: receiving a push, it would run its own hooks.
        let origin = f.url("origin.git")
        let hook = origin.appendingPathComponent("hooks/pre-receive")
        try "#!/bin/sh\ntouch '\(f.base.path)/hooked'\n".write(to: hook, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
        let local = await failure { try await GitRemote.push(in: f.repo, git: f.git, trusted: false) }
        #expect(local == .programsNeedTrust(["the hooks of \(origin.path)"]))
        #expect(!FileManager.default.fileExists(atPath: f.base.appendingPathComponent("hooked").path))
        try FileManager.default.removeItem(at: hook)
        let rejected = await failure { try await GitRemote.push(in: f.repo, git: f.git, trusted: true) }
        #expect(rejected?.localizedDescription.contains("never force-pushes") == true)
        let refused = await failure { _ = try await GitRemote.pull(.fastForwardOnly, in: f.repo, git: f.git, trusted: false) }
        #expect(refused?.localizedDescription.contains("cannot simply move forward") == true)
        let merged = try await GitRemote.pull(.merge, in: f.repo, git: f.git, trusted: false)
        guard case .done = merged else { Issue.record("\(merged)"); return }
        try await GitRemote.push(in: f.repo, git: f.git, trusted: true)
        repository = try await status(f)
        #expect(repository.ahead == 0 && repository.behind == 0)

        // A new branch has no upstream until it is published.
        f.run(["switch", "-q", "-c", "topic"])
        let noUpstream = await failure { try await GitRemote.push(in: f.repo, git: f.git, trusted: false) }
        #expect(noUpstream == .noUpstream("topic"))
        try await GitRemote.push(in: f.repo, publishingTo: "origin", git: f.git, trusted: true)
        #expect(try await status(f).upstream == "origin/topic")

        // A transport program in the repository's own config waits for trust.
        f.run(["config", "core.sshCommand", "touch \(f.base.path)/pwned; ssh"])
        let untrusted = await failure { try await GitRemote.fetch(in: f.repo, git: f.git, trusted: false) }
        #expect(untrusted == .programsNeedTrust(["core.sshcommand"]))
        #expect(!FileManager.default.fileExists(atPath: f.base.appendingPathComponent("pwned").path))
    }

    @Test func stashesAreKeptAppliedAndDropped() async throws {
        guard let f = try await setUp() else { return }
        let nothing = await failure { try await GitStash.push(message: nil, includeUntracked: true, in: f.repo, git: f.git, trusted: false) }
        #expect(nothing == .nothingToStash)

        try "changed\n".write(to: f.repo.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try "new\n".write(to: f.repo.appendingPathComponent("new.md"), atomically: true, encoding: .utf8)
        try await GitStash.push(message: "WIP: both", includeUntracked: true, in: f.repo, git: f.git, trusted: false)
        #expect(try await status(f).entries.isEmpty)
        let stashes = try await GitStash.list(in: f.repo, git: f.git)
        #expect(stashes.count == 1 && stashes[0].index == 0 && stashes[0].message.hasSuffix("WIP: both"))
        let files = try await GitStash.files(of: stashes[0], in: f.repo, git: f.git)
        #expect(Set(files.map(\.path)) == ["a.txt", "new.md"])

        // A conflicting change in the worktree: the stash stays, conflicts are reported.
        try commit("other\n", to: "a.txt", in: f.repo, f, message: "Other change")
        let applied = try await GitStash.apply(stashes[0], pop: true, in: f.repo, git: f.git, trusted: false)
        guard case .conflicts(let paths) = applied else { Issue.record("\(applied)"); return }
        #expect(paths == [f.repo.appendingPathComponent("a.txt").standardizedFileURL.path])
        #expect(try await GitStash.list(in: f.repo, git: f.git).count == 1)

        f.run(["checkout", "-q", "HEAD", "--", "a.txt"])
        f.run(["reset", "-q"])
        try? FileManager.default.removeItem(at: f.repo.appendingPathComponent("new.md"))
        try await GitStash.drop(stashes[0], in: f.repo, git: f.git, trusted: false)
        #expect(try await GitStash.list(in: f.repo, git: f.git).isEmpty)
    }

    @Test func historyOfTheRepositoryAndOfAFileAcrossARename() async throws {
        guard let f = try await setUp() else { return }
        try commit("one\n", to: "notes.md", in: f.repo, f, message: "Add notes")
        try commit("one\ntwo\n", to: "notes.md", in: f.repo, f, message: "Extend notes")
        f.run(["mv", "notes.md", "Notes Renamed.md"])
        f.run(["commit", "-q", "-m", "Rename notes"])
        f.run(["tag", "v1"])

        let log = try await GitHistory.log(in: f.repo, git: f.git)
        #expect(log.map(\.subject) == ["Rename notes", "Extend notes", "Add notes", "init"])
        #expect(log[0].refs.contains("tag: v1") && log[0].refs.contains { $0.contains("trunk") })
        #expect(log.last?.parents.isEmpty == true && log[0].author == "Test")

        let renamed = f.repo.appendingPathComponent("Notes Renamed.md")
        let fileLog = try await GitHistory.log(in: f.repo, file: renamed, git: f.git)
        #expect(fileLog.map(\.subject) == ["Rename notes", "Extend notes", "Add notes"])
        #expect(fileLog.map(\.path) == ["Notes Renamed.md", "notes.md", "notes.md"])

        let changes = try await GitHistory.files(of: log[1], in: f.repo, git: f.git)
        #expect(changes == [.init(status: "M", path: "notes.md")])
        let rename = try await GitHistory.files(of: log[0], in: f.repo, git: f.git)
        #expect(rename.first?.status == "R" && rename.first?.originalPath == "notes.md")
        let change = try await GitHistory.change(of: changes[0], in: log[1], root: f.repo, git: f.git)
        #expect(change.before == "one\n" && change.after == "one\ntwo\n")
        #expect(try await GitHistory.text(of: "notes.md", at: log[2].hash, in: f.repo, git: f.git) == "one\n")
        #expect(try await GitHistory.text(of: "missing.md", at: log[2].hash, in: f.repo, git: f.git) == nil)
        let first = try await GitHistory.files(of: log[3], in: f.repo, git: f.git)
        #expect(Set(first.map(\.path)) == [".gitignore", "a.txt"] && first.allSatisfy { $0.status == "A" })
    }

    @Test func cherryPickCleanConflictingAndAlreadyThere() async throws {
        guard let f = try await setUp() else { return }
        f.run(["switch", "-q", "-c", "feature"])
        try commit("fix\n", to: "fix.md", in: f.repo, f, message: "Fix")
        try commit("feature a\n", to: "a.txt", in: f.repo, f, message: "Feature a")
        let featureLog = try await GitHistory.log(in: f.repo, git: f.git)
        f.run(["switch", "-q", "trunk"])

        let picked = try await GitIntegration.cherryPick(featureLog[1], into: f.repo, git: f.git, trusted: false)
        guard case .done(_, let summary) = picked else { Issue.record("\(picked)"); return }
        #expect(summary == "Fix")
        // The same change again: dropped, nothing changes.
        #expect(try await GitIntegration.cherryPick(featureLog[1], into: f.repo, git: f.git, trusted: false) == .unchanged)

        try commit("trunk a\n", to: "a.txt", in: f.repo, f, message: "Trunk a")
        let conflicted = try await GitIntegration.cherryPick(featureLog[0], into: f.repo, git: f.git, trusted: false)
        #expect(conflicted == .conflicts([f.repo.appendingPathComponent("a.txt").standardizedFileURL.path]))
        #expect(try await status(f).operation == .cherryPick)
        let busy = await failure { _ = try await GitIntegration.cherryPick(featureLog[1], into: f.repo, git: f.git, trusted: false) }
        #expect(busy == .operationInProgress("cherry-pick"))
        let unresolved = await failure { _ = try await GitIntegration.step(.continue, in: f.repo, git: f.git, trusted: false) }
        #expect(unresolved == .unmergedFiles)

        // Resolve, stage, continue: the pick is committed with its own message.
        try "resolved\n".write(to: f.repo.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        f.run(["add", "a.txt"])
        let continued = try await GitIntegration.step(.continue, in: f.repo, git: f.git, trusted: false)
        guard case .done(_, let message) = continued else { Issue.record("\(continued)"); return }
        #expect(message == "Feature a")
        #expect(try await status(f).operation == nil)

        // A merge commit is not cherry-picked.
        f.run(["merge", "-q", "--no-ff", "-m", "Merge feature", "feature", "-X", "ours"])
        let merge = try await GitHistory.log(in: f.repo, limit: 1, git: f.git)[0]
        let refused = await failure { _ = try await GitIntegration.cherryPick(merge, into: f.repo, git: f.git, trusted: false) }
        #expect(refused == .mergeCommit(merge.shortHash))
    }

    @Test func rebaseThenConflictSkipAndAbort() async throws {
        guard let f = try await setUp() else { return }
        f.run(["switch", "-q", "-c", "feature"])
        try commit("one\n", to: "one.md", in: f.repo, f, message: "Feature one")
        try commit("feature a\n", to: "a.txt", in: f.repo, f, message: "Feature a")
        f.run(["switch", "-q", "trunk"])
        try commit("trunk only\n", to: "t.md", in: f.repo, f, message: "Trunk only")
        f.run(["switch", "-q", "feature"])

        let preview = try await GitIntegration.rebasePreview(of: f.repo, onto: "trunk", git: f.git)
        #expect(preview == .init(commitCount: 2, publishedCount: 0, isUpToDate: false, mergeCount: 0))

        // Uncommitted changes: refused before anything starts.
        try "dirty\n".write(to: f.repo.appendingPathComponent("one.md"), atomically: true, encoding: .utf8)
        let dirty = await failure { _ = try await GitIntegration.rebase(f.repo, onto: "trunk", git: f.git, trusted: false) }
        #expect(dirty == .worktreeHasChanges(["one.md"]))
        f.run(["checkout", "-q", "--", "one.md"])

        let rebased = try await GitIntegration.rebase(f.repo, onto: "trunk", git: f.git, trusted: false)
        guard case .done(_, let summary) = rebased else { Issue.record("\(rebased)"); return }
        #expect(summary == "Feature a")
        #expect(try await GitHistory.log(in: f.repo, git: f.git).map(\.subject) == ["Feature a", "Feature one", "Trunk only", "init"])
        #expect(try await GitIntegration.rebasePreview(of: f.repo, onto: "trunk", git: f.git).isUpToDate)

        // A branch with a merge of its own is not flattened.
        f.run(["switch", "-q", "-c", "merged"])
        f.run(["switch", "-q", "-c", "side"])
        try commit("s\n", to: "s.md", in: f.repo, f, message: "Side")
        f.run(["switch", "-q", "merged"])
        try commit("m\n", to: "m.md", in: f.repo, f, message: "Merged own")
        f.run(["merge", "-q", "--no-ff", "-m", "Merge side", "side"])
        f.run(["switch", "-q", "trunk"])
        try commit("x\n", to: "x.md", in: f.repo, f, message: "Trunk x")
        f.run(["switch", "-q", "merged"])
        let flattened = await failure { _ = try await GitIntegration.rebase(f.repo, onto: "trunk", git: f.git, trusted: false) }
        #expect(flattened == .branchHasMerges(1))
        f.run(["switch", "-q", "feature"])
        f.run(["branch", "-q", "-D", "merged", "side"])
        f.run(["switch", "-q", "trunk"])
        f.run(["reset", "-q", "--hard", "HEAD~1"])
        f.run(["switch", "-q", "feature"])

        // A conflicting trunk: the rebase stops at step 2 of 2; skip that commit, finish.
        f.run(["switch", "-q", "trunk"])
        try commit("trunk a\n", to: "a.txt", in: f.repo, f, message: "Trunk a")
        f.run(["switch", "-q", "feature"])
        let stopped = try await GitIntegration.rebase(f.repo, onto: "trunk", git: f.git, trusted: false)
        #expect(stopped == .conflicts([f.repo.appendingPathComponent("a.txt").standardizedFileURL.path]))
        guard case .rebase(let step, let total, let branch) = try await status(f).operation else {
            Issue.record("no rebase in progress"); return
        }
        #expect(step == 2 && total == 2 && branch == "feature")
        _ = try await GitIntegration.step(.skip, in: f.repo, git: f.git, trusted: false)
        #expect(try await status(f).operation == nil)
        #expect(try await GitHistory.log(in: f.repo, git: f.git).map(\.subject) == ["Feature one", "Trunk a", "Trunk only", "init"])

        // Abort goes back to where the rebase started.
        f.run(["switch", "-q", "trunk"])
        try commit("trunk one\n", to: "one.md", in: f.repo, f, message: "Trunk one")
        f.run(["switch", "-q", "feature"])
        let head = f.run(["rev-parse", "HEAD"])
        guard case .conflicts = try await GitIntegration.rebase(f.repo, onto: "trunk", git: f.git, trusted: false) else {
            Issue.record("expected conflicts"); return
        }
        _ = try await GitIntegration.step(.abort, in: f.repo, git: f.git, trusted: false)
        #expect(f.run(["rev-parse", "HEAD"]) == head && f.run(["symbolic-ref", "--short", "HEAD"]) == "feature")
        #expect(try await status(f).operation == nil)
    }

    @Test func rebasePreviewCountsPublishedCommits() async throws {
        guard let f = try await setUp(remote: true) else { return }
        f.run(["switch", "-q", "-c", "feature"])
        try commit("one\n", to: "one.md", in: f.repo, f, message: "One")
        f.run(["push", "-q", "-u", "origin", "feature"])
        try commit("two\n", to: "two.md", in: f.repo, f, message: "Two")
        f.run(["switch", "-q", "trunk"])
        try commit("t\n", to: "t.md", in: f.repo, f, message: "T")
        f.run(["switch", "-q", "feature"])
        let preview = try await GitIntegration.rebasePreview(of: f.repo, onto: "trunk", git: f.git)
        #expect(preview == .init(commitCount: 2, publishedCount: 1, isUpToDate: false, mergeCount: 0))
    }

    @Test func pushNamesOneBranchAndNeverForces() async throws {
        guard let f = try await setUp(remote: true) else { return }
        let origin = f.url("origin.git")
        // A branch on the remote that a mirror push would delete.
        f.run(["push", "-q", "origin", "trunk:refs/heads/keep"])
        f.run(["config", "remote.origin.mirror", "true"])
        try commit("m\n", to: "m.md", in: f.repo, f, message: "Mine")
        let mirrored = await failure { try await GitRemote.push(in: f.repo, git: f.git, trusted: true) }
        #expect(mirrored != nil)
        #expect(f.run(["for-each-ref", "--format=%(refname)", "refs/heads/"], in: origin).contains("refs/heads/keep"))

        // A forcing refspec in the config plays no part: a diverged branch is rejected, not forced.
        f.run(["config", "--unset", "remote.origin.mirror"])
        f.run(["config", "remote.origin.push", "+refs/heads/*:refs/heads/*"])
        try await GitRemote.push(in: f.repo, git: f.git, trusted: true)
        let pushed = f.run(["rev-parse", "trunk"], in: origin)
        f.run(["reset", "-q", "--hard", "HEAD~1"])
        try commit("o\n", to: "o.md", in: f.repo, f, message: "Other")
        let rejected = await failure { try await GitRemote.push(in: f.repo, git: f.git, trusted: true) }
        #expect(rejected?.localizedDescription.contains("never force-pushes") == true)
        #expect(f.run(["rev-parse", "trunk"], in: origin) == pushed)
    }

    @Test func remotesOnThisMacAreRecognised() {
        for url in ["/srv/repo.git", "../repo", "repo", "file:///srv/repo.git", "FILE:///x", "./a:b", "a/b:c", "./x::y"] {
            #expect(GitRemote.isLocal(url), "\(url)")
        }
        for url in ["https://example.com/a/b", "ssh://host/x", "git@example.com:a/b.git", "host:path", "git::x", "ext::sh -c x"] {
            #expect(!GitRemote.isLocal(url), "\(url)")
        }
    }

    @Test func stashActionsRefuseAStashThatMoved() async throws {
        guard let f = try await setUp() else { return }
        let file = f.repo.appendingPathComponent("a.txt")
        try "one\n".write(to: file, atomically: true, encoding: .utf8)
        f.run(["stash", "push", "-q", "-m", "one"])
        let listed = try await GitStash.list(in: f.repo, git: f.git)
        // Another stash, made in a terminal: stash@{0} is now that one.
        try "two\n".write(to: file, atomically: true, encoding: .utf8)
        f.run(["stash", "push", "-q", "-m", "two"])
        let moved = await failure { try await GitStash.drop(listed[0], in: f.repo, git: f.git, trusted: false) }
        #expect(moved?.localizedDescription.contains("changed") == true)
        let applyMoved = await failure { _ = try await GitStash.apply(listed[0], pop: true, in: f.repo, git: f.git, trusted: false) }
        #expect(applyMoved != nil)
        let fresh = try await GitStash.list(in: f.repo, git: f.git)
        #expect(fresh.count == 2 && fresh[1].hash == listed[0].hash)
        try await GitStash.drop(fresh[1], in: f.repo, git: f.git, trusted: false)
        #expect(try await GitStash.list(in: f.repo, git: f.git).map(\.message).allSatisfy { $0.hasSuffix("two") })
    }

    @Test func fileHistoryKeepsNamesThatAreNotASCII() async throws {
        guard let f = try await setUp() else { return }
        try commit("x\n", to: "Bilješke ü.md", in: f.repo, f, message: "Notes")
        let commits = try await GitHistory.log(in: f.repo, file: f.repo.appendingPathComponent("Bilješke ü.md"), git: f.git)
        #expect(commits.count == 1 && commits.first?.path == "Bilješke ü.md")
    }

    @Test func tagsAreCreatedAtACommitNeverMovedAndDeleted() async throws {
        guard let fixture = try await setUp() else { return }
        let root = fixture.repo, git = fixture.git
        let first = fixture.run(["rev-parse", "HEAD"])
        try commit("b\n", to: "b.md", in: root, fixture, message: "second")

        // Lightweight, at an older commit; with tag.gpgSign on it would otherwise want a message.
        fixture.run(["config", "tag.gpgSign", "true"])
        try await GitTags.create("v0.1", at: first, message: nil, in: root, git: git, trusted: false)
        #expect(fixture.run(["rev-parse", "v0.1^{commit}"]) == first)
        #expect(fixture.run(["cat-file", "-t", "v0.1"]) == "commit")
        // An annotated one would be signed as the repository says: that needs trust.
        let signed = await failure { try await GitTags.create("v0.2", at: first, message: "Two", in: root, git: git, trusted: false) }
        #expect(signed == .programsNeedTrust(["tag.gpgsign"]))
        fixture.run(["config", "--unset", "tag.gpgSign"])

        // Annotated, with its message.
        try await GitTags.create("release/1.0", at: fixture.run(["rev-parse", "HEAD"]), message: "  First release\n",
                                 in: root, git: git, trusted: false)
        #expect(fixture.run(["cat-file", "-t", "release/1.0"]) == "tag")
        #expect(fixture.run(["tag", "-l", "--format=%(contents:subject)", "release/1.0"]) == "First release")
        let log = try await GitHistory.log(in: root, git: git)
        #expect(GitTags.names(in: log[0].refs) == ["release/1.0"] && GitTags.names(in: log[1].refs) == ["v0.1"])

        // An existing tag is not moved; bad names are refused before Git runs.
        let moved = await failure { try await GitTags.create("v0.1", at: fixture.run(["rev-parse", "HEAD"]), message: nil, in: root, git: git, trusted: false) }
        #expect(moved == .tagExists("v0.1"))
        #expect(fixture.run(["rev-parse", "v0.1^{commit}"]) == first)
        for name in ["-f", "a b", "x..y", "", "v1@{0}"] {
            let bad = await failure { try await GitTags.create(name, at: first, message: nil, in: root, git: git, trusted: false) }
            #expect(bad == .invalidTagName(name))
        }

        // Signing programs named by an untrusted repository's own config need trust.
        fixture.run(["config", "gpg.program", "/bin/echo"])
        let signing = await failure { try await GitTags.create("v2", at: first, message: "signed?", in: root, git: git, trusted: false) }
        #expect(signing == .programsNeedTrust(["gpg.program"]))
        fixture.run(["config", "--unset", "gpg.program"])

        try await GitTags.delete("v0.1", in: root, git: git, trusted: false)
        #expect(fixture.run(["tag", "-l"]) == "release/1.0")
        #expect(fixture.run(["cat-file", "-t", first]) == "commit")
    }

    @Test func tagsArePushedUnderTheirNameAndNeverReplaced() async throws {
        guard let fixture = try await setUp(remote: true) else { return }
        let root = fixture.repo, git = fixture.git, origin = fixture.url("origin.git")
        let head = fixture.run(["rev-parse", "HEAD"])
        try await GitTags.create("v1", at: head, message: "One", in: root, git: git, trusted: false)

        // origin is on this Mac: its hooks would run, so an untrusted repository is asked first.
        let untrusted = await failure { try await GitTags.push("v1", to: "origin", in: root, git: git, trusted: false) }
        #expect(untrusted == .programsNeedTrust(["the hooks of \(origin.path)"]))
        #expect(fixture.run(["tag", "-l"], in: origin).isEmpty)

        try await GitTags.push("v1", to: "origin", in: root, git: git, trusted: true)
        #expect(fixture.run(["rev-parse", "v1^{commit}"], in: origin) == head)
        // Only the tag: no branch moved, nothing else pushed.
        #expect(fixture.run(["for-each-ref", "--format=%(refname)"], in: origin).split(separator: "\n") == ["refs/heads/trunk", "refs/tags/v1"])

        // The remote's tag is not replaced by one of the same name elsewhere.
        try commit("n\n", to: "n.md", in: root, fixture, message: "next")
        try await GitTags.delete("v1", in: root, git: git, trusted: false)
        try await GitTags.create("v1", at: fixture.run(["rev-parse", "HEAD"]), message: nil, in: root, git: git, trusted: false)
        let replaced = await failure { try await GitTags.push("v1", to: "origin", in: root, git: git, trusted: true) }
        guard case .gitFailed(let message) = replaced else { Issue.record("expected a rejection, got \(String(describing: replaced))"); return }
        #expect(message.contains("never replaces"))
        #expect(fixture.run(["rev-parse", "v1^{commit}"], in: origin) == head)

        let unknown = await failure { try await GitTags.push("v1", to: "nowhere", in: root, git: git, trusted: true) }
        #expect(unknown == .noRemote)

        // Only the tag named, and only the branch: push.followTags would send other tags along.
        fixture.run(["config", "push.followTags", "true"])
        fixture.run(["tag", "-a", "-m", "not for sharing", "private-wip", head])
        try await GitTags.create("v2", at: fixture.run(["rev-parse", "HEAD"]), message: "Two", in: root, git: git, trusted: false)
        try await GitTags.push("v2", to: "origin", in: root, git: git, trusted: true)
        try await GitRemote.push(in: root, git: git, trusted: true)
        #expect(fixture.run(["tag", "-l"], in: origin).split(separator: "\n") == ["v1", "v2"])
    }

    @Test func tagNamesWithCommasAndBranchNames() async throws {
        guard let fixture = try await setUp(remote: true) else { return }
        let root = fixture.repo, git = fixture.git
        let first = fixture.run(["rev-parse", "HEAD"])
        try commit("b\n", to: "b.md", in: root, fixture, message: "second")
        // Git allows commas in tag names; decorations are separated by ", ".
        fixture.run(["tag", "v2,", "HEAD"])
        fixture.run(["tag", "rel,v1", "HEAD"])
        fixture.run(["tag", "v2", first])
        let log = try await GitHistory.log(in: root, git: git)
        #expect(Set(GitTags.names(in: log[0].refs)) == ["v2,", "rel,v1"])
        #expect(GitTags.names(in: log[1].refs) == ["v2"])

        // A tag would be taken for the branch of the same name: refused.
        for name in ["trunk", "origin/trunk"] {
            let clash = await failure { try await GitTags.create(name, at: first, message: nil, in: root, git: git, trusted: false) }
            #expect(clash == .tagNamesABranch(name))
        }
        // One made elsewhere is refused where a branch is named: the merge would take the tag.
        fixture.run(["branch", "feature"])
        fixture.run(["tag", "feature", first])
        let merge = await failure {
            _ = try await GitMerge.merge(source: "feature", into: root, method: .mergeCommit, git: git, trusted: false)
        }
        #expect(merge == .ambiguousBranchName("feature"))
        let rebase = await failure { _ = try await GitIntegration.rebasePreview(of: root, onto: "feature", git: git) }
        #expect(rebase == .ambiguousBranchName("feature"))

        // Git looks in refs/ before the branches: a branch `stash` would merge the stash.
        try "s\n".write(to: root.appendingPathComponent("s.md"), atomically: true, encoding: .utf8)
        fixture.run(["add", "s.md"])
        fixture.run(["stash", "push", "-q"])
        fixture.run(["branch", "stash"])
        let stash = await failure {
            _ = try await GitMerge.merge(source: "stash", into: root, method: .mergeCommit, git: git, trusted: false)
        }
        #expect(stash == .ambiguousBranchName("stash"))
        // A local branch named like a remote one comes before it.
        fixture.run(["fetch", "-q", "origin"])
        fixture.run(["branch", "origin/trunk", first])
        let shadowed = await failure { _ = try await GitIntegration.rebasePreview(of: root, onto: "origin/trunk", git: git) }
        #expect(shadowed == .ambiguousBranchName("origin/trunk"))
        // A plain branch is fine.
        fixture.run(["branch", "plain", first])
        _ = try await GitIntegration.rebasePreview(of: root, onto: "plain", git: git)
    }

    @Test func alternateRefsCommandNeedsTrust() async throws {
        guard let fixture = try await setUp(remote: true) else { return }
        fixture.run(["config", "core.alternateRefsCommand", "/bin/echo"])
        let fetch = await failure { try await GitRemote.fetch(in: fixture.repo, git: fixture.git, trusted: false) }
        #expect(fetch == .programsNeedTrust(["core.alternaterefscommand"]))
    }
}
