import Foundation
import Observation
import StarSlashCore

/// State of the Search sidebar (⇧⌘F): query, options and the streamed results, and the Replace
/// field (⇧⌘H). Typing searches after a short pause; each new search cancels the previous one.
@MainActor
@Observable
final class SearchModel {
    var query = "" { didSet { if query != oldValue { schedule() } } }
    var options = WorkspaceSearch.Options() { didSet { if options != oldValue { schedule(immediately: true) } } }
    private(set) var results: [WorkspaceSearch.FileResult] = []
    private(set) var summary: WorkspaceSearch.Summary?
    private(set) var errorMessage: String?
    private(set) var isSearching = false
    /// Files whose matches are folded away.
    var collapsed: Set<URL> = []
    enum Field { case search, replace }
    /// The field to focus, set by a request and cleared by the sidebar once it has focused it
    /// (when it appears, or at once if it is shown). `focusRequest` changes with every request.
    var pendingFocus: Field?
    private(set) var focusRequest = 0

    var showsReplace = false
    var replacement = ""
    var isReplacing = false
    /// The last Replace or link update, which Edit ▸ Undo Replace (Undo Link Updates) puts back.
    var lastReplace: ReplaceRecord?

    struct ReplaceRecord {
        enum Kind { case replace, linkUpdate }
        var kind: Kind
        /// For menus: "Undo Replace", "Undo Link Updates".
        var title: String { kind == .replace ? "Replace" : "Link Updates" }
        struct BufferChange {
            weak var session: DocumentSession?
            let before: String
            let after: String
            let count: Int
        }
        var buffers: [BufferChange] = []
        var files: [WorkspaceReplace.Change] = []
        /// Files left unchanged, with the reason.
        var problems: [String] = []
        var count: Int { buffers.reduce(0) { $0 + $1.count } + files.reduce(0) { $0 + $1.count } }
        var fileCount: Int { buffers.count + files.count }
    }

    @ObservationIgnored var roots: () -> [URL] = { [] }
    /// Unsaved text of open documents, searched instead of the files on disk.
    @ObservationIgnored var openDocuments: () -> [URL: String] = { [:] }
    @ObservationIgnored private var task: Task<Void, Never>?

    func requestFocus() { pendingFocus = .search; focusRequest &+= 1 }
    func requestReplaceFocus() { pendingFocus = .replace; focusRequest &+= 1 }

    /// The search's matcher and the replace template, for showing replacements in the results.
    @ObservationIgnored private var previewKey: (String, WorkspaceSearch.Options, String)?
    @ObservationIgnored private var previewMatcher: (regex: NSRegularExpression, template: String)?

    /// What `match` becomes with the current replacement; nil when there is nothing to show.
    func replacementPreview(for match: WorkspaceSearch.Match) -> String? {
        guard showsReplace, !query.isEmpty else { return nil }
        if previewKey.map({ $0 != query || $1 != options || $2 != replacement }) ?? true {
            previewKey = (query, options, replacement)
            previewMatcher = (try? WorkspaceSearch.compile(query, options: options)).map {
                ($0, WorkspaceReplace.template(replacement, options: options))
            }
        }
        guard let matcher = previewMatcher else { return nil }
        if !options.regularExpression { return replacement }
        return WorkspaceReplace.preview(of: match.highlight, inLine: match.preview, regex: matcher.regex, template: matcher.template)
    }

    func refresh() { schedule(immediately: true) }

    func clear() {
        query = ""
        collapsed = []
    }

    func toggleAllCollapsed() {
        collapsed = collapsed.isEmpty ? Set(results.map(\.file.url)) : []
    }

    private func schedule(immediately: Bool = false) {
        task?.cancel()
        let query = self.query, options = self.options, roots = self.roots()
        guard !query.isEmpty, !roots.isEmpty else {
            results = []
            summary = nil
            errorMessage = nil
            isSearching = false
            return
        }
        isSearching = true
        task = Task {
            if !immediately {
                try? await Task.sleep(for: .milliseconds(250))
                if Task.isCancelled { return }
            }
            let open = openDocuments()
            // The old results stay until the first new batch arrives, so the list does not flash.
            var replaced = false
            do {
                for try await update in WorkspaceSearch.stream(.init(query: query, options: options, roots: roots, openDocuments: open)) {
                    if Task.isCancelled { return }
                    if !replaced {
                        replaced = true
                        results = []
                        collapsed = []
                        errorMessage = nil
                    }
                    switch update {
                    case .results(let batch): results += batch
                    case .finished(let finished): summary = finished
                    }
                }
            } catch {
                if Task.isCancelled || error is CancellationError { return }
                results = []
                summary = nil
                errorMessage = error.localizedDescription
            }
            if !Task.isCancelled { isSearching = false }
        }
    }
}
