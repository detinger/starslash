import Foundation
import Testing
@testable import StarSlashCore

@Suite struct StyleLookTests {
    @Test func colorsParse() {
        #expect(RGBAColor(hex: "#2e3440") == RGBAColor(red: 0x2e, green: 0x34, blue: 0x40))
        #expect(RGBAColor(hex: "#fff")?.hex == "#ffffffff")
        #expect(RGBAColor(hex: "#88c0d080")?.alpha == 0x80)
        #expect(RGBAColor(hex: "rgb(1,2,3)") == nil)
        #expect(RGBAColor(hex: "#2e3440")?.isDark == true)
        #expect(RGBAColor(hex: "#fafafa")?.isDark == false)
    }

    @Test func aLookFromThePage() {
        // As nord's page answers: a dark page, a 5 px rule above the title, Aptos.
        let look = StyleLook(page: [
            "background": "#2e3440ff", "text": "#d8dee9ff", "heading": "#eceff4ff", "subheading": "#88c0d0ff",
            "link": "#8fbcbbff", "titleTop": "#88c0d0ff", "titleTopWidth": "5px", "titleBottom": "#000000ff",
            "titleBottomWidth": "0px", "codeBackground": "#272c36ff", "codeText": "#d8dee9ff",
            "tableHead": "#5e81acff", "tableHeadText": "#eceff4ff", "quoteBar": "#4c566aff", "quoteBarWidth": "3px",
            "bodyFont": "Aptos, \"Helvetica Neue\", Arial, sans-serif", "headingFont": "Aptos, sans-serif",
            "codeFont": "\"SF Mono\", Menlo, monospace", "headingWeight": "700",
        ], fallbackBackground: "#ffffffff")
        #expect(look.background == "#2e3440ff")
        #expect(look.titleRule == "#88c0d0ff")
        #expect(look.quoteBar == "#4c566aff")
        #expect(StyleLook.firstFamily(look.bodyFont) == "Aptos")
        #expect(StyleLook.families(look.codeFont) == ["SF Mono", "Menlo", "monospace"])
        // Repeats are shown once: the rule has the subheading's colour, not a swatch of its own twice.
        #expect(look.swatches == ["#2e3440ff", "#d8dee9ff", "#eceff4ff", "#8fbcbbff", "#88c0d0ff", "#272c36ff", "#5e81acff"])
    }

    @Test func missingValuesFallBack() {
        // A transparent page (a style that sets no background) and nothing else.
        let look = StyleLook(page: ["background": "#00000000"], fallbackBackground: "#ffffffff")
        #expect(look.background == "#ffffffff")
        #expect(look.text == "#1f1f1fff")
        #expect(look.heading == look.text)
        #expect(look.titleRule == nil)
        #expect(look.headingWeight == 700)
        let dark = StyleLook(page: [:], fallbackBackground: "#1d1b24ff")
        #expect(dark.text == "#e6e6e6ff")
    }
}
