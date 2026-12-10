import Foundation

// Git beyond status, stage and commit (PLAN P4 "Git UI"; WORKTREE-SPEC §9, stage 6): branches,
// remotes, stashes, history, cherry-pick and rebase. Every command that changes a repository
// follows ADR 0008: it runs only on an explicit user action, through `ProcessRunner` with argument
// arrays (`--end-of-options` before refs, `--` before paths), with the repository's hooks off
// unless it is trusted, and refuses while the repository's own config names programs the command
// would run (filters, merge drivers, signing, transport and credential programs) until the user
// trusts it. Nothing here forces, resets, prunes or discards; an operation that stops on
// conflicts is left in progress for the user to continue, skip or abort as its own action.

/// An operation Git has in progress in a worktree (its state files in the worktree's Git
/// directory), shown in Source Control with what can be done about it.
public enum GitOperation: Sendable, Equatable {
    case merge(message: String)
    case cherryPick
    case revert
    /// `step` of `total` (when Git says), rebasing `branch` (nil for a detached HEAD).
    case rebase(step: Int?, total: Int?, branch: String?)

    public var name: String {
        switch self {
        case .merge: "merge"
        case .cherryPick: "cherry-pick"
        case .revert: "revert"
        case .rebase: "rebase"
        }
    }

    /// Whether Git can skip the current commit (rebase, cherry-pick and revert step through commits).
    public var canSkip: Bool {
        if case .merge = self { false } else { true }
    }

    /// Reads the state files Git keeps in `gitDirectory` (the worktree's own, `--absolute-git-dir`).
    public static func detect(gitDirectory: URL) -> GitOperation? {
        let fm = FileManager.default
        func read(_ name: String) -> String? {
            (try? String(contentsOf: gitDirectory.appendingPathComponent(name), encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        for folder in ["rebase-merge", "rebase-apply"] where fm.fileExists(atPath: gitDirectory.appendingPathComponent(folder).path) {
            let merge = folder == "rebase-merge"
            let step = read("\(folder)/\(merge ? "msgnum" : "next")").flatMap(Int.init)
            let total = read("\(folder)/\(merge ? "end" : "last")").flatMap(Int.init)
            let head = read("\(folder)/head-name").map { $0.hasPrefix("refs/heads/") ? String($0.dropFirst(11)) : $0 }
            return .rebase(step: step, total: total, branch: head == "detached HEAD" ? nil : head)
        }
        if fm.fileExists(atPath: gitDirectory.appendingPathComponent("MERGE_HEAD").path) {
            let message = read("MERGE_MSG")?.split(separator: "\n").first.map(String.init)
            return .merge(message: message ?? "Merge")
        }
        if fm.fileExists(atPath: gitDirectory.appendingPathComponent("CHERRY_PICK_HEAD").path) { return .cherryPick }
        if fm.fileExists(atPath: gitDirectory.appendingPathComponent("REVERT_HEAD").path) { return .revert }
        return nil
    }
}

/// Why a Git operation did not run or did not finish.
public enum GitOperationFailure: Error, Equatable, LocalizedError {
    /// Tracked files with uncommitted changes (names) where the operation must start clean.
    case worktreeHasChanges([String])
    case operationInProgress(String)
    /// Settings in the repository's own config that name programs the command would run.
    case programsNeedTrust([String])
    case locked
    case unmergedFiles
    case noUpstream(String)
    case noRemote
    case mergeCommit(String)
    /// The branch's own commits include merges, which a rebase would flatten.
    case branchHasMerges(Int)
    case nothingToStash
    case invalidTagName(String)
    case tagExists(String)
    case tagNamesABranch(String)
    /// A branch name that Git would take for a tag or another ref.
    case ambiguousBranchName(String)
    case gitFailed(String)

    public var errorDescription: String? {
        switch self {
        case .worktreeHasChanges(let names):
            return "The worktree has changes that are not committed (\(names.prefix(5).joined(separator: ", "))\(names.count > 5 ? " …" : "")). Commit or stash them first."
        case .operationInProgress(let name):
            return "A \(name) is in progress in this worktree. Continue or abort it first (Source Control)."
        case .programsNeedTrust(let keys):
            return "This Git command would run programs that the repository's own settings name (\(keys.prefix(6).joined(separator: ", "))). Trust the repository first."
        case .locked: return GitChanges.Failure.locked.errorDescription
        case .unmergedFiles: return GitChanges.Failure.unmergedFiles.errorDescription
        case .noUpstream(let branch):
            return "“\(branch)” has no upstream branch. Publish it first (Push sets one)."
        case .noRemote: return "This repository has no remote."
        case .mergeCommit(let hash):
            return "\(hash) is a merge commit. Cherry-picking a merge is not supported here; merge its branch instead."
        case .branchHasMerges(let count):
            return "The branch has \(count) merge commit\(count == 1 ? "" : "s") of its own, which a rebase would flatten into plain commits. Merge instead."
        case .nothingToStash: return "There are no local changes to stash."
        case .invalidTagName(let name): return "“\(name)” is not a valid tag name."
        case .tagExists(let name):
            return "A tag “\(name)” already exists. Tags are not moved here; delete it first if it should point elsewhere."
        case .ambiguousBranchName(let name):
            return "Git would not take “\(name)” for the branch: a tag or another ref of that name comes first (or a local and a remote branch share it). Rename one of them first."
        case .tagNamesABranch(let name):
            return "“\(name)” is the name of a branch. A tag of that name would be taken for the branch by Git commands that name it; choose another name."
        case .gitFailed(let message): return message.isEmpty ? "Git failed." : message
        }
    }
}

/// How an operation that brings commits in ended.
public enum GitIntegrationOutcome: Sendable, Equatable {
    /// HEAD is now this commit (short hash and summary).
    case done(hash: String, summary: String)
    /// Nothing changed (already up to date, or the change was already there).
    case unchanged
    /// Stopped with conflicts in these files (absolute paths); the operation is in progress.
    case conflicts([String])
}

// MARK: - Running Git

enum GitRunner {
    /// No editor and no terminal prompt, ever: messages are given as arguments or kept, and
    /// credentials come from the user's own helper (Keychain) or not at all.
    static let quietEnvironment = [
        "GIT_EDITOR": "true", "GIT_SEQUENCE_EDITOR": "true", "GIT_MERGE_AUTOEDIT": "no",
        "GIT_TERMINAL_PROMPT": "0", "GCM_INTERACTIVE": "never",
    ]

    static var environment: [String: String] {
        ProcessInfo.processInfo.environment.merging(quietEnvironment) { _, new in new }
    }

    /// A read-only command (ADR 0007).
    static func read(_ arguments: [String], in root: URL, git: URL, timeout: Duration = .seconds(60)) async throws -> String {
        let result = try await ProcessRunner.run(
            executable: git, arguments: GitStatus.safetyArguments + ["-C", root.path] + arguments, timeout: timeout)
        guard result.succeeded else { throw GitOperationFailure.gitFailed(GitWorktrees.gitMessage(result)) }
        return result.stdoutText
    }

    /// `git status` with `arguments`, its filters off (`GitRepositoryConfig.withoutFilters`): it
    /// compares files with the index, which would run them. Submodules are compared by commit
    /// only, so Git runs nothing inside them either.
    static func status(_ arguments: [String], in root: URL, git: URL, timeout: Duration = .seconds(60)) async throws -> String {
        let environment = try await GitRepositoryConfig.environmentWithoutFilters(in: root, git: git)
        let result = try await ProcessRunner.run(
            executable: git, arguments: GitStatus.safetyArguments + ["-C", root.path, "status", "--ignore-submodules=dirty"] + arguments,
            environment: environment, timeout: timeout)
        guard result.succeeded else { throw GitOperationFailure.gitFailed(GitWorktrees.gitMessage(result)) }
        return result.stdoutText
    }

    /// A command that changes the repository (ADR 0008 point 2). `.gitattributes` stays in force
    /// unless `attributes` is false (commands that write no files in the worktree); then, in an
    /// untrusted repository, its own filters are off as well (`withoutFilters`). An untrusted
    /// repository whose config defines hooks is refused (`requireNoHooks`).
    static func change(_ arguments: [String], in root: URL, git: URL, trusted: Bool, attributes: Bool = true,
                       network: Bool = false, timeout: Duration) async throws -> ProcessResult {
        var prefix = GitWorktrees.changeArguments(trusted: trusted)
        var environment = environment
        let config = try await GitRepositoryConfig.requireNoHooks(in: root, git: git, trusted: trusted)
        if !attributes {
            prefix += ["--attr-source=\(GitStatus.emptyTree)"]
            if let config { environment = config.withoutFilters(environment) }
        }
        // Transports that run a command named in a URL are never allowed.
        if network { prefix += ["-c", "protocol.ext.allow=never"] }
        return try await ProcessRunner.run(executable: git, arguments: prefix + ["-C", root.path] + arguments,
                                           environment: environment, timeout: timeout)
    }

    /// Throws the failure a finished command reports, if any.
    static func check(_ result: ProcessResult) throws {
        guard !result.succeeded else { return }
        let message = GitWorktrees.gitMessage(result)
        if message.contains("index.lock") { throw GitOperationFailure.locked }
        throw GitOperationFailure.gitFailed(message)
    }

    /// Keys of the repository's own config (`GitRepositoryConfig`: its config, `config.worktree`
    /// and their includes) for which `isProgram` holds.
    static func programs(in root: URL, git: URL, where isProgram: (String) -> Bool) async throws -> [String] {
        try await GitRepositoryConfig.read(in: root, git: git).keys(where: isProgram)
    }

    /// Programs that writing files, merging or committing would run (filters, merge drivers, signing).
    static func contentPrograms(in root: URL, git: URL) async throws -> [String] {
        try await programs(in: root, git: git) { key in
            key.hasPrefix("filter.") || (key.hasPrefix("merge.") && key.hasSuffix(".driver")) || isSigning(key)
        }
    }

    /// Signing settings (lower case): a program (`gpg.program`, `gpg.ssh.program`,
    /// `gpg.ssh.defaultKeyCommand` …), and also signing switched on, or its format or key chosen,
    /// by the repository: the user's own gpg or ssh-keygen would then run with a key the
    /// repository picks (ADR 0008 point 13).
    static func isSigning(_ key: String) -> Bool {
        (key.hasPrefix("gpg.") && (key.hasSuffix("program") || key.hasSuffix("command") || key == "gpg.format"))
            || ["commit.gpgsign", "tag.gpgsign", "tag.forcesignannotated", "push.gpgsign", "user.signingkey"].contains(key)
    }

    /// Programs that talking to a remote would run: SSH and proxy commands, credential helpers,
    /// remote helpers and pack programs of the repository's own config (the user's global
    /// configuration is theirs and applies as usual).
    static func networkPrograms(in root: URL, git: URL) async throws -> [String] {
        try await programs(in: root, git: git) { key in
            key == "core.sshcommand" || key == "core.gitproxy" || key == "core.askpass" || key == "core.alternaterefscommand"
                || (key.hasPrefix("credential.") && key.hasSuffix(".helper")) || key == "credential.helper"
                || (key.hasPrefix("remote.") && (key.hasSuffix(".uploadpack") || key.hasSuffix(".receivepack") || key.hasSuffix(".vcs")))
                || (key.hasPrefix("url.") && (key.hasSuffix(".insteadof") || key.hasSuffix(".pushinsteadof")))
        }
    }

    static func requireTrust(_ programs: [String], trusted: Bool) throws {
        if !trusted, !programs.isEmpty { throw GitOperationFailure.programsNeedTrust(programs) }
    }

    /// Refuses a branch name (`feature`, or `origin/feature` for a remote one) that Git would
    /// take for something else: it looks a short name up as `$GIT_DIR/<name>`, `refs/<name>`
    /// and a tag before the branches (a branch `stash` is the stash, `ORIG_HEAD` is the file), and
    /// a local branch `origin/x` before the remote one. Merging or rebasing by the name would use
    /// that other commit; Git only warns.
    static func requireBranch(_ name: String, in root: URL, git: URL) async throws {
        guard !name.hasPrefix("refs/") else { return }
        let local = try await GitTags.exists(name, in: root, git: git, under: "refs/heads/")
        let remote = try await GitTags.exists(name, in: root, git: git, under: "refs/remotes/")
        let resolved = try? await read(["rev-parse", "--verify", "--quiet", "--symbolic-full-name", "--end-of-options", name], in: root, git: git)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard local != remote, resolved == (local ? "refs/heads/" : "refs/remotes/") + name else {
            throw GitOperationFailure.ambiguousBranchName(name)
        }
    }

    /// The worktree's Git directory (for state files) and whether HEAD has a commit.
    static func gitDirectory(of root: URL, git: URL) async throws -> URL {
        let path = try await read(["rev-parse", "--absolute-git-dir"], in: root, git: git).trimmingCharacters(in: .whitespacesAndNewlines)
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    /// Fails unless the worktree's tracked files are committed and no operation is in progress.
    static func requireClean(_ root: URL, git: URL, allowUntracked: Bool = true) async throws {
        if let operation = GitOperation.detect(gitDirectory: try await gitDirectory(of: root, git: git)) {
            throw GitOperationFailure.operationInProgress(operation.name)
        }
        let status = try await self.status(["--porcelain=v1", "-z", allowUntracked ? "--untracked-files=no" : "--untracked-files=normal"],
                                           in: root, git: git)
        let entries = GitChanges.parse(status, root: root)
        if entries.contains(where: \.isConflicted) { throw GitOperationFailure.unmergedFiles }
        if !entries.isEmpty { throw GitOperationFailure.worktreeHasChanges(entries.map { ($0.path as NSString).lastPathComponent }) }
    }

    static func conflicts(in root: URL, git: URL) async throws -> [String] {
        GitChanges.parse(try await status(["--porcelain=v1", "-z"], in: root, git: git), root: root)
            .filter(\.isConflicted).map(\.path)
    }

    /// Full hash and summary of HEAD, nil before the first commit.
    static func head(of root: URL, git: URL) async throws -> (hash: String, summary: String)? {
        let result = try await ProcessRunner.run(
            executable: git, arguments: GitStatus.safetyArguments + ["-C", root.path, "log", "-1", "--no-show-signature", "--format=%H%x1f%s"],
            timeout: .seconds(20))
        guard result.succeeded else { return nil }
        let fields = result.stdoutText.trimmingCharacters(in: .newlines).components(separatedBy: "\u{1F}")
        return fields.count == 2 ? (fields[0], fields[1]) : nil
    }

    /// After a command that may have stopped on conflicts: what happened.
    static func outcome(of result: ProcessResult, in root: URL, git: URL, before: String?) async throws -> GitIntegrationOutcome {
        if !result.succeeded {
            let message = GitWorktrees.gitMessage(result)
            if message.contains("index.lock") { throw GitOperationFailure.locked }
            let conflicted = try await conflicts(in: root, git: git)
            if !conflicted.isEmpty { return .conflicts(conflicted) }
            throw GitOperationFailure.gitFailed(message)
        }
        guard let after = try await head(of: root, git: git) else { return .unchanged }
        return after.hash == before ? .unchanged : .done(hash: String(after.hash.prefix(7)), summary: after.summary)
    }
}

// MARK: - Branches

public enum GitBranches {
    public struct Branch: Sendable, Equatable, Identifiable, Hashable {
        /// `main`, or `origin/main` for a remote-tracking branch.
        public var name: String
        public var isRemote: Bool
        /// Checked out in this worktree.
        public var isCurrent: Bool
        /// `origin/main`, for a local branch that has one.
        public var upstream: String?
        public var ahead = 0
        public var behind = 0
        /// The upstream was deleted on the remote.
        public var upstreamGone = false
        /// The worktree it is checked out in, if any.
        public var worktreePath: String?
        public var date: Date?
        public var hash: String
        public var summary: String
        public var id: String { (isRemote ? "remote:" : "local:") + name }
        /// For a remote branch: its name without the remote (`origin/feature` → `feature`).
        public var localName: String {
            guard isRemote, let slash = name.firstIndex(of: "/") else { return name }
            return String(name[name.index(after: slash)...])
        }
    }

    static let format = "%(refname)%1f%(HEAD)%1f%(upstream:short)%1f%(upstream:track,nobracket)%1f%(worktreepath)%1f%(committerdate:unix)%1f%(objectname:short)%1f%(contents:subject)"

    /// Local branches first (the current one first), then remote-tracking ones, each by name.
    public static func list(in root: URL, git: URL) async throws -> [Branch] {
        let output = try await GitRunner.read(["for-each-ref", "--format=\(format)", "refs/heads", "refs/remotes"], in: root, git: git)
        return parse(output)
    }

    static func parse(_ output: String) -> [Branch] {
        var branches: [Branch] = []
        for line in output.split(separator: "\n") {
            let fields = line.components(separatedBy: "\u{1F}")
            guard fields.count >= 8 else { continue }
            let ref = fields[0]
            let isRemote = ref.hasPrefix("refs/remotes/")
            guard isRemote || ref.hasPrefix("refs/heads/") else { continue }
            let name = String(ref.dropFirst(isRemote ? 13 : 11))
            // origin/HEAD is a pointer, not a branch.
            if isRemote, name.hasSuffix("/HEAD") { continue }
            var branch = Branch(name: name, isRemote: isRemote, isCurrent: fields[1] == "*",
                                upstream: fields[2].isEmpty ? nil : fields[2],
                                worktreePath: fields[4].isEmpty ? nil : fields[4],
                                date: TimeInterval(fields[5]).map { Date(timeIntervalSince1970: $0) },
                                hash: fields[6], summary: fields[7...].joined(separator: "\u{1F}"))
            for part in fields[3].split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }) {
                if part == "gone" { branch.upstreamGone = true }
                if part.hasPrefix("ahead "), let count = Int(part.dropFirst(6)) { branch.ahead = count }
                if part.hasPrefix("behind "), let count = Int(part.dropFirst(7)) { branch.behind = count }
            }
            branches.append(branch)
        }
        return branches.sorted { a, b in
            if a.isRemote != b.isRemote { return !a.isRemote }
            if a.isCurrent != b.isCurrent { return a.isCurrent }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    /// Creates branch `name` at `start` (default HEAD); with `switchTo`, checks it out here.
    public static func create(_ name: String, from start: String? = nil, switchTo: Bool, in root: URL, git: URL, trusted: Bool) async throws {
        try await GitWorktrees.validateBranchName(name, git: git)
        if switchTo {
            try await prepareCheckout(in: root, git: git, trusted: trusted)
            let result = try await GitRunner.change(["switch", "--no-guess", "-c", name] + (start.map { ["--end-of-options", $0] } ?? []),
                                                    in: root, git: git, trusted: trusted, timeout: .seconds(300))
            try GitRunner.check(result)
        } else {
            let result = try await GitRunner.change(["branch", "--end-of-options", name] + (start.map { [$0] } ?? []),
                                                    in: root, git: git, trusted: trusted, attributes: false, timeout: .seconds(60))
            try GitRunner.check(result)
        }
    }

    /// Checks out `branch` in this worktree. A remote-tracking branch (`origin/x`) gets a local
    /// branch `x` that tracks it (or the existing local `x` is checked out). Git refuses when
    /// uncommitted changes would be overwritten; nothing is forced.
    public static func switchTo(_ branch: Branch, in root: URL, git: URL, trusted: Bool) async throws {
        try await prepareCheckout(in: root, git: git, trusted: trusted)
        var arguments = ["switch", "--no-guess"]
        if branch.isRemote {
            let local = branch.localName
            if try await GitWorktrees.branchExists(local, in: root, git: git) {
                arguments += ["--end-of-options", local]
            } else {
                try await GitWorktrees.validateBranchName(local, git: git)
                arguments += ["--track", "-c", local, "--end-of-options", branch.name]
            }
        } else {
            arguments += ["--end-of-options", branch.name]
        }
        try GitRunner.check(try await GitRunner.change(arguments, in: root, git: git, trusted: trusted, timeout: .seconds(300)))
    }

    /// Deletes a local branch. Without `force`, Git refuses one whose commits are not merged;
    /// forcing is its own action with its own confirmation (ADR 0008 point 4).
    public static func delete(_ name: String, force: Bool, in root: URL, git: URL, trusted: Bool) async throws {
        let result = try await GitRunner.change(["branch", force ? "-D" : "-d", "--end-of-options", name],
                                                in: root, git: git, trusted: trusted, attributes: false, timeout: .seconds(60))
        try GitRunner.check(result)
    }

    public static func rename(_ name: String, to newName: String, in root: URL, git: URL, trusted: Bool) async throws {
        try await GitWorktrees.validateBranchName(newName, git: git)
        let result = try await GitRunner.change(["branch", "-m", "--end-of-options", name, newName],
                                                in: root, git: git, trusted: trusted, attributes: false, timeout: .seconds(60))
        try GitRunner.check(result)
    }

    /// Checking out writes files: filters of an untrusted repository's own config would run.
    static func prepareCheckout(in root: URL, git: URL, trusted: Bool) async throws {
        if let operation = GitOperation.detect(gitDirectory: try await GitRunner.gitDirectory(of: root, git: git)) {
            throw GitOperationFailure.operationInProgress(operation.name)
        }
        if !trusted {
            let filters = try await GitWorktrees.filterDrivers(in: root, git: git)
            try GitRunner.requireTrust(filters.map { "filter.\($0)" }, trusted: false)
        }
    }
}

// MARK: - Tags

public enum GitTags {
    /// Creates tag `name` at `commit` (a full hash): annotated with `message` when one is given,
    /// lightweight otherwise. An existing tag is never moved (no `--force`). Signing follows the
    /// user's configuration; signing programs that the repository's own config names need trust,
    /// as for a commit. Nothing is pushed.
    public static func create(_ name: String, at commit: String, message: String?, in root: URL, git: URL, trusted: Bool) async throws {
        try await validateName(name, git: git)
        if try await exists(name, in: root, git: git) { throw GitOperationFailure.tagExists(name) }
        // Git takes a short name as the tag before the branch: merging or rebasing by that name
        // would then use the tag.
        for kind in ["heads", "remotes"] where try await exists(name, in: root, git: git, under: "refs/\(kind)/") {
            throw GitOperationFailure.tagNamesABranch(name)
        }
        let message = message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        // Only an annotated tag can be signed.
        if !trusted, !message.isEmpty { try GitRunner.requireTrust(try await GitChanges.signingPrograms(in: root, git: git), trusted: false) }
        // A lightweight tag cannot be signed: with `tag.gpgSign` on, Git would want a message.
        let arguments = message.isEmpty
            ? ["-c", "tag.gpgSign=false", "tag", "--end-of-options", name, commit]
            : ["tag", "--annotate", "--cleanup=whitespace", "--message", message, "--end-of-options", name, commit]
        try GitRunner.check(try await GitRunner.change(arguments, in: root, git: git, trusted: trusted, attributes: false,
                                                       timeout: .seconds(120)))
    }

    /// Deletes a local tag (the commit stays). A copy already pushed stays on the remote.
    public static func delete(_ name: String, in root: URL, git: URL, trusted: Bool) async throws {
        try GitRunner.check(try await GitRunner.change(["tag", "--delete", "--end-of-options", name], in: root, git: git,
                                                       trusted: trusted, attributes: false, timeout: .seconds(60)))
    }

    /// Pushes tag `name` to `remote`, under the same name, as `GitRemote.push` pushes a branch:
    /// the repository's network and signing programs, and the hooks of a remote on this Mac,
    /// need trust. A tag the remote already has elsewhere is never replaced (no `--force`).
    public static func push(_ name: String, to remote: String, in root: URL, git: URL, trusted: Bool,
                            timeout: Duration = .seconds(300)) async throws {
        guard try await exists(name, in: root, git: git) else { throw GitOperationFailure.gitFailed("There is no tag “\(name)” here.") }
        guard try await GitRemote.remotes(in: root, git: git).contains(remote) else { throw GitOperationFailure.noRemote }
        var programs = try await GitRunner.networkPrograms(in: root, git: git)
        programs += try await GitRunner.programs(in: root, git: git, where: GitRunner.isSigning)
        for url in await GitRemote.pushURLs(of: remote, in: root, git: git) where GitRemote.isLocal(url) {
            programs.append("the hooks of \(url)")
        }
        try GitRunner.requireTrust(programs, trusted: trusted)
        let result = try await GitRunner.change(["push", "--no-recurse-submodules", "--no-follow-tags", "--end-of-options", remote, "refs/tags/\(name):refs/tags/\(name)"],
                                                in: root, git: git, trusted: trusted, attributes: false, network: true, timeout: timeout)
        if !result.succeeded, GitWorktrees.gitMessage(result).contains("[rejected]") {
            throw GitOperationFailure.gitFailed("“\(remote)” already has a tag “\(name)” that points at another commit, so the push was rejected. \(Branding.productName) never replaces a tag on a remote.")
        }
        try GitRunner.check(result)
    }

    /// Tag names in a commit's decorations (`GitHistory.Commit.refs`: `tag: v1`).
    public static func names(in refs: [String]) -> [String] {
        refs.compactMap { $0.hasPrefix("tag: ") ? String($0.dropFirst(5)) : nil }
    }

    static func validateName(_ name: String, git: URL) async throws {
        guard !name.isEmpty, !name.hasPrefix("-"), !name.contains("\0") else { throw GitOperationFailure.invalidTagName(name) }
        let result = try await ProcessRunner.run(executable: git, arguments: ["check-ref-format", "refs/tags/\(name)"], timeout: .seconds(20))
        guard result.succeeded else { throw GitOperationFailure.invalidTagName(name) }
    }

    static func exists(_ name: String, in root: URL, git: URL, under prefix: String = "refs/tags/") async throws -> Bool {
        let result = try await ProcessRunner.run(
            executable: git,
            arguments: GitStatus.safetyArguments + ["-C", root.path, "rev-parse", "--verify", "--quiet", "--end-of-options", prefix + name],
            timeout: .seconds(20))
        return result.succeeded
    }
}

// MARK: - Remotes

public enum GitRemote {
    public enum PullMode: String, Sendable, CaseIterable {
        /// Only when the branch can simply move forward; nothing else is written.
        case fastForwardOnly
        /// Merge the upstream's commits (a merge commit when both have new commits).
        case merge
        /// Replay the branch's own commits on top of the upstream's.
        case rebase
    }

    public static func remotes(in root: URL, git: URL) async throws -> [String] {
        try await GitRunner.read(["remote"], in: root, git: git).split(separator: "\n").map(String.init)
    }

    /// `git fetch --all`: remote-tracking branches are updated; nothing in the worktree changes.
    public static func fetch(in root: URL, git: URL, trusted: Bool, timeout: Duration = .seconds(300)) async throws {
        try GitRunner.requireTrust(try await GitRunner.networkPrograms(in: root, git: git), trusted: trusted)
        guard !(try await remotes(in: root, git: git)).isEmpty else { throw GitOperationFailure.noRemote }
        let result = try await GitRunner.change(["fetch", "--all", "--no-recurse-submodules", "--no-write-fetch-head"],
                                                in: root, git: git, trusted: trusted, attributes: false, network: true, timeout: timeout)
        try GitRunner.check(result)
    }

    /// Brings the upstream's commits into the current branch.
    public static func pull(_ mode: PullMode, in root: URL, git: URL, trusted: Bool, timeout: Duration = .seconds(600)) async throws -> GitIntegrationOutcome {
        var programs = try await GitRunner.networkPrograms(in: root, git: git)
        programs += try await GitRunner.contentPrograms(in: root, git: git)
        try GitRunner.requireTrust(programs, trusted: trusted)
        try await GitRunner.requireClean(root, git: git)
        let branch = try await GitRunner.read(["symbolic-ref", "--short", "-q", "HEAD"], in: root, git: git).trimmingCharacters(in: .whitespacesAndNewlines)
        let upstream = try? await GitRunner.read(["rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{upstream}"], in: root, git: git)
        guard let upstream, !upstream.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw GitOperationFailure.noUpstream(branch) }
        let before = try await GitRunner.head(of: root, git: git)?.hash
        let flag = switch mode {
        case .fastForwardOnly: "--ff-only"
        case .merge: "--no-rebase"
        case .rebase: "--rebase"
        }
        let result = try await GitRunner.change(["pull", flag, "--no-edit", "--no-recurse-submodules", "--no-autostash"],
                                                in: root, git: git, trusted: trusted, network: true, timeout: timeout)
        if !result.succeeded, mode == .fastForwardOnly, GitWorktrees.gitMessage(result).lowercased().contains("fast-forward") {
            throw GitOperationFailure.gitFailed("The branch and its upstream both have new commits, so it cannot simply move forward. Pull with a merge or a rebase instead.")
        }
        return try await GitRunner.outcome(of: result, in: root, git: git, before: before)
    }

    /// Pushes the current branch to its upstream (or its push remote), or publishes it to
    /// `remote` (setting the upstream) when it has none. One branch, named on the command line,
    /// never forced: the remote's own push refspecs and `mirror` setting play no part (with
    /// `mirror` set Git refuses), and a rejected push is reported as it is. A repository on this
    /// Mac receiving the push runs its own hooks (Git does not pass `core.hooksPath` on to it), so
    /// pushing there needs trust.
    public static func push(in root: URL, publishingTo remote: String? = nil, git: URL, trusted: Bool,
                            timeout: Duration = .seconds(300)) async throws {
        var programs = try await GitRunner.networkPrograms(in: root, git: git)
        programs += try await GitRunner.programs(in: root, git: git, where: GitRunner.isSigning)
        let branch = try await GitRunner.read(["symbolic-ref", "--short", "-q", "HEAD"], in: root, git: git).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !branch.isEmpty else { throw GitOperationFailure.gitFailed("No branch is checked out (detached HEAD); there is nothing to push to.") }
        let target = if let remote { (remote: remote, ref: "refs/heads/\(branch)") } else { try await pushTarget(of: branch, in: root, git: git) }
        for url in await pushURLs(of: target.remote, in: root, git: git) where isLocal(url) {
            programs.append("the hooks of \(url)")
        }
        try GitRunner.requireTrust(programs, trusted: trusted)
        // Only the branch: `push.followTags` would also send local tags it reaches.
        var arguments = ["push", "--no-recurse-submodules", "--no-follow-tags"]
        if remote != nil { arguments.append("--set-upstream") }
        arguments += ["--end-of-options", target.remote, "refs/heads/\(branch):\(target.ref)"]
        let result = try await GitRunner.change(arguments, in: root, git: git, trusted: trusted, attributes: false, network: true, timeout: timeout)
        if !result.succeeded, GitWorktrees.gitMessage(result).contains("[rejected]") {
            throw GitOperationFailure.gitFailed("The remote has commits this branch does not have, so the push was rejected. Pull first, then push again. (\(Branding.productName) never force-pushes.)")
        }
        try GitRunner.check(result)
    }

    /// Where `git push` would send `branch`, as Git's `push.default` decides (default `simple`),
    /// so the push can name it: to a push remote (`branch.<name>.pushRemote`,
    /// `remote.pushDefault`) that is not the upstream's, a branch of the same name; else to the
    /// upstream, with `simple` only when its branch has the same name. With no upstream (and no
    /// push remote) the branch is first published.
    static func pushTarget(of branch: String, in root: URL, git: URL) async throws -> (remote: String, ref: String) {
        func value(_ key: String) async -> String? {
            let text = try? await GitRunner.read(["config", "--get", key], in: root, git: git).trimmingCharacters(in: .whitespacesAndNewlines)
            return text?.isEmpty == false ? text : nil
        }
        let mode = await value("push.default")?.lowercased() ?? "simple"
        if mode == "nothing" {
            throw GitOperationFailure.gitFailed("Git's push.default is “nothing”, so a push has to name what to push; push in a terminal.")
        }
        let upstreamRemote = await value("branch.\(branch).remote")
        var pushRemote = await value("branch.\(branch).pushRemote")
        if pushRemote == nil { pushRemote = await value("remote.pushDefault") }
        let ownName = "refs/heads/\(branch)"
        if let pushRemote, pushRemote != upstreamRemote, pushRemote != "." {
            guard mode != "upstream", mode != "tracking" else {
                throw GitOperationFailure.gitFailed("This branch pushes to “\(pushRemote)”, which is not its upstream's remote, and Git's push.default is “upstream”; push in a terminal.")
            }
            return (pushRemote, ownName)
        }
        guard let upstreamRemote, upstreamRemote != ".", let merge = await value("branch.\(branch).merge"), merge.hasPrefix("refs/heads/") else {
            throw GitOperationFailure.noUpstream(branch)
        }
        switch mode {
        case "upstream", "tracking":
            return (upstreamRemote, merge)
        case "simple":
            guard merge == ownName else {
                let upstream = String(merge.dropFirst("refs/heads/".count))
                throw GitOperationFailure.gitFailed("The branch's upstream is “\(upstreamRemote)/\(upstream)”, a branch with another name, so Git (push.default “simple”) does not push there. Publish “\(branch)” under its own name, or push in a terminal.")
            }
            return (upstreamRemote, merge)
        case "current":
            return (upstreamRemote, ownName)
        case "matching":
            // Git pushes only to a branch of the same name that the remote has already.
            guard merge == ownName else {
                throw GitOperationFailure.gitFailed("Git's push.default is “matching” and the upstream has another name; push in a terminal.")
            }
            return (upstreamRemote, ownName)
        default:
            throw GitOperationFailure.gitFailed("Git's push.default “\(mode)” is not one Git knows; push in a terminal.")
        }
    }

    /// Every URL a push to `remote` goes to (a remote may have several; `insteadOf` rewriting
    /// applied); the name itself when it is not a configured remote but a URL or path.
    static func pushURLs(of remote: String, in root: URL, git: URL) async -> [String] {
        let urls = (try? await GitRunner.read(["remote", "get-url", "--push", "--all", remote], in: root, git: git))?
            .split(separator: "\n").map(String.init).filter { !$0.isEmpty } ?? []
        return urls.isEmpty ? [remote] : urls
    }

    /// Whether Git reaches `url` as a repository on this Mac: a `file://` URL, or a path (no
    /// `scheme://` or `helper::` prefix, and no `host:` before the first slash), as Git decides.
    static func isLocal(_ url: String) -> Bool {
        if let range = url.range(of: "^[A-Za-z][A-Za-z0-9+.-]*(://|::)", options: .regularExpression) {
            return url[range].lowercased() == "file://"
        }
        guard let colon = url.firstIndex(of: ":") else { return true }
        if let slash = url.firstIndex(of: "/"), slash < colon { return true }
        return false
    }
}

// MARK: - Stashes

public enum GitStash {
    public struct Entry: Sendable, Equatable, Identifiable, Hashable {
        /// 0 for `stash@{0}`, the newest.
        public var index: Int
        /// The stash's commit: positions shift when a stash is added or dropped elsewhere.
        public var hash: String
        public var message: String
        public var date: Date?
        public var id: String { hash }
        public var ref: String { "stash@{\(index)}" }
    }

    public static func list(in root: URL, git: URL) async throws -> [Entry] {
        let output = try await GitRunner.read(["stash", "list", "--no-show-signature", "--format=%gd%x1f%H%x1f%ct%x1f%gs"], in: root, git: git)
        return output.split(separator: "\n").compactMap { line in
            let fields = line.components(separatedBy: "\u{1F}")
            guard fields.count >= 4, fields[0].hasPrefix("stash@{"), fields[0].hasSuffix("}"),
                  let index = Int(fields[0].dropFirst(7).dropLast()), !fields[1].isEmpty else { return nil }
            return Entry(index: index, hash: fields[1], message: fields[3...].joined(separator: "\u{1F}"),
                         date: TimeInterval(fields[2]).map { Date(timeIntervalSince1970: $0) })
        }
    }

    /// Fails unless `entry.ref` is still the stash that was listed (a stash made or dropped in a
    /// terminal since then moves the others).
    static func verify(_ entry: Entry, in root: URL, git: URL) async throws {
        let current = try? await GitRunner.read(["rev-parse", "--verify", "--quiet", "--end-of-options", entry.ref], in: root, git: git)
        guard current?.trimmingCharacters(in: .whitespacesAndNewlines) == entry.hash else {
            throw GitOperationFailure.gitFailed("The stashes changed since they were listed; look at them again.")
        }
    }

    /// Puts the worktree's uncommitted changes (and untracked files, with `includeUntracked`)
    /// aside; the worktree is left as committed.
    public static func push(message: String?, includeUntracked: Bool, in root: URL, git: URL, trusted: Bool) async throws {
        if !trusted {
            let filters = try await GitWorktrees.filterDrivers(in: root, git: git)
            try GitRunner.requireTrust(filters.map { "filter.\($0)" }, trusted: false)
        }
        let status = try await GitRunner.status(["--porcelain=v1", "-z", includeUntracked ? "--untracked-files=all" : "--untracked-files=no"],
                                                in: root, git: git)
        guard !GitChanges.parse(status, root: root).isEmpty else { throw GitOperationFailure.nothingToStash }
        var arguments = ["stash", "push", "--quiet"]
        if includeUntracked { arguments.append("--include-untracked") }
        if let message = message?.trimmingCharacters(in: .whitespacesAndNewlines), !message.isEmpty { arguments += ["-m", message] }
        try GitRunner.check(try await GitRunner.change(arguments, in: root, git: git, trusted: trusted, timeout: .seconds(300)))
    }

    /// Applies a stash to the worktree (`pop` also drops it once it applied cleanly; after a
    /// conflict Git keeps it). Conflicts are left in the files to resolve.
    public static func apply(_ entry: Entry, pop: Bool, in root: URL, git: URL, trusted: Bool) async throws -> GitIntegrationOutcome {
        try GitRunner.requireTrust(try await GitRunner.contentPrograms(in: root, git: git), trusted: trusted)
        try await verify(entry, in: root, git: git)
        // Applying names the stash by its commit; popping has to name its place (just verified).
        let result = try await GitRunner.change(["stash", pop ? "pop" : "apply", "--quiet", "--end-of-options", pop ? entry.ref : entry.hash],
                                                in: root, git: git, trusted: trusted, timeout: .seconds(300))
        if result.succeeded { return .done(hash: entry.ref, summary: entry.message) }
        let conflicted = try await GitRunner.conflicts(in: root, git: git)
        if !conflicted.isEmpty { return .conflicts(conflicted) }
        try GitRunner.check(result)
        return .unchanged
    }

    /// Deletes a stash: its own action, confirmed by the user (the changes in it are gone).
    public static func drop(_ entry: Entry, in root: URL, git: URL, trusted: Bool) async throws {
        try await verify(entry, in: root, git: git)
        try GitRunner.check(try await GitRunner.change(["stash", "drop", "--quiet", "--end-of-options", entry.ref],
                                                       in: root, git: git, trusted: trusted, attributes: false, timeout: .seconds(60)))
    }

    /// The files a stash changes, relative to the repository.
    public static func files(of entry: Entry, in root: URL, git: URL) async throws -> [GitHistory.FileChange] {
        let output = try await GitRunner.read(["stash", "show", "--name-status", "-z", "--include-untracked", "--no-ext-diff", "--end-of-options", entry.hash],
                                              in: root, git: git)
        return GitHistory.parseNameStatus(output)
    }
}

// MARK: - History

public enum GitHistory {
    public struct Commit: Sendable, Equatable, Identifiable, Hashable {
        public var hash: String
        public var parents: [String]
        public var author: String
        public var date: Date
        public var subject: String
        /// Branch and tag names pointing at it (`HEAD -> main, origin/main, tag: v1`).
        public var refs: [String]
        /// For a file's history: the file's path in this commit (relative; it may have been renamed).
        public var path: String?
        public var id: String { hash }
        public var shortHash: String { String(hash.prefix(7)) }
        public var isMerge: Bool { parents.count > 1 }
    }

    public struct FileChange: Sendable, Equatable, Hashable, Identifiable {
        /// A, M, D, R, C or T.
        public var status: Character
        /// Relative to the repository.
        public var path: String
        public var originalPath: String?
        public var id: String { path }
    }

    static let format = "%H%x1f%P%x1f%an%x1f%ct%x1f%s%x1f%D%x1e"

    /// Commits reachable from HEAD (or `revision`), newest first. With `file` (absolute), only
    /// the commits that changed it, following renames.
    public static func log(in root: URL, file: URL? = nil, revision: String? = nil, limit: Int = 200, skip: Int = 0,
                           git: URL) async throws -> [Commit] {
        var arguments = ["log", "--no-show-signature", "--no-color", "--decorate=short", "--format=\(format)", "-n", "\(limit)", "--skip=\(skip)"]
        if file != nil { arguments += ["--follow", "--name-only"] }
        if let revision { arguments += ["--end-of-options", revision] }
        if let file { arguments += ["--", GitChanges.relative([file.standardizedFileURL.path], to: root)[0]] }
        let output: String
        do {
            // Paths as they are (--name-only has no -z): Git would quote a name that is not ASCII.
            output = try await GitRunner.read(["-c", "core.quotePath=false", "--literal-pathspecs"] + arguments, in: root, git: git)
        } catch GitOperationFailure.gitFailed(let message) where message.contains("does not have any commits") {
            return []
        }
        return parseLog(output, withPaths: file != nil)
    }

    static func parseLog(_ output: String, withPaths: Bool) -> [Commit] {
        var commits: [Commit] = []
        for record in output.components(separatedBy: "\u{1E}") {
            // With --name-only the file name follows the record, before the next one.
            var text = Substring(record)
            if withPaths, let last = commits.indices.last {
                let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
                var consumed = 0
                for line in lines {
                    if line.isEmpty { consumed += 1; continue }
                    if line.contains("\u{1F}") { break }
                    if commits[last].path == nil { commits[last].path = String(line) }
                    consumed += 1
                }
                text = Substring(lines.dropFirst(consumed).joined(separator: "\n"))
            }
            let trimmed = text.drop { $0 == "\n" }
            let fields = trimmed.components(separatedBy: "\u{1F}")
            guard fields.count >= 6, fields[0].count >= 40 else { continue }
            commits.append(Commit(
                hash: fields[0],
                parents: fields[1].split(separator: " ").map(String.init),
                author: fields[2],
                date: Date(timeIntervalSince1970: TimeInterval(fields[3]) ?? 0),
                subject: fields[4],
                refs: fields[5].components(separatedBy: ", ").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }))
        }
        return commits
    }

    /// The files a commit changed (against its first parent; everything for the first commit).
    public static func files(of commit: Commit, in root: URL, git: URL) async throws -> [FileChange] {
        let output = try await GitRunner.read(["show", "--no-show-signature", "--no-ext-diff", "--no-textconv", "--format=", "--name-status", "-z", "-M",
                                               "--diff-merges=first-parent", "--end-of-options", commit.hash], in: root, git: git)
        return parseNameStatus(output)
    }

    static func parseNameStatus(_ output: String) -> [FileChange] {
        var fields = output.split(separator: "\0", omittingEmptySubsequences: true).map(String.init)[...]
        var changes: [FileChange] = []
        while let code = fields.popFirst() {
            guard let status = code.trimmingCharacters(in: .whitespacesAndNewlines).first else { continue }
            if status == "R" || status == "C" {
                guard let old = fields.popFirst(), let new = fields.popFirst() else { break }
                changes.append(FileChange(status: status, path: new, originalPath: old))
            } else {
                guard let path = fields.popFirst() else { break }
                changes.append(FileChange(status: status, path: path))
            }
        }
        return changes
    }

    /// A file's text in a commit (`path` relative to the repository), nil when it is not there
    /// or not text. Read as stored: no filters, no textconv.
    public static func text(of path: String, at revision: String, in root: URL, git: URL) async throws -> String? {
        let result = try await ProcessRunner.run(
            executable: git, arguments: GitStatus.safetyArguments + ["-C", root.path, "cat-file", "blob", "\(revision):\(path)"],
            timeout: .seconds(30))
        guard result.succeeded else { return nil }
        return try? TextFileCodec.decode(result.stdout).text
    }

    /// The change a commit made to one file: its text before (first parent) and after.
    public static func change(of file: FileChange, in commit: Commit, root: URL, git: URL) async throws -> (before: String, after: String) {
        let before = file.status == "A" || commit.parents.isEmpty
            ? "" : try await text(of: file.originalPath ?? file.path, at: commit.parents[0], in: root, git: git) ?? ""
        let after = file.status == "D" ? "" : try await text(of: file.path, at: commit.hash, in: root, git: git) ?? ""
        return (before, after)
    }
}

// MARK: - Cherry-pick, rebase, and operations in progress

public enum GitIntegration {
    /// Applies `commit`'s change on top of the branch checked out in `worktree`, as a new commit.
    /// A commit whose change is already there is dropped (nothing changes).
    public static func cherryPick(_ commit: GitHistory.Commit, into worktree: URL, git: URL, trusted: Bool) async throws -> GitIntegrationOutcome {
        if commit.isMerge { throw GitOperationFailure.mergeCommit(commit.shortHash) }
        try GitRunner.requireTrust(try await GitRunner.contentPrograms(in: worktree, git: git), trusted: trusted)
        try await GitRunner.requireClean(worktree, git: git)
        let before = try await GitRunner.head(of: worktree, git: git)?.hash
        let result = try await GitRunner.change(["cherry-pick", "--empty=drop", "--end-of-options", commit.hash],
                                                in: worktree, git: git, trusted: trusted, timeout: .seconds(600))
        return try await GitRunner.outcome(of: result, in: worktree, git: git, before: before)
    }

    /// What rebasing the branch in `worktree` onto `onto` would replay.
    public struct RebasePreview: Sendable, Equatable {
        /// Commits of the branch that `onto` does not have.
        public var commitCount: Int
        /// Of those, how many are already on a remote: after the rebase they differ from the
        /// remote's, and publishing them would need a force push, which the app never does.
        public var publishedCount: Int
        /// `onto` has nothing new for the branch: the rebase would change nothing.
        public var isUpToDate: Bool
        /// Merge commits among the branch's own (the rebase is refused when there are any).
        public var mergeCount = 0
    }

    public static func rebasePreview(of worktree: URL, onto: String, git: URL) async throws -> RebasePreview {
        try await GitRunner.requireBranch(onto, in: worktree, git: git)
        let count = Int(try await GitRunner.read(["rev-list", "--count", "--end-of-options", "\(onto)..HEAD"], in: worktree, git: git)
            .trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        let unpublished = Int(try await GitRunner.read(["rev-list", "--count", "--not", "--remotes", "--not", "--end-of-options", "\(onto)..HEAD"], in: worktree, git: git)
            .trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        let behind = Int(try await GitRunner.read(["rev-list", "--count", "--end-of-options", "HEAD..\(onto)"], in: worktree, git: git)
            .trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        let merges = Int(try await GitRunner.read(["rev-list", "--count", "--merges", "--end-of-options", "\(onto)..HEAD"], in: worktree, git: git)
            .trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        return RebasePreview(commitCount: count, publishedCount: max(0, count - unpublished), isUpToDate: behind == 0, mergeCount: merges)
    }

    /// Replays the branch's own commits, one by one, on top of `onto` (a branch name). Refused
    /// when they include merges (they would be flattened).
    public static func rebase(_ worktree: URL, onto: String, git: URL, trusted: Bool) async throws -> GitIntegrationOutcome {
        try GitRunner.requireTrust(try await GitRunner.contentPrograms(in: worktree, git: git), trusted: trusted)
        try await GitRunner.requireClean(worktree, git: git)
        let merges = try await rebasePreview(of: worktree, onto: onto, git: git).mergeCount
        if merges > 0 { throw GitOperationFailure.branchHasMerges(merges) }
        let before = try await GitRunner.head(of: worktree, git: git)?.hash
        let result = try await GitRunner.change(["rebase", "--no-autostash", "--end-of-options", onto],
                                                in: worktree, git: git, trusted: trusted, timeout: .seconds(900))
        return try await GitRunner.outcome(of: result, in: worktree, git: git, before: before)
    }

    public enum Step: String, Sendable { case `continue`, skip, abort }

    /// What continuing or skipping the operation in progress would run because of its own files in
    /// the Git directory (which a downloaded folder can bring): `exec` lines in a rebase's or a
    /// sequence's to-do list, and a merge strategy that is not built in (Git runs
    /// `git-merge-<name>`, which may even be a path). To-do lines are matched on bytes as Git
    /// parses them; the strategy in `sequencer/opts` is read by Git's own config parser (with
    /// includes, in case), and an options file it cannot read counts as a program.
    static func plannedPrograms(in gitDirectory: URL, git: URL) async -> [String] {
        var found: [String] = []
        for path in ["rebase-merge/git-rebase-todo", "sequencer/todo"] {
            guard let data = try? Data(contentsOf: gitDirectory.appendingPathComponent(path)) else { continue }
            for line in data.split(separator: 10, omittingEmptySubsequences: true) where isExecLine(Array(line)) {
                found.append("\(String(decoding: line, as: UTF8.self).trimmingCharacters(in: .whitespaces).prefix(80)) (\(path))")
            }
        }
        let builtIn: Set<String> = ["ort", "recursive", "resolve", "octopus", "ours", "subtree"]
        var strategies: [String] = []
        if let data = try? Data(contentsOf: gitDirectory.appendingPathComponent("rebase-merge/strategy")) {
            strategies.append(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines))
        }
        // A signing key the operation keeps for its commits (ADR 0008 point 13): the user's own
        // gpg or ssh-keygen would sign with a key the folder chose.
        for path in ["rebase-merge/gpg_sign_opt", "rebase-apply/gpg_sign_opt"] {
            guard let data = try? Data(contentsOf: gitDirectory.appendingPathComponent(path)) else { continue }
            if !String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                found.append("signing with the key in \(path)")
            }
        }
        let opts = gitDirectory.appendingPathComponent("sequencer/opts")
        if FileManager.default.fileExists(atPath: opts.path) {
            func values(_ key: String) async -> [String]? {
                let result = try? await ProcessRunner.run(
                    executable: git, arguments: GitStatus.safetyArguments + ["-C", gitDirectory.path, "config", "-f", opts.path, "--includes",
                                                             "--get-all", key],
                    timeout: .seconds(20))
                guard let result, result.exitCode == 0 || (result.exitCode == 1 && result.stdout.isEmpty) else { return nil }
                return result.stdoutText.split(separator: "\n").map(String.init)
            }
            if let strategy = await values("options.strategy"), let signing = await values("options.gpg-sign") {
                strategies += strategy
                if signing.contains(where: { !$0.isEmpty }) { found.append("signing with the key in sequencer/opts") }
            } else {
                found.append("sequencer/opts, which Git's config parser could not read")
            }
        }
        for strategy in strategies where !strategy.isEmpty && !builtIn.contains(strategy) {
            found.append("merge strategy \(strategy) (git-merge-\(strategy))")
        }
        return found
    }

    /// Git's to-do parsing (`is_command`): spaces and tabs, then `exec` or `x`, then a space, a
    /// tab, CR, LF or the end of the line.
    static func isExecLine(_ bytes: [UInt8]) -> Bool {
        var rest = bytes.drop { $0 == 0x20 || $0 == 0x09 }
        for word in [Array("exec".utf8), Array("x".utf8)] where rest.starts(with: word) {
            rest = rest.dropFirst(word.count)
            guard let next = rest.first else { return true }
            if [0x20, 0x09, 0x0D, 0x0A].contains(next) { return true }
            rest = bytes.drop { $0 == 0x20 || $0 == 0x09 }
        }
        return false
    }

    /// Continues, skips or aborts the cherry-pick, revert or rebase in progress (a merge is
    /// continued by committing, and aborted with `GitMerge.abort`). Aborting goes back to where
    /// the operation started; the user confirms it first.
    public static func step(_ step: Step, in worktree: URL, git: URL, trusted: Bool) async throws -> GitIntegrationOutcome {
        let gitDirectory = try await GitRunner.gitDirectory(of: worktree, git: git)
        guard let operation = GitOperation.detect(gitDirectory: gitDirectory) else { return .unchanged }
        // The operation's own files came with the folder too: what they would run waits for trust.
        if step != .abort, !trusted { try GitRunner.requireTrust(await plannedPrograms(in: gitDirectory, git: git), trusted: trusted) }
        if case .merge = operation {
            guard step == .abort else { throw GitOperationFailure.gitFailed("Commit to finish the merge.") }
            try await GitMerge.abort(in: worktree, git: git, trusted: trusted)
            return .unchanged
        }
        // Every step writes files (skipping and aborting too), so filters and merge drivers would run.
        try GitRunner.requireTrust(try await GitRunner.contentPrograms(in: worktree, git: git), trusted: trusted)
        if step == .continue {
            let status = try await GitRunner.status(["--porcelain=v1", "-z", "--untracked-files=no"], in: worktree, git: git)
            if GitChanges.parse(status, root: worktree).contains(where: \.isConflicted) { throw GitOperationFailure.unmergedFiles }
        }
        let before = try await GitRunner.head(of: worktree, git: git)?.hash
        let result = try await GitRunner.change([operation.name, "--\(step.rawValue)"], in: worktree, git: git, trusted: trusted, timeout: .seconds(900))
        if step == .abort {
            try GitRunner.check(result)
            return .unchanged
        }
        return try await GitRunner.outcome(of: result, in: worktree, git: git, before: before)
    }
}
