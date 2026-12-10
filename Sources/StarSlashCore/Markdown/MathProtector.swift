import Foundation

/// Pandoc-style TeX math (`$…$`, `$$…$$`) is not CommonMark. Before parsing, math spans are swapped
/// for opaque tokens so emphasis/escape rules cannot mangle them (`$a_1 + b_1$`); after rendering
/// the tokens become `<span class="math …">` for KaTeX. Code spans and fenced code are left alone.
struct MathProtector {
    struct Span: Sendable {
        var tex: String
        var display: Bool
    }

    private(set) var spans: [Span] = []
    /// lineMap[k] = original 1-based line number of protected line k+1.
    private(set) var lineMap: [Int] = [1]

    static func token(_ index: Int) -> String { "\u{E000}M\(index)\u{E001}" }

    mutating func protect(_ source: Substring) -> String {
        let chars = Array(source)
        let n = chars.count
        var out = String()
        out.reserveCapacity(source.utf8.count)
        var i = 0
        var originalLine = 1
        var atLineStart = true
        /// Open fenced code block; `depth` is the number of blockquote markers it is nested in.
        var fence: (char: Character, count: Int, depth: Int)?

        func emit(_ c: Character) {
            out.append(c)
            if c == "\n" { lineMap.append(originalLine) }
        }

        func copyRestOfLine() {
            while i < n {
                let c = chars[i]; i += 1
                if c == "\n" { originalLine += 1; emit(c); atLineStart = true; return }
                emit(c)
            }
        }

        while i < n {
            if atLineStart {
                atLineStart = false
                // Peek past blockquote markers (only as deep as an open fence, whose content may itself
                // start with ">") and up to three spaces of indentation. `i` stays at the line start.
                var j = i, depth = 0
                let maxDepth = fence?.depth ?? Int.max
                while depth < maxDepth {
                    var k = j, spaces = 0
                    while k < n, chars[k] == " ", spaces < 3 { k += 1; spaces += 1 }
                    guard k < n, chars[k] == ">" else { break }
                    k += 1
                    if k < n, chars[k] == " " { k += 1 }
                    j = k; depth += 1
                }
                // A fence inside a blockquote ends with the blockquote.
                if let open = fence, depth < open.depth { fence = nil }
                var spaces = 0
                while j < n, chars[j] == " ", spaces < 4 { j += 1; spaces += 1 }
                if spaces < 4, j < n, chars[j] == "`" || chars[j] == "~" {
                    let marker = chars[j]
                    var k = j
                    while k < n, chars[k] == marker { k += 1 }
                    let count = k - j
                    if count >= 3 {
                        var end = k
                        while end < n, chars[end] != "\n" { end += 1 }
                        let rest = chars[k..<end]
                        if let open = fence {
                            // A closing fence has no info string (CommonMark §4.5).
                            if open.char == marker && count >= open.count && rest.allSatisfy(\.isWhitespace) {
                                fence = nil
                                copyRestOfLine()
                                continue
                            }
                        } else if marker == "~" || !rest.contains("`") {
                            // A backtick fence's info string cannot contain backticks; otherwise it is a code span.
                            fence = (marker, count, depth)
                            copyRestOfLine()
                            continue
                        }
                    }
                }
                if fence != nil { copyRestOfLine(); continue }
            }

            let c = chars[i]
            switch c {
            case "\n":
                originalLine += 1; emit(c); i += 1; atLineStart = true
            case "\\" where i + 1 < n && chars[i + 1] != "\n":
                // Backslash escape: `\$` is a literal dollar, `\\` a literal backslash (so `\\$x$` is math),
                // `\`` an escaped backtick that cannot open a code span.
                emit(c); emit(chars[i + 1]); i += 2
            case "`":
                var k = i
                while k < n, chars[k] == "`" { k += 1 }
                let run = k - i
                if let close = findBacktickRun(chars, from: k, length: run) {
                    for idx in i..<(close + run) {
                        if chars[idx] == "\n" { originalLine += 1 }
                        emit(chars[idx])
                    }
                    i = close + run
                } else {
                    for idx in i..<k { emit(chars[idx]) }
                    i = k
                }
            case "$":
                if let (tex, end, display) = matchMath(chars, at: i) {
                    let newlines = tex.reduce(0) { $1 == "\n" ? $0 + 1 : $0 }
                    originalLine += newlines
                    out += Self.token(spans.count)
                    spans.append(Span(tex: tex, display: display))
                    i = end
                } else {
                    emit(c); i += 1
                }
            default:
                emit(c); i += 1
            }
        }
        return out
    }

    /// Replaces every math token in `text` with `render(span)`. Unknown or malformed tokens are kept.
    static func restore(_ text: String, spans: [Span], using render: (Span) -> String) -> String {
        let scalars = text.unicodeScalars
        guard !spans.isEmpty, scalars.contains("\u{E000}") else { return text }
        var result = String.UnicodeScalarView()
        var i = scalars.startIndex
        while i < scalars.endIndex {
            let scalar = scalars[i]
            if scalar == "\u{E000}" {
                var j = scalars.index(after: i)
                if j < scalars.endIndex, scalars[j] == "M" {
                    j = scalars.index(after: j)
                    var index = 0, digits = 0
                    while j < scalars.endIndex, ("0"..."9").contains(scalars[j]), digits < 9 {
                        index = index * 10 + Int(scalars[j].value - 48)
                        digits += 1
                        j = scalars.index(after: j)
                    }
                    if digits > 0, j < scalars.endIndex, scalars[j] == "\u{E001}", index < spans.count {
                        result.append(contentsOf: render(spans[index]).unicodeScalars)
                        i = scalars.index(after: j)
                        continue
                    }
                }
            }
            result.append(scalar)
            i = scalars.index(after: i)
        }
        return String(result)
    }

    /// The original source text of a span, delimiters included.
    static func source(_ span: Span) -> String { span.display ? "$$\(span.tex)$$" : "$\(span.tex)$" }

    private func findBacktickRun(_ chars: [Character], from start: Int, length: Int) -> Int? {
        var i = start
        while i < chars.count {
            if chars[i] == "`" {
                var k = i
                while k < chars.count, chars[k] == "`" { k += 1 }
                if k - i == length { return i }
                i = k
            } else {
                if chars[i] == "\n", i + 1 < chars.count, chars[i + 1] == "\n" { return nil }
                i += 1
            }
        }
        return nil
    }

    /// Returns (tex, index after closing delimiter, display).
    private func matchMath(_ chars: [Character], at start: Int) -> (String, Int, Bool)? {
        let n = chars.count
        if start + 1 < n, chars[start + 1] == "$" {
            var i = start + 2
            while i + 1 < n {
                if chars[i] == "$" && chars[i + 1] == "$" {
                    let tex = String(chars[(start + 2)..<i])
                    return tex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : (tex, i + 2, true)
                }
                if chars[i] == "\n", chars[i + 1] == "\n" { return nil }
                i += 1
            }
            return nil
        }
        // Inline: opening $ must be followed by non-space; closing $ preceded by non-space and not followed by a digit.
        guard start + 1 < n, !chars[start + 1].isWhitespace else { return nil }
        var i = start + 1
        while i < n {
            let c = chars[i]
            if c == "\\" { i += 2; continue }
            if c == "\n", i + 1 < n, chars[i + 1] == "\n" { return nil }
            if c == "$" {
                if chars[i - 1].isWhitespace { return nil }
                if i + 1 < n, chars[i + 1].isNumber { return nil }
                return (String(chars[(start + 1)..<i]), i + 1, false)
            }
            i += 1
        }
        return nil
    }
}
