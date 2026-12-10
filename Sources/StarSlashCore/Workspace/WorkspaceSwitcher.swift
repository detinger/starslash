import Foundation

/// What the workspace switcher (⌃⌘W) offers: the workspaces, then the worktrees of their
/// repositories that have no workspace yet (choosing one creates it). Pure, so it is testable.
public enum WorkspaceSwitcher {
    public struct Entry: Sendable, Equatable, Identifiable {
        public enum Target: Sendable, Equatable {
            case workspace(UUID)
            /// A worktree folder (canonical path) without a workspace.
            case worktree(String)
        }

        public var target: Target
        public var title: String
        /// The first folder, for display.
        public var path: String?
        /// The branch, "detached at 1a2b3c4", or nil (no repository, or not known).
        public var branch: String?
        public var isActive = false
        /// Locked worktrees may be on a disk that is not attached.
        public var lockReason: String?
        /// False when the folder is not there (deleted, or on a disk that is not attached).
        public var isAvailable = true

        public var id: String {
            switch target {
            case .workspace(let id): "workspace:\(id.uuidString)"
            case .worktree(let path): "worktree:\(path)"
            }
        }
    }

    /// `worktrees`: every worktree found for the workspaces' folders (duplicates allowed).
    /// `canonical` maps a folder to the form Git reports (`GitWorktrees.canonicalPath`).
    /// `exists` says whether a folder is there (injected for tests).
    public static func entries(
        _ state: WorkspaceState,
        worktrees: [GitWorktrees.Worktree],
        canonical: (String) -> String,
        exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> [Entry] {
        var byPath: [String: GitWorktrees.Worktree] = [:]
        var order: [String] = []
        for worktree in worktrees where !worktree.isBare {
            let path = canonical(worktree.url.path)
            if byPath[path] == nil { order.append(path) }
            byPath[path] = worktree
        }

        var entries: [Entry] = []
        var covered = Set<String>()
        for workspace in state.workspaces {
            let first = workspace.roots.first.map(canonical)
            let worktree = first.flatMap { byPath[$0] }
            if workspace.roots.count == 1, let first { covered.insert(first) }
            entries.append(Entry(target: .workspace(workspace.id), title: workspace.title, path: workspace.roots.first,
                                 branch: worktree.flatMap(branchLabel), isActive: workspace.id == state.activeWorkspace,
                                 lockReason: worktree?.lockReason,
                                 isAvailable: workspace.roots.isEmpty || workspace.roots.contains(where: exists)))
        }
        for path in order where !covered.contains(path) {
            guard let worktree = byPath[path], !worktree.isPrunable else { continue }
            entries.append(Entry(target: .worktree(path), title: (path as NSString).lastPathComponent, path: path,
                                 branch: branchLabel(worktree), lockReason: worktree.lockReason))
        }
        return entries
    }

    static func branchLabel(_ worktree: GitWorktrees.Worktree) -> String? {
        if let branch = worktree.branch { return branch }
        if worktree.isDetached, let head = worktree.head { return "detached at \(head.prefix(7))" }
        return nil
    }
}
