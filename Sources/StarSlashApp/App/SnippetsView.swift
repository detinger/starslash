import AppKit
import StarSlashCore
import SwiftUI

/// The user's snippets (`Snippets` in core), kept in `snippets.json` beside settings.json, in VS
/// Code's snippet format. Until the user changes the list, the starter snippets show and no file
/// is written; the first change writes them with it, so a removed one stays removed. A file that
/// cannot be read is never written over: the starter snippets show and the view says why, until
/// the file is fixed or set aside.
@MainActor
@Observable
final class SnippetStore {
    private(set) var list: [Snippet] = Snippets.defaults
    /// No file yet: the starter snippets.
    private(set) var isStarter = true
    /// Why the file could not be read; while set, nothing is saved.
    private(set) var loadError: String?
    private(set) var saveError: String?

    var fileURL: URL { AppSettings.folder.appendingPathComponent(Snippets.fileName) }

    @ObservationIgnored private var activationObserver: NSObjectProtocol?

    init() {
        load()
        // Picks up edits made in another editor or arriving through sync.
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.load() }
        }
    }

    func load() {
        let url = fileURL
        guard FileManager.default.fileExists(atPath: url.path) else {
            set(Snippets.defaults, starter: true)
            loadError = nil
            return
        }
        do {
            set(try Snippets.decode(Data(contentsOf: url)), starter: false)
            loadError = nil
        } catch {
            set(Snippets.defaults, starter: true)
            loadError = "\(url.lastPathComponent) could not be read (\(error.localizedDescription)). "
                + "The starter snippets show; the file is left as it is."
        }
    }

    private func set(_ snippets: [Snippet], starter: Bool) {
        if list != snippets { list = snippets }
        if isStarter != starter { isStarter = starter }
    }

    /// Writes `snippets` as the list; false (with `saveError`) when it could not.
    @discardableResult
    func save(_ snippets: [Snippet]) -> Bool {
        guard loadError == nil else {
            saveError = "Nothing was saved: \(fileURL.lastPathComponent) could not be read. Fix it, or set it aside."
            return false
        }
        do {
            try AppPaths.ensureDirectory(fileURL.deletingLastPathComponent())
            try Snippets.encode(snippets).write(to: fileURL, options: .atomic)
            set(Snippets.sorted(snippets), starter: false)
            saveError = nil
            return true
        } catch {
            saveError = "The snippets could not be saved to \(fileURL.path): \(error.localizedDescription)"
            return false
        }
    }

    /// The way out of an unreadable file: kept beside it as `snippets.json.unreadable-<date>`,
    /// then the starter snippets.
    func setAsideUnreadableFile() {
        guard loadError != nil, FileManager.default.fileExists(atPath: fileURL.path) else { return }
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let kept = fileURL.deletingLastPathComponent().appendingPathComponent("\(Snippets.fileName).unreadable-\(stamp)")
        do {
            try FileManager.default.moveItem(at: fileURL, to: kept)
        } catch {
            saveError = "The unreadable file could not be set aside (\(error.localizedDescription)); nothing was changed."
            return
        }
        load()
    }
}

/// A snippet being written in the editor sheet: `original` is the name of the one it changes
/// (nil: a new one).
struct SnippetDraft: Identifiable {
    let id = UUID()
    var original: String?
    var name: String
    var description: String
    var body: String
}

extension WorkspaceModel {
    /// Inserts `snippet` at the cursor of the active document, over the selection (which its
    /// `$TM_SELECTED_TEXT` holds), as one undo step; each new line takes the cursor line's
    /// indentation, and the first tabstop's text is selected.
    func insertSnippet(_ snippet: Snippet) {
        guard let session = activeSession else { NSSound.beep(); return }
        let inserted = editors.format(in: session) { text, selection in
            let lineStart = text.lineRange(for: NSRange(location: selection.location, length: 0)).location
            let lead = text.substring(with: NSRange(location: lineStart, length: selection.location - lineStart))
            let indent = String(lead.prefix { $0 == " " || $0 == "\t" })
            let body = indent.isEmpty ? snippet.body : snippet.body.replacingOccurrences(of: "\n", with: "\n" + indent)
            let expansion = Snippets.expand(body, context: Snippets.Context(
                selectedText: text.substring(with: selection), fileName: session.url.lastPathComponent))
            return MarkdownFormatting.Edit(
                range: selection, replacement: expansion.text,
                selection: NSRange(location: selection.location + expansion.selection.location, length: expansion.selection.length))
        }
        if inserted {
            editors.focus(session)
        } else {
            NSSound.beep()
        }
    }

    /// The editor sheet for a new snippet: its text is the editor's selection, if any.
    func beginNewSnippet() {
        var body = ""
        if let session = activeSession {
            let textView = editors.editor(for: session).textView
            let selection = textView.selectedRange()
            if selection.length > 0 { body = (textView.string as NSString).substring(with: selection) }
        }
        snippetDraft = SnippetDraft(original: nil, name: "", description: "", body: body)
    }

    func beginEditing(_ snippet: Snippet) {
        snippetDraft = SnippetDraft(original: snippet.name, name: snippet.name, description: snippet.description ?? "", body: snippet.body)
    }

    /// Saves `draft` (new, or replacing the one it was opened from); the problem when it can't.
    func saveSnippet(_ draft: SnippetDraft) -> String? {
        let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        var list = snippets.list
        let edited = draft.original.flatMap { original in list.firstIndex { $0.name == original } }
        let others = edited.map { index in list.enumerated().filter { $0.offset != index }.map(\.element) } ?? list
        if let problem = Snippets.problem(naming: name, among: others) { return problem }
        let description = draft.description.trimmingCharacters(in: .whitespacesAndNewlines)
        if let edited {
            list[edited].name = name
            list[edited].body = draft.body
            list[edited].description = description.isEmpty ? nil : description
        } else {
            list.append(Snippet(name: name, body: draft.body, description: description.isEmpty ? nil : description))
        }
        guard snippets.save(list) else { return snippets.saveError }
        log("Saved the snippet “\(name)” in \(snippets.fileURL.path).")
        return nil
    }

    func duplicateSnippet(_ snippet: Snippet) {
        var name = snippet.name + " copy"
        var number = 2
        while snippets.list.contains(where: { $0.name.compare(name, options: .caseInsensitive) == .orderedSame }) {
            name = "\(snippet.name) copy \(number)"
            number += 1
        }
        var copy = snippet
        copy.name = name
        snippets.save(snippets.list + [copy])
    }

    /// Asks, then removes `snippet` from the file.
    func deleteSnippet(_ snippet: Snippet) {
        let alert = NSAlert()
        alert.messageText = "Delete the snippet “\(snippet.name)”?"
        alert.informativeText = "It is removed from \(snippets.fileURL.lastPathComponent)."
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        removeSnippet(named: snippet.name)
    }

    func removeSnippet(named name: String) {
        if snippets.save(snippets.list.filter { $0.name != name }) {
            log("Deleted the snippet “\(name)”.")
        }
    }

    /// The starter snippets not in the list (by name), for bringing back removed ones.
    var missingStarterSnippets: [Snippet] {
        let names = Set(snippets.list.map { $0.name.lowercased() })
        return Snippets.defaults.filter { !names.contains($0.name.lowercased()) }
    }

    func addMissingStarterSnippets() {
        let missing = missingStarterSnippets
        guard !missing.isEmpty, snippets.save(snippets.list + missing) else { return }
        log("Added the starter snippets \(missing.map { "“\($0.name)”" }.joined(separator: ", ")).")
    }

    /// Shows snippets.json in Finder, writing the starter snippets first when there is no file.
    func showSnippetsFile() {
        if snippets.isStarter, snippets.loadError == nil, !FileManager.default.fileExists(atPath: snippets.fileURL.path) {
            snippets.save(snippets.list)
        }
        NSWorkspace.shared.activateFileViewerSelecting([snippets.fileURL])
    }
}

/// Sidebar view: the snippets by name; a click inserts one at the cursor.
struct SnippetsSidebar: View {
    @Environment(WorkspaceModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if Workbench.headerOnTop { header }
            if let problem = model.snippets.loadError ?? model.snippets.saveError {
                VStack(alignment: .leading, spacing: 6) {
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    if model.snippets.loadError != nil {
                        Button("Set the File Aside") { model.snippets.setAsideUnreadableFile() }
                            .help("Renames it to snippets.json.unreadable-<date> and starts again from the starter snippets")
                    }
                }
                .font(model.settings.font(12))
                .padding(.horizontal, 14)
                .padding(.bottom, 8)
            }
            List {
                ForEach(model.snippets.list) { snippet in
                    row(snippet)
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            Text(model.activeSession == nil
                 ? "Open a document to insert a snippet."
                 : "Click a snippet to insert it at the cursor. ${1:text} in a snippet is selected after inserting; $TM_SELECTED_TEXT is the selection.")
                .font(model.settings.font(11))
                .foregroundStyle(Color.themeSidebarText.opacity(0.65))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            // The macOS skin's actions, along the bottom (PaneHeader).
            if !Workbench.headerOnTop { header }
        }
    }

    private var header: some View {
        PaneHeader(title: "Snippets") {
            Button { model.beginNewSnippet() } label: {
                Image(systemName: "plus").font(model.settings.font(13))
            }
            .help("New Snippet (the editor’s selection becomes its text)")
            Menu {
                Button("New Snippet…") { model.beginNewSnippet() }
                Button("Add the Starter Snippets Back") { model.addMissingStarterSnippets() }
                    .disabled(model.missingStarterSnippets.isEmpty)
                Divider()
                Button("Show snippets.json in Finder") { model.showSnippetsFile() }
            } label: {
                Image(systemName: "ellipsis").font(model.settings.font(13))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("More")
        }
    }

    private func row(_ snippet: Snippet) -> some View {
        Button { model.insertSnippet(snippet) } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(snippet.name)
                    .font(model.settings.font(13, weight: .medium))
                    .foregroundStyle(Color.themeText)
                    .lineLimit(1)
                // What it is for when it says, else how it begins.
                Group {
                    if let description = snippet.description, !description.isEmpty {
                        Text(description).font(model.settings.font(11))
                    } else {
                        Text(Self.firstLine(of: snippet)).font(model.settings.font(11, design: .monospaced))
                    }
                }
                .foregroundStyle(Color.themeSidebarText.opacity(0.7))
                .lineLimit(1)
                .truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(model.activeSession == nil)
        .help(Self.preview(of: snippet))
        .contextMenu {
            Button("Insert") { model.insertSnippet(snippet) }.disabled(model.activeSession == nil)
            Button("Edit…") { model.beginEditing(snippet) }
            Button("Duplicate") { model.duplicateSnippet(snippet) }
            Divider()
            Button("Delete…", role: .destructive) { model.deleteSnippet(snippet) }
        }
        .accessibilityLabel(Text("Insert the snippet \(snippet.name)"))
    }

    /// The snippet's first lines, for the tooltip.
    static func preview(of snippet: Snippet) -> String {
        let lines = snippet.body.components(separatedBy: "\n")
        return lines.prefix(8).joined(separator: "\n") + (lines.count > 8 ? "\n…" : "")
    }

    /// The first line with something in it, as the row shows it.
    static func firstLine(of snippet: Snippet) -> String {
        let line = snippet.body.split(separator: "\n").first { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? ""
        return line.trimmingCharacters(in: .whitespaces)
    }
}

/// The sheet that writes a snippet: its name, what it is for, and its text.
struct SnippetEditorSheet: View {
    @Environment(WorkspaceModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var draft: SnippetDraft
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(draft.original == nil ? "New Snippet" : "Edit “\(draft.original ?? "")”").font(.title3.bold())
            Form {
                TextField("Name", text: $draft.name, prompt: Text("Front matter: report"))
                TextField("Description", text: $draft.description, prompt: Text("Optional: shown when the pointer rests on it"))
            }
            .formStyle(.columns)
            Text("Text").font(.headline)
            TextEditor(text: $draft.body)
                .font(.system(size: 13, design: .monospaced))
                .frame(minHeight: 220)
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.primary.opacity(0.15)))
            Text(verbatim: "${1:text} is selected after inserting, then $2…; $0 is where the cursor ends. $TM_SELECTED_TEXT is the selection, $TM_FILENAME_BASE the document’s name, $CURRENT_YEAR, $CURRENT_MONTH and $CURRENT_DATE today. \\$ is a dollar sign.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let problem {
                Text(problem).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    problem = model.saveSnippet(draft)
                    if problem == nil { dismiss() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(draft.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 520)
    }
}
