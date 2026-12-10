import Foundation
import Testing
@testable import StarSlashCore

@Suite struct DocumentProblemsTests {
    let document = URL(fileURLWithPath: "/w/paper/rad.md")

    @Test func linksAndFootnotes() {
        let text = """
        # Uvod

        See [the notes](notes.md), ![graf](images/graf.png), [web](https://example.org),
        [back](#uvod) and [nowhere](#zakljucak). Text[^1] and[^2].
        Figure [-@fig:a], [table](#tbl:b), [reference](#ref-smith2020).

        ![A](images/a.png){#tbl:b}

        [^1]: First.
        [^3]: Never used.
        [^1]: Twice.
        """
        let existing: Set<String> = ["/w/paper/notes.md", "/w/paper/images/a.png"]
        let problems = DocumentProblems.check(text, document: document, anchors: ["uvod"]) { existing.contains($0.path) }
        #expect(problems.map(\.message) == [
            "“images/graf.png” does not exist",
            "No heading “#zakljucak” in this document",
            "Footnote [^2] has no note",
            "Note [^3] is not referenced in the text",
            "Note [^1] is defined more than once",
        ])
        #expect(problems.map(\.line) == [3, 4, 4, 10, 11])
        let image = problems[0]
        let line3 = text.components(separatedBy: "\n")[2] as NSString
        #expect(line3.substring(with: NSRange(location: image.column - 1, length: image.length)) == "images/graf.png")
    }

    /// Indented code, in list items and quotes too, is code to Pandoc: no links, notes or
    /// identifiers there.
    @Test func nothingInIndentedCode() {
        let text = """
        Text.

            [x](missing.md) [^9] {#a} {#a}

        - item

              [x](missing.md) [^9] {#b} {#b}

        > q
        >
        >     [x](missing.md) [^9]

        - item

          [y](gone.md)
        """
        let problems = DocumentProblems.check(text, document: document, anchors: []) { _ in false }
        #expect(problems.map(\.message) == ["“gone.md” does not exist"])
        #expect(problems.map(\.line) == [15])
        #expect(PandocBlocks.lines(of: text as NSString).indentedCode == [2, 6, 10])
    }

    @Test func citations() {
        let uses = Citations.uses(in: "Text [@known; @unknown] and @unknown again, @other.")
        let problems = DocumentProblems.citations(uses, hasBibliography: true) { $0 != "known" && $0 != "other" }
        #expect(problems.map(\.message) == ["@unknown is not in the bibliography"])
        #expect(problems.first?.column == 15)
        #expect(DocumentProblems.citations(uses, hasBibliography: false) { _ in true }.map(\.message)
                == ["Citations, but the front matter names no bibliography"])
        #expect(DocumentProblems.citations([], hasBibliography: false) { _ in true }.isEmpty)
        // While the bibliography loads nothing is known to be missing.
        #expect(DocumentProblems.citations(uses, hasBibliography: true) { _ in false }.isEmpty)
        // A bibliography on the web is not downloaded: one problem, not "no bibliography".
        let remote = DocumentProblems.citations(uses, hasBibliography: false, remote: ["https://x.org/a.bib"]) { _ in true }
        #expect(remote.count == 1 && remote[0].message.contains("“https://x.org/a.bib” is on the web"))
    }

    @Test func identifiersGivenTwice() {
        let text = """
        # A {#x}

        # B {#x}

        ![a](a.png){#fig:a}

        ![b](b.png){#fig:a}

        `{#y}` and `{#y}`, $\\def\\a{#1}$ $\\def\\b{#1}$

        ```
        {#z}
        {#z}
        ```

        <!-- {#w} {#w} -->

        # Uvod

        # Uvod
        """
        let problems = DocumentProblems.check(text, document: document, anchors: ["x", "fig:a", "uvod", "uvod-1"]) { _ in true }
        #expect(problems.map(\.kind) == [.duplicateAnchor, .duplicateAnchor])
        #expect(problems.map(\.line) == [3, 7])
        #expect(problems.first?.message == "“#x” is given more than once; links go to the first")
    }

    @Test func checksEachFileOnce() {
        var calls = 0
        let problems = DocumentProblems.check("[a](x.md) [b](x.md)\n[c](<x.md>)", document: document, anchors: []) { _ in
            calls += 1
            return false
        }
        #expect(calls == 1)
        #expect(problems.map(\.line) == [1, 1, 2])
    }

    @Test func headingsInOtherDocuments() {
        let text = "[a](notes.md#uvod) [b](notes.md#nema) [c](notes.md) [d](data.csv#x) [e](other.md#ref-smith)"
        var asked: [String] = []
        let problems = DocumentProblems.check(text, document: document, anchors: [], fileExists: { _ in true }) { url, fragment in
            asked.append("\(url.lastPathComponent)#\(fragment)")
            if url.pathExtension == "csv" { return nil }
            return fragment == "uvod"
        }
        #expect(problems.map(\.message) == ["No heading “#nema” in “notes.md”"])
        // Not asked for a link without a fragment, nor for a citeproc reference.
        #expect(asked == ["notes.md#uvod", "notes.md#nema", "data.csv#x"])
    }

    @Test func attributeIdentifiers() {
        let text = "![Graf](g.png){#fig:graf width=50%}\n\n## Metode {.unnumbered #metode}\n\n::: {#box .note}\n:::\n`{#not-code}`"
        #expect(DocumentProblems.attributeIdentifiers(in: text) == ["fig:graf", "metode", "box", "not-code"])
        #expect(DocumentProblems.attributeIdentifiers(in: "No attributes") == [])
    }

    @Test func cleanDocument() {
        #expect(DocumentProblems.check("# A\n\nText[^n].\n\n[^n]: Note.", document: document, anchors: ["a"]) { _ in false }.isEmpty)
    }
}

@Suite struct LinkedAnchorsTests {
    @Test func readsAndCachesAnchors() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("linked-anchors-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let notes = dir.appendingPathComponent("notes.md")
        try Data("# Uvod\n\n## Metode rada\n\n![G](g.png){#fig:g}\n".utf8).write(to: notes)
        let anchors = LinkedAnchors()
        #expect(anchors.cachedAnchors(of: notes) == nil)
        // In document order, for completion: headings, then attribute identifiers.
        #expect(anchors.anchors(of: notes) == ["uvod", "metode-rada", "fig:g"])
        #expect(anchors.cachedAnchors(of: notes) == ["uvod", "metode-rada", "fig:g"])
        // The outline, for Go to Heading in Workspace.
        #expect(anchors.outline(of: notes)?.map(\.title) == ["Uvod", "Metode rada"])
        #expect(anchors.outline(of: notes)?.map(\.line) == [1, 3])
        #expect(anchors.defines(notes, "uvod") == true)
        #expect(anchors.defines(notes, "metode-rada") == true)
        #expect(anchors.defines(notes, "fig:g") == true)
        #expect(anchors.defines(notes, "zakljucak") == false)
        // A changed file is read again.
        try Data("# Zaključak\n".utf8).write(to: notes)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 10)], ofItemAtPath: notes.path)
        #expect(anchors.defines(notes, "uvod") == false)
        // Not Markdown, or missing: unknown.
        #expect(anchors.defines(dir.appendingPathComponent("data.csv"), "x") == nil)
        #expect(anchors.defines(dir.appendingPathComponent("missing.md"), "x") == nil)
    }
}
