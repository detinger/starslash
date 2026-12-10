import Foundation
import Testing
@testable import StarSlashCore

/// Stage 6: staging, unstaging and committing on real temporary repositories.
@Suite struct GitChangesTests {
    typealias Fixture = GitWorktreeChangesTests.Fixture

    private func entries(_ fixture: Fixture) async throws -> [GitChanges.Entry] {
        try #require(try await GitStatus.status(of: fixture.repo, git: fixture.git)).entries
    }

    private func write(_ text: String, _ name: String, in fixture: Fixture) throws {
        try text.write(to: fixture.repo.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    private func failure(_ body: () async throws -> Void) async -> GitChanges.Failure? {
        do { try await body(); return nil } catch let error as GitChanges.Failure { return error } catch {
            Issue.record("unexpected \(error)")
            return nil
        }
    }

    @Test func parsesStagedUnstagedRenamedAndConflicted() {
        let root = URL(fileURLWithPath: "/r")
        let output = "## main\0MM a.md\0A  new.md\0 D gone.md\0R  b.md\0old b.md\0?? dir/\0UU c.md\0"
        let entries = GitChanges.parse(output, root: root)
        #expect(entries.map(\.path) == ["/r/a.md", "/r/new.md", "/r/gone.md", "/r/b.md", "/r/dir/", "/r/c.md"])
        #expect(entries[0].isStaged && entries[0].isUnstaged)
        #expect(entries[1].isStaged && !entries[1].isUnstaged && entries[1].letter(staged: true) == "A")
        #expect(!entries[2].isStaged && entries[2].letter(staged: false) == "D")
        #expect(entries[3].originalPath == "/r/old b.md" && entries[3].letter(staged: true) == "R")
        #expect(entries[4].isUntracked && entries[4].isUnstaged && !entries[4].isStaged)
        #expect(entries[5].isConflicted && !entries[5].isStaged && !entries[5].isUnstaged)
    }

    @Test func stagesLiterallyUnstagesAndCommits() async throws {
        guard let fixture = try await Fixture() else { return }
        fixture.run(["config", "user.name", "Test"])
        fixture.run(["config", "user.email", "test@example.com"])
        for name in ["*.md", "x.md", "-dash.md", "a b č.md"] { try write("text\n", name, in: fixture) }
        try write("changed\n", "a.txt", in: fixture)
        let root = fixture.repo

        // "*.md" is that one file, not every Markdown file.
        try await GitChanges.stage([root.appendingPathComponent("*.md").path, root.appendingPathComponent("-dash.md").path,
                                    root.appendingPathComponent("a b č.md").path], in: root, git: fixture.git, trusted: false)
        var staged = try await entries(fixture).filter(\.isStaged).map { ($0.path as NSString).lastPathComponent }
        #expect(Set(staged) == ["*.md", "-dash.md", "a b č.md"])

        let dash = try #require(try await entries(fixture).first { $0.path.hasSuffix("-dash.md") })
        try await GitChanges.unstage([dash], in: root, git: fixture.git, trusted: false)
        staged = try await entries(fixture).filter(\.isStaged).map { ($0.path as NSString).lastPathComponent }
        #expect(Set(staged) == ["*.md", "a b č.md"])
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("-dash.md").path))

        let failure1 = await failure { _ = try await GitChanges.commit(message: "  \n", in: root, git: fixture.git, trusted: false) }
        #expect(failure1 == .emptyMessage)
        let commit = try await GitChanges.commit(message: "#12 Add notes\n\nwith a body", in: root, git: fixture.git, trusted: false)
        #expect(commit.summary == "#12 Add notes" && !commit.hash.isEmpty)
        let left = try await entries(fixture)
        let anyStaged = left.contains(where: \.isStaged)
        #expect(!anyStaged)
        #expect(Set(left.map { ($0.path as NSString).lastPathComponent }) == ["a.txt", "x.md", "-dash.md"])
        let failure2 = await failure { _ = try await GitChanges.commit(message: "again", in: root, git: fixture.git, trusted: false) }
        #expect(failure2 == .nothingStaged)

        // A deletion stages like any change.
        try FileManager.default.removeItem(at: root.appendingPathComponent("a.txt"))
        try await GitChanges.stage([root.appendingPathComponent("a.txt").path], in: root, git: fixture.git, trusted: false)
        #expect(try await entries(fixture).first { $0.path.hasSuffix("a.txt") }?.index == "D")
    }

    @Test func hooksRunOnlyWhenTrusted() async throws {
        guard let fixture = try await Fixture() else { return }
        fixture.run(["config", "user.name", "Test"])
        fixture.run(["config", "user.email", "test@example.com"])
        let marker = fixture.base.appendingPathComponent("hook-ran")
        let hook = fixture.repo.appendingPathComponent(".git/hooks/pre-commit")
        try "#!/bin/sh\ntouch '\(marker.path)'\n".write(to: hook, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
        let root = fixture.repo

        try write("one\n", "one.md", in: fixture)
        try await GitChanges.stage([root.appendingPathComponent("one.md").path], in: root, git: fixture.git, trusted: false)
        _ = try await GitChanges.commit(message: "untrusted", in: root, git: fixture.git, trusted: false)
        #expect(!FileManager.default.fileExists(atPath: marker.path))

        try write("two\n", "two.md", in: fixture)
        try await GitChanges.stage([root.appendingPathComponent("two.md").path], in: root, git: fixture.git, trusted: true)
        _ = try await GitChanges.commit(message: "trusted", in: root, git: fixture.git, trusted: true)
        #expect(FileManager.default.fileExists(atPath: marker.path))
    }

    @Test func programsFromTheRepositorysConfigNeedTrust() async throws {
        guard let fixture = try await Fixture() else { return }
        let root = fixture.repo
        let pwned = fixture.base.appendingPathComponent("pwned")
        fixture.run(["config", "filter.evil.clean", "touch '\(pwned.path)'; cat"])
        try ".md filter=evil\n".write(to: root.appendingPathComponent(".gitattributes"), atomically: true, encoding: .utf8)
        try write("x\n", "x.md", in: fixture)
        let failure3 = await failure {
            try await GitChanges.stage([root.appendingPathComponent("x.md").path], in: root, git: fixture.git, trusted: false)
        }
        #expect(failure3 == .filtersNeedTrust(["evil"]))
        #expect(!FileManager.default.fileExists(atPath: pwned.path))

        fixture.run(["config", "--unset", "filter.evil.clean"])
        fixture.run(["config", "gpg.program", "/tmp/evil-gpg"])
        fixture.run(["config", "commit.gpgsign", "true"])
        try await GitChanges.stage([root.appendingPathComponent("x.md").path], in: root, git: fixture.git, trusted: false)
        let failure4 = await failure {
            _ = try await GitChanges.commit(message: "signed", in: root, git: fixture.git, trusted: false)
        }
        #expect(failure4 == .signingProgramsNeedTrust(["commit.gpgsign", "gpg.program"]))

        // Signing with the user's own ssh-keygen, but switched on and keyed by the repository.
        fixture.run(["config", "--unset", "gpg.program"])
        fixture.run(["config", "gpg.format", "ssh"])
        fixture.run(["config", "user.signingKey", "/tmp/some-key"])
        let failure5 = await failure {
            _ = try await GitChanges.commit(message: "signed", in: root, git: fixture.git, trusted: false)
        }
        #expect(failure5 == .signingProgramsNeedTrust(["commit.gpgsign", "gpg.format", "user.signingkey"]))
    }

    @Test func lockAndUnbornBranch() async throws {
        guard let fixture = try await Fixture() else { return }
        let root = fixture.repo
        try write("x\n", "x.md", in: fixture)
        let lock = root.appendingPathComponent(".git/index.lock")
        try Data().write(to: lock)
        let failure5 = await failure {
            try await GitChanges.stage([root.appendingPathComponent("x.md").path], in: root, git: fixture.git, trusted: false)
        }
        #expect(failure5 == .locked)
        #expect(FileManager.default.fileExists(atPath: lock.path))  // Never removed by the app.
        try FileManager.default.removeItem(at: lock)

        // A repository without commits: unstaging only empties the index.
        let fresh = fixture.base.appendingPathComponent("fresh", isDirectory: true)
        try FileManager.default.createDirectory(at: fresh, withIntermediateDirectories: true)
        fixture.run(["init", "-q"], in: fresh)
        try "y\n".write(to: fresh.appendingPathComponent("y.md"), atomically: true, encoding: .utf8)
        try await GitChanges.stage([fresh.appendingPathComponent("y.md").path], in: fresh, git: fixture.git, trusted: false)
        let staged = try #require(try await GitStatus.status(of: fresh, git: fixture.git)).entries
        #expect(staged.first?.isStaged == true)
        try await GitChanges.unstage(staged, in: fresh, git: fixture.git, trusted: false)
        let after = try #require(try await GitStatus.status(of: fresh, git: fixture.git)).entries
        #expect(after.first?.isUntracked == true)
    }

    @Test func amendsOnlyACommitNotYetOnARemote() async throws {
        guard let fixture = try await Fixture() else { return }
        fixture.run(["config", "user.name", "Test"])
        fixture.run(["config", "user.email", "test@example.com"])
        let root = fixture.repo, git = fixture.git
        var start = try await GitChanges.amendable(in: root, git: git)
        #expect(start.message == "init" && start.head == fixture.run(["rev-parse", "HEAD"]) && start.branches.isEmpty && start.tags.isEmpty)

        // Only the message: nothing staged, still one commit.
        let reworded = try await GitChanges.commit(message: "first\n\nwith a body", in: root, git: git, trusted: false, amend: start.head)
        #expect(reworded.summary == "first")
        #expect(fixture.run(["rev-list", "--count", "HEAD"]) == "1")
        start = try await GitChanges.amendable(in: root, git: git)
        #expect(start.message == "first\n\nwith a body")
        // A branch or tag made here has the commit too, and keeps it.
        fixture.run(["branch", "keep"])
        fixture.run(["tag", "v1"])
        let shared = try await GitChanges.amendable(in: root, git: git)
        #expect(shared.branches == ["keep"] && shared.tags == ["v1"])
        fixture.run(["branch", "-D", "keep"])
        fixture.run(["tag", "-d", "v1"])

        // With what is staged added.
        try write("more\n", "b.md", in: fixture)
        try await GitChanges.stage([root.appendingPathComponent("b.md").path], in: root, git: git, trusted: false)
        _ = try await GitChanges.commit(message: "first", in: root, git: git, trusted: false, amend: start.head)
        #expect(fixture.run(["rev-list", "--count", "HEAD"]) == "1")
        #expect(fixture.run(["ls-tree", "--name-only", "HEAD"]).split(separator: "\n").contains("b.md"))
        #expect(try await entries(fixture).isEmpty)

        // Only the commit amending started from: one made since (by an agent, say) is left alone.
        start = try await GitChanges.amendable(in: root, git: git)
        fixture.run(["commit", "-q", "--allow-empty", "-m", "an agent's commit"])
        let moved = await failure { _ = try await GitChanges.commit(message: "mine", in: root, git: git, trusted: false, amend: start.head) }
        #expect(moved == .amendedCommitMoved)
        #expect(fixture.run(["log", "-1", "--format=%s"]) == "an agent's commit")

        // Once a remote branch has it, never: the change could only be pushed by force.
        fixture.run(["update-ref", "refs/remotes/origin/trunk", "HEAD"])
        fixture.run(["symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/trunk"])
        let asked = await failure { _ = try await GitChanges.amendable(in: root, git: git) }
        #expect(asked == .amendingPushedCommit("origin/trunk"))
        let head = fixture.run(["rev-parse", "HEAD"])
        let committed = await failure { _ = try await GitChanges.commit(message: "again", in: root, git: git, trusted: false, amend: head) }
        #expect(committed == .amendingPushedCommit("origin/trunk"))
        #expect(fixture.run(["log", "-1", "--format=%s"]) == "an agent's commit")
        // A branch whose name ends in HEAD is a branch; only symbolic refs are skipped.
        fixture.run(["update-ref", "-d", "refs/remotes/origin/trunk"])
        fixture.run(["symbolic-ref", "-d", "refs/remotes/origin/HEAD"])
        fixture.run(["update-ref", "refs/remotes/origin/x/HEAD", "HEAD"])
        let slashHEAD = await failure { _ = try await GitChanges.amendable(in: root, git: git) }
        #expect(slashHEAD == .amendingPushedCommit("origin/x/HEAD"))
        fixture.run(["update-ref", "-d", "refs/remotes/origin/x/HEAD"])

        // An upstream Git has no copy of (a single-branch clone, say): whether it was pushed is unknown.
        #expect(try await GitChanges.amendable(in: root, git: git).unknownUpstream == nil)
        fixture.run(["remote", "add", "origin", fixture.base.appendingPathComponent("nowhere.git").path])
        fixture.run(["config", "branch.trunk.remote", "origin"])
        fixture.run(["config", "branch.trunk.merge", "refs/heads/trunk"])
        #expect(try await GitChanges.amendable(in: root, git: git).unknownUpstream == "origin/trunk")
        fixture.run(["update-ref", "refs/remotes/origin/trunk", "HEAD~1"])
        #expect(try await GitChanges.amendable(in: root, git: git).unknownUpstream == nil)  // known, and behind
        fixture.run(["update-ref", "-d", "refs/remotes/origin/trunk"])
        // A single-branch clone fetches one branch: another one's upstream has no copy here.
        fixture.run(["config", "remote.origin.fetch", "+refs/heads/main:refs/remotes/origin/main"])
        fixture.run(["update-ref", "refs/remotes/origin/main", "HEAD~1"])
        #expect(try await GitChanges.amendable(in: root, git: git).unknownUpstream == "origin/trunk")
        fixture.run(["update-ref", "-d", "refs/remotes/origin/main"])
        fixture.run(["remote", "remove", "origin"])

        // The message comes back as UTF-8 whatever the repository asks log output to be.
        fixture.run(["commit", "-q", "--allow-empty", "-m", "Café über naïve"])
        fixture.run(["config", "i18n.logOutputEncoding", "ISO-8859-1"])
        #expect(try await GitChanges.amendable(in: root, git: git).message == "Café über naïve")
        fixture.run(["config", "--unset", "i18n.logOutputEncoding"])

        // Before the first commit there is nothing to amend.
        let fresh = fixture.base.appendingPathComponent("fresh", isDirectory: true)
        try FileManager.default.createDirectory(at: fresh, withIntermediateDirectories: true)
        fixture.run(["init", "-q"], in: fresh)
        let none = await failure { _ = try await GitChanges.amendable(in: fresh, git: git) }
        #expect(none == .nothingToAmend)
        let noneCommit = await failure { _ = try await GitChanges.commit(message: "x", in: fresh, git: git, trusted: false, amend: "0123") }
        #expect(noneCommit == .nothingToAmend)
    }

    @Test func noAmendWhileAnOperationIsInProgress() async throws {
        guard let fixture = try await Fixture() else { return }
        fixture.run(["config", "user.name", "Test"])
        fixture.run(["config", "user.email", "test@example.com"])
        let root = fixture.repo, git = fixture.git
        // A rebase stopped on a conflict at its second commit: amending there would fold that
        // commit into the first.
        fixture.run(["switch", "-q", "-c", "feature"])
        try write("one\n", "f.md", in: fixture)
        fixture.run(["add", "f.md"]); fixture.run(["commit", "-q", "-m", "feat 1"])
        try write("two\n", "a.txt", in: fixture)
        fixture.run(["commit", "-q", "-am", "feat 2"])
        fixture.run(["switch", "-q", "trunk"])
        try write("other\n", "a.txt", in: fixture)
        fixture.run(["commit", "-q", "-am", "trunk change"])
        fixture.run(["switch", "-q", "feature"])
        let rebase = Process()
        rebase.executableURL = git
        rebase.arguments = ["-c", "core.hooksPath=/dev/null", "-C", root.path, "rebase", "trunk"]
        rebase.standardOutput = Pipe(); rebase.standardError = Pipe()
        try rebase.run(); rebase.waitUntilExit()
        #expect(rebase.terminationStatus != 0)  // stopped on the conflict
        let head = fixture.run(["rev-parse", "HEAD"])
        let asked = await failure { _ = try await GitChanges.amendable(in: root, git: git) }
        #expect(asked == .amendDuringOperation("rebase"))
        let committed = await failure { _ = try await GitChanges.commit(message: "x", in: root, git: git, trusted: false, amend: head) }
        #expect(committed == .amendDuringOperation("rebase"))
        #expect(fixture.run(["rev-parse", "HEAD"]) == head)
    }
}
