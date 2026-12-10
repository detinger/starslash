import Foundation
import Observation
import StarSlashCore

/// The Outline sidebar's "Linked From" list: files that link to the active document. Scanned
/// while the sidebar shows it, again when the document changes; a newer scan cancels the older.
@MainActor
@Observable
final class BacklinksModel {
    private(set) var target: URL?
    private(set) var results: [Backlinks.FileResult] = []
    private(set) var isScanning = false
    private(set) var errorMessage: String?

    var count: Int { results.reduce(0) { $0 + $1.references.count } }

    @ObservationIgnored private var generation = 0

    func scan(_ target: URL, roots: [URL], openDocuments: [URL: String]) async {
        generation &+= 1
        let current = generation
        if target != self.target {
            self.target = target
            results = []
            errorMessage = nil
        }
        guard !roots.isEmpty else { results = []; isScanning = false; return }
        isScanning = true
        defer { if generation == current { isScanning = false } }
        let task = Task.detached(priority: .utility) {
            try Backlinks.scan(to: target, roots: roots, openDocuments: openDocuments)
        }
        do {
            let found = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            guard generation == current, !Task.isCancelled else { return }
            results = found
            errorMessage = nil
        } catch {
            guard generation == current, !Task.isCancelled, !(error is CancellationError) else { return }
            errorMessage = error.localizedDescription
        }
    }
}
