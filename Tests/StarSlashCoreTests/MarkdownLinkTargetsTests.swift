import Foundation
import Testing
@testable import StarSlashCore

@Suite struct MarkdownLinkTargetsTests {
    /// The destination at the `|` in `marked`.
    private func destination(_ marked: String) -> String? {
        let caret = (marked as NSString).range(of: "|").location
        let text = (marked as NSString).replacingCharacters(in: NSRange(location: caret, length: 1), with: "") as NSString
        return MarkdownLinks.destination(at: caret, in: text)
    }

    @Test func inlineLinksAndImages() {
        #expect(destination("see [the |docs](notes/a.md) here") == "notes/a.md")
        #expect(destination("see [the docs](notes/|a.md) here") == "notes/a.md")
        #expect(destination("|[x](a.md)") == "a.md")
        #expect(destination("[x](a.md|)") == "a.md")
        #expect(destination("[x](a.md)| after") == nil)
        #expect(destination("![alt](images/|p.png \"A title\")") == "images/p.png")
        #expect(destination("[x](<my |notes.md>)") == "my notes.md")
        #expect(destination("[x](a.md#sec|tion)") == "a.md#section")
        #expect(destination("[a [nested] |text](b.md)") == "b.md")
        #expect(destination("[![badge](i.png)](|https://x.org)") == "https://x.org")
        #expect(destination("[x](wiki/Foo_(bar)|)") == "wiki/Foo_(bar)")
        #expect(destination("plain |text") == nil)
    }

    @Test func referenceLinks() {
        let doc = "Read [the |guide][Guide Ref] and [Other][].\n\n[guide  ref]: <docs/guide.md> \"Title\"\n[other]: other.md\n"
        #expect(destination(doc) == "docs/guide.md")
        #expect(destination(doc.replacingOccurrences(of: "|", with: "").replacingOccurrences(of: "[Other]", with: "[Ot|her]")) == "other.md")
        #expect(destination("[guide]: |docs/g.md") == "docs/g.md")
        #expect(destination("[undefined|]") == nil)
        // Footnotes and citations are not links.
        #expect(destination("text[^|1]\n\n[^1]: A note.") == nil)
        #expect(destination("[^1]: A |note.") == nil)
        #expect(destination("[@smith|2020]\n[@smith2020]: x.md") == nil)
    }

    @Test func autolinksAndBareURLs() {
        #expect(destination("<https://x.org/|a>") == "https://x.org/a")
        #expect(destination("visit https://x.org/|path.") == "https://x.org/path")
        #expect(destination("(see https://x.org/|a)") == "https://x.org/a")
        #expect(destination("mail mailto:|a@b.hr") == "mailto:a@b.hr")
    }

    private let document = URL(fileURLWithPath: "/w/notes/doc.md")

    @Test func targets() {
        typealias T = MarkdownLinks.Target
        #expect(MarkdownLinks.target(of: "https://x.org/a", from: document) == T.web(URL(string: "https://x.org/a")!))
        #expect(MarkdownLinks.target(of: "mailto:a@b.hr", from: document) == T.web(URL(string: "mailto:a@b.hr")!))
        #expect(MarkdownLinks.target(of: "#uvod", from: document) == T.heading("uvod"))
        #expect(MarkdownLinks.target(of: "#", from: document) == nil)
        #expect(MarkdownLinks.target(of: "other.md", from: document) == T.file(URL(fileURLWithPath: "/w/notes/other.md"), fragment: nil))
        #expect(MarkdownLinks.target(of: "../a%20b.md#dio-2", from: document) == T.file(URL(fileURLWithPath: "/w/a b.md"), fragment: "dio-2"))
        #expect(MarkdownLinks.target(of: "sub/%C4%8Ca.md", from: document) == T.file(URL(fileURLWithPath: "/w/notes/sub/Ča.md"), fragment: nil))
        #expect(MarkdownLinks.target(of: "/abs/x.md", from: document) == T.file(URL(fileURLWithPath: "/abs/x.md"), fragment: nil))
        #expect(MarkdownLinks.target(of: "file:///abs/y%20z.md#h", from: document) == T.file(URL(fileURLWithPath: "/abs/y z.md"), fragment: "h"))
        // Other schemes are not followed.
        #expect(MarkdownLinks.target(of: "javascript:alert(1)", from: document) == nil)
        #expect(MarkdownLinks.target(of: "zotero://select/items/1", from: document) == nil)
        #expect(MarkdownLinks.target(of: "", from: document) == nil)
    }
}
