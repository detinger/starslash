import AppKit
import PDFKit
import StarSlashCore
import WebKit

/// File ▸ Export Slides as PDF… and as HTML… for a `marp: true` note (ADR 0009): the deck rendered
/// by the same bundled marp-core as the preview, in a web view that is never shown. The page is
/// the preview's, with the same CSP and the same scheme handler, limited to the deck's folder.
///
/// PDF: one page per slide at the slide's own size (1280×720 by default, so 16:9 pages); each page
/// is WebKit's PDF of that slide's rectangle, so text stays text.
/// HTML: marp-core's markup for a browser and its runtime, made into one page by `SlideDeckHTML`,
/// with the deck's local images and fonts embedded (read under the same access policy).
@MainActor
final class SlideExporter: NSObject, WKNavigationDelegate {
    enum Failure: LocalizedError {
        case pageFailed(String)
        case noSlides
        case viewerMissing

        var errorDescription: String? {
            switch self {
            case .pageFailed(let message): "The slides could not be rendered: \(message)"
            case .noSlides: "The deck has no slides."
            case .viewerMissing: "The slide viewer is missing from the app (Resources/Preview/slides-viewer.js and .css)."
            }
        }
    }

    private var webView: WKWebView?
    private var loaded: CheckedContinuation<Void, any Error>?
    private var pageURL: URL?

    /// Renders `markdown` (the deck at `documentURL`) and returns the PDF and its page count.
    /// `themes`: the workspace's Marp theme CSS (`MarpThemes`).
    static func pdf(of markdown: String, at documentURL: URL, themes: [String] = []) async throws -> (data: Data, pages: Int) {
        let exporter = SlideExporter()
        return try await exporter.render(markdown, themes: themes, folder: documentURL.deletingLastPathComponent().standardizedFileURL)
    }

    /// The first slide of `markdown` as a picture (a deck theme's card): WebKit's PDF of it, so it
    /// stays sharp at any size. The page reads nothing but the app's preview assets.
    static func firstSlide(of markdown: String, themes: [String]) async -> NSImage? {
        let exporter = SlideExporter()
        defer { exporter.webView = nil }
        guard let (webView, rects) = try? await exporter.layOut(markdown, themes: themes, folder: PreviewResources.directory),
              let rect = rects.first else { return nil }
        let configuration = WKPDFConfiguration()
        configuration.rect = rect
        guard let data = try? await webView.pdf(configuration: configuration) else { return nil }
        return NSImage(data: data)
    }

    /// The access policy of an export: the app's preview assets and the deck's own folder.
    private static func policy(folder: URL) -> PreviewAccessPolicy {
        PreviewAccessPolicy(assetRoot: PreviewResources.directory, docRoots: [folder])
    }

    /// Loads the preview page, unshown, with `folder` as its base; the view lives until `webView` is cleared.
    private func loadPage(folder: URL) async throws -> WKWebView {
        let handler = PreviewSchemeHandler(policy: Self.policy(folder: folder))
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(handler, forURLScheme: PreviewURL.scheme)
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 1280, height: 720), configuration: configuration)
        webView.navigationDelegate = self
        self.webView = webView

        guard let baseURL = PreviewURL.doc(folder, isDirectory: true) else { throw Failure.pageFailed("no page address for \(folder.path)") }
        pageURL = baseURL
        try await withCheckedThrowingContinuation { continuation in
            loaded = continuation
            webView.loadHTMLString(PreviewResources.page(userStyle: nil), baseURL: baseURL)
        }
        return webView
    }

    private func render(_ markdown: String, themes: [String], folder: URL) async throws -> (data: Data, pages: Int) {
        defer { webView = nil }
        let (webView, rects) = try await layOut(markdown, themes: themes, folder: folder)
        #if DEBUG
        // STARSLASH_SNAPSHOT_EXPORT_JS=<async function body>: evaluated in the export's page once
        // the slides are laid out; its result goes to stderr.
        if let script = ProcessInfo.processInfo.environment["STARSLASH_SNAPSHOT_EXPORT_JS"], !script.isEmpty {
            let value = try? await webView.callAsyncJavaScript(script, contentWorld: .page)
            FileHandle.standardError.write(Data("export js → \(String(describing: value))\n".utf8))
        }
        #endif
        await flattenTranslucentBackgrounds(in: webView, markdown: markdown, themes: themes, folder: folder)

        var pages: [PDFPage] = []
        for rect in rects {
            let configuration = WKPDFConfiguration()
            configuration.rect = rect
            let data = try await webView.pdf(configuration: configuration)
            guard let page = PDFDocument(data: data)?.page(at: 0) else { throw Failure.pageFailed("WebKit made no page") }
            pages.append(page)
        }
        return (try Self.atPrintSize(pages), pages.count)
    }

    /// The deck laid out in an unshown page, slide under slide at their own size, the view as large
    /// as all of them (WebKit makes a PDF or a snapshot only of what lies within its bounds);
    /// returns the page and each slide's rectangle.
    private func layOut(_ markdown: String, themes: [String], folder: URL) async throws -> (WKWebView, [CGRect]) {
        let webView = try await loadPage(folder: folder)
        let result: Any?
        do {
            result = try await webView.callAsyncJavaScript(
                "return await StarSlashPreview.slidesForExport(markdown, themes);",
                arguments: ["markdown": markdown, "themes": themes], in: nil, contentWorld: .page)
        } catch {
            throw Failure.pageFailed((error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String ?? error.localizedDescription)
        }
        let rects = Self.rects(in: result)
        guard !rects.isEmpty else { throw Failure.noSlides }
        let width = rects.map(\.maxX).max() ?? 1280, height = rects.map(\.maxY).max() ?? 720
        webView.frame = NSRect(x: 0, y: 0, width: width, height: height)
        _ = try? await webView.callAsyncJavaScript("return StarSlashPreview.setZoom(1);", contentWorld: .page)
        return (webView, rects)
    }

    /// `[[x, y, width, height]]` from the page.
    private static func rects(in result: Any?) -> [CGRect] {
        ((result as? [[Any]]) ?? []).compactMap { values -> CGRect? in
            let numbers = values.compactMap { ($0 as? NSNumber)?.doubleValue }
            guard numbers.count == 4, numbers[2] > 0, numbers[3] > 0 else { return nil }
            return CGRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3])
        }
    }

    /// WebKit's PDF draws CSS gradients without their transparency (a translucent circle on a
    /// divider slide comes out an opaque white disc on black). Each background with such a
    /// gradient is drawn into an image first (preview.js `translucentBackgrounds`), and the
    /// element in the PDF's page shows that image instead; its text and everything else stay as
    /// they are, so text is still text. The images are made in a second page of the same deck:
    /// showing one background alone hides the rest, and hidden images lose their decoded
    /// pictures, which the PDF's page then draws late or smaller. A background that cannot be
    /// drawn is left as WebKit has it.
    private func flattenTranslucentBackgrounds(in webView: WKWebView, markdown: String, themes: [String], folder: URL) async {
        let found = try? await webView.callAsyncJavaScript("return StarSlashPreview.translucentBackgrounds();", contentWorld: .page)
        let count = Self.rects(in: found).count
        guard count > 0 else { return }
        let images = await SlideExporter().backgroundImages(markdown, themes: themes, folder: folder)
        // The same deck, so the same backgrounds in the same order.
        guard images.count == count else { return }
        _ = try? await webView.callAsyncJavaScript("return await StarSlashPreview.useBackgrounds(urls);",
                                                   arguments: ["urls": images.map { $0 ?? "" }], in: nil, contentWorld: .page)
    }

    /// In this exporter's own page: each translucent background drawn into an image, as a data
    /// URL (nil where it could not be). Two snapshots of a background alone, over black and over
    /// white, give its colours and its transparency.
    private func backgroundImages(_ markdown: String, themes: [String], folder: URL) async -> [String?] {
        defer { webView = nil }
        guard let (webView, _) = try? await layOut(markdown, themes: themes, folder: folder) else { return [] }
        let found = try? await webView.callAsyncJavaScript("return StarSlashPreview.translucentBackgrounds();", contentWorld: .page)
        var images: [String?] = []
        for (index, rect) in Self.rects(in: found).enumerated() {
            guard let overBlack = await isolatedSnapshot(of: index, over: "black", rect: rect, in: webView),
                  let overWhite = await isolatedSnapshot(of: index, over: "white", rect: rect, in: webView) else {
                images.append(nil)
                continue
            }
            images.append(await Task.detached { Self.backgroundImage(overBlack: overBlack, overWhite: overWhite) }.value)
        }
        return images
    }

    /// Pixels per CSS pixel of a drawn background: a 1280×720 slide's is 1920×1080.
    private static let backgroundScale = 1.5

    private func isolatedSnapshot(of index: Int, over color: String, rect: CGRect, in webView: WKWebView) async -> CGImage? {
        _ = try? await webView.callAsyncJavaScript("StarSlashPreview.isolateBackground(index, color);",
                                                   arguments: ["index": index, "color": color], in: nil, contentWorld: .page)
        let configuration = WKSnapshotConfiguration()
        configuration.rect = rect
        configuration.snapshotWidth = NSNumber(value: Double(rect.width))
        guard let image = try? await webView.takeSnapshot(configuration: configuration) else { return nil }
        // At the backing scale WebKit drew it, then to `backgroundScale`.
        let width = Int((rect.width * Self.backgroundScale).rounded()), height = Int((rect.height * Self.backgroundScale).rounded())
        var proposed = CGRect(x: 0, y: 0, width: image.size.width, height: image.size.height)
        guard let drawn = image.cgImage(forProposedRect: &proposed, context: nil, hints: nil),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(drawn, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    /// The background's image, as a data URL: over black each pixel is its colour times its
    /// opacity (premultiplied), and over white it is lighter by what it lets through. JPEG when it
    /// is opaque throughout (smaller, and kept as it is in the PDF), else PNG.
    nonisolated static func backgroundImage(overBlack: CGImage, overWhite: CGImage) -> String? {
        let width = overBlack.width, height = overBlack.height
        guard width > 0, height > 0, overWhite.width == width, overWhite.height == height,
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        func pixels(of image: CGImage) -> [UInt8]? {
            var bytes = [UInt8](repeating: 0, count: width * height * 4)
            let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
                guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: width * 4, space: space,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                return true
            }
            return drawn ? bytes : nil
        }
        guard var result = pixels(of: overBlack), let white = pixels(of: overWhite) else { return nil }
        var opaque = true
        result.withUnsafeMutableBufferPointer { out in
            white.withUnsafeBufferPointer { white in
                for index in stride(from: 0, to: out.count, by: 4) {
                    let through = (Int(white[index]) - Int(out[index]) + Int(white[index + 1]) - Int(out[index + 1])
                                   + Int(white[index + 2]) - Int(out[index + 2])) / 3
                    let alpha = UInt8(clamping: 255 - max(0, through))
                    if alpha < 255 { opaque = false }
                    out[index + 3] = alpha
                    // Premultiplied: no channel above the alpha.
                    out[index] = min(out[index], alpha)
                    out[index + 1] = min(out[index + 1], alpha)
                    out[index + 2] = min(out[index + 2], alpha)
                }
            }
        }
        let image = result.withUnsafeMutableBytes { buffer -> CGImage? in
            CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
        }
        guard let image else { return nil }
        let bitmap = NSBitmapImageRep(cgImage: image)
        if opaque, let jpeg = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.92]) {
            return "data:image/jpeg;base64," + jpeg.base64EncodedString()
        }
        guard let png = bitmap.representation(using: .png, properties: [:]) else { return nil }
        return "data:image/png;base64," + png.base64EncodedString()
    }

    /// WebKit's PDF has a point per CSS pixel, so a 1280×720 slide would be 17.8 × 10 inches.
    /// Marp, browsers and presentation programs take CSS pixels at 96 per inch (13.33 × 7.5 in,
    /// PowerPoint's 16:9): redraw each page at 3/4, as vectors.
    private static func atPrintSize(_ pages: [PDFPage]) throws -> Data {
        let scale: CGFloat = 72.0 / 96.0
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: nil, nil) else {
            throw Failure.pageFailed("the PDF could not be written")
        }
        for page in pages {
            let source = page.bounds(for: .mediaBox)
            var box = CGRect(x: 0, y: 0, width: source.width * scale, height: source.height * scale)
            context.beginPage(mediaBox: &box)
            context.scaleBy(x: scale, y: scale)
            context.translateBy(x: -source.minX, y: -source.minY)
            if let cgPage = page.pageRef { context.drawPDFPage(cgPage) }
            context.endPage()
        }
        context.closePDF()
        return data as Data
    }

    // MARK: HTML

    struct HTMLDeck {
        var deck: SlideDeckHTML
        /// Placeholder → data URL, or the reference as written when the file was not embedded.
        var files: [String: String]
        var slides: Int
        /// Local files that could not be embedded (outside the deck's folder, missing, not an
        /// image or font, or too large).
        var notEmbedded: Int
    }

    /// Renders `markdown` (the deck at `documentURL`) for one HTML page and reads its local files.
    static func html(of markdown: String, at documentURL: URL, themes: [String] = []) async throws -> HTMLDeck {
        let exporter = SlideExporter()
        let folder = documentURL.deletingLastPathComponent().standardizedFileURL
        defer { exporter.webView = nil }
        let webView = try await exporter.loadPage(folder: folder)
        // Placeholders no deck can contain by chance.
        let prefix = "starslash-embed-\(UUID().uuidString.lowercased())-"
        let value: Any?
        do {
            value = try await webView.callAsyncJavaScript(
                "return await StarSlashPreview.slidesForHTML(markdown, themes, prefix);",
                arguments: ["markdown": markdown, "themes": themes, "prefix": prefix], in: nil, contentWorld: .page)
        } catch {
            throw Failure.pageFailed((error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String ?? error.localizedDescription)
        }
        guard let result = value as? [String: Any], let slides = result["slides"] as? String,
              let count = (result["count"] as? NSNumber)?.intValue, count > 0 else { throw Failure.noSlides }
        let deck = SlideDeckHTML(slides: slides, css: result["css"] as? String ?? "", runtime: result["runtime"] as? String ?? "")
        let references = (result["files"] as? [[String: Any]] ?? []).compactMap { entry -> (String, String, String)? in
            guard let placeholder = entry["placeholder"] as? String, placeholder.hasPrefix(prefix),
                  let url = entry["url"] as? String, let original = entry["original"] as? String else { return nil }
            return (placeholder, url, original)
        }
        let policy = Self.policy(folder: folder)
        let (files, notEmbedded) = await Task.detached { Self.embed(references, policy: policy) }.value
        return HTMLDeck(deck: deck, files: files, slides: count, notEmbedded: notEmbedded)
    }

    /// Reads each referenced file the policy allows (as the preview would serve it) into a data URL.
    nonisolated private static func embed(_ references: [(placeholder: String, url: String, original: String)],
                                          policy: PreviewAccessPolicy) -> ([String: String], Int) {
        var files: [String: String] = [:], notEmbedded = 0
        for reference in references {
            var path: String?
            if let url = URL(string: reference.url), url.scheme?.lowercased() == PreviewURL.scheme {
                switch url.host()?.lowercased() {
                case PreviewURL.docHost: path = PreviewURL.fileURL(fromDoc: url).flatMap { policy.documentFile($0.path) }
                case PreviewURL.assetHost: path = policy.assetFile(String(url.path(percentEncoded: false).drop { $0 == "/" }))
                default: break
                }
            }
            if let path,
               let size = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? Int,
               size <= PreviewAccessPolicy.maxFileSize,
               let data = FileManager.default.contents(atPath: path),
               let dataURL = SlideDeckHTML.dataURL(data, pathExtension: (path as NSString).pathExtension) {
                files[reference.placeholder] = dataURL
            } else {
                files[reference.placeholder] = reference.original
                notEmbedded += 1
            }
        }
        return (files, notEmbedded)
    }

    /// The viewer's script and stylesheet, from the app's preview resources.
    static func viewer() throws -> SlideDeckHTML.Viewer {
        let directory = PreviewResources.directory
        guard let script = try? String(contentsOf: directory.appendingPathComponent("slides-viewer.js"), encoding: .utf8),
              let css = try? String(contentsOf: directory.appendingPathComponent("slides-viewer.css"), encoding: .utf8)
        else { throw Failure.viewerMissing }
        return SlideDeckHTML.Viewer(script: script, css: css)
    }

    // MARK: WKNavigationDelegate

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        // Only the page itself; links and redirects go nowhere.
        action.request.url == pageURL && action.targetFrame?.isMainFrame == true ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loaded?.resume()
        loaded = nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        loaded?.resume(throwing: error)
        loaded = nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        loaded?.resume(throwing: error)
        loaded = nil
    }
}

extension WorkspaceModel {
    /// The active document is a Marp deck.
    var activeIsMarp: Bool {
        guard let session = activeSession else { return false }
        return (frontMatters[session.id] ?? FrontMatter.split(session.text).0)?.isMarp == true
    }

    /// File ▸ Export Slides as PDF…: asks where (the save panel asks before replacing a file),
    /// then writes one page per slide.
    func exportSlidesAsPDF() {
        guard let session = activeSession, activeIsMarp else { NSSound.beep(); return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.directoryURL = session.url.deletingLastPathComponent()
        panel.nameFieldStringValue = session.url.deletingPathExtension().lastPathComponent + ".pdf"
        panel.message = "Each slide becomes a page."
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        writeSlidesPDF(of: session, to: destination)
    }

    /// Renders and writes; `destination` was chosen (or confirmed) by the user.
    func writeSlidesPDF(of session: DocumentSession, to destination: URL) {
        let text = session.text, url = session.url
        showStatusNote("Exporting slides…")
        Task {
            do {
                note(try await writeSlides(.pdf, text: text, at: url, to: destination))
            } catch {
                log("Slides export failed: \(error.localizedDescription)", error: true, show: false)
                showError("Couldn’t export the slides", error)
            }
        }
    }

    /// Renders a deck's slides as a PDF (`.pdf`) or one HTML page (`.html`) and writes them to
    /// `destination` (replacing a file there: the caller has the user's word for it); returns
    /// what it did, as a sentence.
    func writeSlides(_ format: ExportFormat, text: String, at url: URL, to destination: URL) async throws -> String {
        let roots = roots, library = styleLibrary
        let themes = await Task.detached { MarpThemes.css(in: roots, library: library) }.value
        if format == .pdf {
            let (data, pages) = try await SlideExporter.pdf(of: text, at: url, themes: themes)
            try data.write(to: destination, options: .atomic)
            return "Exported \(pages) slide\(pages == 1 ? "" : "s") to “\(destination.lastPathComponent)”."
        }
        let frontMatter = FrontMatter.split(text).0
        let title = frontMatter?.value(for: "title").flatMap { $0.isEmpty ? nil : $0 } ?? url.deletingPathExtension().lastPathComponent
        let viewer = try SlideExporter.viewer()
        let rendered = try await SlideExporter.html(of: text, at: url, themes: themes)
        let page = rendered.deck.document(title: title, language: frontMatter?.value(for: "lang"), viewer: viewer, files: rendered.files)
        try Data(page.utf8).write(to: destination, options: .atomic)
        let slides = "\(rendered.slides) slide\(rendered.slides == 1 ? "" : "s")"
        let missing = rendered.notEmbedded == 0 ? "" : rendered.notEmbedded == 1
            ? " One image could not be embedded (outside the deck’s folder or missing)."
            : " \(rendered.notEmbedded) images could not be embedded (outside the deck’s folder or missing)."
        return "Exported \(slides) to “\(destination.lastPathComponent)”.\(missing)"
    }

    /// One export of a deck, from the Export pane or Export Again: `.pdf` and `.html` are its
    /// slides, `.docx` its Word handout (`MarpHandout`, through Pandoc in `request.styleName`).
    /// Replaces a file only when `request.overwrite` says so. Returns the file and what was done.
    func exportDeck(_ request: ExportRequest) async throws -> (output: URL, message: String) {
        let text: String
        if let source = request.sourceText {
            text = source
        } else {
            // Coordinated reading can wait on other processes: off the main actor.
            let url = request.sourceURL
            text = try await Task.detached { try TextFileCodec.decode(try CoordinatedFileIO.read(url).0).text }.value
        }
        guard request.format != .docx else {
            var handout = request
            handout.sourceText = MarpHandout.markdown(fromDeck: text)
            let library = styleLibrary
            let prepared = try await Task.detached { try PandocExporter.prepare(handout, library: library) }.value
            log("$ \(prepared.displayCommand)")
            let outcome = try await PandocExporter.run(prepared)
            if !outcome.log.isEmpty { log(outcome.log) }
            log("Exported the handout \(outcome.outputURL.path) in \(outcome.duration.formatted(.units(allowed: [.seconds, .milliseconds], width: .abbreviated)))")
            return (outcome.outputURL, "Saved the handout \(outcome.outputURL.lastPathComponent).")
        }
        let destination = request.outputURL
        guard request.overwrite || !FileManager.default.fileExists(atPath: destination.path) else {
            throw ExportError.destinationExists(destination)
        }
        let message = try await writeSlides(request.format, text: text, at: request.sourceURL, to: destination)
        log(message)
        return (destination, message)
    }
}

extension WorkspaceModel {
    /// File ▸ Export Slides as HTML…: asks where (the save panel asks before replacing a file),
    /// then writes one page with every slide.
    func exportSlidesAsHTML() {
        guard let session = activeSession, activeIsMarp else { NSSound.beep(); return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.html]
        panel.directoryURL = session.url.deletingLastPathComponent()
        panel.nameFieldStringValue = session.url.deletingPathExtension().lastPathComponent + ".html"
        panel.message = "One page for a browser, images included; it loads nothing from the network."
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        writeSlidesHTML(of: session, to: destination)
    }

    /// Renders and writes; `destination` was chosen (or confirmed) by the user.
    func writeSlidesHTML(of session: DocumentSession, to destination: URL) {
        let text = session.text, url = session.url
        showStatusNote("Exporting slides…")
        Task {
            do {
                note(try await writeSlides(.html, text: text, at: url, to: destination))
            } catch {
                log("Slides export failed: \(error.localizedDescription)", error: true, show: false)
                showError("Couldn’t export the slides", error)
            }
        }
    }
}
