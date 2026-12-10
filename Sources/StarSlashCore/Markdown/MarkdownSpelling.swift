import Foundation

/// Which misspellings the editor should not mark: text in Markdown that is not prose, such as
/// code spans, link destinations and URLs, e-mail addresses, citation keys, footnote labels,
/// inline math and TeX commands, HTML tags and entities, Pandoc attributes, reference
/// definitions, and in front matter the keys and the values of settings (`bibliography:`,
/// `lang:` …) and file names. Fenced code is the caller's business (it knows the regions).
public enum MarkdownSpelling {
    /// `range` is a misspelled word as the spell checker reports it, within one line.
    public static func isExempt(_ range: NSRange, in text: NSString, inFrontMatter: Bool = false) -> Bool {
        guard range.location != NSNotFound, NSMaxRange(range) <= text.length else { return false }
        let lineRange = text.lineRange(for: NSRange(location: range.location, length: 0))
        let line = text.substring(with: lineRange)
        let ns = line as NSString
        let local = NSRange(location: range.location - lineRange.location, length: range.length)
        let whole = NSRange(location: 0, length: ns.length)
        func hits(_ regex: NSRegularExpression) -> Bool {
            regex.matches(in: line, range: whole).contains { NSIntersectionRange($0.range, local).length > 0 }
        }
        if inFrontMatter {
            if hits(Patterns.frontMatterKey) || hits(Patterns.fileName) { return true }
            if let key = Patterns.frontMatterKey.firstMatch(in: line, range: whole),
               settingKeys.contains(ns.substring(with: key.range(at: 1)).lowercased()) {
                return true
            }
        }
        if MarkdownLinks.codeSpans(in: ns).contains(where: { NSIntersectionRange($0, local).length > 0 }) { return true }
        return Patterns.all.contains(where: hits)
    }

    /// Front matter keys whose values are settings, not text.
    static let settingKeys: Set<String> = [
        "bibliography", "csl", "citation-style", "link-citations", "nocite", "lang", "mdx-style", "mdx-tex",
        "documentclass", "classoption", "geometry", "papersize", "fontsize", "linestretch", "mainfont",
        "sansfont", "monofont", "mathfont", "cjkmainfont", "toc", "toc-depth", "numbersections", "secnumdepth",
        "header-includes", "include-before", "include-after", "reference-doc", "template", "css", "id", "type",
    ]

    private enum Patterns {
        static let linkDestination = regex(#"\]\((?:<[^>\n]*>|[^)\s]+)"#)
        static let autolink = regex(#"<(?:[A-Za-z][A-Za-z0-9+.-]*:[^>\s]*|[^@\s<>]+@[^>\s]+)>"#)
        static let url = regex(#"(?:\b(?:https?|ftp|file|mailto):|\bwww\.)[^\s<>()\[\]]+"#)
        static let email = regex(#"[\w.+-]+@[\w-]+(?:\.[\w-]+)+"#)
        static let citation = regex(Citations.citationStart + #"[\p{L}\p{N}_][^\s\],;]*"#)
        static let footnote = regex(#"\[\^[^\]\s]+\]"#)
        static let math = regex(#"\$\$.+?\$\$|\$[^$\s][^$\n]*?(?<=\S)\$"#)
        static let texCommand = regex(#"\\[A-Za-z]+"#)
        static let htmlTag = regex(#"</?[A-Za-z][^>\n]*>"#)
        static let entity = regex(#"&(?:#\d+|#x[0-9A-Fa-f]+|\w+);"#)
        static let attributes = regex(#"\{(?:[#.=][^}\n]*|[\w-]+=[^}\n]*)\}"#)
        static let definition = regex(#"^ {0,3}\[[^\]\n]+\]:\s*\S+"#)
        static let frontMatterKey = regex(#"^\s*(?:-\s+)?([\w-]+):"#)
        static let fileName = regex(#"[\w~.-]*[/\\][\w./\\~ -]*|\b[\w-]+\.[A-Za-z][A-Za-z0-9]{1,4}\b"#)

        static let all = [linkDestination, autolink, url, email, citation, footnote, math, texCommand, htmlTag, entity,
                          attributes, definition]

        static func regex(_ pattern: String) -> NSRegularExpression {
            // Constants: a mistake is a programming error that the tests catch.
            try! NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines])
        }
    }
}
