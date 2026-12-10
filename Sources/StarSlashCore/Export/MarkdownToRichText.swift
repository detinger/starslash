import Foundation

/// Edit ▸ Copy as Rich Text: Markdown (the selection or the document) converted by the local
/// Pandoc to an HTML fragment for pasting into Mail, Word, Pages or a web form. Math becomes
/// MathML, citations are formatted when the document names a bibliography (its front matter is
/// put before a selection, so the language and bibliography apply), and local images get
/// absolute `file:` URLs. Nothing is fetched: no `--embed-resources`, which would download
/// remote images, and no citeproc when it would download a style or bibliography
/// (`CiteprocResources`).
public enum MarkdownToRichText {
    public static func arguments(citeproc: Bool) -> [String] {
        ["--from=markdown", "--to=html5", "--wrap=none", "--math-method=mathml", "--syntax-highlighting=none"]
            + (citeproc ? ["--citeproc"] : [])
    }

    /// The Markdown to convert: `selection` with the document's front matter before it, unless
    /// the selection has front matter of its own, with fields (a selection that starts with a
    /// `---` rule, or with `---`, a line of text and `---`, which Pandoc reads as a table, does
    /// not) or the document's is empty.
    public static func source(selection: String, document: String) -> String {
        guard let frontMatter = FrontMatter.split(document).0,
              !frontMatter.raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              FrontMatter.split(selection).0?.fields.isEmpty ?? true else { return selection }
        return "---\n\(frontMatter.raw)\n---\n\n\(selection)"
    }

    public struct Output: Sendable {
        public var html: String
        /// What citeproc would have downloaded, when citations were left unformatted for that.
        public var citeprocBlocked: CiteprocResources.Found
    }

    /// The HTML fragment for `markdown`, written as if it were the document at `documentURL`
    /// (relative bibliography and image paths resolve from its folder).
    public static func convert(_ markdown: String, documentURL: URL,
                               environment: [String: String] = ProcessInfo.processInfo.environment,
                               timeout: Duration = .seconds(30)) async throws -> Output {
        guard let pandoc = ExecutableLocator.find("pandoc") else {
            throw ExportError.missingTool("pandoc", hint: "Install it with Homebrew: brew install pandoc (or from pandoc.org).")
        }
        let frontMatter = FrontMatter.split(markdown).0
        let staging = try AppPaths.makeExportStagingDirectory()
        defer { try? FileManager.default.removeItem(at: staging) }
        let input = staging.appendingPathComponent("selection.md")
        try Data(markdown.utf8).write(to: input)
        let folder = documentURL.deletingLastPathComponent()
        let childEnvironment = ExecutableLocator.childEnvironment(prepending: [pandoc], base: environment)
        var blocked = CiteprocResources.Found()
        if Citations.usesCiteproc(frontMatter) {
            blocked = CiteprocResources.Found(urls: Citations.remoteResources(in: frontMatter))
            if blocked.isEmpty {
                blocked = try await CiteprocResources.check(pandoc: pandoc, input: input, workingDirectory: folder,
                                                            environment: childEnvironment, timeout: timeout)
            }
        }
        let arguments = arguments(citeproc: Citations.usesCiteproc(frontMatter) && blocked.isEmpty)
        let result = try await ProcessRunner.run(
            executable: pandoc,
            arguments: arguments + ["--", input.path],
            currentDirectory: folder,
            environment: childEnvironment,
            timeout: timeout
        )
        if result.wasCancelled || Task.isCancelled { throw ExportError.cancelled }
        if result.timedOut { throw ExportError.timedOut }
        guard result.exitCode == 0 else {
            throw ExportError.pandocFailed(exitCode: result.exitCode, log: result.stderrText,
                                           command: ([pandoc.path] + arguments).joined(separator: " "))
        }
        return Output(html: absoluteImageSources(in: result.stdoutText, folder: folder), citeprocBlocked: blocked)
    }

    /// `<img src="images/a.png">` → `src="file:///…/images/a.png"`; URLs with a scheme and
    /// `data:` stay as they are.
    static func absoluteImageSources(in html: String, folder: URL) -> String {
        let ns = html as NSString
        var result = ""
        var last = 0
        for match in imageSource.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let value = match.range(at: 1)
            let raw = ns.substring(with: value)
            let decoded = decodeEntities(raw)
            let hasScheme = decoded.range(of: #"^[A-Za-z][A-Za-z0-9+.-]*:"#, options: .regularExpression) != nil
            guard !hasScheme, !decoded.hasPrefix("//"), !decoded.isEmpty else { continue }
            let path = decoded.removingPercentEncoding ?? decoded
            let url = path.hasPrefix("/") ? URL(fileURLWithPath: path) : folder.appendingPathComponent(path).standardizedFileURL
            result += ns.substring(with: NSRange(location: last, length: value.location - last))
            result += url.absoluteString.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;")
            last = NSMaxRange(value)
        }
        return result + ns.substring(from: last)
    }

    private static let imageSource = try! NSRegularExpression(pattern: #"<img\b[^>]*?\bsrc="([^"]*)""#, options: [.caseInsensitive])

    private static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        return text.replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
    }
}
