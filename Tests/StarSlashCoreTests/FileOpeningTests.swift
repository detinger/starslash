import Foundation
import Testing
@testable import StarSlashCore

@Suite struct FileOpeningTests {
    @Test func documentsOpenAndRunnablesDoNot() throws {
        let dir = try TemporaryDirectory()
        for name in ["photo.png", "paper.pdf", "data.csv", "slides.key", "notes.txt"] {
            #expect(FileOpening.isSafeToOpen(try dir.write(name, "x")), "\(name)")
        }
        for name in ["run.command", "setup.sh", "install.pkg", "Some.app", "go.terminal", "x.webloc", "s.py", "t.scpt"] {
            #expect(!FileOpening.isSafeToOpen(try dir.write(name, "x")), "\(name)")
        }
        // A file with the executable bit, whatever its name.
        let tool = try dir.write("tool", "#!/bin/sh\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        #expect(!FileOpening.isSafeToOpen(tool))
        // Pages that a browser would open and run scripts in.
        for name in ["page.html", "drawing.svg", "saved.webarchive"] {
            #expect(!FileOpening.isSafeToOpen(try dir.write(name, "x")), "\(name)")
        }
        // A harmless-looking name that links to something runnable is judged by its target.
        let app = dir.file("Tool.app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        let disguised = dir.file("guide.pdf")
        try FileManager.default.createSymbolicLink(at: disguised, withDestinationURL: app)
        #expect(!FileOpening.isSafeToOpen(disguised))
        let script = try dir.write("run.command", "x")
        let alias = dir.file("readme.txt")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: script)
        #expect(!FileOpening.isSafeToOpen(alias))
        // A link to a harmless file is fine.
        let picture = dir.file("picture.png")
        try FileManager.default.createSymbolicLink(at: picture, withDestinationURL: dir.file("photo.png"))
        #expect(FileOpening.isSafeToOpen(picture))
        // Folders are revealed, not opened.
        let folder = dir.file("folder")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #expect(!FileOpening.isSafeToOpen(folder))
    }
}
