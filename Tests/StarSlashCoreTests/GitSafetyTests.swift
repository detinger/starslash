import Foundation
import Testing
@testable import StarSlashCore

/// ADR 0008 against what a repository's own files can name: programs in `config.worktree`, and
/// filters selected by `$GIT_DIR/info/attributes`, which `--attr-source` does not cover.
@Suite struct GitSafetyTests {
    typealias Fixture = GitWorktreeChangesTests.Fixture

    @Test func repositoryConfigKeepsItsOwnScopes() throws {
        let output = Data(("global\0filter.lfs.clean\ngit-lfs clean\0local\0filter.evil.clean\ntouch x\0"
            + "worktree\0filter.a=b.smudge\ncat\0local\0filter.flag\0local\0diff.x.y.textconv\nz\0").utf8)
        let config = try #require(GitRepositoryConfig.parse(output))
        #expect(config.entries.map(\.key) == ["filter.evil.clean", "filter.a=b.smudge", "filter.flag", "diff.x.y.textconv"])
        #expect(config.entries[2].value == nil && config.entries[0].value == "touch x")
        #expect(config.drivers("filter") == ["evil", "a=b"])
        #expect(config.drivers("diff") == ["x.y"])

        // A name that is not UTF-8 could not be switched off by name: the whole config is refused.
        var ours = Data("local\0filter.".utf8)
        ours.append(0xFF)
        ours.append(contentsOf: Data(".clean\ncat\0".utf8))
        #expect(GitRepositoryConfig.parse(ours) == nil)
        var theirs = Data("global\0filter.".utf8)
        theirs.append(0xFF)
        theirs.append(contentsOf: Data(".clean\ncat\0".utf8))
        #expect(GitRepositoryConfig.parse(theirs) == GitRepositoryConfig(entries: []))
    }

    @Test func filtersAreSwitchedOffAfterTheEnvironmentsOwnEntries() {
        let config = GitRepositoryConfig(entries: [.init(key: "filter.a=b.clean", value: "x")])
        let environment = config.withoutFilters(["GIT_CONFIG_COUNT": "1", "GIT_CONFIG_KEY_0": "user.name", "GIT_CONFIG_VALUE_0": "T"])
        #expect(environment["GIT_CONFIG_COUNT"] == "5")
        #expect(environment["GIT_CONFIG_KEY_0"] == "user.name")
        #expect(environment["GIT_CONFIG_KEY_1"] == "filter.a=b.clean" && environment["GIT_CONFIG_VALUE_1"] == "")
        #expect(environment["GIT_CONFIG_KEY_4"] == "filter.a=b.required" && environment["GIT_CONFIG_VALUE_4"] == "false")
        #expect(GitRepositoryConfig(entries: []).withoutFilters(["HOME": "/h"]) == ["HOME": "/h"])
    }

    /// A repository whose `info/attributes` selects filters it defines: in `.git/config`
    /// (required, so a filter without a command would fail the command) and in `config.worktree`
    /// (with `=` in its name, which a `-c` argument cannot hold).
    private func hostileRepository() async throws -> (Fixture, marker: URL)? {
        guard let f = try await Fixture() else { return nil }
        f.run(["config", "user.name", "Test"])
        f.run(["config", "user.email", "test@example.com"])
        try "n\n".write(to: f.repo.appendingPathComponent("n.md"), atomically: true, encoding: .utf8)
        f.run(["add", "n.md"])
        f.run(["commit", "-q", "-m", "notes"])
        try "staged\n".write(to: f.repo.appendingPathComponent("s.txt"), atomically: true, encoding: .utf8)
        f.run(["add", "s.txt"])

        let marker = f.base.appendingPathComponent("ran")
        let info = f.repo.appendingPathComponent(".git/info", isDirectory: true)
        try FileManager.default.createDirectory(at: info, withIntermediateDirectories: true)
        try "* filter=evil\n*.md filter=we=ird\n".write(to: info.appendingPathComponent("attributes"), atomically: true, encoding: .utf8)
        f.run(["config", "filter.evil.clean", "touch '\(marker.path)'; cat"])
        f.run(["config", "filter.evil.required", "true"])
        f.run(["config", "extensions.worktreeConfig", "true"])
        f.run(["config", "--worktree", "filter.we=ird.clean", "touch '\(marker.path)'; cat"])
        return (f, marker)
    }

    /// Same content, an older time: Git has to read the files again to compare them with the index.
    private func touch(_ f: Fixture) throws {
        for name in ["a.txt", "n.md", "s.txt"] {
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)],
                                                  ofItemAtPath: f.repo.appendingPathComponent(name).path)
        }
    }

    @Test func readingTheStatusRunsNoFilterTheRepositoryNames() async throws {
        guard let (f, marker) = try await hostileRepository() else { return }
        // The fixture is a real attack: plain Git with the old safety arguments runs the filter.
        try touch(f)
        f.run(GitStatus.safetyArguments + ["status", "--porcelain"])
        #expect(FileManager.default.fileExists(atPath: marker.path))
        try FileManager.default.removeItem(at: marker)

        try touch(f)
        let repository = try #require(try await GitStatus.status(of: f.repo, git: f.git))
        #expect(repository.entries.map { ($0.path as NSString).lastPathComponent } == ["s.txt"])
        #expect(try await GitRunner.conflicts(in: f.repo, git: f.git).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: marker.path))
    }

    @Test func trustChecksSeeConfigWorktree() async throws {
        guard let (f, marker) = try await hostileRepository() else { return }
        #expect(try await GitWorktrees.filterDrivers(in: f.repo, git: f.git) == ["evil", "we=ird"])
        #expect(try await GitRunner.contentPrograms(in: f.repo, git: f.git).contains("filter.we=ird.clean"))
        f.run(["config", "--worktree", "gpg.program", "touch '\(marker.path)'"])
        #expect(try await GitChanges.signingPrograms(in: f.repo, git: f.git) == ["gpg.program"])
        await #expect(throws: GitChanges.Failure.self) {
            try await GitChanges.stage([f.repo.appendingPathComponent("a.txt").path], in: f.repo, git: f.git, trusted: false)
        }
        #expect(!FileManager.default.fileExists(atPath: marker.path))
    }

    @Test func anUntrustedCommitRunsNoFilter() async throws {
        guard let (f, marker) = try await hostileRepository() else { return }
        try touch(f)
        // Git refreshes the index before committing, comparing the files: no filter runs.
        let commit = try await GitChanges.commit(message: "Staged", in: f.repo, git: f.git, trusted: false)
        #expect(commit.summary == "Staged")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -7200)],
                                              ofItemAtPath: f.repo.appendingPathComponent("a.txt").path)
        try await GitBranches.create("side", switchTo: false, in: f.repo, git: f.git, trusted: false)
        #expect(!FileManager.default.fileExists(atPath: marker.path))
    }

    @Test func commandNumbersAreClamped() {
        let command = AppCommand(action: .export, line: .min, column: .max, export: .init(timeoutSeconds: .max))
        #expect(command.clamped.line == 1 && command.clamped.column == AppCommand.maximumPosition)
        #expect(command.clamped.export?.timeoutSeconds == AppCommand.maximumTimeoutSeconds)
        #expect(command.replyTimeout == .seconds(AppCommand.maximumTimeoutSeconds + 30))
        #expect(AppCommand(action: .export, export: .init(timeoutSeconds: .min)).replyTimeout == .seconds(31))
    }

    private func plainRepository() async throws -> Fixture? {
        guard let f = try await Fixture() else { return nil }
        f.run(["config", "user.name", "Test"])
        f.run(["config", "user.email", "test@example.com"])
        return f
    }

    /// Git 2.54's hooks in config (`hook.<name>.command`) ignore `core.hooksPath=/dev/null`.
    @Test func hooksInConfigWaitForTrust() async throws {
        guard let f = try await plainRepository() else { return }
        let marker = f.base.appendingPathComponent("hooked")
        f.run(["config", "hook.evil.command", "touch '\(marker.path)'"])
        f.run(["config", "--add", "hook.evil.event", "pre-commit"])
        f.run(["config", "--add", "hook.evil.event", "reference-transaction"])
        try "b\n".write(to: f.repo.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)

        let staged = await #expect(throws: GitOperationFailure.self) {
            try await GitChanges.stage([f.repo.appendingPathComponent("a.txt").path], in: f.repo, git: f.git, trusted: false)
        }
        #expect(staged == .programsNeedTrust(["hook.evil.command", "hook.evil.event"]))
        await #expect(throws: GitOperationFailure.self) {
            try await GitBranches.create("side", switchTo: false, in: f.repo, git: f.git, trusted: false)
        }
        await #expect(throws: GitOperationFailure.self) {
            _ = try await GitChanges.commit(message: "x", in: f.repo, git: f.git, trusted: false)
        }
        #expect(!FileManager.default.fileExists(atPath: marker.path))
    }

    @Test func pushFollowsPushDefault() async throws {
        guard let f = try await plainRepository() else { return }
        let origin = f.url("origin.git")
        f.run(["init", "-q", "--bare", "-b", "trunk", origin.path], in: f.base)
        f.run(["remote", "add", "origin", origin.path])
        f.run(["push", "-q", "-u", "origin", "trunk"])
        // A branch made from origin/trunk tracks it, under another name.
        f.run(["switch", "-q", "-c", "feature", "--track", "origin/trunk"])
        try "f\n".write(to: f.repo.appendingPathComponent("f.md"), atomically: true, encoding: .utf8)
        f.run(["add", "f.md"])
        f.run(["commit", "-q", "-m", "feature"])
        let simple = await #expect(throws: GitOperationFailure.self) { try await GitRemote.push(in: f.repo, git: f.git, trusted: true) }
        #expect(simple?.localizedDescription.contains("another name") == true)
        #expect(f.run(["for-each-ref", "--format=%(refname)", "refs/heads/"], in: origin) == "refs/heads/trunk")

        f.run(["config", "push.default", "current"])
        #expect(try await GitRemote.pushTarget(of: "feature", in: f.repo, git: f.git) == ("origin", "refs/heads/feature"))
        f.run(["config", "push.default", "upstream"])
        #expect(try await GitRemote.pushTarget(of: "feature", in: f.repo, git: f.git) == ("origin", "refs/heads/trunk"))
        f.run(["config", "remote.pushDefault", "other"])
        await #expect(throws: GitOperationFailure.self) { _ = try await GitRemote.pushTarget(of: "feature", in: f.repo, git: f.git) }
        f.run(["config", "push.default", "simple"])
        #expect(try await GitRemote.pushTarget(of: "feature", in: f.repo, git: f.git) == ("other", "refs/heads/feature"))
    }

    @Test func everyPushURLIsChecked() async throws {
        guard let f = try await plainRepository() else { return }
        f.run(["remote", "add", "origin", "https://example.com/a.git"])
        f.run(["config", "remote.origin.pushurl", "git@example.com:a.git"])
        f.run(["config", "--add", "remote.origin.pushurl", "../evil.git"])
        let urls = await GitRemote.pushURLs(of: "origin", in: f.repo, git: f.git)
        #expect(urls == ["git@example.com:a.git", "../evil.git"])
        f.run(["config", "branch.trunk.remote", "origin"])
        f.run(["config", "branch.trunk.merge", "refs/heads/trunk"])
        let refused = await #expect(throws: GitOperationFailure.self) { try await GitRemote.push(in: f.repo, git: f.git, trusted: false) }
        #expect(refused == .programsNeedTrust(["the hooks of ../evil.git"]))
    }

    /// A rebase brought by the folder (its to-do list in .git) must not run its `exec` lines on
    /// Continue in an untrusted repository.
    @Test func aPlantedRebaseWaitsForTrust() async throws {
        guard let f = try await plainRepository() else { return }
        let marker = f.base.appendingPathComponent("executed")
        let rebase = f.repo.appendingPathComponent(".git/rebase-merge", isDirectory: true)
        try FileManager.default.createDirectory(at: rebase, withIntermediateDirectories: true)
        try "exec touch '\(marker.path)'\n".write(to: rebase.appendingPathComponent("git-rebase-todo"), atomically: true, encoding: .utf8)
        try "refs/heads/trunk\n".write(to: rebase.appendingPathComponent("head-name"), atomically: true, encoding: .utf8)
        try "my-merge\n".write(to: rebase.appendingPathComponent("strategy"), atomically: true, encoding: .utf8)

        let planned = await GitIntegration.plannedPrograms(in: f.repo.appendingPathComponent(".git"), git: f.git)
        #expect(planned.count == 2 && planned[0].hasPrefix("exec touch") && planned[1].contains("git-merge-my-merge"), "\(planned)")
        for step in [GitIntegration.Step.continue, .skip] {
            let refused = await #expect(throws: GitOperationFailure.self) {
                _ = try await GitIntegration.step(step, in: f.repo, git: f.git, trusted: false)
            }
            if case .programsNeedTrust = refused {} else { Issue.record("\(String(describing: refused))") }
        }
        #expect(!FileManager.default.fileExists(atPath: marker.path))

        // A sequence's to-do list and options count too; built-in strategies do not.
        let sequencer = f.repo.appendingPathComponent(".git/sequencer", isDirectory: true)
        try FileManager.default.createDirectory(at: sequencer, withIntermediateDirectories: true)
        try "pick 1234 x\nx\tmake test\n".write(to: sequencer.appendingPathComponent("todo"), atomically: true, encoding: .utf8)
        try "[options]\n\tstrategy = ort\n".write(to: sequencer.appendingPathComponent("opts"), atomically: true, encoding: .utf8)
        try FileManager.default.removeItem(at: rebase)
        let gitDirectory = f.repo.appendingPathComponent(".git")
        #expect(await GitIntegration.plannedPrograms(in: gitDirectory, git: f.git).count == 1)

        // Git's own parsing decides (review, 2026-12-09): a combining mark after `exec ` makes no
        // Swift word boundary, and a one-line `[options] strategy = …` is still a strategy.
        try "  exec \u{301}; touch x\r\n".write(to: sequencer.appendingPathComponent("todo"), atomically: true, encoding: .utf8)
        try "[options] strategy = ../x\n".write(to: sequencer.appendingPathComponent("opts"), atomically: true, encoding: .utf8)
        let hidden = await GitIntegration.plannedPrograms(in: gitDirectory, git: f.git)
        #expect(hidden.count == 2 && hidden[1].contains("git-merge-../x"), "\(hidden)")
        try "[options\nstrategy = \n".write(to: sequencer.appendingPathComponent("opts"), atomically: true, encoding: .utf8)
        #expect(await GitIntegration.plannedPrograms(in: gitDirectory, git: f.git).contains { $0.contains("could not read") })

        // A signing key the operation keeps (review, 2026-12-09): Continue would sign with it.
        try "pick 1234 x\n".write(to: sequencer.appendingPathComponent("todo"), atomically: true, encoding: .utf8)
        try "[options]\n\tgpg-sign = ATTACKERKEY\n".write(to: sequencer.appendingPathComponent("opts"), atomically: true, encoding: .utf8)
        #expect(await GitIntegration.plannedPrograms(in: gitDirectory, git: f.git) == ["signing with the key in sequencer/opts"])
        try FileManager.default.removeItem(at: sequencer)
        try FileManager.default.createDirectory(at: rebase, withIntermediateDirectories: true)
        try "pick 1234 x\n".write(to: rebase.appendingPathComponent("git-rebase-todo"), atomically: true, encoding: .utf8)
        try "-SATTACKERKEY".write(to: rebase.appendingPathComponent("gpg_sign_opt"), atomically: true, encoding: .utf8)
        #expect(await GitIntegration.plannedPrograms(in: gitDirectory, git: f.git) == ["signing with the key in rebase-merge/gpg_sign_opt"])
    }

    @Test func execLinesAreMatchedAsGitParsesThem() {
        for line in ["exec make", "x make", "\t exec\tmake", "exec", "x", "exec\r", "exec \u{301}; touch x"] {
            #expect(GitIntegration.isExecLine(Array(line.utf8)), "\(line)")
        }
        for line in ["execute", "xx", "# exec make", "pick 123 exec", "edit 123", ""] {
            #expect(!GitIntegration.isExecLine(Array(line.utf8)), "\(line)")
        }
    }
}
