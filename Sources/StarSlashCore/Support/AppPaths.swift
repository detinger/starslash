import Foundation
import Synchronization

/// Machine-local locations (PLAN.md §6): recovery, history, caches and logs never live in synced folders.
public enum AppPaths {
    public static var applicationSupport: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent(Branding.supportDirectoryName, isDirectory: true)
    }

    public static var recovery: URL {
        if let override = recoveryOverride.withLock({ $0 }) { return override }
        #if DEBUG
        // Automated app checks keep their unsaved text out of the user's recovery folder.
        if let folder = ProcessInfo.processInfo.environment["STARSLASH_RECOVERY_FOLDER"], !folder.isEmpty {
            return URL(fileURLWithPath: folder, isDirectory: true)
        }
        #endif
        return applicationSupport.appendingPathComponent("Recovery", isDirectory: true)
    }

    /// Test hook: redirects `recovery` so tests never write to the user's Application Support.
    static let recoveryOverride = Mutex<URL?>(nil)

    /// Staging area for exports: always local, never inside iCloud/Dropbox.
    public static func makeExportStagingDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(Branding.supportDirectoryName)-export-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @discardableResult
    public static func ensureDirectory(_ url: URL) throws -> URL {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
