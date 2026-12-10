import Foundation

/// Inline formatting commands (Format menu): toggling `**bold**`, `*italic*`, `` `code` ``,
/// `~~strikethrough~~`, and inserting links. Pure functions over the text and the selection
/// (UTF-16, like NSTextView); the editor applies the returned edit as one undo step.
public enum MarkdownFormatting {
    public struct Edit: Equatable, Sendable {
        /// The range to replace, and what with.
        public var range: NSRange
        public var replacement: String
        /// The selection afterwards.
        public var selection: NSRange

        public init(range: NSRange, replacement: String, selection: NSRange) {
            self.range = range
            self.replacement = replacement
            self.selection = selection
        }
    }

    /// Wraps the selection in `marker`, or removes it when the selection is already wrapped.
    /// An empty selection inside a word applies to the word; elsewhere it inserts a marker pair
    /// with the caret between (or removes an empty pair around the caret). Whitespace at the
    /// edges of the selection stays outside the markers (`** word**` would not be bold).
    public static func toggle(_ marker: String, in text: NSString, selection: NSRange) -> Edit {
        let m = (marker as NSString).length
        var sel = selection
        if sel.length == 0 {
            if let word = wordRange(in: text, at: sel.location) {
                sel = word
            } else {
                // Between an empty pair: remove it.
                if sel.location >= m, sel.location + m <= text.length,
                   text.substring(with: NSRange(location: sel.location - m, length: m)) == marker,
                   text.substring(with: NSRange(location: sel.location, length: m)) == marker {
                    return Edit(range: NSRange(location: sel.location - m, length: 2 * m), replacement: "",
                                selection: NSRange(location: sel.location - m, length: 0))
                }
                return Edit(range: sel, replacement: marker + marker, selection: NSRange(location: sel.location + m, length: 0))
            }
        }
        sel = trimmed(sel, in: text)
        let char = marker.utf16.first!

        // Markers just outside the selection: unwrap.
        let before = run(of: char, in: text, endingAt: sel.location)
        let after = run(of: char, in: text, startingAt: NSMaxRange(sel))
        if isPresent(marker, runs: (before, after)) {
            return Edit(range: NSRange(location: sel.location - m, length: sel.length + 2 * m),
                        replacement: text.substring(with: sel),
                        selection: NSRange(location: sel.location - m, length: sel.length))
        }
        // Markers just inside the selection: unwrap.
        let selected = text.substring(with: sel)
        if sel.length >= 2 * m {
            let inner = selected as NSString
            let innerBefore = run(of: char, in: inner, startingAt: 0)
            let innerAfter = run(of: char, in: inner, endingAt: inner.length)
            if innerBefore < inner.length, isPresent(marker, runs: (innerBefore, innerAfter)) {
                let content = inner.substring(with: NSRange(location: m, length: inner.length - 2 * m))
                return Edit(range: sel, replacement: content,
                            selection: NSRange(location: sel.location, length: (content as NSString).length))
            }
        }
        return Edit(range: sel, replacement: marker + selected + marker,
                    selection: NSRange(location: sel.location + m, length: sel.length))
    }

    /// ⌘K: a link around the selection. A selected URL becomes the destination (caret in the
    /// text brackets); other text becomes the link text, with `url` (e.g. from the clipboard) as
    /// the destination when given, otherwise the caret goes between the parentheses.
    public static func link(in text: NSString, selection: NSRange, url: String? = nil) -> Edit {
        let sel = selection.length > 0 ? trimmed(selection, in: text) : selection
        let selected = text.substring(with: sel)
        if isURL(selected) {
            return Edit(range: sel, replacement: "[](\(selected))", selection: NSRange(location: sel.location + 1, length: 0))
        }
        let label = selected.replacingOccurrences(of: "]", with: "\\]")
        let labelLength = (label as NSString).length
        if let url, isURL(url) {
            let replacement = "[\(label)](\(url))"
            return Edit(range: sel, replacement: replacement,
                        selection: NSRange(location: sel.location + (replacement as NSString).length, length: 0))
        }
        if sel.length == 0 {
            return Edit(range: sel, replacement: "[]()", selection: NSRange(location: sel.location + 1, length: 0))
        }
        return Edit(range: sel, replacement: "[\(label)]()", selection: NSRange(location: sel.location + labelLength + 3, length: 0))
    }

    /// Pasting a URL over selected text links the text instead of replacing it. Nil when the
    /// paste is ordinary (no selection, not a single URL, or a selection spanning lines or
    /// already containing a link).
    public static func pasteLink(_ pasted: String, in text: NSString, selection: NSRange) -> Edit? {
        let url = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
        guard selection.length > 0, isURL(url) else { return nil }
        let selected = text.substring(with: selection)
        guard !selected.contains("\n"), !selected.contains("]("), !isURL(selected) else { return nil }
        return link(in: text, selection: selection, url: url)
    }

    public static func isURL(_ s: String) -> Bool {
        guard !s.isEmpty, !s.contains(where: \.isWhitespace) else { return false }
        let lower = s.lowercased()
        return (lower.hasPrefix("https://") || lower.hasPrefix("http://")) && s.count > 8 || lower.hasPrefix("mailto:") && s.count > 7
    }

    // MARK: Helpers

    /// Italic `*` is present when the run is odd (`*x*`, `***x***`); bold `**` when it is at
    /// least two; any other marker when the run is at least its length.
    static func isPresent(_ marker: String, runs: (Int, Int)) -> Bool {
        let m = marker.utf16.count
        let (a, b) = runs
        if marker == "*" || marker == "_" { return a % 2 == 1 && b % 2 == 1 }
        return a >= m && b >= m
    }

    static func run(of char: unichar, in text: NSString, endingAt end: Int) -> Int {
        var i = end, n = 0
        while i > 0, text.character(at: i - 1) == char { i -= 1; n += 1 }
        return n
    }

    static func run(of char: unichar, in text: NSString, startingAt start: Int) -> Int {
        var i = start, n = 0
        while i < text.length, text.character(at: i) == char { i += 1; n += 1 }
        return n
    }

    static func trimmed(_ range: NSRange, in text: NSString) -> NSRange {
        var a = range.location, b = NSMaxRange(range)
        func isSpace(_ i: Int) -> Bool {
            let c = text.character(at: i)
            return c == 0x20 || c == 0x09 || c == 0x0A
        }
        while a < b, isSpace(a) { a += 1 }
        while b > a, isSpace(b - 1) { b -= 1 }
        return NSRange(location: a, length: b - a)
    }

    /// The word (letters, digits, apostrophes inside) around `location`, if the caret touches one.
    static func wordRange(in text: NSString, at location: Int) -> NSRange? {
        func isWord(_ i: Int) -> Bool {
            guard i >= 0, i < text.length else { return false }
            let c = text.character(at: i)
            guard let scalar = Unicode.Scalar(c) else { return true }  // surrogate halves: part of a word
            return CharacterSet.alphanumerics.contains(scalar)
        }
        guard isWord(location) || isWord(location - 1) else { return nil }
        var a = location, b = location
        while isWord(a - 1) { a -= 1 }
        while isWord(b) { b += 1 }
        return NSRange(location: a, length: b - a)
    }
}
