import Foundation
import Testing
@testable import StarSlashCore

/// A throwaway style library in the mdx layout.
struct FakeStyleLibrary {
    let root: URL
    var library: StyleLibrary { StyleLibrary(root: root) }

    /// styles: name → files to create inside styles/<name>/
    init(styles: [String: [String]] = [
        "corporate": ["style.tex", "reference.docx", "style.css"],
        "tokyo": ["style.tex", "reference.docx", "style.css", "highlight.theme", "template.html"],
        "nord": ["style.tex", "reference.docx", "style.css", "highlight.theme"],
        "htmlonly": ["style.css"],
    ], luaFilter: Bool = true, sharedTemplate: Bool = true) throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ss-lib-\(UUID().uuidString)", isDirectory: true)
        let fm = FileManager.default
        for (name, files) in styles {
            let dir = root.appendingPathComponent("styles/\(name)", isDirectory: true)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            for file in files { try Data("x".utf8).write(to: dir.appendingPathComponent(file)) }
        }
        if luaFilter { try Data("-- filter".utf8).write(to: root.appendingPathComponent("mdx.lua")) }
        if sharedTemplate { try Data("$body$".utf8).write(to: root.appendingPathComponent("template.html")) }
    }

    func style(_ name: String) -> URL { library.stylesDirectory.appendingPathComponent(name) }
    func remove() { try? FileManager.default.removeItem(at: root) }
}

private func makeTempDir(_ prefix: String = "ss-export") throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private let hasPandoc = ExecutableLocator.find("pandoc") != nil
private let hasXeLaTeX = ExecutableLocator.find("xelatex") != nil

@Suite("Export preparation")
struct ExportPreparationTests {
    // MARK: Library

    @Test func listsStylesAndTheirFormats() throws {
        let fake = try FakeStyleLibrary()
        defer { fake.remove() }
        let lib = fake.library
        #expect(lib.isValid)
        #expect(lib.styles().map(\.name) == ["corporate", "htmlonly", "nord", "tokyo"])
        #expect(lib.style(named: "htmlonly")?.supportedFormats == [.html])
        #expect(lib.style(named: "tokyo")?.supportedFormats == [.pdf, .docx, .html])
        #expect(lib.style(named: "tokyo")?.htmlTemplate?.lastPathComponent == "template.html")
        #expect(lib.style(named: "corporate")?.htmlTemplate == lib.sharedHTMLTemplate)
        #expect(lib.style(named: "../corporate") == nil)
        #expect(lib.style(named: ".hidden") == nil)
    }

    @Test func discoverPrefersAnExplicitValidLibrary() throws {
        let fake = try FakeStyleLibrary()
        defer { fake.remove() }
        #expect(StyleLibrary.discover(explicit: fake.root.path)?.root == fake.root.standardizedFileURL)
    }

    // MARK: Style precedence: explicit > mdx-style front matter > $MDX_STYLE > corporate

    @Test func stylePrecedence() throws {
        let fake = try FakeStyleLibrary()
        defer { fake.remove() }
        let lib = fake.library
        let (fm, _) = FrontMatter.split("---\ntitle: x\nmdx-style: nord\n---\nbody\n")
        let env = ["MDX_STYLE": "tokyo"]

        #expect(try lib.resolve(explicit: "htmlonly", frontMatter: fm, environment: env).style.name == "htmlonly")
        #expect(try lib.resolve(explicit: "htmlonly", frontMatter: fm, environment: env).source == .explicit)
        #expect(try lib.resolve(explicit: nil, frontMatter: fm, environment: env).style.name == "nord")
        #expect(try lib.resolve(explicit: nil, frontMatter: fm, environment: env).source == .frontMatter)
        #expect(try lib.resolve(explicit: nil, frontMatter: nil, environment: env).style.name == "tokyo")
        #expect(try lib.resolve(explicit: nil, frontMatter: nil, environment: env).source == .environment)
        #expect(try lib.resolve(explicit: nil, frontMatter: nil, environment: [:]).style.name == "corporate")
        #expect(try lib.resolve(explicit: nil, frontMatter: nil, environment: [:]).source == .builtInDefault)
        // Empty $MDX_STYLE means unset, as in mdx's ${MDX_STYLE:-corporate}.
        #expect(try lib.resolve(explicit: nil, frontMatter: nil, environment: ["MDX_STYLE": ""]).style.name == "corporate")

        // The lenient picker variant follows the same order.
        #expect(lib.resolveStyle(explicit: nil, frontMatter: fm, environment: env)?.name == "nord")
        #expect(lib.resolveStyle(explicit: nil, frontMatter: nil, environment: env)?.name == "tokyo")
    }

    @Test func frontMatterStyleIsReadLikeMdx() throws {
        let fake = try FakeStyleLibrary()
        defer { fake.remove() }
        for header in ["mdx-style: \"tokyo\"", "mdx-style: 'tokyo'", "mdx-style:   tokyo  "] {
            let (fm, _) = FrontMatter.split("---\n\(header)\n---\n")
            #expect(try fake.library.resolve(explicit: nil, frontMatter: fm, environment: [:]).style.name == "tokyo", "\(header)")
        }
        // Not front matter: the key must be inside a leading --- block.
        let (none, _) = FrontMatter.split("text\n---\nmdx-style: tokyo\n---\n")
        #expect(try fake.library.resolve(explicit: nil, frontMatter: none, environment: [:]).style.name == "corporate")
    }

    @Test func unknownStylesAreErrorsLikeMdx() throws {
        let fake = try FakeStyleLibrary()
        defer { fake.remove() }
        let lib = fake.library
        let (fm, _) = FrontMatter.split("---\nmdx-style: missing\n---\n")
        #expect(throws: ExportError.self) { try lib.resolve(explicit: "missing", frontMatter: nil, environment: [:]) }
        #expect(throws: ExportError.self) { try lib.resolve(explicit: nil, frontMatter: fm, environment: [:]) }
        #expect(throws: ExportError.self) { try lib.resolve(explicit: nil, frontMatter: nil, environment: ["MDX_STYLE": "missing"]) }
        // A library without corporate falls back to its first style.
        let other = try FakeStyleLibrary(styles: ["b": ["style.css"], "a": ["style.css"]])
        defer { other.remove() }
        #expect(try other.library.resolve(explicit: nil, frontMatter: nil, environment: [:]).style.name == "a")
    }

    // MARK: Argument arrays (the same invocations as ~/dotfiles/mdx/mdx)

    private func request(_ format: ExportFormat, output: URL = URL(fileURLWithPath: "/out/note.x"),
                         css: URL? = nil, tex: URL? = nil, engine: PDFEngine = .xelatex) -> ExportRequest {
        ExportRequest(sourceURL: URL(fileURLWithPath: "/notes/My Note.md"), format: format, pdfEngine: engine,
                      outputURL: output, cssOverride: css, texOverride: tex)
    }

    @Test func pdfArguments() throws {
        let fake = try FakeStyleLibrary()
        defer { fake.remove() }
        let lib = fake.library
        let corporate = try #require(lib.style(named: "corporate"))
        let args = try PandocExporter.pandocArguments(for: request(.pdf), style: corporate, library: lib,
                                                      engine: URL(fileURLWithPath: "/tex/bin/xelatex"))
        #expect(args == [
            "--from=markdown",
            "--syntax-highlighting=default",
            "--pdf-engine=/tex/bin/xelatex",
            "--lua-filter=\(fake.root.path)/mdx.lua",
            "--metadata=mdx-style-dir=\(fake.style("corporate").path)",
            "--metadata=mdx-tex=\(fake.style("corporate").path)/style.tex",
        ])

        let tokyo = try #require(lib.style(named: "tokyo"))
        let tex = URL(fileURLWithPath: "/custom/header.tex")
        let custom = try PandocExporter.pandocArguments(for: request(.pdf, tex: tex, engine: .lualatex), style: tokyo,
                                                        library: lib, engine: nil)
        #expect(custom.contains("--syntax-highlighting=\(fake.style("tokyo").path)/highlight.theme"))
        #expect(custom.contains("--pdf-engine=lualatex"))
        #expect(custom.contains("--metadata=mdx-tex=/custom/header.tex"))

        let htmlOnly = try #require(lib.style(named: "htmlonly"))
        #expect(throws: ExportError.self) {
            try PandocExporter.pandocArguments(for: request(.pdf), style: htmlOnly, library: lib, engine: nil)
        }
        // --tex makes any style usable for PDF, as in mdx.
        #expect(throws: Never.self) {
            try PandocExporter.pandocArguments(for: request(.pdf, tex: tex), style: htmlOnly, library: lib, engine: nil)
        }
    }

    @Test func docxArguments() throws {
        let fake = try FakeStyleLibrary()
        defer { fake.remove() }
        let lib = fake.library
        let nord = try #require(lib.style(named: "nord"))
        let args = try PandocExporter.pandocArguments(for: request(.docx), style: nord, library: lib, engine: nil)
        #expect(args == [
            "--from=markdown",
            "--syntax-highlighting=\(fake.style("nord").path)/highlight.theme",
            "--reference-doc=\(fake.style("nord").path)/reference.docx",
            "--lua-filter=\(fake.root.path)/mdx.lua",
            "--metadata=mdx-style-dir=\(fake.style("nord").path)",
        ])
        let htmlOnly = try #require(lib.style(named: "htmlonly"))
        #expect(throws: ExportError.self) {
            try PandocExporter.pandocArguments(for: request(.docx), style: htmlOnly, library: lib, engine: nil)
        }
    }

    @Test func htmlArguments() throws {
        let fake = try FakeStyleLibrary()
        defer { fake.remove() }
        let lib = fake.library
        let corporate = try #require(lib.style(named: "corporate"))
        let args = try PandocExporter.pandocArguments(for: request(.html), style: corporate, library: lib, engine: nil)
        #expect(args == [
            "--from=markdown", "--to=html5", "--standalone", "--embed-resources",
            "--syntax-highlighting=default",
            "--math-method=mathjax:\(PandocExporter.mathJaxURL)",
            "--lua-filter=\(fake.root.path)/mdx.lua",
            "--metadata=mdx-style-dir=\(fake.style("corporate").path)",
            "--template=\(fake.root.path)/template.html",
            "--css=\(fake.style("corporate").path)/style.css",
            "--metadata=pagetitle=My Note",
        ])
        let tokyo = try #require(lib.style(named: "tokyo"))
        let css = URL(fileURLWithPath: "/custom/print.css")
        let custom = try PandocExporter.pandocArguments(for: request(.html, css: css), style: tokyo, library: lib, engine: nil)
        #expect(custom.contains("--template=\(fake.style("tokyo").path)/template.html"))
        #expect(custom.contains("--css=/custom/print.css"))
    }

    @Test func htmlTitleIsPrecomposedUnicode() throws {
        let fake = try FakeStyleLibrary()
        defer { fake.remove() }
        let lib = fake.library
        let corporate = try #require(lib.style(named: "corporate"))
        // URL(fileURLWithPath:) decomposes “Č”; the title must use the precomposed form like mdx.
        let req = ExportRequest(sourceURL: URL(fileURLWithPath: "/n/\u{10C}udna.md"), format: .html,
                                outputURL: URL(fileURLWithPath: "/o/x.html"))
        let args = try PandocExporter.pandocArguments(for: req, style: corporate, library: lib, engine: nil)
        #expect(args.last == "--metadata=pagetitle=\u{10C}udna")
        #expect(args.last?.unicodeScalars.count == "--metadata=pagetitle=".unicodeScalars.count + 5)
    }

    @Test func libraryWithoutLuaFilterOmitsIt() throws {
        let fake = try FakeStyleLibrary(luaFilter: false, sharedTemplate: false)
        defer { fake.remove() }
        let lib = fake.library
        let corporate = try #require(lib.style(named: "corporate"))
        let args = try PandocExporter.pandocArguments(for: request(.html), style: corporate, library: lib, engine: nil)
        #expect(!args.contains { $0.hasPrefix("--lua-filter") || $0.hasPrefix("--template") })
    }

    // MARK: prepare()

    @Test(.enabled(if: hasPandoc)) func prepareStagesSnapshotAndRunsInSourceFolder() throws {
        let fake = try FakeStyleLibrary()
        defer { fake.remove() }
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("my note.md")
        try Data("on disk".utf8).write(to: source)
        let output = dir.appendingPathComponent("my note.docx")
        let req = ExportRequest(sourceURL: source, sourceText: "---\nmdx-style: tokyo\n---\nbuffer", format: .docx,
                                outputURL: output)
        let prepared = try PandocExporter.prepare(req, library: fake.library, environment: [:])
        defer { try? FileManager.default.removeItem(at: prepared.stagingDirectory) }

        #expect(prepared.style?.name == "tokyo")
        #expect(prepared.styleSource == .frontMatter)
        #expect(prepared.workingDirectory == dir)
        #expect(try String(contentsOf: prepared.stagedInput, encoding: .utf8) == "---\nmdx-style: tokyo\n---\nbuffer")
        #expect(prepared.stagedInput.lastPathComponent == "my note.md")
        #expect(!prepared.stagingDirectory.path.contains("Mobile Documents"))
        #expect(Array(prepared.arguments.suffix(3)) == ["--output=\(prepared.stagedOutput.path)", "--", prepared.stagedInput.path])
        #expect(Array(prepared.displayArguments.suffix(3)) == ["--output=\(output.path)", "--", "my note.md"])
        #expect(prepared.displayCommand.hasPrefix("cd \(ShellQuoting.quote(dir.path)) && "))
        #expect(prepared.displayCommand.contains("'--output=\(output.path)' -- 'my note.md'"))
        #expect(prepared.environment["PATH"]?.contains(prepared.executable.deletingLastPathComponent().path) == true)
    }

    @Test(.enabled(if: hasPandoc)) func prepareAddsCiteprocForABibliography() throws {
        let fake = try FakeStyleLibrary()
        defer { fake.remove() }
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("paper.md")
        func arguments(_ text: String) throws -> [String] {
            let prepared = try PandocExporter.prepare(
                ExportRequest(sourceURL: source, sourceText: text, format: .docx, outputURL: dir.appendingPathComponent("paper.docx")),
                library: fake.library, environment: [:])
            try? FileManager.default.removeItem(at: prepared.stagingDirectory)
            return prepared.arguments
        }
        let cited = try arguments("---\nbibliography: refs.bib\n---\n\nAs [@smith2020].")
        // After the Lua filter, before the output and input.
        #expect(cited.dropLast(3).last == "--citeproc")
        #expect(cited.firstIndex(of: "--citeproc")! > cited.firstIndex { $0.hasPrefix("--lua-filter=") }!)
        #expect(!(try arguments("---\ntitle: No references\n---\n\nText")).contains("--citeproc"))
        #expect(!(try arguments("---\nbibliography: refs.bib\nciteproc: false\n---\n")).contains("--citeproc"))
        #expect(PandocCheck.arguments(style: nil, library: fake.library, citeproc: true).last == "--citeproc")
        // A style on the web would be downloaded by citeproc: refused.
        #expect(throws: ExportError.self) {
            try arguments("---\nbibliography: refs.bib\ncsl: https://www.zotero.org/styles/apa\n---\n\nAs [@smith2020].")
        }
        // Without citeproc nothing would fetch it.
        #expect(!(try arguments("---\ncsl: https://www.zotero.org/styles/apa\n---\n")).contains("--citeproc"))
    }

    /// A style on the web named where the front matter check does not look (a later metadata
    /// block): Pandoc's reader finds it before citeproc runs, and nothing is written.
    @Test(.enabled(if: hasPandoc)) func runRefusesWhatCiteprocWouldDownload() async throws {
        let fake = try FakeStyleLibrary()
        defer { fake.remove() }
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let output = dir.appendingPathComponent("paper.docx")
        let text = "---\nbibliography: refs.bib\n---\n\nAs [@smith2020].\n\n---\ncsl: http://127.0.0.1:9/late.csl\n...\n"
        let prepared = try PandocExporter.prepare(
            ExportRequest(sourceURL: dir.appendingPathComponent("paper.md"), sourceText: text, format: .docx, outputURL: output),
            library: fake.library, environment: [:])
        #expect(prepared.arguments.contains("--citeproc"))
        await #expect {
            try await PandocExporter.run(prepared)
        } throws: { error in
            if case ExportError.invalidInput(let message) = error { return message.contains("http://127.0.0.1:9/late.csl") }
            return false
        }
        #expect(!FileManager.default.fileExists(atPath: output.path))
    }

    @Test(.enabled(if: hasPandoc)) func prepareRefusesAnExistingDestination() throws {
        let fake = try FakeStyleLibrary()
        defer { fake.remove() }
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("a.md")
        let output = dir.appendingPathComponent("a.html")
        try Data("# A".utf8).write(to: source)
        try Data("precious".utf8).write(to: output)

        #expect {
            try PandocExporter.prepare(ExportRequest(sourceURL: source, format: .html, outputURL: output),
                                       library: fake.library, environment: [:])
        } throws: { error in
            if case ExportError.destinationExists(let url) = error { return url == output }
            return false
        }
        #expect(try String(contentsOf: output, encoding: .utf8) == "precious")

        let allowed = try PandocExporter.prepare(
            ExportRequest(sourceURL: source, format: .html, outputURL: output, overwrite: true),
            library: fake.library, environment: [:])
        try? FileManager.default.removeItem(at: allowed.stagingDirectory)
    }

    @Test(.enabled(if: hasPandoc)) func prepareValidatesInputs() throws {
        let fake = try FakeStyleLibrary()
        defer { fake.remove() }
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("a.md")
        try Data("# A".utf8).write(to: source)

        // Missing destination folder.
        #expect(throws: ExportError.self) {
            try PandocExporter.prepare(ExportRequest(sourceURL: source, format: .html,
                                                     outputURL: dir.appendingPathComponent("no/such/a.html")),
                                       library: fake.library, environment: [:])
        }
        // Unreadable override.
        #expect(throws: ExportError.self) {
            try PandocExporter.prepare(ExportRequest(sourceURL: source, format: .html, outputURL: dir.appendingPathComponent("a.html"),
                                                     cssOverride: dir.appendingPathComponent("missing.css")),
                                       library: fake.library, environment: [:])
        }
        // No library.
        #expect(throws: ExportError.self) {
            try PandocExporter.prepare(ExportRequest(sourceURL: source, format: .html, outputURL: dir.appendingPathComponent("a.html")),
                                       library: nil, environment: [:])
        }
        // Style without that format.
        #expect(throws: ExportError.self) {
            try PandocExporter.prepare(ExportRequest(sourceURL: source, format: .docx, styleName: "htmlonly",
                                                     outputURL: dir.appendingPathComponent("a.docx")),
                                       library: fake.library, environment: [:])
        }
        // Nothing was staged by the failed attempts? (Each failure happens before staging.)
    }

    @Test(.enabled(if: hasPandoc && hasXeLaTeX)) func preparePDFUsesAbsoluteEngine() throws {
        let fake = try FakeStyleLibrary()
        defer { fake.remove() }
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("a.md")
        try Data("# A".utf8).write(to: source)
        let prepared = try PandocExporter.prepare(
            ExportRequest(sourceURL: source, format: .pdf, pdfEngine: .xelatex, outputURL: dir.appendingPathComponent("a.pdf")),
            library: fake.library, environment: [:])
        defer { try? FileManager.default.removeItem(at: prepared.stagingDirectory) }
        let engine = try #require(prepared.arguments.first { $0.hasPrefix("--pdf-engine=") })
        #expect(engine.hasPrefix("--pdf-engine=/") && engine.hasSuffix("/xelatex"))
    }

    // MARK: install(): atomic, explicit overwrite

    @Test func installRefusesToOverwriteWithoutPermission() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let staged = dir.appendingPathComponent("staged.pdf")
        let destination = dir.appendingPathComponent("out.pdf")
        try Data("new".utf8).write(to: staged)
        try Data("old".utf8).write(to: destination)

        #expect(throws: ExportError.self) { try PandocExporter.install(staged, at: destination, overwrite: false) }
        #expect(try String(contentsOf: destination, encoding: .utf8) == "old")

        try PandocExporter.install(staged, at: destination, overwrite: true)
        #expect(try String(contentsOf: destination, encoding: .utf8) == "new")
        #expect(FileManager.default.fileExists(atPath: staged.path), "the staged file is copied, not consumed")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix(".") }
        #expect(leftovers.isEmpty, "temporary files left: \(leftovers)")
    }

    @Test func installIsAtomicAndLeavesNoTemporaryFiles() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let staged = dir.appendingPathComponent("staged.docx")
        let payload = Data((0..<200_000).map { UInt8($0 % 251) })
        try payload.write(to: staged)
        let destination = dir.appendingPathComponent("Čudna bilješka.docx")
        let before = try FileManager.default.contentsOfDirectory(atPath: dir.path)

        try PandocExporter.install(staged, at: destination, overwrite: false)
        #expect(try Data(contentsOf: destination) == payload)

        // The destination was created with the precomposed (NFC) name, like mdx.
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        let created = Set(names).subtracting(before)
        #expect(created.count == 1)
        #expect(created.first.map { Array($0.utf8) } == Array("\u{10C}udna bilje\u{161}ka.docx".utf8))

        // A failed install (staged file missing) leaves the old destination and no temp files.
        let missing = dir.appendingPathComponent("missing.docx")
        #expect(throws: (any Error).self) { try PandocExporter.install(missing, at: destination, overwrite: true) }
        #expect(try Data(contentsOf: destination) == payload)
        let hidden = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix(".") }
        #expect(hidden.isEmpty)
    }

    @Test func installRejectsAFolderOrMissingParent() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let staged = dir.appendingPathComponent("staged.pdf")
        try Data("x".utf8).write(to: staged)
        let folder = dir.appendingPathComponent("folder.pdf", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #expect(throws: ExportError.self) { try PandocExporter.install(staged, at: folder, overwrite: true) }
        #expect(throws: ExportError.self) {
            try PandocExporter.install(staged, at: dir.appendingPathComponent("nope/x.pdf"), overwrite: true)
        }
    }

    // MARK: DOCX page colour

    @Test func docxBackgroundIsCopiedAfterTheDocumentTag() {
        let reference = #"<?xml version="1.0"?><w:document xmlns:w="w"><w:background w:color="1A1B26"/><w:body/></w:document>"#
        let background = DocxPageBackground.background(in: reference)
        #expect(background == #"<w:background w:color="1A1B26"/>"#)
        #expect(DocxPageBackground.background(in: "<w:document><w:body/></w:document>") == nil)

        let generated = #"<?xml version="1.0"?><w:document xmlns:w="w" xmlns:r="r"><w:body><w:p/></w:body></w:document>"#
        let patched = DocxPageBackground.inserting(background!, into: generated)
        #expect(patched == #"<?xml version="1.0"?><w:document xmlns:w="w" xmlns:r="r"><w:background w:color="1A1B26"/><w:body><w:p/></w:body></w:document>"#)
        // <w:documentFoo> is not the document element.
        #expect(DocxPageBackground.inserting(background!, into: "<w:documentX/>") == nil)
    }

    @Test func warningsAreExtractedFromTheLog() {
        let log = "[WARNING] Could not fetch resource x.png\nnoise\nmdx.lua: za Mermaid dijagrame ...\n"
        #expect(PandocExporter.warnings(in: log) == ["[WARNING] Could not fetch resource x.png", "mdx.lua: za Mermaid dijagrame ..."])
    }

    @Test func defaultOutputIsNextToTheSource() {
        let source = URL(fileURLWithPath: "/notes/paper.v2.md")
        #expect(ExportRequest.defaultOutputURL(for: source, format: .pdf).path == "/notes/paper.v2.pdf")
        #expect(ExportRequest.defaultOutputURL(for: source, format: .docx).path == "/notes/paper.v2.docx")
    }
}
