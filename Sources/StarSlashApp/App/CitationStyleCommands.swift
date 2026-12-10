import AppKit
import StarSlashCore
import UniformTypeIdentifiers

/// Format ▸ Citation Style: the CSL styles in Zotero's styles folder, by title. Choosing one
/// copies it next to the document (unless it is there already) and names it in the front matter's
/// `csl:`, so the export finds it on any Mac. Pandoc's default is Chicago author-date.
extension WorkspaceModel {
    /// Lists the styles again (at launch and when the app becomes active).
    func reloadCitationStyles() {
        Task {
            let found = await Task.detached(priority: .utility) { CitationStyles.list(in: [CitationStyles.zoteroFolder]) }.value
            if found != citationStyles { citationStyles = found }
        }
    }

    /// The active document's `csl:` (or `citation-style:`) value.
    var currentCitationStyle: String? {
        guard let session = activeSession else { return nil }
        let frontMatter = frontMatters[session.id] ?? FrontMatter.split(session.text).0
        return frontMatter?.list(for: "csl").first ?? frontMatter?.list(for: "citation-style").first
    }

    /// Whether the active document names `style` (by file name, as `csl: apa` names `apa.csl`).
    func isCurrentCitationStyle(_ style: CitationStyles.Style) -> Bool {
        guard let current = currentCitationStyle else { return false }
        return Self.styleFileName(current) == style.url.lastPathComponent.lowercased()
    }

    /// The current style when it is not one of `citationStyles` (a style of the document's own).
    var otherCitationStyle: String? {
        guard let current = currentCitationStyle else { return nil }
        let name = Self.styleFileName(current)
        return citationStyles.contains { $0.url.lastPathComponent.lowercased() == name } ? nil : current
    }

    private static func styleFileName(_ value: String) -> String {
        let name = (value as NSString).lastPathComponent.lowercased()
        return name.contains(".") ? name : name + ".csl"
    }

    /// Names `style` in the active document's front matter, copying it next to the document
    /// first when it is elsewhere; nil goes back to Pandoc's default style.
    func useCitationStyle(_ style: URL?) {
        guard let session = activeSession else { return }
        guard let style else {
            setFrontMatterStyle(nil, in: session)
            return
        }
        let plan = CitationStyles.plan(for: style, document: session.url)
        guard let target = plan.copyTo else {
            setFrontMatterStyle(plan.value, in: session)
            return
        }
        Task {
            let result = await Task.detached(priority: .userInitiated) { Result { try CitationStyles.copy(style, to: target) } }.value
            switch result {
            case .success(let copied):
                if copied != target {
                    log("Copied the citation style “\(style.lastPathComponent)” as “\(copied.lastPathComponent)”: another file had its name.")
                } else {
                    log("Copied the citation style “\(style.lastPathComponent)” next to \(session.displayName).")
                }
                setFrontMatterStyle(copied.lastPathComponent, in: session)
            case .failure(let error):
                showError("Couldn’t use the citation style", error)
            }
        }
    }

    /// Format ▸ Citation Style ▸ Other…: any `.csl` file.
    func chooseCitationStyle() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if let csl = UTType(filenameExtension: "csl") { panel.allowedContentTypes = [csl] }
        panel.directoryURL = activeSession?.url.deletingLastPathComponent()
        panel.prompt = "Use Style"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            let info = await Task.detached(priority: .userInitiated) { CitationStyles.info(of: url) }.value
            guard let info else {
                showError("Couldn’t use the citation style", CitationStyleError.notAStyle(url.lastPathComponent))
                return
            }
            if info.isDependent {
                showError("Couldn’t use the citation style", CitationStyleError.dependent(url.lastPathComponent))
                return
            }
            useCitationStyle(url)
        }
    }

    /// Format ▸ Bibliography File…: a BibTeX, CSL JSON or CSL YAML file (a Zotero export) named
    /// in the front matter's `bibliography:`, as a path relative to the document, as Pandoc reads
    /// it. Replaces the files named before; one undo step.
    func chooseBibliography() {
        guard let session = activeSession else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = ["bib", "bibtex", "json", "yaml", "yml"].compactMap { UTType(filenameExtension: $0) }
        let folder = session.url.deletingLastPathComponent()
        let frontMatter = frontMatters[session.id] ?? FrontMatter.split(session.text).0
        panel.directoryURL = Citations.bibliographyFiles(in: frontMatter, documentFolder: folder).first?.deletingLastPathComponent() ?? folder
        panel.prompt = "Use Bibliography"
        guard panel.runModal() == .OK, let url = panel.url, activeSession === session else { return }
        let path = MarkdownLinks.relativePath(from: folder, to: url)
        _ = editors.format(in: session) { text, selection in
            FrontMatter.setting("bibliography", to: path, in: text, selection: selection)
        }
    }

    private func setFrontMatterStyle(_ value: String?, in session: DocumentSession) {
        // Through the editor, as one undo step; nothing when the style is already named.
        _ = editors.format(in: session) { text, selection in
            FrontMatter.setting("csl", to: value, removing: ["citation-style"], in: text, selection: selection)
        }
    }
}

enum CitationStyleError: LocalizedError {
    case notAStyle(String)
    case dependent(String)

    var errorDescription: String? {
        switch self {
        case .notAStyle(let name): "“\(name)” is not a CSL style."
        case .dependent(let name):
            "“\(name)” is a dependent style: it only names its parent style, which Pandoc would download. Choose the parent style instead."
        }
    }
}
