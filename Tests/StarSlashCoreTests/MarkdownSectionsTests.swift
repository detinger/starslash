import Foundation
import Testing
@testable import StarSlashCore

@Suite struct MarkdownSectionsTests {
    typealias S = MarkdownSections

    func move(_ text: String, at marker: String, down: Bool) -> (String, NSRange)? {
        let ns = text as NSString
        let location = ns.range(of: marker).location
        guard let edit = S.move(in: ns, at: location, down: down, selection: NSRange(location: location, length: 0)) else { return nil }
        return (ns.replacingCharacters(in: edit.range, with: edit.replacement), edit.selection)
    }

    let doc = """
    ---
    title: x
    # not a heading
    ---
    Intro.

    # A

    a text

    ## A1

    a1 text

    ## A2

    a2 text
    ```
    # code, not a heading
    ```

    # B

    b text
    """

    @Test func headings() {
        let headings = S.headings(in: doc as NSString)
        #expect(headings.map(\.level) == [1, 2, 2, 1])
    }

    @Test func moveDownSwapsWithTheNextSibling() throws {
        let (result, selection) = try #require(move(doc, at: "a text", down: true))
        #expect(result.hasSuffix("""
        Intro.

        # B

        b text

        # A

        a text

        ## A1

        a1 text

        ## A2

        a2 text
        ```
        # code, not a heading
        ```
        """))
        // The caret stays on "a text"; the document still ends without a newline.
        #expect((result as NSString).substring(with: NSRange(location: selection.location, length: 6)) == "a text")
    }

    @Test func moveUpWithinTheParent() throws {
        let (result, selection) = try #require(move(doc, at: "a2 text", down: false))
        #expect(result.contains("# A\n\na text\n\n## A2\n\na2 text\n```\n# code, not a heading\n```\n\n## A1\n\na1 text\n\n# B"))
        #expect((result as NSString).substring(with: NSRange(location: selection.location, length: 7)) == "a2 text")
    }

    @Test func noSibling() {
        #expect(move(doc, at: "a1 text", down: false) == nil)   // first under # A
        #expect(move(doc, at: "a2 text", down: true) == nil)    // last under # A
        #expect(move(doc, at: "b text", down: true) == nil)     // last of all
        #expect(move(doc, at: "Intro", down: true) == nil)      // before any heading
    }

    @Test func movesBackAndForth() throws {
        let (down, selection) = try #require(move(doc, at: "a text", down: true))
        let edit = try #require(S.move(in: down as NSString, at: selection.location, down: false, selection: selection))
        #expect((down as NSString).replacingCharacters(in: edit.range, with: edit.replacement) == doc)
    }
}
