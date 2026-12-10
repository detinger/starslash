import AppKit
import PDFKit
import Quartz
import StarSlashCore
import SwiftUI
import UniformTypeIdentifiers

/// A file open in a viewer tab (`EditorTab.viewer`): an image, a PDF or an office file, shown
/// read-only and drawn again when it changes on disk (an export written again).
@MainActor @Observable
final class ViewerFile: Identifiable {
    let id = UUID()
    let url: URL
    let kind: ViewerKind
    let workspaceID: UUID
    /// Goes up each time the file changes on disk; the viewer draws it again.
    private(set) var revision = 0

    init(url: URL, kind: ViewerKind, workspaceID: UUID) {
        self.url = url
        self.kind = kind
        self.workspaceID = workspaceID
    }

    var displayName: String { url.lastPathComponent }

    var symbol: String {
        switch kind {
        case .image: "photo"
        case .pdf: "doc.richtext"
        case .quickLook: "doc.text.image"
        }
    }

    func reload() { revision += 1 }
}

/// A viewer tab's content: the file drawn by the view for its kind, and a bar with what it is
/// (pixel size or pages, file size) and what can be done with it.
struct FileViewerView: View {
    @Environment(WorkspaceModel.self) private var model
    let file: ViewerFile
    @State private var image = ImageCanvas()
    @State private var pdf = PDFCanvas()

    var body: some View {
        let exists = FileManager.default.fileExists(atPath: file.url.path)
        VStack(spacing: 0) {
            if !exists {
                missing
            } else {
                switch file.kind {
                case .image: ImageViewer(canvas: image, file: file, revision: file.revision)
                case .pdf: PDFViewer(canvas: pdf, file: file, revision: file.revision)
                case .quickLook: QuickLookViewer(url: file.url, revision: file.revision)
                }
            }
            bar(exists: exists)
        }
        .background(Color.themeDeep)
    }

    private var missing: some View {
        VStack(spacing: 6) {
            Text("“\(file.displayName)” is no longer there").foregroundStyle(.secondary)
            Text(file.url.deletingLastPathComponent().path).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
            Button("Close Tab") { model.closeViewer(file.id) }.padding(.top, 6)
        }
        .font(model.settings.font(12))
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func bar(exists: Bool) -> some View {
        HStack(spacing: 10) {
            Text(exists ? details : "Missing").foregroundStyle(Color.themeStatusText).lineLimit(1)
            Spacer()
            if exists, file.kind == .image {
                Button("Fit") { image.fit() }
                    .help("Fit the image in the window")
                Button("Actual Size") { image.actualSize() }
                    .help("One image pixel per point")
            }
            if exists, file.kind == .pdf {
                Button("Fit") { pdf.fit() }
                    .help("Fit the page width in the window")
            }
            Button { NSWorkspace.shared.open(file.url) } label: { Image(systemName: "arrow.up.forward.app") }
                .help("Open With Default App")
                .disabled(!exists)
            Button { NSWorkspace.shared.activateFileViewerSelecting([file.url]) } label: { Image(systemName: "folder") }
                .help("Reveal in Finder")
        }
        .buttonStyle(.borderless)
        .font(model.settings.font(11))
        .foregroundStyle(Color.themeIcon)
        .padding(.horizontal, 12)
        .frame(height: 26 * model.settings.zoom)
        .background(Color.themeBackground)
        .overlay(alignment: .top) { Rectangle().fill(Color.themePaneBorder.opacity(Workbench.native ? 0.6 : 1)).frame(height: 1) }
    }

    /// "1920 × 1080 px · 245 KB", "12 pages · 1.2 MB", "Word document · 80 KB".
    private var details: String {
        _ = file.revision
        var parts: [String] = []
        switch file.kind {
        case .image:
            if let size = image.pixelSize { parts.append("\(Int(size.width)) × \(Int(size.height)) px") }
        case .pdf:
            if let pages = pdf.pageCount { parts.append(pages == 1 ? "1 page" : "\(pages) pages") }
        case .quickLook:
            if let type = UTType(filenameExtension: file.url.pathExtension), let name = type.localizedDescription {
                parts.append(name)
            }
        }
        if let bytes = (try? file.url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize {
            parts.append(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: Images

/// An image in a scroll view that zooms (pinch, or Fit and Actual Size), centred while it is
/// smaller than the view, on a checkerboard that shows where it is transparent.
@MainActor @Observable
final class ImageCanvas {
    @ObservationIgnored let scrollView: NSScrollView = {
        let scroll = NSScrollView()
        scroll.contentView = CenteringClipView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.allowsMagnification = true
        scroll.minMagnification = 0.02
        scroll.maxMagnification = 32
        scroll.drawsBackground = false
        return scroll
    }()
    @ObservationIgnored private let imageView: NSImageView = {
        let view = NSImageView()
        view.imageScaling = .scaleAxesIndependently
        view.animates = true
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor(patternImage: ImageCanvas.checkerboard).cgColor
        return view
    }()
    /// The image's size in pixels, nil until it loads (or when it cannot).
    private(set) var pixelSize: CGSize?
    /// Fitting follows the view's size until the user zooms.
    @ObservationIgnored private var fitting = true
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    init() {
        scrollView.documentView = imageView
        scrollView.postsFrameChangedNotifications = true
        observers.append(NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification, object: scrollView, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if self?.fitting == true { self?.fit() } }
            })
        observers.append(NotificationCenter.default.addObserver(
            forName: NSScrollView.didEndLiveMagnifyNotification, object: scrollView, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.fitting = false }
            })
    }

    func load(_ url: URL) {
        guard let image = NSImage(contentsOf: url), let rep = image.representations.first else {
            imageView.image = nil
            pixelSize = nil
            return
        }
        // One image pixel per point at 100 %, as a browser shows it.
        let size = CGSize(width: rep.pixelsWide > 0 ? rep.pixelsWide : Int(image.size.width),
                          height: rep.pixelsHigh > 0 ? rep.pixelsHigh : Int(image.size.height))
        image.size = size
        imageView.image = image
        imageView.frame = CGRect(origin: .zero, size: size)
        pixelSize = size
        if fitting { fit() }
    }

    /// The whole image in view, never enlarged beyond 100 %.
    func fit() {
        fitting = true
        guard let size = pixelSize, size.width > 0, size.height > 0 else { return }
        let visible = scrollView.frame.size
        guard visible.width > 0, visible.height > 0 else { return }
        let scale = min(visible.width / size.width, visible.height / size.height, 1)
        scrollView.magnification = max(scale, scrollView.minMagnification)
    }

    func actualSize() {
        fitting = false
        scrollView.magnification = 1
    }

    /// 8-pt squares in two dark greys.
    private static let checkerboard: NSImage = {
        let image = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { rect in
            NSColor(white: 0.26, alpha: 1).setFill()
            rect.fill()
            NSColor(white: 0.21, alpha: 1).setFill()
            NSRect(x: 0, y: 0, width: 8, height: 8).fill()
            NSRect(x: 8, y: 8, width: 8, height: 8).fill()
            return true
        }
        return image
    }()
}

/// Keeps a document smaller than the scroll view in its middle.
private final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposedBounds)
        guard let document = documentView else { return rect }
        if rect.width > document.frame.width { rect.origin.x = (document.frame.width - rect.width) / 2 }
        if rect.height > document.frame.height { rect.origin.y = (document.frame.height - rect.height) / 2 }
        return rect
    }
}

private struct ImageViewer: NSViewRepresentable {
    let canvas: ImageCanvas
    let file: ViewerFile
    let revision: Int

    func makeNSView(context: Context) -> NSScrollView {
        canvas.load(file.url)
        context.coordinator.revision = revision
        return canvas.scrollView
    }

    func updateNSView(_ view: NSScrollView, context: Context) {
        guard context.coordinator.revision != revision else { return }
        context.coordinator.revision = revision
        canvas.load(file.url)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator { var revision = 0 }
}

// MARK: PDF

/// A PDF in PDFKit's view: pages one under the other, fitted to the width until the user zooms,
/// text that can be selected and copied. Links follow the app's rules for untrusted content.
@MainActor @Observable
final class PDFCanvas: NSObject, PDFViewDelegate {
    @ObservationIgnored let view: PDFView = {
        let view = PDFView()
        view.displayMode = .singlePageContinuous
        view.displaysPageBreaks = true
        view.autoScales = true
        view.backgroundColor = AppTheme.backgroundDeep
        return view
    }()
    private(set) var pageCount: Int?
    /// Where a link to a local file goes (`WorkspaceModel.openLinkedFile`).
    @ObservationIgnored var openFile: ((URL) -> Void)?

    override init() {
        super.init()
        view.delegate = self
    }

    /// Loads the file; when it is loaded again (written again), the page shown stays.
    func load(_ url: URL) {
        let page = view.currentPage.flatMap { view.document?.index(for: $0) }
        guard let document = PDFDocument(url: url) else {
            view.document = nil
            pageCount = nil
            return
        }
        view.document = document
        pageCount = document.pageCount
        if let page, page < document.pageCount, let target = document.page(at: page) { view.go(to: target) }
    }

    func fit() {
        view.autoScales = true
    }

    /// A web link opens in the browser and a local file as a link in a note does; other schemes
    /// (and links that could run something) do nothing here.
    nonisolated func pdfViewWillClick(onLink sender: PDFView, with url: URL) {
        MainActor.assumeIsolated {
            switch url.scheme?.lowercased() {
            case "http", "https", "mailto": NSWorkspace.shared.open(url)
            case "file": openFile?(url)
            default: NSSound.beep()
            }
        }
    }
}

private struct PDFViewer: NSViewRepresentable {
    @Environment(WorkspaceModel.self) private var model
    let canvas: PDFCanvas
    let file: ViewerFile
    let revision: Int

    func makeNSView(context: Context) -> PDFView {
        canvas.openFile = { [model] url in model.openLinkedFile(url) }
        canvas.load(file.url)
        context.coordinator.revision = revision
        return canvas.view
    }

    func updateNSView(_ view: PDFView, context: Context) {
        guard context.coordinator.revision != revision else { return }
        context.coordinator.revision = revision
        canvas.load(file.url)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator { var revision = 0 }
}

// MARK: Office files

/// Word, PowerPoint, Excel, Pages, Keynote, Numbers and RTF, drawn by Quick Look out of process
/// (as the Space bar in Finder): read-only, nothing in the file runs here.
private struct QuickLookViewer: NSViewRepresentable {
    let url: URL
    let revision: Int

    func makeNSView(context: Context) -> QLPreviewView {
        let view: QLPreviewView = QLPreviewView(frame: .zero, style: .normal)
        view.shouldCloseWithWindow = false
        view.previewItem = url as NSURL
        context.coordinator.revision = revision
        return view
    }

    func updateNSView(_ view: QLPreviewView, context: Context) {
        if (view.previewItem as? NSURL) as URL? != url {
            view.previewItem = url as NSURL
        } else if context.coordinator.revision != revision {
            view.refreshPreviewItem()
        }
        context.coordinator.revision = revision
    }

    static func dismantleNSView(_ view: QLPreviewView, coordinator: Coordinator) {
        view.close()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator { var revision = 0 }
}
