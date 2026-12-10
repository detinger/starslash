import AppKit
import StarSlashCore

/// What live mode draws in place of markup it keeps as blank room (`MarkdownHighlighter`): a •
/// for a list bullet, a check box for a task's `[ ]` / `[x]`, a bar for each quote marker, a line
/// for a rule. A view over the text (what a TextKit 2 text view draws itself is covered by its text
/// layers), as tall as what is in view; clicks go through to the text, except on a check box
/// (`taskMark(at:)`, which `SessionEditor` toggles as an ordinary edit).
final class LiveDecorationView: NSView {
    weak var textView: MarkdownTextView?
    weak var highlighter: MarkdownHighlighter?
    /// The check boxes drawn last, in the text view's coordinates, with the location of the
    /// character between their brackets.
    private var taskBoxes: [(rect: NSRect, mark: Int)] = []

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private static func regex(_ pattern: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines])
    }
    private static let task = regex(#"^[ \t]*[-*+][ \t]+(\[([ xX])\])(?=[ \t]|$)"#)
    private static let bullet = regex(#"^[ \t]*([-*+])[ \t]+(?!\[[ xX]\](?:[ \t]|$))"#)
    private static let quote = regex(#"^[ \t]*((?:>[ \t]?)+)"#)
    private static let rule = regex(#"^(?:---|\*\*\*|___)\s*$"#)

    /// The location of the task mark under `point` (text view coordinates), if a check box is there.
    func taskMark(at point: NSPoint) -> Int? {
        taskBoxes.first { $0.rect.insetBy(dx: -3, dy: -3).contains(point) }?.mark
    }

    override func draw(_ dirtyRect: NSRect) {
        taskBoxes.removeAll()
        guard let textView, let highlighter, highlighter.liveMode,
              let layout = textView.textLayoutManager, let content = layout.textContentManager else { return }
        let text = textView.string as NSString
        guard text.length > 0 else { return }
        let origin = textView.textContainerOrigin
        let visible = textView.visibleRect
        let top = visible.minY - origin.y, bottom = visible.maxY - origin.y
        let font = MarkdownHighlighter.baseFont
        let start = content.documentRange.location

        /// A character range's rectangle in the text view, from its layout.
        func rect(_ range: NSRange) -> NSRect? {
            guard let from = content.location(start, offsetBy: range.location),
                  let to = content.location(from, offsetBy: range.length),
                  let textRange = NSTextRange(location: from, end: to) else { return nil }
            var result: NSRect?
            layout.enumerateTextSegments(in: textRange, type: .standard, options: []) { _, frame, _, _ in
                result = result.map { $0.union(frame) } ?? frame
                return true
            }
            return result?.offsetBy(dx: origin.x, dy: origin.y)
        }

        let from = layout.textViewportLayoutController.viewportRange?.location ?? start
        layout.enumerateTextLayoutFragments(from: from, options: []) { fragment in
            let frame = fragment.layoutFragmentFrame
            if frame.minY > bottom { return false }
            guard frame.maxY >= top, let first = fragment.textLineFragments.first else { return true }
            let offset = content.offset(from: start, to: fragment.rangeInElement.location)
            let length = content.offset(from: fragment.rangeInElement.location, to: fragment.rangeInElement.endLocation)
            let paragraph = NSIntersectionRange(NSRange(location: offset, length: length), NSRange(location: 0, length: text.length))
            guard paragraph.length > 0, !highlighter.isRevealed(paragraph),
                  !highlighter.regions.contains(where: { NSIntersectionRange($0.range, paragraph).length > 0 }) else { return true }
            let baseline = origin.y + frame.minY + first.typographicBounds.minY + first.glyphOrigin.y
            let fragmentTop = origin.y + frame.minY, fragmentBottom = origin.y + frame.maxY
            let line = text.substring(with: paragraph)
            let whole = NSRange(location: 0, length: (line as NSString).length)
            func shifted(_ range: NSRange) -> NSRange { NSRange(location: range.location + paragraph.location, length: range.length) }

            if let match = Self.task.firstMatch(in: line, range: whole), let box = rect(shifted(match.range(at: 1))) {
                let done = (line as NSString).substring(with: match.range(at: 2)) != " "
                drawCheckBox(in: convert(box, from: textView), baseline: convert(NSPoint(x: 0, y: baseline), from: textView).y,
                             font: font, done: done)
                taskBoxes.append((box, shifted(match.range(at: 2)).location))
            } else if let match = Self.bullet.firstMatch(in: line, range: whole), let mark = rect(shifted(match.range(at: 1))) {
                let place = convert(mark, from: textView)
                let y = convert(NSPoint(x: 0, y: baseline), from: textView).y
                let bullet = "•" as NSString
                let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: AppTheme.accent]
                let width = bullet.size(withAttributes: attributes).width
                bullet.draw(at: NSPoint(x: place.midX - width / 2, y: y - font.ascender), withAttributes: attributes)
            } else if let match = Self.quote.firstMatch(in: line, range: whole) {
                let markers = match.range(at: 1)
                for index in 0..<markers.length where (line as NSString).character(at: markers.location + index) == 0x3E {
                    guard let mark = rect(shifted(NSRange(location: markers.location + index, length: 1))) else { continue }
                    let bar = convert(NSRect(x: mark.midX - 1.5, y: fragmentTop, width: 3, height: fragmentBottom - fragmentTop), from: textView)
                    AppTheme.accent.withAlphaComponent(0.55).setFill()
                    NSBezierPath(roundedRect: bar, xRadius: 1.5, yRadius: 1.5).fill()
                }
            } else if Self.rule.firstMatch(in: line, range: whole) != nil, let container = textView.textContainer {
                let padding = container.lineFragmentPadding
                let y = (fragmentTop + fragmentBottom) / 2
                let lineRect = convert(NSRect(x: origin.x + padding, y: y - 0.5, width: container.size.width - 2 * padding, height: 1),
                                       from: textView)
                AppTheme.border.setFill()
                lineRect.fill()
            }
            return true
        }
    }

    private func drawCheckBox(in room: NSRect, baseline: CGFloat, font: NSFont, done: Bool) {
        let side = (font.capHeight + 5).rounded()
        let box = NSRect(x: room.midX - side / 2, y: baseline - font.capHeight / 2 - side / 2, width: side, height: side)
        let path = NSBezierPath(roundedRect: box, xRadius: 3.5, yRadius: 3.5)
        if done {
            AppTheme.accent.setFill()
            path.fill()
            let check = NSBezierPath()
            check.move(to: NSPoint(x: box.minX + side * 0.25, y: box.midY + side * 0.02))
            check.line(to: NSPoint(x: box.minX + side * 0.43, y: box.maxY - side * 0.27))
            check.line(to: NSPoint(x: box.maxX - side * 0.22, y: box.minY + side * 0.28))
            check.lineWidth = 1.8
            check.lineCapStyle = .round
            check.lineJoinStyle = .round
            AppTheme.background.setStroke()
            check.stroke()
        } else {
            path.lineWidth = 1.4
            AppTheme.accent.withAlphaComponent(0.8).setStroke()
            path.stroke()
        }
    }

    /// Shown and placed over `scrollView`'s clip view while live mode is on; removed when off.
    static func update(_ view: inout LiveDecorationView?, in scrollView: NSScrollView, for textView: MarkdownTextView,
                       highlighter: MarkdownHighlighter) {
        guard highlighter.liveMode else {
            view?.removeFromSuperview()
            view = nil
            return
        }
        let overlay = view ?? LiveDecorationView()
        if overlay.superview !== scrollView {
            overlay.textView = textView
            overlay.highlighter = highlighter
            scrollView.addSubview(overlay, positioned: .above, relativeTo: scrollView.contentView)
            view = overlay
        }
        let frame = scrollView.contentView.frame
        if overlay.frame != frame { overlay.frame = frame }
        overlay.needsDisplay = true
    }
}
