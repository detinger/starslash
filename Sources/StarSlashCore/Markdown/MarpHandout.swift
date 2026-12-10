import Foundation

/// A Marp deck as a document for Pandoc: the Word handout the Export pane writes for a deck. The
/// deck's text stays as it is, every word and image, without what only means something to Marp:
/// the slide breaks (the slides' headings are the handout's sections), the front matter keys that
/// style the slides, and the keywords in an image's text that place or size it on a slide
/// (`![bg right:40% fit](diagram.png)` is a picture, not a figure captioned “bg right:40% fit”).
/// Marp's directives and speaker notes are HTML comments, which Pandoc leaves out of a Word file.
public enum MarpHandout {
    /// Front matter keys that only Marp reads (its global directives).
    static let marpKeys: Set<String> = [
        "marp", "theme", "paginate", "class", "header", "footer", "style", "size", "math", "headingDivider",
        "backgroundColor", "backgroundImage", "backgroundPosition", "backgroundRepeat", "backgroundSize",
        "color", "transition", "_class", "_paginate", "_header", "_footer",
    ]

    public static func markdown(fromDeck text: String) -> String {
        let lines = text.components(separatedBy: "\n")
        var output: [String] = []
        output.reserveCapacity(lines.count)
        var index = 0

        // The front matter, without Marp's keys (and the indented lines of a block value such as
        // `style: |`); left out when nothing else is in it.
        let (frontMatter, _) = FrontMatter.split(text)
        if let frontMatter {
            let inner = lines[1..<(frontMatter.lineCount - 1)]
            var kept: [String] = []
            var skipping = false
            for line in inner {
                let bare = line.hasSuffix("\r") ? String(line.dropLast()) : line
                // A line that starts at the margin starts a key; indented and blank lines belong
                // to the key above (a block value such as `style: |`).
                if let first = bare.first, !first.isWhitespace {
                    skipping = FrontMatter.keyAndValue(ofLine: bare[...]).map { marpKeys.contains($0.key) } ?? false
                }
                if !skipping { kept.append(line) }
            }
            if kept.contains(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                output.append(lines[0])
                output.append(contentsOf: kept)
                output.append(lines[frontMatter.lineCount - 1])
            }
            index = frontMatter.lineCount
        }

        var fence: (character: Character, length: Int)?
        // The line before was a paragraph's: a `---` under it underlines a heading.
        var paragraphOpen = false
        while index < lines.count {
            let line = lines[index]
            index += 1
            let bare = line.hasSuffix("\r") ? String(line.dropLast()) : line
            let trimmed = bare.trimmingCharacters(in: .whitespaces)
            if let open = fence {
                if let close = Self.fence(trimmed), close.character == open.character, close.length >= open.length,
                   trimmed.allSatisfy({ $0 == open.character }) {
                    fence = nil
                }
                output.append(line)
                paragraphOpen = false
                continue
            }
            if let open = Self.fence(trimmed), Self.leadingSpaces(bare) <= 3 {
                fence = open
                output.append(line)
                paragraphOpen = false
                continue
            }
            if Self.isThematicBreak(bare) {
                output.append(trimmed.first == "-" && paragraphOpen ? line : "")
                paragraphOpen = false
                continue
            }
            output.append(Self.withoutImageKeywords(line))
            paragraphOpen = Self.continuesParagraph(trimmed)
        }
        return output.joined(separator: "\n")
    }

    // MARK: Lines

    /// A line of paragraph text, which a `---` below would underline: not blank, a heading, a
    /// list item, a quote, a table row or an HTML comment (Marp's directives).
    private static func continuesParagraph(_ trimmed: String) -> Bool {
        guard let first = trimmed.first else { return false }
        if "#>|".contains(first) || trimmed.hasPrefix("<!--") { return false }
        if ["- ", "* ", "+ "].contains(where: trimmed.hasPrefix) || trimmed == "-" { return false }
        let digits = trimmed.prefix { $0.isNumber }
        if !digits.isEmpty, digits.count <= 9, let after = trimmed.dropFirst(digits.count).first, after == "." || after == ")" {
            return false
        }
        return true
    }

    private static func leadingSpaces(_ line: String) -> Int {
        line.prefix { $0 == " " }.count
    }

    /// An opening or closing code fence: three or more backticks or tildes.
    private static func fence(_ trimmed: String) -> (character: Character, length: Int)? {
        guard let first = trimmed.first, first == "`" || first == "~" else { return nil }
        let length = trimmed.prefix { $0 == first }.count
        guard length >= 3 else { return nil }
        // A backtick fence's info string has no backticks.
        if first == "`", trimmed.dropFirst(length).contains("`") { return nil }
        return (first, length)
    }

    /// `---`, `***`, `___` (spaces between allowed, up to three before): Marp's slide break.
    static func isThematicBreak(_ line: String) -> Bool {
        guard leadingSpaces(line) <= 3 else { return false }
        let marks = line.filter { !$0.isWhitespace }
        guard marks.count >= 3, let first = marks.first, "-*_".contains(first) else { return false }
        return marks.allSatisfy { $0 == first } && line.allSatisfy { $0 == first || $0 == " " || $0 == "\t" || $0 == "\r" }
    }

    // MARK: Images

    private static let image = try! NSRegularExpression(pattern: #"!\[([^\]\n]*)\]\("#)

    /// Marp's image keywords: what a word must be to be left out of an image's text.
    private static let keyword = try! NSRegularExpression(
        pattern: #"^(?:bg|left|right|fit|cover|contain|auto|vertical|\d+(?:\.\d+)?%|(?:left|right):\S+|(?:w|h|width|height):\S+|(?:blur|brightness|contrast|drop-shadow|grayscale|hue-rotate|invert|opacity|saturate|sepia)(?::\S+)?)$"#,
        options: [.caseInsensitive])
    /// Sizes and filters, which never read as words of a description.
    private static let sizeOrFilter = try! NSRegularExpression(
        pattern: #"^(?:w|h|width|height|blur|brightness|contrast|drop-shadow|grayscale|hue-rotate|invert|opacity|saturate|sepia):\S+$"#,
        options: [.caseInsensitive])

    private static func matches(_ regex: NSRegularExpression, _ word: String) -> Bool {
        regex.firstMatch(in: word, range: NSRange(location: 0, length: (word as NSString).length)) != nil
    }

    /// The text of each image on `line` without Marp's keywords: all of them in a background
    /// image's (`bg`) or when nothing else is there; otherwise only sizes and filters
    /// (`w:300`), so a description such as “Best fit line” keeps its words.
    static func withoutImageKeywords(_ line: String) -> String {
        let text = line as NSString
        let found = image.matches(in: line, range: NSRange(location: 0, length: text.length))
        guard !found.isEmpty else { return line }
        var result = line
        // From the end, so earlier ranges stay valid.
        for match in found.reversed() {
            let altRange = match.range(at: 1)
            let alt = text.substring(with: altRange)
            let words = alt.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard !words.isEmpty else { continue }
            let background = words.contains { $0.lowercased() == "bg" }
            let allKeywords = words.allSatisfy { matches(keyword, $0) }
            let kept = (background || allKeywords)
                ? words.filter { !matches(keyword, $0) }
                : words.filter { !matches(sizeOrFilter, $0) }
            guard kept.count != words.count else { continue }
            result = (result as NSString).replacingCharacters(in: altRange, with: kept.joined(separator: " "))
        }
        return result
    }
}

/// File ▸ New Slide Deck's text: a short deck that shows how one is written. `{{title}}` and
/// `{{date-long}}` are filled in as a template's are (`DocumentTemplates.fill`).
public enum MarpStarter {
    public static func deck(theme: String) -> String {
        let fence = "```"
        return """
        ---
        marp: true
        theme: \(theme)
        paginate: true
        title: "{{title}}"
        ---

        <!-- _class: lead -->
        <!-- _paginate: false -->

        # {{title}}

        {{date-long}}

        ---

        ## A slide

        - A line with only `---` on it starts the next slide
        - `theme:` above names the look; Preview Style shows the others
        - **Bold**, *italic*, `code` and [links](https://marp.app) work as in any note

        ---

        ## Code and math

        \(fence)python
        def greet(name):
            return f"Hello, {name}!"
        \(fence)

        The area of a circle is $A = \\pi r^2$.

        ---

        ## A table

        | Step   | Owner | Days |
        |--------|-------|-----:|
        | Draft  | Ana   |    3 |
        | Review | Marko |    2 |

        <!--
        Speaker notes go in a comment like this one: they are not on the slide.
        -->

        ---

        <!-- _class: lead -->

        # Thank you

        """
    }
}
