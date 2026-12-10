import AppKit
import StarSlashCore

/// The editor's text view. Adds Markdown-aware paste and drop: files become links (images as
/// `![](…)`), and pasted image data is stored as a file next to the document. What to insert is
/// decided by `SessionEditor` through the two handlers; returning nil falls back to the default.
///
/// Pasteboard priority: file URLs, then text, then image data. Text wins over images because
/// apps such as Excel and Word put a picture of the selection next to its text. Pasting a URL
/// over selected text makes it a link (`textPasteHandler`); Paste and Match Style does not.
///
/// Link completion: typing `](` (or `](#`) opens the native completion list with workspace
/// files (headings after `#`); Escape or F5 opens it anywhere in a link destination. Citation
/// completion: `@` at the start of a word lists the keys of the document's bibliography.
final class MarkdownTextView: NSTextView {
    /// Markdown for dropped or pasted file URLs.
    var fileLinkHandler: (([URL]) -> String?)?
    /// Markdown for pasted image data (PNG); the handler stores the file.
    var imageHandler: ((Data) -> String?)?
    /// An edit to make instead of pasting this text (a URL over a selection becomes a link).
    var textPasteHandler: ((String) -> MarkdownFormatting.Edit?)?

    /// ⌘-click: follows the link at this character index; false when there is none.
    var linkClickHandler: ((Int) -> Bool)?
    /// A plain click at this point (live mode's check boxes); true when it was taken.
    var liveClickHandler: ((NSPoint) -> Bool)?
    /// Loads another document's headings before the list opens after `file.md#`.
    var prepareLinkCompletions: ((MarkdownLinks.DestinationContext) async -> Void)?

    /// Set during Paste and Match Style, which pastes text as it is.
    private var pastingPlainText = false

    private static let imageTypes: [NSPasteboard.PasteboardType] = [.png, .tiff]
    private static let legacyStringType = NSPasteboard.PasteboardType("NSStringPboardType")

    /// A key press with ⌘, ⌃ or ⌥, or an F-key, that may be an editor key (`EditorAction`: ⌥↑ / ⌥↓
    /// move lines by default, as in VS Code; any of them can be moved to such a chord in
    /// Settings ▸ Keyboard). True when an action took the key; false leaves it to AppKit (⌥↑ then
    /// moves to the start of the paragraph). Caught here rather than in the menus so that other
    /// text fields keep the macOS meaning.
    ///
    /// Return, Tab and ⇧Tab are not offered here: they arrive as text commands
    /// (`insertNewline:` …, `SessionEditor.textView(_:doCommandBy:)`) after the input method and
    /// the completion list have had them. A chord a menu command has too is the menu's
    /// (`KeyBindings.editorActions(for:)`), so one key press never runs both.
    var editorKeyHandler: ((KeyChord) -> Bool)?

    /// The text view took keyboard focus (a click into it): the split editor focuses its pane.
    var focusHandler: (() -> Void)?

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { focusHandler?() }
        return accepted
    }

    // MARK: Line numbers

    /// Numbers each line of the file in the margin left of the column (`editor.lineNumbers`): one
    /// number per line, none on a wrapped line's continuation, at its first line's baseline; the
    /// caret's line brighter. Drawn by `LineNumberGutter`, a view over the scroll view's left edge
    /// (what a TextKit 2 text view draws itself is covered by its text layers), from TextKit 2's
    /// layout fragments: one per paragraph, which is one line of the file. Asking for
    /// `layoutManager` would turn the view to TextKit 1.
    var showsLineNumbers = false {
        didSet {
            guard showsLineNumbers != oldValue else { return }
            lineStarts = nil
            if showsLineNumbers { observeEdits() }
        }
    }

    /// Set by `SessionEditor` while the numbers show.
    weak var lineNumberGutter: NSView?

    /// The gutter needs more or less room: the count of lines gained or lost a digit.
    var gutterWidthChanged: (() -> Void)?

    /// The margin the numbers need left of the text (0 when they are off); at least three digits
    /// wide, so a short note's column does not move as it grows.
    var lineNumberGutterWidth: CGFloat {
        guard showsLineNumbers else { return 0 }
        let sample = String(repeating: "8", count: max(3, String(currentLineStarts().count).count)) as NSString
        return ceil(sample.size(withAttributes: [.font: lineNumberFont]).width) + Self.gutterGap + Self.gutterLead
    }

    /// Between the numbers and the text, and before the numbers.
    private static let gutterGap: CGFloat = 14
    private static let gutterLead: CGFloat = 12

    private var lineStarts: LineStarts?
    private var gutterDigits = 3
    private var caretLine = 0
    /// Removed when the view goes away (the token is only touched there and on the main thread).
    nonisolated(unsafe) private var editObserver: NSObjectProtocol?

    deinit {
        if let editObserver { NotificationCenter.default.removeObserver(editObserver) }
    }

    private var lineNumberFont: NSFont {
        let size = (font ?? MarkdownHighlighter.baseFont).pointSize
        return NSFont.monospacedDigitSystemFont(ofSize: (size * 0.75).rounded(), weight: .regular)
    }

    private func currentLineStarts() -> LineStarts {
        if let lineStarts { return lineStarts }
        let starts = LineStarts(string as NSString)
        lineStarts = starts
        return starts
    }

    /// Every change of the text, typed or not (a reload, Replace All, an agent's edit), moves the
    /// numbers below it.
    private func observeEdits() {
        guard editObserver == nil, let textStorage else { return }
        editObserver = NotificationCenter.default.addObserver(
            forName: NSTextStorage.didProcessEditingNotification, object: textStorage, queue: nil
        ) { [weak self] notification in
            let textChanged = (notification.object as? NSTextStorage)?.editedMask.contains(.editedCharacters) == true
            MainActor.assumeIsolated {
                guard let self, textChanged else { return }
                self.lineStarts = nil
                self.lineNumberGutter?.needsDisplay = true
            }
        }
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        guard showsLineNumbers, let lineNumberGutter else { return }
        if currentLineStarts().line(containing: selectedRange().location) != caretLine { lineNumberGutter.needsDisplay = true }
    }

    /// Draws the numbers of the lines within `dirtyRect` of `gutter`, right-aligned at its edge.
    func drawLineNumbers(in gutter: NSView, dirtyRect: NSRect) {
        guard showsLineNumbers, let layout = textLayoutManager, let content = layout.textContentManager else { return }
        let starts = currentLineStarts()
        let digits = max(3, String(starts.count).count)
        if digits != gutterDigits {
            gutterDigits = digits
            // Not while drawing: the column's inset changes with the gutter.
            DispatchQueue.main.async { [weak self] in self?.gutterWidthChanged?() }
        }
        caretLine = starts.line(containing: selectedRange().location)

        let origin = textContainerOrigin
        let font = lineNumberFont
        let right = gutter.bounds.maxX - Self.gutterGap
        let plain: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: AppTheme.faint]
        let current: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: AppTheme.icon]
        func number(_ line: Int, baseline: CGFloat) {
            let label = String(line + 1) as NSString
            let attributes = line == caretLine ? current : plain
            let width = label.size(withAttributes: attributes).width
            let y = gutter.convert(NSPoint(x: 0, y: baseline), from: self).y
            label.draw(at: NSPoint(x: right - width, y: y - font.ascender), withAttributes: attributes)
        }

        let length = (string as NSString).length
        guard length > 0 else {
            number(0, baseline: origin.y + (self.font ?? font).ascender)
            return
        }
        let area = convert(dirtyRect, from: gutter)
        let top = area.minY - origin.y, bottom = area.maxY - origin.y
        let from = layout.textViewportLayoutController.viewportRange?.location ?? content.documentRange.location
        layout.enumerateTextLayoutFragments(from: from, options: [.ensuresExtraLineFragment]) { fragment in
            let frame = fragment.layoutFragmentFrame
            if frame.minY > bottom { return false }
            guard frame.maxY >= top, let first = fragment.textLineFragments.first else { return true }
            let offset = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
            if starts.isLineStart(offset) {
                number(starts.line(containing: offset),
                       baseline: origin.y + frame.minY + first.typographicBounds.minY + first.glyphOrigin.y)
            }
            // The empty line after a final line break is the last fragment's extra line.
            let lines = fragment.textLineFragments
            if lines.count > 1, let last = lines.last, last.characterRange.length == 0, starts.offsets.last == length,
               content.offset(from: fragment.rangeInElement.endLocation, to: content.documentRange.endLocation) == 0 {
                number(starts.count - 1, baseline: origin.y + frame.minY + last.typographicBounds.minY + last.glyphOrigin.y)
            }
            return true
        }
    }

    override func keyDown(with event: NSEvent) {
        if !hasMarkedText(), editorKeyHandler != nil, Self.mayBeEditorChord(event),
           let chord = KeyChord(event: event), chord.isUsableAsShortcut, editorKeyHandler?(chord) == true {
            return
        }
        super.keyDown(with: event)
    }

    /// Cheap test before the chord is read: typing a plain or shifted character never is one.
    private static func mayBeEditorChord(_ event: NSEvent) -> Bool {
        if !event.modifierFlags.isDisjoint(with: [.command, .option, .control]) { return true }
        guard let key = event.specialKey?.rawValue else { return false }
        return (NSF1FunctionKey...NSF20FunctionKey).contains(key)
    }

    // MARK: Following links

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty, event.clickCount == 1,
           !hasMarkedText(), liveClickHandler?(convert(event.locationInWindow, from: nil)) == true {
            return
        }
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command, event.clickCount == 1,
           let window, !hasMarkedText() {
            let screenPoint = window.convertPoint(toScreen: event.locationInWindow)
            let index = characterIndex(for: screenPoint)
            if index != NSNotFound, linkClickHandler?(index) == true { return }
        }
        super.mouseDown(with: event)
    }

    // MARK: Link completion

    /// The link destination being typed at the caret, and its range in the text.
    func linkDestination() -> (range: NSRange, context: MarkdownLinks.DestinationContext)? {
        let selection = selectedRange()
        guard selection.length == 0 else { return nil }
        let text = string as NSString
        let lineStart = text.lineRange(for: NSRange(location: selection.location, length: 0)).location
        let before = text.substring(with: NSRange(location: lineStart, length: selection.location - lineStart))
        guard let context = MarkdownLinks.destinationContext(beforeCaret: before) else { return nil }
        return (NSRange(location: lineStart + context.start, length: selection.location - lineStart - context.start), context)
    }

    /// The citation key being typed at the caret (after `@`), and its range in the text.
    func citationKey() -> (range: NSRange, context: Citations.KeyContext)? {
        let selection = selectedRange()
        guard selection.length == 0 else { return nil }
        let text = string as NSString
        let lineStart = text.lineRange(for: NSRange(location: selection.location, length: 0)).location
        let before = text.substring(with: NSRange(location: lineStart, length: selection.location - lineStart))
        guard let context = Citations.keyContext(beforeCaret: before) else { return nil }
        return (NSRange(location: lineStart + context.start, length: selection.location - lineStart - context.start), context)
    }

    /// Set while the completion list shows citations: its lines carry a description after the
    /// key, and only the key is inserted.
    private var completingCitation = false

    override var rangeForUserCompletion: NSRange {
        linkDestination()?.range ?? citationKey()?.range ?? super.rangeForUserCompletion
    }

    override func completions(forPartialWordRange charRange: NSRange, indexOfSelectedItem index: UnsafeMutablePointer<Int>) -> [String]? {
        completingCitation = linkDestination() == nil && citationKey()?.range == charRange
        return super.completions(forPartialWordRange: charRange, indexOfSelectedItem: index)
    }

    override func insertCompletion(_ word: String, forPartialWordRange charRange: NSRange, movement: Int, isFinal flag: Bool) {
        let text = completingCitation ? Citations.key(fromCompletion: word) : word
        super.insertCompletion(text, forPartialWordRange: charRange, movement: movement, isFinal: flag)
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        super.insertText(string, replacementRange: replacementRange)
        let typed = (string as? String) ?? (string as? NSAttributedString)?.string
        guard !hasMarkedText() else { return }
        let range: () -> NSRange?
        if typed == "#", let link = linkDestination(), link.context.partial.count > 1,
           link.context.partial.hasSuffix("#"), link.context.partial.dropLast().contains("#") == false {
            // Right after "](notes.md#": that document's headings, once they are read.
            let context = link.context
            Task { @MainActor [weak self] in
                await self?.prepareLinkCompletions?(context)
                guard let self, !self.hasMarkedText(), let now = self.linkDestination(), now.context == context else { return }
                var index = -1
                guard self.completions(forPartialWordRange: now.range, indexOfSelectedItem: &index)?.isEmpty == false else { return }
                self.complete(nil)
            }
            return
        } else if typed == "(" || typed == "#", let link = linkDestination(), link.context.partial == (typed == "(" ? "" : "#") {
            // Right after "](" or "](#": offer files or headings.
            range = { [weak self] in self?.linkDestination()?.range }
        } else if typed == "@", let citation = citationKey(), citation.context.partial.isEmpty {
            // Right after "@" that starts a citation: offer the bibliography's keys.
            range = { [weak self] in self?.citationKey()?.range }
        } else {
            return
        }
        // Deferred so the typed character is in place before the list opens, and only when
        // there is something to offer: an empty list would beep.
        DispatchQueue.main.async { [weak self] in
            guard let self, let partial = range() else { return }
            var index = -1
            guard self.completions(forPartialWordRange: partial, indexOfSelectedItem: &index)?.isEmpty == false else { return }
            self.complete(nil)
        }
    }

    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
        [.fileURL] + super.readablePasteboardTypes + Self.imageTypes
    }

    override func preferredPasteboardType(
        from availableTypes: [NSPasteboard.PasteboardType],
        restrictedToTypesFrom allowedTypes: [NSPasteboard.PasteboardType]?
    ) -> NSPasteboard.PasteboardType? {
        if availableTypes.contains(.fileURL), allowedTypes?.contains(.fileURL) ?? true { return .fileURL }
        // AppKit lists text under the legacy name, which does not compare equal to `.string`.
        let hasText = availableTypes.contains(.string) || availableTypes.contains(Self.legacyStringType)
        if !hasText, let image = Self.imageTypes.first(where: { availableTypes.contains($0) && (allowedTypes?.contains($0) ?? true) }) {
            return image
        }
        return super.preferredPasteboardType(from: availableTypes.filter { !Self.imageTypes.contains($0) },
                                             restrictedToTypesFrom: allowedTypes)
    }

    override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        switch type {
        case .fileURL:
            let urls = pboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
            if !urls.isEmpty, let markdown = fileLinkHandler?(urls) {
                return insertMarkdown(markdown)
            }
        case .png, .tiff:
            if let data = Self.pngData(from: pboard), let markdown = imageHandler?(data) {
                return insertMarkdown(markdown)
            }
            return false
        case .string, Self.legacyStringType:
            if !pastingPlainText, let pasted = pboard.string(forType: .string), let edit = textPasteHandler?(pasted) {
                return apply(edit)
            }
        default:
            break
        }
        return super.readSelection(from: pboard, type: type)
    }

    override func pasteAsPlainText(_ sender: Any?) {
        pastingPlainText = true
        defer { pastingPlainText = false }
        super.pasteAsPlainText(sender)
    }

    /// Replaces the selection (the drop point, for drops) as one undoable edit.
    private func insertMarkdown(_ markdown: String) -> Bool {
        let range = selectedRange()
        return apply(.init(range: range, replacement: markdown,
                           selection: NSRange(location: range.location + (markdown as NSString).length, length: 0)))
    }

    /// Makes `edit` as one undo step and selects what it says.
    @discardableResult
    func apply(_ edit: MarkdownFormatting.Edit) -> Bool {
        breakUndoCoalescing()
        guard shouldChangeText(in: edit.range, replacementString: edit.replacement) else { return false }
        textStorage?.replaceCharacters(in: edit.range, with: edit.replacement)
        didChangeText()
        breakUndoCoalescing()
        setSelectedRange(edit.selection)
        scrollRangeToVisible(edit.selection)
        return true
    }

    private static func pngData(from pboard: NSPasteboard) -> Data? {
        if let png = pboard.data(forType: .png) { return png }
        guard let tiff = pboard.data(forType: .tiff), let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }
}
