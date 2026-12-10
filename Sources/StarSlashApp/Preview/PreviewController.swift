import AppKit
import StarSlashCore
import SwiftUI
import WebKit

/// CONTRACT (used by the app shell; keep these signatures stable):
/// - One controller per window. It owns a lazily created WKWebView.
/// - `show(_:)` switches the preview to a document (full page load with bundled assets).
/// - `textDidChange(in:)` is called on every edit; rendering is debounced (150 ms, or as long as the
///   last render took if longer, so large documents do not fall behind), never overlaps, runs off the
///   main actor, and is applied only if the session's revision still matches.
/// - `scrollToSourceLine(_:)` scrolls the preview to the block mapped from that 1-based source line.
/// - `onRendered` delivers each RenderedPreview (outline, statistics) for the matching session.
/// - `styleCSS` is the selected export style's style.css (mdx library), or nil for the default look.
///
/// Rendering happens even before the web view exists, so `onRendered` (outline, statistics) works
/// while the preview pane is hidden. Content reaches the page only through
/// `callAsyncJavaScript` with arguments, calling `StarSlashPreview.update(html)` in preview.js.
@MainActor
@Observable
final class PreviewController {
    var styleCSS: URL? {
        didSet {
            guard styleCSS?.standardizedFileURL != oldValue?.standardizedFileURL else { return }
            mermaidConfig = PreviewResources.mermaidConfig(forStyle: styleCSS)
            updatePolicy()
            reloadPage()
        }
    }

    /// The app's look the page was built for (WorkspaceModel.lookKey); a change reloads the page.
    var look = "" {
        didSet { if look != oldValue, !oldValue.isEmpty { reloadPage() } }
    }

    /// App zoom, applied as the page zoom.
    var zoom: CGFloat = 1 {
        didSet {
            guard zoom != oldValue, let webView else { return }
            webView.pageZoom = zoom
            // Slides scale their content themselves and need to know (marp's SVG polyfill).
            if pageReady {
                webView.callAsyncJavaScript("return StarSlashPreview.setZoom(zoom);", arguments: ["zoom": zoom], in: nil, in: .page)
            }
        }
    }

    /// Body text in SF Mono (Settings). Applied as a class on <html>, also after reloads.
    var monospaced = false {
        didSet {
            guard monospaced != oldValue, let webView else { return }
            installFontScript(in: webView.configuration.userContentController)
            webView.evaluateJavaScript("document.documentElement.classList.toggle('ss-mono', \(monospaced))")
        }
    }

    private func installFontScript(in controller: WKUserContentController) {
        controller.removeAllUserScripts()
        let source = "document.documentElement.classList.toggle('ss-mono', \(monospaced));"
        controller.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
    }

    var allowedRoots: [URL] = [] {
        didSet { if allowedRoots != oldValue { updatePolicy() } }
    }
    /// The style library, whose styles are also deck themes (`MarpStyleThemes`).
    @ObservationIgnored var styleLibrary: StyleLibrary?

    @ObservationIgnored var onRendered: ((DocumentSession.ID, RenderedPreview) -> Void)?

    /// Called when the user clicks a link to a local file (relative link in the document), e.g. to
    /// open another Markdown file. The URL is a `file:` URL; no access check has been made.
    /// A clicked link to a local file, with the `#fragment` if any.
    @ObservationIgnored var onOpenLocalFile: ((URL, String?) -> Void)?

    private(set) weak var session: DocumentSession?

    static let debounce: Duration = .milliseconds(150)

    @ObservationIgnored private(set) var webView: WKWebView?
    @ObservationIgnored private var schemeHandler: PreviewSchemeHandler?
    @ObservationIgnored private var navigationDelegate: PreviewNavigationDelegate?
    @ObservationIgnored private var mermaidConfig: [String: Any]?

    @ObservationIgnored private var renderTask: Task<Void, Never>?
    /// The document whose page shows Pandoc's rendering (View ▸ Preview with Pandoc) instead of
    /// the live preview; cleared by the next live render.
    private(set) var pandocSessionID: DocumentSession.ID?
    /// The Markdown → HTML step currently running off the main actor. It cannot be interrupted,
    /// so a newer render waits for it instead of running beside it.
    @ObservationIgnored private var runningRender: Task<(RenderedPreview, [String]), Never>?
    /// How long the last render took. Typing pauses shorter than this do not start a render, so
    /// large documents (~300 ms for 1 MB) preview when the typing stops rather than falling behind.
    @ObservationIgnored private var lastRenderDuration: Duration = .zero
    /// Latest render for the current session, kept so a page (re)load can show it immediately.
    /// The latest rendering; `slides` holds the Markdown of a `marp: true` note, which the page
    /// renders itself (marp-core in preview.js) instead of showing `html`.
    @ObservationIgnored private var latest: (id: DocumentSession.ID, revision: Int, html: String, slides: String?)?
    /// Revision of the HTML currently in the page.
    @ObservationIgnored private var appliedRevision: Int?
    /// The workspace's Marp themes as of the latest deck render, and those the page has.
    @ObservationIgnored private var latestThemes: [String] = []
    @ObservationIgnored private var pageThemes: [String]?

    // Page state
    @ObservationIgnored private var pageNavigation: WKNavigation?
    @ObservationIgnored private var pageReady = false
    @ObservationIgnored private var pageSessionID: DocumentSession.ID?
    @ObservationIgnored private var pageFolder: URL?

    // Scroll coalescing: at most one scroll call in flight.
    @ObservationIgnored private var pendingScrollLine: Int?
    @ObservationIgnored private var scrollInFlight = false

    init() {}

    // MARK: Contract

    func show(_ session: DocumentSession?) {
        leavePandocRendering()
        if let session, session.id == self.session?.id, webView == nil || pageSessionID == session.id {
            scheduleRender(for: session, delay: .zero)
            return
        }
        self.session = session
        renderTask?.cancel()
        latest = nil
        appliedRevision = nil
        pendingScrollLine = nil
        updatePolicy()
        reloadPage()
        if let session { scheduleRender(for: session, delay: .zero) }
    }

    func textDidChange(in session: DocumentSession) {
        guard session.id == self.session?.id else { return }
        scheduleRender(for: session, delay: max(Self.debounce, lastRenderDuration))
    }

    func scrollToSourceLine(_ line: Int) {
        pendingScrollLine = max(1, line)
        flushScroll()
    }

    func makeView() -> NSView {
        if let webView {
            webView.removeFromSuperview()
            return webView
        }
        return createWebView()
    }

    /// Shows Pandoc's rendering of `revision` until the next edit (PandocCheck). Ignored if the
    /// document changed meanwhile.
    func showPandocRendering(_ html: String, for session: DocumentSession, revision: Int) {
        guard session.id == self.session?.id, session.revision == revision else { return }
        renderTask?.cancel()
        latest = (session.id, revision, html, nil)
        pandocSessionID = session.id
        appliedRevision = nil
        applyLatest()
    }

    /// Back from Pandoc's rendering to the live preview.
    func showLivePreview() {
        guard let session else { return }
        scheduleRender(for: session, delay: .zero)
    }

    /// The page shows Pandoc's HTML for the same revision the live render is about to apply;
    /// forget what was applied so the live HTML replaces it.
    private func leavePandocRendering() {
        guard pandocSessionID != nil else { return }
        pandocSessionID = nil
        appliedRevision = nil
    }

    /// Puts the latest HTML into the page again (the page recreates its elements), e.g. after an
    /// image it references was written.
    func reapply() {
        appliedRevision = nil
        applyLatest()
    }

    // MARK: Extras for the shell

    /// The source line of the first block visible at the top of the preview (for preview → editor sync).
    func visibleSourceLine() async -> Int? {
        guard let webView, pageReady else { return nil }
        let result = try? await webView.callAsyncJavaScript(
            "return StarSlashPreview.topLine();", arguments: [:], in: nil, contentWorld: .page)
        return (result as? NSNumber)?.intValue
    }

    // MARK: Rendering

    /// A theme (`MarpThemes`) may have changed on disk: the deck shown is rendered again (its
    /// themes are read with it), so the change shows without an edit.
    func themesDidChange() {
        guard let session, latest?.id == session.id, latest?.slides != nil else { return }
        scheduleRender(for: session, delay: .milliseconds(150))
    }

    private func scheduleRender(for session: DocumentSession, delay: Duration) {
        renderTask?.cancel()
        let id = session.id
        renderTask = Task { [weak self, weak session] in
            if delay > .zero {
                try? await Task.sleep(for: delay)
                if Task.isCancelled { return }
            }
            if let running = self?.runningRender {
                _ = await running.value
                if Task.isCancelled { return }
            }
            guard let session, let self else { return }
            let revision = session.revision
            let text = session.text
            let start = ContinuousClock.now
            let roots = self.allowedRoots, library = self.styleLibrary
            let render = Task.detached(priority: .userInitiated) {
                let rendered = MarkdownPreviewRenderer.render(text)
                return (rendered, rendered.frontMatter?.isMarp == true ? MarpThemes.css(in: roots, library: library) : [])
            }
            self.runningRender = render
            let (rendered, themes) = await render.value
            if self.runningRender == render {
                self.runningRender = nil
                self.lastRenderDuration = ContinuousClock.now - start
            }
            guard !Task.isCancelled,
                  let current = self.session, current.id == id, current.revision == revision else { return }
            self.latest = (id, revision, rendered.html, rendered.frontMatter?.isMarp == true ? text : nil)
            if rendered.frontMatter?.isMarp == true { self.latestThemes = themes }
            self.leavePandocRendering()
            self.onRendered?(id, rendered)
            self.applyLatest()
        }
    }

    private func applyLatest() {
        guard let webView, let latest, let session, latest.id == session.id else { return }
        if pageSessionID != session.id || pageFolder != Self.folder(of: session) {
            updatePolicy()
            reloadPage()
            return
        }
        // The same text again only when a deck's themes changed (themesDidChange).
        guard pageReady, appliedRevision != latest.revision || (latest.slides != nil && pageThemes != latestThemes) else { return }
        appliedRevision = latest.revision
        defer { if latest.slides != nil { pageThemes = latestThemes } }
        let (script, arguments): (String, [String: Any]) = if let markdown = latest.slides, pageThemes != latestThemes {
            ("StarSlashPreview.setMarpThemes(themes); return StarSlashPreview.slides(markdown);",
             ["markdown": markdown, "themes": latestThemes])
        } else if let markdown = latest.slides {
            ("return StarSlashPreview.slides(markdown);", ["markdown": markdown])
        } else {
            ("return StarSlashPreview.update(html);", ["html": latest.html])
        }
        webView.callAsyncJavaScript(
            script,
            arguments: arguments,
            in: nil,
            in: .page
        ) { [weak self] _ in
            self?.flushScroll()
        }
    }

    private func flushScroll() {
        guard let webView, pageReady, appliedRevision != nil, !scrollInFlight,
              let line = pendingScrollLine else { return }
        pendingScrollLine = nil
        scrollInFlight = true
        webView.callAsyncJavaScript(
            "return StarSlashPreview.scrollToLine(line);",
            arguments: ["line": line],
            in: nil,
            in: .page
        ) { [weak self] _ in
            guard let self else { return }
            self.scrollInFlight = false
            self.flushScroll()
        }
    }

    // MARK: Page

    private static func folder(of session: DocumentSession) -> URL {
        session.url.deletingLastPathComponent().standardizedFileURL
    }

    private func updatePolicy() {
        var roots = allowedRoots
        if let session { roots.append(Self.folder(of: session)) }
        if let styleCSS { roots.append(styleCSS.deletingLastPathComponent()) }
        schemeHandler?.policy = PreviewAccessPolicy(assetRoot: PreviewResources.directory, docRoots: roots)
    }

    private func createWebView() -> WKWebView {
        let handler = PreviewSchemeHandler(
            policy: PreviewAccessPolicy(assetRoot: PreviewResources.directory, docRoots: []))
        schemeHandler = handler

        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(handler, forURLScheme: PreviewURL.scheme)
        configuration.websiteDataStore = .nonPersistent()
        configuration.suppressesIncrementalRendering = false
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.preferences.isElementFullscreenEnabled = false
        configuration.preferences.isFraudulentWebsiteWarningEnabled = false
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true

        installFontScript(in: configuration.userContentController)
        let webView = PreviewWebView(frame: .zero, configuration: configuration)
        webView.pageZoom = zoom
        webView.allowsBackForwardNavigationGestures = false
        webView.allowsLinkPreview = false
        webView.allowsMagnification = true
        #if DEBUG
        webView.isInspectable = true
        #endif

        let delegate = PreviewNavigationDelegate(controller: self)
        navigationDelegate = delegate
        webView.navigationDelegate = delegate
        self.webView = webView

        updatePolicy()
        reloadPage()
        return webView
    }

    /// Full page load: on document switch, style change, folder change or web process crash.
    private func reloadPage() {
        guard let webView else { return }
        pageReady = false
        pageThemes = nil
        appliedRevision = nil
        pageSessionID = session?.id
        let folder = session.map(Self.folder(of:))
        pageFolder = folder
        let baseURL = folder.flatMap { PreviewURL.doc($0, isDirectory: true) }
            ?? URL(string: "\(PreviewURL.scheme)://\(PreviewURL.docHost)/")
        navigationDelegate?.expectedPageURL = baseURL
        webView.underPageBackgroundColor = PreviewResources.underPageColor(userStyle: styleCSS)
        pageNavigation = webView.loadHTMLString(PreviewResources.page(userStyle: styleCSS), baseURL: baseURL)
    }

    fileprivate func pageDidFinish(_ navigation: WKNavigation?) {
        guard let webView, navigation === pageNavigation else { return }
        pageReady = true
        var config: [String: Any] = ["userStyle": styleCSS != nil, "zoom": zoom]
        if let mermaidConfig { config["mermaid"] = mermaidConfig }
        webView.callAsyncJavaScript(
            "return StarSlashPreview.configure(config);",
            arguments: ["config": config],
            in: nil,
            in: .page
        ) { [weak self] _ in
            self?.applyLatest()
        }
    }

    fileprivate func webContentProcessDidTerminate() {
        reloadPage()
    }

    fileprivate func openLocalFile(_ url: URL, fragment: String?) {
        onOpenLocalFile?(url, fragment)
    }
}

/// Navigation policy (PLAN.md §12): only the page we load ourselves and in-page anchors; user-clicked
/// http/https/mailto links open in the default app; everything else is cancelled.
@MainActor
final class PreviewNavigationDelegate: NSObject, WKNavigationDelegate {
    weak var controller: PreviewController?
    /// Set right before `loadHTMLString`; one main-frame navigation to exactly this URL is allowed.
    /// A newer load replaces it (the superseded load's decision then no longer matches).
    var expectedPageURL: URL?

    init(controller: PreviewController) {
        self.controller = controller
    }

    static let externalSchemes: Set<String> = ["http", "https", "mailto"]

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        decisionHandler(policy(for: navigationAction, in: webView))
    }

    private func policy(for action: WKNavigationAction, in webView: WKWebView) -> WKNavigationActionPolicy {
        guard let url = action.request.url else { return .cancel }
        let isMainFrame = action.targetFrame?.isMainFrame ?? false
        let scheme = url.scheme?.lowercased() ?? ""

        if isMainFrame, action.navigationType == .other, let expected = expectedPageURL, Self.samePage(url, expected) {
            expectedPageURL = nil
            return .allow
        }

        if isMainFrame, url.fragment != nil, let current = webView.url,
           Self.withoutFragment(url) == Self.withoutFragment(current) {
            return .allow
        }

        // Only links the user actually clicked leave the preview (not meta refresh or redirects).
        guard action.navigationType == .linkActivated else { return .cancel }
        if Self.externalSchemes.contains(scheme) {
            NSWorkspace.shared.open(url)
        } else if let file = PreviewURL.fileURL(fromDoc: url) {
            controller?.openLocalFile(file, fragment: url.fragment(percentEncoded: false).flatMap { $0.isEmpty ? nil : $0 })
        }
        return .cancel
    }

    private static func samePage(_ a: URL, _ b: URL) -> Bool {
        a.scheme?.lowercased() == b.scheme?.lowercased()
            && a.host()?.lowercased() == b.host()?.lowercased()
            && a.path(percentEncoded: false) == b.path(percentEncoded: false)
            && a.query == nil && a.fragment == nil
    }

    private static func withoutFragment(_ url: URL) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        components.fragment = nil
        return components.url ?? url
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        controller?.pageDidFinish(navigation)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        controller?.webContentProcessDidTerminate()
    }
}

/// WKWebView with navigation-related context-menu items removed.
final class PreviewWebView: WKWebView {
    private static let removedMenuItems: [String] = [
        "Reload", "GoBack", "GoForward", "OpenLinkInNewWindow", "OpenImageInNewWindow",
        "OpenFrameInNewWindow", "DownloadImage", "DownloadLinkedFile", "OpenMediaInNewWindow",
        "DownloadMedia",
    ]

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        menu.items.removeAll { item in
            guard let identifier = item.identifier?.rawValue else { return false }
            return Self.removedMenuItems.contains { identifier.hasSuffix($0) }
        }
        super.willOpenMenu(menu, with: event)
    }
}

struct PreviewView: NSViewRepresentable {
    let controller: PreviewController

    func makeNSView(context: Context) -> NSView {
        let container = RoundedContainerView()
        let view = controller.makeView()
        view.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            view.topAnchor.constraint(equalTo: container.topAnchor),
            view.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        return container
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
