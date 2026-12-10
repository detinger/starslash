import Foundation

/// Finds external tools. Apps launched from the Dock do not inherit the shell's PATH, so the
/// usual Homebrew and TeX Live locations are searched explicitly (PLAN.md §11 dependency panel).
public enum ExecutableLocator {
    public static let fallbackDirectories = [
        "/opt/homebrew/bin",
        "/usr/local/bin",
        "/Library/TeX/texbin",
        "/usr/bin",
        "/bin",
    ]

    public static var searchDirectories: [String] {
        var dirs = bundledHelperDirectories.map(\.path)
        dirs += (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        dirs += fallbackDirectories
        var seen = Set<String>()
        return dirs.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// The running executable with symlinks resolved (e.g. ~/.local/bin/starslash →
    /// …/StarSlash.app/Contents/Helpers/starslash).
    public static var resolvedExecutableURL: URL? {
        Bundle.main.executableURL?.resolvingSymlinksInPath()
    }

    /// The .app bundle containing `executable` (default: this process, symlinks resolved), if any.
    /// For the GUI that is Bundle.main; for the CLI in Contents/Helpers it is the enclosing app.
    public static func enclosingAppBundle(of executable: URL? = resolvedExecutableURL) -> URL? {
        guard var url = executable?.resolvingSymlinksInPath() else { return nil }
        while url.pathComponents.count > 1 {
            url.deleteLastPathComponent()
            if url.pathExtension == "app" {
                return FileManager.default.fileExists(atPath: url.appendingPathComponent("Contents/Info.plist").path) ? url : nil
            }
        }
        return nil
    }

    /// Folders with tools shipped inside the app (pandoc, rg … once bundled): the executable's own
    /// folder when it is Contents/Helpers (the CLI), and <enclosing app>/Contents/Helpers (the GUI).
    public static var bundledHelperDirectories: [URL] {
        var dirs: [URL] = []
        if let exe = resolvedExecutableURL {
            let parent = exe.deletingLastPathComponent()
            if parent.lastPathComponent == "Helpers", parent.deletingLastPathComponent().lastPathComponent == "Contents" {
                dirs.append(parent)
            }
        }
        if let app = enclosingAppBundle() {
            let helpers = app.appendingPathComponent("Contents/Helpers", isDirectory: true)
            if !dirs.contains(where: { $0.standardizedFileURL == helpers.standardizedFileURL }) { dirs.append(helpers) }
        }
        return dirs.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Version of the enclosing app ("1.2 (34)"), or nil when not running from a bundle.
    public static var enclosingAppVersion: String? {
        guard let app = enclosingAppBundle(),
              let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")) else { return nil }
        let short = info["CFBundleShortVersionString"] as? String
        let build = info["CFBundleVersion"] as? String
        switch (short, build) {
        case let (s?, b?) where s != b: return "\(s) (\(b))"
        case let (s?, _): return s
        case let (nil, b?): return b
        default: return nil
        }
    }

    public static func find(_ name: String) -> URL? {
        if name.contains("/") {
            return FileManager.default.isExecutableFile(atPath: name) ? URL(fileURLWithPath: name) : nil
        }
        for dir in searchDirectories {
            let candidate = URL(fileURLWithPath: dir).appendingPathComponent(name)
            if FileManager.default.isExecutableFile(atPath: candidate.path) { return candidate }
        }
        return nil
    }

    /// PATH for child processes: the tool's own directory first, then the usual locations, so
    /// pandoc can find xelatex/rsvg-convert/mmdc even when launched from the Dock.
    public static func childEnvironment(prepending extra: [URL] = [],
                                        base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var env = base
        let dirs = extra.map { $0.deletingLastPathComponent().path } + searchDirectories
        var seen = Set<String>()
        env["PATH"] = dirs.filter { seen.insert($0).inserted }.joined(separator: ":")
        return env
    }

    public static func version(of executable: URL, argument: String = "--version") async -> String? {
        guard let result = try? await ProcessRunner.run(executable: executable, arguments: [argument], timeout: .seconds(10)),
              result.exitCode == 0 else { return nil }
        let text = result.stdoutText.isEmpty ? result.stderrText : result.stdoutText
        return text.split(separator: "\n").first.map(String.init)
    }
}
