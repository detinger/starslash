import Foundation

/// Identity of the bytes last read from or written to disk. Saves compare against it so an
/// external edit (Finder, another editor, an AI agent, iCloud) is never silently overwritten.
public struct DiskState: Sendable, Equatable {
    public var digest: String
    public var size: Int
    public var modificationDate: Date?

    public init(data: Data, modificationDate: Date?) {
        digest = Digest.sha256Hex(data)
        size = data.count
        self.modificationDate = modificationDate
    }
}

public enum FileIOError: Error, LocalizedError {
    /// Disk contents differ from the expected base. `current` is nil when the file no longer exists.
    case conflict(current: Data?, state: DiskState?)
    case coordination(any Error)

    public var errorDescription: String? {
        switch self {
        case .conflict(let current, _):
            current == nil ? "The file was removed or moved on disk." : "The file was changed on disk by another app."
        case .coordination(let error):
            error.localizedDescription
        }
    }
}

/// All document reads and writes go through NSFileCoordinator (PLAN.md §6). Calls block, so run them
/// off the main actor. A coordinated read of a cloud-only iCloud item also triggers its download.
public enum CoordinatedFileIO {
    public static func read(_ url: URL, presenter: (any NSFilePresenter)? = nil) throws -> (Data, DiskState) {
        var coordinationError: NSError?
        var result: Result<(Data, DiskState), any Error> = .failure(CocoaError(.fileReadUnknown))
        NSFileCoordinator(filePresenter: presenter).coordinate(readingItemAt: url, options: [], error: &coordinationError) { readURL in
            result = Result {
                let data = try Data(contentsOf: readURL)
                return (data, DiskState(data: data, modificationDate: modificationDate(readURL)))
            }
        }
        if let coordinationError { throw FileIOError.coordination(coordinationError) }
        return try result.get()
    }

    /// Returns nil if the file does not exist.
    public static func currentState(_ url: URL, presenter: (any NSFilePresenter)? = nil) throws -> (Data, DiskState)? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try read(url, presenter: presenter)
    }

    /// Compare-and-write. Within one coordinated write, re-reads the disk and refuses to write unless
    /// it still matches `expectedBase` (nil means "the file must not exist yet"). Replacement is
    /// atomic and keeps the original file's metadata.
    public static func write(
        _ data: Data,
        to url: URL,
        expectedBase: DiskState?,
        presenter: (any NSFilePresenter)? = nil
    ) throws -> DiskState {
        var coordinationError: NSError?
        var result: Result<DiskState, any Error> = .failure(CocoaError(.fileWriteUnknown))
        NSFileCoordinator(filePresenter: presenter).coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { writeURL in
            result = Result {
                let fm = FileManager.default
                let exists = fm.fileExists(atPath: writeURL.path)
                if exists {
                    let current = try Data(contentsOf: writeURL)
                    let state = DiskState(data: current, modificationDate: modificationDate(writeURL))
                    guard let expectedBase, expectedBase.digest == state.digest else {
                        throw FileIOError.conflict(current: current, state: state)
                    }
                    let scratch = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: writeURL, create: true)
                    defer { try? fm.removeItem(at: scratch) }
                    let temp = scratch.appendingPathComponent(writeURL.lastPathComponent)
                    try data.write(to: temp)
                    _ = try fm.replaceItemAt(writeURL, withItemAt: temp)
                } else {
                    if expectedBase != nil { throw FileIOError.conflict(current: nil, state: nil) }
                    try data.write(to: writeURL, options: .withoutOverwriting)
                }
                return DiskState(data: data, modificationDate: modificationDate(writeURL))
            }
        }
        if let coordinationError { throw FileIOError.coordination(coordinationError) }
        return try result.get()
    }

    static func modificationDate(_ url: URL) -> Date? {
        try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }
}
