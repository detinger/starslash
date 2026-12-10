import Foundation

/// The style library's rule for a table's last column (as `mdx.lua` has it): its style.css
/// right-aligns every last column, which suits amounts and percentages, so a last column of text
/// is set left instead. An alignment written in the Markdown always wins.
public enum NumberColumn {
    /// Whether a cell's text is a number (an amount, a percentage, a measure): it has a digit, no
    /// word of four letters or more, and is short. `nil` for a cell that decides nothing: empty,
    /// or a dash.
    public static func isNumber(_ text: String) -> Bool? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty || ["-", "–", "—"].contains(text) { return nil }
        guard text.count <= 24, text.contains(where: \.isNumber) else { return false }
        var run = 0
        for character in text {
            run = character.isLetter ? run + 1 : 0
            if run >= 4 { return false }
        }
        return true
    }

    /// Whether a column's cells (its body, not its header) are numbers: at least one, and no text.
    public static func holdsNumbers(_ cells: [String]) -> Bool {
        var found = false
        for cell in cells {
            switch isNumber(cell) {
            case false?: return false
            case true?: found = true
            case nil: continue
            }
        }
        return found
    }
}
