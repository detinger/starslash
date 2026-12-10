import Foundation
import Testing
@testable import StarSlashCore

@Suite struct MarkdownLinksTests {
    typealias L = MarkdownLinks
    let doc = URL(fileURLWithPath: "/Users/a/Notes/Thesis", isDirectory: true)

    @Test func relativePaths() {
        #expect(L.relativePath(from: doc, to: URL(fileURLWithPath: "/Users/a/Notes/Thesis/images/x.png")) == "images/x.png")
        #expect(L.relativePath(from: doc, to: URL(fileURLWithPath: "/Users/a/Notes/Other/y.md")) == "../Other/y.md")
        #expect(L.relativePath(from: doc, to: URL(fileURLWithPath: "/Users/a/Desktop/z.png")) == "../../Desktop/z.png")
        #expect(L.relativePath(from: doc, to: URL(fileURLWithPath: "/Users/a/Notes/Thesis/./sub/../w.md")) == "w.md")
    }

    @Test func destinations() {
        #expect(L.destination("images/x.png") == "images/x.png")
        #expect(L.destination("slike/šuma.png") == "slike/šuma.png")
        #expect(L.destination("images/my shot.png") == "<images/my shot.png>")
        #expect(L.destination("a (1).md") == "<a (1).md>")
        #expect(L.destination("odd<name>.md") == "odd%3Cname%3E.md")
    }

    @Test func links() {
        #expect(L.link(to: URL(fileURLWithPath: "/Users/a/Notes/Thesis/images/Slika 1.PNG"), from: doc) == "![](<images/Slika 1.PNG>)")
        #expect(L.link(to: URL(fileURLWithPath: "/Users/a/Notes/Thesis/ch1.md"), from: doc) == "[ch1.md](ch1.md)")
        #expect(L.link(to: URL(fileURLWithPath: "/Users/a/Notes/Thesis/data[1].csv"), from: doc) == "[data\\[1\\].csv](data[1].csv)")
    }

    @Test func pastedImageNames() {
        var c = DateComponents()
        (c.year, c.month, c.day, c.hour, c.minute, c.second) = (2026, 12, 9, 7, 5, 3)
        let date = Calendar(identifier: .gregorian).date(from: c)!
        #expect(L.pastedImageName(at: date) == "image-20261209-070503.png")
    }

    @Test func attachmentsAreCreatedButNeverReplaced() throws {
        let dir = try TemporaryDirectory()
        let url = dir.url.appendingPathComponent("images/image.png")
        try L.writeAttachment(Data([1, 2, 3]), to: url)
        #expect(try Data(contentsOf: url) == Data([1, 2, 3]))
        #expect(throws: (any Error).self) { try L.writeAttachment(Data([9]), to: url) }
        #expect(try Data(contentsOf: url) == Data([1, 2, 3]))
    }

    @Test func findsTheDestinationBeingTyped() {
        #expect(L.destinationContext(beforeCaret: "See [notes](") == .init(start: 12, isImage: false, partial: ""))
        #expect(L.destinationContext(beforeCaret: "![](images/sl") == .init(start: 4, isImage: true, partial: "images/sl"))
        #expect(L.destinationContext(beforeCaret: "[a [nested] b](ch") == .init(start: 15, isImage: false, partial: "ch"))
        #expect(L.destinationContext(beforeCaret: "[x](<my fi") == .init(start: 4, isImage: false, partial: "<my fi"))
        #expect(L.destinationContext(beforeCaret: "[x](#uvod") == .init(start: 4, isImage: false, partial: "#uvod"))
        // Not in a destination.
        #expect(L.destinationContext(beforeCaret: "[x](a.md) and (") == nil)
        #expect(L.destinationContext(beforeCaret: "f(x") == nil)
        #expect(L.destinationContext(beforeCaret: "[x](a.md \"title") == nil)
        #expect(L.destinationContext(beforeCaret: "x](y") == nil)
    }

    @Test func completesRelativePaths() {
        let folder = URL(fileURLWithPath: "/w/notes", isDirectory: true)
        let files = ["/w/notes/uvod.md", "/w/notes/images/slika 1.png", "/w/notes/ch/zakljucak.md", "/w/other/readme.md"]
            .map { URL(fileURLWithPath: $0) }
        #expect(L.completions(for: "", files: files, from: folder)
                == ["uvod.md", "ch/zakljucak.md", "<images/slika 1.png>", "../other/readme.md"])
        #expect(L.completions(for: "zak", files: files, from: folder).first == "ch/zakljucak.md")
        #expect(L.completions(for: "<slika", files: files, from: folder).first == "<images/slika 1.png>")
        #expect(L.completions(for: "readme", files: files, from: folder) == ["../other/readme.md"])
    }
}
