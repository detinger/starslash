import Foundation

/// Text search across the workspace roots (PLAN.md §2 `⌘⇧F`, §7 Search/KnowledgeService).
///
/// Plain Swift, so it works without ripgrep installed. Files come from `WorkspaceFiles` (same
/// hidden/ignored rules as the explorer). Only text files are read: binary files, files above
/// `maxFileSize` and cloud-only iCloud items are skipped, and nothing is downloaded. Text is
/// decoded with `TextFileCodec`, so line numbers and UTF-16 columns match the editor's buffer
/// (which always uses `\n`). Reads are plain, uncoordinated reads: search results are a view,
/// never written back.
public enum WorkspaceSearch {
    public struct Options: Sendable, Hashable {
        public var caseSensitive = false
        public var wholeWord = false
        public var regularExpression = false
        public init(caseSensitive: Bool = false, wholeWord: Bool = false, regularExpression: Bool = false) {
            self.caseSensitive = caseSensitive
            self.wholeWord = wholeWord
            self.regularExpression = regularExpression
        }
    }

    public struct Limits: Sendable {
        public var maxMatches = 10_000
        public var maxMatchesPerFile = 1_000
        public var maxFileSize = 8 * 1024 * 1024
        public var maxFiles = WorkspaceFiles.defaultLimit
        public init() {}
    }

    public struct Request: Sendable {
        public var query: String
        public var options: Options
        public var roots: [URL]
        public var limits: Limits
        /// Text of open documents with unsaved changes, by standardized file URL: searched
        /// instead of the file on disk, so results match what the editor shows.
        public var openDocuments: [URL: String]
        public init(query: String, options: Options = Options(), roots: [URL], limits: Limits = Limits(),
                    openDocuments: [URL: String] = [:]) {
            self.query = query
            self.options = options
            self.roots = roots
            self.limits = limits
            self.openDocuments = openDocuments
        }
    }

    public struct Match: Sendable, Hashable, Identifiable {
        public var id: String { "\(line):\(column)" }
        /// 1-based line in the decoded text.
        public var line: Int
        /// 1-based UTF-16 column of the match start in the full line.
        public var column: Int
        /// UTF-16 length of the match, clipped to its line.
        public var length: Int
        /// The line, shortened around the match when long; `highlight` indexes into it (UTF-16).
        public var preview: String
        public var highlight: NSRange
    }

    public struct FileResult: Sendable, Identifiable {
        public var id: URL { file.url }
        public var file: WorkspaceFile
        public var matches: [Match]
        /// The file had more matches than `maxMatchesPerFile`.
        public var truncated: Bool
    }

    public struct Summary: Sendable, Equatable {
        public var filesSearched = 0
        public var filesWithMatches = 0
        public var matches = 0
        /// A limit stopped the search early (files listed, matches in total).
        public var truncated = false
        public var skippedCloudOnly = 0
        public var skippedLarge = 0
        public init() {}
    }

    public enum Update: Sendable {
        case results([FileResult])
        case finished(Summary)
    }

    public enum SearchError: Error, LocalizedError, Equatable {
        case invalidPattern(String)
        public var errorDescription: String? {
            switch self {
            case .invalidPattern(let message): "Invalid regular expression: \(message)"
            }
        }
    }

    /// Extensions searched besides Markdown: plain text and the project files the editor opens.
    public static let textExtensions: Set<String> = [
        "txt", "text", "css", "scss", "json", "yaml", "yml", "toml", "bib", "tex", "sty", "cls", "lua",
        "csv", "tsv", "html", "htm", "xml", "svg", "sh", "zsh", "bash", "py", "js", "ts", "swift",
        "rst", "org", "adoc", "ipynb", "ini", "cfg", "conf", "log", "csl",
    ]

    public static func isSearchable(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return FileEntry.markdownExtensions.contains(ext) || textExtensions.contains(ext)
            || (ext.isEmpty && ["README", "LICENSE", "Makefile", "AGENTS", "CLAUDE"].contains(url.lastPathComponent))
    }

    /// Builds the matcher for a query. Literal queries are escaped; whole-word adds `\b` only on
    /// sides where the query starts/ends with a word character, so `#tag` still matches.
    public static func compile(_ query: String, options: Options) throws -> NSRegularExpression {
        var pattern = options.regularExpression ? query : NSRegularExpression.escapedPattern(for: query)
        if options.wholeWord {
            let first = query.unicodeScalars.first.map { CharacterSet.alphanumerics.contains($0) || $0 == "_" } ?? false
            let last = query.unicodeScalars.last.map { CharacterSet.alphanumerics.contains($0) || $0 == "_" } ?? false
            pattern = (first ? "\\b" : "") + "(?:" + pattern + ")" + (last ? "\\b" : "")
        }
        var regexOptions: NSRegularExpression.Options = [.anchorsMatchLines]
        if !options.caseSensitive { regexOptions.insert(.caseInsensitive) }
        do {
            return try NSRegularExpression(pattern: pattern, options: regexOptions)
        } catch {
            throw SearchError.invalidPattern((error as NSError).localizedFailureReason ?? error.localizedDescription)
        }
    }

    /// Matches in one decoded text. Empty matches (e.g. `^` or `a*`) are ignored.
    public static func matches(in text: String, regex: NSRegularExpression, limit: Int) -> (matches: [Match], truncated: Bool) {
        let ns = text as NSString
        var lineStarts: [Int]?
        var result: [Match] = []
        var truncated = false
        regex.enumerateMatches(in: text, options: [], range: NSRange(location: 0, length: ns.length)) { found, _, stop in
            guard let range = found?.range, range.length > 0 else { return }
            if result.count >= limit {
                truncated = true
                stop.pointee = true
                return
            }
            if lineStarts == nil { lineStarts = Self.lineStarts(ns) }
            let starts = lineStarts!
            let lineIndex = Self.lineIndex(of: range.location, in: starts)
            let lineStart = starts[lineIndex]
            let lineEnd = lineIndex + 1 < starts.count ? starts[lineIndex + 1] - 1 : ns.length
            let column = range.location - lineStart
            let length = min(range.length, lineEnd - range.location)
            let (preview, highlight) = Self.preview(ns, lineStart: lineStart, lineEnd: lineEnd, match: NSRange(location: range.location, length: length))
            result.append(Match(line: lineIndex + 1, column: column + 1, length: length, preview: preview, highlight: highlight))
        }
        return (result, truncated)
    }

    /// Runs a search, delivering results in batches. Cancelling the consuming task stops it.
    public static func stream(_ request: Request) -> AsyncThrowingStream<Update, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task.detached(priority: .userInitiated) {
                do {
                    let regex = try compile(request.query, options: request.options)
                    let listing = try WorkspaceFiles.list(roots: request.roots, limit: request.limits.maxFiles)
                    var summary = Summary()
                    summary.truncated = listing.truncated
                    var batch: [FileResult] = []
                    var lastFlush = ContinuousClock.now
                    let files = listing.files.filter { isSearchable($0.url) }
                        .sorted { $0.displayPath.localizedStandardCompare($1.displayPath) == .orderedAscending }
                    for file in files {
                        try Task.checkCancellation()
                        let open = request.openDocuments[file.url.standardizedFileURL]
                        if open == nil, file.cloudStatus == .notDownloaded { summary.skippedCloudOnly += 1; continue }
                        let remaining = request.limits.maxMatches - summary.matches
                        if remaining <= 0 { summary.truncated = true; break }
                        guard let text = open ?? readText(file.url, maxSize: request.limits.maxFileSize, summary: &summary) else { continue }
                        summary.filesSearched += 1
                        let found = matches(in: text, regex: regex, limit: min(request.limits.maxMatchesPerFile, remaining))
                        if !found.matches.isEmpty {
                            summary.filesWithMatches += 1
                            summary.matches += found.matches.count
                            let hitTotalLimit = found.truncated && found.matches.count == remaining
                            if hitTotalLimit { summary.truncated = true }
                            batch.append(FileResult(file: file, matches: found.matches, truncated: found.truncated && !hitTotalLimit))
                        }
                        if !batch.isEmpty, batch.count >= 50 || ContinuousClock.now - lastFlush > .milliseconds(80) {
                            continuation.yield(.results(batch))
                            batch = []
                            lastFlush = .now
                        }
                    }
                    if !batch.isEmpty { continuation.yield(.results(batch)) }
                    continuation.yield(.finished(summary))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: Helpers

    static func readText(_ url: URL, maxSize: Int, summary: inout Summary) -> String? {
        guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize else { return nil }
        if size > maxSize { summary.skippedLarge += 1; return nil }
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), !looksBinary(data) else { return nil }
        return try? TextFileCodec.decode(data).text
    }

    /// A NUL byte near the start means binary, unless the file starts with a UTF-16 BOM.
    static func looksBinary(_ data: Data) -> Bool {
        let head = data.prefix(8192)
        if head.starts(with: [0xFF, 0xFE]) || head.starts(with: [0xFE, 0xFF]) { return false }
        return head.contains(0)
    }

    static func lineStarts(_ text: NSString) -> [Int] {
        var starts = [0]
        let length = text.length
        var location = 0
        while location < length {
            let r = text.range(of: "\n", options: .literal, range: NSRange(location: location, length: length - location))
            guard r.location != NSNotFound else { break }
            starts.append(r.location + 1)
            location = r.location + 1
        }
        return starts
    }

    static func lineIndex(of location: Int, in starts: [Int]) -> Int {
        var low = 0, high = starts.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if starts[mid] <= location { low = mid } else { high = mid - 1 }
        }
        return low
    }

    static let previewLimit = 240
    static let previewLead = 50

    /// The line (without its newline) with leading whitespace trimmed; long lines are cut to a
    /// window around the match and marked with "…".
    static func preview(_ text: NSString, lineStart: Int, lineEnd: Int, match: NSRange) -> (String, NSRange) {
        var start = lineStart
        while start < match.location, let scalar = UnicodeScalar(text.character(at: start)),
              CharacterSet.whitespaces.contains(scalar) { start += 1 }
        var end = lineEnd
        var prefix = "", suffix = ""
        if end - start > previewLimit {
            if match.location - start > previewLead {
                start = match.location - previewLead
                prefix = "…"
            }
            if end - start > previewLimit {
                end = max(start + previewLimit, match.location + match.length)
                if end < lineEnd { suffix = "…" } else { end = lineEnd }
            }
        }
        // Do not cut a surrogate pair in half.
        let safe = text.rangeOfComposedCharacterSequences(for: NSRange(location: start, length: end - start))
        let body = text.substring(with: safe)
        let highlight = NSRange(location: (prefix as NSString).length + match.location - safe.location, length: match.length)
        return (prefix + body + suffix, highlight)
    }
}
