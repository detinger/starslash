import Foundation
import Testing
@testable import StarSlashCore

@Suite struct PandocCheckTests {
    static let hasPandoc = ExecutableLocator.find("pandoc") != nil

    @Test func argumentsStayOffline() {
        let args = PandocCheck.arguments(style: nil, library: nil)
        #expect(args.contains("--from=markdown") && args.contains("--math-method=katex"))
        #expect(!args.contains { $0.contains("embed-resources") || $0.contains("standalone") || $0.contains("http") })
    }

    /// Pandoc-only syntax renders, and math and diagrams use the markup the preview page renders.
    @Test(.enabled(if: hasPandoc)) func rendersPandocSyntaxForThePreviewPage() async throws {
        let dir = try TemporaryDirectory()
        let source = dir.url.appendingPathComponent("Bilješka.md")
        let text = """
        ---
        title: Probe
        ---
        Text with a note[^n] and $a^2$.

        [^n]: The note.

        ::: callout
        Inside a div.
        :::

        ```mermaid
        graph TD; A-->B
        ```
        """
        let output = try await PandocCheck.render(text, sourceURL: source, library: nil)
        #expect(output.html.contains("footnote-ref"))
        #expect(output.html.contains(#"<div class="callout">"#))
        #expect(output.html.contains(#"<span class="math inline">a^2</span>"#))
        #expect(output.html.contains(#"<pre class="mermaid">"#))
        #expect(!output.html.contains("<html"))  // a fragment for the preview page
    }
}
