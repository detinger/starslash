import Foundation

/// Moving, renaming and copying files and folders in the explorer. Every operation is
/// coordinated (NSFileCoordinator), so open documents follow a move through their file
/// presenters, and none ever replaces an existing item. Call off the main actor.
public enum FileOperations {
    public enum OperationError: LocalizedError, Equatable {
        case destinationExists(String)
        case intoItself(String)

        public var errorDescription: String? {
            switch self {
            case .destinationExists(let name): "An item named “\(name)” already exists there."
            case .intoItself(let name): "“\(name)” can’t be moved into itself."
            }
        }
    }

    /// Moves (or renames) `source` to `destination`. Open documents are told about the move.
    public static func move(_ source: URL, to destination: URL) throws {
        try check(source, destination)
        var coordinationError: NSError?
        var thrown: (any Error)?
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(writingItemAt: source, options: .forMoving,
                               writingItemAt: destination, options: .forReplacing, error: &coordinationError) { from, to in
            do {
                // Re-checked inside the coordinated block: something may have appeared meanwhile.
                guard !FileManager.default.fileExists(atPath: to.path) || isSameItem(from, to) else {
                    throw OperationError.destinationExists(to.lastPathComponent)
                }
                coordinator.item(at: from, willMoveTo: to)
                try FileManager.default.moveItem(at: from, to: to)
                coordinator.item(at: from, didMoveTo: to)
            } catch { thrown = error }
        }
        if let coordinationError { throw coordinationError }
        if let thrown { throw thrown }
    }

    /// Copies `source` to `destination` (e.g. a file dropped in from outside the workspace).
    public static func copy(_ source: URL, to destination: URL) throws {
        try check(source, destination, allowingSameItem: false)
        var coordinationError: NSError?
        var thrown: (any Error)?
        NSFileCoordinator().coordinate(readingItemAt: source, options: [],
                                       writingItemAt: destination, options: .forReplacing, error: &coordinationError) { from, to in
            do {
                guard !FileManager.default.fileExists(atPath: to.path) else {
                    throw OperationError.destinationExists(to.lastPathComponent)
                }
                try FileManager.default.copyItem(at: from, to: to)
            } catch { thrown = error }
        }
        if let coordinationError { throw coordinationError }
        if let thrown { throw thrown }
    }

    /// Where `source` lands when dropped on `folder`; nil when it is already there.
    public static func destination(of source: URL, droppedOn folder: URL) -> URL? {
        let destination = folder.appendingPathComponent(source.lastPathComponent)
        return destination.standardizedFileURL == source.standardizedFileURL ? nil : destination
    }

    static func check(_ source: URL, _ destination: URL, allowingSameItem: Bool = true) throws {
        let from = source.standardizedFileURL.path, to = destination.standardizedFileURL.path
        if to == from || to.hasPrefix(from.hasSuffix("/") ? from : from + "/") {
            throw OperationError.intoItself(source.lastPathComponent)
        }
        if FileManager.default.fileExists(atPath: destination.path), !(allowingSameItem && isSameItem(source, destination)) {
            throw OperationError.destinationExists(destination.lastPathComponent)
        }
    }

    /// Whether two paths name the same file: on a case-insensitive volume (the default) a
    /// rename that only changes case, "notes.md" → "Notes.md", finds its own source "existing".
    static func isSameItem(_ a: URL, _ b: URL) -> Bool {
        let key: Set<URLResourceKey> = [.fileResourceIdentifierKey]
        guard let x = try? URL(fileURLWithPath: a.path).resourceValues(forKeys: key).fileResourceIdentifier,
              let y = try? URL(fileURLWithPath: b.path).resourceValues(forKeys: key).fileResourceIdentifier else { return false }
        return x.isEqual(y)
    }
}
