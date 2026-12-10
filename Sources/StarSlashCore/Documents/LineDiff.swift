import Foundation

/// Line differences between two versions of a document (File ▸ Local History). Myers'
/// algorithm on lines, after trimming the common start and end, so a local edit in a long
/// document costs little. Gives up (nil) past `maxEdits` differences, or when the task is
/// cancelled, rather than use a lot of memory (about 8 bytes × maxEdits²) and time (lines ×
/// maxEdits); the caller then shows the versions without a diff.
public enum LineDiff {
    public enum Kind: Sendable, Equatable {
        case same, removed, added
        /// Unchanged lines left out, and how many.
        case skipped(Int)
    }

    public struct Line: Sendable, Equatable {
        public var kind: Kind
        public var text: String
        /// 1-based line numbers in the old and new version.
        public var oldNumber: Int?
        public var newNumber: Int?
        /// For a removed or added line that pairs with one on the other side: the UTF-16 ranges
        /// of the words that changed (`highlightingWords`).
        public var changes: [NSRange] = []
    }

    public static func diff(_ old: String, _ new: String, maxEdits: Int = 1000) -> [Line]? {
        let a = old.components(separatedBy: "\n"), b = new.components(separatedBy: "\n")
        // Lines as numbers, so comparing is cheap.
        var ids: [String: Int] = [:]
        let x = a.map { line in ids[line] ?? { ids[line] = ids.count; return ids.count - 1 }() }
        let y = b.map { line in ids[line] ?? { ids[line] = ids.count; return ids.count - 1 }() }

        var prefix = 0
        while prefix < x.count, prefix < y.count, x[prefix] == y[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < x.count - prefix, suffix < y.count - prefix, x[x.count - 1 - suffix] == y[y.count - 1 - suffix] { suffix += 1 }

        guard let middle = myers(Array(x[prefix..<(x.count - suffix)]), Array(y[prefix..<(y.count - suffix)]), maxEdits: maxEdits)
        else { return nil }

        var lines: [Line] = []
        lines.reserveCapacity(prefix + middle.count + suffix)
        for i in 0..<prefix { lines.append(Line(kind: .same, text: a[i], oldNumber: i + 1, newNumber: i + 1)) }
        var i = prefix, j = prefix
        for step in middle {
            switch step {
            case .same:
                lines.append(Line(kind: .same, text: a[i], oldNumber: i + 1, newNumber: j + 1)); i += 1; j += 1
            case .removed:
                lines.append(Line(kind: .removed, text: a[i], oldNumber: i + 1, newNumber: nil)); i += 1
            case .added:
                lines.append(Line(kind: .added, text: b[j], oldNumber: nil, newNumber: j + 1)); j += 1
            case .skipped:
                break
            }
        }
        for k in 0..<suffix {
            lines.append(Line(kind: .same, text: a[i + k], oldNumber: i + k + 1, newNumber: j + k + 1))
        }
        return lines
    }

    /// The changed lines with `context` unchanged lines around each change; longer unchanged
    /// stretches become one `.skipped` line.
    public static func hunks(_ lines: [Line], context: Int = 3) -> [Line] {
        let changed = lines.indices.filter { lines[$0].kind != .same }
        guard !changed.isEmpty else { return [] }
        var keep = [Bool](repeating: false, count: lines.count)
        for index in changed {
            for k in max(0, index - context)...min(lines.count - 1, index + context) { keep[k] = true }
        }
        var result: [Line] = []
        var skipped = 0
        for (index, line) in lines.enumerated() {
            if keep[index] {
                if skipped > 0 { result.append(Line(kind: .skipped(skipped), text: "")); skipped = 0 }
                result.append(line)
            } else {
                skipped += 1
            }
        }
        if skipped > 0 { result.append(Line(kind: .skipped(skipped), text: "")) }
        return result
    }

    // MARK: Words

    /// `lines` (e.g. hunks) with the changed words marked: a run of removed lines followed by a
    /// run of added lines is paired line by line, and each pair that is similar enough gets the
    /// ranges of its changed words. In prose, where a paragraph is one line, this shows the edit
    /// within the paragraph.
    public static func highlightingWords(_ lines: [Line]) -> [Line] {
        var result = lines
        var index = 0
        while index < result.count {
            guard result[index].kind == .removed else { index += 1; continue }
            var removedEnd = index
            while removedEnd < result.count, result[removedEnd].kind == .removed { removedEnd += 1 }
            var addedEnd = removedEnd
            while addedEnd < result.count, result[addedEnd].kind == .added { addedEnd += 1 }
            for k in 0..<min(removedEnd - index, addedEnd - removedEnd) {
                if Task.isCancelled { return lines }
                let old = index + k, new = removedEnd + k
                if let changes = wordChanges(result[old].text, result[new].text) {
                    result[old].changes = changes.old
                    result[new].changes = changes.new
                }
            }
            index = max(addedEnd, index + 1)
        }
        return result
    }

    /// The UTF-16 ranges of the words that differ between two versions of a line; nil when the
    /// lines have too little in common (under a third of their words) to compare word by word,
    /// or are too different to work out.
    public static func wordChanges(_ old: String, _ new: String, maxEdits: Int = 500) -> (old: [NSRange], new: [NSRange])? {
        let a = tokens(old as NSString), b = tokens(new as NSString)
        var ids: [String: Int] = [:]
        let x = a.map { token in ids[token.text] ?? { ids[token.text] = ids.count; return ids.count - 1 }() }
        let y = b.map { token in ids[token.text] ?? { ids[token.text] = ids.count; return ids.count - 1 }() }
        guard let steps = myers(x, y, maxEdits: maxEdits) else { return nil }
        var i = 0, j = 0, sameWords = 0
        var removed: [NSRange] = [], added: [NSRange] = []
        func append(_ range: NSRange, to ranges: inout [NSRange]) {
            if let last = ranges.last, NSMaxRange(last) == range.location {
                ranges[ranges.count - 1].length += range.length
            } else {
                ranges.append(range)
            }
        }
        for step in steps {
            switch step {
            case .same:
                if !a[i].isSpace { sameWords += 1 }
                i += 1; j += 1
            case .removed:
                append(a[i].range, to: &removed); i += 1
            case .added:
                append(b[j].range, to: &added); j += 1
            case .skipped:
                break
            }
        }
        let words = max(a.filter { !$0.isSpace }.count, b.filter { !$0.isSpace }.count)
        guard words > 0, sameWords * 3 >= words else { return nil }
        return (removed, added)
    }

    /// Words (letters, digits and marks), runs of white space, and single other characters.
    static func tokens(_ text: NSString) -> [(text: String, range: NSRange, isSpace: Bool)] {
        var result: [(text: String, range: NSRange, isSpace: Bool)] = []
        var index = 0
        let length = text.length
        func kind(at i: Int) -> Int {
            let range = text.rangeOfComposedCharacterSequence(at: i)
            guard let scalar = text.substring(with: range).unicodeScalars.first else { return 2 }
            if scalar.properties.isWhitespace { return 0 }
            if scalar.properties.isAlphabetic || scalar.properties.numericType != nil { return 1 }
            return 2
        }
        while index < length {
            let first = text.rangeOfComposedCharacterSequence(at: index)
            let k = kind(at: index)
            var end = NSMaxRange(first)
            if k != 2 {
                while end < length, kind(at: end) == k { end = NSMaxRange(text.rangeOfComposedCharacterSequence(at: end)) }
            }
            let range = NSRange(location: index, length: end - index)
            result.append((text.substring(with: range), range, k == 0))
            index = end
        }
        return result
    }

    // MARK: Myers

    /// The edit script from `a` to `b`, or nil when it needs more than `maxEdits` insertions and
    /// deletions. Keeps each round's furthest-reaching paths (O(D²) memory) for the walk back.
    static func myers(_ a: [Int], _ b: [Int], maxEdits: Int) -> [Kind]? {
        let n = a.count, m = b.count
        if n == 0 { return Array(repeating: .added, count: m) }
        if m == 0 { return Array(repeating: .removed, count: n) }
        let limit = min(n + m, maxEdits)
        let offset = limit + 1
        var v = [Int](repeating: 0, count: 2 * limit + 3)
        // rounds[d][k + d] = furthest x on diagonal k after round d.
        var rounds: [[Int]] = []
        var found = false
        search: for d in 0...limit {
            if d % 64 == 0, Task.isCancelled { return nil }
            var round = [Int](repeating: 0, count: 2 * d + 1)
            for k in stride(from: -d, through: d, by: 2) {
                var x: Int
                if k == -d || (k != d && v[offset + k - 1] < v[offset + k + 1]) {
                    x = v[offset + k + 1]          // down: an insertion
                } else {
                    x = v[offset + k - 1] + 1      // right: a deletion
                }
                var y = x - k
                while x < n, y < m, a[x] == b[y] { x += 1; y += 1 }
                v[offset + k] = x
                round[k + d] = x
                if x >= n, y >= m {
                    rounds.append(round)
                    found = true
                    break search
                }
            }
            rounds.append(round)
        }
        guard found else { return nil }

        var steps: [Kind] = []
        var x = n, y = m
        for d in stride(from: rounds.count - 1, to: 0, by: -1) {
            let previous = rounds[d - 1]
            let k = x - y
            func at(_ k: Int) -> Int { previous[k + (d - 1)] }
            let down = k == -d || (k != d && at(k - 1) < at(k + 1))
            let previousK = down ? k + 1 : k - 1
            let previousX = at(previousK), previousY = previousX - previousK
            while x > previousX, y > previousY { steps.append(.same); x -= 1; y -= 1 }
            if down { steps.append(.added); y -= 1 } else { steps.append(.removed); x -= 1 }
        }
        while x > 0, y > 0 { steps.append(.same); x -= 1; y -= 1 }
        return steps.reversed()
    }
}
