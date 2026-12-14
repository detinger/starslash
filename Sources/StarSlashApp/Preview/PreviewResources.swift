import AppKit
import StarSlashCore

/// Locates the bundled preview assets and builds the preview page.
///
/// In the built app the assets live in `StarSlash.app/Contents/Resources/Preview/`; in `swift run`
/// dev builds they are read from the source tree (`<repo>/Resources/Preview`), derived from this
/// file's path. SwiftPM resources / `Bundle.module` are deliberately not used.
enum PreviewResources {
    static let directory: URL = {
        let fm = FileManager.default
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent("Preview", isDirectory: true),
           fm.fileExists(atPath: bundled.appendingPathComponent("preview.js").path) {
            return bundled
        }
        // Debug builds run from the repository: <repo>/Sources/StarSlashApp/Preview/
        // PreviewResources.swift → <repo>/Resources/Preview. Not in a release: #filePath is the
        // source's path on the Mac that built it.
        #if DEBUG
        let repo = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return repo.appendingPathComponent("Resources/Preview", isDirectory: true)
        #else
        return Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/Preview", isDirectory: true)
        #endif
    }()

    static let template: String = {
        let url = directory.appendingPathComponent("preview.html")
        if let text = try? String(contentsOf: url, encoding: .utf8) { return text }
        // Assets missing (broken install): a page that at least says so, still under a strict CSP.
        return """
        <!DOCTYPE html><html class="{{HTML_CLASS}}"><head><meta charset="utf-8">\
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">\
        <meta name="color-scheme" content="{{COLOR_SCHEME}}">{{USER_STYLE}}</head>\
        <body><p style="font:13px -apple-system;color:gray">Preview assets not found.</p></body></html>
        """
    }()

    /// The page for one document. Content arrives later through `StarSlashPreview.update(html)`.
    static func page(userStyle: URL?, skin: AppSkin = AppTheme.skin) -> String {
        var userStyleTag = ""
        if let userStyle, let href = PreviewURL.doc(userStyle)?.absoluteString {
            userStyleTag = "<link rel=\"stylesheet\" href=\"\(attributeEscape(href))\">"
        }
        return template
            .replacingOccurrences(of: "{{HTML_CLASS}}", with: userStyle != nil ? "user-style" : skin == .native ? "theme-native" : "theme-obsidianite")
            .replacingOccurrences(of: "{{COLOR_SCHEME}}", with: userStyle != nil ? "light" : skin == .native ? "light dark" : "dark")
            .replacingOccurrences(of: "{{USER_STYLE}}", with: userStyleTag)
    }

    /// Page background behind/around the web content, matching preview.css, to avoid a flash on load.
    static func underPageColor(userStyle: URL?, skin: AppSkin = AppTheme.skin) -> NSColor {
        if userStyle != nil { return .white }
        if skin == .native { return .textBackgroundColor }  // --ss-bg of theme-native
        return NSColor(srgbRed: 0x1D / 255.0, green: 0x1B / 255.0, blue: 0x24 / 255.0, alpha: 1) // --obsi-bg
    }

    /// `theme`/`themeVariables` from an mdx style's `mermaid.json`, next to its style.css.
    static func mermaidConfig(forStyle css: URL?) -> [String: Any]? {
        guard let css else { return nil }
        let url = css.deletingLastPathComponent().appendingPathComponent("mermaid.json")
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), data.count < 256 * 1024,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        var config: [String: Any] = [:]
        if let theme = object["theme"] as? String { config["theme"] = theme }
        if let variables = object["themeVariables"] as? [String: Any] {
            config["themeVariables"] = variables.filter { $0.value is String || $0.value is NSNumber }
        }
        return config.isEmpty ? nil : config
    }

    static func attributeEscape(_ s: String) -> String {
        var out = ""
        for c in s {
            switch c {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&#39;"
            default: out.append(c)
            }
        }
        return out
    }
}

/// `starslash://asset/<path>` and `starslash://doc/<absolute path>` URLs.
enum PreviewURL {
    static let scheme = Branding.previewURLScheme
    static let assetHost = "asset"
    static let docHost = "doc"

    /// `starslash://doc/<absolute path>`; directories get a trailing slash so they work as a base URL.
    static func doc(_ fileURL: URL, isDirectory: Bool = false) -> URL? {
        var path = fileURL.standardizedFileURL.path(percentEncoded: false)
        if isDirectory, !path.hasSuffix("/") { path += "/" }
        var components = URLComponents()
        components.scheme = scheme
        components.host = docHost
        components.path = path
        return components.url
    }

    /// The local file a `starslash://doc/...` URL points at (no access check).
    static func fileURL(fromDoc url: URL) -> URL? {
        guard url.scheme?.lowercased() == scheme, url.host()?.lowercased() == docHost else { return nil }
        let path = url.path(percentEncoded: false)
        guard path.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: path)
    }
}
