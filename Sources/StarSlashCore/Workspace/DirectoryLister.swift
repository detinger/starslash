import Foundation

public enum CloudStatus: Sendable, Equatable {
    case local
    case current
    case notDownloaded
    case downloading
}

public struct FileEntry: Sendable, Hashable, Identifiable {
    public var id: URL { url }
    public var url: URL
    public var name: String
    public var isDirectory: Bool
    public var cloudStatus: CloudStatus

    public var isMarkdown: Bool { Self.markdownExtensions.contains(url.pathExtension.lowercased()) }

    /// File extensions the app treats as Markdown documents (lowercase).
    public static let markdownExtensions: Set<String> = ["md", "markdown", "mdown", "mkd", "qmd", "rmd"]
}

/// Shallow, lazy listing: one directory at a time, never a recursive walk on the main thread
/// (PLAN.md §2). Call off the main actor.
public enum DirectoryLister {
    static let ignoredNames: Set<String> = [".git", ".DS_Store", "node_modules", ".build", ".Trash"]

    static let keys: [URLResourceKey] = [
        .isDirectoryKey, .isPackageKey, .isHiddenKey, .isUbiquitousItemKey,
        .ubiquitousItemDownloadingStatusKey, .ubiquitousItemIsDownloadingKey,
    ]

    /// Cloud-only iCloud items appear as ".Name.md.icloud" placeholders on older systems.
    static func isCloudPlaceholderName(_ name: String) -> Bool {
        name.hasPrefix(".") && name.hasSuffix(".icloud") && name.count > ".icloud".count + 1
    }

    public static func list(_ directory: URL, showHidden: Bool = false) throws -> [FileEntry] {
        // Hidden files are filtered here rather than with `.skipsHiddenFiles`, which would also hide
        // legacy iCloud placeholders (".Name.md.icloud") and make cloud-only documents invisible.
        let urls = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys, options: [])
        return urls.compactMap { url -> FileEntry? in
            var name = url.lastPathComponent
            guard !ignoredNames.contains(name) else { return nil }
            let values = try? url.resourceValues(forKeys: Set(keys))
            let isPlaceholder = isCloudPlaceholderName(name)
            if !showHidden, !isPlaceholder, name.hasPrefix(".") || values?.isHidden == true { return nil }
            let isDirectory = (values?.isDirectory ?? false) && !(values?.isPackage ?? false)
            var status = CloudStatus.local
            var itemURL = url
            if values?.isUbiquitousItem == true {
                if values?.ubiquitousItemIsDownloading == true { status = .downloading }
                else if values?.ubiquitousItemDownloadingStatus == .current { status = .current }
                else { status = .notDownloaded }
            }
            // Cloud-only placeholders appear as ".Name.md.icloud" on older systems.
            if isPlaceholder {
                name = String(name.dropFirst().dropLast(".icloud".count))
                if !showHidden, name.hasPrefix(".") { return nil }
                itemURL = url.deletingLastPathComponent().appendingPathComponent(name)
                status = .notDownloaded
            }
            return FileEntry(url: itemURL, name: name, isDirectory: isDirectory, cloudStatus: status)
        }
        .sorted { a, b in
            if a.isDirectory != b.isDirectory { return a.isDirectory }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }
}
