#if DEBUG
import AppKit
import StarSlashCore

/// Debug builds only: `STARSLASH_DEBUG_KEYS=/path/script.txt` presses keys in the active
/// document's editor and writes the text and selection after each step to
/// `STARSLASH_DEBUG_KEYS_OUT`, an end-to-end check of the editor's keys (Settings ▸ Keyboard,
/// `EditorAction`). With `STARSLASH_KEYBINDINGS_FOLDER` the app reads a test keybindings file
/// instead of the user's. `STARSLASH_DEBUG_KEYS_AT=seconds` delays the first step (default 2.5).
///
/// One step per line: `<line>:<column|end> <chord>` puts the caret there (1-based) and presses the
/// chord, written as in the keybindings file (`return`, `shift+tab`, `ctrl+opt+up`, `cmd+/`);
/// `undo` undoes once; `save` saves the document (end a script with it, or quitting asks about
/// the unsaved text and keeps a recovery copy); `wait <seconds>` pauses; `click <line>:<column>`
/// clicks the character there (a live-mode check box, say). Blank lines and `#` comments are
/// skipped.
/// Character keys use US key codes.
///
/// The synthesized event takes the path a real one does: NSApplication.sendEvent when the window
/// is key (menu key equivalents first, then the text view's keyDown, the input method and the
/// text commands); when another app is active, the same order by hand (the window's and the main
/// menu's key equivalents, then the text view's keyDown). The log names the path taken.
@MainActor
enum DebugKeyScript {
    static func runIfRequested() {
        let environment = ProcessInfo.processInfo.environment
        guard let script = environment["STARSLASH_DEBUG_KEYS"], !script.isEmpty,
              let output = environment["STARSLASH_DEBUG_KEYS_OUT"], !output.isEmpty else { return }
        let start = Double(environment["STARSLASH_DEBUG_KEYS_AT"] ?? "") ?? 2.5
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(start))
            let log = await run(script: URL(fileURLWithPath: script))
            try? log.write(to: URL(fileURLWithPath: output), atomically: true, encoding: .utf8)
        }
    }

    private static func run(script: URL) async -> String {
        guard let steps = try? String(contentsOf: script, encoding: .utf8) else { return "cannot read \(script.path)\n" }
        let model = WorkspaceModel.shared
        guard let session = model.activeSession else { return "no active document\n" }
        let textView = model.editors.editor(for: session).textView
        guard let window = textView.window else { return "the editor is not in a window\n" }
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(textView)
        var log = "keybindings: \(model.keys.fileURL.path)\n"
        log += "issues: \(model.keys.issues.map(\.description))\n"
        log += "=== start\n\(textView.string)\n"
        for raw in steps.components(separatedBy: "\n") {
            let step = raw.trimmingCharacters(in: .whitespaces)
            guard !step.isEmpty, !step.hasPrefix("#") else { continue }
            var path = ""
            if step == "undo" {
                textView.undoManager?.undo()
                path = "undo"
            } else if step.hasPrefix("wait "), let seconds = Double(step.dropFirst(5)) {
                // Time for something else to look at the editor (a terminal's `starslash mcp`).
                try? await Task.sleep(for: .seconds(seconds))
                path = "waited"
            } else if step.hasPrefix("click "),
                      let target = location(String(step.dropFirst(6)), in: textView.string as NSString) {
                path = click(at: target, window: window, textView: textView)
            } else if step == "save" {
                // So that quitting afterwards neither asks nor keeps a recovery copy.
                // As ⌘S does: reported to the model (a saved settings.json applies).
                let result = await session.save()
                model.report(save: result, for: session)
                path = "save: \(result)"
            } else {
                let parts = step.split(separator: " ", maxSplits: 1).map(String.init)
                guard parts.count == 2, let caret = location(parts[0], in: textView.string as NSString),
                      let chord = KeyChord(parts[1]), let down = event(chord, .keyDown, window),
                      let up = event(chord, .keyUp, window) else {
                    log += "=== \(step): not a step\n"
                    continue
                }
                textView.setSelectedRange(NSRange(location: caret, length: 0))
                path = press(down, up, window: window, textView: textView)
            }
            try? await Task.sleep(for: .milliseconds(200))
            let selection = textView.selectedRange()
            // What the document knows: its revision moves with each edit it heard of.
            log += "=== \(step)  [\(path); selection \(selection.location),\(selection.length); revision \(session.revision), edited \(session.isDirty)]\n\(textView.string)\n"
        }
        log += "=== end\n"
        return log
    }

    private static func press(_ down: NSEvent, _ up: NSEvent, window: NSWindow, textView: NSTextView) -> String {
        if NSApp.keyWindow === window, window.firstResponder === textView {
            NSApp.sendEvent(down)
            NSApp.sendEvent(up)
            return "NSApp.sendEvent"
        }
        if window.performKeyEquivalent(with: down) { return "window key equivalent" }
        if NSApp.mainMenu?.performKeyEquivalent(with: down) == true {
            let item = menuItem(matching: down, in: NSApp.mainMenu)
            return "main menu: \(item.map { "\($0.title), enabled \($0.isEnabled)" } ?? "?")"
        }
        textView.keyDown(with: down)
        return "keyDown (window not key)"
    }

    /// A single click in the middle of the character at `location`, as the window would deliver it:
    /// the mouse-up is queued first, so the text view's own tracking ends.
    private static func click(at location: Int, window: NSWindow, textView: NSTextView) -> String {
        let length = min(1, (textView.string as NSString).length - location)
        let screen = textView.firstRect(forCharacterRange: NSRange(location: location, length: length), actualRange: nil)
        let rect = window.convertFromScreen(screen)
        let point = NSPoint(x: rect.midX, y: rect.midY)
        func mouse(_ type: NSEvent.EventType) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        }
        guard let down = mouse(.leftMouseDown), let up = mouse(.leftMouseUp) else { return "no mouse event" }
        window.postEvent(up, atStart: false)
        textView.mouseDown(with: down)
        return "click at \(Int(point.x)),\(Int(point.y))"
    }

    private static func menuItem(matching event: NSEvent, in menu: NSMenu?) -> NSMenuItem? {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        for item in menu?.items ?? [] {
            if item.keyEquivalent == event.charactersIgnoringModifiers, item.keyEquivalentModifierMask == flags { return item }
            if let found = menuItem(matching: event, in: item.submenu) { return found }
        }
        return nil
    }

    /// `line:column` or `line:end`, 1-based, clamped to the line.
    private static func location(_ text: String, in string: NSString) -> Int? {
        let parts = text.split(separator: ":").map(String.init)
        guard parts.count == 2, let line = Int(parts[0]), line >= 1 else { return nil }
        var start = 0
        for _ in 1..<line where start < string.length {
            start = NSMaxRange(string.lineRange(for: NSRange(location: start, length: 0)))
        }
        var contentsEnd = 0
        string.getLineStart(nil, end: nil, contentsEnd: &contentsEnd, for: NSRange(location: start, length: 0))
        if parts[1] == "end" { return contentsEnd }
        guard let column = Int(parts[1]), column >= 1 else { return nil }
        return min(start + column - 1, contentsEnd)
    }

    private static func event(_ chord: KeyChord, _ type: NSEvent.EventType, _ window: NSWindow) -> NSEvent? {
        var flags: NSEvent.ModifierFlags = []
        if chord.modifiers.contains(.command) { flags.insert(.command) }
        if chord.modifiers.contains(.shift) { flags.insert(.shift) }
        if chord.modifiers.contains(.option) { flags.insert(.option) }
        if chord.modifiers.contains(.control) { flags.insert(.control) }
        let keyCode: UInt16
        var characters: String
        switch chord.key {
        case .up: keyCode = 126; characters = "\u{F700}"; flags.formUnion([.numericPad, .function])
        case .down: keyCode = 125; characters = "\u{F701}"; flags.formUnion([.numericPad, .function])
        case .left: keyCode = 123; characters = "\u{F702}"; flags.formUnion([.numericPad, .function])
        case .right: keyCode = 124; characters = "\u{F703}"; flags.formUnion([.numericPad, .function])
        case .return: keyCode = 36; characters = "\r"
        case .tab: keyCode = 48; characters = chord.modifiers.contains(.shift) ? "\u{19}" : "\t"
        case .escape: keyCode = 53; characters = "\u{1B}"
        case .delete: keyCode = 51; characters = "\u{7F}"
        case .space: keyCode = 49; characters = " "
        case .home: keyCode = 115; characters = "\u{F729}"; flags.insert(.function)
        case .end: keyCode = 119; characters = "\u{F72B}"; flags.insert(.function)
        case .pageUp: keyCode = 116; characters = "\u{F72C}"; flags.insert(.function)
        case .pageDown: keyCode = 121; characters = "\u{F72D}"; flags.insert(.function)
        case .function(let number):
            let codes: [UInt16] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80, 90]
            guard (1...20).contains(number), let scalar = UnicodeScalar(0xF704 + number - 1) else { return nil }
            keyCode = codes[number - 1]
            characters = String(Character(scalar))
            flags.insert(.function)
        case .character(let character):
            guard let code = usKeyCodes[character] else { return nil }
            keyCode = code
            characters = chord.modifiers.contains(.shift) ? character.uppercased() : String(character)
        }
        return NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags,
                                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                context: nil, characters: characters, charactersIgnoringModifiers: characters,
                                isARepeat: false, keyCode: keyCode)
    }

    private static let usKeyCodes: [Character: UInt16] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12,
        "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23,
        "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34,
        "p": 35, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46,
        ".": 47, "`": 50,
    ]
}
#endif
