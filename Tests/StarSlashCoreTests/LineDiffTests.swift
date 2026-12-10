import Foundation
import Testing
@testable import StarSlashCore

@Suite struct LineDiffTests {
    private func render(_ lines: [LineDiff.Line]) -> [String] {
        lines.map { line in
            switch line.kind {
            case .same: " " + line.text
            case .removed: "-" + line.text
            case .added: "+" + line.text
            case .skipped(let n): "… \(n)"
            }
        }
    }

    @Test func simpleEdits() throws {
        let lines = try #require(LineDiff.diff("a\nb\nc\nd", "a\nB\nc\nd\ne"))
        #expect(render(lines) == [" a", "-b", "+B", " c", " d", "+e"])
        #expect(lines.map(\.oldNumber) == [1, 2, nil, 3, 4, nil])
        #expect(lines.map(\.newNumber) == [1, nil, 2, 3, 4, 5])
        #expect(render(try #require(LineDiff.diff("same", "same"))) == [" same"])
        #expect(render(try #require(LineDiff.diff("", "x"))) == ["-", "+x"])
    }

    @Test func hunksKeepContext() throws {
        let old = (1...20).map(String.init).joined(separator: "\n")
        let new = old.replacingOccurrences(of: "\n10\n", with: "\nten\n")
        let hunks = LineDiff.hunks(try #require(LineDiff.diff(old, new)), context: 2)
        #expect(render(hunks) == ["… 7", " 8", " 9", "-10", "+ten", " 11", " 12", "… 8"])
        #expect(LineDiff.hunks(try #require(LineDiff.diff(old, old))).isEmpty)
    }

    @Test func wordChangesInAParagraph() throws {
        let old = "Rezultati pokazuju da je model točan u 80 % slučajeva, što je dobro."
        let new = "Rezultati jasno pokazuju da je model točan u 85 % slučajeva, što je vrlo dobro."
        let changes = try #require(LineDiff.wordChanges(old, new))
        let o = old as NSString, n = new as NSString
        #expect(changes.old.map(o.substring(with:)) == ["80"])
        #expect(changes.new.map(n.substring(with:)) == ["jasno ", "85", "vrlo "])
        // Too little in common: no word highlights.
        #expect(LineDiff.wordChanges("Prvi odlomak o metodi.", "Sasvim drugačiji tekst ovdje.") == nil)
        // Decomposed letters stay inside their word.
        let decomposed = "Čvor".decomposedStringWithCanonicalMapping
        let words = try #require(LineDiff.wordChanges("\(decomposed) je ovdje", "\(decomposed) je tamo"))
        #expect(words.new.map((("\(decomposed) je tamo") as NSString).substring(with:)) == ["tamo"])
    }

    @Test func highlightingPairsRemovedAndAddedLines() throws {
        let lines = try #require(LineDiff.diff("# Naslov\nPrvi odlomak ima tri riječi.\nKraj", "# Naslov\nPrvi odlomak ima četiri riječi.\nKraj\nNovo"))
        let marked = LineDiff.highlightingWords(lines)
        #expect(render(marked) == [" # Naslov", "-Prvi odlomak ima tri riječi.", "+Prvi odlomak ima četiri riječi.", " Kraj", "+Novo"])
        #expect(marked[1].changes.map((marked[1].text as NSString).substring(with:)) == ["tri"])
        #expect(marked[2].changes.map((marked[2].text as NSString).substring(with:)) == ["četiri"])
        #expect(marked[4].changes.isEmpty)
    }

    @Test func givesUpPastTheLimit() {
        let old = (1...100).map { "a\($0)" }.joined(separator: "\n")
        let new = (1...100).map { "b\($0)" }.joined(separator: "\n")
        #expect(LineDiff.diff(old, new, maxEdits: 50) == nil)
        #expect(LineDiff.diff(old, new, maxEdits: 500) != nil)
    }

    /// Random documents: the diff rebuilds both versions and is as short as an LCS says.
    @Test func randomDiffsAreCorrectAndMinimal() throws {
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<300 {
            let a = (0..<Int.random(in: 0...12, using: &generator)).map { _ in String("abcd".randomElement(using: &generator)!) }
            let b = (0..<Int.random(in: 0...12, using: &generator)).map { _ in String("abcd".randomElement(using: &generator)!) }
            let lines = try #require(LineDiff.diff(a.joined(separator: "\n"), b.joined(separator: "\n")))
            let rebuiltOld = lines.filter { $0.kind != .added }.map(\.text)
            let rebuiltNew = lines.filter { $0.kind != .removed }.map(\.text)
            #expect(rebuiltOld == (a.isEmpty ? [""] : a))
            #expect(rebuiltNew == (b.isEmpty ? [""] : b))
            let edits = lines.filter { $0.kind != .same }.count
            let x = a.isEmpty ? [""] : a, y = b.isEmpty ? [""] : b
            #expect(edits == x.count + y.count - 2 * lcs(x, y), "\(a) → \(b)")
        }
    }

    private func lcs(_ a: [String], _ b: [String]) -> Int {
        var table = [[Int]](repeating: [Int](repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in 1...max(a.count, 1) where i <= a.count {
            for j in 1...max(b.count, 1) where j <= b.count {
                table[i][j] = a[i - 1] == b[j - 1] ? table[i - 1][j - 1] + 1 : max(table[i - 1][j], table[i][j - 1])
            }
        }
        return table[a.count][b.count]
    }

    @Test func largeDocumentWithALocalEditIsFast() throws {
        let old = (1...50_000).map { "Line \($0) of a long document." }.joined(separator: "\n")
        let new = old.replacingOccurrences(of: "Line 25000 of", with: "Line 25000 (edited) of")
        let start = ContinuousClock.now
        let lines = try #require(LineDiff.diff(old, new))
        #expect(LineDiff.hunks(lines).count == 10)  // skipped, 3 context, -, +, 3 context, skipped
        #expect(ContinuousClock.now - start < .seconds(2))
    }
}
