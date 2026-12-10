import AppKit
import StarSlashCore

/// Styled source mode in the app theme: SF Mono throughout (the user's choice), sized headings
/// with dimmed markers, gradient bold. Restyles only the paragraphs touched by each edit. Fenced code blocks and front
/// matter are found by a cheap whole-document line scan; when those regions change, the whole
/// document is restyled.
///
/// Live mode (`editor.liveMode`, PLAN.md P6 phase 1): on lines without the selection, markup is
/// hidden by attributes alone (a near-zero font and no colour: heading markers, emphasis and code
/// markers, a link's brackets and destination) or kept as blank room that `LiveDecorationView`
/// draws over (bullets, task boxes, quote markers, rules). The text is never changed; every line
/// of the selection shows its source, so typing is ordinary editing and the caret never sits in
/// hidden text. Moving the caret restyles only the lines it leaves and enters (`reveal`).
@MainActor
final class MarkdownHighlighter: NSObject, @preconcurrency NSTextStorageDelegate {
    /// Editor font size setting × app zoom (⌘+ / ⌘−), relative to 16 pt; every size below is
    /// multiplied by it.
    static var scale: CGFloat = 1
    static var bodySize: CGFloat { 16 * scale }
    static var codeSize: CGFloat { 14 * scale }
    static var baseFont: NSFont { AppTheme.monoFont(size: bodySize) }

    static var baseAttributes: [NSAttributedString.Key: Any] {
        [.font: baseFont, .foregroundColor: AppTheme.text, .paragraphStyle: paragraph(lineHeight: 1.35)]
    }

    private static func paragraph(lineHeight: CGFloat, spacingBefore: CGFloat = 0) -> NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.lineHeightMultiple = lineHeight
        p.paragraphSpacingBefore = spacingBefore
        return p
    }

    /// Fenced code and front matter, kept current on every edit.
    private(set) var regions: [MarkdownBlockScanner.Region] = []

    /// Live mode: markup hidden on the lines that do not show their source (`revealed`).
    var liveMode = false
    /// The paragraphs that show their source in live mode: every line of the selection.
    private(set) var revealed: [NSRange] = []

    /// What hidden markup is drawn with: no room and no colour.
    /// One character of the editor's monospaced font.
    nonisolated static var columnWidth: CGFloat {
        MainActor.assumeIsolated { ("0" as NSString).size(withAttributes: [.font: baseFont]).width }
    }

    nonisolated static var hiddenAttributes: [NSAttributedString.Key: Any] {
        [.font: NSFont.systemFont(ofSize: 0.01), .foregroundColor: NSColor.clear]
    }

    /// True when the line starting at `lineStart` is inside a fenced code block.
    func isInsideFencedCode(lineStart: Int) -> Bool {
        MarkdownBlockScanner.isInsideCode(lineStart: lineStart, regions: regions)
    }

    func isInsideFrontMatter(_ location: Int) -> Bool {
        regions.contains { $0.kind == .frontMatter && NSLocationInRange(location, $0.range) }
    }

    private struct Rule {
        let regex: NSRegularExpression
        let apply: @MainActor (NSTextStorage, NSTextCheckingResult) -> Void
    }

    nonisolated private static func regex(_ pattern: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines])
    }

    private static var dim: NSColor { AppTheme.accent.withAlphaComponent(0.55) }

    /// SF Mono with the italic trait. SF Mono ships true italics.
    static var italicFont: NSFont { NSFontManager.shared.convert(baseFont, toHaveTrait: .italicFontMask) }

    /// Obsidianite's bold is a left-to-right gradient; approximated per character.
    static func paintGradient(_ s: NSTextStorage, range: NSRange, from: NSColor, to: NSColor) {
        guard range.length > 0, let a = from.usingColorSpace(.sRGB), let b = to.usingColorSpace(.sRGB) else { return }
        let steps = max(range.length - 1, 1)
        for i in 0..<range.length {
            let t = CGFloat(i) / CGFloat(steps)
            let c = NSColor(srgbRed: a.redComponent + (b.redComponent - a.redComponent) * t,
                            green: a.greenComponent + (b.greenComponent - a.greenComponent) * t,
                            blue: a.blueComponent + (b.blueComponent - a.blueComponent) * t,
                            alpha: 1)
            s.addAttribute(.foregroundColor, value: c, range: NSRange(location: range.location + i, length: 1))
        }
    }

    private let rules: [Rule] = {
        var rules: [Rule] = []
        func add(_ pattern: String, _ apply: @escaping @MainActor (NSTextStorage, NSTextCheckingResult) -> Void) {
            rules.append(Rule(regex: MarkdownHighlighter.regex(pattern), apply: apply))
        }
        // Headings: marker dimmed, text sized by level.
        add(#"^(#{1,6})([ \t]+)(.*)$"#) { s, m in
            let level = m.range(at: 1).length
            let size: CGFloat = [28, 23, 19.5, 17.5, 16.5, 16][level - 1] * MarkdownHighlighter.scale
            let color = level == 1 ? AppTheme.h1 : AppTheme.heading
            var attrs: [NSAttributedString.Key: Any] = [
                .font: AppTheme.monoFont(size: size, weight: level <= 2 ? .bold : .semibold),
                .foregroundColor: color,
                .paragraphStyle: MarkdownHighlighter.paragraph(lineHeight: 1.2, spacingBefore: level <= 2 ? 14 : 8),
            ]
            s.addAttributes(attrs, range: m.range)
            if level == 2 {
                attrs = [.underlineStyle: NSUnderlineStyle.single.rawValue,
                         .underlineColor: AppTheme.headingUnderline]
                s.addAttributes(attrs, range: m.range(at: 3))
            }
            s.addAttribute(.foregroundColor, value: AppTheme.headingMarker, range: m.range(at: 1))
        }
        add(#"^\s*>.*$"#) { s, m in
            s.addAttribute(.foregroundColor, value: AppTheme.quote, range: m.range)
            if let marker = s.string.range(of: ">", range: Range(m.range, in: s.string)!) {
                s.addAttribute(.foregroundColor, value: AppTheme.accent, range: NSRange(marker, in: s.string))
            }
        }
        // List bullets, numbers and task boxes.
        add(#"^\s*(?:[-*+]|\d+[.)])(?:\s+\[[ xX]\])?(?=\s)"#) { s, m in
            s.addAttribute(.foregroundColor, value: AppTheme.accent, range: m.range)
        }
        add(#"(\*\*|__)(?=\S)(.+?)(?<=\S)\1"#) { s, m in
            s.addAttribute(.font, value: AppTheme.monoFont(size: MarkdownHighlighter.bodySize, weight: .bold), range: m.range)
            let inner = NSRange(location: m.range.location + 2, length: m.range.length - 4)
            if AppTheme.skin == .native {
                s.addAttribute(.foregroundColor, value: AppTheme.text, range: inner)  // bold is weight alone
            } else {
                MarkdownHighlighter.paintGradient(s, range: inner, from: AppTheme.bold, to: AppTheme.boldEnd)
            }
            s.addAttribute(.foregroundColor, value: MarkdownHighlighter.dim, range: NSRange(location: m.range.location, length: 2))
            s.addAttribute(.foregroundColor, value: MarkdownHighlighter.dim, range: NSRange(location: NSMaxRange(m.range) - 2, length: 2))
        }
        add(#"(?<![*_\w])([*_])(?![*_\s])(.+?)(?<![\s*_])\1(?![*_\w])"#) { s, m in
            s.addAttributes([.font: MarkdownHighlighter.italicFont, .foregroundColor: AppTheme.italic], range: m.range)
        }
        add(#"==(?=\S)(.+?)(?<=\S)=="#) { s, m in
            if AppTheme.skin == .native {
                s.addAttributes([.backgroundColor: NSColor.systemYellow.withAlphaComponent(0.35), .foregroundColor: AppTheme.text], range: m.range)
            } else {
                s.addAttributes([.backgroundColor: AppTheme.pink.withAlphaComponent(0.25), .foregroundColor: NSColor.white], range: m.range)
            }
        }
        add(#"`[^`\n]+`"#) { s, m in
            s.addAttributes([.font: AppTheme.monoFont(size: MarkdownHighlighter.codeSize),
                             .foregroundColor: AppTheme.accentBright.withAlphaComponent(0.9),
                             .backgroundColor: AppTheme.accent.withAlphaComponent(0.08)], range: m.range)
        }
        add(#"\$[^$\s][^$\n]*?(?<=\S)\$"#) { s, m in
            s.addAttributes([.font: AppTheme.monoFont(size: MarkdownHighlighter.codeSize),
                             .foregroundColor: AppTheme.codeNumber], range: m.range)
        }
        add(#"(!?\[)([^\]\n]*)(\]\([^)\n]*\))"#) { s, m in
            s.addAttribute(.foregroundColor, value: AppTheme.soft, range: m.range(at: 1))
            s.addAttribute(.foregroundColor, value: AppTheme.link, range: m.range(at: 2))
            s.addAttribute(.foregroundColor, value: AppTheme.faint, range: m.range(at: 3))
        }
        add(#"\[\[[^\]\n]+\]\]"#) { s, m in
            s.addAttributes([.foregroundColor: AppTheme.link,
                             .underlineStyle: NSUnderlineStyle.single.rawValue,
                             .underlineColor: AppTheme.accent.withAlphaComponent(0.55)], range: m.range)
        }
        add(#"(?<![\w#&])#[\p{L}\p{N}_/-]*\p{L}[\p{L}\p{N}_/-]*"#) { s, m in
            s.addAttributes([.foregroundColor: AppTheme.accent,
                             .backgroundColor: AppTheme.accent.withAlphaComponent(0.15)], range: m.range)
        }
        // Footnote references and definitions.
        add(#"\[\^[^\]\s\[]+\]"#) { s, m in
            s.addAttribute(.foregroundColor, value: AppTheme.accent, range: m.range)
        }
        // Pandoc citations, as `Citations.uses` finds them: @key not right after a letter or
        // digit, with internal punctuation (a trailing "." or ":" is not part of the key).
        add(Citations.keyPattern) { s, m in
            s.addAttribute(.foregroundColor, value: AppTheme.accentBright, range: m.range)
        }
        add(#"^(?:---|\*\*\*|___)\s*$"#) { s, m in
            s.addAttribute(.foregroundColor, value: AppTheme.pink, range: m.range)
        }
        add(#"~~(?=\S)(.+?)(?<=\S)~~"#) { s, m in
            s.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: m.range(at: 1))
            s.addAttribute(.foregroundColor, value: MarkdownHighlighter.dim, range: NSRange(location: m.range.location, length: 2))
            s.addAttribute(.foregroundColor, value: MarkdownHighlighter.dim, range: NSRange(location: NSMaxRange(m.range) - 2, length: 2))
        }
        return rules
    }()

    // MARK: Live mode

    /// The markup that live mode hides or blanks, line by line (outside code and front matter).
    private static let liveRules: [Rule] = {
        var rules: [Rule] = []
        func add(_ pattern: String, _ apply: @escaping @MainActor (NSTextStorage, NSTextCheckingResult) -> Void) {
            rules.append(Rule(regex: MarkdownHighlighter.regex(pattern), apply: apply))
        }
        func hide(_ s: NSTextStorage, _ range: NSRange) {
            if range.location != NSNotFound, range.length > 0 { s.addAttributes(hiddenAttributes, range: range) }
        }
        /// Kept as room for what `LiveDecorationView` draws there.
        func blank(_ s: NSTextStorage, _ range: NSRange) {
            if range.location != NSNotFound, range.length > 0 { s.addAttribute(.foregroundColor, value: NSColor.clear, range: range) }
        }
        /// A wrapped list item or quote goes on under its text, not under its marker: `columns`
        /// characters of SF Mono in.
        func indent(_ s: NSTextStorage, _ m: NSTextCheckingResult, columns: Int) {
            let style = NSMutableParagraphStyle()
            style.lineHeightMultiple = 1.35
            style.headIndent = CGFloat(columns) * MarkdownHighlighter.columnWidth
            s.addAttribute(.paragraphStyle, value: style, range: (s.string as NSString).paragraphRange(for: m.range))
        }
        add(#"^(#{1,6}[ \t]+)"#) { s, m in hide(s, m.range(at: 1)) }
        add(#"(\*\*|__)(?=\S)(.+?)(?<=\S)\1"#) { s, m in
            hide(s, NSRange(location: m.range.location, length: 2))
            hide(s, NSRange(location: NSMaxRange(m.range) - 2, length: 2))
        }
        add(#"(?<![*_\w])([*_])(?![*_\s])(.+?)(?<![\s*_])\1(?![*_\w])"#) { s, m in
            hide(s, NSRange(location: m.range.location, length: 1))
            hide(s, NSRange(location: NSMaxRange(m.range) - 1, length: 1))
        }
        add(#"(~~|==)(?=\S)(.+?)(?<=\S)\1"#) { s, m in
            hide(s, NSRange(location: m.range.location, length: 2))
            hide(s, NSRange(location: NSMaxRange(m.range) - 2, length: 2))
        }
        add(#"(`)[^`\n]+(`)"#) { s, m in
            hide(s, m.range(at: 1))
            hide(s, m.range(at: 2))
        }
        // Links show their text only (⌘-click follows them); images keep their source until phase 2.
        add(#"(?<!!)(\[)([^\]\n]*)(\]\([^)\n]*\))"#) { s, m in
            hide(s, m.range(at: 1))
            hide(s, m.range(at: 3))
        }
        add(#"(\[\[)(?:[^\]|\n]+\|)?([^\]\n]+)(\]\])"#) { s, m in
            // [[target|alias]] shows the alias.
            hide(s, NSRange(location: m.range(at: 1).location, length: m.range(at: 2).location - m.range(at: 1).location))
            hide(s, m.range(at: 3))
        }
        // Task boxes: the bullet goes, the box's room stays for the drawn check box; a done task
        // is struck through and dimmed.
        add(#"^[ \t]*([-*+][ \t]+)(\[([ xX])\])([ \t].*)?$"#) { s, m in
            hide(s, m.range(at: 1))
            blank(s, m.range(at: 2))
            indent(s, m, columns: m.range(at: 1).location - m.range.location + 4)
            if m.range(at: 3).location != NSNotFound, (s.string as NSString).substring(with: m.range(at: 3)) != " ",
               m.range(at: 4).location != NSNotFound {
                s.addAttributes([.foregroundColor: AppTheme.faint,
                                 .strikethroughStyle: NSUnderlineStyle.single.rawValue], range: m.range(at: 4))
            }
        }
        // Bullets become • (drawn), quote markers bars (drawn), rules a line (drawn).
        add(#"^[ \t]*([-*+])[ \t]+(?!\[[ xX]\](?:[ \t]|$))"#) { s, m in
            blank(s, m.range(at: 1))
            indent(s, m, columns: m.range.length)
        }
        add(#"^[ \t]*\d+[.)][ \t]+"#) { s, m in indent(s, m, columns: m.range.length) }
        add(#"^[ \t]*((?:>[ \t]?)+)"#) { s, m in
            blank(s, m.range(at: 1))
            indent(s, m, columns: m.range.length)
        }
        add(#"^(?:---|\*\*\*|___)\s*$"#) { s, m in blank(s, m.range) }
        return rules
    }()

    /// Shows the source of the lines in `selection` (every line of each selected range) and hides
    /// the markup of the lines that showed it before; nothing else is restyled.
    func reveal(_ selection: [NSRange], in storage: NSTextStorage) {
        let text = storage.string as NSString
        let paragraphs = selection.map { range in
            text.paragraphRange(for: NSRange(location: min(range.location, text.length),
                                             length: min(range.length, text.length - min(range.location, text.length))))
        }
        guard paragraphs != revealed else { return }
        let before = revealed
        revealed = paragraphs
        guard liveMode else { return }
        storage.beginEditing()
        for range in before + paragraphs {
            let range = NSIntersectionRange(range, NSRange(location: 0, length: text.length))
            if range.length > 0 { highlight(storage, in: range) }
        }
        storage.endEditing()
    }

    /// Whether the paragraph at `paragraph` shows its source.
    func isRevealed(_ paragraph: NSRange) -> Bool {
        revealed.contains { NSIntersectionRange($0, paragraph).length > 0 || $0.location == paragraph.location }
    }

    /// Restyles everything: live mode went on or off.
    func restyle(_ storage: NSTextStorage) {
        storage.beginEditing()
        highlight(storage, in: NSRange(location: 0, length: storage.length))
        storage.endEditing()
    }

    private func hideMarkup(_ storage: NSTextStorage, in range: NSRange) {
        let text = storage.string as NSString
        var location = range.location
        while location < NSMaxRange(range) {
            let line = text.paragraphRange(for: NSRange(location: location, length: 0))
            defer { location = max(NSMaxRange(line), location + 1) }
            guard !isRevealed(line) else { continue }
            if let region = regions.first(where: { NSIntersectionRange($0.range, line).length > 0 }) {
                // The fences of a code block are dimmed; its code, and front matter, are shown as they are.
                let content = text.substring(with: line).trimmingCharacters(in: .whitespaces)
                if region.kind == .code, content.hasPrefix("```") || content.hasPrefix("~~~") {
                    storage.addAttribute(.foregroundColor, value: AppTheme.faint.withAlphaComponent(0.6), range: line)
                }
                continue
            }
            for rule in Self.liveRules {
                rule.regex.enumerateMatches(in: storage.string, options: [], range: line) { match, _, _ in
                    if let match { rule.apply(storage, match) }
                }
            }
        }
    }

    func attach(to textView: NSTextView) {
        guard let storage = textView.textStorage else { return }
        storage.delegate = self
        regions = MarkdownBlockScanner.regions(in: storage.string as NSString)
        highlight(storage, in: NSRange(location: 0, length: storage.length))
    }

    func textStorage(
        _ textStorage: NSTextStorage,
        didProcessEditing editedMask: NSTextStorageEditActions,
        range editedRange: NSRange,
        changeInLength delta: Int
    ) {
        guard editedMask.contains(.editedCharacters) else { return }
        let text = textStorage.string as NSString
        let newRegions = MarkdownBlockScanner.regions(in: text)
        let expected = MarkdownBlockScanner.shifted(regions, editedRange: editedRange, changeInLength: delta)
        // Restyle the edited paragraphs, plus any code block or front matter that appeared,
        // vanished or changed extent (e.g. typing ``` opens a block down to the end).
        var dirty = text.paragraphRange(for: editedRange)
        if newRegions != expected {
            let changed = Set(newRegions).symmetricDifference(Set(expected))
            let whole = NSRange(location: 0, length: text.length)
            for region in changed {
                let range = NSIntersectionRange(region.range, whole)
                if range.length > 0 { dirty = NSUnionRange(dirty, range) }
            }
        }
        regions = newRegions
        highlight(textStorage, in: dirty)
    }

    private func highlight(_ storage: NSTextStorage, in range: NSRange) {
        guard range.length > 0 else { return }
        storage.setAttributes(Self.baseAttributes, range: range)
        for rule in rules {
            rule.regex.enumerateMatches(in: storage.string, options: [], range: range) { match, _, _ in
                if let match { rule.apply(storage, match) }
            }
        }
        // Block regions override inline styling.
        for region in regions {
            let overlap = NSIntersectionRange(region.range, range)
            guard overlap.length > 0 else { continue }
            switch region.kind {
            case .code:
                storage.setAttributes([
                    .font: AppTheme.monoFont(size: Self.codeSize),
                    .foregroundColor: AppTheme.codeText,
                    .backgroundColor: AppTheme.backgroundRaised,
                    .paragraphStyle: Self.paragraph(lineHeight: 1.25),
                ], range: overlap)
            case .frontMatter:
                storage.setAttributes([
                    .font: AppTheme.monoFont(size: Self.codeSize),
                    .foregroundColor: AppTheme.pink,
                    .paragraphStyle: Self.paragraph(lineHeight: 1.25),
                ], range: overlap)
                Self.frontMatterKey.enumerateMatches(in: storage.string, options: [], range: overlap) { m, _, _ in
                    if let m { storage.addAttribute(.foregroundColor, value: AppTheme.soft, range: m.range) }
                }
            }
        }
        if liveMode { hideMarkup(storage, in: range) }
    }

    private static let frontMatterKey = regex(#"^[\w-]+:|^---$|^\.\.\.$"#)
}
