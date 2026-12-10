import Foundation
import Testing
@testable import StarSlashCore

@Suite struct MarkdownLineEditingTests {
    typealias L = MarkdownLineEditing

    /// Applies an edit to text with the caret at `|` (or the selection between ⟦ and ⟧) and
    /// returns the result in the same notation; nil when there is no edit.
    private func apply(_ marked: String, _ make: (NSString, NSRange) -> L.Edit?) -> String? {
        var text = marked
        let selection: NSRange
        if let caret = text.range(of: "|") {
            selection = NSRange(location: text.utf16.distance(from: text.startIndex, to: caret.lowerBound), length: 0)
            text.removeSubrange(caret)
        } else {
            let open = text.range(of: "⟦")!
            let start = text.utf16.distance(from: text.startIndex, to: open.lowerBound)
            text.removeSubrange(open)
            let close = text.range(of: "⟧")!
            selection = NSRange(location: start, length: text.utf16.distance(from: text.startIndex, to: close.lowerBound) - start)
            text.removeSubrange(close)
        }
        guard let edit = make(text as NSString, selection) else { return nil }
        let result = (text as NSString).replacingCharacters(in: edit.range, with: edit.replacement) as NSString
        if edit.selection.length == 0 { return result.replacingCharacters(in: edit.selection, with: "|") }
        let closed = result.replacingCharacters(in: NSRange(location: NSMaxRange(edit.selection), length: 0), with: "⟧") as NSString
        return closed.replacingCharacters(in: NSRange(location: edit.selection.location, length: 0), with: "⟦")
    }

    @Test func movesLines() {
        let down = { (t: NSString, s: NSRange) in L.moveLines(in: t, selection: s, down: true) }
        let up = { (t: NSString, s: NSRange) in L.moveLines(in: t, selection: s, down: false) }
        #expect(apply("a\nb|\nc", down) == "a\nc\nb|")
        #expect(apply("a\nb|\nc", up) == "b|\na\nc")
        #expect(apply("a\nb|", up) == "b|\na")
        #expect(apply("a|\nb\n", down) == "b\na|\n")
        #expect(apply("⟦a\nb⟧\nc\nd", down) == "c\n⟦a\nb⟧\nd")
        // A selection that ends at the start of a line does not take that line along.
        #expect(apply("⟦a\n⟧b\nc", down) == "b\n⟦a\n⟧c")
        #expect(apply("a|\nb", up) == nil)
        #expect(apply("a\nb|", down) == nil)
        #expect(apply("ćevapi|\nšuma", down) == "šuma\nćevapi|")
    }

    @Test func togglesTasks() {
        let toggle = { (t: NSString, s: NSRange) -> L.Edit? in L.toggleTask(in: t, selection: s) }
        #expect(apply("- it|em", toggle) == "- [ ] it|em")
        #expect(apply("- [ ] it|em", toggle) == "- [x] it|em")
        #expect(apply("- [X] it|em", toggle) == "- [ ] it|em")
        #expect(apply("1. st|ep", toggle) == "1. [ ] st|ep")
        #expect(apply("|plain", toggle) == "- [ ] |plain")
        #expect(apply("  indented|", toggle) == "  - [ ] indented|")
        #expect(apply("> quo|ted", toggle) == "> - [ ] quo|ted")
        #expect(apply("> - it|em", toggle) == "> - [ ] it|em")
        #expect(apply("> - [ ] do|ne", toggle) == "> - [x] do|ne")
        #expect(apply("> > 1. st|ep", toggle) == "> > 1. [ ] st|ep")
        #expect(apply("-|", toggle) == "- [ ] |")
        #expect(apply("|", toggle) == "|")
        #expect(apply("⟦- a\n- [ ] b\n\nc⟧", toggle) == "⟦- [ ] a\n- [x] b\n\n- [ ] c⟧")
    }

    @Test func togglesComments() {
        let toggle = { (t: NSString, s: NSRange) -> L.Edit? in L.toggleComment(in: t, selection: s) }
        #expect(apply("a\nte|xt\nb", toggle) == "a\n<!-- te|xt -->\nb")
        #expect(apply("a\n<!-- te|xt -->\nb", toggle) == "a\nte|xt\nb")
        #expect(apply("⟦one\ntwo⟧\n", toggle) == "⟦<!-- one\ntwo -->⟧\n")
        #expect(apply("⟦<!-- one\ntwo -->⟧\n", toggle) == "⟦one\ntwo⟧\n")
        #expect(apply("<!--x-->|", toggle) == "x|")
        // Several comments, or one among other text: nothing (comments do not nest).
        #expect(apply("⟦<!-- a -->\n<!-- b -->⟧", toggle) == nil)
        #expect(apply("<!-- a --> te|xt <!-- b -->", toggle) == nil)
        #expect(apply("see <!-- note --> he|re", toggle) == nil)
    }

    @Test func setsHeadingLevels() {
        let h = { (level: Int) in { (t: NSString, s: NSRange) -> L.Edit? in L.setHeading(level, in: t, selection: s) } }
        #expect(apply("Ti|tle", h(2)) == "## Ti|tle")
        #expect(apply("### Ti|tle", h(1)) == "# Ti|tle")
        #expect(apply("# Ti|tle", h(0)) == "Ti|tle")
        #expect(apply("  Ti|tle", h(3)) == "### Ti|tle")
        #expect(apply("- it|em", h(2)) == "- it|em")
        #expect(apply("⟦A\n\nB⟧", h(2)) == "⟦## A\n\n## B⟧")
        #expect(apply("#hashtag|", h(1)) == "# #hashtag|")
    }
}
