import AppKit

/// The editor's line numbers (`MarkdownTextView.showsLineNumbers`): a strip over the scroll view's
/// left edge, as wide as the text's left margin and as tall as what is in view. It draws what the
/// text view lays out (`drawLineNumbers(in:dirtyRect:)`) and lets every click through to the text.
final class LineNumberGutter: NSView {
    weak var textView: MarkdownTextView?

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        textView?.drawLineNumbers(in: self, dirtyRect: dirtyRect)
    }

    /// Shown, placed and sized for `scrollView` when the numbers are on; removed when off.
    static func update(_ gutter: inout LineNumberGutter?, in scrollView: NSScrollView, for textView: MarkdownTextView) {
        guard textView.showsLineNumbers else {
            gutter?.removeFromSuperview()
            gutter = nil
            textView.lineNumberGutter = nil
            return
        }
        let view = gutter ?? LineNumberGutter()
        if view.superview !== scrollView {
            view.textView = textView
            // Above the text, below the scrollers.
            scrollView.addSubview(view, positioned: .above, relativeTo: scrollView.contentView)
            gutter = view
            textView.lineNumberGutter = view
        }
        let clip = scrollView.contentView.frame
        let frame = NSRect(x: clip.minX, y: clip.minY, width: textView.textContainerOrigin.x, height: clip.height)
        if view.frame != frame { view.frame = frame }
        view.needsDisplay = true
    }
}
