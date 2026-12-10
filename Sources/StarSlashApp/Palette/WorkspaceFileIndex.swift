import Foundation
import Observation
import StarSlashCore

/// The list of workspace files for Quick Open (⌘P), built off the main actor and kept until the
/// file system changes. While a rebuild runs, the previous list stays usable.
@MainActor
@Observable
final class WorkspaceFileIndex {
    typealias Entry = (file: WorkspaceFile, candidate: FuzzyMatch.Candidate)

    private(set) var entries: [Entry] = []
    private(set) var truncated = false
    private(set) var isLoading = false
    /// Changes whenever `entries` does, so that lists derived from it can be cached.
    @ObservationIgnored private(set) var generation = 0
    @ObservationIgnored private var stale = true
    @ObservationIgnored private var task: Task<Void, Never>?

    /// The current workspace folders, for a list again after a change during a listing.
    @ObservationIgnored var roots: () -> [URL] = { [] }

    /// Called for FSEvents and root changes; the next `refreshIfNeeded` lists again (or, when a
    /// listing is running, it lists again once that one ends).
    func invalidate() { stale = true }

    func refreshIfNeeded(roots: [URL]) {
        guard stale, task == nil else { return }
        stale = false
        guard !roots.isEmpty else {
            entries = []
            truncated = false
            generation += 1
            return
        }
        isLoading = true
        task = Task {
            let listing = await Task.detached(priority: .userInitiated) { () -> (entries: [Entry], truncated: Bool)? in
                guard let listing = try? WorkspaceFiles.list(roots: roots) else { return nil }
                return (listing.files.map { ($0, FuzzyMatch.Candidate($0.displayPath)) }, listing.truncated)
            }.value
            if let listing {
                entries = listing.entries
                truncated = listing.truncated
                generation += 1
            }
            isLoading = false
            task = nil
            // Changed while listing: the list just made may already miss something.
            if stale { refreshIfNeeded(roots: self.roots()) }
        }
    }
}
