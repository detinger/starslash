import Foundation
import Testing
@testable import StarSlashCore

@Suite struct GitWorktreesTests {
    /// The output Apple Git 2.54.0 and Homebrew Git 2.56.1 both produced on 2026-12-09.
    @Test func parsesVerifiedPorcelainOutput() {
        let output = [
            "worktree /w/repo", "HEAD d509de39001798ed9b468dbe413795c9532471c9", "branch refs/heads/main", "",
            "worktree /w/wt a", "HEAD d509de39001798ed9b468dbe413795c9532471c9", "branch refs/heads/feature/a", "",
            "worktree /w/wt é detached", "HEAD d509de39001798ed9b468dbe413795c9532471c9", "detached", "",
            "worktree /w/wt-gone", "HEAD d509de39001798ed9b468dbe413795c9532471c9", "branch refs/heads/gone",
            "prunable gitdir file points to non-existent location", "",
            "worktree /w/wt-locked", "HEAD d509de39001798ed9b468dbe413795c9532471c9", "branch refs/heads/locked",
            "locked on usb", "",
        ].joined(separator: "\0")
        let worktrees = GitWorktrees.parse(output)
        #expect(worktrees.map(\.url.path) == ["/w/repo", "/w/wt a", "/w/wt é detached", "/w/wt-gone", "/w/wt-locked"])
        #expect(worktrees.map(\.isMain) == [true, false, false, false, false])
        #expect(worktrees[0].branch == "main")
        #expect(worktrees[1].branch == "feature/a")
        #expect(worktrees[2].branch == nil && worktrees[2].isDetached)
        #expect(worktrees[3].prunableReason == "gitdir file points to non-existent location")
        #expect(worktrees[4].lockReason == "on usb")
        #expect(worktrees[0].head == "d509de39001798ed9b468dbe413795c9532471c9")
        #expect(!worktrees[0].isLocked && !worktrees[0].isPrunable)
    }

    @Test func parsesBareLockWithoutReasonAndUnknownFields() {
        let output = ["worktree /w/repo.git", "bare", "", "worktree /w/x", "HEAD abc", "branch refs/heads/x",
                      "locked", "some-future-field value", ""].joined(separator: "\0")
        let worktrees = GitWorktrees.parse(output)
        #expect(worktrees.count == 2)
        #expect(worktrees[0].isBare && worktrees[0].head == nil && worktrees[0].isMain)
        #expect(worktrees[1].lockReason == "" && worktrees[1].isLocked)
    }

    @Test func toleratesEmptyAndTruncatedOutput() {
        #expect(GitWorktrees.parse("").isEmpty)
        // A record without its closing empty field (output cut short) still counts.
        let worktrees = GitWorktrees.parse(["worktree /w/a", "HEAD abc", "detached"].joined(separator: "\0"))
        #expect(worktrees.count == 1 && worktrees[0].isDetached)
        // Fields before any "worktree" line, and a relative path, are ignored.
        #expect(GitWorktrees.parse(["HEAD abc", "", "worktree relative", "detached", ""].joined(separator: "\0")).isEmpty)
    }

    @Test func listsWorktreesOfARealRepository() async throws {
        guard let git = await GitStatus.gitExecutable() else { return }
        let temp = try TemporaryDirectory()
        // Git reports canonical paths (/private/var/…, not /var/…), so build every path from the
        // canonical base; resolving each later would fail for the deleted worktree.
        let base = URL(fileURLWithPath: try #require(GitWorktrees.canonicalPath(temp.url.path)), isDirectory: true)
        let repo = base.appendingPathComponent("repo", isDirectory: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)

        // Setup only: hooks off, a fixed identity, no user configuration involved.
        func git_(_ arguments: [String], in folder: URL = repo) async throws {
            let result = try await ProcessRunner.run(
                executable: git,
                arguments: ["-c", "core.hooksPath=/dev/null", "-c", "user.name=Test", "-c", "user.email=test@example.com",
                            "-C", folder.path] + arguments,
                environment: ["HOME": temp.url.path, "GIT_CONFIG_NOSYSTEM": "1", "PATH": "/usr/bin:/bin"],
                timeout: .seconds(30))
            #expect(result.succeeded, "git \(arguments.joined(separator: " ")): \(String(decoding: result.stderr, as: UTF8.self))")
        }
        try await git_(["init", "-q", "-b", "trunk"])
        try await git_(["commit", "-q", "--allow-empty", "-m", "init"])
        let linked = base.appendingPathComponent("wt a é", isDirectory: true)
        let detached = base.appendingPathComponent("detached", isDirectory: true)
        let locked = base.appendingPathComponent("locked", isDirectory: true)
        let gone = base.appendingPathComponent("gone", isDirectory: true)
        try await git_(["worktree", "add", "-q", "-b", "feature/a", linked.path])
        try await git_(["worktree", "add", "-q", "--detach", detached.path, "HEAD"])
        try await git_(["worktree", "add", "-q", "-b", "locked", locked.path])
        try await git_(["worktree", "lock", "--reason", "external disk", locked.path])
        try await git_(["worktree", "add", "-q", "-b", "gone", gone.path])
        try FileManager.default.removeItem(at: gone)

        let fromMain = try #require(try await GitWorktrees.list(in: repo, git: git))
        let fromLinked = try #require(try await GitWorktrees.list(in: linked, git: git))
        #expect(fromMain == fromLinked)
        #expect(fromMain.count == 5)

        func entry(_ url: URL) -> GitWorktrees.Worktree? {
            fromMain.first { $0.url.path == url.path }
        }
        let main = try #require(entry(repo))
        #expect(main.isMain && main.branch == "trunk")
        #expect(entry(linked)?.branch == "feature/a")
        #expect(entry(detached)?.isDetached == true)
        #expect(entry(locked)?.lockReason == "external disk")
        #expect(entry(gone)?.isPrunable == true)

        // One identity from every worktree; none outside a repository.
        let common = try #require(try await GitWorktrees.commonDirectory(of: repo, git: git))
        #expect(try await GitWorktrees.commonDirectory(of: linked, git: git) == common)
        #expect(common.path == repo.appendingPathComponent(".git").path)
        let outside = base.appendingPathComponent("plain", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        #expect(try await GitWorktrees.list(in: outside, git: git) == nil)
        #expect(try await GitWorktrees.commonDirectory(of: outside, git: git) == nil)
    }
}
