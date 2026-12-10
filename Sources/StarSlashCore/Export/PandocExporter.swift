import Foundation

public enum ExportFormat: String, CaseIterable, Sendable, Codable, Identifiable {
    case pdf, docx, html
    public var id: String { rawValue }
    public var fileExtension: String { rawValue }
    public var displayName: String {
        switch self {
        case .pdf: "PDF (LaTeX)"
        case .docx: "Word (DOCX)"
        case .html: "HTML"
        }
    }
}

public enum PDFEngine: String, CaseIterable, Sendable, Codable, Identifiable {
    case xelatex, lualatex
    public var id: String { rawValue }
    /// `mdx` honours $PDF_ENGINE; so does StarSlash when no engine is chosen explicitly.
    public static var environmentDefault: PDFEngine {
        ProcessInfo.processInfo.environment["PDF_ENGINE"].flatMap(PDFEngine.init(rawValue:)) ?? .xelatex
    }
}

/// Immutable description of one export (PLAN.md §4 "immutable job specification").
public struct ExportRequest: Sendable {
    /// The document on disk; its folder is Pandoc's working directory so relative images resolve.
    public var sourceURL: URL
    /// Snapshot of the editor buffer. nil exports the file as saved on disk.
    public var sourceText: String?
    public var format: ExportFormat
    public var styleName: String?
    public var pdfEngine: PDFEngine
    public var outputURL: URL
    public var overwrite: Bool
    public var cssOverride: URL?
    public var texOverride: URL?
    public var timeout: Duration

    public init(
        sourceURL: URL, sourceText: String? = nil, format: ExportFormat, styleName: String? = nil,
        pdfEngine: PDFEngine = .environmentDefault, outputURL: URL, overwrite: Bool = false,
        cssOverride: URL? = nil, texOverride: URL? = nil, timeout: Duration = .seconds(300)
    ) {
        self.sourceURL = sourceURL; self.sourceText = sourceText; self.format = format
        self.styleName = styleName; self.pdfEngine = pdfEngine; self.outputURL = outputURL
        self.overwrite = overwrite; self.cssOverride = cssOverride; self.texOverride = texOverride
        self.timeout = timeout
    }

    public static func defaultOutputURL(for source: URL, format: ExportFormat) -> URL {
        source.deletingPathExtension().appendingPathExtension(format.fileExtension)
    }
}


public struct PreparedExport: Sendable {
    public var executable: URL
    /// Exactly what is executed (staged input and staged output paths).
    public var arguments: [String]
    public var workingDirectory: URL
    public var environment: [String: String]
    public var stagingDirectory: URL
    public var stagedInput: URL
    public var stagedOutput: URL
    public var style: ExportStyle?
    public var styleSource: StyleLibrary.StyleSource?
    public var request: ExportRequest

    /// The same invocation as `arguments`, but reading the document from its folder and writing
    /// straight to the destination, so it can be pasted into a terminal and reproduces the
    /// export (DOCX page colour excepted). For display/copying only; execution uses `arguments`.
    public var displayArguments: [String] {
        arguments.map { arg in
            if arg == stagedInput.path { return request.sourceURL.lastPathComponent.precomposedStringWithCanonicalMapping }
            if arg == "--output=\(stagedOutput.path)" { return "--output=\(PandocExporter.filesystemPath(request.outputURL))" }
            return arg
        }
    }

    /// Copyable shell command (see `displayArguments`).
    public var displayCommand: String {
        "cd \(ShellQuoting.quote(workingDirectory.path)) && " + ShellQuoting.commandLine(executable.path, displayArguments)
    }

    /// The literal command that is executed, with staging paths.
    public var executedCommand: String {
        "cd \(ShellQuoting.quote(workingDirectory.path)) && " + ShellQuoting.commandLine(executable.path, arguments)
    }
}

public struct ExportOutcome: Sendable {
    public var outputURL: URL
    public var command: String
    /// pandoc's (and LaTeX's) stdout + stderr.
    public var log: String
    public var duration: Duration
    public var format: ExportFormat
    public var styleName: String?
    /// Warning lines from the log (`[WARNING] …`, `mdx.lua: …`), e.g. Mermaid left as code.
    public var warnings: [String]
}

public enum ExportError: Error, LocalizedError {
    case missingTool(String, hint: String)
    case noStyleLibrary
    case unknownStyle(String, available: [String])
    case styleLacksFormat(style: String, format: ExportFormat, missingFile: String)
    case destinationExists(URL)
    case pandocFailed(exitCode: Int32, log: String, command: String)
    case cancelled
    case timedOut
    case emptyOutput(log: String)
    /// A source, override file or destination folder is missing or unusable.
    case invalidInput(String)
    /// pandoc succeeded but a post-processing step (DOCX page colour) failed.
    case postProcessingFailed(String)

    public var errorDescription: String? {
        switch self {
        case .missingTool(let tool, let hint): "\(tool) was not found. \(hint)"
        case .noStyleLibrary: "No export styles were found: the app's built-in ones are missing from this build, and your styles folder (Settings ▸ Export, or $\(StyleLibrary.environmentKey)) has none."
        case .unknownStyle(let name, let available): "There is no style “\(name)”. Available: \(available.joined(separator: ", "))."
        case .styleLacksFormat(let style, let format, let file): "Style “\(style)” has no \(format.rawValue) output (missing \(file))."
        case .destinationExists(let url): "\(url.path) already exists. Choose to replace it explicitly."
        case .pandocFailed(let code, let log, _):
            if let package = ToolInstall.missingLaTeXPackage(inLog: log) {
                "LaTeX lacks the package \(package), which the style uses. Install it: \(ToolInstall.latexPackagesCommand([package]))\n\(log)"
            } else {
                "Pandoc failed (exit \(code)).\n\(log)"
            }
        case .cancelled: "Export cancelled."
        case .timedOut: "Export timed out."
        case .emptyOutput: "Pandoc finished but produced no output."
        case .invalidInput(let message): message
        case .postProcessingFailed(let message): message
        }
    }
}

/// Builds and runs the same Pandoc invocations as the `mdx` script, using argument arrays,
/// a local staging directory, cancellation and an explicit overwrite policy.
///
/// Parity notes (checked against ~/dotfiles/mdx/mdx with primjer.md):
/// - pandoc runs with cwd = the document's folder, so relative images, bibliographies and
///   `--resource-path` (which defaults to the cwd) behave exactly as in `mdx`. The text itself is
///   read from an immutable snapshot in a local staging folder (outside iCloud).
/// - The engine is passed as an absolute path and PATH is extended with the Homebrew/TeX
///   locations, so a Dock-launched app finds xelatex, rsvg-convert and mmdc like a shell does.
/// - Differences by design: output defaults to next to the source (mdx: ~/Desktop), and an
///   existing destination is never replaced without `overwrite`.
public enum PandocExporter {
    /// Same source `mdx` uses; `--embed-resources` downloads and inlines it at export time.
    public static let mathJaxURL = "https://cdn.jsdelivr.net/npm/mathjax@3/es5/tex-svg-full.js"

    public static func prepare(
        _ request: ExportRequest, library: StyleLibrary?,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> PreparedExport {
        guard let pandoc = ExecutableLocator.find("pandoc") else {
            throw ExportError.missingTool("pandoc", hint: "Install it with Homebrew: brew install pandoc (or from pandoc.org).")
        }
        var toolPaths = [pandoc]
        if request.format == .pdf {
            guard let engine = ExecutableLocator.find(request.pdfEngine.rawValue) else {
                throw ExportError.missingTool(request.pdfEngine.rawValue,
                    hint: "Install LaTeX with Homebrew: brew install --cask basictex (or MacTeX), or export DOCX/HTML.")
            }
            toolPaths.append(engine)
        }
        if !request.overwrite, FileManager.default.fileExists(atPath: request.outputURL.path) {
            throw ExportError.destinationExists(request.outputURL)
        }
        try checkDestination(request.outputURL)
        for override in [request.texOverride, request.cssOverride].compactMap({ $0 }) {
            guard FileManager.default.isReadableFile(atPath: override.path) else {
                throw ExportError.invalidInput("Cannot read \(override.path).")
            }
        }

        let sourceText: String
        if let text = request.sourceText {
            sourceText = text
        } else {
            guard FileManager.default.isReadableFile(atPath: request.sourceURL.path) else {
                throw ExportError.invalidInput("Cannot read \(request.sourceURL.path).")
            }
            let (data, _) = try CoordinatedFileIO.read(request.sourceURL)
            sourceText = try TextFileCodec.decode(data).text
        }
        let (frontMatter, _) = FrontMatter.split(sourceText)

        guard let library else { throw ExportError.noStyleLibrary }
        let (style, styleSource) = try library.resolve(explicit: request.styleName, frontMatter: frontMatter,
                                                       environment: environment)
        // With --citeproc Pandoc would download a style or bibliography named by URL. A quick
        // check here; `run` asks Pandoc for the whole metadata before citeproc runs.
        let remote = Citations.usesCiteproc(frontMatter) ? Citations.remoteResources(in: frontMatter) : []
        if !remote.isEmpty {
            throw ExportError.invalidInput("Not exported: " + CiteprocResources.Found(urls: remote).reason)
        }
        let arguments = try pandocArguments(for: request, style: style, library: library,
                                            engine: toolPaths.count > 1 ? toolPaths[1] : nil,
                                            citeproc: Citations.usesCiteproc(frontMatter))

        let staging = try AppPaths.makeExportStagingDirectory()
        let stagedInput = staging.appendingPathComponent(request.sourceURL.lastPathComponent)
        let stagedOutput = staging.appendingPathComponent("output.\(request.format.fileExtension)")
        do {
            try Data(sourceText.utf8).write(to: stagedInput)
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw error
        }

        let childEnvironment = ExecutableLocator.childEnvironment(prepending: toolPaths, base: environment)
        return PreparedExport(
            executable: pandoc,
            arguments: arguments + ["--output=\(stagedOutput.path)", "--", stagedInput.path],
            workingDirectory: request.sourceURL.deletingLastPathComponent(),
            environment: childEnvironment,
            stagingDirectory: staging,
            stagedInput: stagedInput,
            stagedOutput: stagedOutput,
            style: style,
            styleSource: styleSource,
            request: request
        )
    }

    /// The format-specific options of `mdx`'s `convert()` (everything but output and input), and
    /// `--citeproc` when the document names a bibliography (which `mdx` does not pass: without it
    /// Pandoc leaves `[@key]` as text). Citeproc runs after the Lua filter.
    static func pandocArguments(for request: ExportRequest, style: ExportStyle, library: StyleLibrary,
                                engine: URL?, citeproc: Bool = false) throws -> [String] {
        try formatArguments(for: request, style: style, library: library, engine: engine) + (citeproc ? ["--citeproc"] : [])
    }

    private static func formatArguments(for request: ExportRequest, style: ExportStyle, library: StyleLibrary,
                                        engine: URL?) throws -> [String] {
        let highlight = style.highlightTheme.map { "--syntax-highlighting=\($0.path)" } ?? "--syntax-highlighting=default"
        let luaFilter = style.luaFilters.map { "--lua-filter=\($0.path)" }
        let styleDir = "--metadata=mdx-style-dir=\(style.directory.path)"

        switch request.format {
        case .pdf:
            guard let tex = request.texOverride ?? style.latexHeader else {
                throw ExportError.styleLacksFormat(style: style.name, format: .pdf, missingFile: "style.tex")
            }
            // mdx.lua adds the LaTeX style named by mdx-tex to the header.
            return ["--from=markdown", highlight, "--pdf-engine=\((engine?.path) ?? request.pdfEngine.rawValue)"]
                + luaFilter + [styleDir, "--metadata=mdx-tex=\(tex.path)"]
        case .docx:
            guard let reference = style.referenceDocx else {
                throw ExportError.styleLacksFormat(style: style.name, format: .docx, missingFile: "reference.docx")
            }
            return ["--from=markdown", highlight, "--reference-doc=\(reference.path)"] + luaFilter + [styleDir]
        case .html:
            guard let css = request.cssOverride ?? style.css else {
                throw ExportError.styleLacksFormat(style: style.name, format: .html, missingFile: "style.css")
            }
            var args = ["--from=markdown", "--to=html5", "--standalone", "--embed-resources", highlight,
                        "--math-method=mathjax:\(mathJaxURL)"] + luaFilter + [styleDir]
            if let template = style.htmlTemplate { args.append("--template=\(template.path)") }
            args += ["--css=\(css.path)",
                     "--metadata=pagetitle=\(request.sourceURL.deletingPathExtension().lastPathComponent.precomposedStringWithCanonicalMapping)"]
            return args
        }
    }

    public static func run(_ prepared: PreparedExport) async throws -> ExportOutcome {
        defer { try? FileManager.default.removeItem(at: prepared.stagingDirectory) }
        let clock = ContinuousClock()
        let start = clock.now

        if prepared.arguments.contains("--citeproc") {
            let found = try await CiteprocResources.check(pandoc: prepared.executable, input: prepared.stagedInput,
                                                          workingDirectory: prepared.workingDirectory,
                                                          environment: prepared.environment, timeout: prepared.request.timeout)
            if !found.isEmpty { throw ExportError.invalidInput("Not exported: " + found.reason) }
        }

        let result = try await ProcessRunner.run(
            executable: prepared.executable,
            arguments: prepared.arguments,
            currentDirectory: prepared.workingDirectory,
            environment: prepared.environment,
            timeout: prepared.request.timeout
        )
        let log = [result.stdoutText, result.stderrText].filter { !$0.isEmpty }.joined(separator: "\n")
        if result.wasCancelled || Task.isCancelled { throw ExportError.cancelled }
        if result.timedOut { throw ExportError.timedOut }
        guard result.exitCode == 0 else {
            throw ExportError.pandocFailed(exitCode: result.exitCode, log: log, command: prepared.displayCommand)
        }
        let size = (try? prepared.stagedOutput.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size > 0 else { throw ExportError.emptyOutput(log: log) }

        if prepared.request.format == .docx, let reference = prepared.style?.referenceDocx {
            try await DocxPageBackground.apply(from: reference, to: prepared.stagedOutput, workDirectory: prepared.stagingDirectory)
        }
        if prepared.request.format == .docx {
            try await DocxFooter.apply(to: prepared.stagedOutput, workDirectory: prepared.stagingDirectory)
        }
        try Task.checkCancellation()

        try install(prepared.stagedOutput, at: prepared.request.outputURL, overwrite: prepared.request.overwrite)
        return ExportOutcome(outputURL: prepared.request.outputURL, command: prepared.displayCommand,
                             log: log, duration: clock.now - start, format: prepared.request.format,
                             styleName: prepared.style?.name, warnings: warnings(in: log))
    }

    static func warnings(in log: String) -> [String] {
        log.split(separator: "\n").map(String.init).filter {
            $0.hasPrefix("[WARNING]") || $0.hasPrefix("mdx.lua:")
        }
    }

    /// `URL(fileURLWithPath:)` hands back decomposed (NFD) Unicode, so “Čudna.md” would become
    /// “C\u{30C}udna” in the HTML title and in the name of the file we create, unlike `mdx`, which
    /// uses the bytes typed in the shell (normally NFC). APFS lookups ignore normalization, so the
    /// precomposed path still finds existing folders; files we create get precomposed names.
    public static func filesystemPath(_ url: URL) -> String {
        url.path.precomposedStringWithCanonicalMapping
    }

    static func checkDestination(_ destination: URL) throws {
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: destination.path, isDirectory: &isDir), isDir.boolValue {
            throw ExportError.invalidInput("\(destination.path) is a folder.")
        }
        let parent = destination.deletingLastPathComponent()
        guard FileManager.default.fileExists(atPath: parent.path, isDirectory: &isDir), isDir.boolValue else {
            throw ExportError.invalidInput("The destination folder \(parent.path) does not exist.")
        }
    }

    /// Replace the destination only once the new document is complete: copy next to it (same
    /// volume), then rename over it in one step. Without `overwrite` the rename is exclusive
    /// (RENAME_EXCL), so a file that appears meanwhile is never clobbered. Permissions follow
    /// the umask, like `mdx`.
    static func install(_ staged: URL, at destination: URL, overwrite: Bool) throws {
        let fm = FileManager.default
        if !overwrite, fm.fileExists(atPath: destination.path) { throw ExportError.destinationExists(destination) }
        try checkDestination(destination)
        let dir = destination.deletingLastPathComponent()
        let temp = dir.appendingPathComponent(".\(Branding.cliName)-\(UUID().uuidString).\(destination.pathExtension)")
        do {
            try fm.copyItem(at: staged, to: temp)
            let mask = umask(0); umask(mask)
            chmod(temp.path, 0o666 & ~mask)
        } catch {
            try? fm.removeItem(at: temp)
            throw error
        }
        // String → C string is plain UTF-8 (no re-decomposition), unlike URL-based FileManager calls.
        let rc = renamex_np(temp.path, filesystemPath(destination), overwrite ? 0 : UInt32(RENAME_EXCL))
        if rc != 0 {
            let err = errno
            try? fm.removeItem(at: temp)
            if err == EEXIST { throw ExportError.destinationExists(destination) }
            throw POSIXError(POSIXErrorCode(rawValue: err) ?? .EIO)
        }
    }
}

/// Pandoc does not carry the page colour from a reference DOCX into its output (dark styles such as
/// tokyo need it). Mirrors `mdx`: copy `<w:background …/>` into the generated document.xml, right
/// after the `<w:document …>` start tag, and update that entry in the archive.
enum DocxPageBackground {
    static func background(in documentXML: String) -> String? {
        documentXML.range(of: #"<w:background [^>]*/>"#, options: .regularExpression).map { String(documentXML[$0]) }
    }

    static func inserting(_ background: String, into documentXML: String) -> String? {
        guard let tag = documentXML.range(of: #"<w:document\b[^>]*>"#, options: .regularExpression) else { return nil }
        var xml = documentXML
        xml.insert(contentsOf: background, at: tag.upperBound)
        return xml
    }

    static func apply(from reference: URL, to output: URL, workDirectory: URL) async throws {
        guard let unzip = ExecutableLocator.find("unzip") else { return }
        let refXML = try await ProcessRunner.run(executable: unzip, arguments: ["-p", reference.path, "word/document.xml"])
        guard refXML.exitCode == 0, let background = background(in: refXML.stdoutText) else { return }

        guard let zip = ExecutableLocator.find("zip") else {
            throw ExportError.missingTool("zip", hint: "It is needed to add the page colour of style \(reference.deletingLastPathComponent().lastPathComponent) to the DOCX.")
        }
        let outXML = try await ProcessRunner.run(executable: unzip, arguments: ["-p", output.path, "word/document.xml"])
        guard outXML.exitCode == 0, let xml = inserting(background, into: outXML.stdoutText) else {
            throw ExportError.postProcessingFailed("Cannot add the page colour: the generated DOCX has no readable word/document.xml.")
        }

        let xDir = workDirectory.appendingPathComponent("docx-bg", isDirectory: true)
        try FileManager.default.createDirectory(at: xDir.appendingPathComponent("word"), withIntermediateDirectories: true)
        try Data(xml.utf8).write(to: xDir.appendingPathComponent("word/document.xml"))
        let zipped = try await ProcessRunner.run(executable: zip, arguments: ["-q", output.path, "word/document.xml"],
                                                 currentDirectory: xDir)
        guard zipped.exitCode == 0 else {
            throw ExportError.postProcessingFailed("Cannot add the page colour (zip exit \(zipped.exitCode)): \(zipped.stderrText)")
        }
    }
}

/// The document's `footer:` in a Word file: a style's reference document can have `{{footer}}`
/// in its headers and footers (the built-in styles have it where their footer text is; see
/// Scripts/import-styles.sh), which is replaced with the footer, or with nothing without one.
/// The text is Pandoc's: it keeps `footer:` in docProps/custom.xml with the Markdown removed, as
/// the PDF and HTML footers have it (Resources/Styles/starslash.lua).
enum DocxFooter {
    static let placeholder = "{{footer}}"

    /// The `footer` custom property's text, as it is in the XML (escaped).
    static func footerText(inCustomProperties xml: String) -> String? {
        let pattern = #"<property\b[^>]*\bname="footer"[^>]*>\s*<vt:lpwstr>([^<]*)</vt:lpwstr>"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: xml, range: NSRange(xml.startIndex..., in: xml)),
              let range = Range(match.range(at: 1), in: xml) else { return nil }
        return String(xml[range])
    }

    static func isHeaderOrFooter(_ part: String) -> Bool {
        part.range(of: #"^word/(header|footer)[0-9]*\.xml$"#, options: .regularExpression) != nil
    }

    static func apply(to output: URL, workDirectory: URL) async throws {
        guard let unzip = ExecutableLocator.find("unzip") else { return }
        let listing = try await ProcessRunner.run(executable: unzip, arguments: ["-Z1", output.path])
        guard listing.exitCode == 0 else { return }
        let parts = listing.stdoutText.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter(isHeaderOrFooter)
        var text: String?
        var changed: [(part: String, xml: String)] = []
        for part in parts {
            let read = try await ProcessRunner.run(executable: unzip, arguments: ["-p", output.path, part])
            guard read.exitCode == 0, read.stdoutText.contains(placeholder) else { continue }
            if text == nil {
                let custom = try await ProcessRunner.run(executable: unzip, arguments: ["-p", output.path, "docProps/custom.xml"])
                text = (custom.exitCode == 0 ? footerText(inCustomProperties: custom.stdoutText) : nil) ?? ""
            }
            changed.append((part, read.stdoutText.replacingOccurrences(of: placeholder, with: text ?? "")))
        }
        guard !changed.isEmpty else { return }
        guard let zip = ExecutableLocator.find("zip") else {
            throw ExportError.missingTool("zip", hint: "It is needed to put the document’s footer into the DOCX.")
        }
        let directory = workDirectory.appendingPathComponent("docx-footer", isDirectory: true)
        for (part, xml) in changed {
            let url = directory.appendingPathComponent(part)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(xml.utf8).write(to: url)
        }
        let zipped = try await ProcessRunner.run(executable: zip, arguments: ["-q", output.path] + changed.map(\.part),
                                                 currentDirectory: directory)
        guard zipped.exitCode == 0 else {
            throw ExportError.postProcessingFailed("Cannot put the footer into the DOCX (zip exit \(zipped.exitCode)): \(zipped.stderrText)")
        }
    }
}
