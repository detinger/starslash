import Foundation

/// Edit ▸ Paste as Markdown: rich text from the clipboard (HTML from browsers and Word, or RTF)
/// converted to Markdown by the local Pandoc. Offline: Pandoc's readers fetch nothing, and raw
/// HTML (scripts, styles, Word's markup) is dropped rather than carried into the document.
public enum RichTextToMarkdown {
    public enum Source: Sendable {
        case html(Data)
        case rtf(Data)
    }

    /// Pandoc Markdown without the constructs pasted text should not bring along: raw HTML,
    /// divs/spans and attributes from the page's classes and ids. Tables become pipe tables.
    /// `-smart` keeps typographic characters as they are („Croatian quotes“, –, …) instead of
    /// turning them into ASCII.
    public static let writer = "markdown-raw_html-raw_attribute-native_divs-native_spans-fenced_divs-bracketed_spans"
        + "-link_attributes-header_attributes-inline_code_attributes-fenced_code_attributes"
        + "-simple_tables-multiline_tables-grid_tables-smart"

    public static func arguments(for source: Source) -> [String] {
        let reader = switch source {
        case .html: "html"
        case .rtf: "rtf"
        }
        return ["--from=\(reader)", "--to=\(writer)", "--wrap=none"]
    }

    public static func convert(_ source: Source,
                               environment: [String: String] = ProcessInfo.processInfo.environment,
                               timeout: Duration = .seconds(20)) async throws -> String {
        guard let pandoc = ExecutableLocator.find("pandoc") else {
            throw ExportError.missingTool("pandoc", hint: "Install it with Homebrew: brew install pandoc (or from pandoc.org).")
        }
        let staging = try AppPaths.makeExportStagingDirectory()
        defer { try? FileManager.default.removeItem(at: staging) }
        let input: URL
        switch source {
        case .html(let data):
            input = staging.appendingPathComponent("clipboard.html")
            try data.write(to: input)
        case .rtf(let data):
            input = staging.appendingPathComponent("clipboard.rtf")
            try data.write(to: input)
        }
        let result = try await ProcessRunner.run(
            executable: pandoc,
            arguments: arguments(for: source) + ["--", input.path],
            currentDirectory: staging,
            environment: ExecutableLocator.childEnvironment(prepending: [pandoc], base: environment),
            timeout: timeout
        )
        if result.wasCancelled || Task.isCancelled { throw ExportError.cancelled }
        if result.timedOut { throw ExportError.timedOut }
        guard result.exitCode == 0 else {
            throw ExportError.pandocFailed(exitCode: result.exitCode, log: result.stderrText,
                                           command: ([pandoc.path] + arguments(for: source)).joined(separator: " "))
        }
        return tidy(result.stdoutText)
    }

    /// Pandoc ends with a newline and may leave whitespace-only lines; a pasted fragment should
    /// not add a blank line after the caret.
    static func tidy(_ markdown: String) -> String {
        var text = markdown.replacingOccurrences(of: "\r\n", with: "\n")
        while text.hasSuffix("\n") || text.hasSuffix(" ") { text.removeLast() }
        while text.hasPrefix("\n") { text.removeFirst() }
        return text
    }
}
