import Foundation

/// YAML front matter at the very start of a document (`---` … `---` or `...`).
/// Only flat `key: value` scalars are interpreted for display; the raw block is kept verbatim.
public struct FrontMatter: Sendable, Equatable {
    public var raw: String
    /// Number of source lines occupied, including both delimiters.
    public var lineCount: Int
    public var fields: [Field]

    public struct Field: Sendable, Equatable, Hashable {
        public var key: String
        public var value: String
    }

    public func value(for key: String) -> String? { fields.first { $0.key == key }?.value }

    /// `marp: true`: a Marp slide deck, which the preview shows as slides.
    public var isMarp: Bool { value(for: "marp")?.lowercased() == "true" }

    /// Splits `text` into optional front matter and the remaining body. Follows Pandoc's
    /// `yaml_metadata_block` rules: `---` on the first line, not followed by a blank line, closed by
    /// `---` or `...`. Only the front matter lines are scanned, never the whole document.
    public static func split(_ text: String) -> (FrontMatter?, body: Substring) {
        guard text.hasPrefix("---") else { return (nil, text[...]) }
        let utf8 = text.utf8
        var cursor = text.startIndex

        /// Next line without its terminator ("\n" or "\r\n"); advances `cursor` past the terminator.
        func nextLine() -> Substring? {
            guard cursor < text.endIndex else { return nil }
            guard let newline = utf8[cursor...].firstIndex(of: UInt8(ascii: "\n")) else {
                defer { cursor = text.endIndex }
                return text[cursor...]
            }
            var end = newline
            if end > cursor, utf8[utf8.index(before: end)] == UInt8(ascii: "\r") { end = utf8.index(before: end) }
            defer { cursor = utf8.index(after: newline) }
            return text[cursor..<end]
        }

        guard let first = nextLine(), first.trimmingCharacters(in: .whitespaces) == "---" else { return (nil, text[...]) }
        var rawLines: [Substring] = []
        while let line = nextLine() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            // "The opening line must not be followed by a blank line" (otherwise it is a thematic break).
            if rawLines.isEmpty, trimmed.isEmpty { return (nil, text[...]) }
            if trimmed == "---" || trimmed == "..." {
                let raw = rawLines.joined(separator: "\n")
                let fm = FrontMatter(raw: raw, lineCount: rawLines.count + 2, fields: parseFields(rawLines))
                return (fm, text[cursor...])
            }
            rawLines.append(line)
        }
        return (nil, text[...])
    }

    /// The key of a top-level `key: value` line and the text after its colon. The key may be
    /// quoted (`"csl": a.csl`). Nil for indented, comment and list lines.
    static func keyAndValue(ofLine line: Substring) -> (key: String, value: Substring)? {
        guard let first = line.first, !first.isWhitespace, first != "#", first != "-" else { return nil }
        if first == "\"" || first == "'" {
            let (key, rest) = Citations.quotedScalar(line)
            let afterKey = rest.drop { $0 == " " || $0 == "\t" }
            guard afterKey.first == ":" else { return nil }
            return (key, afterKey.dropFirst())
        }
        guard let colon = line.firstIndex(of: ":") else { return nil }
        let key = line[..<colon].trimmingCharacters(in: .whitespaces)
        return key.isEmpty ? nil : (key, line[line.index(after: colon)...])
    }

    static func parseFields(_ lines: [Substring]) -> [Field] {
        lines.compactMap { line in
            guard let (key, rest) = keyAndValue(ofLine: line) else { return nil }
            var value = rest.trimmingCharacters(in: .whitespaces)
            if value.count >= 2, let q = value.first, q == "\"" || q == "'", value.last == q {
                value = String(value.dropFirst().dropLast())
            }
            return Field(key: key, value: value)
        }
    }
}
