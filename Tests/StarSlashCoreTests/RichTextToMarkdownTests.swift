import Foundation
import Testing
@testable import StarSlashCore

@Suite struct RichTextToMarkdownTests {
    static let hasPandoc = ExecutableLocator.find("pandoc") != nil

    @Test func argumentsDropRawHTMLAndKeepTypography() {
        let args = RichTextToMarkdown.arguments(for: .html(Data()))
        #expect(args.first == "--from=html")
        #expect(args.contains("--wrap=none"))
        let writer = RichTextToMarkdown.writer
        #expect(writer.contains("-raw_html") && writer.contains("-smart") && writer.contains("-simple_tables"))
        // Nothing that would fetch resources.
        #expect(!args.contains { $0.contains("embed") || $0.contains("extract-media") })
    }

    @Test(.enabled(if: hasPandoc)) func convertsHTMLFromABrowser() async throws {
        let html = """
        <meta charset="utf-8"><h2 id="x" class="t">Uvod</h2><p style="color:red">Rekao je „dobro” – <strong>važno</strong> \
        i <a href="https://pandoc.org">poveznica</a>.</p><ul><li>prva</li><li>druga</li></ul>\
        <table><tr><th>Ime</th><th>Broj</th></tr><tr><td>Ana</td><td>1</td></tr></table>\
        <script>alert(1)</script><div class="x"><span class="y">span</span></div>
        """
        let markdown = try await RichTextToMarkdown.convert(.html(Data(html.utf8)))
        #expect(markdown == """
        ## Uvod

        Rekao je „dobro” – **važno** i [poveznica](https://pandoc.org).

        - prva
        - druga

        | Ime | Broj |
        |-----|------|
        | Ana | 1    |

        span
        """)
    }

    @Test(.enabled(if: hasPandoc)) func convertsRTF() async throws {
        let rtf = #"{\rtf1\ansi{\fonttbl\f0 Helvetica;}\f0\b Bold\b0  and \i italic\i0 .\par \u268?akovec.\par}"#
        let markdown = try await RichTextToMarkdown.convert(.rtf(Data(rtf.utf8)))
        #expect(markdown == "**Bold** and *italic*.\n\nČakovec.")
    }

    @Test func tidyTrimsTheEnds() {
        #expect(RichTextToMarkdown.tidy("\nText\n\n") == "Text")
    }
}
