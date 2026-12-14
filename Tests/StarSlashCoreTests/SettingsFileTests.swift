import Foundation
import Testing
@testable import StarSlashCore

@Suite struct SettingsFileTests {
    private func decode(_ json: String) throws -> (file: SettingsFile, issues: [SettingsIssue], lenient: Bool) {
        try SettingsFile.decode(Data(json.utf8))
    }

    @Test func theCatalogHasEachKeyOnceAndValidDefaults() {
        let keys = SettingsCatalog.all.map(\.key)
        #expect(Set(keys).count == keys.count)
        for definition in SettingsCatalog.all {
            #expect(definition.accept(definition.defaultValue)?.value == definition.defaultValue, "\(definition.key)")
            #expect(definition.key.contains("."))
        }
    }

    @Test func readsValuesAndFallsBackToDefaults() throws {
        let (file, issues, lenient) = try decode("""
        {"editor.fontSize": 18, "terminal.cursorBlink": false, "terminal.theme": "Dracula"}
        """)
        #expect(issues.isEmpty)
        #expect(!lenient)
        #expect(file["editor.fontSize"] == .number(18))
        #expect(file["terminal.cursorBlink"] == .bool(false))
        #expect(file["terminal.theme"] == .text("Dracula"))
        // Not in the file: the default.
        #expect(file["editor.lineWidth"] == .number(760))
        #expect(file["appearance.look"] == .text("obsidianite"))
        #expect(file["no.such.key"] == nil)
    }

    @Test func aRetiredSettingIsDroppedWithoutAWord() throws {
        var (file, issues, _) = try decode("""
        {"editor.liveMode": true, "editor.fontSize": 18}
        """)
        #expect(issues.isEmpty)
        #expect(file["editor.liveMode"] == nil)
        file.set(.number(20), for: "editor.fontSize")
        let rewritten = try JSONSerialization.jsonObject(with: file.encoded()) as? [String: Any]
        #expect(rewritten?.keys.sorted() == ["editor.fontSize"])
    }

    @Test func retiredSettingsAreNotInTheCatalog() {
        for key in SettingsCatalog.retired { #expect(SettingsCatalog.definition(key) == nil, "\(key)") }
    }

    @Test func badEntriesAreListedAndKept() throws {
        let (file, issues, _) = try decode("""
        {
          "editor.fontSize": 99,
          "editor.spellChecking": 1,
          "terminal.cursorStyle": "beam",
          "editor.wordWrap": "on",
          "editor.rulers": [80, 100.5],
          "editor.tabSize": 0.9,
          "appearance.zoom": true
        }
        """)
        #expect(issues.map(\.key) == ["appearance.zoom", "editor.fontSize", "editor.rulers", "editor.spellChecking",
                                     "editor.tabSize", "editor.wordWrap", "terminal.cursorStyle"])
        // Out of range: brought into range.
        #expect(file["editor.fontSize"] == .number(32))
        #expect(issues[1].problem.contains("10–32"))
        // A number is not a bool, a bool not a number: the defaults apply.
        #expect(file["editor.spellChecking"] == .bool(true))
        #expect(file["appearance.zoom"] == .number(1))
        #expect(file["terminal.cursorStyle"] == .text("bar"))
        #expect(issues[6].problem.contains("\"block\", \"bar\" or \"underline\""))

        // Rewriting keeps what it could not use, so nothing the user wrote is lost…
        let rewritten = try JSONSerialization.jsonObject(with: file.encoded()) as? [String: Any]
        #expect(rewritten?["editor.wordWrap"] as? String == "on")
        #expect(rewritten?["terminal.cursorStyle"] as? String == "beam")
        #expect(rewritten?["editor.fontSize"] as? Int == 32)
        let text = String(decoding: try file.encoded(), as: UTF8.self)
        #expect(text.contains("  \"editor.rulers\": [80,100.5],\n"))
        #expect(text.contains("  \"editor.tabSize\": 0.9,\n"))
        #expect(text.contains("  \"appearance.zoom\": true,\n"))
        // …until the setting is changed.
        var changed = file
        let accepted = changed.set(.text("block"), for: "terminal.cursorStyle")
        #expect(accepted)
        let after = try JSONSerialization.jsonObject(with: changed.encoded()) as? [String: Any]
        #expect(after?["terminal.cursorStyle"] as? String == "block")
    }

    @Test func onlyChangesAreWritten() throws {
        var file = SettingsFile()
        #expect(String(decoding: try file.encoded(), as: UTF8.self) == "{\n}\n")
        let results = [
            file.set(.number(18), for: "editor.fontSize"),
            file.set(.bool(true), for: "editor.autosave"),  // the default: not written
            file.set(.text("big"), for: "editor.fontSize"),  // refused
            file.set(.bool(true), for: "no.such.key"),
        ]
        #expect(results == [true, true, false, false])
        let text = String(decoding: try file.encoded(), as: UTF8.self)
        #expect(text == "{\n  \"editor.fontSize\": 18\n}\n")
        #expect(file.values == ["editor.fontSize": .number(18)])

        // Back to the default: gone from the file.
        file.set(.number(16), for: "editor.fontSize")
        #expect(file.values.isEmpty)

        // Round trip, with a fraction kept as one, and text escaped.
        file.set(.number(0.9), for: "appearance.zoom")
        file.set(.text("native"), for: "appearance.look")
        file.set(.text("Fira \"Code\" / Nerd"), for: "terminal.fontFamily")
        #expect(String(decoding: try file.encoded(), as: UTF8.self) == """
        {
          "appearance.look": "native",
          "appearance.zoom": 0.9,
          "terminal.fontFamily": "Fira \\"Code\\" / Nerd"
        }

        """)
        let again = try SettingsFile.decode(file.encoded())
        #expect(again.file == file)
        #expect(again.issues.isEmpty)
    }

    @Test func commentsAreReadButMarkTheFileReadOnly() throws {
        let (file, issues, lenient) = try decode("""
        {
          // bigger text for the projector
          "editor.fontSize": 22,
        }
        """)
        #expect(lenient)
        #expect(issues.isEmpty)
        #expect(file["editor.fontSize"] == .number(22))
    }

    @Test func unreadableFilesThrow() {
        #expect(throws: (any Error).self) { try decode("{\"editor.fontSize\": ") }
        #expect(throws: (any Error).self) { try decode("[1, 2]") }
        #expect(throws: (any Error).self) { try decode("") }
    }

    @Test func valuesTravelAsJSONHasThem() throws {
        let values: [String: SettingValue] = ["a": .bool(true), "b": .number(18), "c": .number(0.9), "d": .text("bar"), "e": .text("")]
        let data = try JSONEncoder().encode(values)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["a"] as? Bool == true && object["b"] as? Int == 18 && object["d"] as? String == "bar")
        #expect(try JSONDecoder().decode([String: SettingValue].self, from: data) == values)
        // true is not 1, and "18" stays text.
        let mixed = try JSONDecoder().decode([String: SettingValue].self, from: Data(#"{"x": 1, "y": "18", "z": false}"#.utf8))
        #expect(mixed == ["x": .number(1), "y": .text("18"), "z": .bool(false)])
    }

    @Test func changesAreCheckedAllTogether() {
        let fine = SettingsChange.check(["editor.fontSize": .number(40), "editor.lineNumbers": .bool(true)])
        #expect(fine.problems.isEmpty)
        #expect(fine.values == ["editor.fontSize": .number(32), "editor.lineNumbers": .bool(true)])
        #expect(fine.notes == ["editor.fontSize takes 10–32; 32 is used"])

        let bad = SettingsChange.check(["editor.fontSize": .text("big"), "terminal.cursorStyle": .text("beam"),
                                        "trust.repositories": .bool(true), "editor.autosave": .bool(false)])
        #expect(bad.problems == [
            "editor.fontSize takes 10–32, not \"big\"",
            "terminal.cursorStyle takes \"block\", \"bar\" or \"underline\", not \"beam\"",
            "trust.repositories is not a setting (get_settings lists them)",
        ])
        #expect(SettingsChange.check(["appearance.zoom": .number(.infinity)]).problems.count == 1)
    }
}
