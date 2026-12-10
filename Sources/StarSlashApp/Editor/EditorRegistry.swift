import AppKit
import StarSlashCore

/// Owns one native text view per open document so that each keeps its own text storage, undo
/// stack, selection and scroll position across tab switches. This is the EditorAdapter boundary
/// from PLAN.md §7: a CodeEditSourceEditor-based editor could replace SessionEditor later.
@MainActor
final class EditorRegistry {
    var onTextChange: ((DocumentSession) -> Void)?
    /// A document's caret or selection moved (also reported for a pane that is not focused).
    var onSelectionChange: ((DocumentSession, WorkspaceModel.CursorPosition) -> Void)?
    /// A document's editor scrolled so that this line is at its top.
    var onTopLineChange: ((DocumentSession, Int) -> Void)?
    /// A document's editor took keyboard focus (a click into a pane of the split editor).
    var onFocus: ((DocumentSession) -> Void)?
    /// An attachment (pasted or copied-in image) finished writing; the preview may show it now.
    var onAttachmentWritten: (() -> Void)?
    var onError: ((String, any Error) -> Void)?
    /// The workspace folders; images dropped from outside them are copied next to the document.
    var workspaceRoots: () -> [URL] = { [] }
    /// A link in a document was followed (⌘-click or Go ▸ Open Link).
    var onOpenLink: ((DocumentSession, MarkdownLinks.Target) -> Void)?
    /// Completions for a link destination typed in a document (files, or headings after "#").
    var linkCompletions: ((DocumentSession, MarkdownLinks.DestinationContext) -> [String])?
    /// Loads what link completion needs off the main actor (another document's headings after
    /// `file.md#`) before the list opens.
    var prepareLinkCompletions: ((DocumentSession, MarkdownLinks.DestinationContext) async -> Void)?
    /// Completion lines for the citation key typed so far (`Citations.Entry.completionText`).
    /// Nil for a document without a bibliography.
    var citationCompletions: ((DocumentSession, String) -> [String]?)?
    /// ⌘-click (or Open Link at Caret) on a citation key.
    var onOpenCitation: ((DocumentSession, String) -> Void)?
    /// The current shortcuts (Settings ▸ Keyboard), read on each key press the editor could
    /// handle itself (`EditorAction`).
    var keyBindings: () -> KeyBindings = { KeyBindings() }

    private var editors: [DocumentSession.ID: SessionEditor] = [:]

    func editor(for session: DocumentSession) -> SessionEditor {
        if let existing = editors[session.id] { return existing }
        let editor = SessionEditor(session: session, registry: self)
        editors[session.id] = editor
        return editor
    }

    func remove(_ session: DocumentSession) {
        editors[session.id]?.tearDown()
        editors[session.id] = nil
    }

    func reveal(line: Int, in session: DocumentSession) {
        editors[session.id]?.reveal(line: line)
    }

    /// The editor's selection (UTF-16), if the document has an editor.
    func selectedRange(in session: DocumentSession) -> NSRange? {
        editors[session.id]?.textView.selectedRange()
    }

    /// The editor's selected text, if the document has an editor and a non-empty selection.
    func selectedText(in session: DocumentSession) -> String? {
        guard let textView = editors[session.id]?.textView else { return nil }
        let range = textView.selectedRange()
        guard range.length > 0 else { return nil }
        return (textView.string as NSString).substring(with: range)
    }

    /// Formats the table at the caret, or all tables; false when nothing changed.
    func formatTables(in session: DocumentSession) -> Bool {
        editors[session.id]?.formatTables() ?? false
    }

    /// Applies an inline formatting command (Format menu) to the selection; false when the
    /// document has no editor or an input method is composing.
    func format(in session: DocumentSession, _ command: (NSString, NSRange) -> MarkdownFormatting.Edit?) -> Bool {
        editors[session.id]?.format(command) ?? false
    }

    /// Follows the link at the caret; false when there is none.
    func openLinkAtCaret(in session: DocumentSession) -> Bool {
        editors[session.id]?.openLinkAtCaret() ?? false
    }

    /// Settings that every editor shares; new editors pick them up in `configure()`.
    static var spellChecking = true
    static var lineNumbers = false
    static var liveMode = false

    /// Re-applies fonts and settings after the zoom or Settings changed.
    func applySettings() {
        for editor in editors.values { editor.applySettings() }
    }

    func focus(_ session: DocumentSession) {
        guard let editor = editors[session.id] else { return }
        editor.textView.window?.makeFirstResponder(editor.textView)
    }

    /// Reports the document's caret and selection again (its pane was focused).
    func reportSelection(of session: DocumentSession) {
        editors[session.id]?.reportSelection()
    }
}

/// Adapts the editor's NSTextStorage to the core TextBuffer protocol; there is exactly one copy
/// of the document text, owned by the text storage.
@MainActor
final class TextViewBuffer: TextBuffer {
    private weak var textView: NSTextView?
    private var fallback: String

    init(textView: NSTextView) {
        self.textView = textView
        fallback = textView.string
    }

    var string: String { textView?.string ?? fallback }

    /// Whole-buffer replacement as one undoable edit, keeping the selection where possible.
    func replaceContents(with text: String) {
        guard let textView, let storage = textView.textStorage else { fallback = text; return }
        let selection = textView.selectedRange()
        let full = NSRange(location: 0, length: storage.length)
        guard textView.shouldChangeText(in: full, replacementString: text) else { return }
        storage.replaceCharacters(in: full, with: text)
        textView.didChangeText()
        let length = (text as NSString).length
        let location = min(selection.location, length)
        textView.setSelectedRange(NSRange(location: location, length: min(selection.length, length - location)))
    }
}

@MainActor
final class SessionEditor: NSObject, NSTextViewDelegate {
    let scrollView: NSScrollView
    let textView: MarkdownTextView
    /// The container that may show the editor (EditorView).
    let claim = ViewClaim()
    private weak var session: DocumentSession?
    private weak var registry: EditorRegistry?
    private let highlighter = MarkdownHighlighter()
    private var lastReportedTopLine = 0
    private var boundsObserver: NSObjectProtocol?
    private var frameObserver: NSObjectProtocol?
    /// The clip view's frame: the find bar takes room above it.
    private var clipFrameObserver: NSObjectProtocol?
    private var gutter: LineNumberGutter?
    private var decorations: LiveDecorationView?
    /// Undo and redo (`observeUndo`): the observers, and what happened during the current one.
    private var undoObservers: [NSObjectProtocol] = []
    private var undoing = false
    private var editedWhileUndoing = false
    private var revisionBeforeUndo = 0
    /// Readable line length, like Obsidian: text stays in a centred column on wide windows.
    static var maxColumnWidth: CGFloat = 760

    init(session: DocumentSession, registry: EditorRegistry) {
        self.session = session
        self.registry = registry
        scrollView = MarkdownTextView.scrollableTextView()
        textView = scrollView.documentView as! MarkdownTextView
        super.init()
        textView.fileLinkHandler = { [weak self] urls in self?.markdown(forFiles: urls) }
        textView.imageHandler = { [weak self] data in self?.storePastedImage(data) }
        textView.textPasteHandler = { [weak self] pasted in self?.linkForPaste(pasted) }
        textView.linkClickHandler = { [weak self] index in self?.openLink(at: index) ?? false }
        textView.prepareLinkCompletions = { [weak self] context in
            guard let self, let session = self.session else { return }
            await self.registry?.prepareLinkCompletions?(session, context)
        }
        textView.editorKeyHandler = { [weak self] chord in self?.performEditorKey(chord) ?? false }
        textView.focusHandler = { [weak self] in
            guard let self, let session = self.session else { return }
            self.registry?.onFocus?(session)
        }
        textView.gutterWidthChanged = { [weak self] in self?.centerColumn() }
        textView.liveClickHandler = { [weak self] point in self?.toggleTask(at: point) ?? false }

        configure()
        textView.string = session.text
        highlighter.liveMode = EditorRegistry.liveMode
        highlighter.attach(to: textView)
        session.attach(buffer: TextViewBuffer(textView: textView))
        textView.delegate = self
        observeUndo(of: session)
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        applyLiveMode()

        scrollView.postsFrameChangedNotifications = true
        frameObserver = NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification, object: scrollView, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.centerColumn() }
        }
        centerColumn()
        scrollView.contentView.postsFrameChangedNotifications = true
        clipFrameObserver = NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification, object: scrollView.contentView, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.placeOverlays() }
        }

        scrollView.contentView.postsBoundsChangedNotifications = true
        boundsObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: scrollView.contentView, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.reportTopLine()
                self?.gutter?.needsDisplay = true
                self?.decorations?.needsDisplay = true
            }
        }
    }

    private func configure() {
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.isContinuousSpellCheckingEnabled = EditorRegistry.spellChecking
        textView.showsLineNumbers = EditorRegistry.lineNumbers
        textView.isGrammarCheckingEnabled = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.smartInsertDeleteEnabled = false
        textView.textContainerInset = NSSize(width: 28, height: 28)
        textView.font = MarkdownHighlighter.baseFont
        textView.typingAttributes = MarkdownHighlighter.baseAttributes
        textView.drawsBackground = true
        textView.backgroundColor = AppTheme.background
        textView.insertionPointColor = AppTheme.accent
        textView.selectedTextAttributes = [.backgroundColor: AppTheme.selection]
        textView.linkTextAttributes = [.foregroundColor: AppTheme.link]
        scrollView.drawsBackground = true
        scrollView.backgroundColor = AppTheme.background
        textView.setAccessibilityLabel("Markdown source")
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        // Croatian/English documents: let the spell checker pick the language per paragraph.
        NSSpellChecker.shared.automaticallyIdentifiesLanguages = true
    }

    func applySettings() {
        textView.isContinuousSpellCheckingEnabled = EditorRegistry.spellChecking
        textView.showsLineNumbers = EditorRegistry.lineNumbers
        textView.font = MarkdownHighlighter.baseFont
        textView.typingAttributes = MarkdownHighlighter.baseAttributes
        highlighter.attach(to: textView)
        applyLiveMode()
        textView.needsDisplay = true
        scrollView.needsDisplay = true
        centerColumn()
    }

    // MARK: Live mode

    /// Live mode on or off (`EditorRegistry.liveMode`): markup hidden on the lines without the
    /// selection, drawn decorations over the text.
    private func applyLiveMode() {
        guard let storage = textView.textStorage else { return }
        highlighter.reveal(textView.selectedRanges.map(\.rangeValue), in: storage)
        if highlighter.liveMode != EditorRegistry.liveMode {
            highlighter.liveMode = EditorRegistry.liveMode
            highlighter.restyle(storage)
        }
        placeOverlays()
    }

    /// The lines of the selection show their source. After the selection change has settled: it
    /// is reported while the text storage may still be processing an edit.
    private func revealSelection() {
        guard highlighter.liveMode, let storage = textView.textStorage, storage.editedMask.isEmpty else { return }
        highlighter.reveal(textView.selectedRanges.map(\.rangeValue), in: storage)
        decorations?.needsDisplay = true
    }

    /// A click on a task's check box (live mode) ticks or unticks it, as an edit of its own that
    /// Undo takes back; the caret stays where it was.
    private func toggleTask(at point: NSPoint) -> Bool {
        guard highlighter.liveMode, let mark = decorations?.taskMark(at: point), let storage = textView.textStorage,
              mark < storage.length else { return false }
        let range = NSRange(location: mark, length: 1)
        let replacement = (storage.string as NSString).substring(with: range) == " " ? "x" : " "
        let selection = textView.selectedRanges
        guard textView.shouldChangeText(in: range, replacementString: replacement) else { return true }
        storage.replaceCharacters(in: range, with: replacement)
        textView.didChangeText()
        textView.undoManager?.setActionName(replacement == "x" ? "Check Task" : "Uncheck Task")
        textView.selectedRanges = selection
        return true
    }

    /// The column in the middle of a wide editor; on a narrow one, the margins it needs (with line
    /// numbers, the left one fits them; both stay equal so the column keeps its width).
    private func centerColumn() {
        let width = scrollView.contentSize.width
        let side = max(28, textView.lineNumberGutterWidth, (width - Self.maxColumnWidth) / 2)
        if abs(textView.textContainerInset.width - side) > 0.5 {
            textView.textContainerInset = NSSize(width: side, height: 28)
        }
        placeOverlays()
    }

    /// The line numbers' strip (as wide as the left margin) and live mode's decorations, each on
    /// or off.
    private func placeOverlays() {
        LineNumberGutter.update(&gutter, in: scrollView, for: textView)
        LiveDecorationView.update(&decorations, in: scrollView, for: textView, highlighter: highlighter)
    }

    /// A TextKit 2 text view undoes and redoes without sending `textDidChange` (a TextKit 1 view
    /// sends it), so the document would not hear of the change: the preview would not follow, the
    /// document would not be Edited and Autosave would not write it, and closing would keep the text
    /// from before the undo. So the text's changes during an undo or redo are watched, and reported
    /// as an edit when the text view sent nothing (should it ever send `textDidChange`, the
    /// document's revision has moved and nothing more is reported).
    private func observeUndo(of session: DocumentSession) {
        let center = NotificationCenter.default
        let manager = session.undoManager
        for name: NSNotification.Name in [.NSUndoManagerWillUndoChange, .NSUndoManagerWillRedoChange] {
            undoObservers.append(center.addObserver(forName: name, object: manager, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.undoing = true
                    self.editedWhileUndoing = false
                    self.revisionBeforeUndo = self.session?.revision ?? 0
                }
            })
        }
        if let storage = textView.textStorage {
            undoObservers.append(center.addObserver(forName: NSTextStorage.didProcessEditingNotification, object: storage, queue: nil) { [weak self] notification in
                let characters = (notification.object as? NSTextStorage)?.editedMask.contains(.editedCharacters) == true
                MainActor.assumeIsolated {
                    guard let self, self.undoing, characters else { return }
                    self.editedWhileUndoing = true
                }
            })
        }
        for name: NSNotification.Name in [.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
            undoObservers.append(center.addObserver(forName: name, object: manager, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.undoDidFinish() }
            })
        }
    }

    private func undoDidFinish() {
        guard undoing else { return }
        undoing = false
        guard editedWhileUndoing, let session, session.revision == revisionBeforeUndo else { return }
        decorations?.needsDisplay = true
        registry?.onTextChange?(session)
    }

    func tearDown() {
        for observer in undoObservers { NotificationCenter.default.removeObserver(observer) }
        undoObservers = []
        if let boundsObserver { NotificationCenter.default.removeObserver(boundsObserver) }
        if let frameObserver { NotificationCenter.default.removeObserver(frameObserver) }
        if let clipFrameObserver { NotificationCenter.default.removeObserver(clipFrameObserver) }
        textView.delegate = nil
    }

    // MARK: NSTextViewDelegate

    func textDidChange(_ notification: Notification) {
        decorations?.needsDisplay = true
        guard let session else { return }
        registry?.onTextChange?(session)
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        reportSelection()
        if highlighter.liveMode {
            DispatchQueue.main.async { [weak self] in self?.revealSelection() }
        }
    }

    func reportSelection() {
        guard let session else { return }
        let range = textView.selectedRange()
        let text = textView.string as NSString
        let (line, column) = Self.lineAndColumn(in: text, at: range.location)
        // Counted here, on the main actor, so only up to a size that stays quick while dragging.
        let words = range.length > 0 && range.length <= 200_000 ? DocumentStatistics.wordCount(text.substring(with: range)) : nil
        registry?.onSelectionChange?(session, .init(line: line, column: column, selectionLength: range.length, selectedWords: words))
    }

    func undoManager(for view: NSTextView) -> UndoManager? { session?.undoManager }

    func textView(_ textView: NSTextView, completions words: [String], forPartialWordRange charRange: NSRange,
                  indexOfSelectedItem index: UnsafeMutablePointer<Int>?) -> [String] {
        guard let session else { return words }
        let lineStart = (textView.string as NSString).lineRange(for: NSRange(location: charRange.location, length: 0)).location
        if let link = self.textView.linkDestination(), link.range == charRange {
            guard !highlighter.isInsideFencedCode(lineStart: lineStart) else { return [] }
            // Nothing preselected: a preselected item would be inserted as you type.
            index?.pointee = -1
            return registry?.linkCompletions?(session, link.context) ?? []
        }
        if let citation = self.textView.citationKey(), citation.range == charRange {
            guard !highlighter.isInsideFencedCode(lineStart: lineStart) else { return [] }
            index?.pointee = -1
            // Without a bibliography, the usual words.
            return registry?.citationCompletions?(session, citation.context.partial) ?? words
        }
        return words
    }

    /// Misspellings in code, URLs, citation keys, math, front matter settings … are not marked.
    func textView(_ textView: NSTextView, shouldSetSpellingState value: Int, range affectedCharRange: NSRange) -> Int {
        guard value != 0 else { return value }
        let text = textView.string as NSString
        guard NSMaxRange(affectedCharRange) <= text.length else { return value }
        let lineStart = text.lineRange(for: NSRange(location: affectedCharRange.location, length: 0)).location
        if highlighter.isInsideFencedCode(lineStart: lineStart) { return 0 }
        let inFrontMatter = highlighter.isInsideFrontMatter(affectedCharRange.location)
        return MarkdownSpelling.isExempt(affectedCharRange, in: text, inFrontMatter: inFrontMatter) ? 0 : value
    }

    /// Return, Tab and ⇧Tab reach the editor as the text commands they make, after the input
    /// method and the completion list had their chance at the key (⌥Return and ⌥Tab make other
    /// commands: a plain line break or tab, unless given to an editor action, which
    /// `MarkdownTextView.keyDown` runs). A command does the editor actions its key is bound to
    /// in Settings ▸ Keyboard; when the key is turned off or moved to a chord, the text view does
    /// what it always does with it.
    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        let key: KeyChord
        switch commandSelector {
        case #selector(NSResponder.insertNewline(_:)): key = KeyChord(.return, [])
        case #selector(NSResponder.insertTab(_:)): key = KeyChord(.tab, [])
        case #selector(NSResponder.insertBacktab(_:)): key = KeyChord(.tab, .shift)
        default: return false
        }
        return performEditorKey(key)
    }

    // MARK: Editor keys

    /// Runs the editor actions bound to `chord` (Settings ▸ Keyboard, read now so a change
    /// applies at once) in their order, until one applies at the caret. False when none does: the
    /// key then does what it does in any text view.
    func performEditorKey(_ chord: KeyChord) -> Bool {
        let bindings = registry?.keyBindings() ?? KeyBindings()
        return bindings.editorActions(for: chord).contains { perform($0) }
    }

    /// One editor action at the caret or selection, as one undo step; false when it does not apply
    /// here (not in a list or table, a list or table key in fenced code, an input method composing,
    /// no line to move to).
    private func perform(_ action: EditorAction) -> Bool {
        switch action {
        case .moveLinesUp, .moveLinesDown:
            format { MarkdownLineEditing.moveLines(in: $0, selection: $1, down: action == .moveLinesDown) }
        case .continueList: continueList()
        case .nestListItem: shiftListItem(outdent: false)
        case .unnestListItem: shiftListItem(outdent: true)
        case .nextTableCell: moveToTableCell(backward: false)
        case .previousTableCell: moveToTableCell(backward: true)
        }
    }

    // MARK: List editing

    /// The line holding the caret, when the selection is empty and no input method is composing.
    private func caretLine() -> (start: Int, end: Int, text: String, caret: Int)? {
        guard !textView.hasMarkedText() else { return nil }
        let selection = textView.selectedRange()
        guard selection.length == 0 else { return nil }
        let text = textView.string as NSString
        var start = 0, end = 0, contentsEnd = 0
        text.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: selection.location, length: 0))
        return (start, contentsEnd, text.substring(with: NSRange(location: start, length: contentsEnd - start)), selection.location)
    }

    /// Return in a list item or blockquote: continue it, or end it on an empty item
    /// (MarkdownListEditing). Returns false to let the text view insert a plain newline.
    private func continueList() -> Bool {
        guard let line = caretLine(),
              let action = MarkdownListEditing.newline(in: line.text, caret: line.caret - line.start),
              !highlighter.isInsideFencedCode(lineStart: line.start)
        else { return false }
        switch action {
        case .insert(let insertion):
            // Fold renumbering of the ordered items below into the same edit, so one Undo reverts both.
            var range = NSRange(location: line.caret, length: 0)
            var replacement = insertion
            if let prefix = MarkdownListEditing.parse(line.text), case .ordered(let n, let d) = prefix.kind {
                let below = followingLines(after: line.end)
                if let renumbered = MarkdownListEditing.renumber(below.lines, after: n + 1, indent: prefix.indent, delimiter: d) {
                    let text = textView.string as NSString
                    let tail = text.substring(with: NSRange(location: line.caret, length: line.end - line.caret))
                    let blockEnd = below.ends[renumbered.count - 1]
                    range = NSRange(location: line.caret, length: blockEnd - line.caret)
                    replacement = insertion + tail + "\n" + renumbered.joined(separator: "\n")
                }
            }
            replace(range, with: replacement, caret: line.caret + (insertion as NSString).length)
        case .replaceLine(let newLine):
            replace(NSRange(location: line.start, length: line.end - line.start), with: newLine,
                    caret: line.start + (newLine as NSString).length)
        }
        return true
    }

    /// Tab / Shift-Tab in a pipe table: format it and select the next or previous cell (Tab in
    /// the last cell adds a row). An already formatted table is not edited, so no undo step.
    private func moveToTableCell(backward: Bool) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        let text = textView.string as NSString
        let selection = textView.selectedRange()
        let lineStart = text.lineRange(for: NSRange(location: selection.location, length: 0)).location
        guard !highlighter.isInsideFencedCode(lineStart: lineStart), !highlighter.isInsideFrontMatter(selection.location),
              let edit = MarkdownTables.moveToCell(in: text, selection: selection, backward: backward) else { return false }
        if edit.range.length == 0, edit.replacement.isEmpty {
            textView.setSelectedRange(edit.selection)
            textView.scrollRangeToVisible(edit.selection)
            return true
        }
        return textView.apply(edit)
    }

    /// Tab / Shift-Tab on a list item: nest it under the item above, or move it out a level.
    private func shiftListItem(outdent: Bool) -> Bool {
        guard let line = caretLine(), MarkdownListEditing.parse(line.text) != nil,
              !highlighter.isInsideFencedCode(lineStart: line.start)
        else { return false }
        let above = precedingLines(before: line.start)
        guard let edit = outdent ? MarkdownListEditing.outdent(line.text, previousLines: above)
                                 : MarkdownListEditing.indent(line.text, previousLines: above)
        else { return false }
        let offset = line.caret - line.start
        let indentWidth = line.text.prefix { $0 == " " || $0 == "\t" }.utf16.count
        // A caret in the text keeps its character; one in the indentation stays put.
        let newOffset = offset >= indentWidth ? offset + edit.caretDelta : offset
        let newLength = (edit.text as NSString).length
        replace(NSRange(location: line.start, length: line.end - line.start), with: edit.text,
                caret: line.start + min(max(newOffset, 0), newLength))
        return true
    }

    /// Up to 200 lines above `location` (a line start), nearest last.
    private func precedingLines(before location: Int) -> [String] {
        let text = textView.string as NSString
        let from = max(0, location - 20_000)
        var lines = text.substring(with: NSRange(location: from, length: location - from)).components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }       // the newline that ends the line above
        if from > 0, !lines.isEmpty { lines.removeFirst() }  // a partial line
        return Array(lines.suffix(200))
    }

    /// Up to 500 lines after the line ending at `lineEnd`, with the end offset of each.
    private func followingLines(after lineEnd: Int) -> (lines: [String], ends: [Int]) {
        let text = textView.string as NSString
        var lines: [String] = [], ends: [Int] = []
        var start = 0, end = 0, contentsEnd = 0
        text.getLineStart(nil, end: &end, contentsEnd: nil, for: NSRange(location: lineEnd, length: 0))
        var location = end
        while location < text.length, lines.count < 500 {
            text.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: location, length: 0))
            lines.append(text.substring(with: NSRange(location: start, length: contentsEnd - start)))
            ends.append(contentsEnd)
            location = end
        }
        return (lines, ends)
    }

    /// One undoable edit that leaves the caret at `caret`.
    private func replace(_ range: NSRange, with string: String, caret: Int) {
        textView.breakUndoCoalescing()
        guard textView.shouldChangeText(in: range, replacementString: string) else { return }
        textView.textStorage?.replaceCharacters(in: range, with: string)
        textView.didChangeText()
        textView.breakUndoCoalescing()
        textView.setSelectedRange(NSRange(location: caret, length: 0))
        textView.scrollRangeToVisible(NSRange(location: caret, length: 0))
    }

    // MARK: Following links

    func openLink(at index: Int) -> Bool {
        guard let session, let registry else { return false }
        let text = textView.string as NSString
        // A footnote reference and its note lead to each other.
        if let counterpart = MarkdownFootnotes.counterpart(at: index, in: text) {
            textView.setSelectedRange(counterpart)
            textView.scrollRangeToVisible(counterpart)
            textView.showFindIndicator(for: counterpart)
            return true
        }
        if let destination = MarkdownLinks.destination(at: index, in: text),
           let target = MarkdownLinks.target(of: destination, from: session.url) {
            registry.onOpenLink?(session, target)
            return true
        }
        let lineStart = text.lineRange(for: NSRange(location: min(index, text.length), length: 0)).location
        if let key = Citations.key(at: index, in: text), !highlighter.isInsideFencedCode(lineStart: lineStart) {
            registry.onOpenCitation?(session, key)
            return true
        }
        return false
    }

    /// The link at the caret, or the one just before it (the caret right after `)`).
    func openLinkAtCaret() -> Bool {
        let caret = textView.selectedRange().location
        return openLink(at: caret) || (caret > 0 && openLink(at: caret - 1))
    }

    // MARK: Inline formatting

    /// Makes the command's edit (nil: nothing to do, false is returned) as one undo step.
    func format(_ command: (NSString, NSRange) -> MarkdownFormatting.Edit?) -> Bool {
        guard !textView.hasMarkedText(), let edit = command(textView.string as NSString, textView.selectedRange()) else { return false }
        return textView.apply(edit)
    }

    /// Pasting a URL over selected text links the text, except in fenced code.
    private func linkForPaste(_ pasted: String) -> MarkdownFormatting.Edit? {
        let selection = textView.selectedRange()
        guard selection.length > 0, !textView.hasMarkedText() else { return nil }
        let text = textView.string as NSString
        let lineStart = text.lineRange(for: NSRange(location: selection.location, length: 0)).location
        guard !highlighter.isInsideFencedCode(lineStart: lineStart) else { return nil }
        return MarkdownFormatting.pasteLink(pasted, in: text, selection: selection)
    }

    // MARK: Attachments

    /// Attachment names handed out whose files are still being written.
    private var pendingAttachments: Set<URL> = []

    /// Links for dropped or pasted files, relative to the document. Images from outside the
    /// workspace folders are copied into `images/` next to the document, so the document keeps
    /// working when the Desktop is cleaned up.
    private func markdown(forFiles urls: [URL]) -> String? {
        guard let session else { return nil }
        let folder = session.url.deletingLastPathComponent()
        let roots = registry?.workspaceRoots() ?? []
        let links = urls.map { url -> String in
            guard MarkdownLinks.isImage(url), !roots.contains(where: { WorkspaceModel.isInside(url, $0) }) else {
                return MarkdownLinks.link(to: url, from: folder)
            }
            let copy = reserveAttachment(named: url.lastPathComponent, in: folder)
            write(copy) { try CoordinatedFileIO.read(url).0 }
            return MarkdownLinks.link(to: copy, from: folder)
        }
        return links.joined(separator: "\n")
    }

    /// Stores pasted image data as `images/image-<date>-<time>.png` next to the document.
    private func storePastedImage(_ data: Data) -> String? {
        guard let session else { return nil }
        let folder = session.url.deletingLastPathComponent()
        let url = reserveAttachment(named: MarkdownLinks.pastedImageName(at: Date()), in: folder)
        write(url) { data }
        return MarkdownLinks.link(to: url, from: folder)
    }

    private func reserveAttachment(named name: String, in documentFolder: URL) -> URL {
        let folder = documentFolder.appendingPathComponent(MarkdownLinks.attachmentFolderName, isDirectory: true)
        let available = FileNaming.availableName(name) { candidate in
            let url = folder.appendingPathComponent(candidate)
            return pendingAttachments.contains(url) || FileManager.default.fileExists(atPath: url.path)
        }
        let url = folder.appendingPathComponent(available)
        pendingAttachments.insert(url)
        return url
    }

    /// Writes off the main actor (coordinated I/O must not block typing). The link is already in
    /// the text; if the write fails, the user is told and can undo it.
    private func write(_ url: URL, data: @escaping @Sendable () throws -> Data) {
        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                Result { try MarkdownLinks.writeAttachment(data(), to: url) }
            }.value
            guard let self else { return }
            self.pendingAttachments.remove(url)
            switch result {
            case .success: self.registry?.onAttachmentWritten?()
            case .failure(let error): self.registry?.onError?("Couldn’t save “\(url.lastPathComponent)”", error)
            }
        }
    }

    // MARK: Tables

    /// Formats the pipe table at the caret (the caret stays in its cell), or every table in the
    /// document when the caret is not in one. One undo step. False when nothing changed.
    func formatTables() -> Bool {
        guard !textView.hasMarkedText() else { return false }
        let string = textView.string
        let text = string as NSString
        let caret = textView.selectedRange().location
        let lines = string.components(separatedBy: "\n")
        let (lineNumber, column) = Self.lineAndColumn(in: text, at: caret)
        let caretLine = lineNumber - 1
        let lineStart = caret - (column - 1)

        if !highlighter.isInsideFencedCode(lineStart: lineStart),
           let range = MarkdownTables.tableRange(containing: caretLine, in: lines),
           let formatted = MarkdownTables.format(Array(lines[range])) {
            let old = Array(lines[range])
            guard formatted != old else { return false }
            let tableStart = lines[..<range.lowerBound].reduce(0) { $0 + ($1 as NSString).length + 1 }
            let tableLength = (old.joined(separator: "\n") as NSString).length
            // Keep the caret in the same cell, at the same offset into its text.
            let oldCells = MarkdownTables.cellRanges(lines[caretLine])
            let newLine = formatted[caretLine - range.lowerBound]
            let newCells = MarkdownTables.cellRanges(newLine)
            var newColumn = column - 1
            if let cell = Self.nearestCell(oldCells, to: column - 1), cell < newCells.count {
                let offset = min(max(column - 1 - oldCells[cell].location, 0), oldCells[cell].length)
                newColumn = newCells[cell].location + min(offset, newCells[cell].length)
            }
            let newLineStart = tableStart + formatted[..<(caretLine - range.lowerBound)].reduce(0) { $0 + ($1 as NSString).length + 1 }
            replace(NSRange(location: tableStart, length: tableLength), with: formatted.joined(separator: "\n"),
                    caret: newLineStart + min(newColumn, (newLine as NSString).length))
            return true
        }

        guard let all = MarkdownTables.formatAll(string) else { return false }
        // Replace only the span that changed; formatting keeps the line count, so the caret keeps
        // its line and column.
        let new = all as NSString
        var prefix = 0
        while prefix < text.length, prefix < new.length, text.character(at: prefix) == new.character(at: prefix) { prefix += 1 }
        var suffix = 0
        while suffix < text.length - prefix, suffix < new.length - prefix,
              text.character(at: text.length - 1 - suffix) == new.character(at: new.length - 1 - suffix) { suffix += 1 }
        let changed = new.substring(with: NSRange(location: prefix, length: new.length - prefix - suffix))
        let newLines = all.components(separatedBy: "\n")
        let newLineStart = newLines[..<caretLine].reduce(0) { $0 + ($1 as NSString).length + 1 }
        replace(NSRange(location: prefix, length: text.length - prefix - suffix), with: changed,
                caret: newLineStart + min(column - 1, (newLines[caretLine] as NSString).length))
        return true
    }

    /// The cell whose text is closest to `column` (UTF-16 offset into the row).
    private static func nearestCell(_ cells: [NSRange], to column: Int) -> Int? {
        cells.indices.min { a, b in distance(cells[a], column) < distance(cells[b], column) }
    }

    private static func distance(_ range: NSRange, _ column: Int) -> Int {
        column < range.location ? range.location - column : max(0, column - NSMaxRange(range))
    }

    // MARK: Navigation

    /// Moves the caret to `line` (1-based), `column` UTF-16 units into it (1-based), selecting
    /// `length` units, and scrolls it into view.
    func reveal(line: Int, column: Int = 1, length: Int = 0) {
        let text = textView.string as NSString
        var current = 1, location = 0
        while current < line, location < text.length {
            let r = text.range(of: "\n", options: .literal, range: NSRange(location: location, length: text.length - location))
            guard r.location != NSNotFound else { break }
            location = r.location + 1
            current += 1
        }
        let lineEnd = text.range(of: "\n", options: .literal, range: NSRange(location: location, length: text.length - location))
        let lineLength = (lineEnd.location == NSNotFound ? text.length : lineEnd.location) - location
        let offset = min(max(column - 1, 0), lineLength)
        let target = NSRange(location: location + offset, length: min(max(length, 0), lineLength - offset))
        textView.setSelectedRange(target)
        textView.scrollRangeToVisible(target)
        if target.length > 0 { textView.showFindIndicator(for: target) }
        textView.window?.makeFirstResponder(textView)
    }

    private func reportTopLine() {
        let visible = scrollView.contentView.bounds
        let point = NSPoint(x: textView.textContainerInset.width + 2, y: visible.minY + textView.textContainerInset.height)
        let index = textView.characterIndexForInsertion(at: point)
        let (line, _) = Self.lineAndColumn(in: textView.string as NSString, at: index)
        guard line != lastReportedTopLine, let session else { return }
        lastReportedTopLine = line
        registry?.onTopLineChange?(session, line)
    }

    static func lineAndColumn(in text: NSString, at index: Int) -> (Int, Int) {
        let index = min(max(index, 0), text.length)
        var line = 1, lineStart = 0, location = 0
        while location < index {
            let r = text.range(of: "\n", options: .literal, range: NSRange(location: location, length: index - location))
            guard r.location != NSNotFound else { break }
            line += 1
            lineStart = r.location + 1
            location = lineStart
        }
        return (line, index - lineStart + 1)
    }
}

extension SessionEditor {
    enum ReplaceOutcome: Equatable {
        /// Done; the 1-based line where the replaced text started.
        case replaced(line: Int)
        case notFound
        /// The text occurs more than once (overlapping occurrences count).
        case ambiguous
        /// The editor did not take the change (a read-only document).
        case refused
    }

    /// Replaces the one occurrence of `old` (exactly, character for character) with `new`, as one
    /// undoable edit named `actionName`: an agent's `edit` from a terminal. The user's selection
    /// stays where it was; nothing is saved.
    func replaceOnce(_ old: String, with new: String, actionName: String) -> ReplaceOutcome {
        let text = textView.string as NSString
        // Linear time: NSString's literal search is quadratic on repetitive text (LiteralSearch).
        let matches = LiteralSearch.occurrences(of: old, in: text, limit: 2)
        guard let first = matches.first else { return .notFound }
        if matches.count > 1 { return .ambiguous }  // overlapping occurrences count too
        let found = NSRange(location: first, length: (old as NSString).length)
        let line = text.substring(to: found.location).utf16.reduce(1) { $1 == 10 ? $0 + 1 : $0 }

        let selection = textView.selectedRange()
        textView.breakUndoCoalescing()
        guard textView.shouldChangeText(in: found, replacementString: new) else { return .refused }
        textView.textStorage?.replaceCharacters(in: found, with: new)
        textView.didChangeText()
        textView.breakUndoCoalescing()
        textView.undoManager?.setActionName(actionName)

        let inserted = (new as NSString).length
        let kept: NSRange = if NSMaxRange(selection) <= found.location {
            selection
        } else if selection.location >= NSMaxRange(found) {
            NSRange(location: selection.location + inserted - found.length, length: selection.length)
        } else {
            NSRange(location: found.location + inserted, length: 0)
        }
        textView.setSelectedRange(kept)
        return .replaced(line: line)
    }
}
