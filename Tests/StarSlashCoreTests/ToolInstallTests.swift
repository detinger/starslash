import Foundation
import Testing
@testable import StarSlashCore

@Suite struct ToolInstallTests {
    @Test func eachMissingProgramHasItsHomebrewCommand() {
        #expect(ToolInstall.hint(for: "pandoc")?.command == "brew install pandoc")
        #expect(ToolInstall.hint(for: "xelatex")?.command == "brew install --cask basictex")
        #expect(ToolInstall.hint(for: "lualatex")?.title == "LaTeX (lualatex)")
        #expect(ToolInstall.hint(for: "rsvg-convert")?.command == "brew install librsvg")
        #expect(ToolInstall.hint(for: "mmdc")?.command == "brew install mermaid-cli")
        #expect(ToolInstall.hint(for: "mmdc")?.optional == true)
        #expect(ToolInstall.hint(for: "pandoc")?.headline.hasPrefix("Pandoc isn’t installed") == true)
        // Part of macOS: nothing to install.
        #expect(ToolInstall.hint(for: "zip") == nil)
    }

    @Test func latexPackagesAreListedForTheEngine() {
        let packages = [
            LaTeXPackageStatus(package: "tcolorbox", file: "tcolorbox.sty", lualatexOnly: false, path: nil),
            LaTeXPackageStatus(package: "fontspec", file: "fontspec.sty", lualatexOnly: false, path: "/tex/fontspec.sty"),
            LaTeXPackageStatus(package: "luacolor", file: "luacolor.sty", lualatexOnly: true, path: nil),
        ]
        #expect(ToolInstall.latexPackagesHint(missing: packages, engine: "xelatex")?.command
                == "sudo tlmgr update --self && sudo tlmgr install tcolorbox")
        #expect(ToolInstall.latexPackagesHint(missing: packages, engine: "lualatex")?.command
                == "sudo tlmgr update --self && sudo tlmgr install tcolorbox luacolor")
        #expect(ToolInstall.latexPackagesHint(missing: Array(packages[1...1]), engine: "xelatex") == nil)
    }

    @Test func aFailedExportSaysWhatToInstall() {
        #expect(ToolInstall.hints(for: ExportError.missingTool("pandoc", hint: "")).map(\.command) == ["brew install pandoc"])
        let log = "Error producing PDF.\n! LaTeX Error: File `tcolorbox.sty' not found.\n\nType X to quit"
        let hints = ToolInstall.hints(for: ExportError.pandocFailed(exitCode: 43, log: log, command: ""))
        #expect(hints.map(\.command) == ["sudo tlmgr update --self && sudo tlmgr install tcolorbox"])
        #expect(hints.first?.headline == "LaTeX lacks the package tcolorbox, which the style uses.")
        // A file DependencyCheck knows by another package's name; one it doesn't, by its own.
        #expect(ToolInstall.missingLaTeXPackage(inLog: "File `longtable.sty' not found") == "tools")
        #expect(ToolInstall.missingLaTeXPackage(inLog: "File `fancyhdr.sty' not found") == "fancyhdr")
        #expect(ToolInstall.missingLaTeXPackage(inLog: "Undefined control sequence") == nil)
        #expect(ExportError.pandocFailed(exitCode: 43, log: log, command: "").errorDescription?
            .hasPrefix("LaTeX lacks the package tcolorbox") == true)
        #expect(ToolInstall.hints(for: ExportError.timedOut).isEmpty)
    }

    @Test func mdxLuasWarningsBecomeHints() {
        let warnings = [
            "mdx.lua: za Mermaid dijagrame u PDF-u i DOCX-u treba mermaid-cli (brew install mermaid-cli); dijagram ostaje prikazan kao kod.",
            "mdx.lua: za SVG sliku graf.svg treba rsvg-convert (brew install librsvg)",
        ]
        #expect(ToolInstall.hints(forWarnings: warnings).map(\.tool) == ["mmdc", "rsvg-convert"])
        #expect(ToolInstall.hints(forWarnings: ["[WARNING] Could not fetch resource"]).isEmpty)
    }
}
