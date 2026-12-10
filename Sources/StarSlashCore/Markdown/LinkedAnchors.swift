import Foundation

/// The headings of other documents, for links to `file.md#heading` and for Go to Heading in
/// Workspace: each file read and rendered off the main actor, and kept while its modification
/// date stays the same. A file not downloaded from iCloud is not read (that would download it):
/// its headings are unknown.
public final class LinkedAnchors: @unchecked Sendable {
    public static let shared = LinkedAnchors()

    public init() {}
    private let lock = NSLock()
    private var cache: [URL: Document] = [:]
    private static let markdown: Set<String> = ["md", "markdown", "mdown", "mkd", "qmd", "rmd"]
    private static let limit = 5000

    private struct Document {
        var date: Date
        var outline: [OutlineItem]
        /// Identifiers given by attributes (`{#fig:a}`) that are not heading anchors, in order.
        var attributes: [String]
        var anchors: [String] { outline.map(\.anchor) + attributes }
    }

    /// Whether the Markdown file `url` has a heading (or attribute) `fragment`; nil when unknown.
    public func defines(_ url: URL, _ fragment: String) -> Bool? {
        anchors(of: url)?.contains(fragment)
    }

    /// The anchors of the Markdown file `url` in document order (headings, then attribute
    /// identifiers); nil when unknown. Reads the file when it changed: call off the main actor.
    public func anchors(of url: URL) -> [String]? {
        document(url)?.anchors
    }

    /// The headings of the Markdown file `url`, as the preview's outline gives them; nil when
    /// unknown. Reads the file when it changed: call off the main actor.
    public func outline(of url: URL) -> [OutlineItem]? {
        document(url)?.outline
    }

    /// The anchors last read for `url` (by `anchors(of:)`, `outline(of:)` or `defines`), without
    /// reading anything: for the main actor.
    public func cachedAnchors(of url: URL) -> [String]? {
        lock.lock()
        defer { lock.unlock() }
        return cache[url]?.anchors
    }

    private func document(_ url: URL) -> Document? {
        guard Self.markdown.contains(url.pathExtension.lowercased()) else { return nil }
        var fresh = url
        fresh.removeAllCachedResourceValues()
        guard let values = try? fresh.resourceValues(forKeys: [.contentModificationDateKey, .ubiquitousItemDownloadingStatusKey]),
              let date = values.contentModificationDate,
              values.ubiquitousItemDownloadingStatus != .notDownloaded else { return nil }
        lock.lock()
        let cached = cache[url]
        lock.unlock()
        if let cached, cached.date == date { return cached }
        guard let data = try? CoordinatedFileIO.read(url).0, let text = try? TextFileCodec.decode(data).text else { return nil }
        let outline = MarkdownPreviewRenderer.render(text).outline
        let headings = Set(outline.map(\.anchor))
        let document = Document(date: date, outline: outline,
                                attributes: DocumentProblems.orderedAttributeIdentifiers(in: text).filter { !headings.contains($0) })
        lock.lock()
        if cache.count >= Self.limit { cache.removeAll() }
        cache[url] = document
        lock.unlock()
        return document
    }
}
