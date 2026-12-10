import Foundation
import Testing
@testable import StarSlashCore

@Suite struct MarpStyleThemesTests {
    private let latte = """
    {"font": "Aptos", "mono": "Consolas", "lang": "hr-HR", "ink": "4C4F69", "heading": "4C4F69",
     "accent": "7287FD", "muted": "6C6F85", "tint": "E6E9EF", "rule": "CCD0DA", "code_bg": "E6E9EF",
     "table_head_bg": "CCD0DA", "table_head_text": "4C4F69", "footer": "FIPU", "page_bg": "EFF1F5",
     "h1_rule": 24, "h2": "8839EF", "h3": "179299"}
    """

    @Test func aPaletteTakesTheLibrarysDefaults() throws {
        let palette = try #require(MarpStyleThemes.palette(Data(latte.utf8)))
        #expect(palette.ink == "#4c4f69")
        #expect(palette.page == "#eff1f5")
        #expect(palette.h2 == "#8839ef")
        #expect(palette.h3 == "#179299")
        // Left out: as make-reference-docx.py fills them in.
        #expect(palette.link == palette.accent)
        #expect(palette.stripe == palette.tint)
        #expect(palette.h1RuleColor == palette.accent)
        #expect(palette.h2RuleColor == palette.rule)
        #expect(palette.headingFont == "Aptos")
        #expect(palette.h1Rule == 24)
        #expect(palette.h2Rule == 6)
        #expect(!palette.isDark)

        let dark = try #require(MarpStyleThemes.palette(Data(latte.replacingOccurrences(of: "EFF1F5", with: "1A1B26").utf8)))
        #expect(dark.isDark)
        // Without a colour the library requires, or with one that is not a colour: no theme.
        #expect(MarpStyleThemes.palette(Data(latte.replacingOccurrences(of: "\"ink\": \"4C4F69\",", with: "").utf8)) == nil)
        #expect(MarpStyleThemes.palette(Data(latte.replacingOccurrences(of: "\"7287FD\"", with: "\"red; }\"").utf8)) == nil)
        #expect(MarpStyleThemes.palette(Data("not json".utf8)) == nil)
    }

    @Test func aThemeNamesItselfAndCarriesTheStyle() throws {
        let palette = try #require(MarpStyleThemes.palette(Data(latte.utf8)))
        let css = MarpStyleThemes.css(name: "latte", palette: palette)
        #expect(MarpThemes.declaredName(in: css) == "latte")
        #expect(css.contains("@import 'default';"))
        #expect(css.contains("@auto-scaling true"))
        #expect(css.contains("color-scheme: light;"))
        #expect(css.contains("--bgColor-default: #eff1f5;"))
        #expect(css.contains("section h2 {\n  color: #8839ef;"))
        #expect(css.contains("section table th { background-color: #ccd0da; color: #4c4f69; }"))
        #expect(css.contains(#"font-family: "Aptos", "Helvetica Neue", Arial, sans-serif;"#))
        #expect(css.contains(#""Consolas", "SF Mono", Menlo, monospace"#))
        // 24 eighths of a point on the page: 6 pixels on the slide.
        #expect(css.contains("border-top: 6px solid #7287fd;"))
        #expect(MarpStyleThemes.ruleWidth(0) == 0)
        #expect(MarpStyleThemes.ruleWidth(1) == 1)
        #expect(MarpStyleThemes.stack("Georgia").hasSuffix("serif") && !MarpStyleThemes.stack("Georgia").contains("Arial"))
    }

    @Test func fontNamesThatCouldBreakTheCSSAreLeftOut() throws {
        let odd = latte.replacingOccurrences(of: "\"Aptos\"", with: #""Aptos\"; } body { color: red""#)
        let palette = try #require(MarpStyleThemes.palette(Data(odd.utf8)))
        #expect(palette.font == "Helvetica Neue")
        #expect(MarpStyleThemes.isThemeName("tokyo-night_2"))
        #expect(!MarpStyleThemes.isThemeName("a */ b"))
        #expect(!MarpStyleThemes.isThemeName(""))
    }

    @Test func everyLibraryStyleWithAPaletteIsATheme() throws {
        let temp = try TemporaryDirectory()
        let styles = temp.url.appendingPathComponent("styles", isDirectory: true)
        for name in ["latte", "plain", "bad name"] {
            try FileManager.default.createDirectory(at: styles.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        try latte.write(to: styles.appendingPathComponent("latte/docx.json"), atomically: true, encoding: .utf8)
        try latte.write(to: styles.appendingPathComponent("bad name/docx.json"), atomically: true, encoding: .utf8)
        let library = StyleLibrary(root: temp.url)
        let themes = MarpStyleThemes.themes(in: library)
        #expect(themes.map(\.name) == ["latte"])

        // The folders' themes come after the library's, so one of the same name wins in Marp.
        let root = temp.url.appendingPathComponent("deck", isDirectory: true)
        try FileManager.default.createDirectory(at: MarpThemes.folder(root: root), withIntermediateDirectories: true)
        try "/* @theme latte */ section { color: red; }".write(
            to: MarpThemes.folder(root: root).appendingPathComponent("latte.css"), atomically: true, encoding: .utf8)
        try "/*!\n * Course.\n *\n * @theme fipu-modern\n */".write(
            to: MarpThemes.folder(root: root).appendingPathComponent("fipu.css"), atomically: true, encoding: .utf8)
        let all = MarpThemes.css(in: [root], library: library)
        #expect(all.count == 3)
        #expect(all.first == themes.first?.css)
        #expect(MarpThemes.declaredName(in: all[1]) == "fipu-modern")

        let choices = MarpThemes.choices(library: themes, folders: MarpThemes.css(in: [root]))
        #expect(choices.map(\.name) == ["fipu-modern", "latte", "default", "gaia", "uncover"])
        #expect(choices.map(\.source) == [.folder, .folder, .marp, .marp, .marp])
        #expect(MarpThemes.choices(library: themes, folders: []).map(\.source) == [.library, .marp, .marp, .marp])
        #expect(MarpThemes.declaredName(in: "section { color: red }") == nil)
    }
}

@Suite struct MarpHandoutTests {
    @Test func slideBreaksAndMarpKeysGo() {
        let deck = """
        ---
        marp: true
        theme: latte
        title: Procesi
        style: |
          section { color: red; }

          h1 { color: blue; }
        paginate: true
        ---

        <!-- _class: lead -->

        # Procesi

        ---

        ## Drugi slajd

        Podnaslov
        ---

        ```yaml
        ---
        a: 1
        ```

        ***

        - stavka
        ---
        Kraj
        """
        let handout = MarpHandout.markdown(fromDeck: deck)
        #expect(handout == """
        ---
        title: Procesi
        ---

        <!-- _class: lead -->

        # Procesi



        ## Drugi slajd

        Podnaslov
        ---

        ```yaml
        ---
        a: 1
        ```



        - stavka

        Kraj
        """)
    }

    @Test func frontMatterOnlyForMarpIsLeftOut() {
        #expect(MarpHandout.markdown(fromDeck: "---\nmarp: true\ntheme: gaia\n---\n\n# A\n") == "\n# A\n")
        #expect(MarpHandout.markdown(fromDeck: "# No front matter\n\n---\n\nNext") == "# No front matter\n\n\n\nNext")
        // Windows line ends stay.
        #expect(MarpHandout.markdown(fromDeck: "---\r\nmarp: true\r\ntitle: T\r\n---\r\n\r\n---\r\nX") == "---\r\ntitle: T\r\n---\r\n\r\n\nX")
    }

    @Test func imagesLoseMarpsKeywordsOnly() {
        #expect(MarpHandout.withoutImageKeywords("![bg right:40% fit](diagram.png)") == "![](diagram.png)")
        #expect(MarpHandout.withoutImageKeywords("![bg left Our team](team.jpg)") == "![Our team](team.jpg)")
        #expect(MarpHandout.withoutImageKeywords("![w:300 Process map](map.png)") == "![Process map](map.png)")
        #expect(MarpHandout.withoutImageKeywords("![Best fit line](fit.png)") == "![Best fit line](fit.png)")
        #expect(MarpHandout.withoutImageKeywords("![fit](a.png) and ![sepia:50% h:200](b.png)") == "![](a.png) and ![](b.png)")
        #expect(MarpHandout.withoutImageKeywords("No images [here](x.md)") == "No images [here](x.md)")
        #expect(MarpHandout.isThematicBreak("- - -"))
        #expect(MarpHandout.isThematicBreak("___"))
        #expect(!MarpHandout.isThematicBreak("--"))
        #expect(!MarpHandout.isThematicBreak("    ---"))
        #expect(!MarpHandout.isThematicBreak("--- x"))
    }
}

@Suite struct MarpStarterTests {
    @Test func theStarterIsADeckWithItsTheme() throws {
        let text = DocumentTemplates.fill(MarpStarter.deck(theme: "latte"), title: "Lecture 1", date: Date(timeIntervalSince1970: 0))
        let frontMatter = try #require(FrontMatter.split(text).0)
        #expect(frontMatter.isMarp)
        #expect(frontMatter.value(for: "theme") == "latte")
        #expect(frontMatter.value(for: "title") == "Lecture 1")
        #expect(text.contains("# Lecture 1\n"))
        #expect(text.contains(#"$A = \pi r^2$"#))
        // Five slides: four breaks after the front matter.
        let body = String(FrontMatter.split(text).body)
        #expect(body.components(separatedBy: "\n").filter { $0 == "---" }.count == 4)
    }
}
