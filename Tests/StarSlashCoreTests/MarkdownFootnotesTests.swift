import Foundation
import Testing
@testable import StarSlashCore

@Suite struct MarkdownFootnotesTests {
    typealias F = MarkdownFootnotes

    func apply(_ edit: MarkdownFormatting.Edit, to text: String) -> String {
        (text as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
    }

    @Test func markers() {
        let text = """
        ---
        note: "[^9]"
        ---
        Text[^1] and[^note]. Not a definition: [^1]: here.
        ```
        [^7]
        ```
        [^1]: The first.
           [^note]: Indented definition.
        """ as NSString
        let markers = F.markers(in: text)
        #expect(markers.map(\.label) == ["1", "note", "1", "1", "note"])
        #expect(markers.map(\.isDefinition) == [false, false, false, true, true])
        #expect(text.substring(with: markers[0].range) == "[^1]")
        #expect(F.nextLabel(in: text) == "2")
        #expect(F.nextLabel(in: "No notes." as NSString) == "1")
    }

    /// Pandoc reads these as literal text.
    @Test func literalTextHasNoMarkers() {
        let text = """
        Text `[^2]` and <!-- [^3] --> and $x[^4]$ and <span title="[^5]">s</span>[^6].
        <!--
        [^7]
        -->
        $$
        [^8]
        $$
        [^6]: The note.
        """ as NSString
        #expect(F.markers(in: text).map(\.label) == ["6", "6"])
    }

    /// $$ in two code blocks is not math around the note: the next label is not 1 again.
    @Test func dollarsInCodeDoNotHideNotes() {
        let text = "```sh\necho $$\n```\n\nText[^1].\n\n[^1]: first note\n\n```sh\nkill $$\n```\n\nMore" as NSString
        #expect(F.markers(in: text).map(\.label) == ["1", "1"])
        #expect(F.nextLabel(in: text) == "2")
        #expect(F.markers(in: "`$x` [^2] `$y`\n\n[^2]: n" as NSString).map(\.label) == ["2", "2"])
        // $$ in code spans opens no display math either.
        let spans = "Intro.[^1] Use `$$`.[^2] Then `$$`.\n\n[^1]: Write `$$`.\n[^2]: And `$$`." as NSString
        #expect(F.nextLabel(in: spans) == "3")
    }

    /// Indented code, in list items and quotes too, is code to Pandoc.
    @Test func indentedCodeHasNoMarkers() {
        let text = "Text[^1].\n\n    code[^2]\n\n- item\n\n      code[^3]\n\n> q\n>\n>     code[^4]\n\n- item\n\n    more[^5]\n\n[^1]: n\n[^5]: m" as NSString
        #expect(F.markers(in: text).map(\.label) == ["1", "5", "1", "5"])
    }

    @Test func insertAfterTheParagraph() throws {
        let text = "First line of\nthe paragraph.[^3]\n\nNext paragraph."
        // Caret after "First".
        let edit = try #require(F.insert(in: text as NSString, selection: NSRange(location: 5, length: 0)))
        let result = apply(edit, to: text)
        #expect(result == "First[^4] line of\nthe paragraph.[^3]\n\n[^4]: \n\nNext paragraph.")
        #expect(edit.selection == NSRange(location: (result as NSString).range(of: "[^4]: ").upperBound, length: 0))
    }

    @Test func insertAfterASelectionAtTheEnd() throws {
        let text = "Čakavski tekst"
        let edit = try #require(F.insert(in: text as NSString, selection: NSRange(location: 0, length: 8)))
        let result = apply(edit, to: text)
        #expect(result == "Čakavski[^1] tekst\n\n[^1]: ")
        #expect(edit.selection.location == (result as NSString).length)
    }

    @Test func insertOnABlankLine() throws {
        let text = "A\n\n\nB"
        let edit = try #require(F.insert(in: text as NSString, selection: NSRange(location: 2, length: 0)))
        #expect(apply(edit, to: text) == "A\n[^1]\n\n[^1]: \n\nB")
    }

    @Test func noInsertInCodeOrFrontMatter() {
        let text = "---\ntitle: x\n---\n```\ncode\n```\n" as NSString
        #expect(F.insert(in: text, selection: NSRange(location: 6, length: 0)) == nil)
        #expect(F.insert(in: text, selection: NSRange(location: text.range(of: "code").location, length: 0)) == nil)
        // Nor in indented code.
        let indented = "Text\n\n- item\n\n      code\n" as NSString
        #expect(F.insert(in: indented, selection: NSRange(location: indented.range(of: "code").location + 2, length: 0)) == nil)
        #expect(F.insert(in: indented, selection: NSRange(location: 2, length: 0)) != nil)
    }

    @Test func insertBeforeCodeAfterTheParagraph() throws {
        let text = "Para\n```swift\nlet a = 1\n\nlet b = 2\n```\n"
        let edit = try #require(F.insert(in: text as NSString, selection: NSRange(location: 4, length: 0)))
        let result = apply(edit, to: text)
        #expect(result == "Para[^1]\n\n[^1]: \n\n```swift\nlet a = 1\n\nlet b = 2\n```\n")
        #expect((result as NSString).substring(to: edit.selection.location).hasSuffix("[^1]: "))
        // Not on the fence lines either.
        let fence = (text as NSString).range(of: "```swift")
        #expect(F.insert(in: text as NSString, selection: NSRange(location: NSMaxRange(fence), length: 0)) == nil)
        #expect(F.insert(in: "x\n```\ncode\n```" as NSString, selection: NSRange(location: 14, length: 0)) == nil)
    }

    @Test func hugeLabelsDoNotOverflow() {
        #expect(F.nextLabel(in: "A[^9223372036854775807] B[^2]" as NSString) == "3")
    }

    @Test func counterpart() {
        let text = "See[^a] and[^a].\n\n[^a]: Note." as NSString
        let definition = text.range(of: "[^a]:").location
        // Reference → definition; definition → first reference.
        #expect(F.counterpart(at: 4, in: text) == NSRange(location: definition, length: 4))
        #expect(F.counterpart(at: definition + 1, in: text) == NSRange(location: 3, length: 4))
        #expect(F.counterpart(at: 0, in: text) == nil)
        #expect(F.counterpart(at: 4, in: "Dangling[^x]" as NSString) == nil)
    }
}
