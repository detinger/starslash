import Foundation
import Testing
@testable import StarSlashCore

@Suite struct DirectoryListerTests {
    private func makeTree() throws -> TemporaryDirectory {
        let tmp = try TemporaryDirectory()
        let fm = FileManager.default
        for dir in ["zeta", "Alpha", ".git", ".hidden-dir", "node_modules", "chapter 10", "chapter 2"] {
            try fm.createDirectory(at: tmp.file(dir), withIntermediateDirectories: true)
        }
        for file in ["b.md", "A.markdown", "notes.txt", ".DS_Store", ".secret.md", "file 10.md", "file 2.md", "Čvor.md"] {
            try tmp.write(file, "x")
        }
        return tmp
    }

    @Test func foldersFirstThenNaturalOrder() throws {
        let tmp = try makeTree()
        let entries = try DirectoryLister.list(tmp.url)
        #expect(entries.map(\.name) == [
            "Alpha", "chapter 2", "chapter 10", "zeta",
            "A.markdown", "b.md", "Čvor.md", "file 2.md", "file 10.md", "notes.txt",
        ])
        #expect(entries.prefix(4).allSatisfy { $0.isDirectory })
        #expect(entries.dropFirst(4).allSatisfy { !$0.isDirectory })
        #expect(entries.allSatisfy { $0.cloudStatus == .local })
    }

    @Test func hiddenAndIgnoredEntriesAreSkipped() throws {
        let tmp = try makeTree()
        let names = Set(try DirectoryLister.list(tmp.url).map(\.name))
        for skipped in [".git", ".hidden-dir", ".DS_Store", ".secret.md", "node_modules"] {
            #expect(!names.contains(skipped), "\(skipped) should be skipped")
        }
    }

    @Test func showHiddenStillSkipsGitAndDSStore() throws {
        let tmp = try makeTree()
        let names = Set(try DirectoryLister.list(tmp.url, showHidden: true).map(\.name))
        #expect(names.contains(".hidden-dir"))
        #expect(names.contains(".secret.md"))
        #expect(!names.contains(".git"))
        #expect(!names.contains(".DS_Store"))
        #expect(!names.contains("node_modules"))
    }

    @Test func markdownDetection() throws {
        let tmp = try makeTree()
        let entries = try DirectoryLister.list(tmp.url)
        let markdown = Set(entries.filter { $0.isMarkdown }.map(\.name))
        #expect(markdown == ["A.markdown", "b.md", "Čvor.md", "file 2.md", "file 10.md"])
    }

    @Test func packagesAreNotDirectories() throws {
        let tmp = try TemporaryDirectory()
        try FileManager.default.createDirectory(at: tmp.file("Doc.textbundle"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: tmp.file("Plain"), withIntermediateDirectories: true)
        let entries = try DirectoryLister.list(tmp.url)
        let plain = try #require(entries.first { $0.name == "Plain" })
        #expect(plain.isDirectory)
        // Whether .textbundle is registered as a package depends on installed apps; only assert it is listed.
        #expect(entries.contains { $0.name == "Doc.textbundle" })
    }

    @Test func legacyICloudPlaceholderIsListedAsNotDownloaded() throws {
        let tmp = try TemporaryDirectory()
        try tmp.write(".Remote Notes.md.icloud", "placeholder")
        try tmp.write("local.md", "x")
        let entries = try DirectoryLister.list(tmp.url)
        let remote = try #require(entries.first { $0.name == "Remote Notes.md" })
        #expect(remote.cloudStatus == .notDownloaded)
        #expect(remote.url.lastPathComponent == "Remote Notes.md")
        #expect(remote.isMarkdown)
    }

    @Test func missingDirectoryThrows() throws {
        let tmp = try TemporaryDirectory()
        #expect(throws: (any Error).self) { try DirectoryLister.list(tmp.file("nope")) }
    }
}

@Suite struct FileNamingTests {
    @Test func cleansTypedNames() {
        #expect(FileNaming.newItemName("  Notes  ", isFolder: false) == "Notes.md")
        #expect(FileNaming.newItemName("draft.qmd", isFolder: false) == "draft.qmd")
        #expect(FileNaming.newItemName("v1.2 plan", isFolder: false) == "v1.2 plan.md")  // "2 plan" is no extension
        #expect(FileNaming.newItemName(".gitignore", isFolder: false) == ".gitignore")
        #expect(FileNaming.newItemName("Chapters", isFolder: true) == "Chapters")
        #expect(FileNaming.newItemName("Bilješke", isFolder: false) == "Bilješke.md")
        for bad in ["", "   ", ".", "..", "a/b", "a:b"] {
            #expect(FileNaming.newItemName(bad, isFolder: false) == nil)
        }
    }

    @Test func numbersTakenNames() {
        let taken: Set = ["Untitled.md", "Untitled 2.md", "New Folder"]
        #expect(FileNaming.availableName("Untitled.md") { taken.contains($0) } == "Untitled 3.md")
        #expect(FileNaming.availableName("New Folder") { taken.contains($0) } == "New Folder 2")
        #expect(FileNaming.availableName("Free.md") { taken.contains($0) } == "Free.md")
    }
}
