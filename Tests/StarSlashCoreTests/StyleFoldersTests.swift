import Foundation
import Testing
@testable import StarSlashCore

@Suite struct StyleFoldersTests {
    private func folder(_ files: [String]) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ss-styles-\(UUID().uuidString)", isDirectory: true)
        for file in files {
            let url = root.appendingPathComponent(file)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: url)
        }
        return root
    }

    @Test func theUsersStylesReplaceBuiltInOnesByName() throws {
        let builtIn = try folder(["mdx.lua", "starslash.lua", "template.html",
                                  "styles/latte/style.css", "styles/latte/style.tex", "styles/nord/style.css"])
        // A folder of style folders, without a filter or template of its own.
        let mine = try folder(["latte/style.css", "course/reference.docx", "notes/readme.txt"])
        defer { for url in [builtIn, mine] { try? FileManager.default.removeItem(at: url) } }

        let library = StyleLibrary(folders: [StyleFolder(root: builtIn, origin: .builtIn), StyleFolder(root: mine, origin: .user)])
        let styles = library.styles()
        // `notes` has none of a style's files, so it is not a style.
        #expect(styles.map(\.name) == ["course", "latte", "nord"])
        let latte = try #require(library.style(named: "latte"))
        #expect(latte.origin == .user)
        #expect(latte.supportedFormats == [.html])  // the user's latte, not the built-in one with a style.tex
        #expect(library.style(named: "nord")?.origin == .builtIn)
        // The built-in filters and template stand in for the folder's missing ones.
        #expect(latte.luaFilters.map(\.lastPathComponent) == ["mdx.lua", "starslash.lua"])
        #expect(latte.htmlTemplate == builtIn.standardizedFileURL.appendingPathComponent("template.html"))
        #expect(library.root == mine.standardizedFileURL)
    }

    @Test func anMdxLibraryKeepsItsOwnFilter() throws {
        let builtIn = try folder(["mdx.lua", "starslash.lua", "styles/latte/style.css"])
        let mdx = try folder(["mdx.lua", "styles/course/style.css"])
        defer { for url in [builtIn, mdx] { try? FileManager.default.removeItem(at: url) } }

        let library = StyleLibrary(folders: [StyleFolder(root: builtIn, origin: .builtIn), StyleFolder(root: mdx, origin: .user)])
        let course = try #require(library.style(named: "course"))
        #expect(course.luaFilter == mdx.standardizedFileURL.appendingPathComponent("mdx.lua"))
        #expect(course.appFilter == builtIn.standardizedFileURL.appendingPathComponent("starslash.lua"))
        #expect(library.style(named: "latte")?.luaFilter == builtIn.standardizedFileURL.appendingPathComponent("mdx.lua"))
    }

    @Test func aMissingUserFolderLeavesTheBuiltInStyles() throws {
        let builtIn = try folder(["styles/latte/style.css"])
        defer { try? FileManager.default.removeItem(at: builtIn) }
        let gone = FileManager.default.temporaryDirectory.appendingPathComponent("ss-gone-\(UUID().uuidString)")
        let library = StyleLibrary(folders: [StyleFolder(root: builtIn, origin: .builtIn), StyleFolder(root: gone, origin: .user)])
        #expect(library.isValid)
        #expect(library.styles().map(\.name) == ["latte"])
        #expect(library.userFolder?.exists == false)
        #expect(library.root == builtIn.standardizedFileURL)
    }

    @Test func theFolderComesFromTheCommandLineTheEnvironmentOrSettings() throws {
        #expect(StyleLibrary.userFolderURL(explicit: "/a", setting: "/c", environment: ["STARSLASH_STYLE_LIBRARY": "/b"]).path == "/a")
        #expect(StyleLibrary.userFolderURL(setting: "/c", environment: ["STARSLASH_STYLE_LIBRARY": "/b"]).path == "/b")
        #expect(StyleLibrary.userFolderURL(setting: "/c", environment: [:]).path == "/c")
        #expect(StyleLibrary.userFolderURL(setting: "  ", environment: [:]) == StyleLibrary.defaultUserFolder())
        #expect(StyleLibrary.defaultUserFolder().lastPathComponent == "Styles")

        let settings = try folder([])
        defer { try? FileManager.default.removeItem(at: settings) }
        try FileManager.default.createDirectory(at: settings, withIntermediateDirectories: true)
        #expect(StyleLibrary.savedFolderSetting(settingsFolder: settings) == nil)
        try Data(#"{ "export.stylesFolder": "~/Styles" }"#.utf8).write(to: settings.appendingPathComponent(SettingsFile.fileName))
        #expect(StyleLibrary.savedFolderSetting(settingsFolder: settings) == "~/Styles")
    }

    @Test func theBuiltInStylesAreTheGeneralOnesAndCarryNoInstitutionsName() throws {
        let builtIn = try #require(StyleLibrary.builtInFolder())
        // Only these: a style added to the import must be looked at (and listed here) first.
        #expect(builtIn.styles().map(\.name).sorted() == ["consultant", "corporate", "editorial", "latte", "nord",
                                                 "notheme", "obsidianite", "swiss", "tokyo"])
        #expect(StyleLibrary(folders: [builtIn]).style(named: StyleLibrary.builtInDefaultStyle) != nil)
        let files = FileManager.default.enumerator(at: builtIn.root, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { ["tex", "css", "json", "lua", "html"].contains($0.pathExtension) } ?? []
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            #expect(!text.uppercased().contains("FIPU"), "\(file.lastPathComponent)")
        }
    }

    @Test func theWordFooterComesFromPandocsCustomProperties() {
        let xml = #"<Properties><property fmtid="{x}" pid="2" name="footer"><vt:lpwstr>Kolegij X &amp; Y</vt:lpwstr></property></Properties>"#
        #expect(DocxFooter.footerText(inCustomProperties: xml) == "Kolegij X &amp; Y")
        #expect(DocxFooter.footerText(inCustomProperties: #"<property name="subject"><vt:lpwstr>a</vt:lpwstr></property>"#) == nil)
        #expect(DocxFooter.isHeaderOrFooter("word/footer1.xml"))
        #expect(DocxFooter.isHeaderOrFooter("word/header.xml"))
        #expect(!DocxFooter.isHeaderOrFooter("word/footnotes.xml"))
        #expect(!DocxFooter.isHeaderOrFooter("word/_rels/footer1.xml.rels"))
    }
}
