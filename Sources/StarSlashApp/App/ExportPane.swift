import AppKit
import StarSlashCore
import SwiftUI

/// Sidebar view: export the active buffer (an immutable snapshot, not the file on disk) through
/// Pandoc with the user's mdx style library (docs/decisions/0003).
struct ExportPane: View {
    @Environment(WorkspaceModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // (No header in the macOS skin: there are no actions.)
            PaneHeader(title: "Export") { EmptyView() }
            if let session = model.activeSession {
                // A new form per document, so a chosen destination never carries over to another file.
                ExportForm(session: session).id(session.id)
            } else {
                Text("No document open")
                    .font(model.settings.font(13))
                    .foregroundStyle(Color.themeSidebarText.opacity(0.6))
                    .padding(.horizontal, 14)
                Spacer()
            }
        }
    }
}

private struct ExportForm: View {
    @Environment(WorkspaceModel.self) private var model
    /// A popup's title is drawn in its items' font: zoomed like the labels around it.
    private var itemFont: Font { model.settings.font(13) }
    let session: DocumentSession

    /// The ticked formats (`ExportSet`), PDF until changed.
    @AppStorage("export.formats") private var storedFormats = "pdf"
    /// A Marp deck's: its slides as PDF and HTML, its Word handout (`.docx`).
    @AppStorage("export.deckFormats") private var storedDeckFormats = "pdf"
    @AppStorage("export.engine") private var engine: PDFEngine = .environmentDefault
    /// "" = from the note (mdx-style) or the library's default; starts as the preview's style.
    @State private var styleName: String = ""
    /// The preview's style was just set by a pick here: its change, coming back, keeps the pick.
    @State private var pickedHere = false
    /// Save to: the files' folder and name, without the extension (nil: beside the document).
    @State private var chosenBase: URL?
    /// The one file the save panel has already asked about replacing.
    @State private var confirmedFile: URL?
    @State private var job: Task<Void, Never>?
    @State private var progress: String?
    @State private var results: [Result] = []

    /// One format's outcome, listed under the button.
    private struct Result: Identifiable {
        let id = UUID()
        let format: ExportFormat
        let output: URL?
        let message: String
        /// What to install for what went wrong or was left out (a program, a LaTeX package).
        var hints: [ToolInstall.Hint] = []
    }

    /// A Marp deck exports its slides (and a handout), not a document.
    private var isDeck: Bool { model.activeDeckTheme != nil }
    private var formats: [ExportFormat] { ExportSet.formats(from: isDeck ? storedDeckFormats : storedFormats) }
    private func setFormats(_ formats: [ExportFormat]) {
        if isDeck { storedDeckFormats = ExportSet.stored(formats) } else { storedFormats = ExportSet.stored(formats) }
    }
    private func label(_ format: ExportFormat) -> String {
        isDeck ? format.deckDisplayName : format.displayName
    }
    /// The handout's style: the deck theme's when it is a library style, else the default.
    private var handoutStyle: String? { model.handoutStyleName(theme: model.activeDeckTheme) }
    /// The library is needed for a document, and for a deck's handout only.
    private var needsLibrary: Bool { !isDeck || formats.contains(.docx) }
    /// Styles that can write every ticked format.
    private var styles: [ExportStyle] {
        let formats = formats
        return model.styleLibrary?.styles().filter { style in formats.allSatisfy(style.supports) } ?? []
    }
    private var base: URL { chosenBase ?? ExportSet.defaultBase(for: session.url) }
    private var destinations: [URL] { ExportSet.outputs(base: base, formats: formats) }

    /// The choices first, in a scroll view; the Export button and what it did stay in view below.
    var body: some View {
        ScrollView {
            choices
                .padding(.horizontal, 14)
                .padding(.bottom, 14)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            actions
                .padding(14)
                // Scrolled choices pass under it: the pane's own surface in Obsidianite, a bar's in macOS.
                .background(AppTheme.skin == .native ? AnyShapeStyle(.bar) : AnyShapeStyle(Color.themeBackground))
                .overlay(alignment: .top) { Divider() }
        }
        .font(model.settings.font(12))
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: storedFormats) { if !styles.contains(where: { $0.name == styleName }) { styleName = "" } }
        // What the preview shows is what is exported: its style, picked in the sidebar, is chosen here
        // too (when it can write every ticked format), and follows a new pick; one picked here is
        // the preview's too (`pick`).
        .onAppear {
            followPreviewStyle()
            model.checkExportTools()
        }
        .onChange(of: model.previewStyleName) {
            if pickedHere { pickedHere = false } else { followPreviewStyle() }
        }
        // Back from Terminal, where something may have been installed.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.checkExportTools()
        }
    }

    private var choices: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(session.displayName)
                .font(model.settings.font(13, weight: .semibold))
                .foregroundStyle(Color.themeText)
                .lineLimit(1)
                .truncationMode(.middle)
                .help("Exports the text in the editor, including unsaved edits.")
            if isDeck {
                Text("A Marp deck: its slides are exported as they show in the preview.")
                    .foregroundStyle(Color.themeSidebarText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            field("Formats", labels: true) {
                VStack(alignment: .leading, spacing: 4) {
                    // A deck's slides first, its handout after them.
                    ForEach(isDeck ? [.pdf, .html, .docx] : ExportFormat.allCases) { format in
                        let ticked = formats.contains(format)
                        Toggle(label(format), isOn: Binding(
                            get: { ticked },
                            set: { setFormats(ExportSet.setting(format, $0, in: formats)) }))
                            .toggleStyle(.checkbox)
                            .font(itemFont)
                            .foregroundStyle(Color.themeText)
                            // At least one stays ticked.
                            .disabled(ticked && formats.count == 1)
                    }
                }
            }
            // What the ticked formats need and this Mac lacks, before anything else.
            if let status = model.exportTools {
                ToolHintsView(hints: status.hints(formats: formats, isDeck: isDeck, engine: engine, text: session.text))
            }
            if isDeck {
                field("Theme") {
                    VStack(alignment: .leading, spacing: 6) {
                        DeckThemeGrid(minimumWidth: 88, compact: true)
                        Text("Written into the deck (theme:).")
                            .foregroundStyle(Color.themeSidebarText.opacity(0.75))
                        if formats.contains(.docx) {
                            Text(handoutStyle.map { "The handout uses the “\($0)” style, as the theme does." }
                                 ?? "The handout uses the \(model.styleLibrary?.resolveStyle(explicit: nil, frontMatter: FrontMatter.split(session.text).0).map { "“\($0.name)”" } ?? "default") style: the theme isn’t one of the export styles.")
                                .foregroundStyle(Color.themeSidebarText.opacity(0.75))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            } else if model.styleLibrary != nil {
                field("Style") {
                    VStack(alignment: .leading, spacing: 8) {
                        StyleCardGrid(choices: styleChoices, selected: styleName.isEmpty ? nil : styleName,
                                      minimumWidth: 88, compact: true) { pick($0) }
                        StylesFolderNote()
                    }
                }
            }
            if !isDeck, formats.contains(.pdf) {
                field("PDF engine") {
                    Picker("PDF engine", selection: $engine) {
                        ForEach(PDFEngine.allCases) { Text($0.rawValue).font(itemFont).tag($0) }
                    }
                }
            }
            field("Save to") {
                VStack(alignment: .leading, spacing: 6) {
                    Text((base.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath)
                        .lineLimit(2)
                        .truncationMode(.head)
                        .foregroundStyle(Color.themeSidebarText)
                        .help(base.deletingLastPathComponent().path)
                    Text(destinations.map(\.lastPathComponent).joined(separator: ", "))
                        .foregroundStyle(Color.themeText)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Choose…") { chooseDestination() }
                }
            }

            if model.styleLibrary == nil, needsLibrary {
                Label("No export styles: this build has no built-in ones, and your styles folder has none.",
                      systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: 10) {
            if job != nil {
                HStack {
                    ProgressView().controlSize(.small)
                    if let progress { Text(progress).foregroundStyle(Color.themeSidebarText) }
                    Spacer()
                    Button("Cancel Export") { job?.cancel() }
                }
            } else {
                Button { start() } label: {
                    Text(formats.count == 1 ? "Export" : "Export \(formats.count) Files").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.styleLibrary == nil && needsLibrary)
            }

            ForEach(results) { result in
                VStack(alignment: .leading, spacing: 4) {
                    Text(result.message)
                        .foregroundStyle(result.output == nil ? Color.orange : Color.themeSidebarText)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                    if let output = result.output {
                        HStack {
                            Button("Open") { NSWorkspace.shared.open(output) }
                            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([output]) }
                        }
                    }
                    ToolHintsView(hints: result.hints)
                }
            }
        }
    }

    /// The error as the pane shows it: with an install hint below, LaTeX's whole log would bury
    /// it (the Output panel has the log).
    private static func summary(of error: Error, hints: [ToolInstall.Hint]) -> String {
        guard !hints.isEmpty else { return error.localizedDescription }
        switch error {
        case ExportError.missingTool(let tool, _): return "\(tool) was not found."
        case ExportError.pandocFailed: return "LaTeX stopped: a package the style uses is missing (the log is in the Output panel)."
        default: return error.localizedDescription
        }
    }

    /// A style picked here is the preview's too, so the preview shows what is exported; the first
    /// card's (the note's style or the library's default) as the style it comes to.
    private func pick(_ name: String?) {
        styleName = name ?? ""
        let shown = name ?? model.styleLibrary?.resolveStyle(explicit: nil, frontMatter: FrontMatter.split(session.text).0)?.name
        guard let shown, shown != model.previewStyleName else { return }
        pickedHere = true
        model.setPreviewStyle(shown)
    }

    private func followPreviewStyle() {
        guard let name = model.previewStyleName, styles.contains(where: { $0.name == name }) else { return }
        styleName = name
    }

    /// `labels`: the controls keep their own labels (the tick boxes); a popup's would repeat the title.
    private func field(_ title: String, labels: Bool = false, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(model.settings.font(11, weight: .semibold))
                .foregroundStyle(Color.themeSidebarText)
            content()
                .labelsVisibility(labels ? .visible : .hidden)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// The style used when none is picked (the note's `mdx-style:`, else the library's default),
    /// then the styles that can write every ticked format.
    private var styleChoices: [StyleCardChoice] {
        let frontMatter = FrontMatter.split(session.text).0
        let resolved = model.styleLibrary?.resolveStyle(explicit: nil, frontMatter: frontMatter)
        let title = if let fromNote = frontMatter?.value(for: "mdx-style") {
            "From note (\(fromNote))"
        } else {
            resolved.map { "Default (\($0.name))" } ?? "Default"
        }
        return [StyleCardChoice(title: title, name: nil, picture: resolved?.css.map(StyleCardChoice.Picture.style) ?? .none)]
            + styles.map(StyleCardChoice.choice)
    }

    /// One format: the file itself. Several: a folder and a name, each format adding its extension.
    private func chooseDestination() {
        let panel = NSSavePanel()
        if formats.count == 1, let only = destinations.first {
            panel.nameFieldStringValue = only.lastPathComponent
        } else {
            panel.nameFieldStringValue = base.lastPathComponent
            panel.message = "Saved as " + formats.map { "“name.\($0.fileExtension)”" }.joined(separator: ", ") + " in the folder you choose."
            panel.prompt = "Choose"
        }
        panel.directoryURL = base.deletingLastPathComponent()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        chosenBase = ExportSet.base(forChosen: url)
        // NSSavePanel has confirmed replacing this one file if it exists; the others are asked about.
        confirmedFile = url.standardizedFileURL
    }

    private func start() {
        let formats = formats
        let destinations = destinations
        // Files that would be replaced and were not confirmed already: asked about once, together.
        let existing = destinations.filter {
            $0.standardizedFileURL != confirmedFile && FileManager.default.fileExists(atPath: $0.path)
        }
        if !existing.isEmpty {
            let names = existing.map { "“\($0.lastPathComponent)”" }
            let alert = NSAlert()
            alert.messageText = "Replace " + (names.count == 1 ? names[0] : names.dropLast().joined(separator: ", ") + " and " + names.last!) + "?"
            alert.informativeText = (existing.count == 1 ? "A file with this name already exists" : "Files with these names already exist")
                + " in \(base.deletingLastPathComponent().path)."
            alert.addButton(withTitle: "Replace")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        let replacing = Set(existing.map(\.standardizedFileURL)).union(confirmedFile.map { [$0] } ?? [])
        let text = session.text
        let deck = isDeck
        let chosenStyle = deck ? handoutStyle : (styleName.isEmpty ? nil : styleName)
        let requests = zip(formats, destinations).map { format, output in
            ExportRequest(
                sourceURL: session.url,
                sourceText: text,
                format: format,
                styleName: chosenStyle,
                pdfEngine: engine,
                outputURL: output,
                // Only what was agreed to: a file that appears meanwhile is not replaced.
                overwrite: replacing.contains(output.standardizedFileURL)
            )
        }
        let library = model.styleLibrary
        results = []
        // Not tied to the view: switching the sidebar away lets the export finish; its result is
        // also written to the Output panel.
        job = Task {
            defer { job = nil; progress = nil }
            var done: [ExportRequest] = []
            for (index, request) in requests.enumerated() {
                guard !Task.isCancelled else { break }
                progress = requests.count == 1 ? "Exporting…" : "\(label(request.format)) (\(index + 1) of \(requests.count))…"
                do {
                    if deck {
                        let (output, message) = try await model.exportDeck(request)
                        results.append(Result(format: request.format, output: output, message: message))
                        done.append(request)
                        continue
                    }
                    let prepared = try await Task.detached { try PandocExporter.prepare(request, library: library) }.value
                    model.log("$ \(prepared.displayCommand)")
                    let outcome = try await PandocExporter.run(prepared)
                    if !outcome.log.isEmpty { model.log(outcome.log) }
                    model.log("Exported \(outcome.outputURL.path) in \(outcome.duration.formatted(.units(allowed: [.seconds, .milliseconds], width: .abbreviated)))")
                    results.append(Result(format: request.format, output: outcome.outputURL,
                                          message: "Saved \(outcome.outputURL.lastPathComponent).",
                                          hints: ToolInstall.hints(forWarnings: outcome.warnings)))
                    done.append(request)
                } catch ExportError.cancelled {
                    results.append(Result(format: request.format, output: nil, message: "Export cancelled."))
                    model.log("Export cancelled.")
                    break
                } catch {
                    // The other formats still run.
                    let hints = ToolInstall.hints(for: error)
                    results.append(Result(format: request.format, output: nil,
                                          message: "\(label(request.format)): \(Self.summary(of: error, hints: hints))",
                                          hints: hints))
                    model.log(error.localizedDescription, error: true)
                    if !hints.isEmpty { model.checkExportTools() }
                }
            }
            if !done.isEmpty { model.rememberExports(done) }
        }
    }
}
