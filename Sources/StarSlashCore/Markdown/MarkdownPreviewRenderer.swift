import Foundation
import Markdown

public struct OutlineItem: Sendable, Hashable, Identifiable {
    public var id: String { anchor }
    public var level: Int
    public var title: String
    public var anchor: String
    /// 1-based source line in the full document (front matter included).
    public var line: Int
    /// Words in the section: after the heading, up to the next heading of the same or a higher
    /// level (subsections included).
    public var words = 0
}

public struct DocumentStatistics: Sendable, Equatable {
    public var words: Int
    public var characters: Int
    public var headings: Int
    public var readingMinutes: Int
    public var charactersWithoutSpaces = 0
    /// CommonMark/GFM tables and images as the preview sees them (Pandoc-only grid tables are not counted).
    public var tables = 0
    public var images = 0
    public var citations = 0

    public static func compute(body: Substring, headings: Int) -> DocumentStatistics {
        let words = wordCount(body)
        return DocumentStatistics(
            words: words,
            characters: body.count,
            headings: headings,
            readingMinutes: words == 0 ? 0 : max(1, Int((Double(words) / 220).rounded())),
            charactersWithoutSpaces: body.reduce(0) { $1.isWhitespace ? $0 : $0 + 1 }
        )
    }

    /// Words: runs of letters and digits, joined by an apostrophe or a hyphen ("don't",
    /// "Čćž-đš"). Markup characters are not words; link targets and code are counted.
    public static func wordCount<S: StringProtocol>(_ text: S) -> Int {
        var words = 0, inWord = false
        for scalar in text.unicodeScalars {
            let isWordChar = CharacterSet.alphanumerics.contains(scalar)
            if isWordChar && !inWord { words += 1 }
            inWord = isWordChar || (inWord && (scalar == "'" || scalar == "’" || scalar == "-"))
        }
        return words
    }

    /// Words of each section of `outline` in `text` (the whole document; lines before
    /// `firstLine` do not count).
    public static func sectionWords(in text: String, outline: [OutlineItem], firstLine: Int) -> [Int] {
        guard !outline.isEmpty else { return [] }
        // Words before each line: cumulative[k] = words in lines 1…k.
        var cumulative = [0]
        var lineNumber = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            lineNumber += 1
            cumulative.append(cumulative[lineNumber - 1] + (lineNumber >= firstLine ? wordCount(line) : 0))
        }
        let last = cumulative.count - 1
        return outline.indices.map { i in
            let item = outline[i]
            let end = outline[(i + 1)...].first { $0.level <= item.level }.map { $0.line - 1 } ?? last
            let start = min(item.line, last)
            return max(0, cumulative[min(max(end, start), last)] - cumulative[start])
        }
    }
}

public struct RenderedPreview: Sendable {
    public var html: String
    public var outline: [OutlineItem]
    public var statistics: DocumentStatistics
    public var frontMatter: FrontMatter?
    /// Pandoc citations (`@key`) in the document, for the Outline's References.
    public var citations: [Citations.Use]
    /// Identifiers that attributes give (`{#fig:graf}`) other than heading anchors, in document
    /// order: link completion after `](#` offers them with the headings.
    public var identifiers: [String] = []
}

/// Renders the CommonMark/GFM preview dialect (PLAN.md §3). This is not Pandoc: footnotes, fenced
/// divs and citations are export-only for now and appear as text here. Pure function; call it off
/// the main actor.
public enum MarkdownPreviewRenderer {
    public static func render(_ text: String) -> RenderedPreview {
        let (frontMatter, body) = FrontMatter.split(text)
        var protector = MathProtector()
        let protected = protector.protect(body)
        let document = Document(parsing: protected, options: [])

        var walker = PreviewHTMLWalker(
            lineMap: protector.lineMap,
            lineOffset: frontMatter?.lineCount ?? 0,
            mathSpans: protector.spans
        )
        walker.visit(document)

        var html = ""
        if let frontMatter { html += renderFrontMatter(frontMatter) }
        html += restoreMath(walker.result, spans: protector.spans)

        var outline = walker.outline
        let firstLine = (frontMatter?.lineCount ?? 0) + 1
        for (index, words) in DocumentStatistics.sectionWords(in: text, outline: outline, firstLine: firstLine).enumerated() {
            outline[index].words = words
        }
        let citations = Citations.uses(in: text)
        var statistics = DocumentStatistics.compute(body: body, headings: outline.count)
        statistics.tables = walker.tableCount
        statistics.images = walker.imageCount
        statistics.citations = citations.count
        let headingAnchors = Set(outline.map(\.anchor))
        return RenderedPreview(
            html: html,
            outline: outline,
            statistics: statistics,
            frontMatter: frontMatter,
            citations: citations,
            identifiers: DocumentProblems.orderedAttributeIdentifiers(in: text).filter { !headingAnchors.contains($0) }
        )
    }

    static func renderFrontMatter(_ fm: FrontMatter) -> String {
        guard !fm.fields.isEmpty else { return "" }
        var html = "<table class=\"front-matter\" data-line=\"1\"><tbody>\n"
        for field in fm.fields {
            html += "<tr><th>\(HTML.escape(field.key))</th><td>\(HTML.escape(field.value))</td></tr>\n"
        }
        return html + "</tbody></table>\n"
    }

    static func restoreMath(_ html: String, spans: [MathProtector.Span]) -> String {
        MathProtector.restore(html, spans: spans) { span in
            "<span class=\"math \(span.display ? "display" : "inline")\">\(HTML.escape(span.tex))</span>"
        }
    }
}

enum HTML {
    static func escape(_ s: some StringProtocol) -> String {
        var out = String()
        out.reserveCapacity(s.utf8.count)
        for c in s {
            switch c {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            default: out.append(c)
            }
        }
        return out
    }

    /// Links: allow relative URLs, fragments and a few safe schemes; drop javascript:, data:, etc.
    static func safeURL(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard let colon = trimmed.firstIndex(of: ":") else { return trimmed }
        let scheme = trimmed[..<colon].lowercased()
        if scheme.contains("/") || scheme.contains("?") || scheme.contains("#") { return trimmed }
        return ["http", "https", "mailto"].contains(scheme) ? trimmed : nil
    }
}

struct PreviewHTMLWalker: MarkupWalker {
    var result = ""
    var outline: [OutlineItem] = []
    let lineMap: [Int]
    let lineOffset: Int
    let mathSpans: [MathProtector.Span]
    private var slugCounts: [String: Int] = [:]
    var tableCount = 0
    var imageCount = 0
    /// Characters to leave out of the next text: an attribute block (`{#fig:a width=50%}`) after
    /// an image or link, which applies to it (Pandoc's `link_attributes`).
    private var attributeTextToSkip = 0
    private var tableAlignments: [Table.ColumnAlignment?] = []
    /// The table's last column holds text and has no alignment of its own: its cells are set
    /// left, as the export does, since a style's CSS right-aligns every last column
    /// (`NumberColumn`).
    private var lastColumnIsText = false
    private var inTableHead = false
    private var column = 0

    init(lineMap: [Int], lineOffset: Int, mathSpans: [MathProtector.Span] = []) {
        self.lineMap = lineMap
        self.lineOffset = lineOffset
        self.mathSpans = mathSpans
    }

    /// Puts math tokens back as their `$…$` source. Used where math must not render: code (e.g. indented
    /// or nested code blocks the protector cannot see), URLs, titles and HTML tags.
    func literalMath(_ s: String) -> String {
        MathProtector.restore(s, spans: mathSpans, using: MathProtector.source)
    }

    /// Math as plain TeX without delimiters, like Pandoc's `stringify` (heading identifiers, alt text).
    func plainMath(_ s: String) -> String {
        MathProtector.restore(s, spans: mathSpans) { $0.tex }
    }

    /// Raw HTML: math inside tags (attribute values) stays literal; math in text content renders.
    func literalMathInTags(_ html: String) -> String {
        guard html.unicodeScalars.contains("\u{E000}") else { return html }
        var result = "", segment = "", inTag = false
        for c in html {
            if !inTag, c == "<" {
                result += segment; segment = String(c); inTag = true
            } else if inTag, c == ">" {
                segment.append(c); result += literalMath(segment); segment = ""; inTag = false
            } else {
                segment.append(c)
            }
        }
        return result + (inTag ? literalMath(segment) : segment)
    }

    func sourceLine(_ markup: Markup) -> Int? {
        guard let line = markup.range?.lowerBound.line else { return nil }
        let original = line - 1 < lineMap.count ? lineMap[line - 1] : line
        return original + lineOffset
    }

    func lineAttr(_ markup: Markup) -> String {
        sourceLine(markup).map { " data-line=\"\($0)\"" } ?? ""
    }

    // MARK: Blocks

    mutating func visitParagraph(_ paragraph: Paragraph) {
        // Tight list items render without <p>, matching CommonMark output.
        if let item = paragraph.parent as? ListItem, let list = item.parent, isTight(list) {
            descendInto(paragraph)
            result += "\n"
            return
        }
        // An image alone in a paragraph, with a caption, is a figure (Pandoc's implicit_figures).
        if let image = paragraph.child(at: 0) as? Image, !image.plainText.isEmpty,
           paragraph.childCount == 1 || (paragraph.childCount == 2 && Self.isOnlyAttributes(paragraph.child(at: 1))) {
            imageCount += 1
            // Peeked only: the attribute text is not visited, and the caption's text must stay whole.
            let attributes = peekAttributes(after: image)
            let id = attributes?.id.map { " id=\"\(HTML.escape($0))\"" } ?? ""
            result += "<figure\(lineAttr(paragraph))\(id)>"
            var inner = attributes
            inner?.id = nil
            result += imageTag(image, attributes: inner)
            result += "<figcaption>"
            for child in image.children { visit(child) }
            result += "</figcaption></figure>\n"
            return
        }
        result += "<p\(lineAttr(paragraph))>"
        descendInto(paragraph)
        result += "</p>\n"
    }

    /// Whether `markup` is text that is only an attribute block (and white space).
    private static func isOnlyAttributes(_ markup: Markup?) -> Bool {
        guard let text = markup as? Text, let (_, length) = leadingAttributes(text.string) else { return false }
        return text.string.dropFirst(length).allSatisfy(\.isWhitespace)
    }

    struct Attributes: Equatable {
        var id: String?
        var classes: [String] = []
        var pairs: [(key: String, value: String)] = []

        static func == (a: Attributes, b: Attributes) -> Bool {
            a.id == b.id && a.classes == b.classes && a.pairs.map(\.key) == b.pairs.map(\.key) && a.pairs.map(\.value) == b.pairs.map(\.value)
        }

        /// As HTML attributes: id, class, and width/height as Pandoc's HTML writer gives them
        /// (a bare number in pixels, anything else as a style).
        var html: String {
            var out = ""
            if let id { out += " id=\"\(HTML.escape(id))\"" }
            if !classes.isEmpty { out += " class=\"\(HTML.escape(classes.joined(separator: " ")))\"" }
            var style: [String] = []
            // Only a plain length: a value is never more CSS (which could load something).
            for (key, value) in pairs where key == "width" || key == "height" {
                guard value.range(of: #"^[0-9]+(\.[0-9]+)?(%|px|cm|mm|in|pt|pc|em|rem|ex|ch|vw|vh)?$"#, options: .regularExpression) != nil
                else { continue }
                if value.allSatisfy(\.isNumber) { out += " \(key)=\"\(value)\"" } else { style.append("\(key):\(value)") }
            }
            if !style.isEmpty { out += " style=\"\(HTML.escape(style.joined(separator: ";")))\"" }
            return out
        }
    }

    /// A Pandoc attribute block at the very start of `text` (`{#id .class key=value}`), and its
    /// length in characters. Text in braces that is not attributes gives nil.
    static func leadingAttributes(_ text: String) -> (Attributes, Int)? {
        guard text.hasPrefix("{"),
              let match = leadingAttributePattern.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length))
        else { return nil }
        let ns = text as NSString
        let inner = ns.substring(with: match.range(at: 1))
        var attributes = Attributes()
        for token in attributeToken.matches(in: inner, range: NSRange(location: 0, length: (inner as NSString).length)) {
            let part = (inner as NSString).substring(with: token.range)
            if part.hasPrefix("#") {
                attributes.id = String(part.dropFirst())
            } else if part.hasPrefix(".") {
                attributes.classes.append(String(part.dropFirst()))
            } else if part == "-" {
                attributes.classes.append("unnumbered")
            } else if let equals = part.firstIndex(of: "=") {
                var value = String(part[part.index(after: equals)...])
                if let first = value.first, "\"'“‘".contains(first), value.count >= 2 { value = String(value.dropFirst().dropLast()) }
                attributes.pairs.append((String(part[..<equals]), value))
            }
        }
        return (attributes, ns.substring(with: match.range).count)
    }

    private static let attributeTokenPattern =
        #"(?:#[^\s{}#]+|\.[^\s{}#=]+|[A-Za-z_][\w:.-]*=(?:"[^"]*"|“[^”]*”|'[^']*'|‘[^’]*’|[^\s{}"'“”‘’]+)|-)"#
    private static let attributeToken = try! NSRegularExpression(pattern: attributeTokenPattern)
    private static let leadingAttributePattern = try! NSRegularExpression(
        pattern: #"^\{\s*("# + attributeTokenPattern + #"(?:\s+"# + attributeTokenPattern + #")*)\s*\}"#)

    /// The attributes in the text right after `markup` (an image or link), if it starts with an
    /// attribute block; that block is then left out of the text.
    private mutating func attributes(after markup: Markup) -> Attributes? {
        guard let parent = markup.parent, markup.indexInParent + 1 < parent.childCount,
              let next = parent.child(at: markup.indexInParent + 1) as? Text,
              let (attributes, length) = Self.leadingAttributes(next.string) else { return nil }
        attributeTextToSkip = length
        return attributes
    }

    private func isTight(_ list: Markup) -> Bool {
        // swift-markdown does not expose tightness; treat lists whose items hold one paragraph as tight.
        list.children.allSatisfy { $0.childCount <= 1 || !($0.child(at: 1) is Paragraph) }
    }

    mutating func visitHeading(_ heading: Heading) {
        // Pandoc's header attributes (`# Uvod {#uvod .unnumbered}`): not part of the title, and
        // an identifier given there is the heading's anchor.
        let (title, identifier, hasAttributes) = Self.headingAttributes(plainMath(heading.plainText))
        let anchor: String
        if let identifier { anchor = registerIdentifier(identifier) } else { anchor = uniqueSlug(title) }
        outline.append(OutlineItem(level: heading.level, title: title, anchor: anchor, line: sourceLine(heading) ?? 1))
        result += "<h\(heading.level) id=\"\(HTML.escape(anchor))\"\(lineAttr(heading))>"
        let start = result.endIndex
        descendInto(heading)
        if hasAttributes, let block = result[start...].range(of: #"\s*\{[^{}<>]*\}\s*$"#, options: .regularExpression) {
            result.removeSubrange(block)
        }
        result += "</h\(heading.level)>\n"
    }

    /// A heading's title without a trailing attribute block (`{#id .class key=value}`, `{-}`),
    /// the identifier it gives, and whether there was one. Text in braces that is not attributes
    /// (`{attr}`) stays in the title, as in Pandoc.
    static func headingAttributes(_ text: String) -> (title: String, identifier: String?, hasAttributes: Bool) {
        let ns = text as NSString
        guard text.hasSuffix("}") || text.last?.isWhitespace == true,
              let match = headingAttributePattern.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else {
            return (text, nil, false)
        }
        let tokens = ns.substring(with: match.range(at: 2)).split(whereSeparator: \.isWhitespace)
        let identifier = tokens.first { $0.hasPrefix("#") }.map { String($0.dropFirst()) }
        return (ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespaces), identifier, true)
    }

    private static let headingAttributePattern: NSRegularExpression = {
        // Quoted values may have smart quotes by now (swift-markdown's smart punctuation).
        let token = #"(?:#[^\s{}#]+|\.[^\s{}#=]+|[A-Za-z_][\w:.-]*=(?:"[^"]*"|“[^”]*”|'[^']*'|‘[^’]*’|[^\s{}"'“”‘’]+)|-)"#
        return try! NSRegularExpression(pattern: #"^(.*?)\s*\{\s*("# + token + #"(?:\s+"# + token + #")*)\s*\}\s*$"#)
    }()

    /// An identifier given explicitly: used as it is, and taken, so a later automatic identifier
    /// with that text gets a suffix.
    private mutating func registerIdentifier(_ identifier: String) -> String {
        slugCounts[identifier, default: 0] += 1
        return identifier
    }

    mutating func visitCodeBlock(_ codeBlock: CodeBlock) {
        let language = codeBlock.language.map(literalMath)?.split(separator: " ").first.map(String.init)?.lowercased()
        let code = HTML.escape(literalMath(codeBlock.code))
        if language == "mermaid" {
            result += "<pre class=\"mermaid\"\(lineAttr(codeBlock))>\(code)</pre>\n"
            return
        }
        let cls = language.map { " class=\"language-\(HTML.escape($0))\"" } ?? ""
        result += "<pre\(lineAttr(codeBlock))><code\(cls)>\(code)</code></pre>\n"
    }

    mutating func visitBlockQuote(_ blockQuote: BlockQuote) {
        result += "<blockquote\(lineAttr(blockQuote))>\n"
        descendInto(blockQuote)
        result += "</blockquote>\n"
    }

    mutating func visitThematicBreak(_ thematicBreak: ThematicBreak) {
        result += "<hr\(lineAttr(thematicBreak))>\n"
    }

    /// Raw HTML is passed through; the preview's Content-Security-Policy blocks scripts, remote
    /// loads and frames (PLAN.md §12).
    mutating func visitHTMLBlock(_ html: HTMLBlock) {
        result += literalMathInTags(html.rawHTML)
    }

    mutating func visitOrderedList(_ orderedList: OrderedList) {
        let start = orderedList.startIndex != 1 ? " start=\"\(orderedList.startIndex)\"" : ""
        result += "<ol\(start)\(lineAttr(orderedList))>\n"
        descendInto(orderedList)
        result += "</ol>\n"
    }

    mutating func visitUnorderedList(_ unorderedList: UnorderedList) {
        let isTask = unorderedList.listItems.contains { $0.checkbox != nil }
        result += "<ul\(isTask ? " class=\"task-list\"" : "")\(lineAttr(unorderedList))>\n"
        descendInto(unorderedList)
        result += "</ul>\n"
    }

    mutating func visitListItem(_ listItem: ListItem) {
        result += "<li\(lineAttr(listItem))>"
        if let checkbox = listItem.checkbox {
            result += "<input type=\"checkbox\" disabled\(checkbox == .checked ? " checked" : "")> "
        }
        descendInto(listItem)
        result += "</li>\n"
    }

    mutating func visitTable(_ table: Table) {
        tableCount += 1
        tableAlignments = table.columnAlignments
        lastColumnIsText = Self.lastColumnIsText(table)
        result += "<table\(lineAttr(table))>\n"
        descendInto(table)
        result += "</table>\n"
    }

    mutating func visitTableHead(_ tableHead: Table.Head) {
        result += "<thead>\n<tr>\n"
        inTableHead = true; column = 0
        descendInto(tableHead)
        inTableHead = false
        result += "</tr>\n</thead>\n"
    }

    mutating func visitTableBody(_ tableBody: Table.Body) {
        guard !tableBody.isEmpty else { return }
        result += "<tbody>\n"
        descendInto(tableBody)
        result += "</tbody>\n"
    }

    mutating func visitTableRow(_ tableRow: Table.Row) {
        result += "<tr>\n"
        column = 0
        descendInto(tableRow)
        result += "</tr>\n"
    }

    mutating func visitTableCell(_ tableCell: Table.Cell) {
        guard tableCell.colspan > 0, tableCell.rowspan > 0 else { return }
        let tag = inTableHead ? "th" : "td"
        var attrs = ""
        if column < tableAlignments.count, let alignment = tableAlignments[column] {
            let value = switch alignment {
            case .left: "left"
            case .center: "center"
            case .right: "right"
            }
            attrs += " style=\"text-align:\(value)\""
        } else if lastColumnIsText, column + Int(tableCell.colspan) >= tableAlignments.count {
            attrs += " style=\"text-align:left\""
        }
        if tableCell.rowspan > 1 { attrs += " rowspan=\"\(tableCell.rowspan)\"" }
        if tableCell.colspan > 1 { attrs += " colspan=\"\(tableCell.colspan)\"" }
        column += Int(tableCell.colspan)
        result += "<\(tag)\(attrs)>"
        descendInto(tableCell)
        result += "</\(tag)>\n"
    }

    /// Whether the last column has no alignment and its body cells are not all numbers.
    private static func lastColumnIsText(_ table: Table) -> Bool {
        let columns = table.columnAlignments.count
        guard columns > 1, table.columnAlignments[columns - 1] == nil else { return false }
        var cells: [String] = []
        for row in table.body.rows {
            var column = 0
            for cell in row.cells {
                column += Int(cell.colspan)
                if column >= columns { cells.append(cell.plainText); break }
            }
        }
        return !NumberColumn.holdsNumbers(cells)
    }

    // MARK: Inlines

    mutating func visitText(_ text: Text) {
        if attributeTextToSkip > 0 {
            result += HTML.escape(String(text.string.dropFirst(attributeTextToSkip)))
            attributeTextToSkip = 0
            return
        }
        result += HTML.escape(text.string)
    }
    mutating func visitInlineCode(_ inlineCode: InlineCode) { result += "<code>\(HTML.escape(literalMath(inlineCode.code)))</code>" }
    mutating func visitInlineHTML(_ inlineHTML: InlineHTML) { result += literalMathInTags(inlineHTML.rawHTML) }
    mutating func visitSoftBreak(_ softBreak: SoftBreak) { result += "\n" }
    mutating func visitLineBreak(_ lineBreak: LineBreak) { result += "<br>\n" }

    mutating func visitEmphasis(_ emphasis: Emphasis) { wrap("em", emphasis) }
    mutating func visitStrong(_ strong: Strong) { wrap("strong", strong) }
    mutating func visitStrikethrough(_ strikethrough: Strikethrough) { wrap("del", strikethrough) }

    mutating func visitLink(_ link: Link) {
        if let destination = link.destination, let safe = HTML.safeURL(literalMath(destination)) {
            let title = link.title.map { " title=\"\(HTML.escape(literalMath($0)))\"" } ?? ""
            let attributes = peekAttributes(after: link)
            result += "<a href=\"\(HTML.escape(safe))\"\(title)\(attributes?.html ?? "")>"
            descendInto(link)
            result += "</a>"
            if attributes != nil { _ = self.attributes(after: link) }
        } else {
            descendInto(link)
        }
    }

    mutating func visitImage(_ image: Image) {
        imageCount += 1
        let attributes = attributes(after: image)
        result += imageTag(image, attributes: attributes)
    }

    private func imageTag(_ image: Image, attributes: Attributes?) -> String {
        let alt = HTML.escape(plainMath(image.plainText))
        guard let source = image.source, let safe = HTML.safeURL(literalMath(source)) else { return alt }
        let title = image.title.map { " title=\"\(HTML.escape(literalMath($0)))\"" } ?? ""
        return "<img src=\"\(HTML.escape(safe))\" alt=\"\(alt)\"\(title)\(attributes?.html ?? "")>"
    }

    /// The attributes after `markup`, without marking them to be left out of the text yet (a
    /// link's own text comes first).
    private func peekAttributes(after markup: Markup) -> Attributes? {
        guard let parent = markup.parent, markup.indexInParent + 1 < parent.childCount,
              let next = parent.child(at: markup.indexInParent + 1) as? Text else { return nil }
        return Self.leadingAttributes(next.string)?.0
    }

    private mutating func wrap(_ tag: String, _ markup: Markup) {
        result += "<\(tag)>"
        descendInto(markup)
        result += "</\(tag)>"
    }

    /// Pandoc-compatible heading identifiers so `#anchors` agree between preview and export
    /// (Pandoc `auto_identifiers`: keep letters, numbers, `_-.`; runs of whitespace become one `-`;
    /// drop everything before the first letter; empty → `section`; duplicates get `-1`, `-2`, …).
    private mutating func uniqueSlug(_ title: String) -> String {
        var slug = ""
        var started = false, pendingDash = false
        for c in title.lowercased() {
            if c.isWhitespace {
                if started { pendingDash = true }
                continue
            }
            guard c.isLetter || c.isNumber || c == "_" || c == "-" || c == "." else { continue }
            if !started {
                guard c.isLetter else { continue }
                started = true
            }
            if pendingDash { slug.append("-"); pendingDash = false }
            slug.append(c)
        }
        if slug.isEmpty { slug = "section" }
        let count = slugCounts[slug, default: 0]
        slugCounts[slug] = count + 1
        return count == 0 ? slug : "\(slug)-\(count)"
    }
}
