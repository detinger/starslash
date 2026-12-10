import CryptoKit
import Foundation

/// File ▸ Export Slides as HTML… for a `marp: true` note (ADR 0009): one self-contained page for
/// a browser, made from the deck as the app's marp-core renders it. Slides are shown one at a
/// time, fitted to the window. The page has two scripts, marp-core's own browser runtime (fitted
/// headings, code scaled to fit, Safari's scaling fix) and a small viewer (keys, swipe, full
/// screen, the slide number in the address), and its Content-Security-Policy admits those two
/// by hash and nothing from the network, as in the preview: local images and fonts are embedded
/// as data URLs. Speaker notes (comments) are left out.
public struct SlideDeckHTML: Sendable, Equatable {
    /// The slides' markup as marp-core renders it (`<div class="marpit">…`), without scripts;
    /// local files appear as placeholders (`files`).
    public var slides: String
    /// The deck's CSS: marp-core's (with an `@page` rule of the slide's size), the theme's and
    /// the deck's own `<style>`.
    public var css: String
    /// marp-core's browser runtime.
    public var runtime: String

    public init(slides: String, css: String, runtime: String) {
        self.slides = slides
        self.css = css
        self.runtime = runtime
    }

    /// The viewer's script and stylesheet (`Resources/Preview/slides-viewer.*`).
    public struct Viewer: Sendable, Equatable {
        public var script: String
        public var css: String

        public init(script: String, css: String) {
            self.script = script
            self.css = css
        }
    }

    /// The page. `files` maps each placeholder in `slides` and `css` to what replaces it: a data
    /// URL, or the original reference when the file could not be embedded. `title` is shown in
    /// the browser's tab; `language`, a BCP 47 tag from the front matter, is used only when it
    /// looks like one.
    public func document(title: String, language: String?, viewer: Viewer, files: [String: String]) -> String {
        var slides = slides, css = css
        // Longest placeholders first, so none is replaced inside a longer one.
        for (placeholder, replacement) in files.sorted(by: { $0.key.count > $1.key.count }) where !placeholder.isEmpty {
            slides = slides.replacingOccurrences(of: placeholder, with: replacement)
            css = css.replacingOccurrences(of: placeholder, with: replacement)
        }
        let runtime = Self.scriptText(runtime), viewerScript = Self.scriptText(viewer.script)
        let scripts = [runtime, viewerScript].filter { !$0.isEmpty }
        let policy = [
            "default-src 'none'",
            "script-src " + (scripts.isEmpty ? "'none'" : scripts.map { "'\(Self.hash($0))'" }.joined(separator: " ")),
            "style-src 'unsafe-inline'",
            "img-src data:",
            "font-src data:",
            "base-uri 'none'",
            "form-action 'none'",
        ].joined(separator: "; ")
        let lang = language.flatMap(Self.languageTag).map { " lang=\"\($0)\"" } ?? ""
        var html = """
            <!DOCTYPE html>
            <html\(lang)>
            <head>
            <meta charset="utf-8">
            <meta name="viewport" content="width=device-width, initial-scale=1">
            <meta http-equiv="Content-Security-Policy" content="\(policy)">
            <meta name="generator" content="\(Self.escape(Branding.productName))">
            <title>\(Self.escape(title))</title>
            <style>\n\(Self.styleText(css))\n</style>
            <style>\n\(Self.styleText(viewer.css))\n</style>
            </head>
            <body>
            \(slides)

            """
        for script in scripts { html += "<script>\(script)</script>\n" }
        html += "</body>\n</html>\n"
        return html
    }

    /// The CSP source for an inline script: the base64 SHA-256 of its text, as the browser hashes it (UTF-8).
    static func hash(_ script: String) -> String {
        "sha256-" + Data(SHA256.hash(data: Data(script.utf8))).base64EncodedString()
    }

    /// Text that cannot end its `<script>` element early: `</script` and `<!--` are written
    /// with a backslash, which a JavaScript string, regular expression or comment reads the same.
    static func scriptText(_ text: String) -> String {
        text.replacingOccurrences(of: "</script", with: "<\\/script", options: .caseInsensitive)
            .replacingOccurrences(of: "<!--", with: "<\\!--")
    }

    /// The same for a `<style>` element: `</style` cannot end it (a CSS escape reads `\/` as `/`).
    static func styleText(_ text: String) -> String {
        text.replacingOccurrences(of: "</style", with: "<\\/style", options: .caseInsensitive)
    }

    static func escape(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        for character in text {
            switch character {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            default: out.append(character)
            }
        }
        return out
    }

    /// `hr`, `en-US`, `zh-Hant-TW`: letters, digits and hyphens, starting with a letter.
    static func languageTag(_ value: String) -> String? {
        let tag = value.trimmingCharacters(in: .whitespaces)
        guard (1...35).contains(tag.count), tag.first?.isASCII == true, tag.first?.isLetter == true,
              tag.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else { return nil }
        return tag
    }

    /// A data URL for a file's bytes, or nil for a type a page cannot use as an image or font.
    public static func dataURL(_ data: Data, pathExtension: String) -> String? {
        guard let type = mediaTypes[pathExtension.lowercased()] else { return nil }
        return "data:\(type);base64," + data.base64EncodedString()
    }

    /// What a slide may embed: images and fonts (as in the preview's documentExtensions, less CSS).
    static let mediaTypes: [String: String] = [
        "png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif",
        "webp": "image/webp", "avif": "image/avif", "svg": "image/svg+xml", "bmp": "image/bmp",
        "ico": "image/x-icon", "tif": "image/tiff", "tiff": "image/tiff", "heic": "image/heic",
        "woff": "font/woff", "woff2": "font/woff2", "ttf": "font/ttf", "otf": "font/otf",
    ]
}
