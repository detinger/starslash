import Foundation

/// What an agent says about itself through `starslash agent-event`, called from its own hooks
/// (Claude Code) or notify program (Codex). Shown as reported, next to what the app infers.
/// Only the state travels: no prompt, message or output text is read into the event.
public enum AgentReport: String, Codable, Sendable, CaseIterable {
    case working
    case waitingForInput = "waiting-for-input"
    case waitingForApproval = "waiting-for-approval"
    case done
    case failed
    /// The agent's session ended (its program may still be running); the report is cleared.
    case ended

    public var label: String {
        switch self {
        case .working: "working"
        case .waitingForInput: "needs input"
        case .waitingForApproval: "needs approval"
        case .done: "done"
        case .failed: "failed"
        case .ended: "session ended"
        }
    }

    /// Whether the user is needed: marked like a bell (badge, Dock bounce in the background).
    public var wantsAttention: Bool {
        switch self {
        case .waitingForInput, .waitingForApproval, .done, .failed: true
        case .working, .ended: false
        }
    }

    /// Reads the JSON an agent hands its hook or notify program. Recognised:
    /// Claude Code hooks (`hook_event_name` on stdin) and Codex's `notify` (`type`, last argument).
    /// Anything else is nil: the event is ignored rather than guessed.
    public static func from(agentJSON data: Data) -> AgentReport? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let event = object["hook_event_name"] as? String {
            switch event {
            case "UserPromptSubmit", "PreToolUse", "PostToolUse", "SubagentStart": return .working
            case "PermissionRequest": return .waitingForApproval
            case "Stop": return .done
            case "StopFailure": return .failed
            case "SessionEnd": return .ended
            case "Notification":
                switch object["notification_type"] as? String {
                case "permission_prompt": return .waitingForApproval
                case "idle_prompt", "agent_needs_input", "elicitation_dialog", "elicitation_url_dialog": return .waitingForInput
                case .some: return nil  // e.g. auth_success: nothing the user has to do
                case nil:
                    // Older versions send only a message; read for its kind, never kept.
                    let message = (object["message"] as? String ?? "").lowercased()
                    return message.contains("permission") ? .waitingForApproval : .waitingForInput
                }
            default: return nil
            }
        }
        switch object["type"] as? String {
        case "agent-turn-complete": return .done
        case "approval-requested": return .waitingForApproval
        default: return nil
        }
    }
}

/// How a terminal started by the app reaches it. The app listens on a Unix socket in the user's
/// own temporary folder (owner-only, never a network port); each terminal gets its own token, so
/// an event can only speak for the terminal it came from.
public enum AgentBridge {
    private static let prefix = Branding.cliName.uppercased()
    /// The app's socket.
    public static let socketVariable = "\(prefix)_SOCKET"
    /// The terminal's token: proof that the caller runs in that terminal.
    public static let tokenVariable = "\(prefix)_TERMINAL_TOKEN"
    public static let terminalVariable = "\(prefix)_TERMINAL_ID"
    public static let workspaceVariable = "\(prefix)_WORKSPACE_ID"
    /// The CLI that belongs to the running app, so hooks need nothing on PATH.
    public static let cliVariable = "\(prefix)_CLI"

    /// `<temporary folder>/starslash-<pid>.sock`: one per running app, so copies do not collide.
    public static func socketPath(pid: Int32 = ProcessInfo.processInfo.processIdentifier,
                                  directory: String = NSTemporaryDirectory()) -> String {
        (directory as NSString).appendingPathComponent("\(Branding.cliName)-\(pid).sock")
    }

    /// The process ID in a socket name made by `socketPath`, for removing ones left by a crash.
    public static func pid(ofSocketNamed name: String) -> Int32? {
        let start = "\(Branding.cliName)-", end = ".sock"
        guard name.hasPrefix(start), name.hasSuffix(end) else { return nil }
        return Int32(name.dropFirst(start.count).dropLast(end.count))
    }

    /// A fresh random token (256 bits, hex).
    public static func newToken() -> String {
        var generator = SystemRandomNumberGenerator()
        return (0..<4).map { _ in String(format: "%016llx", generator.next() as UInt64) }.joined()
    }

    /// The line to add to Claude Code's settings (`~/.claude/settings.json`, merged into any
    /// `hooks` already there). It does nothing outside the app's terminals.
    public static var claudeCodeHooks: String {
        let command = #"[ -z \"$\#(cliVariable)\" ] || \"$\#(cliVariable)\" agent-event"#
        let entry = #"[{ "hooks": [{ "type": "command", "command": "\#(command)" }] }]"#
        return """
        "hooks": {
          "UserPromptSubmit": \(entry),
          "Notification": \(entry),
          "Stop": \(entry),
          "StopFailure": \(entry),
          "SessionEnd": \(entry)
        }
        """
    }

    /// The line to add to Codex's `~/.codex/config.toml` (Codex runs one notify program; Codex
    /// appends its JSON as the last argument).
    public static var codexNotify: String {
        #"notify = ["/bin/sh", "-c", "[ -z \"$\#(cliVariable)\" ] || exec \"$\#(cliVariable)\" agent-event \"$1\"", "\#(Branding.cliName)-notify"]"#
    }
}
