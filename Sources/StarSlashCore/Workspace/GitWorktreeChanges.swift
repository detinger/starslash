import Foundation

/// Creating and removing worktrees (docs/specs/WORKTREE-PLAN.md stage 1b) under ADR 0008: only on
/// an explicit user action; argument arrays with `--` before paths and `--end-of-options` before
/// refs; the repository's hooks off unless it is trusted; never `--force`, never `prune`, never a
/// branch deleted with its worktree. Everything is checked first and refused with a reason
/// (`GitWorktrees.ChangeError`) rather than left for Git to half-do.
///
/// What the app knows and Git does not (unsaved buffers, running terminals) is checked by the
/// caller before `remove`.
extension GitWorktrees {
    public enum BranchChoice: Sendable, Equatable {
        /// A new branch `name` starting at `base` (any commit-ish: a branch, tag, remote branch, hash).
        case new(name: String, base: String)
        /// An existing local branch that no worktree has checked out.
        case existing(String)
        /// No branch: HEAD detached at `base`.
        case detached(base: String)
    }

    public enum ChangeError: Error, Equatable, LocalizedError {
        case inICloudDrive(URL)
        case notARepository(URL)
        case destinationExists(URL)
        case destinationInsideWorktree(URL)
        case invalidBranchName(String)
        case branchExists(String)
        case noSuchBranch(String)
        case branchCheckedOut(String, at: URL)
        case unknownBase(String)
        /// The repository's own config defines these filter programs, which a checkout would run.
        case filtersNeedTrust([String])
        case notAWorktree(URL)
        case isMainWorktree
        case locked(reason: String)
        case folderMissing(URL)
        /// Modified, staged or untracked paths (Git's porcelain paths, at most a few).
        case hasChanges([String])
        /// Ignored files and folders `worktree remove` would delete (at most a few).
        case hasIgnoredFiles([String])
        /// Commits only the detached HEAD reaches, lost once the worktree is gone.
        case unreachableCommits(Int)
        case gitFailed(String)

        public var errorDescription: String? {
            switch self {
            case .inICloudDrive(let url):
                return "\(url.path) is in iCloud Drive. Repositories and worktrees are not kept there; move the repository to a local folder."
            case .notARepository(let url): return "\(url.path) is not in a Git repository."
            case .destinationExists(let url): return "\(url.path) already exists."
            case .destinationInsideWorktree(let url):
                return "\(url.path) is inside a worktree of this repository; choose a folder outside it."
            case .invalidBranchName(let name): return "“\(name)” is not a valid branch name."
            case .branchExists(let name): return "A branch named “\(name)” already exists."
            case .noSuchBranch(let name): return "There is no local branch named “\(name)”."
            case .branchCheckedOut(let name, let url): return "“\(name)” is already checked out in \(url.path)."
            case .unknownBase(let base): return "“\(base)” is not a commit, branch or tag of this repository."
            case .filtersNeedTrust(let names):
                return "This repository's config defines filter programs (\(names.joined(separator: ", "))) that a checkout would run. Trust the repository first."
            case .notAWorktree(let url): return "\(url.path) is not a worktree of this repository."
            case .isMainWorktree: return "The main worktree cannot be removed."
            case .locked(let reason):
                return reason.isEmpty ? "The worktree is locked." : "The worktree is locked: \(reason)."
            case .folderMissing(let url):
                return "\(url.path) no longer exists. Git still lists it until its records are pruned, which is a separate action."
            case .hasChanges(let paths):
                return "The worktree has changes that are not committed: \(paths.joined(separator: ", "))."
            case .hasIgnoredFiles(let paths):
                return "Removing the worktree also deletes its ignored files: \(paths.joined(separator: ", "))."
            case .unreachableCommits(let count):
                return "The worktree's detached HEAD has \(count) commit\(count == 1 ? "" : "s") on no branch or tag; they would be lost."
            case .gitFailed(let message): return message.isEmpty ? "Git failed." : message
            }
        }
    }

    /// Creates a worktree at `destination` (which must not exist) and returns it as Git lists it.
    /// `repository` is any folder in the repository. Upstream tracking is not set up: the new branch
    /// starts at the base's commit, resolved before anything is written.
    @discardableResult
    public static func add(
        in repository: URL,
        at destination: URL,
        branch: BranchChoice,
        git: URL,
        trusted: Bool = false,
        timeout: Duration = .seconds(300)
    ) async throws -> Worktree {
        let destination = destination.standardizedFileURL
        guard !destination.path.contains("\0") else { throw ChangeError.gitFailed("The folder name contains a NUL character.") }
        for location in [repository, destination] where isInICloudDrive(location) {
            throw ChangeError.inICloudDrive(location)
        }
        if pathExists(destination.path) { throw ChangeError.destinationExists(destination) }
        guard let worktrees = try await list(in: repository, git: git) else {
            throw ChangeError.notARepository(repository)
        }
        // Inside another worktree it would show up there as untracked files.
        let canonicalDestination = canonicalLocation(destination)
        for worktree in worktrees {
            let root = canonicalPath(worktree.url.path) ?? worktree.url.path
            if canonicalDestination == root || canonicalDestination.hasPrefix(root.hasSuffix("/") ? root : root + "/") {
                throw ChangeError.destinationInsideWorktree(destination)
            }
        }

        var arguments = ["worktree", "add"]
        let startPoint: String
        switch branch {
        case .new(let name, let base):
            try await validateBranchName(name, git: git)
            if try await branchExists(name, in: repository, git: git) { throw ChangeError.branchExists(name) }
            startPoint = try await resolveCommit(base, in: repository, git: git)
            arguments += ["-b", name]
        case .existing(let name):
            try await validateBranchName(name, git: git)
            guard try await branchExists(name, in: repository, git: git) else { throw ChangeError.noSuchBranch(name) }
            if let holder = worktrees.first(where: { $0.branch == name }) {
                throw ChangeError.branchCheckedOut(name, at: holder.url)
            }
            startPoint = name
        case .detached(let base):
            startPoint = try await resolveCommit(base, in: repository, git: git)
            arguments += ["--detach"]
        }
        if let config = try await GitRepositoryConfig.requireNoHooks(in: repository, git: git, trusted: trusted) {
            let filters = config.drivers("filter")
            if !filters.isEmpty { throw ChangeError.filtersNeedTrust(filters) }
        }

        // No --attr-source here: checkout must honour .gitattributes (ADR 0008, point 2).
        let result = try await ProcessRunner.run(
            executable: git,
            arguments: changeArguments(trusted: trusted) + ["-C", repository.path] + arguments
                + ["--", destination.path, startPoint],
            timeout: timeout)
        guard result.succeeded else { throw ChangeError.gitFailed(gitMessage(result)) }

        let after = try await list(in: repository, git: git) ?? []
        let created = canonicalPath(destination.path) ?? destination.path
        guard let worktree = after.first(where: { (canonicalPath($0.url.path) ?? $0.url.path) == created }) else {
            throw ChangeError.gitFailed("Git reported success, but the new worktree is not listed.")
        }
        return worktree
    }

    /// Removes the linked worktree at `folder` (its folder and Git's record of it). The branch is
    /// kept. Refused when the worktree is the main one, locked, gone, has uncommitted or untracked
    /// files, holds commits only its detached HEAD reaches, or has ignored files and
    /// `deletingIgnoredFiles` is false (Git deletes those without `--force`).
    public static func remove(
        _ folder: URL,
        from repository: URL,
        git: URL,
        trusted: Bool = false,
        deletingIgnoredFiles: Bool = false,
        timeout: Duration = .seconds(120)
    ) async throws {
        if isInICloudDrive(repository) { throw ChangeError.inICloudDrive(repository) }
        guard let worktrees = try await list(in: repository, git: git) else {
            throw ChangeError.notARepository(repository)
        }
        let target = canonicalLocation(folder.standardizedFileURL)
        guard let worktree = worktrees.first(where: { (canonicalPath($0.url.path) ?? $0.url.path) == target }) else {
            throw ChangeError.notAWorktree(folder)
        }
        if worktree.isMain || worktree.isBare { throw ChangeError.isMainWorktree }
        if let reason = worktree.lockReason { throw ChangeError.locked(reason: reason) }
        if worktree.isPrunable || !pathExists(worktree.url.path) { throw ChangeError.folderMissing(worktree.url) }

        // Filters off (status compares files with the index); submodules are looked into, since
        // their files go with the folder.
        try await GitRepositoryConfig.requireNoHooks(in: repository, git: git, trusted: trusted)
        let environment = try await GitRepositoryConfig.environmentWithoutFilters(in: worktree.url, git: git)
        let status = try await ProcessRunner.run(
            executable: git,
            arguments: GitStatus.safetyArguments + ["-C", worktree.url.path, "status", "--porcelain=v1", "-z",
                                                    "--ignored", "--untracked-files=normal", "--ignore-submodules=none"],
            environment: environment, timeout: timeout)
        guard status.succeeded else { throw ChangeError.gitFailed(gitMessage(status)) }
        let (changed, ignored) = parseStatus(status.stdoutText)
        if !changed.isEmpty { throw ChangeError.hasChanges(Array(changed.prefix(5))) }
        if !ignored.isEmpty, !deletingIgnoredFiles { throw ChangeError.hasIgnoredFiles(Array(ignored.prefix(5))) }

        if worktree.isDetached, let head = worktree.head {
            let count = try await ProcessRunner.run(
                executable: git,
                arguments: GitStatus.safetyArguments + ["-C", repository.path, "rev-list", "--count", head,
                                                        "--not", "--branches", "--tags", "--remotes"],
                timeout: timeout)
            guard count.succeeded, let number = Int(count.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                throw ChangeError.gitFailed(gitMessage(count))
            }
            if number > 0 { throw ChangeError.unreachableCommits(number) }
        }

        // Nothing is checked out, so 0007's --attr-source stays (Git's own clean check then
        // runs no filter either).
        let result = try await ProcessRunner.run(
            executable: git,
            arguments: changeArguments(trusted: trusted) + ["--attr-source=\(GitStatus.emptyTree)",
                                                            "-C", repository.path, "worktree", "remove", "--", worktree.url.path],
            environment: trusted ? nil : environment, timeout: timeout)
        guard result.succeeded else { throw ChangeError.gitFailed(gitMessage(result)) }
    }

    // MARK: Choices for the UI

    /// Local branch names (read-only, ADR 0007), sorted as Git lists them.
    public static func localBranches(in repository: URL, git: URL, timeout: Duration = .seconds(20)) async throws -> [String] {
        let result = try await ProcessRunner.run(
            executable: git,
            arguments: GitStatus.safetyArguments + ["-C", repository.path, "for-each-ref", "--format=%(refname)", "refs/heads/"],
            timeout: timeout)
        guard result.succeeded else { throw ChangeError.gitFailed(gitMessage(result)) }
        return result.stdoutText.split(separator: "\n").compactMap { line in
            line.hasPrefix("refs/heads/") ? String(line.dropFirst("refs/heads/".count)) : nil
        }
    }

    /// Where a new worktree goes unless the user chooses: beside the main worktree, in
    /// `<name>.worktrees/<branch>` (slashes in the branch become dashes), so it is never inside
    /// another worktree. A number is appended while the folder exists.
    public static func suggestedLocation(mainWorktree: URL, branch: String) -> URL {
        let main = mainWorktree
        let container = main.deletingLastPathComponent()
            .appendingPathComponent(main.lastPathComponent + ".worktrees", isDirectory: true)
        var name = branch.replacingOccurrences(of: "/", with: "-")
            .trimmingCharacters(in: CharacterSet(charactersIn: ".-").union(.whitespaces))
        if name.isEmpty { name = "worktree" }
        var candidate = container.appendingPathComponent(name, isDirectory: true)
        var number = 2
        while pathExists(candidate.path) {
            candidate = container.appendingPathComponent("\(name)-\(number)", isDirectory: true)
            number += 1
        }
        return candidate
    }

    // MARK: Checks

    /// ADR 0008 point 6: the location, or for one not created yet its nearest existing parent,
    /// is an iCloud Drive item (this includes synced Desktop and Documents).
    public static func isInICloudDrive(_ location: URL) -> Bool {
        var candidate = location.standardizedFileURL
        while !pathExists(candidate.path) {
            let parent = candidate.deletingLastPathComponent()
            if parent.path == candidate.path { return false }
            candidate = parent
        }
        // A fresh URL, so no cached resource values.
        let fresh = URL(fileURLWithPath: candidate.path)
        return (try? fresh.resourceValues(forKeys: [.isUbiquitousItemKey]))?.isUbiquitousItem == true
    }

    /// `git check-ref-format --branch`, which also refuses names starting with `-`. `@{-1}`-style
    /// names, which it would expand, are refused before.
    static func validateBranchName(_ name: String, git: URL) async throws {
        guard !name.isEmpty, !name.contains("@{"), !name.hasPrefix("-"), !name.contains("\0") else {
            throw ChangeError.invalidBranchName(name)
        }
        let result = try await ProcessRunner.run(
            executable: git, arguments: ["check-ref-format", "--branch", name], timeout: .seconds(20))
        guard result.succeeded, result.stdoutText.trimmingCharacters(in: .newlines) == name else {
            throw ChangeError.invalidBranchName(name)
        }
    }

    static func branchExists(_ name: String, in repository: URL, git: URL) async throws -> Bool {
        let result = try await ProcessRunner.run(
            executable: git,
            arguments: GitStatus.safetyArguments + ["-C", repository.path, "rev-parse", "--verify", "--quiet",
                                                    "--end-of-options", "refs/heads/\(name)"],
            timeout: .seconds(20))
        return result.succeeded
    }

    /// The commit `base` names, as a full hash.
    static func resolveCommit(_ base: String, in repository: URL, git: URL) async throws -> String {
        let result = try await ProcessRunner.run(
            executable: git,
            arguments: GitStatus.safetyArguments + ["-C", repository.path, "rev-parse", "--verify", "--quiet",
                                                    "--end-of-options", "\(base)^{commit}"],
            timeout: .seconds(20))
        let oid = result.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard result.succeeded, oid.count >= 40, oid.allSatisfy(\.isHexDigit) else { throw ChangeError.unknownBase(base) }
        return oid
    }

    /// Filter drivers the repository's own config defines (`GitRepositoryConfig`: its config,
    /// `config.worktree` and their includes). Global ones are the user's own.
    static func filterDrivers(in repository: URL, git: URL) async throws -> [String] {
        try await GitRepositoryConfig.read(in: repository, git: git).drivers("filter")
    }

    /// Splits `status --porcelain=v1 -z --ignored` into changed and ignored paths.
    static func parseStatus(_ output: String) -> (changed: [String], ignored: [String]) {
        var changed: [String] = []
        var ignored: [String] = []
        var fields = output.split(separator: "\0", omittingEmptySubsequences: true)[...]
        while let field = fields.popFirst() {
            guard field.count > 3 else { continue }
            let code = field.prefix(2)
            let path = String(field.dropFirst(3))
            if code == "!!" {
                ignored.append(path)
            } else {
                changed.append(path)
                // A rename or copy is followed by its original path.
                if code.contains("R") || code.contains("C") { _ = fields.popFirst() }
            }
        }
        return (changed, ignored)
    }

    // MARK: Helpers

    /// ADR 0008 point 2, for commands that change a repository.
    static func changeArguments(trusted: Bool) -> [String] {
        (trusted ? [] : ["-c", "core.hooksPath=/dev/null"])
            + ["-c", "core.fsmonitor=false", "-c", "submodule.recurse=false"]
    }

    /// True for anything at the path, a dangling symbolic link included.
    static func pathExists(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0
    }

    /// The canonical form of a location that may not exist yet: its nearest existing parent
    /// resolved with `realpath`, the rest appended.
    static func canonicalLocation(_ url: URL) -> String {
        var existing = url
        var rest: [String] = []
        while !pathExists(existing.path) {
            let parent = existing.deletingLastPathComponent()
            if parent.path == existing.path { break }
            rest.insert(existing.lastPathComponent, at: 0)
            existing = parent
        }
        let base = canonicalPath(existing.path) ?? existing.path
        return rest.reduce(base) { ($0 as NSString).appendingPathComponent($1) }
    }

    static func gitMessage(_ result: ProcessResult) -> String {
        if result.timedOut { return "Git did not finish in time." }
        if result.wasCancelled { return "Cancelled." }
        return result.stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
