import Foundation

/// Markdown links to files: what the editor inserts when files are dropped or pasted, and where
/// pasted images are stored (PLAN.md §3, "image paste and attachment drops").
public enum MarkdownLinks {
    /// Pasted and copied-in images go into this folder next to the document, like the fixture
    /// corpus's `images/`.
    public static let attachmentFolderName = "images"

    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "svg", "webp", "heic", "tif", "tiff", "bmp", "avif"]

    public static func isImage(_ url: URL) -> Bool {
        imageExtensions.contains(url.pathExtension.lowercased())
    }

    /// The path of `file` relative to `folder`, with "/" separators and ".." where needed.
    public static func relativePath(from folder: URL, to file: URL) -> String {
        let base = folder.standardizedFileURL.pathComponents
        let target = file.standardizedFileURL.pathComponents
        var common = 0
        while common < base.count, common < target.count, base[common] == target[common] { common += 1 }
        let up = Array(repeating: "..", count: base.count - common)
        let parts = up + target[common...]
        return parts.isEmpty ? "." : parts.joined(separator: "/")
    }

    /// A link destination for a relative path. Plain when it can be; in `<…>` when it contains
    /// spaces or parentheses, which both CommonMark and Pandoc accept and which keeps Croatian
    /// file names readable (percent-encoding would turn "š" into "%C5%A1").
    public static func destination(_ path: String) -> String {
        let needsBrackets = path.contains { $0.isWhitespace || $0 == "(" || $0 == ")" }
        let escaped = path.replacingOccurrences(of: "<", with: "%3C").replacingOccurrences(of: ">", with: "%3E")
        return needsBrackets ? "<\(escaped)>" : escaped
    }

    /// `![](path)` for an image, `[name](path)` for anything else. Images get no alt text, because
    /// Pandoc turns the alt text of a lone image into a figure caption.
    public static func link(to file: URL, from documentFolder: URL) -> String {
        let path = destination(relativePath(from: documentFolder, to: file))
        if isImage(file) { return "![](\(path))" }
        let name = file.lastPathComponent
            .replacingOccurrences(of: "[", with: "\\[").replacingOccurrences(of: "]", with: "\\]")
        return "[\(name)](\(path))"
    }

    // MARK: Completion

    /// A link destination being typed: `[text](partial` or `![alt](partial` with the caret at
    /// the end of `textBeforeCaret` (the caret's line up to the caret). `start` is the UTF-16
    /// offset of the partial destination in that text.
    public struct DestinationContext: Equatable, Sendable {
        public var start: Int
        public var isImage: Bool
        public var partial: String
    }

    public static func destinationContext(beforeCaret text: String) -> DestinationContext? {
        let chars = Array(text.utf16)
        var i = chars.count - 1
        // Back to the "(" that opens the destination; a ")" or (outside <…>) a space means the
        // caret is not in one.
        var sawSpace = false
        while i >= 0, chars[i] != 0x28 {
            if chars[i] == 0x29 || chars[i] == 0x0A { return nil }
            if chars[i] == 0x20 || chars[i] == 0x09 { sawSpace = true }
            i -= 1
        }
        guard i >= 1, chars[i - 1] == 0x5D else { return nil }  // "]("
        let start = i + 1
        let partial = String(utf16CodeUnits: Array(chars[start...]), count: chars.count - start)
        if sawSpace && !partial.hasPrefix("<") { return nil }
        // The "[" that opens the link text, and a "!" before it for images.
        var depth = 0, j = i - 1
        while j >= 0 {
            if chars[j] == 0x5D { depth += 1 } else if chars[j] == 0x5B { depth -= 1; if depth == 0 { break } }
            j -= 1
        }
        guard j >= 0 else { return nil }
        return DestinationContext(start: start, isImage: j >= 1 && chars[j - 1] == 0x21, partial: partial)
    }

    /// Destinations for files matching what was typed, best first: relative to the document's
    /// folder, ranked fuzzily (nearer files first when nothing is typed yet).
    public static func completions(for partial: String, files: [URL], from documentFolder: URL, limit: Int = 50) -> [String] {
        FileCompletions(files: files, from: documentFolder).completions(for: partial, limit: limit)
    }

    /// The files offered for link completion from one document folder, prepared once (relative
    /// paths, match candidates, the order for an empty query) so that each keystroke only ranks.
    public struct FileCompletions: Sendable {
        /// Relative paths, nearest first: inside the folder before outside it, then by depth and name.
        private let paths: [String]
        private let candidates: [FuzzyMatch.Candidate]

        public var count: Int { paths.count }

        public init(files: [URL], from documentFolder: URL) {
            let keyed = files.map { file -> (path: String, outside: Bool, depth: Int) in
                let path = MarkdownLinks.relativePath(from: documentFolder, to: file)
                return (path, path.hasPrefix("../"), path.reduce(1) { $1 == "/" ? $0 + 1 : $0 })
            }
            let sorted = keyed.sorted { a, b in
                if a.outside != b.outside { return !a.outside }
                return a.depth != b.depth ? a.depth < b.depth : a.path.localizedStandardCompare(b.path) == .orderedAscending
            }
            paths = sorted.map(\.path)
            candidates = paths.map(FuzzyMatch.Candidate.init)
        }

        public func completions(for partial: String, limit: Int = 50) -> [String] {
            let query = FuzzyMatch.Query(partial.hasPrefix("<") ? String(partial.dropFirst()) : partial)
            if query.isEmpty { return paths.prefix(limit).map(MarkdownLinks.destination) }
            return FuzzyMatch.rank(query, Array(candidates.indices), limit: limit) { candidates[$0] }
                .map { MarkdownLinks.destination(paths[$0.item]) }
        }
    }

    /// Name for a pasted image, e.g. `image-20261209-143005.png` (no spaces, sorts by time).
    public static func pastedImageName(at date: Date, extension ext: String = "png") -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(format: "image-%04d%02d%02d-%02d%02d%02d.%@", c.year ?? 0, c.month ?? 0, c.day ?? 0,
                      c.hour ?? 0, c.minute ?? 0, c.second ?? 0, ext)
    }

    /// Writes an attachment, creating its folder if needed. Never replaces an existing file
    /// (compare-and-write with "must not exist"). Call off the main actor.
    public static func writeAttachment(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        _ = try CoordinatedFileIO.write(data, to: url, expectedBase: nil)
    }
}
