import AppKit
import ArgumentParser
import Foundation
import StarSlashCore

struct OpenCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "open",
        abstract: "Open files and folders in \(Branding.productName) (the default subcommand).",
        discussion: """
        Paths are resolved against the current directory and must exist. Use `--` before paths \
        that start with a hyphen. With no paths, the app is just brought to the front.

        In a terminal of the running app, files open in that terminal's workspace, and \
        `file:line` or `file:line:column` puts the caret there. A workspace that is not on \
        screen is not switched to: the file opens when you go there.

        The app is found through Launch Services (bundle identifier \(Branding.bundleIdentifier)); \
        if it is not registered, the \(Branding.productName).app that contains this command \
        (\(Branding.productName).app/Contents/Helpers/\(Branding.cliName)) is used.
        Exit status 2 if a path does not exist, 5 if the app cannot be found or opened.
        """
    )

    @Argument(help: ArgumentHelp("Files or folders to open (file:line[:column] in the app's terminals).", valueName: "path"))
    var paths: [String] = []

    @Flag(name: .shortAndLong, help: "Say on standard error what the app did.")
    var verbose = false

    func run() async throws {
        var locations: [(url: URL, line: Int?, column: Int?)] = []
        for path in paths {
            let found = AppCommand.location(path) { FileManager.default.fileExists(atPath: CLIPaths.resolve($0).path) }
            let url = CLIPaths.resolve(found.path)
            guard FileManager.default.fileExists(atPath: url.path) else {
                Output.error("No such file or folder: \(path)")
                throw CLIExit.inputNotFound.exitCode
            }
            locations.append((url, found.line, found.column))
        }
        if !locations.isEmpty, try openInTerminalWorkspace(locations) { return }
        if locations.contains(where: { $0.line != nil }) {
            Output.error("note: a line is only used in a terminal of the running app")
        }
        let urls = locations.map(\.url)

        guard let app = Self.locateApp() else {
            Output.error("""
                Cannot find \(Branding.productName).app. Install it in /Applications (or open it once so \
                Launch Services registers it), or run the \(Branding.cliName) inside \
                \(Branding.productName).app/Contents/Helpers.
                """)
            throw CLIExit.appNotFound.exitCode
        }

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        do {
            if urls.isEmpty {
                _ = try await NSWorkspace.shared.openApplication(at: app, configuration: configuration)
            } else {
                _ = try await NSWorkspace.shared.open(urls, withApplicationAt: app, configuration: configuration)
            }
        } catch {
            Output.error("Cannot open \(app.path): \(error.localizedDescription)")
            throw CLIExit.appNotFound.exitCode
        }
    }

    /// In one of the app's terminals: opens there through the socket. False when the app cannot be
    /// reached that way (a terminal from before a restart): Launch Services opens them instead.
    private func openInTerminalWorkspace(_ locations: [(url: URL, line: Int?, column: Int?)]) throws -> Bool {
        guard let (socket, token) = AppSocketClient.environment() else { return false }
        // Files with a position go one by one; the rest together.
        var commands = locations.filter { $0.line != nil }.map {
            AppCommand(action: .open, paths: [$0.url.path], line: $0.line, column: $0.column)
        }
        let plain = locations.filter { $0.line == nil }.map(\.url.path)
        if !plain.isEmpty { commands.insert(AppCommand(action: .open, paths: plain), at: 0) }
        for (index, command) in commands.enumerated() {
            let reply: AppReply
            do {
                reply = try AppSocketClient.send(AppRequest(token: token, command: command), to: socket)
            } catch {
                guard index == 0 else { throw CLIExit.appNotFound.exitCode }
                return false
            }
            if reply.failure == .unknownTerminal, index == 0 { return false }
            guard reply.ok else {
                Output.error(reply.error ?? "\(Branding.productName) refused to open it")
                throw AppLink.exitCode(for: reply.failure).exitCode
            }
            if verbose, let message = reply.message { Output.stderr(message) }
        }
        return true
    }

    /// Launch Services first, then the app bundle this executable lives in (following symlinks
    /// such as ~/.local/bin/starslash → …/StarSlash.app/Contents/Helpers/starslash).
    static func locateApp() -> URL? {
        if let registered = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Branding.bundleIdentifier) {
            return registered
        }
        return enclosingAppBundle()
    }

    static func enclosingAppBundle() -> URL? {
        ExecutableLocator.enclosingAppBundle()
    }
}
