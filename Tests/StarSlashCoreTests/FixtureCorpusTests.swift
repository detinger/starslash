import Foundation
import Testing
@testable import StarSlashCore

/// Invariants checked against the real fixture corpus in `Fixtures/` (see Fixtures/README.md).
@Suite struct FixtureCorpusTests {
    static let standardURL = TestEnvironment.fixturesDirectory.appendingPathComponent("standard.md")

    private func standard() throws -> (data: Data, text: String) {
        let data = try Data(contentsOf: Self.standardURL)
        return (data, try TextFileCodec.decode(data).text)
    }

    /// All `data-line` values in document order.
    private func dataLines(_ html: String) -> [Int] {
        html.components(separatedBy: "data-line=\"").dropFirst().compactMap { Int($0.prefix { $0.isNumber }) }
    }

    /// `data-line` values of elements whose opening tag starts with `prefix`.
    private func dataLines(_ html: String, tag prefix: String) -> [Int] {
        var result: [Int] = []
        var searchFrom = html.startIndex
        while let match = html.range(of: prefix, range: searchFrom..<html.endIndex) {
            let tagEnd = html[match.lowerBound...].firstIndex(of: ">") ?? html.endIndex
            let tag = html[match.lowerBound..<tagEnd]
            if let r = tag.range(of: "data-line=\""), let n = Int(tag[r.upperBound...].prefix { $0.isNumber }) {
                result.append(n)
            }
            searchFrom = match.upperBound
        }
        return result
    }

    @Test func standardFixtureRoundTripsThroughCodec() throws {
        let (data, text) = try standard()
        let decoded = try TextFileCodec.decode(data)
        #expect(decoded.format == .default)
        #expect(try TextFileCodec.encode(text, format: decoded.format) == data)
    }

    @Test func standardFixtureFrontMatter() throws {
        let rendered = MarkdownPreviewRenderer.render(try standard().text)
        let fm = try #require(rendered.frontMatter)
        #expect(fm.value(for: "mdx-style") == "corporate")
        #expect(fm.value(for: "author") == "Ana Horvat")
        #expect(fm.value(for: "title")?.hasPrefix("Godišnje izvješće") == true)
        #expect(fm.value(for: "lang") == "hr-HR")
    }

    @Test func standardFixtureDataLinesPointAtTheRightSourceLines() throws {
        let text = try standard().text
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        let html = MarkdownPreviewRenderer.render(text).html
        func line(_ n: Int) -> Substring { n >= 1 && n <= lines.count ? lines[n - 1] : "" }

        let all = dataLines(html)
        #expect(all.count > 40)
        #expect(all == all.sorted(), "data-line values must follow document order")
        for n in all {
            #expect(!line(n).trimmingCharacters(in: .whitespaces).isEmpty, "data-line \(n) points at a blank line")
        }
        for level in 1...6 {
            for n in dataLines(html, tag: "<h\(level) ") { #expect(line(n).hasPrefix("#"), "heading at \(n): \(line(n))") }
        }
        for n in dataLines(html, tag: "<hr") { #expect(line(n) == "---") }
        #expect(dataLines(html, tag: "<table class=\"front-matter\"") == [1])
        let tables = dataLines(html, tag: "<table data-line")
        #expect(tables.count == 2)
        for n in tables { #expect(line(n).hasPrefix("|"), "table at \(n)") }
        for n in dataLines(html, tag: "<pre class=\"mermaid\"") { #expect(line(n) == "```mermaid") }
        for n in dataLines(html, tag: "<blockquote") { #expect(line(n).hasPrefix(">")) }
        // Paragraph right after the multi-line display math.
        let after = try #require(lines.firstIndex { $0.hasPrefix("Paragraph immediately after display math") })
        #expect(dataLines(html, tag: "<p").contains(after + 1))
    }

    @Test func standardFixtureOutline() throws {
        let text = try standard().text
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        let rendered = MarkdownPreviewRenderer.render(text)
        let anchors = rendered.outline.map(\.anchor)
        #expect(anchors.first == "uvod-introduction")
        #expect(anchors.contains("uvod-introduction-1"))
        #expect(anchors.contains("formula-u-naslovu-x2"))
        #expect(anchors.contains("popis-zadataka-task-list"))
        #expect(Set(anchors).count == anchors.count)
        for item in rendered.outline {
            #expect(lines[item.line - 1].hasPrefix(String(repeating: "#", count: item.level) + " "), "\(item)")
        }
        #expect(rendered.statistics.headings == rendered.outline.count)
        #expect(rendered.statistics.words > 300)
    }

    @Test func standardFixtureContent() throws {
        let html = MarkdownPreviewRenderer.render(try standard().text).html
        #expect(!html.unicodeScalars.contains("\u{E000}"))
        #expect(!html.contains("<script>"))
        #expect(html.contains("&lt;script&gt;alert(1)&lt;/script&gt;"))
        #expect(html.contains("<pre class=\"mermaid\""))
        #expect(html.contains("<ul class=\"task-list\""))
        #expect(html.contains("<span class=\"math inline\">a_1 + b_1 = c_1</span>"))
        #expect(html.contains("<span class=\"math display\">E = mc^2</span>"))
        #expect(html.components(separatedBy: "class=\"math inline\"").count - 1 == 4)
        #expect(html.components(separatedBy: "class=\"math display\"").count - 1 == 2)
        #expect(html.contains("the book costs $5 and the pen $6"))
        #expect(html.contains("for f in &quot;$HOME&quot;/Dokumenti/*.md"))
        #expect(html.contains("<code>price=$5; total=$a+$b</code>"))
        #expect(html.contains("x=$a; y=$b"))
        #expect(html.contains("<th style=\"text-align:right\">Prihod (EUR)</th>"))
        #expect(html.contains("<a href=\"#uvod-introduction\">"))
        #expect(html.contains("🚀 🇭🇷 👩‍💻"))
    }

    @Test func standardFixtureImagesExist() throws {
        let html = MarkdownPreviewRenderer.render(try standard().text).html
        let sources = html.components(separatedBy: "<img src=\"").dropFirst().map { String($0.prefix { $0 != "\"" }) }
        #expect(sources == ["images/diagram.svg", "images/sahovnica.png"])
        for source in sources {
            let url = TestEnvironment.fixturesDirectory.appendingPathComponent(source)
            #expect(FileManager.default.fileExists(atPath: url.path), "\(source) missing")
        }
    }

    /// ~1 MB document assembled from the standard body. Checks correctness at scale and prints timing
    /// (performance budgets are measured in Release builds, PLAN.md §10, not asserted here).
    @Test(.timeLimit(.minutes(2))) func largeDocumentRenders() throws {
        let text = try standard().text
        let (fm, body) = FrontMatter.split(text)
        #expect(fm != nil)
        var large = "---\n\(fm!.raw)\n---\n"
        var part = 0
        while large.utf8.count < 1_000_000 {
            part += 1
            large += "\n# Dio \(part) / Part \(part)\n\n" + body
        }
        let clock = ContinuousClock()
        var rendered: RenderedPreview?
        let elapsed = clock.measure { rendered = MarkdownPreviewRenderer.render(large) }
        let result = try #require(rendered)
        print("render \(large.utf8.count / 1024) KB: \(elapsed) (debug build), \(result.outline.count) headings")
        #expect(result.outline.filter { $0.level == 1 && $0.title.hasPrefix("Dio ") }.count == part)
        #expect(!result.html.unicodeScalars.contains("\u{E000}"))
        let lines = dataLines(result.html)
        #expect(lines == lines.sorted())
        let largeLines = large.split(separator: "\n", omittingEmptySubsequences: false)
        #expect(result.outline.allSatisfy { largeLines[$0.line - 1].hasPrefix("#") })
    }
}
