import Foundation

/// File ▸ New from Template: Markdown files in a templates folder (this Mac's, and each
/// workspace folder's `.starslash/templates`) copied into a new document with a few
/// placeholders filled in. Templates are plain text: nothing in them runs.
public enum DocumentTemplates {
    public struct Template: Sendable, Hashable, Identifiable {
        /// The file name without its extension.
        public var name: String
        public var url: URL
        public var id: URL { url }
    }

    /// Templates on this Mac: `~/Library/Application Support/<app>/Templates`.
    public static var userFolder: URL {
        AppPaths.applicationSupport.appendingPathComponent("Templates", isDirectory: true)
    }

    /// A workspace folder's templates: `<root>/.starslash/templates`.
    public static func workspaceFolder(root: URL) -> URL {
        root.appendingPathComponent(Branding.projectConfigDirectoryName, isDirectory: true)
            .appendingPathComponent("templates", isDirectory: true)
    }

    static let extensions: Set<String> = ["md", "markdown", "txt"]

    /// The templates in `folders` (Markdown and text files directly inside, not hidden), sorted by
    /// name; a name in an earlier folder hides the same name in a later one. Missing folders are
    /// skipped. Call off the main actor.
    public static func list(in folders: [URL]) -> [Template] {
        var seen: Set<String> = []
        var result: [Template] = []
        for folder in folders {
            let files = (try? FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])) ?? []
            for url in files where extensions.contains(url.pathExtension.lowercased()) {
                guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
                let name = url.deletingPathExtension().lastPathComponent.precomposedStringWithCanonicalMapping
                guard seen.insert(name.lowercased()).inserted else { continue }
                result.append(Template(name: name, url: url.standardizedFileURL))
            }
        }
        return result.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Fills `{{title}}`, `{{date}}` (2026-12-09), `{{date-long}}` (in the template's `lang:`, e.g.
    /// "9. prosinca 2026." for `hr`; otherwise in the system's language), `{{year}}` and
    /// `{{time}}` (14:05). Other `{{…}}` stay as they are.
    public static func fill(_ text: String, title: String, date: Date, timeZone: TimeZone = .current) -> String {
        guard text.contains("{{") else { return text }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let long = DateFormatter()
        long.timeZone = timeZone
        long.dateStyle = .long
        long.timeStyle = .none
        if let lang = FrontMatter.split(text).0?.value(for: "lang"), !lang.isEmpty {
            long.locale = Locale(identifier: lang.replacingOccurrences(of: "-", with: "_"))
        }
        let values = [
            "title": title,
            "date": String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0),
            "date-long": long.string(from: date),
            "year": String(c.year ?? 0),
            "time": String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0),
        ]
        var result = text
        for (key, value) in values {
            result = result.replacingOccurrences(of: "{{\(key)}}", with: value)
        }
        return result
    }
}
