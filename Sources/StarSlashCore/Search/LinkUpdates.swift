import Foundation

/// Keeping links working when files or folders move or are renamed in the explorer. After a
/// move, every Markdown file is checked: links into a moved item get its new path, and links in
/// a moved document are made relative to its new folder. A link is rewritten only when it no
/// longer leads where it led before the move; its style is kept (`<…>`, percent-encoding,
/// `./`, absolute paths, the `#fragment` and any title). `file:` URLs are left alone.
public enum LinkUpdates {
    public struct Move: Sendable, Equatable {
        public var from: URL
        public var to: URL
        public init(from: URL, to: URL) {
            self.from = from.standardizedFileURL
            self.to = to.standardizedFileURL
        }
    }

    /// A file with links to update, and how many.
    public struct Affected: Sendable, Equatable {
        public var url: URL
        public var count: Int
    }

    /// `text` (the document now at `document`) with its links updated for `moves`.
    public static func rewrite(_ text: String, document: URL, moves: [Move]) -> (text: String, count: Int) {
        let now = document.standardizedFileURL
        let then = location(of: now, before: moves)
        let folder = now.deletingLastPathComponent()
        let ns = text as NSString
        var edits: [(NSRange, String)] = []
        for occurrence in MarkdownLinks.occurrences(in: text) {
            guard !occurrence.destination.lowercased().hasPrefix("file:"),
                  case .file(let before, _) = MarkdownLinks.target(of: occurrence.destination, from: then) else { continue }
            let after = location(of: before, after: moves)
            if case .file(let resolved, _) = MarkdownLinks.target(of: occurrence.destination, from: now),
               Backlinks.key(resolved) == Backlinks.key(after) { continue }
            let raw = ns.substring(with: occurrence.range)
            edits.append((occurrence.range, destination(for: after, from: folder, replacing: occurrence.destination, raw: raw)))
        }
        guard !edits.isEmpty else { return (text, 0) }
        let result = NSMutableString(string: text)
        for (range, replacement) in edits.reversed() { result.replaceCharacters(in: range, with: replacement) }
        return (result as String, edits.count)
    }

    /// The Markdown files in the workspace whose links `moves` break, with the number of links.
    /// `openDocuments` (text by standardized URL) is read instead of the disk. Call after the
    /// moves, off the main actor.
    public static func affected(roots: [URL], moves: [Move], openDocuments: [URL: String] = [:],
                                limits: WorkspaceSearch.Limits = .init()) throws -> [Affected] {
        guard !moves.isEmpty else { return [] }
        let listing = try WorkspaceFiles.list(roots: roots, limit: limits.maxFiles)
        // A link into a moved item names it (or an encoded form of its name) somewhere in its path.
        let names = moves.flatMap { move -> [String] in
            let name = move.from.lastPathComponent
            return [name, name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name]
        }
        var summary = WorkspaceSearch.Summary()
        var result: [Affected] = []
        for file in listing.files where file.isMarkdown {
            try Task.checkCancellation()
            let url = file.url.standardizedFileURL
            let moved = location(of: url, before: moves) != url
            let open = openDocuments[url] ?? openDocuments[location(of: url, before: moves)]
            if open == nil, file.cloudStatus == .notDownloaded { continue }
            guard let text = open ?? WorkspaceSearch.readText(url, maxSize: limits.maxFileSize, summary: &summary) else { continue }
            if !moved, !names.contains(where: { text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }) { continue }
            let count = rewrite(text, document: url, moves: moves).count
            if count > 0 { result.append(Affected(url: url, count: count)) }
        }
        return result
    }

    // MARK: Helpers

    /// Where `url` is after the moves (itself when it is not inside a moved item).
    static func location(of url: URL, after moves: [Move]) -> URL {
        for move in moves { if let moved = replacingPrefix(of: url, move.from, with: move.to) { return moved } }
        return url.standardizedFileURL
    }

    /// Where `url` was before the moves.
    public static func location(of url: URL, before moves: [Move]) -> URL {
        for move in moves { if let moved = replacingPrefix(of: url, move.to, with: move.from) { return moved } }
        return url.standardizedFileURL
    }

    static func replacingPrefix(of url: URL, _ prefix: URL, with replacement: URL) -> URL? {
        let path = url.standardizedFileURL.path.precomposedStringWithCanonicalMapping
        let base = prefix.path.precomposedStringWithCanonicalMapping
        let (lowerPath, lowerBase) = (path.lowercased(), base.lowercased())
        if lowerPath == lowerBase { return replacement }
        guard lowerPath.hasPrefix(lowerBase + "/"), path.count > base.count else { return nil }
        return URL(fileURLWithPath: replacement.path + String(path.dropFirst(base.count)))
    }

    /// A destination for `target` written in the style of the one it replaces.
    static func destination(for target: URL, from folder: URL, replacing old: String, raw: String) -> String {
        var oldPath = old, fragment = ""
        if let hash = old.firstIndex(of: "#") {
            oldPath = String(old[..<hash])
            fragment = String(old[hash...])
        }
        var path: String
        if oldPath.hasPrefix("/") {
            path = target.path
        } else {
            path = MarkdownLinks.relativePath(from: folder, to: target)
            if oldPath.hasPrefix("./"), !path.hasPrefix("../") { path = "./" + path }
        }
        if oldPath.contains("%"), oldPath.removingPercentEncoding != oldPath {
            return (path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path) + fragment
        }
        let plain = path + fragment
        if raw.hasPrefix("<") {
            return "<" + plain.replacingOccurrences(of: "<", with: "%3C").replacingOccurrences(of: ">", with: "%3E") + ">"
        }
        return MarkdownLinks.destination(plain)
    }
}
