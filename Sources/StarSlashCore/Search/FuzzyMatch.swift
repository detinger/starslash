import Foundation

/// Fuzzy matching for Quick Open, the command palette and heading lists (PLAN.md §2: `⌘P`, `⌘⇧P`).
///
/// The query's characters must appear in order in the candidate, ignoring case and diacritics
/// (`cvor` finds `Čvor.md`, `d` finds `Đ`); spaces in the query are ignored. Among the possible alignments the
/// best-scoring one is chosen, after the fzy algorithm: matches at the start of a word or path
/// component and runs of consecutive characters score high, gaps cost a little. Matches inside the
/// last path component (the file name) get an extra bonus so `std` prefers `standard.md` to a
/// path that merely passes through `std`-like folders.
///
/// For lists that are matched on every keystroke, prepare each `Candidate` once and reuse it.
public enum FuzzyMatch {
    public struct Result: Sendable, Equatable {
        public var score: Double
        /// Indices into the candidate's `Character` array, ascending, for highlighting.
        public var positions: [Int]

        public init(score: Double, positions: [Int]) {
            self.score = score
            self.positions = positions
        }
    }

    /// A candidate string folded and annotated once, so repeated queries only run the alignment.
    public struct Candidate: Sendable {
        public let text: String
        let folded: [UInt32]
        let bonus: [Double]
        let fileNameStart: Int

        public init(_ text: String) {
            self.text = text
            let chars = Array(text)
            folded = chars.map(FuzzyMatch.foldKey)
            bonus = FuzzyMatch.bonuses(chars)
            fileNameStart = (chars.lastIndex(of: "/") ?? -1) + 1
        }
    }

    /// A query folded once per keystroke.
    public struct Query: Sendable {
        let needle: [UInt32]
        public var isEmpty: Bool { needle.isEmpty }

        public init(_ text: String) {
            needle = text.filter { $0 != " " }.map(FuzzyMatch.foldKey)
        }
    }

    static let gapLeading = -0.005
    static let gapTrailing = -0.005
    static let gapInner = -0.01
    static let matchConsecutive = 1.0
    static let matchSlash = 0.9
    static let matchWord = 0.8
    static let matchCapital = 0.7
    static let matchDot = 0.6
    static let fileNameBonus = 0.25

    /// Candidates longer than this are matched greedily instead of with the quadratic alignment.
    static let maxScoredLength = 512

    /// Returns nil when the query's characters do not all occur in order.
    public static func match(_ query: String, in candidate: String) -> Result? {
        match(Query(query), Candidate(candidate))
    }

    public static func match(_ query: Query, _ candidate: Candidate) -> Result? {
        let needle = query.needle, hay = candidate.folded
        if needle.isEmpty { return Result(score: 0, positions: []) }
        guard isSubsequence(needle, of: hay) else { return nil }
        let n = needle.count, m = hay.count
        if m > maxScoredLength { return greedy(needle, hay) }
        if n == m { return Result(score: .infinity, positions: Array(0..<m)) }

        let bonus = candidate.bonus, fileNameStart = candidate.fileNameStart
        // D[i*m+j]: best score with needle[i] matched exactly at hay[j].
        // M[i*m+j]: best score for needle[0...i] within hay[0...j].
        var D = [Double](repeating: -.infinity, count: n * m)
        var M = D
        for i in 0..<n {
            var prevScore = -Double.infinity
            let gap = i == n - 1 ? gapTrailing : gapInner
            let row = i * m, previousRow = row - m
            for j in 0..<m {
                if needle[i] == hay[j] {
                    var score = -Double.infinity
                    let inFileName = j >= fileNameStart ? fileNameBonus : 0
                    if i == 0 {
                        score = Double(j) * gapLeading + bonus[j] + inFileName
                    } else if j > 0 {
                        score = max(M[previousRow + j - 1] + bonus[j] + inFileName,
                                    D[previousRow + j - 1] + matchConsecutive + inFileName)
                    }
                    D[row + j] = score
                    prevScore = max(score, prevScore + gap)
                } else {
                    prevScore = prevScore + gap
                }
                M[row + j] = prevScore
            }
        }

        // Trace back the alignment that produced M[n-1][m-1] (as fzy does).
        var positions = [Int](repeating: 0, count: n)
        var matchRequired = false
        var j = m - 1
        for i in stride(from: n - 1, through: 0, by: -1) {
            while j >= 0 {
                let d = D[i * m + j]
                if d != -.infinity, matchRequired || d == M[i * m + j] {
                    let inFileName = j >= fileNameStart ? fileNameBonus : 0
                    matchRequired = i > 0 && j > 0 && d == D[(i - 1) * m + j - 1] + matchConsecutive + inFileName
                    positions[i] = j
                    j -= 1
                    break
                }
                j -= 1
            }
        }
        return Result(score: M[n * m - 1], positions: positions)
    }

    /// Ranks candidates by score (then by shorter text, then alphabetically) and keeps `limit`.
    /// Checks for cancellation periodically, so it can run in a task that a newer keystroke cancels.
    public static func rank<T>(_ query: Query, _ items: [T], limit: Int, candidate: (T) -> Candidate) -> [(item: T, result: Result)] {
        var matched: [(item: T, result: Result, text: String)] = []
        var scores: [Double] = [], lengths: [Int] = []
        for (index, item) in items.enumerated() {
            if index % 1024 == 0, Task.isCancelled { return [] }
            let prepared = candidate(item)
            if let result = match(query, prepared) {
                matched.append((item, result, prepared.text))
                scores.append(result.score)
                lengths.append(prepared.folded.count)
            }
        }
        guard limit > 0, !matched.isEmpty else { return [] }
        // Score and length first, sorting indices (cheap); the alphabetical tie-break only where
        // it decides what is kept and in what order: the first `limit` and the items tied with
        // the last of them.
        var order = Array(matched.indices)
        order.sort { a, b in scores[a] != scores[b] ? scores[a] > scores[b] : lengths[a] < lengths[b] }
        var end = min(limit, order.count)
        let last = order[end - 1]
        while end < order.count, scores[order[end]] == scores[last], lengths[order[end]] == lengths[last] { end += 1 }
        var kept = order[..<end]
        kept.sort { a, b in
            if scores[a] != scores[b] { return scores[a] > scores[b] }
            if lengths[a] != lengths[b] { return lengths[a] < lengths[b] }
            return matched[a].text.localizedStandardCompare(matched[b].text) == .orderedAscending
        }
        return kept.prefix(limit).map { (matched[$0].item, matched[$0].result) }
    }

    /// Convenience for small lists: prepares each candidate on the fly.
    public static func rank<T>(_ query: String, _ items: [T], limit: Int, text: (T) -> String) -> [(item: T, result: Result)] {
        rank(Query(query), items, limit: limit) { Candidate(text($0)) }
    }

    // MARK: Helpers

    /// Case- and diacritic-folded key of one character (`Č` → `c`). ASCII takes a fast path.
    static func foldKey(_ c: Character) -> UInt32 {
        if let ascii = c.asciiValue {
            return UInt32(ascii >= 65 && ascii <= 90 ? ascii + 32 : ascii)
        }
        // Latin letters with diacritics (and other characters up to U+024F) from a table built
        // once: folding through Foundation for each one is slow in long lists.
        let scalars = c.unicodeScalars
        if scalars.count == 1, let scalar = scalars.first, scalar.value < UInt32(latinFolds.count) {
            return latinFolds[Int(scalar.value)]
        }
        return slowFold(c)
    }

    private static func slowFold(_ c: Character) -> UInt32 {
        let folded = String(c).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        return folded.unicodeScalars.first?.value ?? c.unicodeScalars.first?.value ?? 0
    }

    /// Letters with a stroke are letters of their own to Foundation, but people type them as
    /// the plain letter (`d` for `Đ` in Croatian names, `l` for `Ł`).
    private static let strokeLetters: [UInt32: Character] = [
        0xD0: "d", 0xF0: "d", 0x110: "d", 0x111: "d", 0x141: "l", 0x142: "l", 0xD8: "o", 0xF8: "o",
        0x126: "h", 0x127: "h", 0x131: "i", 0x166: "t", 0x167: "t", 0x180: "b", 0x197: "i", 0x268: "i",
    ]

    private static let latinFolds: [UInt32] = (0..<0x250).map { value in
        guard let scalar = Unicode.Scalar(UInt32(value)) else { return UInt32(value) }
        if let plain = strokeLetters[UInt32(value)]?.asciiValue { return UInt32(plain) }
        return slowFold(Character(scalar))
    }

    static func isSubsequence(_ needle: [UInt32], of hay: [UInt32]) -> Bool {
        var i = 0
        for c in hay where c == needle[i] {
            i += 1
            if i == needle.count { return true }
        }
        return false
    }

    private static func greedy(_ needle: [UInt32], _ hay: [UInt32]) -> Result {
        var positions: [Int] = []
        var i = 0
        for (j, c) in hay.enumerated() where i < needle.count && c == needle[i] {
            positions.append(j)
            i += 1
        }
        let span = Double((positions.last ?? 0) - (positions.first ?? 0))
        return Result(score: -span * abs(gapInner), positions: positions)
    }

    /// Per-position bonus for starting a match there, from the previous character.
    static func bonuses(_ chars: [Character]) -> [Double] {
        var result = [Double](repeating: 0, count: chars.count)
        var previous: Character = "/"
        for (index, c) in chars.enumerated() {
            defer { previous = c }
            // ASCII without Character properties (the common case, and much faster).
            if let p = previous.asciiValue, let a = c.asciiValue {
                switch p {
                case UInt8(ascii: "/"): result[index] = matchSlash
                case UInt8(ascii: "-"), UInt8(ascii: "_"), UInt8(ascii: " "): result[index] = matchWord
                case UInt8(ascii: "."): result[index] = matchDot
                case UInt8(ascii: "a")...UInt8(ascii: "z") where a >= UInt8(ascii: "A") && a <= UInt8(ascii: "Z"): result[index] = matchCapital
                default: break
                }
                continue
            }
            if previous == "/" {
                result[index] = matchSlash
            } else if previous == "-" || previous == "_" || previous == " " {
                result[index] = matchWord
            } else if previous == "." {
                result[index] = matchDot
            } else if previous.isLowercase && c.isUppercase {
                result[index] = matchCapital
            }
        }
        return result
    }
}
