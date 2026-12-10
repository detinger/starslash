import AppKit
import StarSlashCore
import WebKit

/// The Preview Style cards' pictures: a short sample rendered in the preview page with each style,
/// unshown, and what the page computed for it (`StyleLook`: colours for the swatches, fonts).
/// The page is the preview's, with the same CSP and scheme handler, limited to the style's own
/// folder. The picture is WebKit's PDF of the sample's top, so it stays sharp at any size.
///
/// One web view renders the styles one after another; a picture is made again when its style.css
/// changes on disk, or, for the default look, when the skin or the system appearance changes.
@MainActor @Observable
final class StyleThumbnails {
    static let shared = StyleThumbnails()

    struct Entry {
        var image: NSImage
        /// What the page computed (colours, fonts); nil for a deck theme's slide (`DeckThumbnails`).
        var look: StyleLook?
    }

    /// A style's CSS, or the app's own look (`nil`) as the preview shows it without a style.
    struct Request: Equatable {
        var css: URL?
        /// What `entries` keeps the picture under: the CSS file's path, `""` for the app's look.
        var key: String { css?.standardizedFileURL.path ?? "" }
    }

    /// By `Request.key`.
    private(set) var entries: [String: Entry] = [:]

    /// The sample's size in CSS pixels: about a column's width, cut at 16:10.
    static let pageSize = CGSize(width: 480, height: 300)

    /// What each picture was made from (`version(of:)`).
    @ObservationIgnored private var versions: [String: String] = [:]
    @ObservationIgnored private var queue: [Request] = []
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var renderer: Renderer?

    /// Makes the pictures that are missing or out of date; the others stay as they are.
    func request(_ requests: [Request]) {
        for request in requests where versions[request.key] != Self.version(of: request) && !queue.contains(request) {
            queue.append(request)
        }
        guard worker == nil, !queue.isEmpty else { return }
        worker = Task { [weak self] in
            await self?.work()
        }
    }

    private func work() async {
        let renderer = renderer ?? Renderer()
        self.renderer = renderer
        while !queue.isEmpty {
            let request = queue.removeFirst()
            let version = Self.version(of: request)
            if let entry = await renderer.render(css: request.css, skin: AppTheme.skin) {
                entries[request.key] = entry
            }
            // A style that cannot be rendered is not tried again until it changes.
            versions[request.key] = version
        }
        worker = nil
        // The page's web content process is let go between batches.
        self.renderer = nil
    }

    /// What a picture depends on: the style file and when it last changed; for the default look,
    /// the skin and, in the macOS skin, light or dark.
    private static func version(of request: Request) -> String {
        guard let css = request.css else {
            guard AppTheme.skin == .native else { return AppTheme.skin.rawValue }
            let dark = NSApplication.shared.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return "native-" + (dark ? "dark" : "light")
        }
        let modified = (try? css.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        return css.path + "|" + String(modified?.timeIntervalSinceReferenceDate ?? 0)
    }
}

/// The unshown page that renders the sample.
@MainActor
private final class Renderer: NSObject, WKNavigationDelegate {
    private let handler: PreviewSchemeHandler
    private let webView: WKWebView
    private var expectedURL: URL?
    private var loaded: CheckedContinuation<Bool, Never>?
    private var loads = 0

    override init() {
        handler = PreviewSchemeHandler(policy: PreviewAccessPolicy(assetRoot: PreviewResources.directory, docRoots: []))
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(handler, forURLScheme: PreviewURL.scheme)
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        webView = WKWebView(frame: NSRect(origin: .zero, size: StyleThumbnails.pageSize), configuration: configuration)
        super.init()
        webView.navigationDelegate = self
    }

    func render(css: URL?, skin: AppSkin) async -> StyleThumbnails.Entry? {
        let folder = css?.deletingLastPathComponent().standardizedFileURL
        handler.policy = PreviewAccessPolicy(assetRoot: PreviewResources.directory, docRoots: folder.map { [$0] } ?? [])
        guard let baseURL = folder.flatMap({ PreviewURL.doc($0, isDirectory: true) })
                ?? URL(string: "\(PreviewURL.scheme)://\(PreviewURL.docHost)/") else { return nil }
        webView.appearance = NSApplication.shared.effectiveAppearance
        webView.frame = NSRect(origin: .zero, size: StyleThumbnails.pageSize)

        guard await load(PreviewResources.page(userStyle: css, skin: skin), baseURL: baseURL) else { return nil }
        let fallback = Self.hex(PreviewResources.underPageColor(userStyle: css, skin: skin))
        let answer = try? await webView.callAsyncJavaScript(
            Self.script,
            arguments: ["html": Self.sample, "config": ["userStyle": css != nil, "zoom": 1], "fallback": fallback],
            in: nil, contentWorld: .page)
        guard let values = answer as? [String: Any] else { return nil }
        let look = StyleLook(page: values.compactMapValues { $0 as? String }, fallbackBackground: fallback)

        let configuration = WKPDFConfiguration()
        configuration.rect = CGRect(origin: .zero, size: StyleThumbnails.pageSize)
        guard let data = try? await webView.pdf(configuration: configuration), let image = NSImage(data: data) else { return nil }
        return StyleThumbnails.Entry(image: image, look: look)
    }

    /// Loads the page; false when it does not finish within a few seconds.
    private func load(_ html: String, baseURL: URL) async -> Bool {
        finish(false)
        loads += 1
        let load = loads
        expectedURL = baseURL
        return await withCheckedContinuation { continuation in
            loaded = continuation
            webView.loadHTMLString(html, baseURL: baseURL)
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(5))
                if let self, self.loads == load { self.finish(false) }
            }
        }
    }

    private func finish(_ ok: Bool) {
        let loaded = self.loaded
        self.loaded = nil
        loaded?.resume(returning: ok)
    }

    // Only the page loaded here; nothing in the sample navigates, and nothing else may.
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        let isPage = navigationAction.targetFrame?.isMainFrame == true && navigationAction.navigationType == .other
            && navigationAction.request.url == expectedURL
        if isPage { expectedURL = nil }
        decisionHandler(isPage ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finish(true) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { finish(false) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) { finish(false) }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { finish(false) }

    private static func hex(_ color: NSColor) -> String {
        guard let srgb = color.usingColorSpace(.sRGB) else { return "#ffffffff" }
        return RGBAColor(red: Int((srgb.redComponent * 255).rounded()), green: Int((srgb.greenComponent * 255).rounded()),
                         blue: Int((srgb.blueComponent * 255).rounded()), alpha: Int((srgb.alphaComponent * 255).rounded())).hex
    }

    /// What every card shows: the parts a style is most recognisable by, top first.
    static let sample = """
    <h1>Project Notes</h1>
    <p>Plain text reads like this, with <a href="#sample">a link</a>, <strong>strong words</strong> and <code>code</code>.</p>
    <pre><code>let total = items.count</code></pre>
    <table><thead><tr><th>Item</th><th>Value</th></tr></thead><tbody><tr><td>Alpha</td><td>12</td></tr><tr><td>Beta</td><td>7</td></tr></tbody></table>
    <h2>Findings</h2>
    <blockquote><p>A quotation, set apart.</p></blockquote>
    <ul><li>First point</li><li>Second point</li></ul>
    """

    /// Shows the sample and answers the computed colours (`#rrggbbaa`, each laid over the page's
    /// background as it is seen) and fonts. A colour is read back through a canvas, which turns
    /// any CSS colour into sRGB bytes.
    static let script = """
    StarSlashPreview.configure(config);
    StarSlashPreview.update(html);
    if (document.fonts && document.fonts.ready) {
      await Promise.race([document.fonts.ready, new Promise((done) => setTimeout(done, 1500))]);
    }
    const canvas = document.createElement('canvas');
    canvas.width = 1; canvas.height = 1;
    const context = canvas.getContext('2d', { willReadFrequently: true });
    const bytes = (value, under) => {
      context.clearRect(0, 0, 1, 1);
      if (under) { context.fillStyle = under; context.fillRect(0, 0, 1, 1); }
      context.fillStyle = 'rgba(0, 0, 0, 0)';
      context.fillStyle = value || 'rgba(0, 0, 0, 0)';
      context.fillRect(0, 0, 1, 1);
      return Array.from(context.getImageData(0, 0, 1, 1).data);
    };
    const hex = (parts) => '#' + parts.map((n) => n.toString(16).padStart(2, '0')).join('');
    const style = (selector) => {
      const element = document.querySelector(selector);
      return element ? getComputedStyle(element) : null;
    };
    const body = getComputedStyle(document.body), root = getComputedStyle(document.documentElement);
    let page = fallback;
    for (const candidate of [body.backgroundColor, root.backgroundColor]) {
      const parts = bytes(candidate);
      if (parts[3] > 0) { page = hex(bytes(candidate, fallback)); break; }
    }
    const over = (value) => {
      const parts = bytes(value);
      return parts[3] > 0 ? hex(bytes(value, page)) : '';
    };
    const h1 = style('h1'), h2 = style('h2'), a = style('a'), pre = style('pre'), code = style('p code');
    const th = style('th'), quote = style('blockquote');
    const answer = { background: page, text: over(body.color), bodyFont: body.fontFamily };
    if (h1) Object.assign(answer, {
      heading: over(h1.color), headingFont: h1.fontFamily, headingWeight: String(h1.fontWeight),
      titleTop: over(h1.borderTopColor), titleTopWidth: h1.borderTopWidth,
      titleBottom: over(h1.borderBottomColor), titleBottomWidth: h1.borderBottomWidth,
    });
    if (h2) answer.subheading = over(h2.color);
    if (a) answer.link = over(a.color);
    if (pre) Object.assign(answer, {
      codeBackground: over(pre.backgroundColor) || (code ? over(code.backgroundColor) : ''),
      codeText: over(pre.color), codeFont: pre.fontFamily,
    });
    if (th) Object.assign(answer, { tableHead: over(th.backgroundColor), tableHeadText: over(th.color) });
    if (quote) Object.assign(answer, { quoteBar: over(quote.borderLeftColor), quoteBarWidth: quote.borderLeftWidth });
    for (const key of Object.keys(answer)) if (answer[key] === '') delete answer[key];
    return answer;
    """
}
