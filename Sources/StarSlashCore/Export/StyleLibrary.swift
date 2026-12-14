import Foundation

/// The export styles: the app's own (built in, `Resources/Styles`, ADR 0010) and the user's
/// folder on top of them; a style in the user's folder replaces a built-in one of the same name.
/// Each folder is in the `mdx` layout (~/dotfiles/mdx):
///
///     <root>/mdx.lua                 shared Pandoc Lua filter
///     <root>/template.html           shared HTML template (optional)
///     <root>/styles/<name>/style.tex       PDF (LaTeX header)
///     <root>/styles/<name>/reference.docx  DOCX
///     <root>/styles/<name>/style.css       HTML and preview
///     <root>/styles/<name>/template.html   per-style HTML template (optional)
///     <root>/styles/<name>/highlight.theme code colours (optional)
///     <root>/styles/<name>/mermaid.json    diagram colours (optional)
///
/// or, for the user's folder, just the style folders (`<root>/<name>/style.css` …); a style there
/// without a filter or template of its folder's uses the built-in ones.
///
/// StarSlash reads these files; it never modifies them.
public struct StyleLibrary: Sendable, Equatable {
    /// Lowest precedence first: a later folder's style replaces an earlier one's of the same name.
    public var folders: [StyleFolder]

    /// One folder of styles (tests, a library named on the command line without the built-ins).
    public init(root: URL) { folders = [StyleFolder(root: root, origin: .user)] }

    public init(folders: [StyleFolder]) { self.folders = folders }

    public static let environmentKey = "STARSLASH_STYLE_LIBRARY"
    public static let defaultStyleEnvironmentKey = "MDX_STYLE"
    /// The settings.json key of the user's styles folder (empty: the default one).
    public static let folderSettingKey = "export.stylesFolder"

    /// The built-in styles, and the user's folder on top: `explicit` (the command line's
    /// `--style-library`) → $STARSLASH_STYLE_LIBRARY → `setting` (Settings ▸ Export) →
    /// `defaultUserFolder()`. Nil only when there is neither (a build without its resources).
    public static func discover(explicit: String? = nil, setting: String? = nil,
                                environment: [String: String] = ProcessInfo.processInfo.environment) -> StyleLibrary? {
        var folders: [StyleFolder] = []
        if let builtIn = builtInFolder() { folders.append(builtIn) }
        folders.append(StyleFolder(root: userFolderURL(explicit: explicit, setting: setting, environment: environment),
                                   origin: .user))
        let library = StyleLibrary(folders: folders)
        return library.isValid ? library : nil
    }

    /// The styles folder Settings has saved (settings.json in Application Support), for the
    /// command-line tool; nil when none is set or the file can't be read.
    public static func savedFolderSetting(settingsFolder: URL = AppPaths.applicationSupport) -> String? {
        let url = settingsFolder.appendingPathComponent(SettingsFile.fileName)
        guard let data = try? Data(contentsOf: url), let (file, _, _) = try? SettingsFile.decode(data),
              let path = file[folderSettingKey]?.text, !path.isEmpty else { return nil }
        return path
    }

    /// The user's styles folder, whether or not it exists yet.
    public static func userFolderURL(explicit: String? = nil, setting: String? = nil,
                                     environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        for path in [explicit, environment[environmentKey], setting] {
            if let path, !path.trimmingCharacters(in: .whitespaces).isEmpty {
                return URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
            }
        }
        return defaultUserFolder()
    }

    /// `~/Library/Application Support/<app>/Styles`. Nothing else is looked for: a library
    /// elsewhere (such as the `mdx` tool's ~/dotfiles/mdx) is used once Settings names it.
    public static func defaultUserFolder() -> URL {
        AppPaths.applicationSupport.appendingPathComponent("Styles", isDirectory: true)
    }

    /// The styles built into the app: `Contents/Resources/Styles` of the app (also for its
    /// command-line tool in `Contents/Helpers`, through a link too), or the source tree's
    /// `Resources/Styles` in a development build.
    public static func builtInFolder() -> StyleFolder? {
        var candidates: [URL] = []
        if let resources = Bundle.main.resourceURL { candidates.append(resources.appendingPathComponent("Styles")) }
        if let executable = Bundle.main.executableURL?.resolvingSymlinksInPath() {
            candidates.append(executable.deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Resources/Styles"))
        }
        // Debug builds and tests run from the repository: <repo>/Sources/StarSlashCore/Export/
        // StyleLibrary.swift → <repo>/Resources/Styles. Not in a release: #filePath is the
        // source's path on the Mac that built it.
        #if DEBUG
        var repo = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { repo.deleteLastPathComponent() }
        candidates.append(repo.appendingPathComponent("Resources/Styles"))
        #endif
        return candidates.lazy.map { StyleFolder(root: $0, origin: .builtIn) }.first { $0.isValid }
    }

    public var builtIn: StyleFolder? { folders.first { $0.origin == .builtIn } }
    public var userFolder: StyleFolder? { folders.last { $0.origin == .user } }

    /// The user's folder, else the built-in one (what `starslash styles` reports).
    public var root: URL {
        if let user = userFolder, user.isValid { return user.root }
        return builtIn?.root ?? folders.last?.root ?? URL(fileURLWithPath: "/")
    }
    public var stylesDirectory: URL { folders.last?.stylesDirectory ?? root }
    /// The filter of the folder on top that has one.
    public var luaFilter: URL? { folders.reversed().lazy.compactMap(\.luaFilter).first }
    public var sharedHTMLTemplate: URL? { folders.reversed().lazy.compactMap(\.sharedHTMLTemplate).first }
    /// StarSlash's own filter (`starslash.lua`: the document's `footer:`), run after mdx.lua.
    public var appFilter: URL? { builtIn.flatMap { existing($0.root.appendingPathComponent("starslash.lua")) } }

    public var isValid: Bool { folders.contains(where: \.isValid) }

    public func styles() -> [ExportStyle] {
        let fallbackFilter = builtIn?.luaFilter, fallbackTemplate = builtIn?.sharedHTMLTemplate
        var byName: [String: ExportStyle] = [:]
        for folder in folders {
            for var style in folder.styles() {
                if style.luaFilter == nil { style.luaFilter = fallbackFilter }
                if style.sharedTemplate == nil { style.sharedTemplate = fallbackTemplate }
                style.appFilter = appFilter
                byName[style.name] = style
            }
        }
        return byName.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    public func style(named name: String) -> ExportStyle? {
        guard !name.isEmpty, !name.contains("/"), !name.hasPrefix(".") else { return nil }
        return styles().first { $0.name == name }
    }

    /// Same precedence as `mdx`: explicit → note's `mdx-style:` → $MDX_STYLE → corporate.
    /// Lenient variant for pickers: an unknown name falls back instead of failing. Use
    /// `resolve(explicit:frontMatter:environment:)` when exporting.
    public func resolveStyle(explicit: String?, frontMatter: FrontMatter?,
                             environment: [String: String] = ProcessInfo.processInfo.environment) -> ExportStyle? {
        if let explicit { return style(named: explicit) }
        if let fromNote = Self.noteStyleName(frontMatter), let s = style(named: fromNote) { return s }
        return style(named: Self.defaultStyleName(environment: environment)) ?? styles().first
    }

    /// Where the chosen style came from (for diagnostics and `--json`).
    public enum StyleSource: String, Sendable, Codable {
        case explicit, frontMatter = "front-matter", environment, builtInDefault = "default"
    }

    /// Strict resolution with `mdx` semantics: a named style that does not exist is an error,
    /// whether it came from the caller, the note's `mdx-style:` or $MDX_STYLE. Only a library
    /// without the built-in default `corporate` falls back to its first style.
    public func resolve(explicit: String?, frontMatter: FrontMatter?,
                        environment: [String: String] = ProcessInfo.processInfo.environment) throws -> (style: ExportStyle, source: StyleSource) {
        let available = styles()
        func named(_ name: String) throws -> ExportStyle {
            guard let s = style(named: name) else { throw ExportError.unknownStyle(name, available: available.map(\.name)) }
            return s
        }
        if let explicit, !explicit.isEmpty { return (try named(explicit), .explicit) }
        if let fromNote = Self.noteStyleName(frontMatter) { return (try named(fromNote), .frontMatter) }
        if let env = environment[Self.defaultStyleEnvironmentKey], !env.isEmpty { return (try named(env), .environment) }
        if let s = style(named: Self.builtInDefaultStyle) ?? available.first { return (s, .builtInDefault) }
        throw ExportError.unknownStyle(Self.builtInDefaultStyle, available: [])
    }

    public static let builtInDefaultStyle = "corporate"

    /// `mdx`'s default: $MDX_STYLE if set and non-empty, else corporate.
    public static func defaultStyleName(environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        if let env = environment[defaultStyleEnvironmentKey], !env.isEmpty { return env }
        return builtInDefaultStyle
    }

    /// The note's `mdx-style:` value as `mdx` reads it: quotes and whitespace removed.
    static func noteStyleName(_ frontMatter: FrontMatter?) -> String? {
        guard let raw = frontMatter?.value(for: "mdx-style") else { return nil }
        let cleaned = raw.filter { !$0.isWhitespace && $0 != "\"" && $0 != "'" }
        return cleaned.isEmpty ? nil : cleaned
    }

    private func existing(_ url: URL) -> URL? {
        FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
}

/// One folder of styles, in the `mdx` layout (`<root>/styles/<name>`) or holding the style
/// folders themselves.
public struct StyleFolder: Sendable, Equatable {
    public enum Origin: String, Sendable, Codable { case builtIn = "built-in", user }

    public var root: URL
    public var origin: Origin

    public init(root: URL, origin: Origin) {
        self.root = root.standardizedFileURL
        self.origin = origin
    }

    private static func isDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    /// `<root>/styles` in the mdx layout, else the folder itself.
    public var stylesDirectory: URL {
        let styles = root.appendingPathComponent("styles", isDirectory: true)
        return Self.isDirectory(styles) || origin == .builtIn ? styles : root
    }

    public var exists: Bool { Self.isDirectory(root) }
    public var isValid: Bool { Self.isDirectory(stylesDirectory) }
    public var luaFilter: URL? { existing(root.appendingPathComponent("mdx.lua")) }
    public var sharedHTMLTemplate: URL? { existing(root.appendingPathComponent("template.html")) }

    /// The style folders: in the mdx layout every folder in `styles/`; otherwise the folders with
    /// a style.tex, reference.docx or style.css.
    public func styles() -> [ExportStyle] {
        let directory = stylesDirectory
        let mdxLayout = directory != root
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        return entries
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            // Rebuilt from the folder so paths stay as given (contentsOfDirectory may resolve
            // /var → /private/var, which would mix two spellings in one command line).
            .map { ExportStyle(name: $0.lastPathComponent,
                               directory: directory.appendingPathComponent($0.lastPathComponent, isDirectory: true),
                               origin: origin, luaFilter: luaFilter, sharedTemplate: sharedHTMLTemplate) }
            .filter { mdxLayout || !$0.supportedFormats.isEmpty }
    }

    private func existing(_ url: URL) -> URL? {
        FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
}

public struct ExportStyle: Sendable, Equatable, Hashable, Identifiable {
    public var id: String { name }
    public var name: String
    public var directory: URL
    /// Built into the app, or the user's.
    public var origin: StyleFolder.Origin = .user
    /// Its folder's mdx.lua, else the built-in one.
    public var luaFilter: URL?
    var sharedTemplate: URL?
    /// StarSlash's own filter, run after `luaFilter` (`StyleLibrary.appFilter`).
    public var appFilter: URL?

    init(name: String, directory: URL, origin: StyleFolder.Origin = .user, luaFilter: URL? = nil,
         sharedTemplate: URL? = nil, appFilter: URL? = nil) {
        self.name = name
        self.directory = directory
        self.origin = origin
        self.luaFilter = luaFilter
        self.sharedTemplate = sharedTemplate
        self.appFilter = appFilter
    }

    /// The Lua filters of an export with this style, in order.
    public var luaFilters: [URL] { [luaFilter, appFilter].compactMap { $0 } }

    private func file(_ name: String) -> URL? {
        let url = directory.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    public var latexHeader: URL? { file("style.tex") }
    public var referenceDocx: URL? { file("reference.docx") }
    public var css: URL? { file("style.css") }
    public var htmlTemplate: URL? { file("template.html") ?? sharedTemplate }
    public var highlightTheme: URL? { file("highlight.theme") }
    public var mermaidConfig: URL? { file("mermaid.json") }
    /// The colours and fonts the style's Word reference is made from; also its Marp theme's
    /// (`MarpStyleThemes`).
    public var docxConfig: URL? { file("docx.json") }

    public func supports(_ format: ExportFormat) -> Bool {
        switch format {
        case .pdf: latexHeader != nil
        case .docx: referenceDocx != nil
        case .html: css != nil
        }
    }

    public var supportedFormats: [ExportFormat] { ExportFormat.allCases.filter(supports) }
}
