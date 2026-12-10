import Foundation
import Testing
@testable import StarSlashCore

@Suite struct FuzzyMatchTests {
    @Test func requiresCharactersInOrder() {
        #expect(FuzzyMatch.match("rdm", in: "README.md") != nil)
        #expect(FuzzyMatch.match("mdr", in: "README.md") == nil)
        #expect(FuzzyMatch.match("xyz", in: "README.md") == nil)
    }

    @Test func emptyQueryMatchesEverything() {
        #expect(FuzzyMatch.match("", in: "anything")?.positions == [])
        #expect(FuzzyMatch.match("   ", in: "anything") != nil)
    }

    @Test func ignoresCaseDiacriticsAndSpaces() {
        #expect(FuzzyMatch.match("cvor", in: "Notes/Čvor.md") != nil)
        #expect(FuzzyMatch.match("ČVOR", in: "notes/cvor.md") != nil)
        #expect(FuzzyMatch.match("std md", in: "Fixtures/standard.md") != nil)
    }

    @Test func positionsPointAtTheMatchedCharacters() throws {
        let candidate = "Fixtures/standard.md"
        let result = try #require(FuzzyMatch.match("stdmd", in: candidate))
        let chars = Array(candidate)
        #expect(result.positions.count == 5)
        #expect(result.positions == result.positions.sorted())
        #expect(String(result.positions.map { chars[$0] }).lowercased() == "stdmd")
        // The file name is matched, not the "s" and "t" in "Fixtures".
        #expect(result.positions.allSatisfy { $0 >= "Fixtures/".count })
    }

    @Test func prefixOfFileNameBeatsScatteredMatch() throws {
        let prefix = try #require(FuzzyMatch.match("intro", in: "Notes/intro.md"))
        let scattered = try #require(FuzzyMatch.match("intro", in: "Notes/in the rough.md"))
        #expect(prefix.score > scattered.score)
    }

    @Test func fileNameBeatsFolderName() throws {
        let inName = try #require(FuzzyMatch.match("paper", in: "Research/drafts/paper.md"))
        let inFolder = try #require(FuzzyMatch.match("paper", in: "Research/paper/notes.md"))
        #expect(inName.score > inFolder.score)
    }

    @Test func wordStartsBeatMidWordMatches() throws {
        let words = try #require(FuzzyMatch.match("tp", in: "toggle preview"))
        let midWord = try #require(FuzzyMatch.match("tp", in: "outputs"))
        #expect(words.score > midWord.score)
    }

    @Test func rankOrdersByScoreThenLength() {
        let items = ["Notes/archive/old intro draft.md", "Notes/intro.md", "Notes/introduction.md", "Notes/other.md"]
        let ranked = FuzzyMatch.rank("intro", items, limit: 10) { $0 }.map(\.item)
        #expect(ranked.first == "Notes/intro.md")
        #expect(!ranked.contains("Notes/other.md"))
        #expect(ranked.count == 3)
        #expect(FuzzyMatch.rank("intro", items, limit: 1) { $0 }.count == 1)
    }

    @Test func tiesAtTheLimitAreBrokenAlphabetically() {
        // Same score and length: the limit keeps the alphabetically first, in order.
        let ranked = FuzzyMatch.rank("a", ["xa3", "xa10", "xa1", "xa2"], limit: 2) { $0 }.map(\.item)
        #expect(ranked == ["xa1", "xa2"])
        #expect(FuzzyMatch.rank("a", ["xa"], limit: 0) { $0 }.isEmpty)
    }

    @Test func foldsLatinLettersFromTheTable() {
        #expect(FuzzyMatch.match("cszdj", in: "ČŠŽĐĴ") != nil)
        #expect(FuzzyMatch.match("muller", in: "Müller") != nil)
        #expect(FuzzyMatch.match("ł", in: "Łódź") != nil)
        #expect(FuzzyMatch.foldKey("·") == FuzzyMatch.foldKey("·"))
        #expect(FuzzyMatch.foldKey("ǅ") != 0)
    }

    @Test func veryLongCandidatesStillMatch() throws {
        let long = String(repeating: "a/", count: 600) + "target.md"
        let result = try #require(FuzzyMatch.match("target", in: long))
        #expect(result.positions.count == 6)
    }
}

@Suite struct WorkspaceFilesTests {
    @Test func listsFilesRecursivelySkippingHiddenAndIgnored() throws {
        let tmp = try TemporaryDirectory()
        let fm = FileManager.default
        for dir in ["Notes/chapter 1", ".git/objects", "node_modules/pkg", ".hidden", "Tool.app/Contents"] {
            try fm.createDirectory(at: tmp.file(dir), withIntermediateDirectories: true)
        }
        for file in ["Notes/a.md", "Notes/chapter 1/b.md", "Notes/chapter 1/fig.png", ".git/objects/x",
                     "node_modules/pkg/index.js", ".hidden/secret.md", ".DS_Store", "top.md",
                     "Tool.app/Contents/Info.plist", ".cloud.md.icloud"] {
            try tmp.write(file, "x")
        }
        let listing = try WorkspaceFiles.list(roots: [tmp.url])
        let root = tmp.url.lastPathComponent
        let paths = Set(listing.files.map(\.displayPath))
        #expect(paths == [
            "\(root)/Notes/a.md", "\(root)/Notes/chapter 1/b.md", "\(root)/Notes/chapter 1/fig.png",
            "\(root)/top.md", "\(root)/Tool.app", "\(root)/cloud.md",
        ])
        #expect(!listing.truncated)
        let placeholder = try #require(listing.files.first { $0.name == "cloud.md" })
        #expect(placeholder.cloudStatus == .notDownloaded)
        #expect(placeholder.url.lastPathComponent == "cloud.md")
        #expect(listing.files.first { $0.name == "a.md" }?.isMarkdown == true)
    }

    @Test func stopsAtTheLimit() throws {
        let tmp = try TemporaryDirectory()
        for i in 0..<30 { try tmp.write("f\(i).md", "x") }
        let listing = try WorkspaceFiles.list(roots: [tmp.url], limit: 10)
        #expect(listing.files.count == 10)
        #expect(listing.truncated)
    }

    @Test func overlappingRootsListEachFileOnce() throws {
        let tmp = try TemporaryDirectory()
        try FileManager.default.createDirectory(at: tmp.file("sub"), withIntermediateDirectories: true)
        try tmp.write("sub/x.md", "x")
        let listing = try WorkspaceFiles.list(roots: [tmp.url, tmp.file("sub")])
        #expect(listing.files.filter { $0.name == "x.md" }.count == 1)
    }

    @Test func tenThousandFilesListQuickly() throws {
        let tmp = try TemporaryDirectory()
        let fm = FileManager.default
        for d in 0..<100 {
            let dir = tmp.file("dir \(d)")
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            for f in 0..<100 { fm.createFile(atPath: dir.appendingPathComponent("note \(f).md").path, contents: nil) }
        }
        let clock = ContinuousClock()
        let start = clock.now
        let listing = try WorkspaceFiles.list(roots: [tmp.url])
        let elapsed = clock.now - start
        #expect(listing.files.count == 10_000)
        // Generous bound for slow CI machines; locally this takes a fraction of it.
        #expect(elapsed < .seconds(5), "listing 10,000 files took \(elapsed)")
        print("WorkspaceFiles.list: 10,000 files in \(elapsed)")

        // Quick Open prepares candidates once per listing and ranks them on every keystroke.
        let prepared = listing.files.map { ($0, FuzzyMatch.Candidate($0.displayPath)) }
        let rankStart = clock.now
        let ranked = FuzzyMatch.rank(FuzzyMatch.Query("dir 42 note 7"), prepared, limit: 50) { $0.1 }
            .map { (item: $0.item.0, result: $0.result) }
        let rankElapsed = clock.now - rankStart
        #expect(ranked.first?.item.displayPath.hasSuffix("dir 42/note 7.md") == true)
        #expect(rankElapsed < .seconds(5), "ranking 10,000 paths took \(rankElapsed)")
        print("FuzzyMatch.rank: 10,000 paths in \(rankElapsed)")
    }
}
