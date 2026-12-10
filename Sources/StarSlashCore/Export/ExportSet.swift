import Foundation

/// The formats one Export writes (the Export pane's tick boxes): each file beside the others, the
/// same name with its own extension (`report.pdf`, `report.docx`).
public enum ExportSet {
    /// The ticked formats as kept in the app's defaults: `"pdf,docx"`. Read back in the order the
    /// pane lists them; nothing usable means PDF alone, so at least one is always ticked.
    public static func formats(from stored: String) -> [ExportFormat] {
        let named = Set(stored.split(separator: ",").compactMap { ExportFormat(rawValue: $0.trimmingCharacters(in: .whitespaces)) })
        let formats = ExportFormat.allCases.filter(named.contains)
        return formats.isEmpty ? [.pdf] : formats
    }

    public static func stored(_ formats: [ExportFormat]) -> String {
        ExportFormat.allCases.filter(formats.contains).map(\.rawValue).joined(separator: ",")
    }

    /// `formats` with `format` ticked or not; the last one cannot be unticked.
    public static func setting(_ format: ExportFormat, _ ticked: Bool, in formats: [ExportFormat]) -> [ExportFormat] {
        var set = Set(formats)
        if ticked { set.insert(format) } else if set.count > 1 { set.remove(format) }
        return ExportFormat.allCases.filter(set.contains)
    }

    /// The files of an export: `base` (a path without the extension) with each format's.
    public static func outputs(base: URL, formats: [ExportFormat]) -> [URL] {
        formats.map { base.appendingPathExtension($0.fileExtension) }
    }

    /// The base of the files for a name chosen in a save panel: without the extension when it is
    /// one of the formats' (`report.pdf` → `report`), else as typed (`notes.v2` stays).
    public static func base(forChosen url: URL) -> URL {
        let known = Set(ExportFormat.allCases.map(\.fileExtension))
        return known.contains(url.pathExtension.lowercased()) ? url.deletingPathExtension() : url
    }

    /// The default base: the document's own name, beside it.
    public static func defaultBase(for source: URL) -> URL {
        source.deletingPathExtension()
    }
}
