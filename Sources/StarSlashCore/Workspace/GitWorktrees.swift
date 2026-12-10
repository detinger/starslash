import Foundation

/// Read-only discovery of a repository's worktrees (docs/specs/WORKTREE-SPEC.md §4, plan stage 1a).
/// Runs only `git worktree list` and `git rev-parse`, with ADR 0007's safety arguments; commands
/// that change a repository are covered by ADR 0008 and are not here.
///
/// Verified with Apple Git 2.54.0 and Homebrew Git 2.56.1 (identical output): `list --porcelain -z`
/// writes one record per worktree, its fields NUL-terminated and an empty field after each record:
/// `worktree <path>`, `HEAD <oid>`, `branch refs/heads/<name>` or `detached`, and optionally `bare`,
/// `locked [<reason>]`, `prunable <reason>`. The main worktree comes first; it need not be on `main`.
public enum GitWorktrees {
    public struct Worktree: Sendable, Equatable, Identifiable {
        public var id: String { url.path }
        /// The worktree's folder, as Git reports it (absolute).
        public var url: URL
        /// The checked-out commit; nil for a bare repository or an unborn branch.
        public var head: String?
        /// The branch's short name (`feature/a`), nil when detached or bare.
        public var branch: String?
        public var isDetached = false
        public var isBare = false
        /// Non-nil when locked; empty when locked without a reason.
        public var lockReason: String?
        /// Non-nil when Git would prune it (its folder is gone): Git's explanation.
        public var prunableReason: String?
        /// The repository's main worktree (listed first by Git).
        public var isMain = false

        public var isLocked: Bool { lockReason != nil }
        public var isPrunable: Bool { prunableReason != nil }
    }

    /// Parses `git worktree list --porcelain -z`. Unknown fields (newer Git) are ignored.
    public static func parse(_ output: String) -> [Worktree] {
        var worktrees: [Worktree] = []
        var current: Worktree?

        func finish() {
            if var worktree = current {
                worktree.isMain = worktrees.isEmpty
                worktrees.append(worktree)
            }
            current = nil
        }

        for field in output.split(separator: "\0", omittingEmptySubsequences: false) {
            if field.isEmpty { finish(); continue }
            let (key, value) = split(field)
            if key == "worktree" {
                finish()
                guard let value, value.hasPrefix("/") else { continue }
                current = Worktree(url: URL(fileURLWithPath: value, isDirectory: true))
                continue
            }
            guard current != nil else { continue }
            switch key {
            case "HEAD": current?.head = value
            case "branch":
                guard let value else { break }
                current?.branch = value.hasPrefix("refs/heads/") ? String(value.dropFirst("refs/heads/".count)) : value
            case "detached": current?.isDetached = true
            case "bare": current?.isBare = true
            case "locked": current?.lockReason = value ?? ""
            case "prunable": current?.prunableReason = value ?? ""
            default: break
            }
        }
        finish()
        return worktrees
    }

    private static func split(_ field: Substring) -> (String, String?) {
        guard let space = field.firstIndex(of: " ") else { return (String(field), nil) }
        return (String(field[..<space]), String(field[field.index(after: space)...]))
    }

    /// The worktrees of the repository `folder` is in; nil when it is in none (or Git failed).
    public static func list(in folder: URL, git: URL, timeout: Duration = .seconds(20)) async throws -> [Worktree]? {
        let result = try await ProcessRunner.run(
            executable: git,
            arguments: GitStatus.safetyArguments + ["-C", folder.path, "worktree", "list", "--porcelain", "-z"],
            timeout: timeout)
        guard result.succeeded else { return nil }
        return parse(result.stdoutText)
    }

    /// The repository's identity: its common Git directory, canonical (`realpath`),
    /// the same from the main worktree and from every linked one (a linked worktree has a `.git`
    /// file, not a folder). Nil when `folder` is in no repository.
    public static func commonDirectory(of folder: URL, git: URL, timeout: Duration = .seconds(20)) async throws -> URL? {
        let result = try await ProcessRunner.run(
            executable: git,
            arguments: GitStatus.safetyArguments + ["-C", folder.path, "rev-parse", "--path-format=absolute", "--git-common-dir"],
            timeout: timeout)
        guard result.succeeded else { return nil }
        let path = result.stdoutText.trimmingCharacters(in: .newlines)
        guard path.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: canonicalPath(path) ?? path, isDirectory: true)
    }

    /// `realpath`: the form Git reports. Not `URL.resolvingSymlinksInPath()`, which turns
    /// `/private/var/…` back into `/var/…`. Nil when the path does not exist.
    public static func canonicalPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}
