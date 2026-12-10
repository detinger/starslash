import Foundation

/// Staging, unstaging and committing (WORKTREE-SPEC §9, WORKTREE-PLAN stage 6) under ADR 0008:
/// only on an explicit user action; argument arrays, `--literal-pathspecs` and `--` before paths
/// (a file named `*.md` is that file, not a pattern); the repository's hooks off unless it is
/// trusted; no `reset`, no discarding, no `-a`, and `--amend` only for a commit not yet on a remote
/// branch (the app never force-pushes). What only the app knows (unsaved
/// editor buffers) is the caller's to check.
public enum GitChanges {
    /// One line of `git status --porcelain=v1`: the index (staged) and work tree (unstaged) codes.
    public struct Entry: Sendable, Equatable, Hashable {
        /// Standardized absolute path; untracked folders end in "/".
        public var path: String
        /// A rename's or copy's source (absolute).
        public var originalPath: String?
        /// `X`: " ", M, T, A, D, R, C, U or "?".
        public var index: Character
        /// `Y`: " ", M, T, D, A, U or "?".
        public var worktree: Character

        public init(path: String, originalPath: String? = nil, index: Character, worktree: Character) {
            self.path = path
            self.originalPath = originalPath
            self.index = index
            self.worktree = worktree
        }

        public var url: URL { URL(fileURLWithPath: path, isDirectory: path.hasSuffix("/")) }
        public var isUntracked: Bool { index == "?" }
        public var isConflicted: Bool {
            index == "U" || worktree == "U" || (index == "A" && worktree == "A") || (index == "D" && worktree == "D")
        }
        /// Has a change in the index (shown under Staged Changes).
        public var isStaged: Bool { !isConflicted && !isUntracked && index != " " }
        /// Has a change in the work tree that is not staged, or is untracked (shown under Changes).
        public var isUnstaged: Bool { !isConflicted && (isUntracked || worktree != " ") }

        /// The letter the Source Control view shows for the staged or the unstaged side.
        public func letter(staged: Bool) -> String {
            if isConflicted { return "!" }
            if isUntracked { return "U" }
            let code = staged ? index : worktree
            return code == "T" ? "M" : String(code)
        }
    }

    public enum Failure: Error, Equatable, LocalizedError {
        case filtersNeedTrust([String])
        /// Signing programs the repository's own config names (`gpg.program` and the like).
        case signingProgramsNeedTrust([String])
        case nothingStaged
        case emptyMessage
        /// Amending needs a commit to amend.
        case nothingToAmend
        /// The last commit is on a remote branch: amending it would need a force-push.
        case amendingPushedCommit(String)
        /// HEAD is no longer the commit that amending started from.
        case amendedCommitMoved
        /// A merge, rebase, cherry-pick or revert is in progress (its name).
        case amendDuringOperation(String)
        case unmergedFiles
        /// Another Git process holds the index lock.
        case locked
        case gitFailed(String)

        public var errorDescription: String? {
            switch self {
            case .filtersNeedTrust(let names):
                return "This repository's config defines filter programs (\(names.joined(separator: ", "))) that staging would run. Trust the repository first."
            case .signingProgramsNeedTrust(let keys):
                return "This repository's own config sets up signing (\(keys.joined(separator: ", "))): a commit would run a signing program, or the user's own, with a key the repository chooses. Trust the repository first."
            case .nothingStaged: return "Nothing is staged. Stage the changes to commit first."
            case .emptyMessage: return "The commit message is empty."
            case .nothingToAmend: return "There is no commit to amend yet."
            case .amendingPushedCommit(let remote):
                return "The last commit is already on \(remote). Amending it would rewrite what others may have, and the change could only be pushed by force, which \(Branding.productName) never does. Make a new commit instead."
            case .amendedCommitMoved:
                return "The last commit is no longer the one being amended: a commit was made, or the branch changed, since amending started. Cancel amending and start again."
            case .amendDuringOperation(let name):
                return "A \(name) is in progress. Amending now would fold its commit into the last one; finish or abort it first."
            case .unmergedFiles: return "Some files have merge conflicts. Resolve them and stage them first."
            case .locked:
                return "Another Git process is using this repository (its index.lock exists). Try again when it has finished; if no Git process is running, the lock may be left over from a crash."
            case .gitFailed(let message): return message.isEmpty ? "Git failed." : message
            }
        }
    }

    /// Parses `git status --porcelain=v1 -z` (paths relative to `root`).
    public static func parse(_ output: String, root: URL) -> [Entry] {
        let rootPath = root.standardizedFileURL.path.hasSuffix("/") ? root.standardizedFileURL.path : root.standardizedFileURL.path + "/"
        func absolute(_ path: String) -> String {
            let standardized = URL(fileURLWithPath: rootPath + path).standardizedFileURL.path
            return path.hasSuffix("/") ? standardized + "/" : standardized
        }
        var entries: [Entry] = []
        var fields = output.split(separator: "\0", omittingEmptySubsequences: true).map(String.init)[...]
        while let field = fields.popFirst() {
            guard !field.hasPrefix("## "), field.count > 3 else { continue }
            let code = Array(field.prefix(2))
            var entry = Entry(path: absolute(String(field.dropFirst(3))), index: code[0], worktree: code[1])
            if code[0] == "R" || code[0] == "C" || code[1] == "R" || code[1] == "C" {
                entry.originalPath = fields.popFirst().map(absolute)
            }
            if code[0] == "!" { continue }
            entries.append(entry)
        }
        return entries
    }

    /// Stages `paths` (files or folders in `root`, deletions included) as they are on disk.
    /// `.gitattributes` stays in force (line endings); in an untrusted repository whose own
    /// config defines filter programs nothing is staged.
    public static func stage(_ paths: [String], in root: URL, git: URL, trusted: Bool, timeout: Duration = .seconds(120)) async throws {
        guard !paths.isEmpty else { return }
        if let config = try await GitRepositoryConfig.requireNoHooks(in: root, git: git, trusted: trusted) {
            let filters = config.drivers("filter")
            if !filters.isEmpty { throw Failure.filtersNeedTrust(filters) }
        }
        try await run(arguments(trusted: trusted, root: root) + ["add", "-A", "--"] + relative(paths, to: root), git: git, timeout: timeout)
    }

    /// Takes `entries` out of the index again; their files on disk are not touched.
    public static func unstage(_ entries: [Entry], in root: URL, git: URL, trusted: Bool, timeout: Duration = .seconds(120)) async throws {
        let paths = entries.flatMap { [$0.path] + ($0.originalPath.map { [$0] } ?? []) }
        guard !paths.isEmpty else { return }
        let attrs = ["--attr-source=\(GitStatus.emptyTree)"]
        let environment = try await GitRepositoryConfig.requireNoHooks(in: root, git: git, trusted: trusted)?
            .withoutFilters(ProcessInfo.processInfo.environment)
        if try await hasCommits(root, git: git) {
            try await run(arguments(trusted: trusted, root: root, extra: attrs) + ["restore", "--staged", "--"] + relative(paths, to: root),
                          git: git, environment: environment, timeout: timeout)
        } else {
            // No commit yet: nothing to restore from; only remove the paths from the index.
            try await run(arguments(trusted: trusted, root: root, extra: attrs)
                          + ["rm", "--cached", "-r", "-q", "--ignore-unmatch", "--"] + relative(paths, to: root),
                          git: git, environment: environment, timeout: timeout)
        }
    }

    public struct Commit: Sendable, Equatable {
        public var hash: String
        public var summary: String
    }

    /// Commits what is staged, with `message` (passed as an argument, never through a shell or
    /// an editor). Hooks run only in a trusted repository. With `amend` (the hash of the commit
    /// to amend, `Amendable.head`), the last commit is replaced by one with what is staged added
    /// and `message` (nothing staged changes only the message); refused when HEAD has moved since,
    /// while an operation is in progress, or when a remote branch has the commit.
    public static func commit(message: String, in root: URL, git: URL, trusted: Bool, amend: String? = nil,
                              timeout: Duration = .seconds(300)) async throws -> Commit {
        let message = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { throw Failure.emptyMessage }
        if let amend {
            guard try await checkAmendable(root, git: git) == amend else { throw Failure.amendedCommitMoved }
        }
        if !trusted {
            try await GitRepositoryConfig.requireNoHooks(in: root, git: git, trusted: trusted)
            let programs = try await signingPrograms(in: root, git: git)
            if !programs.isEmpty { throw Failure.signingProgramsNeedTrust(programs) }
        }
        // Attributes stay out of both, and with them the repository's filters (Git refreshes the
        // index before committing; a filter would run for that).
        let environment = try await GitRepositoryConfig.environmentWithoutFilters(in: root, git: git)
        let status = try await ProcessRunner.run(
            executable: git,
            arguments: GitStatus.safetyArguments + ["-C", root.path, "status", "--porcelain=v1", "-z", "--untracked-files=no",
                                                    "--ignore-submodules=dirty"],
            environment: environment, timeout: .seconds(60))
        guard status.succeeded else { throw Failure.gitFailed(GitWorktrees.gitMessage(status)) }
        let entries = parse(status.stdoutText, root: root)
        if entries.contains(where: \.isConflicted) { throw Failure.unmergedFiles }
        guard amend != nil || entries.contains(where: \.isStaged) else { throw Failure.nothingStaged }

        try await run(arguments(trusted: trusted, root: root, extra: ["--attr-source=\(GitStatus.emptyTree)"])
                      + ["commit", "--quiet", "--no-edit", "--cleanup=whitespace"] + (amend != nil ? ["--amend"] : []) + ["-m", message],
                      git: git, environment: trusted ? nil : environment, timeout: timeout)
        let head = try await ProcessRunner.run(
            executable: git,
            arguments: GitStatus.safetyArguments + ["-C", root.path, "log", "-1", "--no-show-signature", "--format=%h%x1f%s"],
            timeout: .seconds(20))
        let fields = head.stdoutText.trimmingCharacters(in: .newlines).components(separatedBy: "\u{1F}")
        return Commit(hash: fields.first ?? "", summary: fields.count > 1 ? fields[1] : "")
    }

    // MARK: Helpers

    static func arguments(trusted: Bool, root: URL, extra: [String] = []) -> [String] {
        GitWorktrees.changeArguments(trusted: trusted) + extra + ["--literal-pathspecs", "-C", root.path]
    }

    static func relative(_ paths: [String], to root: URL) -> [String] {
        let rootPath = root.standardizedFileURL.path.hasSuffix("/") ? root.standardizedFileURL.path : root.standardizedFileURL.path + "/"
        return paths.map { path in
            path.hasPrefix(rootPath) ? String(path.dropFirst(rootPath.count)) : path
        }.map { $0.isEmpty ? "." : $0 }
    }

    static func run(_ arguments: [String], git: URL, environment: [String: String]? = nil, timeout: Duration) async throws {
        let result = try await ProcessRunner.run(executable: git, arguments: arguments, environment: environment, timeout: timeout)
        guard result.succeeded else {
            let message = GitWorktrees.gitMessage(result)
            if message.contains("index.lock") { throw Failure.locked }
            if message.contains("unmerged files") || message.contains("Unmerged paths") { throw Failure.unmergedFiles }
            throw Failure.gitFailed(message)
        }
    }

    /// What amending the last commit starts from.
    public struct Amendable: Sendable, Equatable {
        /// The commit to amend (full hash): `commit(amend:)` refuses once HEAD is another.
        public var head: String
        /// Its message.
        public var message: String
        /// Other local branches, and tags, that have it: they keep it as it is.
        public var branches: [String]
        public var tags: [String]
        /// The branch's upstream (`origin/feature`) when Git has no copy of it here (a
        /// single-branch clone, or one pruned): whether the commit was pushed is then unknown.
        public var unknownUpstream: String?
    }

    /// The last commit, its message and the other branches and tags that have it, for amending
    /// it; throws when there is none (`nothingToAmend`), while an operation is in progress, or
    /// when a remote branch already has it (`amendingPushedCommit`).
    public static func amendable(in root: URL, git: URL) async throws -> Amendable {
        let head = try await checkAmendable(root, git: git)
        // UTF-8 whatever the repository's i18n.logOutputEncoding says: the text goes back in.
        let message = try await ProcessRunner.run(
            executable: git,
            arguments: GitStatus.safetyArguments + ["-C", root.path, "log", "-1", "--no-show-signature", "--encoding=UTF-8",
                                                    "--format=%B", "--end-of-options", head],
            timeout: .seconds(20))
        guard message.succeeded else { throw Failure.gitFailed(GitWorktrees.gitMessage(message)) }
        let refs = try await ProcessRunner.run(
            executable: git,
            arguments: GitStatus.safetyArguments + ["-C", root.path, "for-each-ref", "--format=%(HEAD)%(refname)",
                                                    "--contains", head, "refs/heads/", "refs/tags/"],
            timeout: .seconds(20))
        guard refs.succeeded else { throw Failure.gitFailed(GitWorktrees.gitMessage(refs)) }
        // `%(HEAD)` is "*" for the current branch, " " for the others (all of them on a detached HEAD).
        let lines = refs.stdoutText.split(separator: "\n").filter { $0.first == " " }.map { $0.dropFirst() }
        return Amendable(head: head, message: message.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines),
                         branches: lines.filter { $0.hasPrefix("refs/heads/") }.map { String($0.dropFirst(11)) },
                         tags: lines.filter { $0.hasPrefix("refs/tags/") }.map { String($0.dropFirst(10)) },
                         unknownUpstream: try await unknownUpstream(in: root, git: git))
    }

    /// The current branch's configured upstream when it has no remote-tracking branch here.
    static func unknownUpstream(in root: URL, git: URL) async throws -> String? {
        func read(_ arguments: [String]) async throws -> String? {
            let result = try await ProcessRunner.run(executable: git, arguments: GitStatus.safetyArguments + ["-C", root.path] + arguments,
                                                     timeout: .seconds(20))
            let text = result.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
            return result.succeeded && !text.isEmpty ? text : nil
        }
        guard let branch = try await read(["symbolic-ref", "--short", "-q", "HEAD"]),
              let remote = try await read(["config", "--get", "branch.\(branch).remote"]), remote != ".",
              let merge = try await read(["config", "--get", "branch.\(branch).merge"]) else { return nil }
        guard try await read(["rev-parse", "--verify", "--quiet", "--end-of-options", "\(branch)@{upstream}"]) == nil else { return nil }
        return "\(remote)/\(merge.hasPrefix("refs/heads/") ? String(merge.dropFirst(11)) : merge)"
    }

    /// HEAD's hash, when the last commit may be amended.
    static func checkAmendable(_ root: URL, git: URL) async throws -> String {
        if let operation = GitOperation.detect(gitDirectory: try await GitRunner.gitDirectory(of: root, git: git)) {
            throw Failure.amendDuringOperation(operation.name)
        }
        let head = try await ProcessRunner.run(
            executable: git, arguments: GitStatus.safetyArguments + ["-C", root.path, "rev-parse", "--verify", "--quiet", "HEAD"],
            timeout: .seconds(20))
        let hash = head.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard head.succeeded, !hash.isEmpty else { throw Failure.nothingToAmend }
        if let remote = try await remoteBranch(containing: hash, in: root, git: git) { throw Failure.amendingPushedCommit(remote) }
        return hash
    }

    /// A remote-tracking branch that has `commit` (`origin/main`), if any. Only what Git knows
    /// here: a branch pushed without a remote-tracking branch (a single-branch clone) is not seen.
    static func remoteBranch(containing commit: String, in root: URL, git: URL) async throws -> String? {
        let result = try await ProcessRunner.run(
            executable: git,
            arguments: GitStatus.safetyArguments + ["-C", root.path, "for-each-ref", "--format=%(refname:lstrip=2)%1f%(symref)",
                                                    "--contains", commit, "refs/remotes/"],
            timeout: .seconds(20))
        guard result.succeeded else { throw Failure.gitFailed(GitWorktrees.gitMessage(result)) }
        // origin/HEAD and other symbolic refs only point at a branch.
        return result.stdoutText.split(separator: "\n").map { $0.components(separatedBy: "\u{1F}") }
            .first { $0.count == 2 && $0[1].isEmpty && !$0[0].isEmpty }?[0]
    }

    static func hasCommits(_ root: URL, git: URL) async throws -> Bool {
        let result = try await ProcessRunner.run(
            executable: git, arguments: GitStatus.safetyArguments + ["-C", root.path, "rev-parse", "--verify", "--quiet", "HEAD"],
            timeout: .seconds(20))
        return result.succeeded
    }

    /// Signing settings of the repository's own config (`GitRunner.isSigning`).
    static func signingPrograms(in root: URL, git: URL) async throws -> [String] {
        try await GitRunner.programs(in: root, git: git, where: GitRunner.isSigning)
    }
}
