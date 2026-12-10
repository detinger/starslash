import Foundation
import Testing
@testable import StarSlashCore

@Suite struct LiteralSearchTests {
    /// Every occurrence by NSString's own literal search, one past the last start each time.
    private func reference(_ needle: String, _ haystack: String) -> [Int] {
        let text = haystack as NSString
        var found: [Int] = []
        var start = 0
        while start < text.length {
            let range = text.range(of: needle, options: .literal, range: NSRange(location: start, length: text.length - start))
            guard range.location != NSNotFound else { break }
            found.append(range.location)
            start = range.location + 1
        }
        return found
    }

    @Test func findsWhatNSStringFinds() {
        let cases: [(String, String)] = [
            ("a", "banana"), ("ana", "banana"), ("aa", "aaaa"), ("abab", "abababab"), ("x", "banana"),
            ("banana", "ban"), ("č", "čaćač"), ("🙂", "a🙂b🙂"), ("e\u{301}", "café é e\u{301}"),
            ("\n- ", "- a\n- b\n- c"), ("aab", "aaab aab aaaab"),
        ]
        for (needle, haystack) in cases {
            #expect(LiteralSearch.occurrences(of: needle, in: haystack as NSString) == reference(needle, haystack), "\(needle) in \(haystack)")
        }
        // Random text over a small alphabet: many partial matches.
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<200 {
            let haystack = String((0..<Int.random(in: 0...60, using: &generator)).map { _ in "ab\n".randomElement(using: &generator)! })
            let needle = String((0..<Int.random(in: 1...5, using: &generator)).map { _ in "ab\n".randomElement(using: &generator)! })
            #expect(LiteralSearch.occurrences(of: needle, in: haystack as NSString) == reference(needle, haystack))
        }
        #expect(LiteralSearch.occurrences(of: "", in: "abc" as NSString).isEmpty)
        #expect(LiteralSearch.occurrences(of: "a", in: "" as NSString).isEmpty)
        #expect(LiteralSearch.occurrences(of: "a", in: "aaaa" as NSString, limit: 2) == [0, 1])
    }

    /// The case NSString takes about half a minute for (2 MB of "a", 10 KB of "a" then "b").
    @Test func repeatedTextIsLinear() {
        let haystack = String(repeating: "a", count: 2_000_000) as NSString
        let start = Date()
        #expect(LiteralSearch.occurrences(of: String(repeating: "a", count: 10_000) + "b", in: haystack, limit: 2).isEmpty)
        #expect(LiteralSearch.occurrences(of: String(repeating: "a", count: 400_000) + "b", in: haystack, limit: 2).isEmpty)
        #expect(Date().timeIntervalSince(start) < 2)
    }
}
