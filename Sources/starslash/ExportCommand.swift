import ArgumentParser
import Foundation
import StarSlashCore

struct ExportCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "export",
        abstract: "Export a Markdown file to PDF, DOCX or HTML with Pandoc and an mdx style (no UI).",
        discussion: """
        Produces the same Pandoc invocations as the `mdx` script, with the app's built-in styles \
        and your own (a style of yours replaces a built-in one of the same name), and each style's \
        mdx.lua filter: PDF via LaTeX (xelatex, or lualatex), DOCX via the style's reference.docx, \
        HTML via style.css with MathJax embedded. A `footer:` in the front matter is the footer of \
        the built-in styles.

        OUTPUT: by default the file is written NEXT TO THE SOURCE with the format's extension \
        (paper.md → paper.pdf). This deliberately differs from `mdx`, which writes to ~/Desktop. \
        Use --out-dir DIR for mdx-like behaviour (`--out-dir ~/Desktop`) or --output for an exact \
        path. An existing file is never replaced unless --force is given (exit status 4); a \
        replacement happens atomically, only after the export succeeded.

        STYLE: --style, else the note's `mdx-style:` front-matter key, else $MDX_STYLE, else corporate. \
        A named style that does not exist is an error, as in mdx.

        PDF ENGINE: --pdf-engine, else $PDF_ENGINE, else xelatex.

        YOUR STYLES: --style-library, else $\(StyleLibrary.environmentKey), else the folder set in \
        Settings (\(StyleLibrary.folderSettingKey) in settings.json), else Application Support's \
        Styles folder.

        Pandoc runs with the source's folder as working directory, so relative images resolve as \
        in mdx.

        IN THE APP: with --app, in a terminal of the running app, the app exports the document \
        as it has it: the text in its editor (unsaved changes included), and what the command \
        leaves out (format, style, engine, destination) from the document's last export there \
        (File ▸ Export Again), else the defaults above. It shows in the app's Output panel. \
        --force is still needed to replace a file; --css, --tex, --style-library, \
        --print-command and --verbose do not apply. Exit status: 0 ok, 1 export failed, 2 input missing, 3 missing dependency, \
        4 destination exists, 130 interrupted.
        """
    )

    @Argument(help: ArgumentHelp("The Markdown file (\"name\" also finds name.md, like mdx).", valueName: "file"))
    var file: String

    @Option(name: [.short, .long], help: "Output format (default: pdf; with --app, the last export's).")
    var format: ExportFormat?

    @Flag(name: .long, help: "Export in the running app, as it has the document (in its terminals only).")
    var app = false

    @Option(name: [.short, .long], help: "Style name (`starslash styles` lists them).")
    var style: String?

    @Option(name: .long, help: ArgumentHelp("LaTeX engine for PDF (default: $PDF_ENGINE or xelatex).", valueName: "xelatex|lualatex"))
    var pdfEngine: PDFEngine?

    @Option(name: [.short, .long], help: ArgumentHelp("Exact output path.", valueName: "path"))
    var output: String?

    @Option(name: .long, help: ArgumentHelp("Write <name>.<format> into this folder (created if missing).", valueName: "dir"))
    var outDir: String?

    @Flag(name: .long, help: "Replace an existing destination.")
    var force = false

    @Option(name: [.customShort("c"), .long], help: ArgumentHelp("CSS file for HTML instead of the style's style.css.", valueName: "file"))
    var css: String?

    @Option(name: .long, help: ArgumentHelp("LaTeX header for PDF instead of the style's style.tex.", valueName: "file"))
    var tex: String?

    @Option(name: .long, help: ArgumentHelp("Your styles folder, instead of the one in Settings (mdx layout, or style folders).", valueName: "dir"))
    var styleLibrary: String?

    @Option(name: .long, help: ArgumentHelp("Give up after this many seconds.", valueName: "seconds"))
    var timeout: Int = 300

    @Flag(name: .long, help: "Print the equivalent shell command and exit without exporting.")
    var printCommand = false

    @Flag(name: .long, help: "Print a machine-readable JSON result (or error) on stdout.")
    var json = false

    @Flag(name: [.short, .long], help: "Also print pandoc's full log on success.")
    var verbose = false

    func validate() throws {
        if output != nil && outDir != nil {
            throw ValidationError("Use either --output or --out-dir, not both.")
        }
        if timeout <= 0 { throw ValidationError("--timeout must be positive.") }
        if timeout > AppCommand.maximumTimeoutSeconds { throw ValidationError("--timeout is at most \(AppCommand.maximumTimeoutSeconds) seconds (a day).") }
        if let style, style.isEmpty || style.contains("/") {
            throw ValidationError("--style takes a style name, not a path.")
        }
        if app, css != nil || tex != nil || styleLibrary != nil || printCommand {
            throw ValidationError("--css, --tex, --style-library and --print-command do not apply with --app.")
        }
    }

    private var resolvedFormat: ExportFormat { format ?? .pdf }

    func run() async throws {
        if app { return try exportInApp() }
        let format = resolvedFormat
        var report = ExportReport(format: format.rawValue)
        do {
            let outcome = try await export(into: &report)
            report.ok = true
            if let outcome {
                report.output = PandocExporter.filesystemPath(outcome.outputURL)
                report.durationSeconds = Double(outcome.duration.components.seconds)
                    + Double(outcome.duration.components.attoseconds) / 1e18
                report.warnings = outcome.warnings
                if json {
                    Output.json(report)
                } else {
                    if verbose, !outcome.log.isEmpty { Output.stderr(outcome.log) }
                    else { outcome.warnings.forEach { Output.stderr($0) } }
                    print(PandocExporter.filesystemPath(outcome.outputURL))
                }
            } else if json {
                Output.json(report)
            } else if let command = report.command {
                print(command)
            }
        } catch {
            let (status, kind) = Self.classify(error)
            report.ok = false
            report.exitCode = status.rawValue
            report.error = .init(kind: kind, message: (error as? LocalizedError)?.errorDescription ?? "\(error)")
            if case ExportError.pandocFailed(_, let log, let command) = error {
                report.log = log
                report.command = command
                report.error?.message = "Pandoc failed."
            }
            if json {
                Output.json(report)
            } else {
                Output.error(report.error?.message ?? "Export failed.")
                if let log = report.log, !log.isEmpty { Output.stderr(log) }
                if case ExportError.pandocFailed = error, let command = report.command {
                    Output.stderr("Command: \(command)")
                }
                if case ExportError.destinationExists = error { Output.stderr("Use --force to replace it.") }
            }
            throw status.exitCode
        }
    }

    /// --app: the running app exports; this waits for it and reports like a local export.
    private func exportInApp() throws {
        var source = CLIPaths.resolve(file)
        if !FileManager.default.fileExists(atPath: source.path), FileManager.default.fileExists(atPath: source.path + ".md") {
            source = CLIPaths.resolve(file + ".md")
        }
        var report = ExportReport(format: format?.rawValue ?? "")
        report.source = PandocExporter.filesystemPath(source)
        func fail(_ status: CLIExit, kind: String, _ message: String) -> ExitCode {
            if json {
                report.exitCode = status.rawValue
                report.error = .init(kind: kind, message: message)
                Output.json(report)
            } else {
                Output.error(message)
                if status == .destinationExists { Output.stderr("Use --force to replace it.") }
            }
            return status.exitCode
        }
        guard FileManager.default.fileExists(atPath: source.path) else {
            throw fail(.inputNotFound, kind: "input-not-found", "Cannot read the note: \(file)")
        }
        guard let (socket, token) = AppSocketClient.environment() else {
            throw fail(.notInAppTerminal, kind: "not-in-app-terminal",
                       "--app works in a terminal of the running \(Branding.productName) app")
        }
        if let outDir {
            do { try FileManager.default.createDirectory(at: CLIPaths.resolve(outDir), withIntermediateDirectories: true) }
            catch { throw fail(.inputNotFound, kind: "input-not-found", "Cannot create the folder \(outDir): \(error.localizedDescription)") }
        }
        let options = AppCommand.ExportOptions(
            format: format, style: style, engine: pdfEngine,
            output: output.map { CLIPaths.resolve($0).path }, outDirectory: outDir.map { CLIPaths.resolve($0).path },
            force: force, timeoutSeconds: timeout)
        let reply: AppReply
        do {
            reply = try AppSocketClient.send(AppRequest(token: token, command: AppCommand(action: .export, paths: [source.path], export: options)), to: socket)
        } catch {
            throw fail(.appNotFound, kind: "app-not-reached", "\(Branding.productName) did not answer (\(error.localizedDescription))")
        }
        guard reply.ok else {
            throw fail(AppLink.exitCode(for: reply.failure), kind: reply.failure?.rawValue ?? "error", reply.error ?? "The app did not export it.")
        }
        report.ok = true
        report.output = reply.output
        report.format = reply.output.map { URL(fileURLWithPath: $0).pathExtension } ?? report.format
        report.warnings = reply.warnings ?? []
        if json {
            Output.json(report)
        } else {
            if verbose, let message = reply.message { Output.stderr(message) }
            report.warnings.forEach { Output.stderr($0) }
            if let output = reply.output { print(output) }
        }
    }

    /// Returns nil for --print-command.
    private func export(into report: inout ExportReport) async throws -> ExportOutcome? {
        let format = resolvedFormat
        var source = CLIPaths.resolve(file)
        if !FileManager.default.fileExists(atPath: source.path) {
            let withExtension = CLIPaths.resolve(file + ".md")
            if FileManager.default.fileExists(atPath: withExtension.path) { source = withExtension }
        }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: source.path, isDirectory: &isDir), !isDir.boolValue,
              FileManager.default.isReadableFile(atPath: source.path) else {
            throw CLIError.inputNotFound("Cannot read the note: \(file)")
        }
        report.source = PandocExporter.filesystemPath(source)

        let destination: URL
        if let output {
            destination = CLIPaths.resolve(output)
        } else if let outDir {
            let dir = CLIPaths.resolve(outDir)
            if !printCommand {
                do { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
                catch { throw CLIError.inputNotFound("Cannot create the folder \(dir.path): \(error.localizedDescription)") }
            }
            destination = dir.appendingPathComponent(source.deletingPathExtension().lastPathComponent)
                .appendingPathExtension(format.fileExtension)
        } else {
            destination = ExportRequest.defaultOutputURL(for: source, format: format)
        }
        report.output = PandocExporter.filesystemPath(destination)

        let overrides = try [css, tex].map { path -> URL? in
            guard let path else { return nil }
            let url = CLIPaths.resolve(path)
            guard FileManager.default.isReadableFile(atPath: url.path) else {
                throw CLIError.inputNotFound("Cannot read \(path).")
            }
            return url
        }

        guard let library = StyleLibrary.discover(explicit: styleLibrary.map { CLIPaths.resolve($0).path }, setting: StyleLibrary.savedFolderSetting()) else {
            throw ExportError.noStyleLibrary
        }
        if let styleLibrary, library.root != CLIPaths.resolve(styleLibrary).standardizedFileURL {
            throw CLIError.inputNotFound("\(styleLibrary) is not a styles folder (it needs a styles/ folder, or style folders with a style.css, style.tex or reference.docx).")
        }
        report.styleLibrary = library.root.path

        let engine = pdfEngine ?? .environmentDefault
        let request = ExportRequest(
            sourceURL: source, format: format, styleName: style, pdfEngine: engine,
            outputURL: destination, overwrite: force || printCommand,
            cssOverride: overrides[0], texOverride: overrides[1], timeout: .seconds(timeout)
        )
        let prepared = try PandocExporter.prepare(request, library: library)
        report.style = prepared.style?.name
        report.styleSource = prepared.styleSource?.rawValue
        report.pdfEngine = format == .pdf ? engine.rawValue : nil
        report.command = prepared.displayCommand
        report.arguments = [prepared.executable.path] + prepared.displayArguments
        report.workingDirectory = prepared.workingDirectory.path

        if printCommand {
            try? FileManager.default.removeItem(at: prepared.stagingDirectory)
            return nil
        }

        let task = Task { try await PandocExporter.run(prepared) }
        let interrupts = InterruptForwarder { task.cancel() }
        defer { interrupts.cancel() }
        do {
            return try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
        } catch ExportError.cancelled {
            throw CLIError.interrupted
        }
    }

    static func classify(_ error: any Error) -> (CLIExit, String) {
        switch error {
        case let error as CLIError:
            switch error {
            case .inputNotFound: (.inputNotFound, "input-not-found")
            case .interrupted: (.interrupted, "interrupted")
            }
        case let error as ExportError:
            switch error {
            case .missingTool: (.missingDependency, "missing-tool")
            case .noStyleLibrary: (.missingDependency, "no-style-library")
            case .unknownStyle: (.exportFailed, "unknown-style")
            case .styleLacksFormat: (.exportFailed, "style-lacks-format")
            case .destinationExists: (.destinationExists, "destination-exists")
            case .pandocFailed: (.exportFailed, "pandoc-failed")
            case .cancelled: (.interrupted, "cancelled")
            case .timedOut: (.exportFailed, "timed-out")
            case .emptyOutput: (.exportFailed, "empty-output")
            case .invalidInput: (.inputNotFound, "invalid-input")
            case .postProcessingFailed: (.exportFailed, "post-processing-failed")
            }
        default:
            (.exportFailed, "error")
        }
    }
}

enum CLIError: Error, LocalizedError {
    case inputNotFound(String)
    case interrupted

    var errorDescription: String? {
        switch self {
        case .inputNotFound(let message): message
        case .interrupted: "Interrupted; the export was cancelled."
        }
    }
}

/// `--json` output of `export`.
struct ExportReport: Encodable {
    struct Failure: Encodable {
        var kind: String
        var message: String
    }

    var ok = false
    var exitCode: Int32 = 0
    var source: String?
    var output: String?
    var format: String
    var style: String?
    var styleSource: String?
    var styleLibrary: String?
    var pdfEngine: String?
    var command: String?
    var arguments: [String]?
    var workingDirectory: String?
    var durationSeconds: Double?
    var warnings: [String] = []
    var log: String?
    var error: Failure?
}
