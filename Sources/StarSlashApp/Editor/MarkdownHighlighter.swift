import AppKit
import StarSlashCore

/// Styled source mode in the app theme: SF Mono throughout (the user's choice), sized headings
/// with dimmed markers, gradient bold. Restyles only the paragraphs touched by each edit. Fenced code blocks and front
/// matter are found by a cheap whole-document line scan; when those regions change, the whole
/// document is restyled.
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
    }

    private static let frontMatterKey = regex(#"^[\w-]+:|^---$|^\.\.\.$"#)
}
