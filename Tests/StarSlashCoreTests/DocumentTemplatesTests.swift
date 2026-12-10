import Foundation
import Testing
@testable import StarSlashCore

@Suite struct DocumentTemplatesTests {
    let date: Date = {
        var c = DateComponents()
        (c.year, c.month, c.day, c.hour, c.minute) = (2026, 12, 9, 14, 5)
        c.timeZone = TimeZone(identifier: "Europe/Zagreb")
        return Calendar(identifier: .gregorian).date(from: c)!
    }()
    let zagreb = TimeZone(identifier: "Europe/Zagreb")!

    @Test func fillsPlaceholders() {
        let template = "---\ntitle: {{title}}\ndate: {{date-long}}\nlang: hr\n---\n\n# {{title}}\n\n{{date}} {{time}}, {{year}}. {{unknown}}"
        let filled = DocumentTemplates.fill(template, title: "Moj rad", date: date, timeZone: zagreb)
        #expect(filled == "---\ntitle: Moj rad\ndate: 9. prosinca 2026.\nlang: hr\n---\n\n# Moj rad\n\n2026-12-09 14:05, 2026. {{unknown}}")
        let english = DocumentTemplates.fill("---\nlang: en-US\n---\n{{date-long}}", title: "", date: date, timeZone: zagreb)
        #expect(english.hasSuffix("December 9, 2026"))
        #expect(DocumentTemplates.fill("No placeholders", title: "x", date: date) == "No placeholders")
    }

    @Test func listsTemplatesFromFolders() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("templates-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let workspace = base.appendingPathComponent("ws/.starslash/templates", isDirectory: true)
        let user = base.appendingPathComponent("user", isDirectory: true)
        for folder in [workspace, user] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        for (folder, name) in [(workspace, "Članak.md"), (workspace, "Predavanje.markdown"), (user, "članak.md"),
                               (user, "Bilješka.txt"), (user, "slika.png"), (user, ".hidden.md")] {
            try Data("x".utf8).write(to: folder.appendingPathComponent(name))
        }
        try FileManager.default.createDirectory(at: user.appendingPathComponent("folder.md"), withIntermediateDirectories: true)
        #expect(DocumentTemplates.workspaceFolder(root: base.appendingPathComponent("ws")).standardizedFileURL == workspace.standardizedFileURL)
        let templates = DocumentTemplates.list(in: [workspace, user, base.appendingPathComponent("missing")])
        #expect(templates.map(\.name) == ["Bilješka", "Članak", "Predavanje"])
        // The workspace's "Članak" hides the user's "članak".
        #expect(templates[1].url.deletingLastPathComponent().standardizedFileURL == workspace.standardizedFileURL)
    }
}
