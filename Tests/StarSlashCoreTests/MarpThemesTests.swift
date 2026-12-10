import Foundation
import Testing
@testable import StarSlashCore

@Suite struct MarpThemesTests {
    @Test func themesComeFromTheWorkspaceFolders() throws {
        let temp = try TemporaryDirectory()
        let one = temp.url.appendingPathComponent("one", isDirectory: true)
        let two = temp.url.appendingPathComponent("two", isDirectory: true)
        let themes = MarpThemes.folder(root: one)
        try FileManager.default.createDirectory(at: themes, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: MarpThemes.folder(root: two), withIntermediateDirectories: true)
        try "/* @theme b */".write(to: themes.appendingPathComponent("b.css"), atomically: true, encoding: .utf8)
        try "/* @theme a */".write(to: themes.appendingPathComponent("a.css"), atomically: true, encoding: .utf8)
        try "not a theme".write(to: themes.appendingPathComponent("notes.md"), atomically: true, encoding: .utf8)
        try Data([0xFF, 0xFE, 0x00]).write(to: themes.appendingPathComponent("binary.css"))
        try Data(count: MarpThemes.maximumBytes + 1).write(to: themes.appendingPathComponent("huge.css"))
        try "/* @theme c */".write(to: MarpThemes.folder(root: two).appendingPathComponent("c.css"), atomically: true, encoding: .utf8)
        // A link could point anywhere on this Mac: skipped.
        let secret = temp.url.appendingPathComponent("secret.txt")
        try "secret".write(to: secret, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: themes.appendingPathComponent("link.css"), withDestinationURL: secret)

        #expect(MarpThemes.css(in: [one, two]) == ["/* @theme a */", "/* @theme b */", "/* @theme c */"])
        #expect(MarpThemes.css(in: [temp.url.appendingPathComponent("missing")]).isEmpty)
        #expect(MarpThemes.folder(root: one).path.hasSuffix("/.starslash/marp-themes"))
    }

    @Test func themesListedForVSCodeCountToo() throws {
        let temp = try TemporaryDirectory()
        let root = temp.url.appendingPathComponent("course", isDirectory: true)
        let themes = root.appendingPathComponent("TEMPLATE/themes", isDirectory: true)
        try FileManager.default.createDirectory(at: themes, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".vscode"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: MarpThemes.folder(root: root), withIntermediateDirectories: true)
        try "/* @theme fipu */".write(to: themes.appendingPathComponent("fipu.css"), atomically: true, encoding: .utf8)
        try "/* @theme own */".write(to: MarpThemes.folder(root: root).appendingPathComponent("own.css"), atomically: true, encoding: .utf8)
        let outside = temp.url.appendingPathComponent("outside.css")
        try "/* @theme outside */".write(to: outside, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: themes.appendingPathComponent("link.css"), withDestinationURL: outside)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("linked"), withDestinationURL: temp.url)
        // As VS Code writes it: comments and a trailing comma.
        try """
            {
              // Marp
              "markdown.marp.themes": [
                "./TEMPLATE/themes/fipu.css",
                "https://example.com/remote.css",
                "../outside.css",
                "\(outside.path)",
                "./TEMPLATE/themes/link.css",
                "./linked/outside.css",
                "./TEMPLATE/themes/missing.css",
              ],
            }
            """.write(to: root.appendingPathComponent(".vscode/settings.json"), atomically: true, encoding: .utf8)

        // A link in the folder that points out of it leaves it too; a missing file is skipped when read.
        #expect(MarpThemes.vscodeThemeFiles(root: root).map(\.lastPathComponent) == ["fipu.css", "missing.css"])
        // The folder's own theme comes last.
        #expect(MarpThemes.css(in: [root]) == ["/* @theme fipu */", "/* @theme own */"])
        #expect(MarpThemes.mayAffectThemes(root.appendingPathComponent(".vscode/settings.json").path))
        #expect(MarpThemes.mayAffectThemes(themes.appendingPathComponent("fipu.css").path))
        #expect(!MarpThemes.mayAffectThemes(root.appendingPathComponent("notes.md").path))
    }
}
