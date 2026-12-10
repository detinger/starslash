import Foundation

/// How to get the programs export uses but the app does not ship (TODO "Sharing the app with
/// others"): each with the Homebrew command that installs it. The app shows and copies the
/// command; it never runs one (no install side effects).
public enum ToolInstall {
    public struct Hint: Sendable, Equatable, Identifiable {
        public var id: String { tool }
        /// The program looked for (`pandoc`, `xelatex`, …), or `latex-packages`.
        public var tool: String
        /// What it is called for people: "Pandoc", "LaTeX (xelatex)".
        public var title: String
        /// What it is needed for: "every PDF, Word and HTML export".
        public var neededFor: String
        public var command: String
        /// What else to know (what the command installs, what to do afterwards).
        public var note: String?
        /// Without it the export still runs, with less (a diagram stays code).
        public var optional = false
        /// What is wrong, as a sentence; by default that `title` isn't installed.
        public var problem: String?

        public var headline: String {
            problem ?? "\(title) isn’t installed: it’s needed for \(neededFor)."
        }
    }

    public static let homebrewURL = URL(string: "https://brew.sh")!

    public static func hint(for tool: String) -> Hint? {
        switch tool {
        case "pandoc":
            Hint(tool: tool, title: "Pandoc", neededFor: "every PDF, Word and HTML export of a document",
                 command: "brew install pandoc")
        case "xelatex", "lualatex":
            Hint(tool: tool, title: "LaTeX (\(tool))", neededFor: "PDF export of a document",
                 command: "brew install --cask basictex",
                 note: "BasicTeX, a small LaTeX (about 100 MB; MacTeX is the full one). Once it is installed, the app lists the LaTeX packages the styles need.")
        case "rsvg-convert":
            Hint(tool: tool, title: "rsvg-convert", neededFor: "SVG images in PDF and Word",
                 command: "brew install librsvg", note: "Without it an SVG image is left out of PDF and Word.", optional: true)
        case "mmdc":
            Hint(tool: tool, title: "mermaid-cli", neededFor: "Mermaid diagrams in PDF and Word",
                 command: "brew install mermaid-cli", note: "Without it a diagram stays code in PDF and Word (HTML and the preview draw it).",
                 optional: true)
        default:
            nil
        }
    }

    /// The LaTeX packages the styles load that `packages` lacks (BasicTeX has few of them), for
    /// `engine`: lualatex needs a few more.
    public static func latexPackagesHint(missing packages: [LaTeXPackageStatus], engine: String) -> Hint? {
        let names = packages.filter { !$0.found && (engine == "lualatex" || !$0.lualatexOnly) }.map(\.package)
        guard !names.isEmpty else { return nil }
        return Hint(tool: "latex-packages", title: "LaTeX packages", neededFor: "PDF export with the styles",
                    command: latexPackagesCommand(names),
                    note: "Missing: \(names.joined(separator: ", ")). The command asks for your Mac password (sudo).",
                    problem: "LaTeX lacks packages the styles use for PDF export.")
    }

    public static func latexPackagesCommand(_ packages: [String]) -> String {
        "sudo tlmgr update --self && sudo tlmgr install " + packages.joined(separator: " ")
    }

    /// What a failed or finished export says is missing: the program it could not find, a LaTeX
    /// package (`! LaTeX Error: File `tcolorbox.sty' not found.`), or mdx.lua's warnings about
    /// mermaid-cli and rsvg-convert.
    public static func hints(for error: Error) -> [Hint] {
        switch error {
        case ExportError.missingTool(let tool, _):
            return hint(for: tool).map { [$0] } ?? []
        case ExportError.pandocFailed(_, let log, _):
            return missingLaTeXPackage(inLog: log).map { package in
                [Hint(tool: "latex-packages", title: "LaTeX package \(package)", neededFor: "PDF export with this style",
                      command: latexPackagesCommand([package]),
                      note: "LaTeX stopped at the first missing package; the Export pane lists any others.",
                      problem: "LaTeX lacks the package \(package), which the style uses.")]
            } ?? []
        default:
            return []
        }
    }

    public static func hints(forWarnings warnings: [String]) -> [Hint] {
        var tools: [String] = []
        if warnings.contains(where: { $0.contains("mermaid-cli") }) { tools.append("mmdc") }
        if warnings.contains(where: { $0.contains("rsvg-convert") }) { tools.append("rsvg-convert") }
        return tools.compactMap(hint(for:))
    }

    /// The package of the file LaTeX could not find, by the files `DependencyCheck` knows, else
    /// the file's name without its extension (most packages are named after their .sty).
    static func missingLaTeXPackage(inLog log: String) -> String? {
        guard let range = log.range(of: #"File `([^']+)' not found"#, options: .regularExpression) else { return nil }
        let match = String(log[range])
        guard let start = match.firstIndex(of: "`"), let end = match.lastIndex(of: "'") else { return nil }
        let file = String(match[match.index(after: start)..<end])
        if let known = DependencyCheck.latexPackageFiles.first(where: { $0.file == file }) { return known.package }
        let name = (file as NSString).deletingPathExtension
        return name.isEmpty ? nil : name
    }
}
