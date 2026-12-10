import Foundation

/// The workspaces of the main window and what each had open (docs/specs/WORKTREE-PLAN.md stage 2):
/// a workspace is a set of folders (today's multi-root workspace, or one worktree of a repository)
/// with its own tabs, active document, editor split and search. Stored machine-locally in
/// `workspaces.json` (Application Support): paths only, never document text (that is
/// `RecoveryStore`'s) or processes.
public struct WorkspaceState: Codable, Sendable, Equatable {
    public static let fileName = "workspaces.json"
    public static let currentVersion = 1

    /// A terminal as it is remembered across a restart: where it was, never its process or output.
    /// It comes back stopped; starting it again is the user's choice (AGENTS.md invariant 5).
    public struct TerminalRecord: Codable, Sendable, Equatable {
        public var title: String
        public var directory: String
        /// The terminal profile it was started with (`TerminalProfile.id`), nil for a shell. Lets a
        /// stopped agent terminal offer to start that agent again; it is never started by itself.
        public var profile: String?
        /// It was a tab of the editor, not of the terminal panel (absent: the panel, as in files
        /// written before terminals could be editor tabs).
        public var editor: Bool?
        public init(title: String, directory: String, profile: String? = nil, editor: Bool = false) {
            self.title = Self.cleanTitle(title)
            self.directory = directory
            self.profile = profile
            self.editor = editor ? true : nil
        }

        /// A title as programs set it, without the activity glyphs agents put in front of it
        /// (Braille spinners, ✳ and the like), which would stay frozen in a stopped tab.
        public static func cleanTitle(_ title: String) -> String {
            let spinner = CharacterSet(charactersIn: "\u{2800}"..."\u{28FF}")
                .union(CharacterSet(charactersIn: "✳✶✻✽✢✦✧●○◐◑◒◓◴◵◶◷·•*"))
                .union(.whitespaces)
            let trimmed = String(title.unicodeScalars.drop { spinner.contains($0) })
            return trimmed.isEmpty ? title.trimmingCharacters(in: .whitespaces) : trimmed
        }
    }

    public struct Workspace: Codable, Sendable, Equatable, Identifiable {
        public var id: UUID
        /// Its folders (standardized paths), in explorer order.
        public var roots: [String]
        /// Tabs in order; files that could not be reopened stay listed for the next time.
        public var openDocuments: [String]
        public var activeDocument: String?
        public var searchQuery: String?
        /// Its terminals when the app last quit (absent in files written before terminals were kept).
        public var terminals: [TerminalRecord]?
        /// The split editor: the document (path) each pane shows and which pane has the focus.
        /// Absent when the editor is not split, and in files written before it could be.
        public var split: SplitPanes<String>?
        /// How the window was arranged when it was last shown (absent in older files): it comes
        /// back when the workspace is shown again.
        public var arrangement: WorkbenchArrangement?

        public init(id: UUID = UUID(), roots: [String] = [], openDocuments: [String] = [],
                    activeDocument: String? = nil, searchQuery: String? = nil, terminals: [TerminalRecord]? = nil,
                    split: SplitPanes<String>? = nil, arrangement: WorkbenchArrangement? = nil) {
            self.id = id
            self.roots = roots
            self.openDocuments = openDocuments
            self.activeDocument = activeDocument
            self.searchQuery = searchQuery
            self.terminals = terminals
            self.split = split
            self.arrangement = arrangement
        }

        /// "notes", or "notes + 2" for several folders, or "No Folder".
        public var title: String {
            guard let first = roots.first else { return "No Folder" }
            let name = (first as NSString).lastPathComponent
            return roots.count > 1 ? "\(name) + \(roots.count - 1)" : name
        }

        /// Whether `path` is one of its folders or inside one.
        public func contains(_ path: String) -> Bool {
            roots.contains { WorkspaceState.isInside(path, $0) }
        }
    }

    public var version = WorkspaceState.currentVersion
    public var workspaces: [Workspace]
    public var activeWorkspace: UUID

    /// Never empty: one workspace without folders when there is nothing else.
    public init(workspaces: [Workspace] = [], activeWorkspace: UUID? = nil) {
        let list = workspaces.isEmpty ? [Workspace()] : workspaces
        self.workspaces = list
        self.activeWorkspace = activeWorkspace.flatMap { id in list.contains { $0.id == id } ? id : nil } ?? list[0].id
    }

    /// The first launch with a store: the folders and tabs the app kept in UserDefaults before.
    public static func migrated(roots: [String], openDocuments: [String], activeDocument: String?) -> WorkspaceState {
        WorkspaceState(workspaces: [Workspace(roots: roots, openDocuments: openDocuments, activeDocument: activeDocument)])
    }

    /// Every stored path passed through `transform` (the app's URL standardization, so stored
    /// paths compare equal to open documents' URLs).
    public func mappingPaths(_ transform: (String) -> String) -> WorkspaceState {
        var copy = self
        for index in copy.workspaces.indices {
            copy.workspaces[index].roots = copy.workspaces[index].roots.map(transform)
            copy.workspaces[index].openDocuments = copy.workspaces[index].openDocuments.map(transform)
            copy.workspaces[index].activeDocument = copy.workspaces[index].activeDocument.map(transform)
            copy.workspaces[index].split = copy.workspaces[index].split?.map(transform)
        }
        return copy
    }

    public var active: Workspace {
        get { workspaces.first { $0.id == activeWorkspace } ?? workspaces[0] }
        set {
            guard let index = workspaces.firstIndex(where: { $0.id == newValue.id }) else { return }
            workspaces[index] = newValue
        }
    }

    public subscript(id: UUID) -> Workspace? {
        get { workspaces.first { $0.id == id } }
        set {
            guard let index = workspaces.firstIndex(where: { $0.id == id }) else { return }
            if let newValue { workspaces[index] = newValue } else { remove(id) }
        }
    }

    /// The workspace a file belongs to: the one with the deepest folder containing it; the
    /// active one wins a tie (two workspaces sharing a folder). Nil when no workspace has it.
    public func owner(of path: String) -> UUID? {
        var best: (id: UUID, depth: Int)?
        for workspace in workspaces {
            for root in workspace.roots where Self.isInside(path, root) {
                let depth = root.count
                if best == nil || depth > best!.depth || (depth == best!.depth && workspace.id == activeWorkspace) {
                    best = (workspace.id, depth)
                }
            }
        }
        return best?.id
    }

    /// The workspace whose only folder is `root`, if any (a worktree's workspace).
    public func workspace(withSingleRoot root: String) -> Workspace? {
        workspaces.first { $0.roots == [root] }
    }

    /// Removes a workspace; the last one is never removed. The active one moves to a neighbour.
    @discardableResult
    public mutating func remove(_ id: UUID) -> Bool {
        guard workspaces.count > 1, let index = workspaces.firstIndex(where: { $0.id == id }) else { return false }
        workspaces.remove(at: index)
        if activeWorkspace == id { activeWorkspace = workspaces[min(index, workspaces.count - 1)].id }
        return true
    }

    /// The workspace `offset` places after the active one, wrapping around.
    public func neighbour(_ offset: Int) -> UUID {
        let index = workspaces.firstIndex { $0.id == activeWorkspace } ?? 0
        let count = workspaces.count
        return workspaces[((index + offset) % count + count) % count].id
    }

    public static func isInside(_ path: String, _ folder: String) -> Bool {
        path == folder || path.hasPrefix(folder.hasSuffix("/") ? folder : folder + "/")
    }

    // MARK: File

    public enum ReadError: Error, LocalizedError {
        case unsupportedVersion(Int)
        public var errorDescription: String? {
            switch self {
            case .unsupportedVersion(let version):
                return "It was written by a newer version (format \(version))."
            }
        }
    }

    public static func decode(_ data: Data) throws -> WorkspaceState {
        struct Header: Decodable { var version: Int }
        let header = try JSONDecoder().decode(Header.self, from: data)
        guard header.version == currentVersion else { throw ReadError.unsupportedVersion(header.version) }
        var state = try JSONDecoder().decode(WorkspaceState.self, from: data)
        // Repair what a hand edit could break: an empty list or a missing active workspace.
        state = WorkspaceState(workspaces: state.workspaces, activeWorkspace: state.activeWorkspace)
        return state
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    /// Reads the store at `url`: nil when there is none. A file that cannot be read is moved
    /// aside (`workspaces.json.unreadable-<date>`), never overwritten, and reported in `problem`;
    /// `mustNotSave` is true when it could not be moved, so it is still there.
    public static func load(from url: URL) -> (state: WorkspaceState?, problem: String?, mustNotSave: Bool) {
        guard FileManager.default.fileExists(atPath: url.path) else { return (nil, nil, false) }
        do {
            return (try decode(Data(contentsOf: url)), nil, false)
        } catch {
            let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
            let aside = url.deletingLastPathComponent().appendingPathComponent("\(url.lastPathComponent).unreadable-\(stamp)")
            let moved = (try? FileManager.default.moveItem(at: url, to: aside)) != nil
            let reason = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            return (nil, "\(url.lastPathComponent) could not be read (\(reason)). "
                + (moved ? "It was kept as \(aside.lastPathComponent); the workspaces start afresh."
                         : "The workspaces start afresh and are not saved; the file is left as it is."), !moved)
        }
    }

    public func save(to url: URL) throws {
        try AppPaths.ensureDirectory(url.deletingLastPathComponent())
        try encoded().write(to: url, options: .atomic)
    }
}
