import Foundation
import Testing
@testable import StarSlashCore

@Suite struct GhosttyConfigImportTests {
    @Test func takesAppearanceAndSaysWhatItLeftOut() {
        let config = """
        theme = "TokyoNight Night"

        font-size = 18
        font-family = "SF Mono"
        window-height = 50
        working-directory = ~/Desktop
        adjust-cell-height = 15%
        cursor-style = block
        cursor-style-blink = true
        copy-on-select = true
        shell-integration = detect
        scrollback-limit = 100000
        clipboard-read = allow
        clipboard-write = allow
        # font-size = 40
        background-opacity = 1.0
        """
        let result = GhosttyConfigImport.parse(config) { $0 == "TokyoNight Night" }
        #expect(result.theme == "TokyoNight Night")
        #expect(result.fontSize == 18 && result.fontFamily == "SF Mono")
        #expect(result.cellHeightPercent == 15)
        #expect(result.cursorStyle == "block" && result.cursorBlink == true)
        #expect(result.notTaken.count == 5)
        #expect(result.notTaken.contains { $0.hasPrefix("clipboard-read") })
        #expect(result.notTaken.contains { $0.hasPrefix("working-directory") })
        #expect(!result.notTaken.contains { $0.contains("window-height") })
    }

    @Test func handlesVariants() {
        let result = GhosttyConfigImport.parse("""
        theme = light:Builtin Light,dark:Dracula
        font-family = Fira Code
        font-family = Symbols Nerd Font
        adjust-cell-height = 3
        cursor-style = block_hollow
        """) { ["Dracula", "Builtin Light"].contains($0) }
        #expect(result.theme == "Dracula")
        #expect(result.fontFamily == "Fira Code")
        #expect(result.cellHeightPercent == nil && result.notTaken.count == 1)
        #expect(result.cursorStyle == "block")

        let reset = GhosttyConfigImport.parse("font-family = A\nfont-family =\nfont-family = B\ntheme = Mine") { _ in false }
        #expect(reset.fontFamily == "B" && reset.theme == nil && reset.notTaken.count == 1)
        #expect(GhosttyConfigImport.parse("# nothing", isKnownTheme: { _ in true }).isEmpty)
    }

    @Test func laterFilesWin() throws {
        let temp = try TemporaryDirectory()
        let first = temp.url.appendingPathComponent("config"), second = temp.url.appendingPathComponent("config.ghostty")
        try "font-size = 12\ntheme = A".write(to: first, atomically: true, encoding: .utf8)
        try "font-size = 18".write(to: second, atomically: true, encoding: .utf8)
        let missing = temp.url.appendingPathComponent("nope")
        let (result, read) = GhosttyConfigImport.read([first, missing, second]) { $0 == "A" }
        #expect(read == [first, second])
        #expect(result.fontSize == 18 && result.theme == "A")
        let files = GhosttyConfigImport.configFiles(home: URL(fileURLWithPath: "/Users/x"), environment: [:]).map(\.path)
        #expect(files.first == "/Users/x/.config/ghostty/config")
        #expect(files.last == "/Users/x/Library/Application Support/com.mitchellh.ghostty/config.ghostty")
    }
}
