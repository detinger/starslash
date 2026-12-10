import Foundation

/// What citeproc would download. With `--citeproc` Pandoc fetches a style (`csl:` or
/// `citation-style:`), bibliography or abbreviations file named by URL, and the parent of a
/// dependent style when it finds no local copy of the parent. The app downloads nothing
/// (AGENTS.md), so before a run with citeproc it asks Pandoc's Markdown reader for the document's
/// metadata, which fetches nothing and sees what citeproc will see (every metadata block, YAML
/// aliases, tags, block scalars and escapes, values read as Markdown), and leaves citeproc off,
/// or refuses the export, when this finds anything, or cannot tell. `Citations.remoteResources`
/// is the quick check on the front matter alone, before Pandoc runs.
public enum CiteprocResources {
    public struct Found: Sendable, Equatable {
        /// The URLs citeproc would fetch.
        public var urls: [String] = []
        /// Local dependent styles whose parent style would be fetched.
        public var dependentStyles: [String] = []
        /// The metadata, or a style, could not be read: citeproc might download something.
        public var unreadable: String?
        public var isEmpty: Bool { urls.isEmpty && dependentStyles.isEmpty && unreadable == nil }

        public init(urls: [String] = [], dependentStyles: [String] = [], unreadable: String? = nil) {
            self.urls = urls
            self.dependentStyles = dependentStyles
            self.unreadable = unreadable
        }

        /// Why citeproc does not run, and what to do.
        public var reason: String {
            var parts: [String] = []
            if !urls.isEmpty {
                parts.append("citeproc would download \(urls.map { "“\($0)”" }.joined(separator: ", ")) from the web, "
                             + "and the app downloads nothing. Download the file and name the local copy.")
            }
            for style in dependentStyles {
                parts.append("“\(style)” is a dependent style: put its parent style in the document's folder.")
            }
            if let unreadable { parts.append("\(unreadable), so it is not known whether citeproc would download anything.") }
            return parts.joined(separator: " ")
        }
    }

    static let keys = ["csl", "citation-style", "bibliography", "citation-abbreviations"]

    /// A Lua filter that drops the document's blocks: only the metadata is wanted, and a deeply
    /// nested body could not be read as JSON.
    static let metadataOnlyFilter = "function Pandoc(d) d.blocks = {} return d end\n"

    /// Reads `input` (a Markdown file, in a staging folder of its own) with Pandoc's reader, run
    /// as the export runs it (cwd = `workingDirectory`), and returns what citeproc would download.
    public static func check(pandoc: URL, input: URL, workingDirectory: URL, environment: [String: String],
                             timeout: Duration = .seconds(60)) async throws -> Found {
        let filter = input.deletingLastPathComponent().appendingPathComponent("starslash-metadata-only.lua")
        try Data(metadataOnlyFilter.utf8).write(to: filter)
        defer { try? FileManager.default.removeItem(at: filter) }
        let arguments = ["--from=markdown", "--to=json", "--lua-filter=\(filter.path)", "--", input.path]
        let result = try await ProcessRunner.run(executable: pandoc, arguments: arguments,
                                                 currentDirectory: workingDirectory, environment: environment, timeout: timeout)
        if result.wasCancelled || Task.isCancelled { throw ExportError.cancelled }
        if result.timedOut { throw ExportError.timedOut }
        guard result.exitCode == 0 else {
            throw ExportError.pandocFailed(exitCode: result.exitCode, log: result.stderrText,
                                           command: ([pandoc.path] + arguments).joined(separator: " "))
        }
        return found(inJSON: result.stdout, workingDirectory: workingDirectory,
                     dataDirectory: userDataDirectory(environment: environment))
    }

    /// From Pandoc's JSON output: the citeproc keys' values that are URLs, and the local
    /// dependent styles whose parent is a URL with no local copy where Pandoc looks for one.
    /// Output that cannot be read counts as a problem, not as nothing to download.
    static func found(inJSON data: Data, workingDirectory: URL, dataDirectory: URL?) -> Found {
        guard let document = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let meta = document["meta"] as? [String: Any] else {
            return Found(unreadable: "The document's metadata could not be read")
        }
        var result = Found()
        func note(_ url: String) { if !result.urls.contains(url) { result.urls.append(url) } }
        for key in keys {
            guard let value = meta[key] else { continue }
            for text in values(value) + leafStrings(value) where Citations.isRemote(text) { note(text) }
        }
        // The style: what `csl` or `citation-style` names, or else the data folder's default.csl.
        var styles: [(name: String, contents: Data?)] = []
        for key in ["csl", "citation-style"] {
            for style in meta[key].map(values) ?? [] where !style.isEmpty && !Citations.isRemote(style) {
                styles.append((style, localStyle(style, workingDirectory: workingDirectory, dataDirectory: dataDirectory)))
            }
        }
        // Pandoc reads text from `csl` (else `citation-style`); a value that gives none (absent,
        // true, a map, a list) leaves it with default.csl.
        let named = meta["csl"] ?? meta["citation-style"]
        let namedType = (named as? [String: Any])?["t"] as? String
        let namesText = ["MetaString", "MetaInlines", "MetaBlocks"].contains(namedType ?? "")
            && named.map(values)?.contains(where: { !$0.isEmpty }) == true
        if !namesText, let dataDirectory {
            let fallback = dataDirectory.appendingPathComponent("default.csl")
            if FileManager.default.fileExists(atPath: fallback.path) { styles.append(("default.csl", readStyle(fallback))) }
        }
        for (style, contents) in styles {
            guard let contents else {
                // Not found: Pandoc stops with an error. A data: URI not decoded here might be there.
                if style.hasPrefix("data:") { result.unreadable = "The style in a data: URI could not be read" }
                continue
            }
            switch parentStyle(in: contents) {
            case .independent:
                continue
            case .unreadable:
                result.unreadable = "The style “\(style)” could not be read"
            case .parent(let parent):
                guard Citations.isRemote(parent.trimmingCharacters(in: .whitespacesAndNewlines)) else { continue }
                // As Pandoc: what follows the last "/" (white space included), looked for locally first.
                let basename = parent.lastIndex(of: "/").map { String(parent[parent.index(after: $0)...]) } ?? parent
                if find(basename, workingDirectory: workingDirectory, dataDirectory: dataDirectory) == nil {
                    note(parent)
                    if !result.dependentStyles.contains(style) { result.dependentStyles.append(style) }
                }
            }
        }
        return result
    }

    /// A metadata value as text, as Pandoc's `stringify` gives it; a list gives each item.
    static func values(_ value: Any) -> [String] {
        guard let node = value as? [String: Any], let type = node["t"] as? String else { return [] }
        switch type {
        case "MetaString": return [(node["c"] as? String) ?? ""]
        case "MetaInlines", "MetaBlocks": return [stringify(node["c"] as Any).trimmingCharacters(in: .whitespacesAndNewlines)]
        case "MetaList": return ((node["c"] as? [Any]) ?? []).flatMap(values)
        case "MetaMap": return ((node["c"] as? [String: Any]) ?? [:]).values.flatMap(values)
        default: return []
        }
    }

    /// Pandoc's `stringify`: strings, code and math as they are, spaces and breaks as " ", quotes
    /// as curly quotes; raw inlines (but an HTML `<br>`, a space) and notes give nothing.
    private static func stringify(_ value: Any) -> String {
        if let list = value as? [Any] { return list.map(stringify).joined() }
        guard let node = value as? [String: Any], let type = node["t"] as? String else { return "" }
        let content = node["c"]
        switch type {
        case "Str": return content as? String ?? ""
        case "Space", "SoftBreak", "LineBreak": return " "
        case "Code", "Math": return ((content as? [Any])?.last as? String) ?? ""
        case "RawInline":
            guard let parts = content as? [Any], parts.count == 2, (parts[0] as? String) == "html",
                  (parts[1] as? String)?.hasPrefix("<br") == true else { return "" }
            return " "
        case "Note": return ""
        case "Quoted":
            guard let parts = content as? [Any], parts.count == 2 else { return "" }
            let single = ((parts[0] as? [String: Any])?["t"] as? String) == "SingleQuote"
            return (single ? "\u{2018}" : "\u{201C}") + stringify(parts[1]) + (single ? "\u{2019}" : "\u{201D}")
        default:
            // Anything else: the inlines it holds, wherever they are (emphasis, spans, links …).
            return content.map(inlinesInside).map(stringify) ?? ""
        }
    }

    /// The inline nodes inside a node's content (skipping attributes, targets and other data).
    private static func inlinesInside(_ content: Any) -> [Any] {
        if let node = content as? [String: Any], node["t"] is String { return [node] }
        if let list = content as? [Any] { return list.flatMap(inlinesInside) }
        return []
    }

    /// Every string in a value except node types, so a URL in a link target counts too.
    private static func leafStrings(_ value: Any) -> [String] {
        if let text = value as? String { return [text.trimmingCharacters(in: .whitespacesAndNewlines)] }
        if let list = value as? [Any] { return list.flatMap(leafStrings) }
        if let node = value as? [String: Any] {
            return node.filter { $0.key != "t" }.values.flatMap(leafStrings)
        }
        return []
    }

    // MARK: Dependent styles

    /// The contents of the style file Pandoc would use for `csl: name`: a `data:` URI's data, or
    /// the file in the working directory or the user data directory's `csl` and `csl/dependent`
    /// folders (`.csl` added when the name has no dot).
    static func localStyle(_ name: String, workingDirectory: URL, dataDirectory: URL?) -> Data? {
        if name.hasPrefix("data:") { return decodeDataURI(name) }
        let path = name.hasPrefix("file:") ? (URL(string: name)?.path ?? name) : name
        return find(path, workingDirectory: workingDirectory, dataDirectory: dataDirectory).flatMap(readStyle)
    }

    /// A style file, whole (styles are small; at most 16 MB is read).
    private static func readStyle(_ url: URL) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        return try? handle.read(upToCount: 16 << 20)
    }

    /// The file Pandoc's `getFile ".csl"` finds for `name`, if any.
    static func find(_ name: String, workingDirectory: URL, dataDirectory: URL?) -> URL? {
        let withExtension = name.contains(".") ? name : name + ".csl"
        let path = (withExtension as NSString).expandingTildeInPath
        if path.hasPrefix("/") { return FileManager.default.fileExists(atPath: path) ? URL(fileURLWithPath: path) : nil }
        var folders = [workingDirectory]
        if let dataDirectory {
            folders += [dataDirectory.appendingPathComponent("csl"), dataDirectory.appendingPathComponent("csl/dependent")]
        }
        return folders.map { $0.appendingPathComponent(path) }.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    enum StyleParent: Equatable {
        case independent
        case parent(String)
        /// Not XML that can be read, yet it may name a parent.
        case unreadable
    }

    /// The `href` of a style's `<link rel="independent-parent">`, read with an XML parser (so
    /// entities and attribute order do not matter).
    static func parentStyle(in data: Data) -> StyleParent {
        let finder = ParentFinder()
        let parser = XMLParser(data: data)
        parser.delegate = finder
        parser.shouldResolveExternalEntities = false
        // The href as written: Pandoc takes the file name from it untrimmed ("…/apa " is not apa).
        if parser.parse() { return finder.parent.map { .parent($0) } ?? .independent }
        if let parent = finder.parent { return .parent(parent) }
        // Not well-formed: Pandoc would likely refuse it too, but it might name a parent.
        return String(decoding: data, as: UTF8.self).lowercased().contains("parent") ? .unreadable : .independent
    }

    private final class ParentFinder: NSObject, XMLParserDelegate {
        var parent: String?
        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String] = [:]) {
            let local = elementName.split(separator: ":").last.map(String.init) ?? elementName
            guard parent == nil, local == "link", attributes["rel"] == "independent-parent", let href = attributes["href"] else { return }
            parent = href
        }
    }

    /// A `data:` URI's data. As Pandoc, the whole URI is percent-decoded first (so `%2B` in
    /// base64 is a `+`).
    private static func decodeDataURI(_ uri: String) -> Data? {
        let decoded = uri.removingPercentEncoding ?? uri
        guard let comma = decoded.firstIndex(of: ",") else { return nil }
        let header = decoded[..<comma].lowercased(), payload = String(decoded[decoded.index(after: comma)...])
        if header.hasSuffix(";base64") { return Data(base64Encoded: payload, options: .ignoreUnknownCharacters) }
        return payload.data(using: .utf8)
    }

    /// Pandoc's user data directory: `$XDG_DATA_HOME/pandoc` (`~/.local/share/pandoc`), or
    /// `~/.pandoc` when only that one exists.
    static func userDataDirectory(environment: [String: String]) -> URL {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let xdgBase = environment["XDG_DATA_HOME"].flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : nil }
            ?? home.appendingPathComponent(".local/share")
        let xdg = xdgBase.appendingPathComponent("pandoc"), legacy = home.appendingPathComponent(".pandoc")
        var isFolder: ObjCBool = false
        let xdgExists = FileManager.default.fileExists(atPath: xdg.path, isDirectory: &isFolder) && isFolder.boolValue
        let legacyExists = FileManager.default.fileExists(atPath: legacy.path, isDirectory: &isFolder) && isFolder.boolValue
        return !xdgExists && legacyExists ? legacy : xdg
    }
}
