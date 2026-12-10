import AppKit
import StarSlashCore

/// Edit ▸ Copy as Rich Text (⌥⇧⌘C): the selection, or the whole document, converted by the local
/// Pandoc (`MarkdownToRichText`) and put on the clipboard as HTML and RTF, with the Markdown as
/// plain text, for Mail, Word, Pages or a web form.
extension WorkspaceModel {
    func copyAsRichText() {
        guard let session = activeSession else { return }
        let selected = editors.selectedText(in: session) ?? ""
        let document = session.text
        let markdown = MarkdownToRichText.source(selection: selected.isEmpty ? document : selected, document: document)
        let plain = selected.isEmpty ? document : selected
        let url = session.url
        Task {
            do {
                let output = try await MarkdownToRichText.convert(markdown, documentURL: url)
                let html = output.html
                let item = NSPasteboardItem()
                item.setString(Self.page(html, fontFamily: nil), forType: .html)
                if let rtf = Self.rtf(fromHTML: html, baseURL: url.deletingLastPathComponent()) { item.setData(rtf, forType: .rtf) }
                item.setString(plain, forType: .string)
                NSPasteboard.general.clearContents()
                NSPasteboard.general.writeObjects([item])
                log("Copied \(selected.isEmpty ? "the document" : "the selection") as rich text.")
                if !output.citeprocBlocked.isEmpty { log(Citations.remoteResourcesMessage(output.citeprocBlocked), error: true) }
            } catch {
                showError("Couldn’t copy as rich text", error)
            }
        }
    }

    private static func page(_ body: String, fontFamily: String?) -> String {
        let style = fontFamily.map { "<style>body { font-family: \($0); font-size: 13px; }</style>" } ?? ""
        return "<!DOCTYPE html><html><head><meta charset=\"utf-8\">\(style)</head><body>\(body)</body></html>"
    }

    /// RTF through AppKit's HTML import, which shows neither MathML (the TeX source is used) nor
    /// remote images (dropped, so that the import downloads nothing).
    private static func rtf(fromHTML html: String, baseURL: URL) -> Data? {
        var body = html
        body = replacing(#"<math\b[^>]*>.*?<annotation encoding="application/x-tex">(.*?)</annotation>.*?</math>"#, in: body, with: "$1")
        body = replacing(#"<img\b[^>]*\bsrc="(?:https?:)?//[^"]*"[^>]*>"#, in: body, with: "")
        let data = Data(page(body, fontFamily: "Helvetica, sans-serif").utf8)
        guard let text = try? NSAttributedString(
            data: data,
            options: [.documentType: NSAttributedString.DocumentType.html,
                      .characterEncoding: String.Encoding.utf8.rawValue,
                      .baseURL: baseURL],
            documentAttributes: nil) else { return nil }
        return try? text.data(from: NSRange(location: 0, length: text.length),
                              documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
    }

    private static func replacing(_ pattern: String, in text: String, with template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else { return text }
        return regex.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length), withTemplate: template)
    }
}
