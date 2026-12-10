import Foundation

/// One file under a workspace root, for Quick Open and workspace search.
public struct WorkspaceFile: Sendable, Hashable, Identifiable {
    public var id: URL { url }
    public var url: URL
    /// Path relative to the root, with the root folder's name first: `Notes/chapter 1/intro.md`.
    public var displayPath: String
    public var cloudStatus: CloudStatus

    public var name: String { url.lastPathComponent }
    public var isMarkdown: Bool { FileEntry.markdownExtensions.contains(url.pathExtension.lowercased()) }
}

/// Bounded, cancellable recursive listing of the workspace roots (PLAN.md §2, §10: a 10,000-file
/// workspace must stay responsive). Call off the main actor. Skips the same hidden and ignored
/// entries as the explorer and does not descend into packages (`.app`, `.bundle`, …). It never
/// downloads cloud-only files; their placeholders are listed under the real name.
public enum WorkspaceFiles {
    public struct Listing: Sendable {
        public var files: [WorkspaceFile]
        /// True when `limit` stopped the walk; the UI should say the list is incomplete.
        public var truncated: Bool
    }

    public static let defaultLimit = 50_000

    public static func list(roots: [URL], limit: Int = defaultLimit, showHidden: Bool = false) throws -> Listing {
        var files: [WorkspaceFile] = []
        var seen = Set<String>()
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .isHiddenKey, .isUbiquitousItemKey,
                                      .ubiquitousItemDownloadingStatusKey]
        for root in roots {
            try Task.checkCancellation()
            let rootPath = root.standardizedFileURL.path
            let rootName = root.lastPathComponent
            guard let enumerator = FileManager.default.enumerator(
                at: root, includingPropertiesForKeys: keys, options: [], errorHandler: { _, _ in true }
            ) else { continue }
            var visited = 0
            for case let url as URL in enumerator {
                visited += 1
                if visited % 512 == 0 { try Task.checkCancellation() }
                var name = url.lastPathComponent
                let values = try? url.resourceValues(forKeys: Set(keys))
                let isDirectory = values?.isDirectory ?? false
                if DirectoryLister.ignoredNames.contains(name) {
                    if isDirectory { enumerator.skipDescendants() }
                    continue
                }
                let isPlaceholder = DirectoryLister.isCloudPlaceholderName(name)
                if !showHidden, !isPlaceholder, name.hasPrefix(".") || values?.isHidden == true {
                    if isDirectory { enumerator.skipDescendants() }
                    continue
                }
                if isDirectory {
                    if values?.isPackage == true { enumerator.skipDescendants() } else { continue }
                }
                var itemURL = url.standardizedFileURL
                var status = CloudStatus.local
                if values?.isUbiquitousItem == true {
                    status = values?.ubiquitousItemDownloadingStatus == .current ? .current : .notDownloaded
                }
                if isPlaceholder {
                    name = String(name.dropFirst().dropLast(".icloud".count))
                    if !showHidden, name.hasPrefix(".") { continue }
                    itemURL = itemURL.deletingLastPathComponent().appendingPathComponent(name)
                    status = .notDownloaded
                }
                guard seen.insert(itemURL.path).inserted else { continue }
                let relative = itemURL.path.hasPrefix(rootPath + "/") ? String(itemURL.path.dropFirst(rootPath.count + 1)) : name
                files.append(WorkspaceFile(url: itemURL, displayPath: rootName + "/" + relative, cloudStatus: status))
                if files.count >= limit { return Listing(files: files, truncated: true) }
            }
        }
        return Listing(files: files, truncated: false)
    }
}
