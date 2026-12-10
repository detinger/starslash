import Foundation

/// Files the app shows read-only in a viewer tab instead of opening them as text: the images,
/// PDFs and office files that notes link to or are exported to. SVG and HTML are text, which the
/// editor opens (an SVG or a page is never run or drawn from a viewer tab); audio and video stay
/// with their apps.
public enum ViewerKind: String, Sendable, Equatable, CaseIterable {
    /// Drawn by AppKit (ImageIO).
    case image
    /// Shown by PDFKit: pages, zoom, text selection.
    case pdf
    /// Drawn by Quick Look out of process, as the Space bar in Finder: Word, PowerPoint, Excel,
    /// Pages, Keynote, Numbers, RTF.
    case quickLook

    /// The kind for a file, by its extension; nil for a file the editor opens or that stays with
    /// its own app.
    public init?(url: URL) {
        guard let kind = Self.byExtension[url.pathExtension.lowercased()] else { return nil }
        self = kind
    }

    static let byExtension: [String: ViewerKind] = {
        var table: [String: ViewerKind] = ["pdf": .pdf]
        for ext in ["png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "avif", "tif", "tiff", "bmp", "ico"] {
            table[ext] = .image
        }
        for ext in ["docx", "doc", "dotx", "pptx", "ppt", "potx", "xlsx", "xls", "pages", "key", "numbers", "rtf"] {
            table[ext] = .quickLook
        }
        return table
    }()
}
