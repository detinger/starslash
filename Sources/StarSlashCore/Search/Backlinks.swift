import Foundation

/// Backlinks: the Markdown files in the workspace that link to a document (inline links,
/// images and reference definitions that resolve to it). No index: each scan reads the files
/// that mention the document's name, like the workspace search.
public enum Backlinks {
    public struct Reference: Sendable, Hashable, Identifiable {
        public var id: Int { range.location }
        /// The destination as written in the linking file.
        public var range: NSRange
        public var line: Int
        public var column: Int
        public var preview: String
        public var highlight: NSRange
        public var fragment: String?
    }

    public struct FileResult: Sendable, Identifiable {
        public var id: URL { file.url }
        public var file: WorkspaceFile
        public var references: [Reference]
    }

    /// Links in `text` (the document at `document`) that lead to `target`.
    public static func references(to target: URL, in text: String, from document: URL) -> [Reference] {
        let ns = text as NSString
        let wanted = key(target)
        return MarkdownLinks.occurrences(in: text).compactMap { occurrence in
            guard case .file(let url, let fragment) = MarkdownLinks.target(of: occurrence.destination, from: document),
                  key(url) == wanted else { return nil }
            // The "\n"-delimited line around the link.
            let before = ns.range(of: "\n", options: [.literal, .backwards], range: NSRange(location: 0, length: occurrence.range.location))
            let lineStart = before.location == NSNotFound ? 0 : before.location + 1
            let after = ns.range(of: "\n", options: .literal,
                                 range: NSRange(location: NSMaxRange(occurrence.range), length: ns.length - NSMaxRange(occurrence.range)))
            let lineEnd = after.location == NSNotFound ? ns.length : after.location
            let (preview, highlight) = WorkspaceSearch.preview(ns, lineStart: lineStart, lineEnd: lineEnd, match: occurrence.range)
            return Reference(range: occurrence.range, line: occurrence.line, column: occurrence.range.location - lineStart + 1,
                             preview: preview, highlight: highlight, fragment: fragment)
        }
    }

    /// Scans the workspace for links to `target`. `openDocuments` (unsaved text by standardized
    /// URL) is read instead of the disk. Blocks: call off the main actor; honours cancellation.
    public static func scan(to target: URL, roots: [URL], openDocuments: [URL: String] = [:],
                            limits: WorkspaceSearch.Limits = .init()) throws -> [FileResult] {
        let listing = try WorkspaceFiles.list(roots: roots, limit: limits.maxFiles)
        let stem = target.deletingPathExtension().lastPathComponent
        let needles = Set([stem, stem.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? stem])
        let targetKey = key(target)
        var summary = WorkspaceSearch.Summary()
        var results: [FileResult] = []
        for file in listing.files where file.isMarkdown && key(file.url) != targetKey {
            try Task.checkCancellation()
            let open = openDocuments[file.url.standardizedFileURL]
            if open == nil, file.cloudStatus == .notDownloaded { continue }
            guard let text = open ?? WorkspaceSearch.readText(file.url, maxSize: limits.maxFileSize, summary: &summary),
                  needles.contains(where: { text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil })
            else { continue }
            let references = references(to: target, in: text, from: file.url)
            if !references.isEmpty { results.append(FileResult(file: file, references: references)) }
        }
        return results.sorted { $0.file.displayPath.localizedStandardCompare($1.file.displayPath) == .orderedAscending }
    }

    /// Paths compare as the file system does by default (APFS, HFS+): case- and
    /// normalization-insensitive.
    static func key(_ url: URL) -> String {
        url.standardizedFileURL.path.precomposedStringWithCanonicalMapping.lowercased()
    }
}
