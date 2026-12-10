import Foundation
import Testing
@testable import StarSlashCore

@Suite struct FrontMatterTests {
    @Test func splitsFieldsAndBody() throws {
        let text = """
        ---
        title: "Godišnje izvješće"
        author: 'Ana Horvat'
        mdx-style: corporate
        date: 2026-12-08
        tags:
          - one
          - two
        # comment: ignored
        ---
        # Body

        Text.
        """
        let (fm, body) = FrontMatter.split(text)
        let frontMatter = try #require(fm)
        #expect(frontMatter.lineCount == 10)
        #expect(frontMatter.value(for: "title") == "Godišnje izvješće")
        #expect(frontMatter.value(for: "author") == "Ana Horvat")
        #expect(frontMatter.value(for: "mdx-style") == "corporate")
        #expect(frontMatter.value(for: "date") == "2026-12-08")
        #expect(frontMatter.value(for: "tags") == "")
        #expect(frontMatter.value(for: "one") == nil)
        #expect(frontMatter.value(for: "# comment") == nil)
        #expect(frontMatter.fields.map(\.key) == ["title", "author", "mdx-style", "date", "tags"])
        #expect(frontMatter.raw.hasPrefix("title:"))
        #expect(frontMatter.raw.hasSuffix("# comment: ignored"))
        #expect(body == "# Body\n\nText.")
    }

    @Test func dotsCloseTheBlock() throws {
        let (fm, body) = FrontMatter.split("---\na: 1\n...\nrest")
        #expect(fm?.value(for: "a") == "1")
        #expect(fm?.lineCount == 3)
        #expect(body == "rest")
    }

    @Test func marpDecksAreRecognised() {
        func isMarp(_ text: String) -> Bool { FrontMatter.split(text).0?.isMarp ?? false }
        #expect(isMarp("---\nmarp: true\ntheme: gaia\n---\n\n# Slide\n"))
        #expect(isMarp("---\nmarp: True\n---\n"))
        #expect(isMarp("---\nmarp: \"true\"\n---\n"))
        #expect(!isMarp("---\nmarp: false\n---\n"))
        #expect(!isMarp("---\ntitle: Notes\n---\n"))
        #expect(!isMarp("# Notes\n\nmarp: true\n"))
    }

    @Test func noFrontMatter() {
        for text in ["# Title\n---\n", "", "text\n---\na: b\n---\n", " ---\na: b\n---\n"] {
            let (fm, body) = FrontMatter.split(text)
            #expect(fm == nil, "\(text.debugDescription)")
            #expect(body == text[...])
        }
    }

    @Test func unterminatedBlockIsNotFrontMatter() {
        let text = "---\ntitle: x\n\nno closing delimiter"
        let (fm, body) = FrontMatter.split(text)
        #expect(fm == nil)
        #expect(body == text[...])
    }

    @Test func openingRuleFollowedByBlankLineIsAThematicBreak() {
        // Pandoc: "The opening line must not be followed by a blank line."
        let text = "---\n\nSome text\n\n---\n\nMore"
        let (fm, body) = FrontMatter.split(text)
        #expect(fm == nil)
        #expect(body == text[...])
    }

    @Test func fourDashesAreNotADelimiter() {
        let (fm, _) = FrontMatter.split("----\na: b\n----\n")
        #expect(fm == nil)
    }

    @Test func emptyFrontMatterAndClosingAtEndOfFile() throws {
        let (fm, body) = FrontMatter.split("---\n---")
        let frontMatter = try #require(fm)
        #expect(frontMatter.fields.isEmpty)
        #expect(frontMatter.lineCount == 2)
        #expect(body.isEmpty)
    }

    @Test func multibyteAndEmojiDoNotShiftTheBody() throws {
        let text = "---\ntitle: Čćžšđ 🚀👩‍💻\n---\nTijelo 🇭🇷"
        let (fm, body) = FrontMatter.split(text)
        #expect(fm?.value(for: "title") == "Čćžšđ 🚀👩‍💻")
        #expect(body == "Tijelo 🇭🇷")
    }

    @Test func trailingWhitespaceOnDelimiters() {
        let (fm, body) = FrontMatter.split("--- \na: b\n---  \nbody")
        #expect(fm?.value(for: "a") == "b")
        #expect(body == "body")
    }
}
