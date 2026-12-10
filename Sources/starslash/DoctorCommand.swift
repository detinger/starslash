import AppKit
import ArgumentParser
import Foundation
import StarSlashCore

struct DoctorCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "doctor",
        abstract: "Check export dependencies, the export styles and companion apps.",
        discussion: """
        Looks on PATH and in the usual Homebrew/TeX locations (as the app does when launched from \
        the Dock) and prints each tool's path and version, the LaTeX packages the mdx styles need, \
        the export styles (built in and yours) and Ghostty. Nothing is installed or changed.
        Exit status 0 if pandoc and export styles are available, 3 otherwise.
        """
    )

    @Option(name: .long, help: ArgumentHelp("Your styles folder, instead of the one in Settings (mdx layout, or style folders).", valueName: "dir"))
    var styleLibrary: String?

    @Flag(name: .long, help: "Print JSON.")
    var json = false

    struct Report: Encodable {
        var ok: Bool
        var tools: [DependencyStatus]
        var latexPackages: [LaTeXPackageStatus]
        var styleLibrary: String?
        var builtInStyles: String?
        var userStyles: String?
        var luaFilter: String?
        var styles: [String]
        var defaultStyle: String
        var pdfEngine: String
        var ghostty: String?
        var app: String?
    }

    func run() async throws {
        async let toolsResult = DependencyCheck.tools()
        async let packagesResult = DependencyCheck.latexPackages()
        let library = StyleLibrary.discover(explicit: styleLibrary.map { CLIPaths.resolve($0).path }, setting: StyleLibrary.savedFolderSetting())
        let tools = await toolsResult
        let packages = await packagesResult
        let pandocFound = tools.first { $0.name == "pandoc" }?.found ?? false
        let report = Report(
            ok: pandocFound && library != nil,
            tools: tools,
            latexPackages: packages,
            styleLibrary: library?.root.path,
            builtInStyles: library?.builtIn?.root.path,
            userStyles: library?.userFolder?.root.path,
            luaFilter: library?.luaFilter?.path,
            styles: library?.styles().map(\.name) ?? [],
            defaultStyle: StyleLibrary.defaultStyleName(),
            pdfEngine: PDFEngine.environmentDefault.rawValue,
            ghostty: Self.ghostty()?.path,
            app: OpenCommand.locateApp()?.path
        )

        if json {
            Output.json(report)
        } else {
            printHuman(report)
        }
        if !report.ok { throw CLIExit.missingDependency.exitCode }
    }

    private func printHuman(_ r: Report) {
        func row(_ mark: String, _ name: String, _ detail: String) {
            print("\(mark) \(name.padding(toLength: 14, withPad: " ", startingAt: 0)) \(detail)")
        }
        print("Tools")
        for t in r.tools {
            if let path = t.path {
                row("✓", t.name, "\(t.version ?? "(version unknown)")  —  \(path)")
            } else {
                row(t.required ? "✗" : "–", t.name, "not found (\(t.purpose))"
                    + (ToolInstall.hint(for: t.name).map { "  →  \($0.command)" } ?? ""))
            }
        }
        if r.tools.first(where: { $0.name == "mmdc" })?.found == false {
            print("  Without mmdc, ```mermaid blocks stay code in PDF and DOCX (HTML still draws them).")
        }

        print("\nLaTeX packages for the mdx styles")
        if r.latexPackages.isEmpty {
            print("– kpsewhich not found; packages not checked")
        } else {
            let missing = r.latexPackages.filter { !$0.found && !$0.lualatexOnly }
            let missingLua = r.latexPackages.filter { !$0.found && $0.lualatexOnly }
            row(missing.isEmpty ? "✓" : "✗", "xelatex", missing.isEmpty
                ? "all \(r.latexPackages.count - r.latexPackages.filter(\.lualatexOnly).count) present"
                : "missing: " + missing.map(\.package).joined(separator: " "))
            row(missing.isEmpty && missingLua.isEmpty ? "✓" : "✗", "lualatex", missingLua.isEmpty && missing.isEmpty
                ? "all present" : "missing: " + (missing + missingLua).map(\.package).joined(separator: " "))
            if !(missing + missingLua).isEmpty {
                print("  Install with: " + ToolInstall.latexPackagesCommand((missing + missingLua).map(\.package)))
            }
        }

        print("\nStyles")
        if r.styleLibrary != nil {
            row(r.builtInStyles == nil ? "✗" : "✓", "built in", r.builtInStyles ?? "missing from this build")
            if let user = r.userStyles {
                let exists = FileManager.default.fileExists(atPath: user)
                row(exists ? "✓" : "·", "yours", (user as NSString).abbreviatingWithTildeInPath + (exists ? "" : " (not made yet)"))
            }
            row(r.luaFilter == nil ? "✗" : "✓", "mdx.lua", r.luaFilter ?? "missing")
            row("✓", "styles", r.styles.joined(separator: " ") + "  (default \(r.defaultStyle))")
        } else {
            row("✗", "styles", "none: the built-in styles are missing from this build, and there is no folder of yours")
        }
        row("·", "PDF engine", r.pdfEngine + " ($PDF_ENGINE or xelatex)")

        print("\nApps")
        row(r.ghostty == nil ? "–" : "✓", "Ghostty", r.ghostty ?? "not found")
        row(r.app == nil ? "–" : "✓", Branding.productName, r.app ?? "not found (needed by `\(Branding.cliName) open`)")
    }

    static func ghostty() -> URL? {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.mitchellh.ghostty") { return url }
        for path in ["/Applications/Ghostty.app", NSHomeDirectory() + "/Applications/Ghostty.app"]
        where FileManager.default.fileExists(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return nil
    }
}
