import Foundation

/// The question the app asks when a terminal program wants the clipboard (OSC 52) or a paste
/// looks unsafe (Ghostty's paste protection: a newline would run what was pasted). The app
/// decides nothing for the user: each request is asked, and "allow for this terminal" lasts
/// only as long as that terminal.
public struct ClipboardPrompt: Equatable, Sendable {
    public enum Kind: Sendable, Equatable {
        /// The user pasted text that would run as soon as it lands.
        case paste
        /// A program asks to read the clipboard.
        case read
        /// A program asks to replace the clipboard.
        case write
    }

    public var kind: Kind
    public var title: String
    public var message: String
    /// Part of the text concerned, for the user to judge (shown in the alert, nowhere else).
    public var preview: String
    public var allowLabel: String
    /// Offered for program requests: allow the rest of this terminal's life without asking.
    public var rememberLabel: String?

    /// - Parameters:
    ///   - terminal: the terminal's title, as its tab shows it.
    ///   - workspace: the workspace's name when the terminal is not in the shown workspace.
    ///   - contents: the text to paste, the clipboard to be read, or the text to be copied.
    public init(kind: Kind, terminal: String, workspace: String? = nil, contents: String) {
        self.kind = kind
        let place = workspace.map { "“\(terminal)” (in \($0))" } ?? "“\(terminal)”"
        switch kind {
        case .paste:
            title = "Paste text that may run commands?"
            message = "The text contains a line break, so the shell in \(place) would run it as soon as it is pasted."
            allowLabel = "Paste"
            rememberLabel = nil
        case .read:
            title = "Let a program read the clipboard?"
            message = "A program in \(place) asks for what you last copied. It would receive the text below."
            allowLabel = "Allow"
            rememberLabel = "Always Allow in This Terminal"
        case .write:
            title = "Let a program copy to the clipboard?"
            message = "A program in \(place) wants to replace what you last copied with the text below."
            allowLabel = "Allow"
            rememberLabel = "Always Allow in This Terminal"
        }
        preview = Self.preview(of: contents)
    }

    /// At most `maxLines` lines and `maxCharacters` characters, saying how much was left out.
    public static func preview(of text: String, maxLines: Int = 8, maxCharacters: Int = 400) -> String {
        if text.isEmpty { return "(nothing)" }
        let lines = text.components(separatedBy: .newlines)
        var shown = lines.prefix(maxLines).joined(separator: "\n")
        if shown.count > maxCharacters { shown = String(shown.prefix(maxCharacters)) }
        let left = text.count - shown.count
        guard left > 0 else { return shown }
        let unit = lines.count > maxLines ? "\(lines.count - maxLines) more lines" : "\(left) more characters"
        return shown + "\n… (\(unit), \(text.count) characters in all)"
    }
}
