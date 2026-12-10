import Foundation
import Observation
import StarSlashCore

/// Lazily loaded directory listings for the explorer. Each directory is listed off the main actor
/// only when its row is expanded; FSEvents invalidations reload only directories already loaded,
/// so selection and expansion state survive refreshes.
@MainActor
@Observable
final class DirectoryCache {
    private(set) var children: [URL: [FileEntry]] = [:]
    private(set) var errors: [URL: String] = [:]
    private(set) var expanded: Set<URL> = []
    @ObservationIgnored private var inFlight: Set<URL> = []

    /// One spelling per folder: listings, the open-panel and path strings disagree about the
    /// trailing slash, and URL equality is textual.
    static func key(_ url: URL) -> URL {
        URL(fileURLWithPath: url.standardizedFileURL.path, isDirectory: true)
    }

    func entries(for directory: URL) -> [FileEntry]? { children[Self.key(directory)] }

    func isExpanded(_ directory: URL) -> Bool { expanded.contains(Self.key(directory)) }

    func collapseAll() { expanded.removeAll() }

    func expand(_ directory: URL) {
        if !isExpanded(directory) { toggle(directory) }
    }

    func load(_ directory: URL, force: Bool = false) {
        let directory = Self.key(directory)
        guard force || children[directory] == nil, !inFlight.contains(directory) else { return }
        inFlight.insert(directory)
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try DirectoryLister.list(directory) }
            }.value
            inFlight.remove(directory)
            switch result {
            case .success(let entries):
                if children[directory] != entries { children[directory] = entries }
                errors[directory] = nil
            case .failure(let error):
                children[directory] = []
                errors[directory] = error.localizedDescription
            }
        }
    }

    func toggle(_ directory: URL) {
        let directory = Self.key(directory)
        if expanded.contains(directory) {
            expanded.remove(directory)
        } else {
            expanded.insert(directory)
            load(directory)
        }
    }

    func invalidate(paths: [String]) {
        var dirs = Set<URL>()
        for path in paths {
            let url = URL(fileURLWithPath: path).standardizedFileURL
            dirs.insert(Self.key(url.deletingLastPathComponent()))
            dirs.insert(Self.key(url))
        }
        for dir in dirs where children[dir] != nil { load(dir, force: true) }
    }

    func reloadLoaded() {
        for dir in children.keys { load(dir, force: true) }
    }
}
