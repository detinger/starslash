import Foundation

/// The repository's own configuration: `$GIT_DIR/config`, `config.worktree` (read when
/// `extensions.worktreeConfig` is on) and every file either includes. It comes with the folder,
/// so it is where a repository from elsewhere could name a program for Git to run (ADR 0008);
/// the user's global and system configuration are theirs and apply as usual.
struct GitRepositoryConfig: Sendable, Equatable {
    struct Entry: Sendable, Equatable {
        /// Section and variable in lower case, the subsection as written: `filter.My.clean`.
        var key: String
        var value: String?
    }

    var entries: [Entry]

    /// Reads it with `git config --list --show-scope --includes`, keeping the `local` and
    /// `worktree` scopes (an included file has the scope of the file that includes it).
    static func read(in folder: URL, git: URL, timeout: Duration = .seconds(20)) async throws -> GitRepositoryConfig {
        let result = try await ProcessRunner.run(
            executable: git,
            arguments: GitStatus.safetyArguments + ["-C", folder.path, "config", "--list", "--show-scope", "--includes", "-z"],
            timeout: timeout)
        guard result.succeeded else { throw GitOperationFailure.gitFailed(GitWorktrees.gitMessage(result)) }
        guard let config = parse(result.stdout) else {
            // A name that is not UTF-8 could not be switched off by name (withoutFilters): refuse.
            throw GitOperationFailure.gitFailed("The repository's Git configuration has a setting that is not UTF-8 text.")
        }
        return config
    }

    /// `config --list --show-scope -z`: `scope NUL key LF value NUL`, or `scope NUL key NUL` for a
    /// key without a value. Nil when a key in the repository's scopes is not UTF-8.
    static func parse(_ output: Data) -> GitRepositoryConfig? {
        var fields = output.split(separator: 0, omittingEmptySubsequences: false)[...]
        var entries: [Entry] = []
        while let scope = fields.popFirst(), let item = fields.popFirst() {
            let scopeName = String(decoding: scope, as: UTF8.self)
            guard scopeName == "local" || scopeName == "worktree" else { continue }
            let newline = item.firstIndex(of: UInt8(ascii: "\n"))
            guard let key = String(data: Data(item[..<(newline ?? item.endIndex)]), encoding: .utf8) else { return nil }
            let value = newline.map { String(decoding: item[item.index(after: $0)...], as: UTF8.self) }
            entries.append(Entry(key: key, value: value))
        }
        return GitRepositoryConfig(entries: entries)
    }

    /// Keys (in lower case) for which `include` holds, sorted, each once.
    func keys(where include: (String) -> Bool) -> [String] {
        Array(Set(entries.map { $0.key.lowercased() }.filter(include))).sorted()
    }

    /// Names of the drivers defined in `section` (`filter`, `diff`, `merge`), in order of
    /// appearance; a name may contain dots.
    func drivers(_ section: String) -> [String] {
        var names: [String] = []
        for entry in entries where entry.key.lowercased().hasPrefix(section + ".") {
            let rest = entry.key.dropFirst(section.count + 1)
            guard let dot = rest.lastIndex(of: ".") else { continue }  // `filter.x`: no driver
            let name = String(rest[..<dot])
            if !names.contains(name) { names.append(name) }
        }
        return names
    }

    /// `environment` with every filter driver of the repository switched off: no clean, smudge
    /// or process command, and not required (a required filter without a command would fail the
    /// command instead). For commands that are to run nothing of the repository's:
    /// `--attr-source` keeps `.gitattributes` out, but Git still reads `$GIT_DIR/info/attributes`
    /// and `core.attributesFile`, and either can select a filter the repository defines. Given as
    /// `GIT_CONFIG_COUNT` entries, after any the environment has: they take any name, where a
    /// `-c` argument cannot hold one with `=` in it.
    func withoutFilters(_ environment: [String: String]) -> [String: String] {
        let names = drivers("filter")
        guard !names.isEmpty else { return environment }
        var result = environment
        var count = Int(environment["GIT_CONFIG_COUNT"] ?? "") ?? 0
        for name in names {
            for (variable, value) in [("clean", ""), ("smudge", ""), ("process", ""), ("required", "false")] {
                result["GIT_CONFIG_KEY_\(count)"] = "filter.\(name).\(variable)"
                result["GIT_CONFIG_VALUE_\(count)"] = value
                count += 1
            }
        }
        result["GIT_CONFIG_COUNT"] = String(count)
        return result
    }

    /// Hooks defined in config (`hook.<name>.command` and `.event`, Git 2.54 and later):
    /// `core.hooksPath=/dev/null` does not switch them off. Their keys, in lower case.
    var hookKeys: [String] { keys { $0.hasPrefix("hook.") } }

    /// For every command that changes an untrusted repository: refuses while its own config
    /// defines hooks (ADR 0008 point 2: hooks run only in a trusted repository). Returns the
    /// config, read once, for the caller's other checks.
    @discardableResult
    static func requireNoHooks(in folder: URL, git: URL, trusted: Bool) async throws -> GitRepositoryConfig? {
        guard !trusted else { return nil }
        let config = try await read(in: folder, git: git)
        if !config.hookKeys.isEmpty { throw GitOperationFailure.programsNeedTrust(config.hookKeys) }
        return config
    }

    /// The environment for a Git command in `folder` that is to run no filter of the repository's
    /// (status, and changes that keep attributes out).
    static func environmentWithoutFilters(in folder: URL, git: URL, base: [String: String] = ProcessInfo.processInfo.environment,
                                          timeout: Duration = .seconds(20)) async throws -> [String: String] {
        try await read(in: folder, git: git, timeout: timeout).withoutFilters(base)
    }
}
