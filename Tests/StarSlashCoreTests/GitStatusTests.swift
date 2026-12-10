import Foundation
import Testing
@testable import StarSlashCore

@Suite struct GitStatusTests {
    @Test func parsesPorcelain() {
        let output = ["## main...origin/main [ahead 1]", " M notes/a.md", "M  b.md", "A  new.md", " D gone.md",
                      "R  moved.md", "old.md", "?? draft.md", "?? images/", "UU conflict.md", "AM added-then-edited.md", ""]
            .joined(separator: "\0")
        let repo = GitStatus.parse(output, root: URL(fileURLWithPath: "/w/repo", isDirectory: true))
        #expect(repo.branch == "main")
        func change(_ path: String) -> GitStatus.Change? { repo.change(for: URL(fileURLWithPath: "/w/repo/" + path)) }
        #expect(change("notes/a.md") == .modified)
        #expect(change("b.md") == .modified)
        #expect(change("new.md") == .added)
        #expect(change("gone.md") == .deleted)
        #expect(change("moved.md") == .renamed)
        #expect(change("old.md") == nil)
        #expect(change("draft.md") == .untracked)
        #expect(change("images/a.png") == .untracked)
        #expect(change("images") == .untracked)
        #expect(change("conflict.md") == .conflicted)
        #expect(change("added-then-edited.md") == .added)
        #expect(change("clean.md") == nil)
        #expect(repo.containsChanges(in: URL(fileURLWithPath: "/w/repo/notes")))
        #expect(!repo.containsChanges(in: URL(fileURLWithPath: "/w/repo/other")))
        // A path with spaces and Unicode, as -z prints it (no quoting).
        let spaced = GitStatus.parse("## main\0?? Moj rad/Uvod č.md\0", root: URL(fileURLWithPath: "/w/r"))
        #expect(spaced.change(for: URL(fileURLWithPath: "/w/r/Moj rad/Uvod č.md")) == .untracked)
    }

    @Test func branchNames() {
        #expect(GitStatus.branchName("main") == "main")
        #expect(GitStatus.branchName("feature/x...origin/feature/x [behind 2]") == "feature/x")
        #expect(GitStatus.branchName("No commits yet on main") == "main")
        #expect(GitStatus.branchName("HEAD (no branch)") == nil)
    }

    /// A folder whose `.git/config` names an fsmonitor and a clean filter: `git status` would
    /// run both; the status here runs neither.
    @Test func runsNoCommandsFromTheRepository() async throws {
        guard let git = await GitStatus.gitExecutable() else { return }
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("git-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        func run(_ arguments: [String]) async throws {
            let result = try await ProcessRunner.run(executable: git, arguments: ["-C", base.path] + arguments)
            #expect(result.exitCode == 0, "git \(arguments): \(result.stderrText)")
        }
        try await run(["init", "-q", "-b", "main"])
        try Data("*.md filter=evil\n".utf8).write(to: base.appendingPathComponent(".gitattributes"))
        try Data("hi\n".utf8).write(to: base.appendingPathComponent("a.md"))
        try await run(["add", "-A"])
        try await run(["-c", "user.name=t", "-c", "user.email=t@example.com", "commit", "-qm", "init"])
        let marker = base.appendingPathComponent("ran")
        try await run(["config", "filter.evil.clean", "touch '\(marker.path)-clean'; cat"])
        try await run(["config", "core.fsmonitor", "touch '\(marker.path)-fsmonitor'; false"])
        // Same size, newer time: Git has to read the file again (through the clean filter).
        try await Task.sleep(for: .milliseconds(1100))
        try Data("ho\n".utf8).write(to: base.appendingPathComponent("a.md"))
        let repo = try #require(try await GitStatus.status(of: base, git: git))
        #expect(repo.change(for: base.appendingPathComponent("a.md")) == .modified)
        #expect(!FileManager.default.fileExists(atPath: marker.path + "-clean"))
        #expect(!FileManager.default.fileExists(atPath: marker.path + "-fsmonitor"))
    }

    @Test func runsGitInARepository() async throws {
        guard let git = await GitStatus.gitExecutable() else { return }
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("git-\(UUID().uuidString)", isDirectory: true)
        let sub = base.appendingPathComponent("sub", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let initialized = try await ProcessRunner.run(executable: git, arguments: ["-C", base.path, "init", "-q", "-b", "trunk"])
        #expect(initialized.exitCode == 0)
        try Data("x".utf8).write(to: sub.appendingPathComponent("a.md"))
        // From a subfolder: paths still resolve against the repository's top folder.
        let repo = try #require(try await GitStatus.status(of: sub, git: git))
        #expect(repo.root.standardizedFileURL.path == base.standardizedFileURL.path)
        #expect(repo.branch == "trunk")
        #expect(repo.change(for: sub.appendingPathComponent("a.md")) == .untracked)
        #expect(try await GitStatus.status(of: FileManager.default.temporaryDirectory, git: git) == nil)

        // The last committed version of a file.
        let file = sub.appendingPathComponent("a.md")
        #expect(try await GitStatus.lastCommitted(file, git: git) == nil)
        try Data("Prvi redak\nčćž\n".utf8).write(to: file)
        for arguments in [["add", "-A"], ["-c", "user.name=t", "-c", "user.email=t@example.com", "commit", "-qm", "Prva verzija"]] {
            let result = try await ProcessRunner.run(executable: git, arguments: ["-C", base.path] + arguments)
            #expect(result.exitCode == 0)
        }
        try Data("Changed\n".utf8).write(to: file)
        let committed = try #require(try await GitStatus.lastCommitted(file, git: git))
        #expect(committed.text == "Prvi redak\nčćž\n")
        #expect(committed.summary == "Prva verzija")
        #expect(committed.commit.count >= 7)
        #expect(abs(committed.date.timeIntervalSinceNow) < 120)
    }
}
