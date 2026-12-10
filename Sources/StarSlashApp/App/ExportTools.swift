import AppKit
import StarSlashCore
import SwiftUI

/// What export finds on this Mac: the programs (`DependencyCheck`), the LaTeX packages the styles
/// load, and whether Homebrew is there to install what is missing.
struct ExportToolStatus: Equatable {
    var tools: [DependencyStatus] = []
    var packages: [LaTeXPackageStatus] = []
    var hasHomebrew = false

    func found(_ name: String) -> Bool { tools.first { $0.name == name }?.found ?? false }

    /// What is missing for `formats` of a document (or a deck: only its handout needs Pandoc),
    /// the optional programs only when `text` uses them (a Mermaid block, an SVG image).
    func hints(formats: [ExportFormat], isDeck: Bool, engine: PDFEngine, text: String) -> [ToolInstall.Hint] {
        var hints: [ToolInstall.Hint] = []
        func add(_ tool: String) { if !found(tool), let hint = ToolInstall.hint(for: tool) { hints.append(hint) } }
        let usesPandoc = isDeck ? formats.contains(.docx) : !formats.isEmpty
        guard usesPandoc else { return [] }
        add("pandoc")
        if !isDeck, formats.contains(.pdf) {
            add(engine.rawValue)
            if found(engine.rawValue), let packages = ToolInstall.latexPackagesHint(missing: self.packages, engine: engine.rawValue) {
                hints.append(packages)
            }
        }
        if !isDeck, formats.contains(.pdf) || formats.contains(.docx) {
            if text.contains("```mermaid") || text.contains("~~~mermaid") { add("mmdc") }
            if text.range(of: #"\.svg\b"#, options: [.regularExpression, .caseInsensitive]) != nil { add("rsvg-convert") }
        }
        return hints
    }
}

extension WorkspaceModel {
    /// Looks for Pandoc, LaTeX and the rest again, in the background (the Export pane appears, the
    /// app comes back after something was installed in Terminal, an export missed a program).
    func checkExportTools() {
        Task {
            let status = await Task.detached(priority: .utility) { () async -> ExportToolStatus in
                async let tools = DependencyCheck.tools()
                async let packages = DependencyCheck.latexPackages()
                var status = ExportToolStatus(tools: await tools, packages: await packages,
                                              hasHomebrew: ExecutableLocator.find("brew") != nil)
                #if DEBUG
                // Checks see the hints on a Mac that has everything: STARSLASH_DEBUG_MISSING_TOOLS=pandoc,mmdc.
                if let missing = ProcessInfo.processInfo.environment["STARSLASH_DEBUG_MISSING_TOOLS"] {
                    let names = Set(missing.split(separator: ",").map(String.init))
                    for index in status.tools.indices where names.contains(status.tools[index].name) { status.tools[index].path = nil }
                    if names.contains("latex-packages") {
                        for index in status.packages.indices where ["tcolorbox", "titlesec"].contains(status.packages[index].package) {
                            status.packages[index].path = nil
                        }
                    }
                    if names.contains("brew") { status.hasHomebrew = false }
                }
                #endif
                return status
            }.value
            if status != exportTools { exportTools = status }
        }
    }
}

/// The programs an export is missing, each with the command that installs it and a Copy button.
struct ToolHintsView: View {
    @Environment(WorkspaceModel.self) private var model
    var hints: [ToolInstall.Hint]
    /// Homebrew's own line when it is missing too.
    var showsHomebrew = true

    var body: some View {
        if !hints.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(hints) { hint in
                    ToolHintRow(hint: hint)
                }
                if showsHomebrew, model.exportTools?.hasHomebrew == false {
                    Text(.init("The `brew` commands need Homebrew, which isn’t installed: [brew.sh](\(ToolInstall.homebrewURL.absoluteString)) shows how to install it."))
                    .fixedSize(horizontal: false, vertical: true)
                    .font(model.settings.font(11))
                    .foregroundStyle(Color.themeSidebarText.opacity(0.75))
                }
            }
        }
    }
}

struct ToolHintRow: View {
    @Environment(WorkspaceModel.self) private var model
    var hint: ToolInstall.Hint
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Label {
                Text(hint.headline)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: hint.optional ? "info.circle" : "exclamationmark.triangle")
            }
            .foregroundStyle(hint.optional ? Color.themeSidebarText : Color.orange)
            HStack(alignment: .center, spacing: 8) {
                Text(hint.command)
                    .font(model.settings.font(11, design: .monospaced))
                    .foregroundStyle(Color.themeText)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.07)))
                Button(copied ? "Copied" : "Copy") { copy() }
                    .help("Copies the command, to paste into Terminal")
            }
            if let note = hint.note {
                Text(note)
                    .font(model.settings.font(11))
                    .foregroundStyle(Color.themeSidebarText.opacity(0.75))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(hint.command, forType: .string)
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(2))
            copied = false
        }
    }
}
