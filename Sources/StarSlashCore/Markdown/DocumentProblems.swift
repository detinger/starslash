import Foundation

/// Problems in a document that the preview does not show and the export would hide: links and
/// images to files that do not exist, `#anchor` links to nothing in the document, identifiers
/// given twice (`{#fig:a}`), footnotes without a note (or notes nothing refers to, or defined
/// twice), and citations the bibliography lacks. File existence comes from the caller (`fileExists`), so this stays testable; call
/// `check` off the main actor, since checking files is I/O.
public enum DocumentProblems {
    public struct Problem: Sendable, Hashable, Identifiable {
        public enum Kind: Sendable, Hashable { case missingFile, missingAnchor, duplicateAnchor, footnote, citation }
        public var kind: Kind
        public var message: String
        /// 1-based line, 1-based UTF-16 column and UTF-16 length of the text concerned.
        public var line: Int
        public var column: Int
        public var length: Int
        public var id: String { "\(line):\(column):\(message)" }

        public init(kind: Kind, message: String, line: Int, column: Int, length: Int) {
            self.kind = kind
            self.message = message
            self.line = line
            self.column = column
            self.length = length
        }
    }

    /// Links, images and footnotes.
    /// - Parameter anchors: the document's heading anchors (the preview's outline). A link to an
    ///   anchor that an attribute (`{#fig:graf}`) defines, or to a citeproc reference
    ///   (`#ref-key`), is not reported.
    /// - Parameter defines: for a link to `file.md#anchor`, whether that document has the anchor;
    ///   nil when it cannot tell (not Markdown, not readable, not downloaded).
    public static func check(_ text: String, document: URL, anchors: Set<String>,
                             fileExists: (URL) -> Bool, defines: ((URL, String) -> Bool?)? = nil) -> [Problem] {
        let ns = text as NSString
        var problems: [Problem] = []
        // Line starts, for turning offsets into lines and columns.
        var lineStarts = [0]
        var search = NSRange(location: 0, length: ns.length)
        while true {
            let newline = ns.range(of: "\n", options: .literal, range: search)
            guard newline.location != NSNotFound else { break }
            lineStarts.append(NSMaxRange(newline))
            search = NSRange(location: NSMaxRange(newline), length: ns.length - NSMaxRange(newline))
        }
        func add(_ kind: Problem.Kind, _ message: String, _ range: NSRange) {
            var low = 0, high = lineStarts.count - 1
            while low < high {
                let mid = (low + high + 1) / 2
                if lineStarts[mid] <= range.location { low = mid } else { high = mid - 1 }
            }
            problems.append(Problem(kind: kind, message: message, line: low + 1,
                                    column: range.location - lineStarts[low] + 1, length: range.length))
        }

        // The block structure, read once and only when something needs it.
        var scanned: PandocBlocks.Lines?
        func blocks() -> PandocBlocks.Lines {
            if let scanned { return scanned }
            let lines = PandocBlocks.lines(of: ns)
            scanned = lines
            return lines
        }

        // Links and images.
        var checked: [URL: Bool] = [:]
        for occurrence in MarkdownLinks.occurrences(in: text, blocks: blocks) {
            switch MarkdownLinks.target(of: occurrence.destination, from: document) {
            case .file(let url, let fragment):
                let exists = checked[url] ?? fileExists(url)
                checked[url] = exists
                if !exists {
                    add(.missingFile, "“\(occurrence.destination)” does not exist", occurrence.range)
                } else if let fragment, !fragment.isEmpty, !fragment.hasPrefix("ref-"), defines?(url, fragment) == false {
                    add(.missingAnchor, "No heading “#\(fragment)” in “\(url.lastPathComponent)”", occurrence.range)
                }
            case .heading(let anchor):
                if !anchors.contains(anchor), !anchor.hasPrefix("ref-"), !definesAttribute(anchor, in: text) {
                    add(.missingAnchor, "No heading “#\(anchor)” in this document", occurrence.range)
                }
            case .web, nil:
                break
            }
        }

        // Identifiers given twice: Pandoc gives both elements the id, and links go to the first.
        if text.contains("{") {
            let code = MarkdownBlockScanner.regions(in: ns)
            let indentedCode = blocks().indentedCodeStarts
            let comments = Citations.notCitations(inText: ns)
            var spans: [Int: [NSRange]] = [:]
            var seen: Set<String> = []
            for match in attributeIdentifier.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                let location = match.range.location
                guard !code.contains(where: { NSLocationInRange(location, $0.range) }),
                      !comments.contains(where: { NSLocationInRange(location, $0) }) else { continue }
                let line = ns.lineRange(for: NSRange(location: location, length: 0))
                guard !indentedCode.contains(line.location) else { continue }
                let inLine = spans[line.location] ?? {
                    let content = ns.substring(with: line)
                    let spans = MarkdownLinks.codeSpans(in: content as NSString)
                    return spans + Citations.literalRanges(inLine: content, codeSpans: spans)
                }()
                spans[line.location] = inLine
                guard !inLine.contains(where: { NSLocationInRange(location - line.location, $0) }) else { continue }
                let identifier = ns.substring(with: match.range(at: 1))
                if !seen.insert(identifier).inserted {
                    add(.duplicateAnchor, "“#\(identifier)” is given more than once; links go to the first", match.range)
                }
            }
        }

        // Footnotes. Pandoc keeps the first note of a label: the later ones are the problem.
        let markers = MarkdownFootnotes.markers(in: ns, blocks: blocks)
        var defined: Set<String> = [], referenced: Set<String> = []
        for marker in markers {
            if marker.isDefinition { defined.insert(marker.label) } else { referenced.insert(marker.label) }
        }
        var seen: Set<String> = []
        for marker in markers {
            if marker.isDefinition {
                if !seen.insert(marker.label).inserted {
                    add(.footnote, "Note [^\(marker.label)] is defined more than once", marker.range)
                } else if !referenced.contains(marker.label) {
                    add(.footnote, "Note [^\(marker.label)] is not referenced in the text", marker.range)
                }
            } else if !defined.contains(marker.label) {
                add(.footnote, "Footnote [^\(marker.label)] has no note", marker.range)
            }
        }
        return sorted(problems)
    }

    /// Citations: each key the bibliography lacks, once (at its first use); or, when the document
    /// cites but names no bibliography, or names a style or bibliography on the web (which is not
    /// downloaded), one problem at the first citation.
    /// - Parameters:
    ///   - hasBibliography: whether the front matter names one (`bibliography:` or `references:`).
    ///   - remote: the front matter's citeproc files on the web (`Citations.remoteResources`).
    ///   - lacks: whether the bibliography is known to lack a key (false while it loads).
    public static func citations(_ uses: [Citations.Use], hasBibliography: Bool, remote: [String] = [],
                                 lacks: (String) -> Bool) -> [Problem] {
        if !remote.isEmpty {
            return uses.first.map {
                [Problem(kind: .citation, message: "Citations will not be formatted: \(remote.map { "“\($0)”" }.joined(separator: ", ")) is on the web, and nothing is downloaded",
                         line: $0.line, column: $0.column, length: $0.length)]
            } ?? []
        }
        guard hasBibliography else {
            return uses.first.map {
                [Problem(kind: .citation, message: "Citations, but the front matter names no bibliography",
                         line: $0.line, column: $0.column, length: $0.length)]
            } ?? []
        }
        var reported: Set<String> = []
        return uses.compactMap { use in
            guard lacks(use.key), reported.insert(use.key).inserted else { return nil }
            return Problem(kind: .citation, message: "@\(use.key) is not in the bibliography",
                           line: use.line, column: use.column, length: use.length)
        }
    }

    public static func sorted(_ problems: [Problem]) -> [Problem] {
        problems.sorted { ($0.line, $0.column) < ($1.line, $1.column) }
    }

    /// The identifiers attributes give in `text` (`{#fig:a}`, `{.class #b}`).
    public static func attributeIdentifiers(in text: String) -> Set<String> {
        guard text.contains("{") else { return [] }
        let matches = attributeIdentifier.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length))
        return Set(matches.map { (text as NSString).substring(with: $0.range(at: 1)) })
    }

    /// The identifiers attributes give in `text`, each once, in the order they first appear.
    public static func orderedAttributeIdentifiers(in text: String) -> [String] {
        guard text.contains("{") else { return [] }
        var seen: Set<String> = []
        return attributeIdentifier.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length))
            .map { (text as NSString).substring(with: $0.range(at: 1)) }
            .filter { seen.insert($0).inserted }
    }

    private static let attributeIdentifier = try! NSRegularExpression(pattern: #"\{[^}\n]*?#([^\s}#]+)(?=[\s}])"#)

    /// Whether an attribute in `text` gives something the identifier `anchor` (`{#anchor}`,
    /// `{.class #anchor}`).
    public static func definesAttribute(_ anchor: String, in text: String) -> Bool {
        guard text.contains("#" + anchor) else { return false }
        let pattern = #"\{[^}\n]*#"# + NSRegularExpression.escapedPattern(for: anchor) + #"(?=[\s}])"#
        return (try? NSRegularExpression(pattern: pattern))?.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }
}
