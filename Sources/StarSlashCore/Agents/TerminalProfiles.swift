import Foundation

/// What a new terminal runs (WORKTREE-SPEC §7): the login shell, an agent CLI (Claude Code, Codex)
/// or a command of the user's. Profiles name programs; they never carry prompts, keys or flags that
/// skip an agent's approval prompts.
public struct TerminalProfile: Codable, Sendable, Equatable, Identifiable, Hashable {
    public enum Kind: String, Codable, Sendable {
        /// The login shell.
        case shell
        /// A program found by name in the user's shell environment (`arguments[0]`).
        case program
        /// A command line of the user's own, run by their shell (`shell -lc <command>`).
        case custom
    }

    public var id: String
    public var name: String
    public var kind: Kind
    /// `.program`: the program and its arguments. `.custom`: one element, the command line.
    public var arguments: [String]
    /// Agents are tracked in the Terminals view (status, attention requests).
    public var isAgent: Bool

    public init(id: String = UUID().uuidString, name: String, kind: Kind, arguments: [String] = [], isAgent: Bool = false) {
        self.id = id
        self.name = name
        self.kind = kind
        self.arguments = arguments
        self.isAgent = isAgent
    }

    public static let shell = TerminalProfile(id: "shell", name: "Shell", kind: .shell)
    public static let claudeCode = TerminalProfile(id: "claude", name: "Claude Code", kind: .program, arguments: ["claude"], isAgent: true)
    public static let codex = TerminalProfile(id: "codex", name: "Codex", kind: .program, arguments: ["codex"], isAgent: true)
    public static let builtIn: [TerminalProfile] = [.shell, .claudeCode, .codex]

    /// The program name to find (`.program`), else nil.
    public var programName: String? { kind == .program ? arguments.first : nil }

    // MARK: Command line

    /// The string Ghostty is given as a surface's command. Ghostty runs it as `exec -l <command>`
    /// in a shell (checked 2026-12-09: quotes are honoured, `&&` is not reached, there is no
    /// direct mode), so every argument is single-quoted: nothing in a path or argument is shell code.
    public static func commandLine(_ arguments: [String]) -> String {
        arguments.map(quote).joined(separator: " ")
    }

    /// `'it'\''s'`: single quotes, each embedded one closed, escaped and reopened.
    public static func quote(_ argument: String) -> String {
        "'" + argument.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// The command for this profile once its program is resolved to `executable`; nil for the
    /// shell (Ghostty starts the login shell). A custom command runs in the user's `shell`.
    public func command(executable: URL?, shell: String) -> String? {
        switch kind {
        case .shell: return nil
        case .program:
            guard let executable else { return nil }
            return Self.commandLine([executable.path] + arguments.dropFirst())
        case .custom:
            guard let line = arguments.first, !line.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            return Self.commandLine([shell, "-lc", line])
        }
    }
}

/// Finds a program the way the user's terminal would. An app opened from the Finder gets a minimal
/// PATH, so agents installed in ~/.local/bin, Homebrew or npm prefixes would not be found by name;
/// the user's login shell is asked instead (`command -v`), the name passed as an argument, never
/// as script text. Runs only when the user starts such a terminal.
public enum ShellProgramLocator {
    public enum Failure: Error, Equatable, LocalizedError {
        case notFound(String)
        public var errorDescription: String? {
            switch self {
            case .notFound(let name):
                return "“\(name)” was not found in your shell’s PATH. Install it, or check that your shell profile adds its folder to PATH."
            }
        }
    }

    /// The user's login shell (`$SHELL`, else zsh).
    public static var userShell: String {
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? ""
        return shell.hasPrefix("/") ? shell : "/bin/zsh"
    }

    public static func locate(_ name: String, shell: String = userShell, environment: [String: String]? = nil,
                              timeout: Duration = .seconds(10)) async throws -> URL {
        if name.contains("/") {
            guard FileManager.default.isExecutableFile(atPath: name) else { throw Failure.notFound(name) }
            return URL(fileURLWithPath: name)
        }
        guard !name.isEmpty, !name.hasPrefix("-") else { throw Failure.notFound(name) }
        let isFish = (shell as NSString).lastPathComponent == "fish"
        // -i as well as -l: many people set PATH in .zshrc/.bashrc, which only interactive shells read.
        let script = isFish ? "command -v -- $argv[1]" : "command -v -- \"$1\""
        let arguments = isFish ? ["-i", "-l", "-c", script, name] : ["-i", "-l", "-c", script, "starslash", name]
        if let result = try? await ProcessRunner.run(executable: URL(fileURLWithPath: shell), arguments: arguments,
                                                     environment: environment, timeout: timeout),
           result.succeeded {
            // Profiles may print; the answer is the last absolute path.
            for line in result.stdoutText.split(separator: "\n").reversed() {
                let path = line.trimmingCharacters(in: .whitespaces)
                if path.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: path) { return URL(fileURLWithPath: path) }
            }
        }
        // Common install places, in case the shell could not be asked.
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        for folder in ["\(home)/.local/bin", "\(home)/.claude/local", "/opt/homebrew/bin", "/usr/local/bin", "\(home)/.npm-global/bin", "\(home)/bin"] {
            let path = folder + "/" + name
            if FileManager.default.isExecutableFile(atPath: path) { return URL(fileURLWithPath: path) }
        }
        throw Failure.notFound(name)
    }
}

/// What the app can honestly say about an agent terminal (WORKTREE-SPEC §7). Without structured
/// events from the agent everything is inferred, and the labels say so: a live process is not
/// proof of work, an exit is not proof of success.
public enum AgentActivity: Sendable, Equatable {
    /// Its program is running; nothing more is known.
    case running
    /// It rang the bell or posted a notification since it was last looked at: usually waiting
    /// for input or done with a step.
    case wantsAttention
    /// Its program is no longer running.
    case exited

    public var label: String {
        switch self {
        case .running: "running"
        case .wantsAttention: "wants attention"
        case .exited: "exited"
        }
    }

    /// How the state was inferred, for a tooltip.
    public var explanation: String {
        switch self {
        case .running: "Its program is running. That is all that is known: not whether it is working or waiting."
        case .wantsAttention: "It rang the bell or posted a notification since you last looked: usually waiting for input or done with a step."
        case .exited: "Its program is no longer running. The exit is not proof that its work succeeded."
        }
    }

    public enum Event: Sendable, Equatable {
        case attention
        case viewed
        case processGone
        case processAlive
    }

    public func applying(_ event: Event) -> AgentActivity {
        switch (self, event) {
        case (.exited, _): return .exited
        case (_, .processGone): return .exited
        case (_, .attention): return .wantsAttention
        case (.wantsAttention, .viewed): return .running
        default: return self
        }
    }
}
