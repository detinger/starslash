import Foundation
import Testing
@testable import StarSlashCore

@Suite struct ClipboardPromptTests {
    @Test func programRequestsCanBeRememberedPastesCannot() {
        let read = ClipboardPrompt(kind: .read, terminal: "Codex", workspace: "notes-draft", contents: "secret")
        #expect(read.message.contains("“Codex” (in notes-draft)"))
        #expect(read.rememberLabel != nil && read.preview == "secret")
        let paste = ClipboardPrompt(kind: .paste, terminal: "zsh", contents: "rm -rf build\n")
        #expect(paste.rememberLabel == nil && paste.allowLabel == "Paste")
        #expect(!paste.message.contains("(in "))
    }

    @Test func previewSaysWhatItLeavesOut() {
        #expect(ClipboardPrompt.preview(of: "") == "(nothing)")
        #expect(ClipboardPrompt.preview(of: "short") == "short")
        let lines = (1...20).map(String.init).joined(separator: "\n")
        let byLines = ClipboardPrompt.preview(of: lines)
        #expect(byLines.hasPrefix("1\n2\n3\n4\n5\n6\n7\n8\n…"))
        #expect(byLines.contains("12 more lines"))
        let long = String(repeating: "x", count: 1000)
        let byLength = ClipboardPrompt.preview(of: long)
        #expect(byLength.contains("600 more characters, 1000 characters in all"))
    }
}
