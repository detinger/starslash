import Foundation

/// Bringing one worktree's branch into another (WORKTREE-SPEC §9, stage 6): inspect what would
/// come in, then merge in the worktree where the target branch is checked out. Under ADR 0008:
/// only on an explicit action; never forced, never reset; hooks, filters, merge drivers and
/// signing programs of the repository's own config only when it is trusted. A merge that stops
/// on conflicts is left in progress for the user to resolve, or to abort as its own action.
public enum GitMerge {
    public struct Commit: Sendable, Equatable {
        public var hash: String
        public var summary: String
    }

    public struct Preview: Sendable, Equatable {
        /// Commits of the source that the target does not have, newest first (at most `limit`).
        public var commits: [Commit]
        /// How many there are in all.
        public var commitCount: Int
        /// Files the source changed since the two branches parted (`target...source`).
        public var files: [String]
        /// The target is an ancestor of the source: it can simply move forward.
        public var canFastForward: Bool
        public var isUpToDate: Bool { commitCount == 0 }
    }

    public enum Method: String, Sendable, CaseIterable {
        /// Always a merge commit (`--no-ff`), so the branch stays visible in the history.
        case mergeCommit
        /// Only when the target can move forward; nothing else is written (`--ff-only`).
        case fastForwardOnly
    }

    public enum Outcome: Sendable, Equatable {
        case merged(Commit)
        case fastForwarded(Commit)
        case upToDate
        /// Stopped with conflicts in these files (absolute paths); the merge is in progress.
        case conflicts([String])
    }

    public enum Failure: Error, Equatable, LocalizedError {
        case targetHasChanges([String])
        case mergeInProgress
        case cannotFastForward
        case programsNeedTrust([String])
        case locked
        case gitFailed(String)

        public var errorDescription: String? {
            switch self {
            case .targetHasChanges(let paths):
                return "The target worktree has changes that are not committed (\(paths.prefix(5).joined(separator: ", "))). Commit them first: a merge must start from a clean worktree."
            case .mergeInProgress: return "A merge is already in progress in the target worktree. Finish it or abort it first."
            case .cannotFastForward: return "The target branch has commits the source does not have, so it cannot simply move forward. Use a merge commit."
            case .programsNeedTrust(let keys):
                return "This repository's config names programs (\(keys.joined(separator: ", "))) that merging, or aborting a merge, would run. Trust the repository first."
            case .locked: return GitChanges.Failure.locked.errorDescription
            case .gitFailed(let message): return message.isEmpty ? "Git failed." : message
            }
        }
    }

    /// What merging `source` into `target` (branch names) would bring. Read-only (ADR 0007).
    public static func preview(source: String, target: String, in repository: URL, git: URL, limit: Int = 30) async throws -> Preview {
        try await GitRunner.requireBranch(source, in: repository, git: git)
        let range = "\(target)..\(source)"
        let count = try await read(["rev-list", "--count", "--end-of-options", range], in: repository, git: git)
        let log = try await read(["log", "--no-show-signature", "-n", "\(limit)", "--format=%h%x1f%s", "--end-of-options", range], in: repository, git: git)
        let files = try await read(["diff", "--name-only", "-z", "--no-ext-diff", "--no-textconv", "--end-of-options", "\(target)...\(source)", "--"],
                                   in: repository, git: git)
        let ancestor = try await ProcessRunner.run(
            executable: git,
            arguments: GitStatus.safetyArguments + ["-C", repository.path, "merge-base", "--is-ancestor", "--end-of-options", target, source],
            timeout: .seconds(30))
        return Preview(
            commits: log.split(separator: "\n").compactMap { line in
                let fields = line.components(separatedBy: "\u{1F}")
                return fields.count == 2 ? Commit(hash: fields[0], summary: fields[1]) : nil
            },
            commitCount: Int(count.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0,
            files: files.split(separator: "\0").map(String.init),
            canFastForward: ancestor.exitCode == 0)
    }

    /// Merges branch `source` into the branch checked out in `targetWorktree`.
    public static func merge(source: String, into targetWorktree: URL, method: Method, git: URL, trusted: Bool,
                             timeout: Duration = .seconds(600)) async throws -> Outcome {
        if try await isInProgress(in: targetWorktree, git: git) { throw Failure.mergeInProgress }
        try await GitRunner.requireBranch(source, in: targetWorktree, git: git)
        let status = try await ProcessRunner.run(
            executable: git,
            arguments: GitStatus.safetyArguments + ["-C", targetWorktree.path, "status", "--porcelain=v1", "-z", "--untracked-files=no",
                                                    "--ignore-submodules=dirty"],
            environment: try await GitRepositoryConfig.environmentWithoutFilters(in: targetWorktree, git: git), timeout: .seconds(60))
        guard status.succeeded else { throw Failure.gitFailed(GitWorktrees.gitMessage(status)) }
        let dirty = GitChanges.parse(status.stdoutText, root: targetWorktree)
        if !dirty.isEmpty { throw Failure.targetHasChanges(dirty.map { ($0.path as NSString).lastPathComponent }) }
        if !trusted {
            try await GitRepositoryConfig.requireNoHooks(in: targetWorktree, git: git, trusted: trusted)
            let programs = try await programs(in: targetWorktree, git: git)
            if !programs.isEmpty { throw Failure.programsNeedTrust(programs) }
        }
        let before = try await head(of: targetWorktree, git: git)

        // .gitattributes stays in force (the merge writes files); no editor, ever.
        let mode = method == .mergeCommit ? "--no-ff" : "--ff-only"
        let result = try await ProcessRunner.run(
            executable: git,
            arguments: GitWorktrees.changeArguments(trusted: trusted)
                + ["-C", targetWorktree.path, "merge", mode, "--no-edit", "--no-stat", "--end-of-options", source],
            environment: ProcessInfo.processInfo.environment.merging(["GIT_MERGE_AUTOEDIT": "no", "GIT_EDITOR": "true"]) { _, new in new },
            timeout: timeout)
        let message = GitWorktrees.gitMessage(result)
        if result.succeeded {
            guard let after = try await head(of: targetWorktree, git: git) else { throw Failure.gitFailed("Git reported success, but there is no commit.") }
            if after.hash == before?.hash { return .upToDate }
            return after.parents.count >= 2 ? .merged(after.commit) : .fastForwarded(after.commit)
        }
        if message.contains("index.lock") { throw Failure.locked }
        if method == .fastForwardOnly, message.lowercased().contains("not possible to fast-forward") {
            throw Failure.cannotFastForward
        }
        let after = try await ProcessRunner.run(
            executable: git,
            arguments: GitStatus.safetyArguments + ["-C", targetWorktree.path, "status", "--porcelain=v1", "-z", "--ignore-submodules=dirty"],
            environment: try await GitRepositoryConfig.environmentWithoutFilters(in: targetWorktree, git: git), timeout: .seconds(60))
        let conflicts = GitChanges.parse(after.stdoutText, root: targetWorktree).filter(\.isConflicted).map(\.path)
        if !conflicts.isEmpty { return .conflicts(conflicts) }
        throw Failure.gitFailed(message.isEmpty ? GitWorktrees.gitMessage(result) : message)
    }

    /// Whether a merge is in progress in `worktree` (its `MERGE_HEAD` exists).
    public static func isInProgress(in worktree: URL, git: URL) async throws -> Bool {
        let result = try await ProcessRunner.run(
            executable: git,
            arguments: GitStatus.safetyArguments + ["-C", worktree.path, "rev-parse", "-q", "--verify", "MERGE_HEAD"],
            timeout: .seconds(20))
        return result.succeeded
    }

    /// Abandons the merge in progress in `worktree`, back to where it started. Its own action,
    /// with the user's confirmation (ADR 0008 point 4): resolutions made so far are lost.
    public static func abort(in worktree: URL, git: URL, trusted: Bool) async throws {
        guard try await isInProgress(in: worktree, git: git) else { return }
        // Aborting writes files back: the repository's filters would run.
        if !trusted {
            try await GitRepositoryConfig.requireNoHooks(in: worktree, git: git, trusted: trusted)
            let programs = try await programs(in: worktree, git: git)
            if !programs.isEmpty { throw Failure.programsNeedTrust(programs) }
        }
        let result = try await ProcessRunner.run(
            executable: git,
            arguments: GitWorktrees.changeArguments(trusted: trusted) + ["-C", worktree.path, "merge", "--abort"],
            timeout: .seconds(120))
        guard result.succeeded else {
            let message = GitWorktrees.gitMessage(result)
            throw message.contains("index.lock") ? Failure.locked : Failure.gitFailed(message)
        }
    }

    /// Whether `text` still has conflict markers (a line starting `<<<<<<< ` or `>>>>>>> `).
    public static func hasConflictMarkers(_ text: String) -> Bool {
        text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).contains { line in
            line.hasPrefix("<<<<<<< ") || line.hasPrefix(">>>>>>> ") || line == "<<<<<<<" || line == ">>>>>>>"
        }
    }

    // MARK: Helpers

    struct Head {
        var hash: String
        var summary: String
        var parents: [String]
        var commit: Commit { Commit(hash: String(hash.prefix(7)), summary: summary) }
    }

    static func head(of worktree: URL, git: URL) async throws -> Head? {
        let result = try await ProcessRunner.run(
            executable: git,
            arguments: GitStatus.safetyArguments + ["-C", worktree.path, "log", "-1", "--no-show-signature", "--format=%H%x1f%P%x1f%s"],
            timeout: .seconds(20))
        guard result.succeeded else { return nil }
        let fields = result.stdoutText.trimmingCharacters(in: .newlines).components(separatedBy: "\u{1F}")
        guard fields.count == 3 else { return nil }
        return Head(hash: fields[0], summary: fields[2], parents: fields[1].split(separator: " ").map(String.init))
    }

    /// Programs a merge could run that the repository's own config names: filters, merge
    /// drivers, signing programs.
    static func programs(in worktree: URL, git: URL) async throws -> [String] {
        try await GitRunner.contentPrograms(in: worktree, git: git)
    }

    static func read(_ arguments: [String], in repository: URL, git: URL) async throws -> String {
        let result = try await ProcessRunner.run(
            executable: git, arguments: GitStatus.safetyArguments + ["-C", repository.path] + arguments, timeout: .seconds(60))
        guard result.succeeded else { throw Failure.gitFailed(GitWorktrees.gitMessage(result)) }
        return result.stdoutText
    }
}
