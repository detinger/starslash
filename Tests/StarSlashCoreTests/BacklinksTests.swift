import Foundation
import Testing
@testable import StarSlashCore

@Suite struct BacklinksTests {
    @Test func occurrencesSkipCode() {
        let text = """
        See [a](a.md) and ![p](<img/my p.png> "t").
        `[not](code.md)` but [yes](yes.md)
        ```
        [fenced](no.md)
        ```
        [ref]: ref.md
        [^1]: Not a link.
        """
        let found = MarkdownLinks.occurrences(in: text)
        #expect(found.map(\.destination) == ["a.md", "img/my p.png", "yes.md", "ref.md"])
        #expect(found.map(\.line) == [1, 1, 2, 6])
        #expect((text as NSString).substring(with: found[1].range) == "<img/my p.png>")
    }

    @Test func codeSpans() {
        let line = "a `b` c ``d ` e`` f ``` g" as NSString
        #expect(MarkdownLinks.codeSpans(in: line).map { line.substring(with: $0) } == ["`b`", "``d ` e``"])
    }

    @Test func referencesToADocument() {
        let doc = URL(fileURLWithPath: "/w/notes/index.md")
        let target = URL(fileURLWithPath: "/w/topics/Čakovec plan.md")
        let text = """
        # Index
        - [Plan](../topics/%C4%8Cakovec%20plan.md#ciljevi)
        - [Same](<../topics/čakovec plan.md>)
        - [Other](../topics/other.md)
        [def]: ../topics/Čakovec plan.md
        """
        let refs = Backlinks.references(to: target, in: text, from: doc)
        #expect(refs.map(\.line) == [2, 3])
        #expect(refs.first?.fragment == "ciljevi")
        #expect(refs.first?.column == 10)
        #expect(refs.first.map { ($0.preview as NSString).substring(with: $0.highlight) } == "../topics/%C4%8Cakovec%20plan.md#ciljevi")
    }

    @Test func otherLineBreaksDoNotConfuseLineNumbers() {
        // CR, U+2028 and U+2029 are not line ends here, as in the editor and the search.
        let text = "one\rtwo\u{2028}three\u{2029}four\n[x](t.md)\n"
        let refs = Backlinks.references(to: URL(fileURLWithPath: "/w/t.md"), in: text, from: URL(fileURLWithPath: "/w/a.md"))
        #expect(refs.map(\.line) == [2])
        #expect(refs.first?.column == 5)
        let crOnly = "a\rb\r[x](t.md)"
        #expect(Backlinks.references(to: URL(fileURLWithPath: "/w/t.md"), in: crOnly, from: URL(fileURLWithPath: "/w/a.md")).map(\.line) == [1])
    }

    @Test func scansTheWorkspace() throws {
        let dir = try TemporaryDirectory()
        try FileManager.default.createDirectory(at: dir.file("sub"), withIntermediateDirectories: true)
        let target = try dir.write("target.md", "[self](target.md)")
        try dir.write("a.md", "[t](target.md) and [t again](./target.md#x)")
        try dir.write("sub/b.md", "[t](../target.md)")
        try dir.write("sub/c.md", "[t](target.md)")          // sub/target.md: a different file
        try dir.write("d.txt", "[t](target.md)")             // not Markdown
        let open = [dir.file("e.md").standardizedFileURL: "unsaved [t](target.md)"]
        try dir.write("e.md", "nothing on disk yet")
        let results = try Backlinks.scan(to: target, roots: [dir.url], openDocuments: open)
        #expect(results.map(\.file.name) == ["a.md", "e.md", "b.md"])
        #expect(results.first?.references.count == 2)
    }
}
