import AppKit
import StarSlashCore
import SwiftUI

/// The Search sidebar (⇧⌘F): a query field with match-case, whole-word and regex toggles, and
/// the matches grouped by file. Clicking a match opens the file with the match selected. The
/// chevron (or ⇧⌘H) shows the Replace field; results then show what each match becomes.
struct SearchSidebar: View {
    @Environment(WorkspaceModel.self) private var model
    @FocusState private var fieldFocused: Bool
    @FocusState private var replaceFocused: Bool

    var body: some View {
        @Bindable var search = model.search
        VStack(alignment: .leading, spacing: 0) {
            if Workbench.headerOnTop { header }

            HStack(alignment: .top, spacing: 2) {
                Button { search.showsReplace.toggle() } label: {
                    Image(systemName: search.showsReplace ? "chevron.down" : "chevron.right")
                        .font(model.settings.font(10, weight: .semibold))
                        .foregroundStyle(Color.themeIcon)
                        .frame(width: 16, height: 24 * model.settings.zoom)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(search.showsReplace ? "Hide Replace" : model.keys.label("Show Replace", "view.replace"))
                .accessibilityLabel("Toggle Replace")

                VStack(spacing: 6) {
                    HStack(spacing: 4) {
                        if Workbench.native {
                            Image(systemName: "magnifyingglass").foregroundStyle(Color.themeIcon)
                                .accessibilityHidden(true)
                        }
                        TextField("Search", text: $search.query)
                            .textFieldStyle(.plain)
                            .focused($fieldFocused)
                            .onSubmit { search.refresh() }
                            .onExitCommand { search.clear() }
                            .accessibilityLabel("Search in workspace")
                        OptionToggle(label: "Aa", help: "Match Case", isOn: $search.options.caseSensitive)
                        OptionToggle(label: "ab", help: "Match Whole Word", isOn: $search.options.wholeWord, underlined: true)
                        OptionToggle(label: ".*", help: "Use Regular Expression", isOn: $search.options.regularExpression)
                    }
                    .modifier(FieldBox(focused: fieldFocused))

                    if search.showsReplace {
                        HStack(spacing: 4) {
                            TextField("Replace", text: $search.replacement)
                                .textFieldStyle(.plain)
                                .focused($replaceFocused)
                                .onExitCommand { search.showsReplace = false; fieldFocused = true }
                                .accessibilityLabel("Replace with")
                                .help(search.options.regularExpression ? "Replace with: $1 inserts a group, \\n a new line, \\t a tab" : "Replace with")
                            Button("Replace All") { model.replaceInSearchResults() }
                                .buttonStyle(.borderless)
                                .font(model.settings.font(11))
                                .disabled(search.results.isEmpty || search.isSearching || search.isReplacing)
                                .help("Replace all matches in the files listed")
                        }
                        .modifier(FieldBox(focused: replaceFocused))
                    }
                }
            }
            .font(model.settings.font(13))
            .padding(.leading, 4)
            .padding(.trailing, 10)

            if let record = search.lastReplace {
                HStack(spacing: 6) {
                    Text("\(record.kind == .replace ? "Replaced" : "Updated links:") \(record.count.formatted()) in \(record.fileCount.formatted()) \(record.fileCount == 1 ? "file" : "files").").font(model.settings.font(11))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button("Undo") { model.undoLastReplace() }
                        .buttonStyle(.borderless)
                        .disabled(search.isReplacing)
                    Button { search.lastReplace = nil } label: { Image(systemName: "xmark").font(model.settings.font(11)) }
                        .buttonStyle(.borderless)
                        .help("Dismiss")
                }
                .font(model.settings.font(11))
                .foregroundStyle(Color.themeSidebarText.opacity(0.8))
                .padding(.horizontal, 14)
                .padding(.top, 8)
            }

            status
                .font(model.settings.font(11))
                .foregroundStyle(Color.themeSidebarText.opacity(0.65))
                .padding(.horizontal, 14)
                .padding(.top, 8)
                .padding(.bottom, 4)

            List {
                ForEach(search.results) { fileResult in
                    DisclosureGroup(isExpanded: expansion(fileResult.file.url)) {
                        ForEach(fileResult.matches) { match in
                            MatchRow(match: match, replacement: search.replacementPreview(for: match)) {
                                model.openDocument(fileResult.file.url, line: match.line, column: match.column, length: match.length)
                            }
                        }
                        if fileResult.truncated {
                            Text("More matches in this file are not shown")
                                .font(model.settings.font(11))
                                .foregroundStyle(Color.themeSidebarText.opacity(0.5))
                        }
                    } label: {
                        FileHeaderRow(result: fileResult)
                            .contextMenu {
                                Button("Open") { model.openDocument(fileResult.file.url) }
                                Button("Replace in This File…") { model.replaceInSearchResults(only: fileResult.file.url) }
                                .disabled(!search.showsReplace || search.isSearching || search.isReplacing)
                            }
                    }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .font(model.settings.font(13))
            // The macOS skin's actions, along the bottom (PaneHeader).
            if !Workbench.headerOnTop { header }
        }
        .onAppear { applyFocus(appearing: true) }
        .onChange(of: search.focusRequest) { _, _ in applyFocus(appearing: false) }
    }

    @ViewBuilder
    private var header: some View {
        let search = model.search
        PaneHeader(title: "Search") {
            Button { search.refresh() } label: { Image(systemName: "arrow.clockwise") }
                .help("Search Again")
                .disabled(search.query.isEmpty)
            Button { search.toggleAllCollapsed() } label: { Image(systemName: "chevron.up.chevron.down") }
                .help(search.collapsed.isEmpty ? "Collapse All" : "Expand All")
                .disabled(search.results.isEmpty)
            Button { search.clear() } label: { Image(systemName: "xmark.circle") }
                .help("Clear Search")
                .disabled(search.query.isEmpty)
        }
    }

    /// Focuses the requested field once; with no request, an empty search field when the
    /// sidebar appears.
    private func applyFocus(appearing: Bool) {
        let search = model.search
        switch search.pendingFocus {
        case .replace where search.showsReplace: replaceFocused = true
        case .some: fieldFocused = true
        case nil: if appearing && search.query.isEmpty { fieldFocused = true }
        }
        search.pendingFocus = nil
    }

    @ViewBuilder
    private var status: some View {
        let search = model.search
        if model.roots.isEmpty {
            Text("Open a folder to search its files.")
        } else if let error = search.errorMessage {
            Text(error).foregroundStyle(.orange)
        } else if search.query.isEmpty {
            Text("Searches Markdown and text files in the open folders.")
        } else if let summary = search.summary, !search.isSearching {
            Text(Self.describe(summary)).fixedSize(horizontal: false, vertical: true)
        } else {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text("Searching…")
            }
        }
    }

    static func describe(_ summary: WorkspaceSearch.Summary) -> String {
        var text = summary.matches == 0
            ? "No results in \(summary.filesSearched.formatted()) files."
            : "\(summary.matches.formatted()) \(summary.matches == 1 ? "result" : "results") in \(summary.filesWithMatches.formatted()) \(summary.filesWithMatches == 1 ? "file" : "files")."
        if summary.truncated { text += " The search stopped at a limit; narrow the query to see everything." }
        if summary.skippedCloudOnly > 0 { text += " \(summary.skippedCloudOnly.formatted()) iCloud-only files were not searched (open them to download)." }
        if summary.skippedLarge > 0 { text += " \(summary.skippedLarge.formatted()) very large files were skipped." }
        return text
    }

    private func expansion(_ url: URL) -> Binding<Bool> {
        Binding(
            get: { !model.search.collapsed.contains(url) },
            set: { expanded in
                if expanded { model.search.collapsed.remove(url) } else { model.search.collapsed.insert(url) }
            }
        )
    }
}

/// The rounded box around the search and replace fields.
private struct FieldBox: ViewModifier {
    let focused: Bool

    func body(content: Content) -> some View {
        if Workbench.native {
            // A Mac search field: a filled rounded field, the focus ring in the accent colour.
            let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
            content
                .padding(.leading, 8)
                .padding(.trailing, 4)
                .padding(.vertical, 5)
                .background(Color.primary.opacity(0.07), in: shape)
                .overlay(shape.strokeBorder(Color.themeAccent.opacity(focused ? 0.55 : 0), lineWidth: 2))
        } else {
            content
                .padding(.leading, 8)
                .padding(.trailing, 4)
                .padding(.vertical, 4)
                .background(Color.themeBackground, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(focused ? Color.themeAccent.opacity(0.7) : Color.themePaneBorder, lineWidth: 1))
        }
    }
}

/// A small text toggle inside the search field, as in VS Code ("Aa", "ab", ".*").
private struct OptionToggle: View {
    @Environment(WorkspaceModel.self) private var model
    let label: String
    let help: String
    @Binding var isOn: Bool
    var underlined = false

    var body: some View {
        Button { isOn.toggle() } label: {
            Text(label)
                .underline(underlined)
                .font(model.settings.font(11, weight: .semibold).monospaced())
                .foregroundStyle(isOn ? (Workbench.native ? Color.themeAccent : Color.themeText) : Color.themeIcon)
                .frame(width: 22 * model.settings.zoom, height: 18 * model.settings.zoom)
                // The macOS skin: an accent tint while on, as a Mac toggle button; no outline.
                .background(isOn ? Color.themeAccent.opacity(Workbench.native ? 0.15 : 0.3) : .clear,
                            in: RoundedRectangle(cornerRadius: Workbench.native ? 5 : 3, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(isOn && !Workbench.native ? Color.themeAccent.opacity(0.8) : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

private struct FileHeaderRow: View {
    @Environment(WorkspaceModel.self) private var model
    let result: WorkspaceSearch.FileResult

    var body: some View {
        let path = result.file.displayPath
        let folder = (path as NSString).deletingLastPathComponent
        HStack(spacing: 6) {
            Image(systemName: result.file.isMarkdown ? "doc.text" : "doc").font(model.settings.font(13))
                .foregroundStyle(Color.themeSidebarText.opacity(0.7))
            Text(result.file.name).font(model.settings.font(13)).lineLimit(1)
                .foregroundStyle(Color.themeSidebarText)
            Text(folder).lineLimit(1).truncationMode(.head)
                .font(model.settings.font(11))
                .foregroundStyle(Color.themeSidebarText.opacity(0.5))
            Spacer(minLength: 4)
            Text("\(result.matches.count)\(result.truncated ? "+" : "")")
                .font(model.settings.font(10, weight: .semibold).monospacedDigit())
                .foregroundStyle(Color.themeText)
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(Color.themePaneBorder, in: Capsule())
        }
        .help(result.file.url.path)
    }
}

private struct MatchRow: View {
    @Environment(WorkspaceModel.self) private var model
    let match: WorkspaceSearch.Match
    /// What the match becomes, while the Replace field is shown.
    var replacement: String?
    let open: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(match.line)")
                .font(model.settings.font(10.5).monospacedDigit())
                .foregroundStyle(Color.themeSidebarText.opacity(0.45))
                .frame(minWidth: 22 * model.settings.zoom, alignment: .trailing)
            Text(attributedPreview).font(model.settings.font(12)).lineLimit(1)
                .foregroundStyle(Color.themeSidebarText.opacity(0.85))
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
        .help("Line \(match.line), column \(match.column)")
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: "Open", open)
    }

    private var attributedPreview: AttributedString {
        var text = AttributedString(match.preview)
        guard let range = Range(match.highlight, in: match.preview), let attributed = Range(range, in: text) else { return text }
        if let replacement {
            // As in VS Code: the match struck through, then what replaces it.
            text[attributed].strikethroughStyle = .single
            text[attributed].backgroundColor = Color.red.opacity(0.25)
            var inserted = AttributedString(replacement.replacingOccurrences(of: "\n", with: "↵"))
            inserted.backgroundColor = Color.green.opacity(0.25)
            inserted.foregroundColor = Color.themeText
            text.insert(inserted, at: attributed.upperBound)
        } else {
            text[attributed].backgroundColor = Color.themeAccent.opacity(0.35)
            text[attributed].foregroundColor = Color.themeText
        }
        return text
    }
}
