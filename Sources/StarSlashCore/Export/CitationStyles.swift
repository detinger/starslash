import Foundation

/// Format ▸ Citation Style: the CSL styles on this Mac (Zotero's styles folder) and next to the
/// document, by title. Choosing one copies it next to the document (unless it is there or below
/// already) and names it in the front matter's `csl:`, so the export finds it on any Mac.
/// Dependent styles (which only name a parent style by URL) are left out: citeproc would have to
/// download the parent.
public enum CitationStyles {
    public struct Style: Sendable, Hashable, Identifiable {
        /// The style's title (`<title>`), or its file name.
        public var title: String
        public var url: URL
        public var id: URL { url }
    }

    /// Zotero's styles: `~/Zotero/styles`.
    public static var zoteroFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Zotero/styles", isDirectory: true)
    }

    /// The independent `.csl` files directly in `folders`, sorted by title; a file name in an
    /// earlier folder hides the same name in a later one. Missing folders are skipped. Call off
    /// the main actor.
    public static func list(in folders: [URL]) -> [Style] {
        var seen: Set<String> = []
        var result: [Style] = []
        for folder in folders {
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                                      options: [.skipsHiddenFiles])) ?? []
            for url in files where url.pathExtension.lowercased() == "csl" && seen.insert(url.lastPathComponent.lowercased()).inserted {
                guard let info = info(of: url), !info.isDependent else { continue }
                result.append(Style(title: info.title ?? url.deletingPathExtension().lastPathComponent, url: url.standardizedFileURL))
            }
        }
        return result.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    /// The title and whether the style is dependent, from the start of the CSL file at `url`; nil
    /// when it is not a CSL style or cannot be read. Call off the main actor.
    public static func info(of url: URL) -> (title: String?, isDependent: Bool)? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        return info(ofCSL: (try? handle.read(upToCount: 16_384)) ?? Data())
    }

    /// The title and whether the style is dependent, from the start of a CSL file; nil when it
    /// is not a CSL style.
    static func info(ofCSL data: Data) -> (title: String?, isDependent: Bool)? {
        let text = String(decoding: data, as: UTF8.self)
        guard text.contains("<style") else { return nil }
        var title: String?
        if let open = text.range(of: "<title>"), let close = text.range(of: "</title>", range: open.upperBound..<text.endIndex) {
            title = decodeEntities(String(text[open.upperBound..<close.lowerBound])).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return (title?.isEmpty == false ? title : nil, text.contains("rel=\"independent-parent\""))
    }

    private static func decodeEntities(_ text: String) -> String {
        text.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    /// What using `style` in `document` takes: the `csl:` value (relative to the document's
    /// folder) and the file to copy the style to, if it is not inside that folder already.
    public static func plan(for style: URL, document: URL) -> (value: String, copyTo: URL?) {
        let folder = document.deletingLastPathComponent().standardizedFileURL
        let path = style.standardizedFileURL.path
        let prefix = folder.path.hasSuffix("/") ? folder.path : folder.path + "/"
        if path.hasPrefix(prefix) { return (String(path.dropFirst(prefix.count)), nil) }
        return (style.lastPathComponent, folder.appendingPathComponent(style.lastPathComponent))
    }
}

extension CitationStyles {
    /// Copies `style` to `target`, or to "name 2.csl" … when a different file has that name (a
    /// file is never replaced); an identical file is used as it is. Returns the file used.
    /// Coordinated; call off the main actor.
    public static func copy(_ style: URL, to target: URL) throws -> URL {
        let (data, _) = try CoordinatedFileIO.read(style)
        let folder = target.deletingLastPathComponent()
        let base = (target.lastPathComponent as NSString).deletingPathExtension
        var destination = target
        var number = 2
        while let existing = try CoordinatedFileIO.currentState(destination) {
            if existing.0 == data { return destination }
            destination = folder.appendingPathComponent("\(base) \(number).csl")
            number += 1
        }
        _ = try CoordinatedFileIO.write(data, to: destination, expectedBase: nil)
        return destination
    }
}

extension FrontMatter {
    /// An edit that sets `key: value` in the front matter of `text`, replacing the key's line and
    /// the indented or list lines under it, or adding the key at the end; that adds front matter
    /// when there is none (or only a `---` block without fields, which Pandoc reads as a table);
    /// and that removes the keys in `removing`. A nil `value` removes `key`. Nil too for front
    /// matter in a YAML form other than top-level `key: value` lines. The value is written
    /// so that Pandoc, which reads metadata as Markdown, reads it as it is (`markdownLiteral`).
    /// `selection` moves with the text. Nil when nothing changes.
    public static func setting(_ key: String, to value: String?, removing others: [String] = [],
                               in text: NSString, selection: NSRange) -> MarkdownFormatting.Edit? {
        // Written with the document's line ends (those of its first line).
        let firstNewline = text.range(of: "\n")
        let crlf = firstNewline.location != NSNotFound && firstNewline.location > 0 && text.character(at: firstNewline.location - 1) == 0x0D
        let newLine = value.map { "\(key): \(quotedIfNeeded(markdownLiteral($0)))" + (crlf ? "\r" : "") }
        let existing = split(text as String).0
        // YAML with top-level `key: value` lines (or only blank and comment lines) is edited. Text
        // without a colon is a table to Pandoc, not front matter: a new block goes above it. Other
        // YAML (indented, `? key`) is left alone, since an edit could make Pandoc reject it.
        let isYAML = existing.map { frontMatter in
            !frontMatter.fields.isEmpty || frontMatter.raw.split(separator: "\n").allSatisfy {
                let trimmed = $0.trimmingCharacters(in: .whitespaces)
                return trimmed.isEmpty || trimmed.hasPrefix("#")
            }
        } ?? false
        if let existing, !isYAML, existing.raw.contains(":") { return nil }
        guard let frontMatter = existing, isYAML else {
            guard let newLine else { return nil }
            let end = crlf ? "\r\n" : "\n"
            let insertion = "---" + end + newLine.dropLast(crlf ? 1 : 0) + end + "---" + end + end
            let shift = (insertion as NSString).length
            return MarkdownFormatting.Edit(range: NSRange(location: 0, length: 0), replacement: insertion,
                                           selection: NSRange(location: selection.location + shift, length: selection.length))
        }
        // The lines between the opening and closing lines, with their line ends.
        let start = NSMaxRange(text.lineRange(for: NSRange(location: 0, length: 0)))
        var end = start
        for _ in 0..<max(0, frontMatter.lineCount - 2) { end = NSMaxRange(text.lineRange(for: NSRange(location: end, length: 0))) }
        let region = NSRange(location: start, length: end - start)
        var lines = text.substring(with: region).components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }

        var result: [String] = []
        var replaced = false
        var index = 0
        while index < lines.count {
            let line = lines[index]
            index += 1
            guard let lineKey = keyAndValue(ofLine: line[...])?.key, lineKey == key || others.contains(lineKey) else { result.append(line); continue }
            // The key's block: indented lines and list items under it, with comment and blank lines
            // among them (those after its last line are not its own). Comments are kept.
            var comments: [String] = []
            var next = index
            while next < lines.count {
                let candidate = lines[next], trimmed = candidate.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty || trimmed == "\r" || trimmed.hasPrefix("#") {
                    next += 1
                } else if candidate.first?.isWhitespace == true || candidate.hasPrefix("- ") || candidate == "-" || candidate == "-\r" {
                    comments += lines[index..<next].filter { $0.trimmingCharacters(in: .whitespaces).hasPrefix("#") }
                    next += 1
                    index = next
                } else {
                    break
                }
            }
            if lineKey == key, let newLine, !replaced {
                result.append(newLine)
                replaced = true
            }
            result += comments.map { $0.trimmingCharacters(in: .whitespaces) }
        }
        if !replaced, let newLine { result.append(newLine) }
        let replacement = result.map { $0 + "\n" }.joined()
        guard replacement != text.substring(with: region) else { return nil }
        let delta = (replacement as NSString).length - region.length
        var moved = selection
        if selection.location >= NSMaxRange(region) { moved.location += delta }
        else if NSMaxRange(selection) > region.location { moved = NSRange(location: min(selection.location, region.location + (replacement as NSString).length), length: 0) }
        return MarkdownFormatting.Edit(range: region, replacement: replacement, selection: moved)
    }

    /// `value` with Markdown escaped, so Pandoc's Markdown reading of metadata (smart quotes and
    /// dashes, emphasis, subscripts, math, citations, list markers…) leaves it as it is:
    /// `o'brien.csl` would otherwise name `o’brien.csl`, and `a--b.csl` `a–b.csl`. Letters,
    /// digits, `/`, a single `-`, fewer than three `.` (`../refs.bib`), and `_` inside a word stay
    /// as they are. Two spaces or a tab in a row cannot be written so: Pandoc reads one space.
    static func markdownLiteral(_ value: String) -> String {
        let always = Set("\\`*{}[]()<>~^$@'\"&|!#+")
        let characters = Array(value)
        // An ordered list marker's number, letter or Roman numeral, before its "." and a space.
        let leadingAlphanumerics = characters.prefix { $0.isASCII && ($0.isLetter || $0.isNumber) }.count
        // The length of the run of the same character each one is in.
        var runs = [Int](repeating: 1, count: characters.count)
        var start = 0
        while start < characters.count {
            var end = start + 1
            while end < characters.count, characters[end] == characters[start] { end += 1 }
            for index in start..<end { runs[index] = end - start }
            start = end
        }
        var result = ""
        for (index, character) in characters.enumerated() {
            let previous = index > 0 ? characters[index - 1] : nil
            let next = index + 1 < characters.count ? characters[index + 1] : nil
            let escape: Bool
            switch character {
            case "-":
                // "--", or a list marker at the start ("- a").
                escape = runs[index] >= 2 || index == 0
            case ".":
                // "...", an ordered list marker at the start ("1. a", "iv. a"), or an abbreviation
                // ("Dr. Who", whose space Pandoc's smart punctuation makes non-breaking).
                escape = runs[index] >= 3 || next?.isWhitespace == true
                    || (index > 0 && index == leadingAlphanumerics && next == nil)
            case "_":
                escape = !(previous?.isLetter == true || previous?.isNumber == true)
                    || !(next?.isLetter == true || next?.isNumber == true)
            default:
                escape = always.contains(character)
            }
            if escape { result.append("\\") }
            result.append(character)
        }
        return result
    }

    /// A YAML scalar: quoted when plain YAML would read it differently.
    static func quotedIfNeeded(_ value: String) -> String {
        let special = CharacterSet(charactersIn: ":#{}[],&*?|<>=!%@`'\"\\")
        let needsQuotes = value.isEmpty || value.unicodeScalars.contains(where: special.contains)
            || value.first?.isWhitespace == true || value.last?.isWhitespace == true || value.hasPrefix("-")
        guard needsQuotes else { return value }
        return "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}
