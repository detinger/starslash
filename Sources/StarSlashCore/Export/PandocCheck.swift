import Foundation

/// The on-demand Pandoc rendering check (PLAN.md §3): the document as Pandoc's `markdown` reader
/// and the export's Lua filter see it, as an HTML fragment for the live preview page. Footnotes,
/// fenced divs, definition lists, attributes and Pandoc's blank-line rules show as the export
/// will treat them, which the CommonMark preview cannot (Fixtures/README.md).
///
/// The fragment uses the same markup the preview renderer emits for math (`span.math`, rendered
/// by the page's KaTeX) and diagrams (`pre.mermaid`), so the page needs nothing new. Nothing is
/// fetched from the network: no `--embed-resources`, no MathJax URL, and no citeproc when it
/// would download a style or bibliography (`CiteprocResources`). Pandoc runs with
/// cwd = the document's folder, like the export, on a snapshot in a local staging folder.
public enum PandocCheck {
    /// Pandoc options: the HTML export's reader, filter, style metadata and citeproc, minus the
    /// standalone page, embedded resources and syntax highlighting (the preview styles code itself).
    public static func arguments(style: ExportStyle?, library: StyleLibrary?, citeproc: Bool = false) -> [String] {
        var args = ["--from=markdown", "--to=html5", "--wrap=none", "--math-method=katex", "--syntax-highlighting=none"]
        if let filter = style?.luaFilter ?? library?.luaFilter { args.append("--lua-filter=\(filter.path)") }
        if let style { args.append("--metadata=mdx-style-dir=\(style.directory.path)") }
        if citeproc { args.append("--citeproc") }
        return args
    }

    public struct Output: Sendable {
        public var html: String
        /// Pandoc's warnings (stderr), e.g. about unresolved citations.
        public var log: String
    }

    /// Renders `text` (the document at `sourceURL`, possibly unsaved). The style is the one the
    /// export would pick (front matter, then the default); without a style library Pandoc still
    /// runs with its plain options.
    public static func render(_ text: String, sourceURL: URL, library: StyleLibrary?,
                              environment: [String: String] = ProcessInfo.processInfo.environment,
                              timeout: Duration = .seconds(60)) async throws -> Output {
        guard let pandoc = ExecutableLocator.find("pandoc") else {
            throw ExportError.missingTool("pandoc", hint: "Install it with Homebrew: brew install pandoc (or from pandoc.org).")
        }
        let (frontMatter, _) = FrontMatter.split(text)
        let style = library?.resolveStyle(explicit: nil, frontMatter: frontMatter, environment: environment)
        let staging = try AppPaths.makeExportStagingDirectory()
        defer { try? FileManager.default.removeItem(at: staging) }
        let input = staging.appendingPathComponent(sourceURL.lastPathComponent)
        try Data(text.utf8).write(to: input)
        let childEnvironment = ExecutableLocator.childEnvironment(prepending: [pandoc], base: environment)
        var remote = CiteprocResources.Found(urls: Citations.remoteResources(in: frontMatter))
        if Citations.usesCiteproc(frontMatter), remote.isEmpty {
            remote = try await CiteprocResources.check(pandoc: pandoc, input: input, workingDirectory: sourceURL.deletingLastPathComponent(),
                                                       environment: childEnvironment, timeout: timeout)
        }
        let arguments = arguments(style: style, library: library, citeproc: Citations.usesCiteproc(frontMatter) && remote.isEmpty)

        let result = try await ProcessRunner.run(
            executable: pandoc,
            arguments: arguments + ["--", input.path],
            currentDirectory: sourceURL.deletingLastPathComponent(),
            environment: childEnvironment,
            timeout: timeout
        )
        if result.wasCancelled || Task.isCancelled { throw ExportError.cancelled }
        if result.timedOut { throw ExportError.timedOut }
        guard result.exitCode == 0 else {
            throw ExportError.pandocFailed(exitCode: result.exitCode, log: result.stderrText,
                                           command: ([pandoc.path] + arguments).joined(separator: " "))
        }
        let note = remote.isEmpty || !Citations.usesCiteproc(frontMatter) ? "" : Citations.remoteResourcesMessage(remote) + "\n"
        return Output(html: result.stdoutText, log: note + result.stderrText)
    }
}
