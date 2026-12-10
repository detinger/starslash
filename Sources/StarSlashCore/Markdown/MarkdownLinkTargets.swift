import Foundation

/// Following links from the source (⌘-click, Go ▸ Open Link): which link is at a position, and
/// where its destination leads from the document.
extension MarkdownLinks {
    public enum Target: Equatable, Sendable {
        /// http, https or mailto; opened in the default app.
        case web(URL)
        /// A file, with the heading anchor after `#` if any.
        case file(URL, fragment: String?)
        /// A heading in the same document (`#anchor`).
        case heading(String)
    }

    /// The destination of the link at `offset` (UTF-16) in `text`: an inline link or image
    /// `[text](dest "title")`, a reference link `[text][ref]` or `[ref]` with its definition
    /// anywhere in the text, a definition `[ref]: dest`, an autolink `<https://…>` or a bare URL.
    public static func destination(at offset: Int, in text: NSString) -> String? {
        guard offset >= 0, offset <= text.length else { return nil }
        let lineRange = text.lineRange(for: NSRange(location: offset, length: 0))
        let line = text.substring(with: lineRange)
        let column = offset - lineRange.location
        let ns = line as NSString
        let whole = NSRange(location: 0, length: ns.length)
        func hit(_ regex: NSRegularExpression) -> NSTextCheckingResult? {
            regex.matches(in: line, range: whole).first { $0.range.location <= column && column < NSMaxRange($0.range) }
        }
        if let match = hit(Patterns.definition) ?? hit(Patterns.inline) ?? hit(Patterns.autolink) {
            return unwrapped(ns.substring(with: match.range(at: 1)))
        }
        if let match = hit(Patterns.reference) {
            // `[text][ref]`, `[ref][]` or `[ref]`: the label is the second brackets unless empty.
            let label = match.range(at: 2).location != NSNotFound && match.range(at: 2).length > 0
                ? ns.substring(with: match.range(at: 2)) : ns.substring(with: match.range(at: 1))
            if let found = definition(of: label, in: text) { return found }
        }
        if let match = hit(Patterns.bareURL) {
            return ns.substring(with: match.range).trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?'\"*_~"))
        }
        return nil
    }

    /// Where `destination` leads from `document`. Nil for empty destinations and schemes other
    /// than http, https, mailto and file (the preview's rule, PLAN.md §12).
    public static func target(of destination: String, from document: URL) -> Target? {
        let d = destination.trimmingCharacters(in: .whitespaces)
        guard !d.isEmpty else { return nil }
        if d.hasPrefix("#") {
            let anchor = String(d.dropFirst())
            return anchor.isEmpty ? nil : .heading(anchor.removingPercentEncoding ?? anchor)
        }
        if let colon = d.firstIndex(of: ":"), d.distance(from: d.startIndex, to: colon) >= 2,
           d[..<colon].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "+.-".contains($0)) }),
           d.first?.isLetter == true {
            switch d[..<colon].lowercased() {
            case "http", "https", "mailto": return URL(string: d).map(Target.web)
            case "file":
                guard let url = URL(string: d), url.isFileURL else { return nil }
                return .file(URL(fileURLWithPath: url.path(percentEncoded: false)).standardizedFileURL,
                             fragment: url.fragment(percentEncoded: false).flatMap { $0.isEmpty ? nil : $0 })
            default: return nil
            }
        }
        var path = Substring(d), fragment: String?
        if let hash = d.firstIndex(of: "#") {
            path = d[..<hash]
            let raw = String(d[d.index(after: hash)...])
            fragment = raw.isEmpty ? nil : (raw.removingPercentEncoding ?? raw)
        }
        let decoded = path.removingPercentEncoding ?? String(path)
        guard !decoded.isEmpty else { return nil }
        let folder = document.deletingLastPathComponent()
        let url = decoded.hasPrefix("/") ? URL(fileURLWithPath: decoded) : URL(fileURLWithPath: decoded, relativeTo: folder)
        return .file(url.standardizedFileURL, fragment: fragment)
    }

    /// A link destination written in a document: inline links and images, and reference
    /// definitions. Links in code (fenced, indented or spans) are not included.
    public struct Occurrence: Sendable, Hashable {
        /// The destination as written, including `<…>` if present.
        public var range: NSRange
        /// The destination with `<…>` and escapes removed.
        public var destination: String
        /// 1-based line.
        public var line: Int
    }

    public static func occurrences(in text: String) -> [Occurrence] {
        occurrences(in: text, blocks: nil)
    }

    /// `blocks`: `PandocBlocks.lines` of `text`, when the caller has it.
    static func occurrences(in text: String, blocks: (() -> PandocBlocks.Lines)?) -> [Occurrence] {
        let ns = text as NSString
        guard text.contains("](") || text.contains("]:") else { return [] }
        let code = MarkdownBlockScanner.regions(in: ns)
        let indentedCode = (blocks?() ?? PandocBlocks.lines(of: ns, code: code)).indentedCodeStarts
        var result: [Occurrence] = []
        // Lines end at "\n" only, as in the editor and the search (NSString.lineRange would also
        // end them at CR, U+2028 and U+2029, and the line numbers would disagree).
        var lineNumber = 0, location = 0
        while location < ns.length {
            let newline = ns.range(of: "\n", options: .literal, range: NSRange(location: location, length: ns.length - location))
            let end = newline.location == NSNotFound ? ns.length : newline.location
            let lineRange = NSRange(location: location, length: end - location)
            lineNumber += 1
            location = end + 1
            if MarkdownBlockScanner.isInsideCode(lineStart: lineRange.location, regions: code)
                || indentedCode.contains(lineRange.location) { continue }
            let line = ns.substring(with: lineRange)
            // Cheap test first: most lines have no link.
            guard line.contains("](") || line.contains("]:") else { continue }
            let spans = codeSpans(in: line as NSString)
            let whole = NSRange(location: 0, length: (line as NSString).length)
            for regex in [Patterns.inline, Patterns.definition] {
                for match in regex.matches(in: line, range: whole) {
                    let raw = match.range(at: 1)
                    guard raw.location != NSNotFound, raw.length > 0,
                          !spans.contains(where: { NSLocationInRange(match.range.location, $0) }) else { continue }
                    result.append(Occurrence(range: NSRange(location: lineRange.location + raw.location, length: raw.length),
                                             destination: unwrapped((line as NSString).substring(with: raw)), line: lineNumber))
                }
            }
        }
        return result.sorted { $0.range.location < $1.range.location }
    }

    /// Code spans on one line: a run of backticks up to the next run of the same length.
    static func codeSpans(in line: NSString) -> [NSRange] {
        var spans: [NSRange] = []
        var i = 0
        let n = line.length
        func run(at j: Int) -> Int { var k = j; while k < n, line.character(at: k) == 0x60 { k += 1 }; return k - j }
        while i < n {
            guard line.character(at: i) == 0x60 else { i += 1; continue }
            let open = run(at: i)
            var j = i + open, closed = false
            while j < n {
                if line.character(at: j) == 0x60 {
                    let close = run(at: j)
                    if close == open { spans.append(NSRange(location: i, length: j + close - i)); i = j + close; closed = true; break }
                    j += close
                } else {
                    j += 1
                }
            }
            if !closed { i += open }
        }
        return spans
    }

    // MARK: Helpers

    private enum Patterns {
        // Link text allows one level of nested brackets (`[![alt](img)](target)`, `[a [b] c](d)`).
        static let inline = regex(#"!?\[(?:[^\[\]\\\n]|\\.|\[[^\]\n]*\])*\]\(\s*(<[^>\n]*>|(?:[^\s()\\]|\\.|\([^\s()]*\))*)(?:\s+(?:"[^"\n]*"|'[^'\n]*'|\([^)\n]*\)))?\s*\)"#)
        static let definition = regex(#"^ {0,3}\[(?!\^)[^\]\n]+\]:[ \t]*(<[^>\n]*>|\S+)"#)
        static let autolink = regex(#"<((?:https?|mailto|file):[^>\s]+)>"#)
        static let reference = regex(#"\[(?![\^@])((?:[^\[\]\\\n]|\\.)+)\](?:\[((?:[^\[\]\\\n]|\\.)*)\])?(?![(:])"#)
        static let bareURL = regex(#"(?:https?://|mailto:)[^\s<>()\[\]]+"#)

        static func regex(_ pattern: String) -> NSRegularExpression {
            // The patterns are constants; a typo is a programming error caught by the tests.
            try! NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines])
        }
    }

    /// `[label]: destination` anywhere in the text; labels match case-insensitively with runs of
    /// whitespace collapsed, as in CommonMark.
    static func definition(of label: String, in text: NSString) -> String? {
        let wanted = normalizedLabel(label)
        guard !wanted.isEmpty else { return nil }
        let regex = try? NSRegularExpression(pattern: #"^ {0,3}\[(?!\^)([^\]\n]+)\]:[ \t]*(<[^>\n]*>|\S+)"#, options: [.anchorsMatchLines])
        for match in regex?.matches(in: text as String, range: NSRange(location: 0, length: text.length)) ?? [] {
            if normalizedLabel(text.substring(with: match.range(at: 1))) == wanted {
                return unwrapped(text.substring(with: match.range(at: 2)))
            }
        }
        return nil
    }

    static func normalizedLabel(_ label: String) -> String {
        label.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// `<a b.md>` → `a b.md`; backslash escapes are removed.
    static func unwrapped(_ destination: String) -> String {
        var d = destination
        if d.hasPrefix("<"), d.hasSuffix(">"), d.count >= 2 { d = String(d.dropFirst().dropLast()) }
        guard d.contains("\\") else { return d }
        var result = "", escaped = false
        for c in d {
            if escaped { result.append(c); escaped = false } else if c == "\\" { escaped = true } else { result.append(c) }
        }
        return result
    }
}
