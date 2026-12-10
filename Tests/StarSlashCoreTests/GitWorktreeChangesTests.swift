import Foundation
import Testing
@testable import StarSlashCore

/// Stage 1b on real temporary repositories: names and paths with spaces, Unicode and leading
/// dashes, hooks and filters from the repository's config, and every refusal.
@Suite struct GitWorktreeChangesTests {
    /// A repository `repo` (branch `trunk`, one commit with .gitignore ignoring `build/`) in a
    /// canonical temporary folder (Git reports realpaths).
    struct Fixture {
        let temp: TemporaryDirectory
        let git: URL
        let base: URL
        let repo: URL

        init?() async throws {
            guard let git = await GitStatus.gitExecutable() else { return nil }
            temp = try TemporaryDirectory()
            self.git = git
            base = URL(fileURLWithPath: try #require(GitWorktrees.canonicalPath(temp.url.path)), isDirectory: true)
            repo = base.appendingPathComponent("repo", isDirectory: true)
            try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
            run(["init", "-q", "-b", "trunk"])
            try "build/\n".write(to: repo.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)
            try "a\n".write(to: repo.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
            run(["add", "."])
            run(["commit", "-q", "-m", "init"])
        }

        /// Setup only: hooks off, a fixed identity.
        @discardableResult
        func run(_ arguments: [String], in folder: URL? = nil) -> String {
            let process = Process()
            process.executableURL = git
            process.arguments = ["-c", "core.hooksPath=/dev/null", "-c", "user.name=Test", "-c", "user.email=test@example.com",
                                 "-C", (folder ?? repo).path] + arguments
            let out = Pipe()
            process.standardOutput = out
            process.standardError = Pipe()
            do { try process.run() } catch {
                Issue.record("git could not start: \(error)")
                return ""
            }
            let data = out.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            #expect(process.terminationStatus == 0, "git \(arguments.joined(separator: " "))")
            return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        func url(_ name: String) -> URL { base.appendingPathComponent(name, isDirectory: true) }

        func worktrees() async throws -> [GitWorktrees.Worktree] {
            try #require(try await GitWorktrees.list(in: repo, git: git))
        }

        func add(_ name: String, _ branch: GitWorktrees.BranchChoice, trusted: Bool = false) async throws -> GitWorktrees.Worktree {
            try await GitWorktrees.add(in: repo, at: url(name), branch: branch, git: git, trusted: trusted)
        }

        func remove(_ name: String, deletingIgnoredFiles: Bool = false) async throws {
            try await GitWorktrees.remove(url(name), from: repo, git: git, deletingIgnoredFiles: deletingIgnoredFiles)
        }
    }

    /// The error's case name, or "none".
    static func failure(_ body: () async throws -> Void) async -> String {
        do {
            try await body()
            return "none"
        } catch let error as GitWorktrees.ChangeError {
            return Mirror(reflecting: error).children.first?.label ?? "\(error)"
        } catch {
            return "other: \(error)"
        }
    }

    @Test func addsNewExistingAndDetachedWorktrees() async throws {
        guard let f = try await Fixture() else { return }
        f.run(["branch", "side"])
        let trunk = f.run(["rev-parse", "HEAD"])

        let new = try await f.add("wt é 1", .new(name: "feature/é", base: "trunk"))
        #expect(new.branch == "feature/é" && new.head == trunk && !new.isMain)
        #expect(new.url.path == f.url("wt é 1").path)
        #expect(FileManager.default.fileExists(atPath: f.url("wt é 1").appendingPathComponent("a.txt").path))

        let existing = try await f.add("-dash", .existing("side"))
        #expect(existing.branch == "side")

        let detached = try await f.add("detached", .detached(base: "HEAD"))
        #expect(detached.isDetached && detached.head == trunk)

        #expect(try await f.worktrees().count == 4)
    }

    @Test func refusesUnsafeOrImpossibleAdds() async throws {
        guard let f = try await Fixture() else { return }
        try FileManager.default.createDirectory(at: f.url("taken"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: f.url("dangling").path, withDestinationPath: "/nonexistent")

        #expect(await Self.failure { _ = try await f.add("taken", .new(name: "x", base: "trunk")) } == "destinationExists")
        #expect(await Self.failure { _ = try await f.add("dangling", .new(name: "x", base: "trunk")) } == "destinationExists")
        #expect(await Self.failure {
            _ = try await GitWorktrees.add(in: f.repo, at: f.repo.appendingPathComponent("nested/wt"),
                                           branch: .new(name: "x", base: "trunk"), git: f.git)
        } == "destinationInsideWorktree")
        let outside = f.url("plain")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        #expect(await Self.failure {
            _ = try await GitWorktrees.add(in: outside, at: f.url("x"), branch: .new(name: "x", base: "trunk"), git: f.git)
        } == "notARepository")

        for name in ["-x", "--help", "a..b", "with space", "@{-1}", "", "HEAD", "x.lock", "a\u{0}b"] {
            #expect(await Self.failure { _ = try await f.add("wt", .new(name: name, base: "trunk")) } == "invalidBranchName",
                    "\(name)")
        }
        #expect(await Self.failure { _ = try await f.add("wt", .new(name: "trunk", base: "trunk")) } == "branchExists")
        #expect(await Self.failure { _ = try await f.add("wt", .existing("trunk")) } == "branchCheckedOut")
        #expect(await Self.failure { _ = try await f.add("wt", .existing("nope")) } == "noSuchBranch")
        for base in ["nope", "--help", "-x", "trunk:a.txt"] {
            #expect(await Self.failure { _ = try await f.add("wt", .new(name: "ok", base: base)) } == "unknownBase", "\(base)")
            #expect(await Self.failure { _ = try await f.add("wt", .detached(base: base)) } == "unknownBase", "\(base)")
        }
        // Nothing was created by any of these.
        #expect(try await f.worktrees().count == 1)
        #expect(!FileManager.default.fileExists(atPath: f.url("wt").path))
        #expect(f.run(["branch", "--list", "ok"]).isEmpty)
    }

    @Test func hooksRunOnlyWhenTrusted() async throws {
        guard let f = try await Fixture() else { return }
        let hooks = f.repo.appendingPathComponent(".git/hooks", isDirectory: true)
        let marker = f.url("hook-ran")
        let hook = hooks.appendingPathComponent("post-checkout")
        try "#!/bin/sh\ntouch '\(marker.path)'\n".write(to: hook, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)

        _ = try await f.add("untrusted", .new(name: "u", base: "trunk"))
        #expect(!FileManager.default.fileExists(atPath: marker.path))
        _ = try await f.add("trusted", .new(name: "t", base: "trunk"), trusted: true)
        #expect(FileManager.default.fileExists(atPath: marker.path))
    }

    @Test func filtersInTheRepositoryConfigNeedTrust() async throws {
        guard let f = try await Fixture() else { return }
        let marker = f.url("filter-ran")
        try "*.txt filter=evil.v2\n".write(to: f.repo.appendingPathComponent(".gitattributes"), atomically: true, encoding: .utf8)
        f.run(["add", ".gitattributes"])
        f.run(["commit", "-q", "-m", "attributes"])
        // In an included file, which `git config --local` alone does not show.
        let included = f.repo.appendingPathComponent(".git/extra.config")
        try "[filter \"evil.v2\"]\n\tsmudge = touch '\(marker.path)'; cat\n".write(to: included, atomically: true, encoding: .utf8)
        f.run(["config", "include.path", included.path])

        #expect(await Self.failure { _ = try await f.add("wt", .new(name: "x", base: "trunk")) } == "filtersNeedTrust")
        #expect(try await GitWorktrees.filterDrivers(in: f.repo, git: f.git) == ["evil.v2"])
        #expect(!FileManager.default.fileExists(atPath: marker.path))
        #expect(try await f.worktrees().count == 1)

        _ = try await f.add("wt", .new(name: "x", base: "trunk"), trusted: true)
        #expect(FileManager.default.fileExists(atPath: marker.path), "a trusted checkout honours .gitattributes")
    }

    @Test func checkoutHonoursAttributes() async throws {
        guard let f = try await Fixture() else { return }
        try "*.crlf eol=crlf\n".write(to: f.repo.appendingPathComponent(".gitattributes"), atomically: true, encoding: .utf8)
        try "one\ntwo\n".write(to: f.repo.appendingPathComponent("x.crlf"), atomically: true, encoding: .utf8)
        f.run(["add", "."])
        f.run(["commit", "-q", "-m", "crlf"])
        _ = try await f.add("wt", .new(name: "x", base: "trunk"))
        let data = try Data(contentsOf: f.url("wt").appendingPathComponent("x.crlf"))
        #expect(String(decoding: data, as: UTF8.self) == "one\r\ntwo\r\n")
    }

    @Test func removesOnlyCleanLinkedWorktrees() async throws {
        guard let f = try await Fixture() else { return }
        _ = try await f.add("clean", .new(name: "clean", base: "trunk"))
        _ = try await f.add("untracked", .new(name: "untracked", base: "trunk"))
        _ = try await f.add("modified", .new(name: "modified", base: "trunk"))
        _ = try await f.add("ignored", .new(name: "ignored", base: "trunk"))
        _ = try await f.add("locked", .new(name: "locked", base: "trunk"))
        _ = try await f.add("detached", .detached(base: "trunk"))
        _ = try await f.add("gone", .new(name: "gone", base: "trunk"))

        try "new".write(to: f.url("untracked").appendingPathComponent("new.txt"), atomically: true, encoding: .utf8)
        try "changed".write(to: f.url("modified").appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        let build = f.url("ignored").appendingPathComponent("build", isDirectory: true)
        try FileManager.default.createDirectory(at: build, withIntermediateDirectories: true)
        try "o".write(to: build.appendingPathComponent("out.o"), atomically: true, encoding: .utf8)
        f.run(["worktree", "lock", "--reason", "on usb", f.url("locked").path])
        f.run(["commit", "-q", "--allow-empty", "-m", "only here"], in: f.url("detached"))
        try FileManager.default.removeItem(at: f.url("gone"))

        #expect(await Self.failure { try await GitWorktrees.remove(f.repo, from: f.repo, git: f.git) } == "isMainWorktree")
        #expect(await Self.failure { try await f.remove("untracked") } == "hasChanges")
        #expect(await Self.failure { try await f.remove("modified") } == "hasChanges")
        #expect(await Self.failure { try await f.remove("ignored") } == "hasIgnoredFiles")
        #expect(await Self.failure { try await f.remove("locked") } == "locked")
        #expect(await Self.failure { try await f.remove("detached") } == "unreachableCommits")
        #expect(await Self.failure { try await f.remove("gone") } == "folderMissing")
        #expect(await Self.failure { try await f.remove("plain") } == "notAWorktree")
        #expect(try await f.worktrees().count == 8, "nothing removed")

        try await f.remove("clean")
        try await f.remove("ignored", deletingIgnoredFiles: true)
        #expect(!FileManager.default.fileExists(atPath: f.url("clean").path))
        #expect(!FileManager.default.fileExists(atPath: f.url("ignored").path))
        // Branches stay; Git's record of the gone worktree is not pruned.
        #expect(f.run(["branch", "--list", "clean", "ignored"]).split(separator: "\n").count == 2)
        let remaining = try await f.worktrees().map(\.url.lastPathComponent)
        #expect(remaining.contains("gone") && !remaining.contains("clean") && remaining.count == 6)
    }

    @Test func listsBranchesAndSuggestsLocations() async throws {
        guard let f = try await Fixture() else { return }
        f.run(["branch", "feature/é"])
        f.run(["tag", "trunk-tag"])
        f.run(["branch", "v1"])
        f.run(["tag", "v1"])   // a tag with a branch's name: the branch keeps its plain name
        #expect(try await GitWorktrees.localBranches(in: f.repo, git: f.git) == ["feature/é", "trunk", "v1"])

        let first = GitWorktrees.suggestedLocation(mainWorktree: f.repo, branch: "feature/é")
        #expect(first.path == f.base.appendingPathComponent("repo.worktrees/feature-é").path)
        try FileManager.default.createDirectory(at: first, withIntermediateDirectories: true)
        #expect(GitWorktrees.suggestedLocation(mainWorktree: f.repo, branch: "feature/é").lastPathComponent == "feature-é-2")
        #expect(GitWorktrees.suggestedLocation(mainWorktree: f.repo, branch: "../..").lastPathComponent == "worktree")
        // The suggestion is accepted by add (not inside the main worktree).
        _ = try await GitWorktrees.add(in: f.repo, at: GitWorktrees.suggestedLocation(mainWorktree: f.repo, branch: "x/y"),
                                       branch: .new(name: "x/y", base: "trunk"), git: f.git)
    }

    @Test func parsesStatusWithRenamesAndIgnored() {
        let output = ["R  c.txt", "a.txt", "?? b.txt", " M d e.txt", "!! build/", ""].joined(separator: "\0")
        let (changed, ignored) = GitWorktrees.parseStatus(output)
        #expect(changed == ["c.txt", "b.txt", "d e.txt"])
        #expect(ignored == ["build/"])
    }

    @Test func detectsICloudDrive() throws {
        let temp = try TemporaryDirectory()
        #expect(!GitWorktrees.isInICloudDrive(temp.url))
        #expect(!GitWorktrees.isInICloudDrive(temp.url.appendingPathComponent("not/yet/created")))
        let drive = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
        if FileManager.default.fileExists(atPath: drive.path) {
            #expect(GitWorktrees.isInICloudDrive(drive.appendingPathComponent("StarSlash test, never created/wt")))
        }
    }
}
