import Foundation
import Testing
@testable import StarSlashCore

@Suite struct MarkdownFormattingTests {
    typealias F = MarkdownFormatting

    /// Applies an edit to text where `[` and `]` mark the selection (or `|` the caret), and
    /// returns the result in the same notation.
    private func apply(_ marked: String, _ make: (NSString, NSRange) -> F.Edit) -> String {
        var text = marked
        let selection: NSRange
        if let caret = text.range(of: "|") {
            let location = text.utf16.distance(from: text.startIndex, to: caret.lowerBound)
            text.removeSubrange(caret)
            selection = NSRange(location: location, length: 0)
        } else {
            let open = text.range(of: "⟦")!
            let start = text.utf16.distance(from: text.startIndex, to: open.lowerBound)
            text.removeSubrange(open)
            let close = text.range(of: "⟧")!
            let end = text.utf16.distance(from: text.startIndex, to: close.lowerBound)
            text.removeSubrange(close)
            selection = NSRange(location: start, length: end - start)
        }
        let edit = make(text as NSString, selection)
        let result = (text as NSString).replacingCharacters(in: edit.range, with: edit.replacement) as NSString
        if edit.selection.length == 0 {
            return result.replacingCharacters(in: edit.selection, with: "|")
        }
        return result.replacingCharacters(in: NSRange(location: NSMaxRange(edit.selection), length: 0), with: "⟧")
            .withMarker("⟦", at: edit.selection.location)
    }

    private func toggle(_ marker: String, _ marked: String) -> String {
        apply(marked) { F.toggle(marker, in: $0, selection: $1) }
    }

    @Test func wrapsAndUnwraps() {
        #expect(toggle("**", "a ⟦word⟧ b") == "a **⟦word⟧** b")
        #expect(toggle("**", "a **⟦word⟧** b") == "a ⟦word⟧ b")           // markers outside the selection
        #expect(toggle("**", "a ⟦**word**⟧ b") == "a ⟦word⟧ b")           // markers inside it
        #expect(toggle("`", "call ⟦f(x)⟧") == "call `⟦f(x)⟧`")
        #expect(toggle("~~", "⟦old⟧") == "~~⟦old⟧~~")
    }

    @Test func italicAndBoldDoNotConfuseEachOther() {
        #expect(toggle("*", "**⟦bold⟧**") == "***⟦bold⟧***")              // add italic to bold
        #expect(toggle("*", "***⟦both⟧***") == "**⟦both⟧**")              // remove only italic
        #expect(toggle("**", "***⟦both⟧***") == "*⟦both⟧*")               // remove only bold
        #expect(toggle("*", "*⟦it⟧*") == "⟦it⟧")
    }

    @Test func keepsEdgeWhitespaceOutside() {
        #expect(toggle("**", "a⟦ word ⟧b") == "a **⟦word⟧** b")
    }

    @Test func emptySelection() {
        #expect(toggle("**", "a wo|rd b") == "a **⟦word⟧** b")             // the word at the caret
        #expect(toggle("*", "a šu|ma") == "a *⟦šuma⟧*")                     // Croatian letters
        #expect(toggle("**", "a | b") == "a **|** b")                       // a pair to type into
        #expect(toggle("**", "a **|** b") == "a | b")                       // an empty pair goes away
    }

    @Test func links() {
        #expect(apply("see ⟦the docs⟧") { F.link(in: $0, selection: $1) } == "see [the docs](|)")
        #expect(apply("see ⟦the docs⟧") { F.link(in: $0, selection: $1, url: "https://x.org") } == "see [the docs](https://x.org)|")
        #expect(apply("⟦https://x.org⟧") { F.link(in: $0, selection: $1) } == "[|](https://x.org)")
        #expect(apply("a | b") { F.link(in: $0, selection: $1) } == "a [|]() b")
        #expect(apply("⟦a]b⟧") { F.link(in: $0, selection: $1) } == #"[a\]b](|)"#)
    }

    @Test func pastingAURLOverTextLinksIt() {
        let text = "read the docs" as NSString
        #expect(F.pasteLink("https://x.org\n", in: text, selection: NSRange(location: 5, length: 8))?.replacement == "[the docs](https://x.org)")
        #expect(F.pasteLink("not a url", in: text, selection: NSRange(location: 5, length: 8)) == nil)
        #expect(F.pasteLink("https://x.org", in: text, selection: NSRange(location: 5, length: 0)) == nil)
        #expect(F.pasteLink("https://x.org", in: "a\nb" as NSString, selection: NSRange(location: 0, length: 3)) == nil)
        #expect(F.pasteLink("https://y.org", in: "https://x.org" as NSString, selection: NSRange(location: 0, length: 13)) == nil)
    }
}

private extension String {
    func withMarker(_ marker: String, at utf16Offset: Int) -> String {
        (self as NSString).replacingCharacters(in: NSRange(location: utf16Offset, length: 0), with: marker)
    }
}
