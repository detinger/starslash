import Foundation
import Testing
@testable import StarSlashCore

@Suite struct ViewerKindTests {
    private func kind(_ name: String) -> ViewerKind? { ViewerKind(url: URL(fileURLWithPath: "/notes/" + name)) }

    @Test func imagesPDFsAndOfficeFilesHaveAViewer() {
        #expect(kind("figure.png") == .image)
        #expect(kind("Photo.JPG") == .image)
        #expect(kind("scan.heic") == .image)
        #expect(kind("chart.tiff") == .image)
        #expect(kind("paper.pdf") == .pdf)
        #expect(kind("paper.PDF") == .pdf)
        #expect(kind("syllabus.docx") == .quickLook)
        #expect(kind("lecture.pptx") == .quickLook)
        #expect(kind("grades.xlsx") == .quickLook)
        #expect(kind("talk.key") == .quickLook)
        #expect(kind("letter.rtf") == .quickLook)
    }

    @Test func textAndActiveContentStayWithTheEditorOrTheirApps() {
        // Text the editor opens: a page or an SVG is never drawn (or run) by a viewer tab.
        for name in ["notes.md", "page.html", "logo.svg", "data.csv", "refs.bib", "README", "style.css"] {
            #expect(kind(name) == nil, "\(name)")
        }
        // Media, archives and programs stay with their apps.
        for name in ["talk.mp4", "voice.m4a", "bundle.zip", "Tool.app", "script.sh", "photo.png.app"] {
            #expect(kind(name) == nil, "\(name)")
        }
    }
}
