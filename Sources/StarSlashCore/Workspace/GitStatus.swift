import Foundation

/// Read-only Git status for the explorer and the status bar: the branch, and which files are
/// modified, added, deleted, renamed, untracked or in conflict (PLAN.md §9: status first).
/// Runs `git --no-optional-locks status`, which never writes to the repository (so the change it
/// would cause cannot trigger another refresh). Never uses `/usr/bin/git` without the developer
/// tools installed: that stub asks to install them.
///
/// A folder's own `.git/config` can name commands that `git status` runs: `core.fsmonitor`, and
/// clean filters for the files `.gitattributes` assigns to them. A folder from elsewhere could
/// use that to run anything, so those are switched off (`safetyArguments`): the fsmonitor by
/// configuration, attributes (and with them filters) by reading them from the empty tree
/// (`--attr-source`, Git 2.40 or later; an older Git refuses the option and shows no status),
/// and submodules are not entered.
public enum GitStatus {
    public enum Change: String, Sendable, Equatable {
        case modified = "M", added = "A", deleted = "D", renamed = "R", untracked = "U", conflicted = "!"
    }

    public struct Repository: Sendable, Equatable {
        /// The repository's top folder (standardized).
        public var root: URL
        public var branch: String?
        /// Standardized absolute paths of changed files.
        public var changes: [String: Change] = [:]
        /// Untracked folders (`git status` lists a new folder once, not its files), with "/" at the end.
        public var untrackedFolders: [String] = []
        /// Every changed path with its staged and unstaged state (the Source Control view).
        public var entries: [GitChanges.Entry] = []
        /// While a merge is in progress: the message Git prepared for it (first line), else nil.
        public var mergeMessage: String?
        /// A merge, rebase, cherry-pick or revert Git has in progress here.
        public var operation: GitOperation?
        /// The branch's upstream (`origin/main`) and how far apart they are, as of the last fetch.
        public var upstream: String?
        public var ahead = 0
        public var behind = 0
        /// The upstream branch was deleted on the remote.
        public var upstreamGone = false

        public func change(for url: URL) -> Change? {
            let path = url.standardizedFileURL.path
            if let change = changes[path] { return change }
            return untrackedFolders.contains { path.hasPrefix($0) || path + "/" == $0 } ? .untracked : nil
        }

        /// Whether something inside `folder` changed.
        public func containsChanges(in folder: URL) -> Bool {
            let prefix = folder.standardizedFileURL.path + "/"
            return changes.keys.contains { $0.hasPrefix(prefix) } || untrackedFolders.contains { $0.hasPrefix(prefix) }
        }
    }

    /// Parses `git status --porcelain=v1 -z --branch` (paths relative to `root`).
    public static func parse(_ output: String, root: URL) -> Repository {
        var repository = Repository(root: root.standardizedFileURL)
        let rootPath = repository.root.path.hasSuffix("/") ? repository.root.path : repository.root.path + "/"
        var fields = output.split(separator: "\0", omittingEmptySubsequences: true).map(String.init)[...]
        while let field = fields.popFirst() {
            if field.hasPrefix("## ") {
                let header = String(field.dropFirst(3))
                repository.branch = branchName(header)
                (repository.upstream, repository.ahead, repository.behind, repository.upstreamGone) = tracking(header)
                continue
            }
            guard field.count > 3 else { continue }
            let code = Array(field.prefix(2))
            let path = String(field.dropFirst(3))
            // A rename or copy is followed by the old path.
            if code[0] == "R" || code[0] == "C" { _ = fields.popFirst() }
            let change: Change
            switch (code[0], code[1]) {
            case ("?", "?"): change = .untracked
            case ("U", _), (_, "U"), ("A", "A"), ("D", "D"): change = .conflicted
            case ("R", _), ("C", _): change = .renamed
            case ("A", _), (_, "A"): change = .added
            case ("D", _), (_, "D"): change = .deleted
            default: change = .modified
            }
            if change == .untracked, path.hasSuffix("/") {
                repository.untrackedFolders.append(rootPath + path)
            } else {
                repository.changes[URL(fileURLWithPath: rootPath + path).standardizedFileURL.path] = change
            }
        }
        repository.entries = GitChanges.parse(output, root: root)
        return repository
    }

    /// `main...origin/main [ahead 1]` → `main`; `No commits yet on main` → `main`;
    /// `HEAD (no branch)` → nil.
    static func branchName(_ header: String) -> String? {
        var name = header
        for prefix in ["No commits yet on ", "Initial commit on "] where name.hasPrefix(prefix) {
            name = String(name.dropFirst(prefix.count))
        }
        if let range = name.range(of: "...") { name = String(name[..<range.lowerBound]) }
        if let space = name.firstIndex(of: " ") { name = String(name[..<space]) }
        return name.isEmpty || name == "HEAD" ? nil : name
    }

    /// `main...origin/main [ahead 1, behind 2]` → ("origin/main", 1, 2, false); `[gone]` → gone.
    static func tracking(_ header: String) -> (upstream: String?, ahead: Int, behind: Int, gone: Bool) {
        guard header.hasPrefix("No commits yet") == false, let range = header.range(of: "...") else { return (nil, 0, 0, false) }
        var rest = header[range.upperBound...]
        var upstream = rest
        var ahead = 0, behind = 0, gone = false
        if let space = rest.firstIndex(of: " ") {
            upstream = rest[..<space]
            rest = rest[space...]
            let inside = rest.trimmingCharacters(in: CharacterSet(charactersIn: " []"))
            for part in inside.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }) {
                if part == "gone" { gone = true }
                if part.hasPrefix("ahead "), let count = Int(part.dropFirst(6)) { ahead = count }
                if part.hasPrefix("behind "), let count = Int(part.dropFirst(7)) { behind = count }
            }
        }
        return (upstream.isEmpty ? nil : String(upstream), ahead, behind, gone)
    }

    /// git from Homebrew, or Apple's when the developer tools are installed; nil otherwise.
    public static func gitExecutable() async -> URL? {
        for path in ["/opt/homebrew/bin/git", "/usr/local/bin/git"] where FileManager.default.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        let selectTool = URL(fileURLWithPath: "/usr/bin/xcode-select")
        guard let result = try? await ProcessRunner.run(executable: selectTool, arguments: ["-p"], timeout: .seconds(5)),
              result.exitCode == 0 else { return nil }
        let developer = result.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
        let git = URL(fileURLWithPath: developer).appendingPathComponent("usr/bin/git")
        return FileManager.default.isExecutableFile(atPath: git.path) ? git : nil
    }

    /// The file as it is in the last commit (File ▸ Local History compares with it).
    public struct CommittedVersion: Sendable, Equatable {
        public var text: String
        public var date: Date
        /// Abbreviated commit hash and the commit's first line.
        public var commit: String
        public var summary: String
    }

    /// `file` in `HEAD`, with the last commit that changed it; nil when it is not committed.
    /// `log.showSignature` is off: it would run the folder's configured `gpg.program`.
    public static func lastCommitted(_ file: URL, git: URL, timeout: Duration = .seconds(20)) async throws -> CommittedVersion? {
        let folder = file.deletingLastPathComponent().path, name = file.lastPathComponent
        let log = try await ProcessRunner.run(
            executable: git,
            arguments: safetyArguments + ["-c", "log.showSignature=false", "-C", folder, "log", "-1", "--format=%ct%x1f%h%x1f%s", "--", name],
            timeout: timeout)
        let fields = log.stdoutText.trimmingCharacters(in: .newlines).components(separatedBy: "\u{1F}")
        guard log.succeeded, fields.count == 3, let seconds = TimeInterval(fields[0]) else { return nil }
        let show = try await ProcessRunner.run(executable: git, arguments: safetyArguments + ["-C", folder, "show", "HEAD:./\(name)"],
                                               timeout: timeout)
        guard show.succeeded, let decoded = try? TextFileCodec.decode(show.stdout) else { return nil }
        return CommittedVersion(text: decoded.text, date: Date(timeIntervalSince1970: seconds), commit: fields[1], summary: fields[2])
    }

    /// Git's well-known empty tree.
    static let emptyTree = "4b825dc642cb6eb9a060e54bf8d69288fbee4904"
    static let safetyArguments = ["--no-optional-locks", "-c", "core.fsmonitor=false", "--attr-source=\(emptyTree)"]

    /// The status of the repository `folder` is in; nil when it is in none.
    public static func status(of folder: URL, git: URL, timeout: Duration = .seconds(20)) async throws -> Repository? {
        // The folder's place in the repository, rather than --show-toplevel: that path has
        // symbolic links resolved, and file URLs from the explorer would not match it.
        let prefix = try await ProcessRunner.run(executable: git,
                                                 arguments: safetyArguments + ["-C", folder.path, "rev-parse", "--show-prefix", "--absolute-git-dir"],
                                                 timeout: timeout)
        guard prefix.exitCode == 0 else { return nil }
        let lines = prefix.stdoutText.components(separatedBy: "\n")
        var root = folder.standardizedFileURL
        let depth = (lines.first ?? "").split(separator: "/").count
        for _ in 0..<depth { root = root.deletingLastPathComponent() }
        // Status compares files with the index, which runs the filter attributes select; the
        // repository's own filters are off (an unreadable config shows no status).
        guard let environment = try? await GitRepositoryConfig.environmentWithoutFilters(in: root, git: git, timeout: timeout) else { return nil }
        let status = try await ProcessRunner.run(
            executable: git,
            arguments: safetyArguments + ["-C", root.path, "status", "--porcelain=v1", "-z", "--branch", "--ignore-submodules=all"],
            environment: environment, timeout: timeout)
        guard status.exitCode == 0 else { return nil }
        var repository = parse(status.stdoutText, root: root)
        if lines.count > 1, lines[1].hasPrefix("/") {
            let gitDirectory = URL(fileURLWithPath: lines[1], isDirectory: true)
            repository.operation = GitOperation.detect(gitDirectory: gitDirectory)
            if case .merge(let message) = repository.operation { repository.mergeMessage = message }
        }
        return repository
    }
}
