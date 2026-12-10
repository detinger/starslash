import Foundation

/// The `starslash` command for Terminal, installed from the app (StarSlash ▸ Install Command Line
/// Tool…): a link in ~/.local/bin to the tool inside the app, as `Scripts/install-cli.sh` makes.
/// No administrator rights; a different program of that name is never replaced. Updating the
/// app updates the command, since the link points into it.
public struct CommandLineToolLink: Sendable, Equatable {
    public var link: URL
    public var helper: URL

    public static var defaultLink: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/bin", isDirectory: true)
            .appendingPathComponent(Branding.cliName)
    }

    public init(app: URL, link: URL = Self.defaultLink) {
        self.link = link
        helper = app.appendingPathComponent("Contents/Helpers", isDirectory: true).appendingPathComponent(Branding.cliName)
    }

    public enum State: Equatable, Sendable {
        case missing
        case installed
        /// A link to the tool of another StarSlash.app (moved, deleted or a second copy).
        case otherCopy(String)
        /// Something else of that name: left alone.
        case otherProgram
    }

    public var state: State {
        let manager = FileManager.default
        if let target = try? manager.destinationOfSymbolicLink(atPath: link.path) {
            let resolved = URL(fileURLWithPath: target, relativeTo: link.deletingLastPathComponent()).standardizedFileURL.path
            if resolved == helper.standardizedFileURL.path { return .installed }
            return Self.isAppTool(resolved) ? .otherCopy(resolved) : .otherProgram
        }
        return manager.fileExists(atPath: link.path) ? .otherProgram : .missing
    }

    static func isAppTool(_ path: String) -> Bool {
        path.hasSuffix("/\(Branding.productName).app/Contents/Helpers/\(Branding.cliName)")
    }

    public enum Failure: LocalizedError, Equatable {
        case otherProgram(String)
        case noTool(String)

        public var errorDescription: String? {
            switch self {
            case .otherProgram(let path): "\(path) is another program, which \(Branding.productName) leaves alone. Rename or remove it to install the command."
            case .noTool(let path): "The command-line tool isn’t in the app: \(path) is missing."
            }
        }
    }

    /// Makes the link (and ~/.local/bin); a link to another copy of the app is pointed at this one.
    public func install() throws {
        guard FileManager.default.isExecutableFile(atPath: helper.path) else { throw Failure.noTool(helper.path) }
        switch state {
        case .installed: return
        case .otherProgram: throw Failure.otherProgram(link.path)
        case .otherCopy: try FileManager.default.removeItem(at: link)
        case .missing: break
        }
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: helper)
    }

    /// Removes the link when it is one of the app's; anything else stays.
    public func uninstall() throws {
        switch state {
        case .installed, .otherCopy: try FileManager.default.removeItem(at: link)
        case .missing: return
        case .otherProgram: throw Failure.otherProgram(link.path)
        }
    }

    /// Whether `pathVariable` (a PATH) has the link's folder.
    public func isOnPath(_ pathVariable: String) -> Bool {
        let folder = link.deletingLastPathComponent().standardizedFileURL.path
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return pathVariable.split(separator: ":").contains { entry in
            var entry = String(entry)
            if entry.hasPrefix("~/") { entry = home + entry.dropFirst() }
            return URL(fileURLWithPath: entry).standardizedFileURL.path == folder
        }
    }

    /// The line that puts the link's folder on PATH, for ~/.zprofile.
    public var pathLine: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var folder = link.deletingLastPathComponent().path
        if folder.hasPrefix(home + "/") { folder = "$HOME" + folder.dropFirst(home.count) }
        return "export PATH=\"\(folder):$PATH\""
    }

    /// PATH as a new Terminal window gets it (the user's login shell, its startup files read),
    /// or nil when that can't be told. The app's own PATH, from launchd, isn't it.
    public static func loginShellPath(environment: [String: String] = ProcessInfo.processInfo.environment) async -> String? {
        let shell = environment["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/zsh"
        let marker = "__STARSLASH_PATH__"
        // fish keeps PATH as a list.
        let variable = shell.hasSuffix("/fish") ? "(string join : $PATH)" : "\"$PATH\""
        guard let result = try? await ProcessRunner.run(executable: URL(fileURLWithPath: shell),
                                                        arguments: ["-i", "-l", "-c", "printf '\(marker)%s' \(variable)"],
                                                        timeout: .seconds(5)),
              result.succeeded, let range = result.stdoutText.range(of: marker, options: .backwards) else { return nil }
        let path = result.stdoutText[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        return path.isEmpty ? nil : path
    }
}

/// Where the running app is, for what needs a lasting place: the command's link and updates.
public enum AppLocation {
    /// Why an app at `app` can't be linked to or updated in place: it runs from the disk image or
    /// from macOS's temporary copy of a downloaded app (App Translocation), not from a folder.
    public static func problem(with app: URL) -> String? {
        let readOnly = (try? app.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly == true
        guard readOnly || app.path.contains("/AppTranslocation/") else { return nil }
        return "\(Branding.productName) is running from the disk image or from where it was downloaded. Drag it to the Applications folder, open it from there, and try again."
    }
}
