import ArgumentParser
import Foundation
import StarSlashCore

/// Talking to the running app from one of its own terminals (`AppSocketClient`): the terminal's
/// environment holds the app's socket and the terminal's token, so a command acts on that
/// terminal's workspace and nowhere else.
enum AppLink {
    /// Whether this process runs in a terminal of the running app.
    static var isAvailable: Bool { AppSocketClient.environment() != nil }

    /// Sends `command`; throws an exit status after printing why, when it was not done.
    @discardableResult
    static func send(_ command: AppCommand, verbose: Bool = false) throws -> AppReply {
        guard let (socket, token) = AppSocketClient.environment() else {
            Output.error("""
                this command works in a terminal of the running \(Branding.productName) app \
                (it acts on that terminal's workspace)
                """)
            throw CLIExit.notInAppTerminal.exitCode
        }
        let reply: AppReply
        do {
            reply = try AppSocketClient.send(AppRequest(token: token, command: command), to: socket)
        } catch {
            Output.error("\(Branding.productName) did not answer (\(error.localizedDescription))")
            throw CLIExit.appNotFound.exitCode
        }
        guard reply.ok else {
            Output.error(reply.error ?? "\(Branding.productName) refused the request")
            throw exitCode(for: reply.failure).exitCode
        }
        if verbose, let message = reply.message { Output.stderr(message) }
        return reply
    }

    static func exitCode(for failure: AppReply.Failure?) -> CLIExit {
        switch failure {
        case .notFound: .inputNotFound
        case .exportFailed: .exportFailed
        case .destinationExists: .destinationExists
        case .missingDependency: .missingDependency
        case .unknownTerminal: .appNotFound
        case .malformed, .busy, .refused, .failed, nil: .notInAppTerminal
        }
    }

    /// An existing file or folder, resolved against the working directory.
    static func existing(_ path: String) throws -> URL {
        let url = CLIPaths.resolve(path)
        guard FileManager.default.fileExists(atPath: url.path) else {
            Output.error("No such file or folder: \(path)")
            throw CLIExit.inputNotFound.exitCode
        }
        return url
    }

    /// `notes.md`, `notes.md:12` or `notes.md:12:5`, resolved; the file must exist.
    static func location(_ argument: String) throws -> (url: URL, line: Int?, column: Int?) {
        let found = AppCommand.location(argument) { FileManager.default.fileExists(atPath: CLIPaths.resolve($0).path) }
        return (try existing(found.path), found.line, found.column)
    }
}

struct RevealCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "reveal",
        abstract: "Show a file or folder in the app's explorer, without opening it.",
        discussion: "Works in a terminal of the running app, for that terminal's workspace."
    )

    @Argument(help: ArgumentHelp("The file or folder.", valueName: "path"))
    var path: String

    @Flag(name: .shortAndLong, help: "Say on standard error what the app did.")
    var verbose = false

    func run() throws {
        let url = try AppLink.existing(path)
        try AppLink.send(AppCommand(action: .reveal, paths: [url.path]), verbose: verbose)
    }
}

struct PreviewCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "preview",
        abstract: "Open a document in the app with its preview shown.",
        discussion: """
        Works in a terminal of the running app, for that terminal's workspace. `file:line` \
        scrolls the editor and the preview to that line.
        """
    )

    @Argument(help: ArgumentHelp("The document, optionally with :line.", valueName: "file[:line]"))
    var file: String

    @Flag(name: .long, help: "Render it with Pandoc and the export's filter (View ▸ Preview with Pandoc).")
    var pandoc = false

    @Flag(name: .shortAndLong, help: "Say on standard error what the app did.")
    var verbose = false

    func run() throws {
        let location = try AppLink.location(file)
        try AppLink.send(AppCommand(action: .preview, paths: [location.url.path], line: location.line,
                                    column: location.column, pandoc: pandoc ? true : nil), verbose: verbose)
    }
}

struct DiffCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "diff",
        abstract: "Open a document's changes in the app for review.",
        discussion: """
        Opens the document and its Local History: its text in the editor (unsaved changes \
        included) against the last Git commit, or against another file given as the second \
        argument. Changed words are marked within lines. Works in a terminal of the running app.
        """
    )

    @Argument(help: ArgumentHelp("The document.", valueName: "file"))
    var file: String

    @Argument(help: ArgumentHelp("Another file to compare it with (default: the last commit).", valueName: "other"))
    var other: String?

    @Flag(name: .shortAndLong, help: "Say on standard error what the app did.")
    var verbose = false

    func run() throws {
        let location = try AppLink.location(file)
        let against = try other.map { try AppLink.existing($0).path }
        try AppLink.send(AppCommand(action: .diff, paths: [location.url.path], line: location.line,
                                    column: location.column, against: against), verbose: verbose)
    }
}

struct StatusCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "status",
        abstract: "Show the workspace of this terminal: its folders and open documents.",
        discussion: """
        Documents marked "unsaved" have changes in the editor that are not on disk yet. \
        Works in a terminal of the running app.
        """
    )

    @Flag(name: .long, help: "Print JSON.")
    var json = false

    func run() throws {
        let reply = try AppLink.send(AppCommand(action: .status))
        guard let status = reply.status else { throw CLIExit.notInAppTerminal.exitCode }
        if json { return Output.json(status) }
        print("Workspace: \(status.workspace)\(status.shown ? "" : " (not on screen)")")
        for folder in status.folders { print("Folder:    \(folder)") }
        for document in status.documents {
            let marks = [document.active ? "active" : nil, document.unsaved ? "unsaved" : nil].compactMap { $0 }
            print("Open:      \(document.path)\(marks.isEmpty ? "" : "  (\(marks.joined(separator: ", ")))")")
        }
        for repository in status.repositories ?? [] {
            var line = "Git:       \(repository.root)  \(repository.branch ?? "(detached)")"
            if let upstream = repository.upstream { line += " → \(upstream) ↑\(repository.ahead) ↓\(repository.behind)" }
            if repository.changedFiles > 0 { line += ", \(repository.changedFiles) changed" }
            if let operation = repository.operation { line += ", \(operation) in progress" }
            print(line)
            for worktree in repository.worktrees where !worktree.current {
                print("Worktree:  \(worktree.path)  \(worktree.branch ?? "(detached)")")
            }
        }
    }
}

struct MCPCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "mcp",
        abstract: "Serve the app to an agent over the Model Context Protocol (standard input and output).",
        discussion: """
            For Claude Code, Codex and other agents started in a terminal of the running app: add \
            `\(Branding.cliName) mcp` to the agent's MCP servers (stdio). Its tools show the agent \
            what that terminal's workspace has open in the editor (unsaved text included), the \
            user's selection and the workspace's Git repositories and worktrees; they can show a \
            file in the editor and make an edit in an open document (undoable, not saved). It \
            writes no file. Elsewhere its tools answer that the app is not reachable.
            """
    )

    func run() throws {
        let link = AppSocketClient.environment()
        let server = MCPServer(
            version: ExecutableLocator.enclosingAppVersion ?? "dev",
            send: link.map { link in { command in
                try AppSocketClient.send(AppRequest(token: link.token, command: command), to: link.socket)
            } },
            resolve: { CLIPaths.resolve($0).path })
        let output = FileHandle.standardOutput
        while let line = readLine(strippingNewline: true) {
            guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            if let answer = server.handle(line: Data(line.utf8)) {
                output.write(answer + Data("\n".utf8))
            }
        }
    }
}
