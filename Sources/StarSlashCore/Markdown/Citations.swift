import Foundation

/// Pandoc citations (`[@key]`, `[see @key, p. 3]`, `@key`): which bibliography files a document
/// names, the entries in them, the key being typed at the caret, and completion text.
///
/// The bibliography is what Pandoc would use: the front matter's `bibliography:` (a path or a
/// list), relative to the document's folder as the export runs Pandoc there, and the entries of
/// `references:`. Pandoc does not expand `~` in these paths, so neither does this.
public enum Citations {
    public struct Entry: Sendable, Equatable, Hashable {
        public var key: String
        /// "Smith", "Smith & Doe" or "Smith et al." (family names; editors when there is no author).
        public var authors: String
        public var year: String
        public var title: String
        /// 1-based line of the entry in its file (in the front matter's lines for `references:`,
        /// counted from the line after `---`); 0 when unknown (CSL JSON).
        public var line: Int

        public init(key: String, authors: String = "", year: String = "", title: String = "", line: Int = 0) {
            self.key = key
            self.authors = authors
            self.year = year
            self.title = title
            self.line = line
        }

        /// Who, when and what, for display ("Smith & Doe 2020 · A Study").
        public var summary: String {
            let who = [authors, year].filter { !$0.isEmpty }.joined(separator: " ")
            return [who, title].filter { !$0.isEmpty }.joined(separator: " · ")
        }

        /// One line for the completion list: the key, then who, when and what.
        public var completionText: String {
            var short = self
            short.title = Citations.shortened(title, to: 70)
            return short.summary.isEmpty ? key : key + "  " + short.summary
        }
    }

    // MARK: Bibliography of a document

    /// The bibliography files named in the front matter, resolved against the document's folder.
    public static func bibliographyFiles(in frontMatter: FrontMatter?, documentFolder: URL) -> [URL] {
        guard let frontMatter else { return [] }
        return frontMatter.list(for: "bibliography").compactMap { path in
            guard !path.isEmpty, !isRemote(path) else { return nil }
            let url = path.hasPrefix("/") ? URL(fileURLWithPath: path) : documentFolder.appendingPathComponent(path)
            return url.standardizedFileURL
        }
    }

    /// The front matter's `csl:` (or `citation-style:`), `bibliography:` and
    /// `citation-abbreviations:` values that are web addresses. With `--citeproc` Pandoc downloads
    /// them; the app fetches nothing from the network (AGENTS.md), so it does not run citeproc for
    /// such a document. A quick check on the first front matter block only:
    /// `CiteprocResources.check` asks Pandoc before citeproc runs.
    public static func remoteResources(in frontMatter: FrontMatter?) -> [String] {
        guard let frontMatter else { return [] }
        return CiteprocResources.keys.flatMap { frontMatter.list(for: $0) }.filter(isRemote)
    }

    /// A URL with a scheme Pandoc would fetch (not `file:` or `data:`; one letter is a drive).
    static func isRemote(_ value: String) -> Bool {
        guard let colon = value.firstIndex(of: ":"), value.distance(from: value.startIndex, to: colon) > 1 else { return false }
        let scheme = value[..<colon].lowercased()
        guard scheme.first?.isLetter == true, scheme.allSatisfy({ $0.isLetter || $0.isNumber || "+-.".contains($0) }) else { return false }
        return scheme != "file" && scheme != "data"
    }

    /// Why citeproc is left off for a document that names `remote` resources.
    public static func remoteResourcesMessage(_ remote: [String]) -> String {
        remoteResourcesMessage(CiteprocResources.Found(urls: remote))
    }

    public static func remoteResourcesMessage(_ found: CiteprocResources.Found) -> String {
        "Citations were not formatted: " + found.reason
    }

    /// Whether Pandoc should process citations: the front matter names a bibliography or has
    /// references, and does not turn citeproc off (`citeproc: false`).
    public static func usesCiteproc(_ frontMatter: FrontMatter?) -> Bool {
        guard let frontMatter else { return false }
        if let setting = frontMatter.value(for: "citeproc")?.lowercased(), ["false", "no", "off"].contains(setting) { return false }
        return !frontMatter.list(for: "bibliography").isEmpty || frontMatter.fields.contains { $0.key == "references" }
    }

    public enum Format: Sendable {
        case bibtex, cslJSON, cslYAML

        /// By file extension, as Pandoc decides; nil for formats not read here.
        public init?(url: URL) {
            switch url.pathExtension.lowercased() {
            case "bib", "bibtex": self = .bibtex
            case "json": self = .cslJSON
            case "yaml", "yml": self = .cslYAML
            default: return nil
            }
        }
    }

    public static func entries(in data: Data, format: Format) -> [Entry] {
        // Windows line endings and a byte order mark, as Zotero on Windows may write them.
        func text() -> String {
            var text = String(decoding: data, as: UTF8.self)
            if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
            return TextFileCodec.normalizeLineEndings(text)
        }
        switch format {
        case .bibtex: return bibTeXEntries(in: text())
        case .cslJSON: return cslJSONEntries(in: data)
        case .cslYAML: return cslYAMLEntries(in: text())
        }
    }

    /// Reads and parses a bibliography file (coordinated, for iCloud). Call off the main actor.
    public static func load(_ url: URL) throws -> [Entry] {
        guard let format = Format(url: url) else { return [] }
        return entries(in: try CoordinatedFileIO.read(url).0, format: format)
    }

    // MARK: Typing a citation

    /// A citation key being typed: `@` and the key so far, with the caret at the end of
    /// `textBeforeCaret` (the caret's line up to the caret). `start` is the UTF-16 offset of the
    /// first character after `@`. The `@` must not follow a letter or digit (see `keyPattern`), so
    /// e-mail addresses do not count.
    public struct KeyContext: Equatable, Sendable {
        public var start: Int
        public var partial: String
    }

    public static func keyContext(beforeCaret text: String) -> KeyContext? {
        let chars = Array(text.utf16)
        var i = chars.count
        while i > 0, isKeyCharacter(chars[i - 1]) { i -= 1 }
        guard i > 0, chars[i - 1] == 0x40 else { return nil }  // "@"
        let at = i - 1
        if at > 0 {
            // As in `keyPattern`: not after a letter, digit, "." or "\", except an escaped "\"
            // or "." and an ellipsis.
            let before = chars[at - 1]
            let escaped = at > 1 && chars[at - 2] == 0x5C
            let ellipsis = at > 2 && chars[at - 2] == 0x2E && chars[at - 3] == 0x2E
            if before == 0x5C, !escaped { return nil }
            if before == 0x2E, !escaped, !ellipsis { return nil }
            if let scalar = UnicodeScalar(before), isLetterOrNumber(scalar) { return nil }
        }
        // Keys start with a letter, digit or "_".
        if i < chars.count, let first = UnicodeScalar(chars[i]), !(isLetterOrNumber(first) || first == "_") {
            return nil
        }
        return KeyContext(start: i, partial: String(utf16CodeUnits: Array(chars[i...]), count: chars.count - i))
    }

    /// Letters, digits, `_` and the punctuation Pandoc allows inside a key (`:.#$%&-+?<>~/`).
    static func isKeyCharacter(_ c: UInt16) -> Bool {
        guard let scalar = UnicodeScalar(c) else { return false }
        if c >= 0x80 { return isLetterOrNumber(scalar) }
        return isLetterOrNumber(scalar) || "_:.#$%&-+?<>~/".unicodeScalars.contains(scalar)
    }

    /// A letter or number (`\p{L}`, `\p{N}`), as Haskell's `isAlphaNum`, which Pandoc uses:
    /// combining marks are neither.
    static func isLetterOrNumber(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .decimalNumber, .letterNumber, .otherNumber: return true
        default: return false
        }
    }

    /// A citation in the document: `@key` (in `[@key]`, `[-@key]`, `[see @a; @b]` or in-text).
    public struct Use: Sendable, Hashable {
        public var key: String
        /// 1-based line in the whole document.
        public var line: Int
        /// 1-based UTF-16 column of the `@`.
        public var column: Int
        /// UTF-16 length of `@key`.
        public var length: Int
    }

    /// The citations in `text`, in order, as Pandoc reads them (`keyPattern`): not in the front
    /// matter, code (fenced, indented or spans), math, HTML comments and tags, link destinations,
    /// reference definitions or autolinks, nor e-mail addresses, `@` right after emphasis
    /// (`*x*@key`), example list markers (`(@label)`, `@label.`) or references to their labels.
    public static func uses(in text: String) -> [Use] {
        let ns = text as NSString
        guard ns.range(of: "@").location != NSNotFound else { return [] }
        let skippedLines = FrontMatter.split(text).0?.lineCount ?? 0
        let code = MarkdownBlockScanner.regions(in: ns)
        let spanning = notCitations(inText: ns)

        let blocks = PandocBlocks.lines(of: ns, skippingLines: skippedLines, code: code)
        let lines = blocks.ranges, indentedCode = blocks.indentedCode
        // Example list labels: `(@good)` and `@good.` starting an item, and later references to them.
        var markers: [Int: NSRange] = [:], exampleLabels = Set<String>()
        for item in blocks.listItems where item.followsBlankOrItem {
            let text = item.text as NSString
            guard let marker = exampleListMarker.firstMatch(in: item.text, range: NSRange(location: 0, length: text.length)) else { continue }
            markers[item.line] = NSRange(location: item.offset + marker.range.location, length: marker.range.length)
            let label = marker.range(at: 1).location != NSNotFound ? marker.range(at: 1) : marker.range(at: 2)
            if label.length > 0 { exampleLabels.insert(text.substring(with: label)) }
        }

        var result: [Use] = []
        for (index, range) in lines.enumerated() where index >= skippedLines && !indentedCode.contains(index) {
            guard !MarkdownBlockScanner.isInsideCode(lineStart: range.location, regions: code) else { continue }
            let line = ns.substring(with: range)
            guard line.contains("@") else { continue }
            let lineNS = line as NSString
            let excluded = notCitations(in: line) + (markers[index].map { [$0] } ?? [])
            for match in usePattern.matches(in: line, range: NSRange(location: 0, length: lineNS.length)) {
                let at = match.range.location
                guard !excluded.contains(where: { NSLocationInRange(at, $0) }),
                      !spanning.contains(where: { NSLocationInRange(range.location + at, $0) }),
                      !followsClosingEmphasis(lineNS, at: at) else { continue }
                let key = lineNS.substring(with: match.range(at: 1))
                guard !exampleLabels.contains(key) else { continue }
                result.append(Use(key: key, line: index + 1, column: at + 1, length: match.range.length))
            }
        }
        return result
    }

    /// Whether the `@` at `index` comes right after the closing `*` or `_` run of emphasis
    /// (`*x*@key`), where Pandoc reads no citation.
    static func followsClosingEmphasis(_ line: NSString, at index: Int) -> Bool {
        guard index > 1 else { return false }
        let delimiter = line.character(at: index - 1)
        guard delimiter == 0x2A || delimiter == 0x5F else { return false }  // * _
        var start = index - 1
        while start > 0, line.character(at: start - 1) == delimiter { start -= 1 }
        let run = index - start
        guard run <= 3, start > 0, let before = UnicodeScalar(line.character(at: start - 1)),
              !before.properties.isWhitespace else { return false }
        // An opening run earlier: the same delimiters followed by something other than white space.
        var position = 0
        while position + run < start {
            if (0..<run).allSatisfy({ line.character(at: position + $0) == delimiter }),
               position == 0 || line.character(at: position - 1) != delimiter,
               let next = UnicodeScalar(line.character(at: position + run)),
               !next.properties.isWhitespace, line.character(at: position + run) != delimiter {
                return true
            }
            position += 1
        }
        return false
    }

    /// The citation key at `offset` (UTF-16) in `text`: on the `@` or in the key; not in a code span.
    public static func key(at offset: Int, in text: NSString) -> String? {
        guard offset >= 0, offset <= text.length else { return nil }
        let lineRange = text.lineRange(for: NSRange(location: offset, length: 0))
        let line = text.substring(with: lineRange)
        let column = offset - lineRange.location
        let match = usePattern.matches(in: line, range: NSRange(location: 0, length: (line as NSString).length))
            .first { $0.range.location <= column && column < NSMaxRange($0.range) }
        guard let match, !notCitations(in: line).contains(where: { NSLocationInRange(match.range.location, $0) })
        else { return nil }
        return (line as NSString).substring(with: match.range(at: 1))
    }

    /// A regular expression for workspace search that finds `@key` but not longer keys that
    /// start with it (`@smith2020a`, `@smith2020:x`).
    public static func searchPattern(for key: String) -> String {
        "@" + NSRegularExpression.escapedPattern(for: key) + #"(?![\p{L}\p{N}_]|[:.#$%&+?<>~/-][\p{L}\p{N}_])"#
    }

    /// Where `@` can start a citation, as Pandoc reads it: not right after a letter, digit, `.` or
    /// `\` (so e-mail addresses do not count, but `(@key`, `"@key"`, `x/@key` do), except after
    /// an escaped `\\` or `\.` and an ellipsis. A combining mark is not a letter here, as in Pandoc.
    public static let citationStart = #"(?:(?<![\p{L}\p{N}.\\])|(?<=\\[\\.])|(?<=\.\.\.))@"#

    /// `@key` as Pandoc reads it (`citationStart`); a key's punctuation must be followed by more
    /// key, so `@smith.` ends before the full stop.
    public static let keyPattern = citationStart + #"([\p{L}\p{N}_](?:[\p{L}\p{N}_]|[:.#$%&+?<>~/-](?=[\p{L}\p{N}_]))*)"#
    static let usePattern = try! NSRegularExpression(pattern: keyPattern)

    /// Parts of a line where Pandoc reads no citation: code spans, link destinations, autolinks
    /// (`<https://x.org/@user>`), an example list marker at the start (`(@label)`), math
    /// (`$…$`, `$$…$$`), HTML comments and tags, and a reference definition (`[x]: url "title"`).
    static func notCitations(in line: String) -> [NSRange] {
        let ns = line as NSString
        let spans = MarkdownLinks.codeSpans(in: ns)
        var ranges = spans
        if line.contains("](") || line.contains("]:") { ranges += MarkdownLinks.occurrences(in: line).map(\.range) }
        let whole = NSRange(location: 0, length: ns.length)
        ranges += autolink.matches(in: line, range: whole).map(\.range)
        ranges += exampleMarker.matches(in: line, range: whole).map(\.range)
        ranges += literalRanges(inLine: line, codeSpans: spans)
        if line.contains("]:"), referenceDefinition.firstMatch(in: line, range: whole) != nil { ranges.append(whole) }
        return ranges
    }

    /// Math and HTML tags or comments in a line, with its code spans (`codeSpans`) left out
    /// first: in "`$HOME` and `$PATH`" the dollars are code, not math.
    static func literalRanges(inLine line: String, codeSpans: [NSRange]) -> [NSRange] {
        guard line.contains("$") || line.contains("<") else { return [] }
        let masked = masking(codeSpans, in: line)
        let whole = NSRange(location: 0, length: (masked as NSString).length)
        var ranges: [NSRange] = []
        if masked.contains("$") { ranges += math.matches(in: masked, range: whole).map(\.range) }
        if masked.contains("<") { ranges += htmlTag.matches(in: masked, range: whole).map(\.range) }
        return ranges
    }

    /// What can span lines: HTML comments, `<pre>` blocks and display math, outside fenced code.
    static func notCitations(inText text: NSString) -> [NSRange] {
        let hasComment = text.range(of: "<!--").location != NSNotFound
        let hasPre = text.range(of: "<pre", options: .caseInsensitive).location != NSNotFound
        let hasMath = text.range(of: "$$").location != NSNotFound
        guard hasComment || hasPre || hasMath else { return [] }
        let code = MarkdownBlockScanner.regions(in: text).filter { $0.kind != .frontMatter }.map(\.range)
        // Code spans too: `$$` or `<!--` in one opens nothing.
        var literal = code
        if text.range(of: "`").location != NSNotFound {
            var location = 0
            while location < text.length {
                let lineRange = text.lineRange(for: NSRange(location: location, length: 0))
                let line = text.substring(with: lineRange) as NSString
                if line.range(of: "`").location != NSNotFound, !code.contains(where: { NSLocationInRange(lineRange.location, $0) }) {
                    literal += MarkdownLinks.codeSpans(in: line).map { NSRange(location: lineRange.location + $0.location, length: $0.length) }
                }
                location = NSMaxRange(lineRange)
            }
        }
        let masked = masking(literal, in: text as String)
        let whole = NSRange(location: 0, length: text.length)
        var ranges: [NSRange] = []
        if hasComment { ranges += htmlComment.matches(in: masked, range: whole).map(\.range) }
        if hasPre { ranges += preBlock.matches(in: masked, range: whole).map(\.range) }
        if hasMath { ranges += displayMath.matches(in: masked, range: whole).map(\.range) }
        return ranges
    }

    /// `text` with `ranges` (UTF-16) replaced by spaces, so offsets stay the same.
    private static func masking(_ ranges: [NSRange], in text: String) -> String {
        guard !ranges.isEmpty else { return text }
        let copy = NSMutableString(string: text)
        for range in ranges where NSMaxRange(range) <= copy.length {
            copy.replaceCharacters(in: range, with: String(repeating: " ", count: range.length))
        }
        return copy as String
    }

    private static let autolink = try! NSRegularExpression(pattern: #"<[A-Za-z][A-Za-z0-9+.-]{1,31}:[^<>\s]*>"#)
    private static let exampleMarker = try! NSRegularExpression(pattern: #"^\s{0,3}\(@[\p{L}\p{N}_-]*\)(?=\s|$)"#)
    /// `(@label)`, `@label.` or `@label)` starting a list item; the label in group 1 or 2.
    private static let exampleListMarker = try! NSRegularExpression(
        pattern: #"^\s{0,3}(?:\(@([\p{L}\p{N}_-]*)\)|@([\p{L}\p{N}_-]*)[.)])(?=\s|$)"#)
    static let math = try! NSRegularExpression(
        pattern: #"\$\$.+?\$\$|(?<![\\$])\$(?![\s$])(?:\\.|[^$\\])*?(?<![\s\\])\$(?!\d)"#)
    /// `$$…$$`, which (as in Pandoc) cannot hold a blank line.
    private static let displayMath = try! NSRegularExpression(pattern: #"\$\$(?:(?!\n[ \t]*\n)[\s\S])+?\$\$"#)
    private static let preBlock = try! NSRegularExpression(pattern: #"<pre\b[\s\S]*?</pre>"#, options: [.caseInsensitive])
    private static let htmlComment = try! NSRegularExpression(pattern: #"<!--[\s\S]*?-->"#)
    static let htmlTag = try! NSRegularExpression(pattern: #"<!--.*?-->|</?[A-Za-z][A-Za-z0-9-]*(?:\s[^<>]*)?/?>"#)
    private static let referenceDefinition = try! NSRegularExpression(pattern: #"^\s{0,3}\[(?!\^)[^\]]+\]:[ \t]"#)

    /// The key in a completion line (see `Entry.completionText`).
    public static func key(fromCompletion text: String) -> String {
        String(text.prefix { !$0.isWhitespace })
    }

    /// Entries for completion, prepared once; each keystroke only ranks.
    public struct Completions: Sendable {
        private let lines: [String]
        private let candidates: [FuzzyMatch.Candidate]

        public var count: Int { lines.count }

        /// Ordered by key, ignoring case; duplicate keys keep the first entry (Pandoc warns about
        /// duplicates). Large libraries take a while: build this off the main actor.
        public init(_ entries: [Entry]) {
            var seen: Set<String> = []
            var keyed: [(sortKey: String, entry: Entry)] = []
            for entry in entries where seen.insert(entry.key).inserted {
                keyed.append((entry.key.lowercased(), entry))
            }
            keyed.sort { a, b in a.sortKey != b.sortKey ? a.sortKey < b.sortKey : a.entry.key < b.entry.key }
            let unique = keyed.map { $0.entry }
            lines = unique.map(\.completionText)
            candidates = lines.map(FuzzyMatch.Candidate.init)
        }

        /// The completion lines matching `partial` (fuzzy, over key, authors, year and title).
        public func completions(for partial: String, limit: Int = 50) -> [String] {
            let query = FuzzyMatch.Query(partial)
            if query.isEmpty { return Array(lines.prefix(limit)) }
            return FuzzyMatch.rank(query, Array(candidates.indices), limit: limit) { candidates[$0] }.map { lines[$0.item] }
        }
    }

    // MARK: BibTeX

    /// Entries of a BibTeX or BibLaTeX file: key, authors (or editors), year (or date) and title.
    /// `@string`, `@preamble` and `@comment` are skipped; text outside entries is ignored. Damaged
    /// entries are skipped from the next `@`.
    public static func bibTeXEntries(in text: String) -> [Entry] {
        let bytes = Array(text.utf8)
        var parser = BibTeXParser(bytes: bytes)
        return parser.entries()
    }

    private struct BibTeXParser {
        let bytes: [UInt8]
        var i = 0
        /// Newlines before `counted`, for entry line numbers.
        var newlines = 0, counted = 0

        init(bytes: [UInt8]) { self.bytes = bytes }

        mutating func line(at index: Int) -> Int {
            while counted < index { if bytes[counted] == 0x0A { newlines += 1 }; counted += 1 }
            return newlines + 1
        }

        mutating func entries() -> [Entry] {
            var result: [Entry] = []
            while let at = bytes[i...].firstIndex(of: UInt8(ascii: "@")) {
                let entryLine = line(at: at)
                i = at + 1
                let type = identifier().lowercased()
                skipSpace()
                guard !type.isEmpty, i < bytes.count, bytes[i] == UInt8(ascii: "{") || bytes[i] == UInt8(ascii: "(") else { continue }
                let close = bytes[i] == UInt8(ascii: "{") ? UInt8(ascii: "}") : UInt8(ascii: ")")
                i += 1
                if type == "string" || type == "preamble" || type == "comment" {
                    skipBalanced(until: close)
                    continue
                }
                skipSpace()
                let keyStart = i
                while i < bytes.count, bytes[i] != UInt8(ascii: ","), bytes[i] != close, !isSpace(bytes[i]) { i += 1 }
                let key = String(decoding: bytes[keyStart..<i], as: UTF8.self)
                guard !key.isEmpty else { continue }
                if let fields = fields(until: close) {
                    var entry = Citations.entry(key: key, fields: fields)
                    entry.line = entryLine
                    result.append(entry)
                }
            }
            return result
        }

        /// `name = value, …` up to the entry's closing brace; nil when damaged.
        mutating func fields(until close: UInt8) -> [String: String]? {
            var fields: [String: String] = [:]
            while i < bytes.count {
                skipSpace()
                guard i < bytes.count else { return nil }
                if bytes[i] == UInt8(ascii: ",") { i += 1; continue }
                if bytes[i] == close { i += 1; return fields }
                // A new entry before this one closed: damaged.
                if bytes[i] == UInt8(ascii: "@") { return nil }
                let name = identifier().lowercased()
                skipSpace()
                guard !name.isEmpty, i < bytes.count, bytes[i] == UInt8(ascii: "=") else { return nil }
                i += 1
                guard let value = value(until: close) else { return nil }
                fields[name] = value
            }
            return nil
        }

        /// One value: `{…}`, `"…"`, a number or a macro name, joined with `#`.
        mutating func value(until close: UInt8) -> String? {
            var parts: [String] = []
            while true {
                skipSpace()
                guard i < bytes.count else { return nil }
                switch bytes[i] {
                case UInt8(ascii: "{"):
                    i += 1
                    let start = i
                    guard skipBalanced(until: UInt8(ascii: "}")) else { return nil }
                    parts.append(String(decoding: bytes[start..<(i - 1)], as: UTF8.self))
                case UInt8(ascii: "\""):
                    i += 1
                    let start = i
                    var depth = 0
                    while i < bytes.count, !(bytes[i] == UInt8(ascii: "\"") && depth == 0) {
                        if bytes[i] == UInt8(ascii: "{") { depth += 1 } else if bytes[i] == UInt8(ascii: "}") { depth -= 1 }
                        i += 1
                        if bytes[i - 1] == 0x0A, startsEntry() { return nil }
                    }
                    guard i < bytes.count else { return nil }
                    parts.append(String(decoding: bytes[start..<i], as: UTF8.self))
                    i += 1
                default:
                    let start = i
                    while i < bytes.count, bytes[i] != UInt8(ascii: ","), bytes[i] != close, bytes[i] != UInt8(ascii: "#"),
                          !isSpace(bytes[i]) { i += 1 }
                    guard i > start else { return nil }
                    parts.append(String(decoding: bytes[start..<i], as: UTF8.self))
                }
                skipSpace()
                if i < bytes.count, bytes[i] == UInt8(ascii: "#") { i += 1; continue }
                return parts.joined()
            }
        }

        /// Past the brace (or parenthesis) that closes the one just opened; false at the end, or
        /// at a line that starts with `@` (a new entry: this one was never closed).
        @discardableResult
        mutating func skipBalanced(until close: UInt8) -> Bool {
            let open: UInt8 = close == UInt8(ascii: "}") ? UInt8(ascii: "{") : UInt8(ascii: "(")
            var depth = 0
            while i < bytes.count {
                let c = bytes[i]
                i += 1
                if c == UInt8(ascii: "\\") { i = min(i + 1, bytes.count); continue }
                if c == 0x0A, startsEntry() { return false }
                if c == open { depth += 1 } else if c == close {
                    if depth == 0 { return true }
                    depth -= 1
                }
            }
            return false
        }

        /// Whether the line at `i` starts an entry: `@type{` or `@type(` (spaces allowed before
        /// and after the type). A line in a value that starts with `@word` does not. Leaves `i` at
        /// the `@` if so.
        mutating func startsEntry() -> Bool {
            var j = i
            while j < bytes.count, bytes[j] == 0x20 || bytes[j] == 0x09 { j += 1 }
            guard j + 1 < bytes.count, bytes[j] == UInt8(ascii: "@"), isIdentifier(bytes[j + 1]) else { return false }
            var k = j + 1
            while k < bytes.count, isIdentifier(bytes[k]) { k += 1 }
            while k < bytes.count, bytes[k] == 0x20 || bytes[k] == 0x09 { k += 1 }
            guard k < bytes.count, bytes[k] == UInt8(ascii: "{") || bytes[k] == UInt8(ascii: "(") else { return false }
            i = j
            return true
        }

        mutating func identifier() -> String {
            skipSpace()
            let start = i
            while i < bytes.count, isIdentifier(bytes[i]) { i += 1 }
            return String(decoding: bytes[start..<i], as: UTF8.self)
        }

        mutating func skipSpace() {
            while i < bytes.count, isSpace(bytes[i]) { i += 1 }
        }

        func isSpace(_ c: UInt8) -> Bool { c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D }

        func isIdentifier(_ c: UInt8) -> Bool {
            (c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) || c == 0x5F || c == 0x2D || c == 0x2E || c == 0x3A
        }
    }

    static func entry(key: String, fields: [String: String]) -> Entry {
        let names = (fields["author"] ?? fields["editor"]).map(bibTeXNames) ?? []
        let year = (fields["year"] ?? fields["date"]).flatMap { firstYear(in: latexToText($0)) } ?? ""
        let title = latexToText(fields["title"] ?? fields["booktitle"] ?? "")
        return Entry(key: key, authors: authorSummary(names), year: year, title: title)
    }

    /// Family names in a BibTeX name list (`Smith, John and {World Health Organization} and Jane Doe`).
    static func bibTeXNames(_ value: String) -> [String] {
        splitTopLevel(value, separator: " and ").map { name in
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("{"), trimmed.hasSuffix("}"), splitTopLevel(trimmed, separator: ",").count == 1,
               balancedOuterBraces(trimmed) {
                return latexToText(trimmed)
            }
            let parts = splitTopLevel(trimmed, separator: ",")
            if parts.count > 1 { return latexToText(parts[0]).trimmingCharacters(in: .whitespaces) }
            // "First von Last": the last word (braced groups count as one word).
            let words = splitTopLevel(trimmed, separator: " ").filter { !$0.isEmpty }
            return latexToText(words.last ?? trimmed)
        }.filter { !$0.isEmpty }
    }

    /// Splits at `separator` outside braces.
    static func splitTopLevel(_ text: String, separator: String) -> [String] {
        var parts: [String] = [], current = "", depth = 0
        var index = text.startIndex
        while index < text.endIndex {
            let c = text[index]
            if c == "{" { depth += 1 } else if c == "}" { depth -= 1 }
            if depth == 0, text[index...].hasPrefix(separator) {
                parts.append(current)
                current = ""
                index = text.index(index, offsetBy: separator.count)
                continue
            }
            current.append(c)
            index = text.index(after: index)
        }
        parts.append(current)
        return parts
    }

    /// True when the first `{` closes at the very end (`{A B}`, not `{A} {B}`).
    static func balancedOuterBraces(_ text: String) -> Bool {
        var depth = 0
        for (offset, c) in text.enumerated() {
            if c == "{" { depth += 1 } else if c == "}" { depth -= 1 }
            if depth == 0, offset < text.count - 1 { return false }
        }
        return depth == 0
    }

    static func authorSummary(_ names: [String]) -> String {
        switch names.count {
        case 0: ""
        case 1: names[0]
        case 2: "\(names[0]) & \(names[1])"
        default: "\(names[0]) et al."
        }
    }

    static func firstYear(in text: String) -> String? {
        let digits = Array(text)
        var run = 0
        for (index, c) in digits.enumerated() {
            run = c.isASCII && c.isNumber ? run + 1 : 0
            if run == 4, index + 1 == digits.count || !(digits[index + 1].isASCII && digits[index + 1].isNumber) {
                return String(digits[(index - 3)...index])
            }
        }
        return nil
    }

    // MARK: LaTeX to text

    private static let accents: [Character: String] = [
        "'": "\u{301}", "`": "\u{300}", "^": "\u{302}", "~": "\u{303}", "\"": "\u{308}", "=": "\u{304}", ".": "\u{307}",
        "v": "\u{30C}", "c": "\u{327}", "H": "\u{30B}", "u": "\u{306}", "r": "\u{30A}", "k": "\u{328}",
    ]
    private static let letters: [String: String] = [
        "ss": "ß", "o": "ø", "O": "Ø", "l": "ł", "L": "Ł", "aa": "å", "AA": "Å", "ae": "æ", "AE": "Æ",
        "oe": "œ", "OE": "Œ", "i": "i", "j": "j", "dj": "đ", "DJ": "Đ",
    ]

    /// Readable text from a BibTeX value: accents (`\v{c}`, `{\'c}`) become letters, braces and
    /// commands are dropped (`\emph{x}` → `x`), `--` becomes a dash and `~` a space.
    static func latexToText(_ value: String, depth: Int = 0) -> String {
        // Deeply nested groups (only a crafted file has them) are not read further: braces and
        // backslashes are dropped, so the recursion stays shallow.
        guard depth < 32 else { return value.filter { $0 != "{" && $0 != "}" && $0 != "\\" } }
        var out = ""
        let chars = Array(value)
        var i = 0
        func argument() -> String {
            // `{x}`, `x`, or nothing.
            while i < chars.count, chars[i] == " " { i += 1 }
            guard i < chars.count else { return "" }
            if chars[i] == "{" {
                var level = 0, j = i
                repeat {
                    if chars[j] == "{" { level += 1 } else if chars[j] == "}" { level -= 1 }
                    j += 1
                } while j < chars.count && level > 0
                let inner = String(chars[(i + 1)..<max(i + 1, j - 1)])
                i = j
                return latexToText(inner, depth: depth + 1)
            }
            if chars[i] == "\\" {
                // `\'\i`
                let start = i
                i += 1
                while i < chars.count, chars[i].isLetter { i += 1 }
                return latexToText(String(chars[start..<i]), depth: depth + 1)
            }
            defer { i += 1 }
            return String(chars[i])
        }
        while i < chars.count {
            let c = chars[i]
            switch c {
            case "\\":
                i += 1
                guard i < chars.count else { break }
                let next = chars[i]
                if let mark = accents[next], !(next.isLetter && i + 1 < chars.count && chars[i + 1].isLetter) {
                    i += 1
                    let base = argument()
                    out += (base.isEmpty ? "" : String(base.prefix(1)) + mark + base.dropFirst())
                } else if next.isLetter {
                    var name = ""
                    while i < chars.count, chars[i].isLetter { name.append(chars[i]); i += 1 }
                    if let letter = letters[name] {
                        out += letter
                        // `\o{}` or `\ss ` ends the command name.
                        if i + 1 < chars.count, chars[i] == "{", chars[i + 1] == "}" { i += 2 } else if i < chars.count, chars[i] == " " { i += 1 }
                    }
                    // Other commands (`\emph`, `\textit` …): keep their argument, which follows.
                } else {
                    // `\&`, `\%`, `\$`, `\_`, `\#`, `\{`, `\}`.
                    out.append(next)
                    i += 1
                }
            case "{", "}":
                i += 1
            case "~":
                out += " "
                i += 1
            case "-" where i + 1 < chars.count && chars[i + 1] == "-":
                if i + 2 < chars.count, chars[i + 2] == "-" { out += "—"; i += 3 } else { out += "–"; i += 2 }
            case "\n", "\t", "\r":
                if !out.hasSuffix(" ") { out += " " }
                i += 1
            default:
                if c == " ", out.hasSuffix(" ") { i += 1; continue }
                out.append(c)
                i += 1
            }
        }
        return out.precomposedStringWithCanonicalMapping.trimmingCharacters(in: .whitespaces)
    }

    // MARK: CSL JSON and YAML

    public static func cslJSONEntries(in data: Data) -> [Entry] {
        guard let items = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return [] }
        return items.compactMap { item in
            guard let key = (item["id"] as? String) ?? (item["id"] as? NSNumber)?.stringValue, !key.isEmpty else { return nil }
            let people = (item["author"] as? [[String: Any]]) ?? (item["editor"] as? [[String: Any]]) ?? []
            let names = people.compactMap { ($0["family"] as? String) ?? ($0["literal"] as? String) }
            var year = ""
            if let issued = item["issued"] as? [String: Any] {
                if let parts = issued["date-parts"] as? [[Any]], let first = parts.first?.first {
                    year = (first as? NSNumber)?.stringValue ?? (first as? String) ?? ""
                } else if let raw = issued["raw"] as? String ?? issued["literal"] as? String {
                    year = firstYear(in: raw) ?? ""
                }
            }
            return Entry(key: key, authors: authorSummary(names), year: year, title: (item["title"] as? String) ?? "")
        }
    }

    /// CSL YAML, as in a `.yaml` bibliography or the front matter's `references:`. A light reading
    /// that finds each `id:`, and the `title:`, first `family:` names and year that follow it.
    public static func cslYAMLEntries(in text: String) -> [Entry] {
        var entries: [Entry] = []
        var current: Entry?, names: [String] = []
        var inPeople = false
        func finish() {
            if var entry = current {
                entry.authors = authorSummary(names)
                entries.append(entry)
            }
            current = nil
            names = []
        }
        for (index, rawLine) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            var line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("- ") { line = String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces) }
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces)
            let value = unquoted(line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces))
            switch name {
            case "id":
                finish()
                if !value.isEmpty { current = Entry(key: value, line: index + 1) }
                inPeople = false
            case "author", "editor":
                // Editors count only when there are no authors.
                inPeople = name == "author" || names.isEmpty
                if name == "author" { names = [] }
            case "family", "literal":
                if inPeople, current != nil, !value.isEmpty { names.append(value) }
            case "given", "suffix", "dropping-particle", "non-dropping-particle", "parse-names":
                break
            case "title":
                inPeople = false
                if current?.title.isEmpty == true { current?.title = value }
            case "issued", "year", "date-parts", "raw", "literal-date":
                // `issued: 2020-05`, or `issued:` followed by `- year: 2020` or `date-parts: [[2020]]`.
                inPeople = false
                if current?.year.isEmpty == true, let year = firstYear(in: value) { current?.year = year }
            default:
                inPeople = false
            }
        }
        finish()
        return entries
    }

    /// Markdown backslash escapes undone: `\` before ASCII punctuation is dropped.
    static func markdownUnescaped(_ value: String) -> String {
        guard value.contains("\\") else { return value }
        var result = ""
        var escaped = false
        for character in value {
            if escaped {
                if !(character.isASCII && character.isPunctuation || character.isASCII && character.isSymbol) { result.append("\\") }
                result.append(character)
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else {
                result.append(character)
            }
        }
        if escaped { result.append("\\") }
        return result
    }

    static func unquoted(_ value: String) -> String {
        if let q = value.first, q == "\"" || q == "'" { return quotedScalar(value[...]).value }
        return value
    }

    /// A quoted YAML scalar at the start of `text` (which starts with `'` or `"`), with YAML's
    /// escapes (`''` in single quotes; `\"`, `\\`, `\t`, `\x41`, `\u00e9`… in double quotes), and
    /// the text after its closing quote.
    static func quotedScalar(_ text: Substring) -> (value: String, rest: Substring) {
        guard let quote = text.first else { return ("", text) }
        var value = ""
        var index = text.index(after: text.startIndex)
        while index < text.endIndex {
            let character = text[index]
            index = text.index(after: index)
            if character == quote {
                if quote == "'", index < text.endIndex, text[index] == "'" {
                    value.append("'")
                    index = text.index(after: index)
                    continue
                }
                return (value, text[index...])
            }
            guard quote == "\"", character == "\\", index < text.endIndex else { value.append(character); continue }
            let escape = text[index]
            index = text.index(after: index)
            let digits = ["x": 2, "u": 4, "U": 8][escape]
            if let digits {
                let end = text.index(index, offsetBy: digits, limitedBy: text.endIndex) ?? text.endIndex
                if let code = UInt32(text[index..<end], radix: 16), let scalar = Unicode.Scalar(code), text.distance(from: index, to: end) == digits {
                    value.unicodeScalars.append(scalar)
                    index = end
                } else {
                    value.append(escape)
                }
                continue
            }
            let simple: [Character: String] = ["0": "\0", "a": "\u{7}", "b": "\u{8}", "t": "\t", "\t": "\t", "n": "\n", "v": "\u{B}",
                                               "f": "\u{C}", "r": "\r", "e": "\u{1B}", " ": " ", "\"": "\"", "/": "/",
                                               "\\": "\\", "N": "\u{85}", "_": "\u{A0}", "L": "\u{2028}", "P": "\u{2029}"]
            value += simple[escape] ?? String(escape)
        }
        return (value, text[text.endIndex...])
    }

    static func shortened(_ text: String, to length: Int) -> String {
        text.count <= length ? text : String(text.prefix(length - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }
}

extension FrontMatter {
    /// 1-based line of `key:` in the document (the opening `---` is line 1).
    public func line(of key: String) -> Int? {
        let lines = raw.split(separator: "\n", omittingEmptySubsequences: false)
        return lines.firstIndex { line in
            guard let colon = line.firstIndex(of: ":"), line.first?.isWhitespace == false else { return false }
            return line[..<colon].trimmingCharacters(in: .whitespaces) == key
        }.map { $0 + 2 }
    }

    /// The fields to show as properties: each top-level key once, with its value or, for a
    /// list, the items joined with commas (nested mappings show as empty).
    public var properties: [Field] {
        var seen: Set<String> = []
        return fields.compactMap { field in
            guard seen.insert(field.key).inserted else { return nil }
            if !field.value.isEmpty { return field }
            if field.key == "references", let block = block(for: "references") {
                let count = Citations.cslYAMLEntries(in: block).count
                return Field(key: field.key, value: count == 1 ? "1 entry" : "\(count) entries")
            }
            return Field(key: field.key, value: list(for: field.key).joined(separator: ", "))
        }
    }

    /// The lines of `key:` and its nested value (indented lines, or `- ` items at the key's
    /// indentation), with every other line left empty so line numbers stay those of `raw`; nil
    /// without the key. For reading `references:` alone.
    public func block(for key: String) -> String? {
        let lines = raw.split(separator: "\n", omittingEmptySubsequences: false)
        guard let index = lines.firstIndex(where: { line in
            guard let colon = line.firstIndex(of: ":"), line.first?.isWhitespace == false else { return false }
            return line[..<colon].trimmingCharacters(in: .whitespaces) == key
        }) else { return nil }
        var end = index + 1
        while end < lines.count {
            let line = lines[end]
            guard line.isEmpty || line.first?.isWhitespace == true || line.hasPrefix("- ") || line == "-" || line.hasPrefix("#") else { break }
            end += 1
        }
        return lines.indices.map { $0 >= index && $0 < end ? String(lines[$0]) : "" }.joined(separator: "\n")
    }

    /// A front matter value as a list: `key: value`, `key: [a, b]`, or a block list
    /// (`key:` followed by `- a` lines), as Pandoc reads it: YAML quoting and escapes undone,
    /// and Markdown backslash escapes (`o\'brien.csl`).
    public func list(for key: String) -> [String] {
        rawList(for: key).map(Citations.markdownUnescaped)
    }

    private func rawList(for key: String) -> [String] {
        let lines = raw.split(separator: "\n", omittingEmptySubsequences: false)
        guard let index = lines.firstIndex(where: { FrontMatter.keyAndValue(ofLine: $0)?.key == key }),
              let rest = FrontMatter.keyAndValue(ofLine: lines[index])?.value else { return [] }
        let value = rest.trimmingCharacters(in: .whitespaces)
        if value.hasPrefix("[") {
            // A flow list on one line: items plain or quoted (a quoted one may hold "," or "]").
            var items: [String] = []
            var rest = value.dropFirst()
            while true {
                rest = rest.drop { $0 == " " || $0 == "\t" }
                guard let first = rest.first, first != "]" else { break }
                let item: String
                if first == "\"" || first == "'" {
                    (item, rest) = Citations.quotedScalar(rest)
                } else {
                    let plain = rest.prefix { $0 != "," && $0 != "]" }
                    item = plain.trimmingCharacters(in: .whitespaces)
                    rest = rest[plain.endIndex...]
                }
                if !item.isEmpty { items.append(item) }
                rest = rest.drop { $0 == " " || $0 == "\t" }
                guard rest.first == "," else { break }
                rest = rest.dropFirst()
            }
            return items
        }
        if let quote = value.first, quote == "\"" || quote == "'" {
            // Quoted: up to the closing quote, whatever it contains (a " #" is not a comment there).
            return [Citations.quotedScalar(value[...]).value].filter { !$0.isEmpty }
        }
        if !value.isEmpty, !value.hasPrefix("#") {
            // A comment after the value is not part of it.
            let withoutComment = value.range(of: " #").map { String(value[..<$0.lowerBound]) } ?? value
            return [Citations.unquoted(withoutComment.trimmingCharacters(in: .whitespaces))]
        }
        var items: [String] = []
        for next in lines[(index + 1)...] {
            let trimmed = next.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            guard trimmed.hasPrefix("- ") || trimmed == "-" else {
                if next.first?.isWhitespace == true { continue }
                break
            }
            let raw = trimmed.dropFirst(1).trimmingCharacters(in: .whitespaces)
            let item = raw.first == "\"" || raw.first == "'" ? Citations.quotedScalar(raw[...]).value
                : (raw.range(of: " #").map { String(raw[..<$0.lowerBound]) } ?? raw).trimmingCharacters(in: .whitespaces)
            if !item.isEmpty { items.append(item) }
        }
        return items
    }
}
