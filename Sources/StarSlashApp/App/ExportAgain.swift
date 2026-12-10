import AppKit
import StarSlashCore

/// File ▸ Export Again (⌥⇧⌘X): the document's last export from the Export pane, repeated with
/// the same formats, style, engine and files, replacing those files (they are the export's own
/// output). Remembered per document on this Mac: one entry for each format it wrote. A Marp
/// deck's are its slides (PDF, HTML) and its Word handout, as the pane writes them for a deck.
extension WorkspaceModel {
    struct LastExport: Codable, Equatable {
        var format: ExportFormat
        var styleName: String?
        var engine: PDFEngine
        var outputPath: String
        var date = Date()
    }

    private static let lastExportsKey = "export.lastSetsByDocument"
    /// One export per document, before an export could write several formats.
    private static let earlierLastExportsKey = "export.lastByDocument"

    static func loadLastExports() -> [String: [LastExport]] {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: lastExportsKey),
           let decoded = try? JSONDecoder().decode([String: [LastExport]].self, from: data) {
            return decoded
        }
        if let data = defaults.data(forKey: earlierLastExportsKey),
           let decoded = try? JSONDecoder().decode([String: LastExport].self, from: data) {
            return decoded.mapValues { [$0] }
        }
        return [:]
    }

    func rememberExport(_ request: ExportRequest) {
        rememberExports([request])
    }

    /// `requests` (one document's) become its last export.
    func rememberExports(_ requests: [ExportRequest]) {
        guard let source = requests.first?.sourceURL else { return }
        lastExports[source.standardizedFileURL.path] = requests.map {
            LastExport(format: $0.format, styleName: $0.styleName, engine: $0.pdfEngine, outputPath: $0.outputURL.path)
        }
        // Only the 200 most recent documents.
        if lastExports.count > 200,
           let oldest = lastExports.min(by: { ($0.value.first?.date ?? .distantPast) < ($1.value.first?.date ?? .distantPast) })?.key {
            lastExports[oldest] = nil
        }
        if let data = try? JSONEncoder().encode(lastExports) { UserDefaults.standard.set(data, forKey: Self.lastExportsKey) }
    }

    var canExportAgain: Bool {
        guard let session = activeSession, !isExportingAgain else { return false }
        return lastExports[session.url.standardizedFileURL.path]?.isEmpty == false
    }

    func exportAgain() {
        guard let session = activeSession else { return }
        guard let last = lastExports[session.url.standardizedFileURL.path], !last.isEmpty else {
            showExport()
            return
        }
        guard !isExportingAgain else { NSSound.beep(); return }
        let text = session.text
        let requests = last.map { entry in
            ExportRequest(sourceURL: session.url, sourceText: text, format: entry.format, styleName: entry.styleName,
                          pdfEngine: entry.engine, outputURL: URL(fileURLWithPath: entry.outputPath), overwrite: true)
        }
        let library = styleLibrary
        // A Marp deck: its slides and handout, as the Export pane writes them for a deck.
        let deck = activeDeckTheme != nil
        isExportingAgain = true
        log("Exporting “\(session.displayName)” again to \(last.map(\.outputPath).joined(separator: ", "))…")
        Task {
            defer { isExportingAgain = false }
            for request in requests {
                do {
                    if deck {
                        _ = try await exportDeck(request)
                        continue
                    }
                    let prepared = try await Task.detached { try PandocExporter.prepare(request, library: library) }.value
                    log("$ \(prepared.displayCommand)")
                    let outcome = try await PandocExporter.run(prepared)
                    if !outcome.log.isEmpty { log(outcome.log) }
                    log("Exported \(outcome.outputURL.path) in \(outcome.duration.formatted(.units(allowed: [.seconds, .milliseconds], width: .abbreviated)))")
                } catch ExportError.cancelled {
                    log("Export cancelled.")
                    return
                } catch {
                    // The other formats still run.
                    log(error.localizedDescription, error: true)
                    showError("Couldn’t export “\(session.displayName)” again as \(deck ? request.format.deckDisplayName : request.format.displayName)", error)
                }
            }
        }
    }
}
