import Foundation
import Observation
import StarSlashCore

/// Git status of the workspace folders, for the explorer's letters (M, A, D, R, U, !) and the
/// branch in the status bar. Refreshed off the main actor, debounced, after file system changes,
/// when the app becomes active and when the folders change. Read-only: it never runs a Git
/// command that changes anything.
@MainActor
@Observable
final class GitState {
    private(set) var repositories: [GitStatus.Repository] = []
    /// Each repository's stashes (by root path), newest first.
    private(set) var stashes: [String: [GitStash.Entry]] = [:]
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var git: URL??

    /// Lists the status again after `delay` (later calls within it restart the wait).
    func refresh(roots: [URL], delay: Duration = .milliseconds(800)) {
        task?.cancel()
        task = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            guard let executable = await executable() else {
                if !repositories.isEmpty { repositories = [] }
                return
            }
            let (found, stashLists) = await Task.detached(priority: .utility) { () -> ([GitStatus.Repository], [String: [GitStash.Entry]]) in
                var result: [GitStatus.Repository] = []
                var stashLists: [String: [GitStash.Entry]] = [:]
                for root in roots {
                    guard let repository = try? await GitStatus.status(of: root, git: executable) else { continue }
                    if !result.contains(where: { $0.root == repository.root }) {
                        result.append(repository)
                        stashLists[repository.root.path] = (try? await GitStash.list(in: repository.root, git: executable)) ?? []
                    }
                }
                return (result, stashLists)
            }.value
            guard !Task.isCancelled else { return }
            if found != repositories { repositories = found }
            if stashLists != stashes { stashes = stashLists }
        }
    }

    /// The git to use (found once), or nil.
    func executable() async -> URL? {
        if git == nil { git = .some(await GitStatus.gitExecutable()) }
        return git ?? nil
    }

    func repository(for url: URL) -> GitStatus.Repository? {
        let path = url.standardizedFileURL.path
        // The deepest repository containing the file (a nested repository wins).
        return repositories.filter { path == $0.root.path || path.hasPrefix($0.root.path.hasSuffix("/") ? $0.root.path : $0.root.path + "/") }
            .max { $0.root.path.count < $1.root.path.count }
    }

    func change(for url: URL) -> GitStatus.Change? {
        repository(for: url)?.change(for: url)
    }

    func containsChanges(in folder: URL) -> Bool {
        repository(for: folder)?.containsChanges(in: folder) ?? false
    }
}
