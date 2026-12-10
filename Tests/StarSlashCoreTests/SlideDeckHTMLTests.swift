import CryptoKit
import Foundation
import Testing
@testable import StarSlashCore

@Suite struct SlideDeckHTMLTests {
    private let viewer = SlideDeckHTML.Viewer(script: "console.log('viewer');", css: ".ss-bar { color: red; }")

    /// The text of each `<script>` element in the body, as a browser would hash it (the head has
    /// none: text in a `<style>` is not markup).
    private func scripts(in html: String) -> [String] {
        var found: [String] = []
        var rest = html[(html.range(of: "<body>")?.upperBound ?? html.endIndex)...]
        while let open = rest.range(of: "<script>") {
            guard let close = rest.range(of: "</script>", range: open.upperBound..<rest.endIndex) else { break }
            found.append(String(rest[open.upperBound..<close.lowerBound]))
            rest = rest[close.upperBound...]
        }
        return found
    }

    private func policy(in html: String) -> String? {
        guard let start = html.range(of: "http-equiv=\"Content-Security-Policy\" content=\""),
              let end = html.range(of: "\"", range: start.upperBound..<html.endIndex) else { return nil }
        return String(html[start.upperBound..<end.lowerBound])
    }

    @Test func scriptsAreAdmittedByHashAndNothingLoadsFromTheNetwork() throws {
        let deck = SlideDeckHTML(slides: "<div class=\"marpit\"><svg data-marpit-svg></svg></div>", css: "section{}",
                                 runtime: "!function(){window.marp=1}();")
        let html = deck.document(title: "Deck", language: nil, viewer: viewer, files: [:])
        let found = scripts(in: html)
        #expect(found == ["!function(){window.marp=1}();", "console.log('viewer');"])
        let csp = try #require(policy(in: html))
        for script in found {
            let hash = Data(SHA256.hash(data: Data(script.utf8))).base64EncodedString()
            #expect(csp.contains("'sha256-\(hash)'"))
        }
        #expect(csp.hasPrefix("default-src 'none'; "))
        #expect(csp.contains("img-src data:;") && csp.contains("font-src data:;"))
        #expect(!csp.contains("http") && !csp.contains("unsafe-eval") && !csp.contains("script-src 'unsafe-inline'"))
        #expect(html.hasPrefix("<!DOCTYPE html>\n<html>\n"))
        // The slides come before the scripts, which run once they are in the page.
        let slides = try #require(html.range(of: "<div class=\"marpit\">"))
        let firstScript = try #require(html.range(of: "<script>"))
        #expect(slides.lowerBound < firstScript.lowerBound)
    }

    @Test func noTextEndsItsElementEarly() throws {
        let deck = SlideDeckHTML(slides: "<div class=\"marpit\"></div>",
                                 css: "section::after { content: \"</style><script>alert(1)</script>\"; }",
                                 runtime: "var s = \"</SCRIPT><script>alert(2)\"; var c = '<!--';")
        let html = deck.document(title: "</title><script>alert(3)</script>", language: "\"><script>alert(4)</script>",
                                 viewer: viewer, files: [:])
        // Only the two scripts the page means to have, each hashed as written.
        let found = scripts(in: html)
        #expect(found.count == 2)
        #expect(found[0] == "var s = \"<\\/script><script>alert(2)\"; var c = '<\\!--';")
        let csp = try #require(policy(in: html))
        let hash = Data(SHA256.hash(data: Data(found[0].utf8))).base64EncodedString()
        #expect(csp.contains(hash))
        #expect(html.contains("content: \"<\\/style><script>alert(1)</script>\""))
        #expect(html.components(separatedBy: "</style>").count == 3)  // the deck's and the viewer's
        #expect(html.contains("<title>&lt;/title&gt;&lt;script&gt;alert(3)&lt;/script&gt;</title>"))
        #expect(html.hasPrefix("<!DOCTYPE html>\n<html>\n"))  // a language that is no tag is left out
    }

    @Test func languageTags() {
        #expect(SlideDeckHTML.languageTag("hr") == "hr")
        #expect(SlideDeckHTML.languageTag(" en-US ") == "en-US")
        #expect(SlideDeckHTML.languageTag("zh-Hant-TW") == "zh-Hant-TW")
        #expect(SlideDeckHTML.languageTag("") == nil)
        #expect(SlideDeckHTML.languageTag("1en") == nil)
        #expect(SlideDeckHTML.languageTag("en US") == nil)
        #expect(SlideDeckHTML.languageTag("hrv\"") == nil)
        #expect(SlideDeckHTML.languageTag("čh") == nil)
        let html = SlideDeckHTML(slides: "", css: "", runtime: "").document(title: "T", language: "hr", viewer: viewer, files: [:])
        #expect(html.hasPrefix("<!DOCTYPE html>\n<html lang=\"hr\">\n"))
    }

    @Test func placeholdersAreReplacedEverywhere() {
        let prefix = "starslash-embed-0f-"
        var slides = ""
        for index in 0...11 { slides += "<img src=\"\(prefix)\(index).\">" }
        slides += "<figure style=\"background-image:url(&quot;\(prefix)1.&quot;);\"></figure>"
        var files: [String: String] = [:]
        for index in 0...11 { files["\(prefix)\(index)."] = "data:image/png;base64,F\(index)" }
        let deck = SlideDeckHTML(slides: slides, css: "@font-face { src: url(\"\(prefix)10.\"); }", runtime: "")
        let html = deck.document(title: "T", language: nil, viewer: viewer, files: files)
        #expect(!html.contains(prefix))
        #expect(html.contains("<img src=\"data:image/png;base64,F1\"><img src=\"data:image/png;base64,F2\">"))
        #expect(html.contains("<img src=\"data:image/png;base64,F10\"><img src=\"data:image/png;base64,F11\">"))
        #expect(html.contains("url(&quot;data:image/png;base64,F1&quot;)"))
        #expect(html.contains("src: url(\"data:image/png;base64,F10\")"))
        // A deck without its runtime (an old marp-core) still gets the viewer.
        #expect(scripts(in: html) == ["console.log('viewer');"])
    }

    @Test func onlyImagesAndFontsAreEmbedded() {
        let bytes = Data([0x89, 0x50, 0x4E, 0x47])
        #expect(SlideDeckHTML.dataURL(bytes, pathExtension: "PNG") == "data:image/png;base64,iVBORw==")
        #expect(SlideDeckHTML.dataURL(bytes, pathExtension: "svg")?.hasPrefix("data:image/svg+xml;base64,") == true)
        #expect(SlideDeckHTML.dataURL(bytes, pathExtension: "woff2")?.hasPrefix("data:font/woff2;base64,") == true)
        #expect(SlideDeckHTML.dataURL(bytes, pathExtension: "css") == nil)
        #expect(SlideDeckHTML.dataURL(bytes, pathExtension: "html") == nil)
        #expect(SlideDeckHTML.dataURL(bytes, pathExtension: "") == nil)
    }

    /// The viewer the app embeds is in the preview resources (not in vendor, which is generated).
    @Test func viewerFilesShipWithThePreview() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Resources/Preview")
        let script = try String(contentsOf: folder.appendingPathComponent("slides-viewer.js"), encoding: .utf8)
        let css = try String(contentsOf: folder.appendingPathComponent("slides-viewer.css"), encoding: .utf8)
        #expect(script.contains("div.marpit > svg[data-marpit-svg]") && css.contains(".ss-current"))
        // The page's CSP admits nothing but its own two scripts: the viewer fetches nothing.
        for word in ["fetch(", "XMLHttpRequest", "import(", "eval(", "http:", "https:"] {
            #expect(!script.contains(word), "\(word)")
        }
    }
}
