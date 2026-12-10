import Foundation
import Testing
@testable import StarSlashCore

@Suite struct MarkdownListEditingTests {
    typealias L = MarkdownListEditing

    private func enter(_ line: String, caret: Int? = nil) -> L.NewlineAction? {
        L.newline(in: line, caret: caret ?? (line as NSString).length)
    }

    @Test func parsesMarkers() {
        #expect(L.parse("- item")?.kind == .bullet("-"))
        #expect(L.parse("  * item")?.indent == "  ")
        #expect(L.parse("+\titem")?.spacing == "\t")
        #expect(L.parse("12. item")?.kind == .ordered(12, "."))
        #expect(L.parse("3) item")?.kind == .ordered(3, ")"))
        #expect(L.parse("- [x] done")?.task == "[x] ")
        #expect(L.parse("> quoted")?.kind == .quote)
        #expect(L.parse("- item")?.contentColumn == 2)
        #expect(L.parse("10.  item")?.contentColumn == 5)
    }

    @Test func rejectsNonItems() {
        #expect(L.parse("plain text") == nil)
        #expect(L.parse("-not a bullet") == nil)
        #expect(L.parse("1.5 is a number") == nil)
        #expect(L.parse("# Heading") == nil)
        // Thematic breaks look like bullets but are not.
        #expect(L.parse("---") == nil)
        #expect(L.parse("* * *") == nil)
        #expect(L.parse("- - -") == nil)
        // A link is not a task box.
        #expect(L.parse("- [x](url)")?.task == nil)
        #expect(L.parse("- [link] text")?.task == nil)
    }

    @Test func returnContinuesLists() {
        #expect(enter("- item") == .insert("\n- "))
        #expect(enter("  * item") == .insert("\n  * "))
        #expect(enter("1. first") == .insert("\n2. "))
        #expect(enter("9) ninth") == .insert("\n10) "))
        #expect(enter("-   wide") == .insert("\n-   "))
        #expect(enter("- [x] done") == .insert("\n- [ ] "))
        #expect(enter("3. [ ] todo") == .insert("\n4. [ ] "))
        #expect(enter("> quote") == .insert("\n> "))
        #expect(enter("> > nested") == .insert("\n> > "))
    }

    @Test func returnInsideTextSplitsTheItem() {
        // The caret after "it": the rest moves to the new item, which is what inserting at the caret does.
        #expect(enter("- item", caret: 4) == .insert("\n- "))
        // The caret inside the marker or indentation: a plain newline.
        #expect(enter("- item", caret: 0) == nil)
        #expect(enter("  - item", caret: 1) == nil)
        #expect(enter("12. item", caret: 2) == nil)
    }

    @Test func returnOnAnEmptyItemEndsTheList() {
        #expect(enter("- ") == .replaceLine(""))
        #expect(enter("-") == .replaceLine(""))
        #expect(enter("  1. ") == .replaceLine(""))
        #expect(enter("- [ ] ") == .replaceLine(""))
        #expect(enter("> ") == .replaceLine(""))
        #expect(enter(">") == .replaceLine(""))
        #expect(enter("plain") == nil)
        #expect(enter("") == nil)
    }

    @Test func tabNestsUnderThePreviousItemsText() {
        // Pandoc needs nested items aligned with the parent's text (Fixtures/README.md).
        #expect(L.indent("- child", previousLines: ["- parent"]) == .init(text: "  - child", caretDelta: 2))
        #expect(L.indent("2. child", previousLines: ["1. parent"]) == .init(text: "   1. child", caretDelta: 3))
        #expect(L.indent("- child", previousLines: ["10. parent"])?.text == "    - child")
        #expect(L.indent("  - deeper", previousLines: ["- a", "  - b"])?.text == "    - deeper")
        // Continuation lines and blank lines between items are fine.
        #expect(L.indent("- b", previousLines: ["- a", "  more of a", ""])?.text == "  - b")
    }

    @Test func tabWithoutASiblingAboveDoesNothing() {
        #expect(L.indent("- first", previousLines: []) == nil)
        #expect(L.indent("- first", previousLines: ["Some paragraph"]) == nil)
        // A paragraph ends the list above.
        #expect(L.indent("- first", previousLines: ["- old list", "", "Paragraph"]) == nil)
        // Already the first child: nothing at the same level to nest under.
        #expect(L.indent("  - child", previousLines: ["- parent"]) == nil)
        #expect(L.indent("plain", previousLines: ["- a"]) == nil)
        #expect(L.indent("> quote", previousLines: ["> a"]) == nil)
    }

    @Test func shiftTabMovesToTheParentsLevel() {
        #expect(L.outdent("  - child", previousLines: ["- parent"]) == .init(text: "- child", caretDelta: -2))
        #expect(L.outdent("      - c", previousLines: ["- a", "   1. b"])?.text == "   - c")
        #expect(L.outdent("    - c", previousLines: ["- a", "  - b"])?.text == "  - c")
        #expect(L.outdent("- top", previousLines: []) == nil)
        // Without a parent the item moves to the margin.
        #expect(L.outdent("  - orphan", previousLines: [])?.text == "- orphan")
    }

    @Test func renumbersTheRestOfAnOrderedList() {
        // Return after "1. a" inserted "2. ", so the old "2. b" and "3. c" move up by one.
        #expect(L.renumber(["2. b", "3. c"], after: 2, indent: "", delimiter: ".") == ["3. b", "4. c"])
        // Nested items, continuation lines and blank lines are kept; the list ends at a paragraph.
        #expect(L.renumber(["2. b", "   - nested", "   more", "", "3. c", "Paragraph", "4. other list"],
                           after: 2, indent: "", delimiter: ".")
                == ["3. b", "   - nested", "   more", "", "4. c"])
        // Only the same level and delimiter count.
        #expect(L.renumber(["1) x"], after: 2, indent: "", delimiter: ".") == nil)
        #expect(L.renumber(["   2. b", "   3. c", "2. outer"], after: 2, indent: "   ", delimiter: ".")
                == ["   3. b", "   4. c"])
        // Already in order: no edit.
        #expect(L.renumber(["3. c", "4. d"], after: 2, indent: "", delimiter: ".") == nil)
        // A bullet at the same level ends the ordered list.
        #expect(L.renumber(["- b", "2. c"], after: 1, indent: "", delimiter: ".") == nil)
    }

    @Test func fencedCodeDetection() {
        let text = "- list\n```\n- code\n```\n- after\n~~~~\n```\n- still code\n" as NSString
        func inside(_ needle: String) -> Bool {
            L.isInsideFencedCode(text, at: text.range(of: needle).location + 1)
        }
        #expect(!inside("- list"))
        #expect(inside("- code"))
        #expect(!inside("- after"))
        // A ``` line does not close a ~~~~ fence.
        #expect(inside("- still code"))
        #expect(!L.isInsideFencedCode("- a\n- b" as NSString, at: 7))
        // The opening fence line itself is not inside.
        #expect(!L.isInsideFencedCode("```swift" as NSString, at: 8))
        // A closing fence must be at least as long as the opening one.
        #expect(L.isInsideFencedCode("````\n```\n- x" as NSString, at: 11))
    }
}
