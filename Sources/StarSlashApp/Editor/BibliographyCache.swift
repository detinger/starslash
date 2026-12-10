import Foundation
import Observation
import StarSlashCore

/// Entries of the bibliography files that documents name, for citation completion. Files are
/// read and parsed off the main actor; the cached entries answer at once, and a file is checked
/// again (its modification date, off the main actor) when asked for after a few seconds, so an
/// export from Zotero shows up without reopening anything.
@MainActor
@Observable
final class BibliographyCache {
    private struct Loaded {
        var entries: [Citations.Entry]
        var modified: Date?
        var checked: Date
        /// Reads that failed in a row. The entries are kept after one (Zotero may be replacing
        /// the file just then) and dropped after a second.
        var failures = 0
    }

    @ObservationIgnored private var files: [URL: Loaded] = [:]
    @ObservationIgnored private var loading: Set<URL> = []
    /// Changes whenever some file's entries do, so lists built from them can be cached.
    private(set) var generation = 0 {
        didSet { onChange?() }
    }
    /// Called after `generation` changes (entries were loaded, changed or lost).
    @ObservationIgnored var onChange: (() -> Void)?
    /// Called with a file that could not be read (once per failure after a success or at first).
    @ObservationIgnored var onFailure: ((URL, any Error) -> Void)?

    private static let recheckInterval: TimeInterval = 5

    /// The entries of `urls` loaded so far, in order; starts loading the others.
    func entries(for urls: [URL]) -> [Citations.Entry] {
        refresh(urls)
        return urls.flatMap { files[$0]?.entries ?? [] }
    }

    /// Whether every one of `urls` has been read (or failed to be) at least once.
    func isLoaded(_ urls: [URL]) -> Bool {
        urls.allSatisfy { files[$0] != nil }
    }

    /// Loads files not loaded yet, and checks loaded ones that were last checked a while ago.
    func refresh(_ urls: [URL]) {
        let now = Date()
        for url in urls {
            if let loaded = files[url], now.timeIntervalSince(loaded.checked) < Self.recheckInterval { continue }
            load(url)
        }
    }

    private func load(_ url: URL) {
        guard !loading.contains(url) else { return }
        loading.insert(url)
        let known = files[url]?.modified
        Task {
            let outcome = await Task.detached(priority: .utility) { () -> Result<(entries: [Citations.Entry]?, modified: Date?), any Error> in
                do {
                    var fresh = url
                    fresh.removeAllCachedResourceValues()
                    let modified = try fresh.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                    if let known, known == modified { return .success((nil, modified)) }
                    return .success((try Citations.load(url), modified))
                } catch {
                    return .failure(error)
                }
            }.value
            loading.remove(url)
            switch outcome {
            case .success(let result):
                if let entries = result.entries {
                    files[url] = Loaded(entries: entries, modified: result.modified, checked: Date())
                    generation += 1
                } else {
                    files[url]?.checked = Date()
                    files[url]?.failures = 0
                }
            case .failure(let error):
                // Missing or unreadable: another try after the interval. A file read before keeps
                // its entries through one failure; then it has none.
                if var loaded = files[url], loaded.modified != nil, loaded.failures == 0 {
                    loaded.failures = 1
                    loaded.checked = Date()
                    files[url] = loaded
                    break
                }
                let hadEntries = files[url].map { !$0.entries.isEmpty || $0.modified != nil } ?? true
                if hadEntries { onFailure?(url, error) }
                // A first result (even none) or lost entries change what the document shows. The
                // entries go first: bumping the generation calls `onChange`, which reads them.
                let changed = files[url] == nil || files[url]?.entries.isEmpty == false
                files[url] = Loaded(entries: [], modified: nil, checked: Date(), failures: 2)
                if changed { generation += 1 }
            }
        }
    }
}
