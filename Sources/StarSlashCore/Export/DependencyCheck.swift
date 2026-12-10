import Foundation

/// Discovers the external tools export depends on, with versions (PLAN.md §11 dependency panel,
/// `starslash doctor`). Never installs anything.
public struct DependencyStatus: Sendable, Codable, Equatable, Identifiable {
    public var id: String { name }
    public var name: String
    public var purpose: String
    public var required: Bool
    public var path: String?
    public var version: String?
    public var found: Bool { path != nil }
}

public struct LaTeXPackageStatus: Sendable, Codable, Equatable {
    public var package: String
    public var file: String
    /// Only needed by lualatex.
    public var lualatexOnly: Bool
    public var path: String?
    public var found: Bool { path != nil }
}

public enum DependencyCheck {
    struct Tool: Sendable {
        var name: String
        var purpose: String
        var required: Bool
        var versionArguments: [String]
        var extraLocations: [String] = []
    }

    static let toolSpecs: [Tool] = [
        Tool(name: "pandoc", purpose: "all exports", required: true, versionArguments: ["--version"]),
        Tool(name: "xelatex", purpose: "PDF (default engine)", required: false, versionArguments: ["--version"]),
        Tool(name: "lualatex", purpose: "PDF (optional engine)", required: false, versionArguments: ["--version"]),
        Tool(name: "rsvg-convert", purpose: "SVG images in PDF/DOCX", required: false, versionArguments: ["--version"]),
        // mdx.lua also looks in Homebrew's opt/ directories.
        Tool(name: "mmdc", purpose: "Mermaid diagrams in PDF/DOCX (mermaid-cli)", required: false,
             versionArguments: ["--version"],
             extraLocations: ["/opt/homebrew/opt/mermaid-cli/bin/mmdc", "/usr/local/opt/mermaid-cli/bin/mmdc"]),
        Tool(name: "unzip", purpose: "DOCX page colour (dark styles)", required: false, versionArguments: ["-v"]),
        Tool(name: "zip", purpose: "DOCX page colour (dark styles)", required: false, versionArguments: ["-v"]),
        Tool(name: "rg", purpose: "workspace search", required: false, versionArguments: ["--version"]),
        Tool(name: "git", purpose: "version control", required: false, versionArguments: ["--version"]),
        Tool(name: "kpsewhich", purpose: "LaTeX package check", required: false, versionArguments: ["--version"]),
    ]

    /// LaTeX packages the mdx styles load that BasicTeX lacks (from ~/dotfiles/mdx/setup.sh), plus
    /// those only lualatex needs. (package, a file that proves it is installed, lualatex only)
    public static let latexPackageFiles: [(package: String, file: String, lualatexOnly: Bool)] = [
        ("caption", "caption.sty", false), ("environ", "environ.sty", false), ("fancyvrb", "fancyvrb.sty", false),
        ("float", "float.sty", false), ("fontspec", "fontspec.sty", false), ("infwarerr", "infwarerr.sty", false),
        ("lastpage", "lastpage.sty", false), ("lm", "lmodern.sty", false), ("lm-math", "latinmodern-math.otf", false),
        ("microtype", "microtype.sty", false), ("parskip", "parskip.sty", false), ("pdfcol", "pdfcol.sty", false),
        ("pgf", "tikz.sty", false), ("ragged2e", "ragged2e.sty", false), ("soul", "soul.sty", false),
        ("tcolorbox", "tcolorbox.sty", false), ("tikzfill", "tikzfill.image.sty", false),
        ("titlesec", "titlesec.sty", false), ("tools", "longtable.sty", false), ("trimspaces", "trimspaces.sty", false),
        ("unicode-math", "unicode-math.sty", false), ("upquote", "upquote.sty", false), ("xcolor", "xcolor.sty", false),
        ("xurl", "xurl.sty", false), ("zapfding", "uzdr.tfm", false),
        ("lualatex-math", "lualatex-math.sty", true), ("luacolor", "luacolor.sty", true),
        ("lua-ul", "lua-ul.sty", true), ("selnolig", "selnolig.sty", true),
    ]

    public static func locate(_ name: String) -> URL? {
        if let url = ExecutableLocator.find(name) { return url }
        let tool = toolSpecs.first { $0.name == name }
        for path in tool?.extraLocations ?? [] where FileManager.default.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return nil
    }

    public static func tools() async -> [DependencyStatus] {
        await withTaskGroup(of: (Int, DependencyStatus).self) { group in
            for (index, tool) in toolSpecs.enumerated() {
                group.addTask {
                    let url = locate(tool.name)
                    var version: String?
                    if let url, canRun(url) {
                        version = await versionLine(of: url, arguments: tool.versionArguments)
                    }
                    return (index, DependencyStatus(name: tool.name, purpose: tool.purpose, required: tool.required,
                                                    path: url?.path, version: version))
                }
            }
            var results: [(Int, DependencyStatus)] = []
            for await item in group { results.append(item) }
            return results.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    public static func latexPackages() async -> [LaTeXPackageStatus] {
        var found: [String: String] = [:]
        if let kpsewhich = ExecutableLocator.find("kpsewhich"),
           let result = try? await ProcessRunner.run(
               executable: kpsewhich, arguments: latexPackageFiles.map(\.file),
               environment: ExecutableLocator.childEnvironment(prepending: [kpsewhich]), timeout: .seconds(30)) {
            for line in result.stdoutText.split(separator: "\n") {
                let path = String(line)
                found[(path as NSString).lastPathComponent] = path
            }
        } else {
            return []
        }
        return latexPackageFiles.map { LaTeXPackageStatus(package: $0.package, file: $0.file, lualatexOnly: $0.lualatexOnly, path: found[$0.file]) }
    }

    /// /usr/bin/git and friends are shims that pop up an installer dialog when the Command Line
    /// Tools are absent; only run them when a developer directory exists.
    static func canRun(_ url: URL) -> Bool {
        guard url.path.hasPrefix("/usr/bin/"), ["git"].contains(url.lastPathComponent) else { return true }
        return FileManager.default.fileExists(atPath: "/Library/Developer/CommandLineTools/usr/bin/git")
            || FileManager.default.fileExists(atPath: "/Applications/Xcode.app/Contents/Developer/usr/bin/git")
    }

    /// First output line that looks like it carries a version number.
    static func versionLine(of executable: URL, arguments: [String]) async -> String? {
        guard let result = try? await ProcessRunner.run(
            executable: executable, arguments: arguments,
            environment: ExecutableLocator.childEnvironment(prepending: [executable]), timeout: .seconds(20)) else { return nil }
        let text = result.stdoutText + "\n" + result.stderrText
        let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return lines.first { $0.range(of: #"\d+\.\d+"#, options: .regularExpression) != nil } ?? lines.first
    }
}
