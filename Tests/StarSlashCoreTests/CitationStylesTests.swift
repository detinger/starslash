import Foundation
import Testing
@testable import StarSlashCore

@Suite struct CitationStylesTests {
    private func style(_ title: String, dependent: Bool = false) -> String {
        """
        <?xml version="1.0" encoding="utf-8"?>
        <style xmlns="http://purl.org/net/xbiblio/csl" class="in-text" version="1.0">
          <info>
            <title>\(title)</title>
            <id>http://www.zotero.org/styles/x</id>
            \(dependent ? #"<link href="http://www.zotero.org/styles/apa" rel="independent-parent"/>"# : "")
          </info>
        </style>
        """
    }

    @Test func listsIndependentStylesByTitle() throws {
        let zotero = try TemporaryDirectory()
        let local = try TemporaryDirectory()
        try Data(style("APA Style 7th edition").utf8).write(to: zotero.url.appendingPathComponent("apa.csl"))
        try Data(style("Chicago Manual of Style 17th edition (author-date)").utf8).write(to: zotero.url.appendingPathComponent("chicago-author-date.csl"))
        try Data(style("Harvard &amp; Co").utf8).write(to: zotero.url.appendingPathComponent("harvard.csl"))
        try Data(style("Some Journal", dependent: true).utf8).write(to: zotero.url.appendingPathComponent("journal.csl"))
        try Data("not a style".utf8).write(to: zotero.url.appendingPathComponent("broken.csl"))
        try Data(style("Ignored").utf8).write(to: zotero.url.appendingPathComponent("apa.xml"))
        // The same file name next to the document comes first and hides Zotero's.
        try Data(style("APA (our copy)").utf8).write(to: local.url.appendingPathComponent("APA.csl"))

        let styles = CitationStyles.list(in: [local.url, zotero.url, zotero.url.appendingPathComponent("missing")])
        #expect(styles.map(\.title) == ["APA (our copy)", "Chicago Manual of Style 17th edition (author-date)", "Harvard & Co"])
        #expect(styles[0].url.lastPathComponent == "APA.csl")
    }

    @Test func planCopiesOnlyWhatIsNotBesideTheDocument() {
        let document = URL(fileURLWithPath: "/w/paper/rad.md")
        let outside = CitationStyles.plan(for: URL(fileURLWithPath: "/Users/me/Zotero/styles/apa.csl"), document: document)
        #expect(outside.value == "apa.csl" && outside.copyTo?.path == "/w/paper/apa.csl")
        let beside = CitationStyles.plan(for: URL(fileURLWithPath: "/w/paper/styles/apa.csl"), document: document)
        #expect(beside.value == "styles/apa.csl" && beside.copyTo == nil)
        // A sibling folder whose name starts the same is outside.
        let sibling = CitationStyles.plan(for: URL(fileURLWithPath: "/w/paper2/apa.csl"), document: document)
        #expect(sibling.copyTo?.path == "/w/paper/apa.csl")
    }

    private func set(_ text: String, _ value: String?, removing: [String] = [], caret: Int = 0) -> (String, Int)? {
        guard let edit = FrontMatter.setting("csl", to: value, removing: removing, in: text as NSString,
                                             selection: NSRange(location: caret, length: 0)) else { return nil }
        return ((text as NSString).replacingCharacters(in: edit.range, with: edit.replacement), edit.selection.location)
    }

    @Test func settingAFrontMatterValue() throws {
        // No front matter: added, and the caret moves with the text.
        let added = try #require(set("Text", "apa.csl", caret: 2))
        #expect(added.0 == "---\ncsl: apa.csl\n---\n\nText" && added.1 == 2 + 22)

        // Replaced in place, with a list under it; other keys kept.
        let text = "---\ntitle: Rad\ncsl:\n  - old.csl\nlang: hr\n---\n\nBody"
        let replaced = try #require(set(text, "apa.csl", caret: (text as NSString).length))
        #expect(replaced.0 == "---\ntitle: Rad\ncsl: apa.csl\nlang: hr\n---\n\nBody")
        #expect(replaced.1 == (replaced.0 as NSString).length)

        // Added at the end; quoted when YAML needs it.
        #expect(set("---\ntitle: Rad\n---\n", "my: style 1.csl")?.0 == "---\ntitle: Rad\ncsl: \"my: style 1.csl\"\n---\n")
        #expect(set("---\n---\n\nText", "apa.csl")?.0 == "---\ncsl: apa.csl\n---\n\nText")

        // Removed, with citation-style; nothing to do gives nil.
        #expect(set("---\ncsl: a.csl\ncitation-style: b.csl\nlang: hr\n---\n", nil, removing: ["citation-style"])?.0
                == "---\nlang: hr\n---\n")
        #expect(set("---\ncsl: apa.csl\n---\n", "apa.csl") == nil)
        #expect(set("Text", nil) == nil)

        // What the setter writes reads back the same.
        let quoted = try #require(set("---\n---\n", #"a "b" \c.csl"#))
        #expect(FrontMatter.split(quoted.0).0?.list(for: "csl") == [#"a "b" \c.csl"#])
    }

    /// From a review: a `---` block without fields is not YAML (Pandoc reads a table), a quoted
    /// key is still the key, and Pandoc reads the value as Markdown.
    @Test func settingWhatPandocReadsDifferently() throws {
        #expect(set("---\nSome text\n---\n\nBody", "apa.csl")?.0 == "---\ncsl: apa.csl\n---\n\n---\nSome text\n---\n\nBody")
        #expect(set("---\n# only a comment\n---\n", "apa.csl")?.0 == "---\n# only a comment\ncsl: apa.csl\n---\n")
        #expect(set("---\n\"csl\": old.csl\nlang: hr\n---\n", "apa.csl")?.0 == "---\ncsl: apa.csl\nlang: hr\n---\n")
        #expect(set("---\n'csl' : old.csl\n---\n", nil)?.0 == "---\n---\n")
        #expect(FrontMatter.split("---\n\"csl\": a.csl\n---\n").0?.list(for: "csl") == ["a.csl"])
        #expect(FrontMatter.split("---\n\"csl\": a.csl\n---\n").0?.value(for: "csl") == "a.csl")

        // Comment and blank lines inside the old value: all of it goes, the comments stay.
        #expect(set("---\ncsl:\n# note\n- a.csl\n\n- b.csl\nlang: hr\n---\n", "new.csl")?.0
                == "---\ncsl: new.csl\n# note\nlang: hr\n---\n")
        #expect(set("---\ncsl:\n  # why\n  - a.csl\n\n# about lang\nlang: hr\n---\n", "new.csl")?.0
                == "---\ncsl: new.csl\n# why\n\n# about lang\nlang: hr\n---\n")
        // Other YAML than top-level key: value lines is left alone (an edit could break it).
        #expect(set("---\n  csl: old.csl\n---\n", "new.csl") == nil)
        #expect(set("---\n? csl\n: old.csl\n---\n", "new.csl") == nil)

        // Windows line ends stay Windows line ends.
        #expect(set("---\r\ntitle: Rad\r\n---\r\n\r\nBody", "apa.csl")?.0 == "---\r\ntitle: Rad\r\ncsl: apa.csl\r\n---\r\n\r\nBody")
        #expect(set("---\r\ncsl: old.csl\r\nlang: hr\r\n---\r\n", "apa.csl")?.0 == "---\r\ncsl: apa.csl\r\nlang: hr\r\n---\r\n")
        #expect(set("Body\r\nmore", "apa.csl")?.0 == "---\r\ncsl: apa.csl\r\n---\r\n\r\nBody\r\nmore")

        // Plain names stay plain; the rest is escaped and reads back as it was.
        #expect(set("---\n---\n", "styles/chicago_author-date.v2.csl")?.0 == "---\ncsl: styles/chicago_author-date.v2.csl\n---\n")
        #expect(set("---\n---\n", "../refs/a.csl")?.0 == "---\ncsl: ../refs/a.csl\n---\n")
        #expect(set("---\n---\n", "1.csl")?.0 == "---\ncsl: 1.csl\n---\n")
        #expect(set("---\n---\n", "o'brien.csl")?.0 == "---\ncsl: \"o\\\\'brien.csl\"\n---\n")
        for value in Self.markdownValues {
            let written = try #require(set("---\n---\n", value))
            #expect(FrontMatter.split(written.0).0?.list(for: "csl") == [value], "\(value)")
        }
    }

    static let markdownValues = ["o'brien.csl", "a--b.csl", "a---b.csl", "x...csl", "~UK~.csl", "a^2^.csl", "$x$.csl",
                                 "*a*.csl", "_a_.csl", "a_b.csl", "@key.csl", "[a](b).csl", "<b>.csl", "&amp;.csl",
                                 "\"q\".csl", "`c`.csl", "- a.csl", "1. a.csl", "+ a.csl", "# a.csl", "| a.csl",
                                 "a\\b.csl", "(@) a.csl", "{.x}.csl", "Š đ ć.csl", "../x.csl", "a..b.csl", "a....b.csl", "1.csl", "12.a.csl", "a. b.csl", "iv. x.csl", "B. c.csl", "x.",
                                 "Dr. Who.csl", "St. Louis.bib", "e.g. x.csl", "p. 5.csl"]

    /// Pandoc itself reads each written value back as it was.
    @Test(.enabled(if: ExecutableLocator.find("pandoc") != nil)) func pandocReadsTheValueAsWritten() async throws {
        let pandoc = try #require(ExecutableLocator.find("pandoc"))
        let dir = try TemporaryDirectory()
        let input = dir.url.appendingPathComponent("doc.md")
        for value in Self.markdownValues {
            try Data(try #require(set("Text", value)).0.utf8).write(to: input)
            let result = try await ProcessRunner.run(executable: pandoc, arguments: ["--from=markdown", "--to=json", input.path],
                                                     timeout: .seconds(30))
            let json = try #require(try JSONSerialization.jsonObject(with: result.stdout) as? [String: Any])
            let csl = try #require((json["meta"] as? [String: Any])?["csl"])
            #expect(CiteprocResources.values(csl) == [value], "\(value)")
        }
    }
}

@Suite struct CitationStyleCopyTests {
    @Test func copiesWithoutReplacingAnything() throws {
        let zotero = try TemporaryDirectory()
        let paper = try TemporaryDirectory()
        let apa = zotero.url.appendingPathComponent("apa.csl")
        try Data("<style>APA 7</style>".utf8).write(to: apa)
        let target = paper.url.appendingPathComponent("apa.csl")

        #expect(try CitationStyles.copy(apa, to: target) == target)
        #expect(try Data(contentsOf: target) == Data("<style>APA 7</style>".utf8))
        // The same file again: used as it is.
        #expect(try CitationStyles.copy(apa, to: target) == target)
        // A different file with the name stays; the style goes next to it.
        try Data("<style>our edits</style>".utf8).write(to: target)
        let second = try CitationStyles.copy(apa, to: target)
        #expect(second.lastPathComponent == "apa 2.csl")
        #expect(try Data(contentsOf: target) == Data("<style>our edits</style>".utf8))
        #expect(try CitationStyles.copy(apa, to: target) == second)
    }
}
