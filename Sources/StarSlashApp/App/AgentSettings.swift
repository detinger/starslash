import AppKit
import StarSlashCore
import SwiftUI

/// Settings ▸ Agents: the lines that let Claude Code and Codex report their state to the terminal
/// they run in. The app shows them; it never writes an agent's configuration itself.
struct AgentSettings: View {
    private static let terms = ["agent", "Claude Code", "Codex", "hooks", "agent-event", "states"]

    var body: some View {
        Group {
            SettingsSection("Reported states", terms: Self.terms) {
                Text("Terminals started by \(Branding.productName) can tell it what the agent in them is doing: working, waiting for input or approval, done or failed. The Terminals view shows those states as “reported”, next to what the app infers on its own.")
                Text("The agent calls `\(Branding.cliName) agent-event` from its own hooks. Only the state is sent, over a socket only your user can open; no prompt or output text. Outside the app’s terminals the lines below do nothing.")
                    .foregroundStyle(.secondary)
            }

            SnippetSection(
                title: "Claude Code",
                snippet: AgentBridge.claudeCodeHooks,
                footer: "Add to ~/.claude/settings.json (or a project’s .claude/settings.json), merged into any \"hooks\" you already have. \(Branding.productName) does not edit that file. Claude Code may ask you to review changed hooks (/hooks)."
            )
            SnippetSection(
                title: "Codex",
                snippet: AgentBridge.codexNotify,
                footer: "Add to ~/.codex/config.toml, at the top (before any [section]). Codex runs one notify program: if you already have one, choose. Codex reports only when a turn is done."
            )

            SettingsSection("Try it", terms: Self.terms) {
                Text("In a terminal of the app:")
                Text(verbatim: "\"$\(AgentBridge.cliVariable)\" agent-event --verbose waiting-for-input")
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
            } footer: {
                Text("Terminals opened before a restart of the app get a new token when started again.")
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct SnippetSection: View {
    let title: String
    let snippet: String
    let footer: String
    @State private var copied = false

    var body: some View {
        SettingsSection(title, terms: ["agent", "hooks", "notify", "agent-event", "config"]) {
            Text(verbatim: snippet)
                .font(.system(size: 11, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack {
                Spacer()
                if copied { Text("Copied").foregroundStyle(.secondary) }
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(snippet, forType: .string)
                    copied = true
                }
            }
        } footer: {
            Text(footer).foregroundStyle(.secondary)
        }
    }
}
