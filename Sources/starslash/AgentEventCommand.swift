import ArgumentParser
import Darwin
import Foundation
import StarSlashCore

/// `starslash agent-event`: an agent's hook tells the app what it is doing. Meant to be called
/// by Claude Code hooks and Codex's notify program inside a terminal the app started. Prints
/// nothing to standard output (a Claude Code hook's output becomes part of the conversation)
/// and, called from a hook, always exits 0, so it can never block or change the agent.
struct AgentEventCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "agent-event",
        abstract: "Report an agent's state to the \(Branding.productName) terminal it runs in.",
        discussion: """
        With a state, reports it: \(AgentReport.allCases.map(\.rawValue).joined(separator: ", ")).
        With JSON as the argument (Codex's notify) or on standard input (Claude Code hooks), reads
        the agent's event and reports what it means; events it does not know are ignored. Only the
        state is sent, never prompt or message text.

        Outside a terminal started by \(Branding.productName) it does nothing. The lines to add to
        Claude Code's and Codex's configuration are in \(Branding.productName) ▸ Settings ▸ Agents.
        """
    )

    @Argument(help: ArgumentHelp("A state, or the agent's JSON. Omitted: JSON on standard input.", valueName: "state-or-json"))
    var input: String?

    @Flag(name: .long, help: "Say on standard error what was sent or why nothing was.")
    var verbose = false

    func run() throws {
        let explicit = input.flatMap { AgentReport(rawValue: $0) }
        if let input, explicit == nil, !input.hasPrefix("{") {
            throw ValidationError("unknown state “\(input)”; one of \(AgentReport.allCases.map(\.rawValue).joined(separator: ", "))")
        }
        guard let (socket, token) = AppSocketClient.environment() else {
            note("not in a \(Branding.productName) terminal; nothing sent")
            return
        }
        let json: Data? = if explicit != nil { nil } else if let input { Data(input.utf8) } else { Self.standardInput() }
        guard let state = explicit ?? json.flatMap(AgentReport.from(agentJSON:)) else {
            note("not an event \(Branding.productName) shows; nothing sent")
            return
        }
        do {
            let reply = try AppSocketClient.send(AppRequest(token: token, state: state), to: socket)
            note(reply.ok ? "sent: \(state.rawValue)" : "refused: \(reply.error ?? "no reason given")")
        } catch {
            note("\(Branding.productName) did not answer (\(error.localizedDescription))")
        }
    }

    private func note(_ text: String) {
        if verbose { Output.error(text) }
    }

    /// Standard input when something is piped in, at most 8 MB (a turn's last message can be long).
    private static func standardInput() -> Data? {
        guard isatty(STDIN_FILENO) == 0 else { return nil }
        var data = Data()
        while data.count < 8 << 20, let chunk = try? FileHandle.standardInput.read(upToCount: 64 << 10), !chunk.isEmpty {
            data.append(chunk)
        }
        return data
    }
}
