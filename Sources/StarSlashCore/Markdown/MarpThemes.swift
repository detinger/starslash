import Foundation

/// Custom themes for Marp decks (ADR 0009): the `.css` files in a workspace folder's
/// `.starslash/marp-themes`, and those its `.vscode/settings.json` lists for VS Code's Marp
/// extension (`markdown.marp.themes`), each naming itself with `/* @theme name */` as Marp
/// requires, so a deck's `theme: name` finds it. They are read as text and handed to the preview
/// page, which renders them in the deck's shadow root under the same CSP (nothing remote, no
/// script).
public enum MarpThemes {
    public static let maximumFiles = 32
    public static let maximumBytes = 1 << 20

    /// `.starslash/marp-themes`, relative to a workspace folder.
    public static let folderName = "\(Branding.projectConfigDirectoryName)/marp-themes"

    /// VS Code's settings in a folder, and the Marp extension's key for its themes there.
    public static let vscodeSettingsPath = ".vscode/settings.json"
    public static let vscodeThemesKey = "markdown.marp.themes"

    /// A workspace folder's themes: `<root>/.starslash/marp-themes`.
    public static func folder(root: URL) -> URL {
        root.appendingPathComponent(folderName, isDirectory: true)
    }

    /// The theme CSS of `roots`' folders, folder by folder: those `.vscode/settings.json` lists,
    /// in its order, then `.starslash/marp-themes` by file name (so a theme of the same name there
    /// wins). Regular files only (not symbolic links), at most `maximumFiles`, each at most
    /// `maximumBytes` and UTF-8; others are skipped. Call off the main actor.
    public static func css(in roots: [URL]) -> [String] {
        var result: [String] = []
        for root in roots {
            let listed = (try? FileManager.default.contentsOfDirectory(
                at: folder(root: root), includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey],
                options: [.skipsHiddenFiles])) ?? []
            let files = vscodeThemeFiles(root: root) + listed.sorted { $0.lastPathComponent < $1.lastPathComponent }
            for url in files where url.pathExtension.lowercased() == "css" {
                guard result.count < maximumFiles else { return result }
                guard let data = regularFile(url), let text = String(data: data, encoding: .utf8) else { continue }
                result.append(text)
            }
        }
        return result
    }

    /// The theme CSS a deck can use in `roots`: the style library's themes (`MarpStyleThemes`),
    /// then the folders' own (`css(in:)`), so a folder's theme of the same name wins. Call off
    /// the main actor.
    public static func css(in roots: [URL], library: StyleLibrary?) -> [String] {
        (library.map(MarpStyleThemes.themes(in:)) ?? []).map(\.css) + css(in: roots)
    }

    /// The themes Marp has itself.
    public static let builtInNames = ["default", "gaia", "uncover"]

    /// The name a theme's CSS gives itself (`/* @theme name */`, in its first comment that has one).
    public static func declaredName(in css: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"/\*[^*]*(?:\*(?!/)[^*]*)*?@theme[ \t]+([^\s*]+)"#) else { return nil }
        let text = css as NSString
        guard let match = regex.firstMatch(in: css, range: NSRange(location: 0, length: min(text.length, 4096))) else { return nil }
        return text.substring(with: match.range(at: 1))
    }

    /// A theme a deck can name, for a picker.
    public struct Choice: Equatable, Sendable, Identifiable {
        public enum Source: Equatable, Sendable { case folder, library, marp }
        public var name: String
        public var source: Source
        public var id: String { name }
    }

    /// The themes a deck can name, for a picker: the folders' own (`css(in:)`) first, then the
    /// library's (`MarpStyleThemes`), then Marp's; each name once, as the one that wins when a
    /// deck names it (a folder's over the library's of the same name, as in `css(in:library:)`).
    public static func choices(library: [MarpStyleThemes.Theme], folders: [String]) -> [Choice] {
        let byName: (Choice, Choice) -> Bool = { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        var seen = Set<String>()
        var folder: [Choice] = []
        for css in folders {
            guard let name = declaredName(in: css), seen.insert(name).inserted else { continue }
            folder.append(Choice(name: name, source: .folder))
        }
        let fromLibrary = library.filter { seen.insert($0.name).inserted }.map { Choice(name: $0.name, source: .library) }
        let marp = builtInNames.filter { !seen.contains($0) }.map { Choice(name: $0, source: .marp) }
        return folder.sorted(by: byName) + fromLibrary.sorted(by: byName) + marp
    }

    /// The files `<root>/.vscode/settings.json` lists under `markdown.marp.themes` (comments and
    /// trailing commas allowed, as VS Code allows them): local paths inside the folder only, so
    /// not a URL (nothing is fetched), nor a path that leaves the folder through `..`, an absolute
    /// path or a symbolic link.
    public static func vscodeThemeFiles(root: URL) -> [URL] {
        guard let data = regularFile(root.appendingPathComponent(vscodeSettingsPath)),
              let object = try? JSONSerialization.jsonObject(with: data, options: .json5Allowed) as? [String: Any],
              let entries = object[vscodeThemesKey] as? [String] else { return [] }
        let base = root.resolvingSymlinksInPath().standardizedFileURL.path
        return entries.prefix(maximumFiles).compactMap { entry in
            let entry = entry.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !entry.isEmpty, !entry.contains("://") else { return nil }
            let url = (entry.hasPrefix("/") ? URL(fileURLWithPath: entry) : root.appendingPathComponent(entry)).standardizedFileURL
            guard url.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(base + "/") else { return nil }
            return url
        }
    }

    /// Whether a change on disk at `path` may change a folder's themes: in `.starslash/marp-themes`,
    /// VS Code's settings, or a CSS file (one those may list).
    public static func mayAffectThemes(_ path: String) -> Bool {
        path.contains("/\(folderName)") || path.hasSuffix("/\(vscodeSettingsPath)") || path.lowercased().hasSuffix(".css")
    }

    /// A regular file's bytes (not a symbolic link's), if it is at most `maximumBytes`.
    private static func regularFile(_ url: URL) -> Data? {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isRegularFile == true, values.isSymbolicLink != true, (values.fileSize ?? .max) <= maximumBytes,
              let data = try? Data(contentsOf: url), data.count <= maximumBytes else { return nil }
        return data
    }
}
