import Foundation

/// Local, never-synced copies of text that could otherwise be lost (PLAN.md §6):
/// unsaved buffers, external versions that arrived while the buffer was dirty, and local text that
/// the user chose to discard in favour of the disk version. Files are plain JSON in Application Support.
public enum RecoveryStore {
    public enum Kind: String, Codable, Sendable {
        /// Latest unsaved buffer; overwritten on each snapshot and removed after a successful save.
        case unsavedBuffer
        /// Disk version observed while the buffer was dirty.
        case externalVersion
        /// Local buffer replaced by "reload from disk".
        case discardedLocal
        /// A file's text before Replace in the workspace search, or a link update, rewrote it.
        case beforeReplace
    }

    public struct Snapshot: Codable, Sendable, Identifiable {
        public var id: String { fileName }
        public var originalPath: String
        public var kind: Kind
        public var savedAt: Date
        public var text: String
        public var fileName: String = ""
    }

    static let retainedPerDocument = 20

    static func key(for url: URL) -> String { String(Digest.sha256Hex(url.standardizedFileURL.path).prefix(24)) }

    @discardableResult
    public static func save(_ text: String, for url: URL, kind: Kind) throws -> URL {
        let dir = try AppPaths.ensureDirectory(AppPaths.recovery)
        // The random suffix keeps two snapshots taken within the same millisecond from overwriting each other.
        let stamp = kind == .unsavedBuffer
            ? "current"
            : "\(Int(Date().timeIntervalSince1970 * 1000))-\(UUID().uuidString.prefix(8))"
        let name = "\(key(for: url))-\(kind.rawValue)-\(stamp).json"
        let snapshot = Snapshot(originalPath: url.standardizedFileURL.path, kind: kind, savedAt: Date(), text: text, fileName: name)
        let target = dir.appendingPathComponent(name)
        try JSONEncoder().encode(snapshot).write(to: target, options: .atomic)
        prune(for: url)
        return target
    }

    public static func removeUnsavedBuffer(for url: URL) {
        let name = "\(key(for: url))-\(Kind.unsavedBuffer.rawValue)-current.json"
        try? FileManager.default.removeItem(at: AppPaths.recovery.appendingPathComponent(name))
    }

    public static func snapshots(for url: URL) -> [Snapshot] {
        let prefix = key(for: url)
        let files = (try? FileManager.default.contentsOfDirectory(at: AppPaths.recovery, includingPropertiesForKeys: nil)) ?? []
        return files
            .filter { $0.lastPathComponent.hasPrefix(prefix) }
            .compactMap { url -> Snapshot? in
                guard let data = try? Data(contentsOf: url), var s = try? JSONDecoder().decode(Snapshot.self, from: data) else { return nil }
                s.fileName = url.lastPathComponent
                return s
            }
            .sorted { $0.savedAt > $1.savedAt }
    }

    public static func unsavedBuffer(for url: URL) -> Snapshot? {
        snapshots(for: url).first { $0.kind == .unsavedBuffer }
    }

    /// All unsaved-buffer snapshots, for crash recovery on launch.
    public static func allUnsavedBuffers() -> [Snapshot] {
        let files = (try? FileManager.default.contentsOfDirectory(at: AppPaths.recovery, includingPropertiesForKeys: nil)) ?? []
        return files
            .filter { $0.lastPathComponent.hasSuffix("-\(Kind.unsavedBuffer.rawValue)-current.json") }
            .compactMap { try? JSONDecoder().decode(Snapshot.self, from: Data(contentsOf: $0)) }
    }

    static func prune(for url: URL) {
        let old = snapshots(for: url).filter { $0.kind != .unsavedBuffer }.dropFirst(retainedPerDocument)
        for s in old { try? FileManager.default.removeItem(at: AppPaths.recovery.appendingPathComponent(s.fileName)) }
    }
}
