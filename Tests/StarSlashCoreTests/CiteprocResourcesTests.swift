import Foundation
import Testing
@testable import StarSlashCore

@Suite struct CiteprocResourcesTests {
    static let hasPandoc = ExecutableLocator.find("pandoc") != nil

    private func found(_ meta: String, folder: URL, dataDirectory: URL? = nil) -> CiteprocResources.Found {
        CiteprocResources.found(inJSON: Data(#"{"pandoc-api-version":[1,23],"meta":\#(meta),"blocks":[]}"#.utf8),
                                workingDirectory: folder, dataDirectory: dataDirectory)
    }

    private func inlines(_ text: String) -> String { #"{"t":"MetaInlines","c":[{"t":"Str","c":"\#(text)"}]}"# }

    @Test func urlsInEveryCiteprocKey() throws {
        let dir = try TemporaryDirectory()
        let meta = """
        {"citation-style": \(inlines("https://example.org/a.csl")),
         "bibliography": {"t":"MetaList","c":[\(inlines("refs.bib")),{"t":"MetaString","c":"http://example.org/b.bib"}]},
         "citation-abbreviations": {"t":"MetaInlines","c":[{"t":"Link","c":[["",[],[]],[{"t":"Str","c":"here"}],["ftp://example.org/c.json",""]]}]},
         "title": \(inlines("https://example.org/not-a-resource"))}
        """
        let result = found(meta, folder: dir.url)
        #expect(Set(result.urls) == ["https://example.org/a.csl", "http://example.org/b.bib", "ftp://example.org/c.json"])
        #expect(result.dependentStyles.isEmpty)
        #expect(found(#"{"csl": \#(inlines("apa.csl")), "bibliography": \#(inlines("refs.bib"))}"#, folder: dir.url).isEmpty)
        #expect(found(#"{"csl": \#(inlines("C:/styles/apa.csl"))}"#, folder: dir.url).isEmpty)
    }

    /// A local dependent style names its parent by URL; Pandoc downloads the parent unless it
    /// finds `<name>.csl` in the working directory or its data directory's `csl` folders.
    @Test func dependentStyleNeedsItsParentLocally() throws {
        let dir = try TemporaryDirectory()
        let data = try TemporaryDirectory()
        let dependent = """
        <?xml version="1.0" encoding="utf-8"?>
        <style xmlns="http://purl.org/net/xbiblio/csl" version="1.0" default-locale="hr-HR">
          <info>
            <title>Some Journal</title>
            <link href="http://www.zotero.org/styles/some-journal" rel="self"/>
            <link href="http://www.zotero.org/styles/apa" rel="independent-parent"/>
          </info>
        </style>
        """
        try Data(dependent.utf8).write(to: dir.url.appendingPathComponent("journal.csl"))
        let result = found(#"{"csl": \#(inlines("journal"))}"#, folder: dir.url, dataDirectory: data.url)
        #expect(result.urls == ["http://www.zotero.org/styles/apa"])
        #expect(result.dependentStyles == ["journal"])
        #expect(result.reason.contains("dependent style"))

        // The parent in Pandoc's data directory, or next to the document: nothing to download.
        let csl = data.url.appendingPathComponent("csl")
        try FileManager.default.createDirectory(at: csl, withIntermediateDirectories: true)
        try Data("<style/>".utf8).write(to: csl.appendingPathComponent("apa.csl"))
        #expect(found(#"{"csl": \#(inlines("journal.csl"))}"#, folder: dir.url, dataDirectory: data.url).isEmpty)

        // A dependent style in a data: URI.
        let uri = "data:application/xml;base64," + Data(dependent.utf8).base64EncodedString()
        #expect(found(#"{"csl": \#(inlines(uri))}"#, folder: dir.url, dataDirectory: nil).urls == ["http://www.zotero.org/styles/apa"])
    }

    /// The ways around the check a review found: raw inlines that Pandoc's stringify drops,
    /// entities and late or slash-ended parent links, a dependent default.csl, unreadable output.
    @Test func reviewedBypasses() throws {
        let dir = try TemporaryDirectory()
        let data = try TemporaryDirectory()
        // csl: "http`/`{=latex}://…": Pandoc reads http://…
        let raw = #"{"csl":{"t":"MetaInlines","c":[{"t":"Str","c":"http"},{"t":"RawInline","c":["latex","/"]},{"t":"Str","c":"://127.0.0.1:9/raw.csl"}]}}"#
        #expect(found(raw, folder: dir.url).urls == ["http://127.0.0.1:9/raw.csl"])

        func dependent(_ link: String, padding: Int = 0) -> String {
            #"<?xml version="1.0" encoding="utf-8"?><style xmlns="http://purl.org/net/xbiblio/csl" version="1.0"><info>"#
                + "<!-- " + String(repeating: "x", count: padding) + " -->" + link + "</info></style>"
        }
        try Data(dependent(#"<link rel="independent&#45;parent" href="&#104;ttp://127.0.0.1:9/styles/apa"/>"#).utf8)
            .write(to: dir.url.appendingPathComponent("entity.csl"))
        #expect(found(#"{"csl": \#(inlines("entity.csl"))}"#, folder: dir.url, dataDirectory: data.url).urls == ["http://127.0.0.1:9/styles/apa"])
        try Data(dependent(#"<link href="http://127.0.0.1:9/styles/apa" rel="independent-parent"/>"#, padding: 70_000).utf8)
            .write(to: dir.url.appendingPathComponent("late.csl"))
        #expect(found(#"{"csl": \#(inlines("late.csl"))}"#, folder: dir.url, dataDirectory: data.url).dependentStyles == ["late.csl"])
        // ".../apa/": Pandoc's basename is empty, so a local apa.csl does not help.
        try Data("<style/>".utf8).write(to: dir.url.appendingPathComponent("apa.csl"))
        try Data(dependent(#"<link href="http://127.0.0.1:9/styles/apa/" rel="independent-parent"/>"#).utf8)
            .write(to: dir.url.appendingPathComponent("slash.csl"))
        #expect(found(#"{"csl": \#(inlines("slash.csl"))}"#, folder: dir.url, dataDirectory: data.url).urls == ["http://127.0.0.1:9/styles/apa/"])

        // No csl: Pandoc uses the data folder's default.csl.
        try Data(dependent(#"<link href="http://127.0.0.1:9/styles/x" rel="independent-parent"/>"#).utf8)
            .write(to: data.url.appendingPathComponent("default.csl"))
        #expect(found(#"{"bibliography": \#(inlines("refs.bib"))}"#, folder: dir.url, dataDirectory: data.url).dependentStyles == ["default.csl"])
        #expect(found(#"{"csl": \#(inlines("apa.csl"))}"#, folder: dir.url, dataDirectory: data.url).isEmpty)

        // A csl that is not text (true, a map): Pandoc uses default.csl too.
        #expect(found(#"{"csl": {"t":"MetaBool","c":true}}"#, folder: dir.url, dataDirectory: data.url).dependentStyles == ["default.csl"])
        #expect(found(#"{"csl": {"t":"MetaMap","c":{"a":\#(inlines("apa.csl"))}}}"#, folder: dir.url, dataDirectory: data.url)
                .dependentStyles.contains("default.csl"))

        // A percent-encoded data: URI, which Pandoc decodes before the base64.
        let base64 = Data(dependent(#"<link href="http://127.0.0.1:9/styles/pct" rel="independent-parent"/>"#).utf8).base64EncodedString()
        let encoded = "data:application/xml;base64," + base64.utf8.map { String(format: "%%%02X", $0) }.joined()
        #expect(found(#"{"csl": \#(inlines(encoded))}"#, folder: dir.url, dataDirectory: data.url).urls == ["http://127.0.0.1:9/styles/pct"])
        #expect(!found(#"{"csl": \#(inlines("data:application/xml;base64,%%%"))}"#, folder: dir.url, dataDirectory: data.url).isEmpty)

        // A parent href ending in a space: Pandoc's file name keeps it, so a local apa.csl does not count.
        try Data(dependent(#"<link href="http://127.0.0.1:9/styles/apa " rel="independent-parent"/>"#).utf8)
            .write(to: dir.url.appendingPathComponent("space.csl"))
        #expect(found(#"{"csl": \#(inlines("space.csl"))}"#, folder: dir.url, dataDirectory: data.url).dependentStyles == ["space.csl"])

        // Output that cannot be read is not "nothing to download".
        let unreadable = CiteprocResources.found(inJSON: Data("[[[".utf8), workingDirectory: dir.url, dataDirectory: nil)
        #expect(!unreadable.isEmpty && unreadable.reason.contains("could not be read"))
    }

    /// A body too deeply nested for JSON: the metadata is read without it.
    @Test(.enabled(if: hasPandoc)) func deepDocumentsAreChecked() async throws {
        let dir = try TemporaryDirectory()
        let input = dir.url.appendingPathComponent("deep.md")
        let text = "---\nbibliography: refs.bib\n---\n\n" + String(repeating: "- ", count: 400) + "x\n\n---\ncsl: http://127.0.0.1:9/deep.csl\n...\n"
        try Data(text.utf8).write(to: input)
        let pandoc = try #require(ExecutableLocator.find("pandoc"))
        let result = try await CiteprocResources.check(pandoc: pandoc, input: input, workingDirectory: dir.url,
                                                       environment: ProcessInfo.processInfo.environment)
        #expect(result.urls == ["http://127.0.0.1:9/deep.csl"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.url.path) == ["deep.md"])
    }

    /// What the light front matter parser misses, Pandoc's reader sees: later metadata blocks,
    /// `citation-style`, aliases, tags, folded scalars, escapes and quoted keys.
    @Test(.enabled(if: hasPandoc)) func asksPandocForTheMetadata() async throws {
        let dir = try TemporaryDirectory()
        let input = dir.url.appendingPathComponent("doc.md")
        let text = """
        ---
        bibliography: refs.bib
        u: &u http://127.0.0.1:9/a.csl
        citation-abbreviations: *u
        ---

        Text [@a].

        ---
        citation-style: !!str http://127.0.0.1:9/b.csl
        "csl": "http\\x3a//127.0.0.1:9/d.csl"
        ...
        """
        try Data(text.utf8).write(to: input)
        #expect(Citations.remoteResources(in: FrontMatter.split(text).0).isEmpty)
        let pandoc = try #require(ExecutableLocator.find("pandoc"))
        let result = try await CiteprocResources.check(pandoc: pandoc, input: input, workingDirectory: dir.url,
                                                       environment: ProcessInfo.processInfo.environment)
        #expect(Set(result.urls) == ["http://127.0.0.1:9/a.csl", "http://127.0.0.1:9/b.csl", "http://127.0.0.1:9/d.csl"])

        // The check before Pandoc runs: citation-style counts too.
        #expect(Citations.remoteResources(in: FrontMatter.split("---\ncitation-style: https://x.org/a.csl\n---\n").0)
                == ["https://x.org/a.csl"])
    }

    /// The Pandoc check leaves citeproc off and says why.
    @Test(.enabled(if: hasPandoc)) func pandocCheckLeavesCiteprocOff() async throws {
        let dir = try TemporaryDirectory()
        try Data("@book{a, title={T}, author={Doe, Jane}, year={2020}}".utf8).write(to: dir.url.appendingPathComponent("refs.bib"))
        let text = "---\nbibliography: refs.bib\n---\n\nText [@a].\n\n---\ncsl: http://127.0.0.1:9/late.csl\n...\n"
        let output = try await PandocCheck.render(text, sourceURL: dir.url.appendingPathComponent("doc.md"), library: nil)
        #expect(output.log.contains("http://127.0.0.1:9/late.csl"))
        #expect(output.html.contains("[@a]"))
    }
}
