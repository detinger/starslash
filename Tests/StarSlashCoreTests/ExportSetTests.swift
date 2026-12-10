import Foundation
import Testing
@testable import StarSlashCore

@Suite struct ExportSetTests {
    @Test func storedFormatsReadBackInListOrder() {
        #expect(ExportSet.formats(from: "html,pdf") == [.pdf, .html])
        #expect(ExportSet.formats(from: "docx") == [.docx])
        #expect(ExportSet.stored([.html, .pdf]) == "pdf,html")
        // Nothing usable: PDF.
        #expect(ExportSet.formats(from: "") == [.pdf])
        #expect(ExportSet.formats(from: "epub, ,") == [.pdf])
    }

    @Test func theLastFormatStaysTicked() {
        #expect(ExportSet.setting(.docx, true, in: [.pdf]) == [.pdf, .docx])
        #expect(ExportSet.setting(.pdf, false, in: [.pdf, .docx]) == [.docx])
        #expect(ExportSet.setting(.docx, false, in: [.docx]) == [.docx])
    }

    @Test func outputsSitBesideEachOther() {
        let source = URL(fileURLWithPath: "/notes/Lecture 3.md")
        let base = ExportSet.defaultBase(for: source)
        #expect(ExportSet.outputs(base: base, formats: [.pdf, .html]).map(\.path)
                == ["/notes/Lecture 3.pdf", "/notes/Lecture 3.html"])
        // A single format's default is the one the CLI and Export Again have always used.
        #expect(ExportSet.outputs(base: base, formats: [.docx]) == [ExportRequest.defaultOutputURL(for: source, format: .docx)])
    }

    @Test func aChosenNameLosesOnlyAnExportExtension() {
        #expect(ExportSet.base(forChosen: URL(fileURLWithPath: "/out/report.PDF")).path == "/out/report")
        #expect(ExportSet.base(forChosen: URL(fileURLWithPath: "/out/report.docx")).path == "/out/report")
        #expect(ExportSet.base(forChosen: URL(fileURLWithPath: "/out/notes.v2")).path == "/out/notes.v2")
        #expect(ExportSet.base(forChosen: URL(fileURLWithPath: "/out/report")).path == "/out/report")
    }
}
