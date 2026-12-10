import Foundation
import Testing
@testable import StarSlashCore

@Suite struct KeyBindingsTests {
    @Test func parsesAndWritesChords() throws {
        let cases: [(String, String, String)] = [
            ("cmd+shift+x", "shift+cmd+x", "⇧⌘X"),
            ("Shift+Cmd+X", "shift+cmd+x", "⇧⌘X"),
            ("ctrl+tab", "ctrl+tab", "⌃⇥"),
            ("control+shift+tab", "ctrl+shift+tab", "⌃⇧⇥"),
            ("f8", "f8", "F8"),
            ("shift+F8", "shift+f8", "⇧F8"),
            ("cmd+plus", "cmd+plus", "⌘+"),
            ("cmd+minus", "cmd+minus", "⌘−"),
            ("ctrl+`", "ctrl+`", "⌃`"),
            ("alt+cmd+1", "opt+cmd+1", "⌥⌘1"),
            ("cmd+ctrl+up", "ctrl+cmd+up", "⌃⌘↑"),
            ("⌘+/", "cmd+/", "⌘/"),
            ("opt+shift+cmd+c", "opt+shift+cmd+c", "⌥⇧⌘C"),
        ]
        for (input, file, symbols) in cases {
            let chord = try #require(KeyChord(input), "\(input)")
            #expect(chord.description == file, "\(input)")
            #expect(chord.symbols == symbols, "\(input)")
            #expect(KeyChord(chord.description) == chord, "round trip \(input)")
        }
    }

    @Test func zoomKeysArePressedWithOrWithoutShift() throws {
        let zoomIn = KeyChord("+", .command), zoomOut = KeyChord("-", .command), actual = KeyChord("0", .command)
        // A key press names the unshifted character: the + key is `=`, with Shift or without.
        #expect(zoomIn.isPressed(by: KeyChord("=", [.command, .shift])))
        #expect(zoomIn.isPressed(by: KeyChord("=", .command)))
        #expect(zoomIn.isPressed(by: KeyChord("+", .command)))
        #expect(!zoomIn.isPressed(by: KeyChord("=", [.command, .option])))
        #expect(!zoomIn.isPressed(by: KeyChord("-", .command)))
        #expect(zoomOut.isPressed(by: KeyChord("-", [.command, .shift])) && zoomOut.isPressed(by: KeyChord("_", .command)))
        #expect(actual.isPressed(by: KeyChord("0", .command)))
        #expect(!actual.isPressed(by: KeyChord("0", [.command, .shift])))
        // A rebound command answers to its new key only.
        let rebound = try #require(KeyChord("opt+cmd+i"))
        #expect(rebound.isPressed(by: KeyChord("i", [.command, .option])))
        #expect(!rebound.isPressed(by: KeyChord("=", .command)))
    }

    @Test func rejectsWhatIsNotAKey() {
        for text in ["", "cmd+", "cmd++", "hyper+x", "cmd+cmd+x", "cmd+xy", "f21", "f0", "cmd+ ", "+"] {
            #expect(KeyChord(text) == nil, "\(text)")
        }
    }

    @Test func usableShortcutsNeedAModifierOrAFunctionKey() {
        #expect(KeyChord("cmd+s")!.isUsableAsShortcut)
        #expect(KeyChord("ctrl+g")!.isUsableAsShortcut)
        #expect(KeyChord("f8")!.isUsableAsShortcut)
        #expect(!KeyChord("x")!.isUsableAsShortcut)
        #expect(!KeyChord("shift+x")!.isUsableAsShortcut)
    }

    @Test func catalogMatchesTheFormerFixedShortcutsAndHasNoClashes() {
        let ids = KeyCommand.catalog.map(\.id)
        #expect(Set(ids).count == ids.count, "IDs are unique")
        #expect(KeyBindings().conflicts.isEmpty)
        func chord(_ id: String) -> String? { KeyBindings().chord(for: id)?.symbols }
        #expect(chord("file.save") == "⌘S")
        #expect(chord("go.file") == "⌘P")
        #expect(chord("go.previousTab") == "⌃⇧⇥")
        #expect(chord("go.nextProblem") == "F8")
        #expect(chord("format.bold") == "⇧⌘B")
        #expect(chord("format.heading6") == "⌥⌘6")
        #expect(chord("view.layout4") == "⌘4")
        #expect(chord("view.terminal") == "⌃`")
        #expect(chord("view.splitEditor") == "⌘\\" && chord("view.splitTerminal") == "⇧⌘\\")
        #expect(KeyChord("cmd+\\")?.description == "cmd+\\")
        #expect(chord("format.strikethrough") == nil)
        // No default takes a key macOS or the standard menus use.
        for command in KeyCommand.catalog {
            if let chord = command.defaultChord {
                #expect(KeyBindings.reservedUse(of: chord) == nil, "\(command.id)")
            }
        }
    }

    @Test func overridesResetsAndConflicts() {
        var bindings = KeyBindings()
        bindings.set(KeyChord("cmd+e"), for: "format.strikethrough")
        bindings.set(nil, for: "view.sidebar")
        #expect(bindings.chord(for: "format.strikethrough") == KeyChord("cmd+e"))
        #expect(bindings.chord(for: "view.sidebar") == nil)
        #expect(bindings.isCustomized("view.sidebar"))
        #expect(!bindings.isCustomized("file.save"))

        // Setting the default again removes the override.
        bindings.set(KeyChord("cmd+b"), for: "view.sidebar")
        #expect(bindings.overrides["view.sidebar"] == nil)

        bindings.set(KeyChord("cmd+s"), for: "format.italic")
        #expect(bindings.conflicts[KeyChord("cmd+s")!] == ["file.save", "format.italic"])
        #expect(KeyBindings.reservedUse(of: KeyChord("cmd+q")!) == "Quit")
        #expect(KeyBindings.reservedUse(of: KeyChord("shift+cmd+w")!) == "Close Window")
    }

    @Test func fileRoundTripKeepsUnknownCommandsAndReportsBadEntries() throws {
        let text = """
        {"version": 1, "bindings": {
          "file.save": "cmd+alt+s", "view.sidebar": "none", "some.future.command": "ctrl+k",
          "format.bold": "cmd+banana", "format.italic": 42 }}
        """
        let (bindings, issues) = try KeyBindings.decode(Data(text.utf8))
        #expect(bindings.chord(for: "file.save") == KeyChord("opt+cmd+s"))
        #expect(bindings.chord(for: "view.sidebar") == nil)
        #expect(bindings.overrides["some.future.command"] == .some(KeyChord("ctrl+k")))
        #expect(bindings.chord(for: "format.bold") == KeyChord("shift+cmd+b"), "bad entry keeps the default")
        #expect(issues.map(\.command) == ["format.bold", "format.italic"])

        let written = try bindings.encoded()
        let (again, againIssues) = try KeyBindings.decode(written)
        #expect(again == bindings)
        #expect(againIssues.isEmpty)
        let json = String(decoding: written, as: UTF8.self)
        #expect(json.contains("\"view.sidebar\" : \"none\""))
        #expect(json.contains("\"version\" : 1"))
    }

    // MARK: Editor keys

    @Test func editorKeysAreInTheCatalogWithTheirFormerKeys() throws {
        let editor = KeyCommand.catalog.filter { $0.category == .editor }
        #expect(editor.map(\.id) == EditorAction.allCases.map(\.rawValue), "every editor command has an action and back")
        #expect(KeyCommand.catalog.filter { $0.category != .editor }.allSatisfy { $0.editorAction == nil })
        func chord(_ action: EditorAction) -> String? { KeyBindings().chord(for: action.rawValue)?.description }
        #expect(chord(.moveLinesUp) == "opt+up")
        #expect(chord(.moveLinesDown) == "opt+down")
        #expect(chord(.continueList) == "return")
        #expect(chord(.nestListItem) == "tab")
        #expect(chord(.nextTableCell) == "tab")
        #expect(chord(.unnestListItem) == "shift+tab")
        #expect(chord(.previousTableCell) == "shift+tab")
        #expect(KeyBindings().chord(for: EditorAction.unnestListItem.rawValue)?.symbols == "⇧⇥")
        #expect(KeyBindings().chord(for: EditorAction.continueList.rawValue)?.symbols == "↩")
    }

    @Test func keyPressesFindTheEditorActionsInPlaceOrder() throws {
        let defaults = KeyBindings()
        // Tab in a table moves between cells before it nests a list item.
        #expect(defaults.editorActions(for: KeyChord(.tab, [])) == [.nextTableCell, .nestListItem])
        #expect(defaults.editorActions(for: KeyChord(.tab, .shift)) == [.previousTableCell, .unnestListItem])
        #expect(defaults.editorActions(for: KeyChord(.return, [])) == [.continueList])
        #expect(defaults.editorActions(for: KeyChord(.up, .option)) == [.moveLinesUp])
        #expect(defaults.editorActions(for: KeyChord(.down, .option)) == [.moveLinesDown])
        #expect(defaults.editorActions(for: KeyChord(.return, .option)).isEmpty, "⌥Return stays a plain line break")
        #expect(defaults.editorActions(for: try #require(KeyChord("cmd+s"))).isEmpty, "a menu key")
        #expect(defaults.editorActions(for: try #require(KeyChord("x"))).isEmpty)
    }

    @Test func movedAndRemovedEditorKeys() throws {
        var bindings = KeyBindings()
        bindings.set(KeyChord("ctrl+opt+up"), for: EditorAction.moveLinesUp.rawValue)
        bindings.set(nil, for: EditorAction.moveLinesDown.rawValue)
        bindings.set(KeyChord("cmd+return"), for: EditorAction.continueList.rawValue)
        bindings.set(nil, for: EditorAction.nestListItem.rawValue)

        // The old keys are left to the text view; the new chord triggers the action.
        #expect(bindings.editorActions(for: KeyChord(.up, .option)).isEmpty)
        #expect(bindings.editorActions(for: try #require(KeyChord("ctrl+opt+up"))) == [.moveLinesUp])
        #expect(bindings.editorActions(for: KeyChord(.down, .option)).isEmpty)
        #expect(bindings.editorActions(for: KeyChord(.return, [])).isEmpty, "Return types a plain line break")
        #expect(bindings.editorActions(for: try #require(KeyChord("cmd+return"))) == [.continueList])
        #expect(bindings.editorActions(for: KeyChord(.tab, [])) == [.nextTableCell], "Tab still moves in tables")
        #expect(bindings.isCustomized(EditorAction.nestListItem.rawValue))
        #expect(bindings.conflicts.isEmpty)

        // Reset: setting the default again removes the override.
        bindings.set(KeyChord(.return, []), for: EditorAction.continueList.rawValue)
        #expect(bindings.overrides[EditorAction.continueList.rawValue] == nil)
        #expect(bindings.editorActions(for: KeyChord(.return, [])) == [.continueList])

        // The file keeps "none" for a key that was turned off.
        let written = try bindings.encoded()
        let (again, issues) = try KeyBindings.decode(written)
        #expect(again == bindings)
        #expect(issues.isEmpty)
        #expect(String(decoding: written, as: UTF8.self).contains("\"editor.nestListItem\" : \"none\""))
    }

    @Test func aMenuCommandOnTheSameChordWinsAndClashes() throws {
        var bindings = KeyBindings()
        // Toggle Task on ⌥↑: the menu item takes the key, the editor never acts on it as well.
        bindings.set(KeyChord(.up, .option), for: "format.toggleTask")
        #expect(bindings.editorActions(for: KeyChord(.up, .option)).isEmpty)
        #expect(bindings.conflicts[KeyChord(.up, .option)] == ["format.toggleTask", EditorAction.moveLinesUp.rawValue])
        #expect(bindings.conflicts(of: EditorAction.moveLinesUp.rawValue) == ["format.toggleTask"])

        // An editor action moved onto a menu's chord does not run either.
        bindings = KeyBindings()
        bindings.set(KeyChord(.function(8), []), for: EditorAction.unnestListItem.rawValue)
        #expect(bindings.editorActions(for: KeyChord(.function(8), [])).isEmpty)
        #expect(bindings.conflicts(of: "go.nextProblem") == [EditorAction.unnestListItem.rawValue])
    }

    @Test func editorActionsForDifferentPlacesShareAKeyOthersClash() throws {
        let tab = KeyChord(.tab, [])
        #expect(KeyBindings().conflicts.isEmpty)
        #expect(KeyBindings().conflicts(of: EditorAction.nestListItem.rawValue).isEmpty)
        #expect(KeyBindings().conflicts(of: EditorAction.nextTableCell.rawValue).isEmpty)

        // Two list actions on one key clash; the table's action on the same key does not.
        var bindings = KeyBindings()
        let optReturn = try #require(KeyChord("opt+return"))
        bindings.set(optReturn, for: EditorAction.continueList.rawValue)
        bindings.set(optReturn, for: EditorAction.nestListItem.rawValue)
        bindings.set(optReturn, for: EditorAction.nextTableCell.rawValue)
        #expect(bindings.conflicts[optReturn] == [EditorAction.continueList.rawValue, EditorAction.nestListItem.rawValue])
        #expect(bindings.conflicts(of: EditorAction.nextTableCell.rawValue).isEmpty)
        #expect(bindings.conflicts(of: EditorAction.continueList.rawValue) == [EditorAction.nestListItem.rawValue])
        #expect(bindings.editorActions(for: optReturn) == [.nextTableCell, .continueList, .nestListItem])
        #expect(bindings.editorActions(for: tab) == [], "both Tab actions moved away")

        // Moving lines applies anywhere, so it shares a key with nothing.
        bindings = KeyBindings()
        bindings.set(KeyChord(.tab, .option), for: EditorAction.moveLinesUp.rawValue)
        bindings.set(KeyChord(.tab, .option), for: EditorAction.nextTableCell.rawValue)
        #expect(bindings.conflicts[KeyChord(.tab, .option)] == [EditorAction.moveLinesUp.rawValue, EditorAction.nextTableCell.rawValue])
    }

    @Test func onlyTheirOwnKeyThatTypesIsAccepted() throws {
        let continueList = try #require(KeyCommand.named(EditorAction.continueList.rawValue))
        let nest = try #require(KeyCommand.named(EditorAction.nestListItem.rawValue))
        let moveUp = try #require(KeyCommand.named(EditorAction.moveLinesUp.rawValue))
        let save = try #require(KeyCommand.named("file.save"))
        #expect(continueList.accepts(KeyChord(.return, [])))
        #expect(continueList.accepts(try #require(KeyChord("cmd+return"))))
        #expect(!continueList.accepts(KeyChord(.tab, [])), "another command's key that types")
        #expect(!continueList.accepts(try #require(KeyChord("shift+return"))))
        #expect(nest.accepts(KeyChord(.tab, [])))
        #expect(!nest.accepts(KeyChord(.tab, .shift)))
        #expect(!moveUp.accepts(KeyChord(.up, [])), "a plain arrow moves the caret")
        #expect(!moveUp.accepts(KeyChord(.space, [])))
        #expect(moveUp.accepts(KeyChord(.function(5), [])))
        #expect(!save.accepts(KeyChord(.return, [])))
        #expect(!save.accepts(try #require(KeyChord("s"))))
    }

    @Test func fileEntriesThatWouldStealTypingAreIgnored() throws {
        let text = """
        {"version": 1, "bindings": {
          "format.bold": "b", "editor.nestListItem": "return", "editor.moveLinesUp": "space",
          "editor.continueList": "none", "editor.nextTableCell": "opt+tab", "editor.unnestListItem": "shift+tab" }}
        """
        let (bindings, issues) = try KeyBindings.decode(Data(text.utf8))
        #expect(issues.map(\.command) == ["editor.moveLinesUp", "editor.nestListItem", "format.bold"])
        #expect(issues.allSatisfy { $0.typesText })
        #expect(issues.first?.description.contains("a key that types") == true)
        #expect(bindings.chord(for: "format.bold") == KeyChord("shift+cmd+b"), "the default applies")
        #expect(bindings.chord(for: EditorAction.nestListItem.rawValue) == KeyChord(.tab, []))
        #expect(bindings.chord(for: EditorAction.continueList.rawValue) == nil)
        #expect(bindings.chord(for: EditorAction.nextTableCell.rawValue) == KeyChord("opt+tab"))
        #expect(bindings.chord(for: EditorAction.unnestListItem.rawValue) == KeyChord(.tab, .shift))
    }

    @Test func keyPressesAsAppKitDescribesThem() throws {
        typealias M = KeyChord.Modifiers
        func chord(_ keyCode: UInt16, _ characters: String?, _ unmodified: String?, _ modifiers: M = []) -> String? {
            KeyChord(keyCode: keyCode, characters: characters, unmodified: unmodified, modifiers: modifiers)?.description
        }
        #expect(chord(126, "\u{F700}", nil, .option) == "opt+up")
        #expect(chord(125, "\u{F701}", nil, [.control, .option]) == "ctrl+opt+down")
        #expect(chord(123, "\u{F702}", nil, [.option, .command]) == "opt+cmd+left")
        #expect(chord(36, "\r", "\r") == "return")
        #expect(chord(36, "\r", "\r", .command) == "cmd+return")
        #expect(chord(76, "\u{3}", "\u{3}") == "return", "keypad Enter")
        #expect(chord(48, "\t", "\t") == "tab")
        #expect(chord(48, "\u{19}", "\t", .shift) == "shift+tab", "backtab")
        #expect(chord(48, "\t", "\t", .control) == "ctrl+tab")
        #expect(chord(51, "\u{7F}", "\u{7F}") == "delete")
        #expect(chord(117, "\u{F728}", nil) == "delete", "forward delete")
        #expect(chord(122, "\u{F704}", nil) == "f1")
        #expect(chord(100, "\u{F70B}", nil, .shift) == "shift+f8")
        #expect(chord(90, "\u{F717}", nil) == "f20")
        #expect(chord(115, "\u{F729}", nil) == "home")
        #expect(chord(53, "\u{1B}", "\u{1B}") == "escape")
        #expect(chord(49, " ", " ", .control) == "ctrl+space")
        #expect(chord(1, "s", "s", .command) == "cmd+s")
        #expect(chord(1, "S", "s", [.shift, .command]) == "shift+cmd+s", "lowercased, ⇧ kept")
        #expect(chord(24, "+", "=", [.shift, .command]) == "shift+cmd+=", "⇧⌘= rather than ⌘+")
        #expect(chord(0, "a", "a", .control) == "ctrl+a")
        #expect(chord(41, "č", "č", .option) == "opt+č", "a Croatian layout's key")
        #expect(chord(114, "\u{F746}", nil) == nil, "Help")
        #expect(chord(33, "", "", .option) == nil, "a dead key on its own")
        #expect(chord(0, nil, nil) == nil)
    }

    @Test func rejectsFilesThatAreNotKeybindings() {
        #expect(throws: (any Error).self) { try KeyBindings.decode(Data("[1, 2]".utf8)) }
        #expect(throws: (any Error).self) { try KeyBindings.decode(Data("not json".utf8)) }
        #expect(throws: (any Error).self) { try KeyBindings.decode(Data("{\"version\": 1}".utf8)) }
    }
}
