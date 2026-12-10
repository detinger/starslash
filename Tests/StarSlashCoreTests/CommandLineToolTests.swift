import Foundation
import Testing
@testable import StarSlashCore

@Suite struct CommandLineToolTests {
    /// A fake StarSlash.app with its tool, and an empty bin folder, in a temporary folder.
    private func setUp() throws -> (root: URL, app: URL, link: URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ss-cli-\(UUID().uuidString)", isDirectory: true)
        let app = root.appendingPathComponent("Apps/\(Branding.productName).app", isDirectory: true)
        let helpers = app.appendingPathComponent("Contents/Helpers", isDirectory: true)
        try FileManager.default.createDirectory(at: helpers, withIntermediateDirectories: true)
        let tool = helpers.appendingPathComponent(Branding.cliName)
        try Data("#!/bin/sh\n".utf8).write(to: tool)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        return (root, app, root.appendingPathComponent("bin/\(Branding.cliName)"))
    }

    @Test func installsAndRemovesItsOwnLink() throws {
        let (root, app, link) = try setUp()
        defer { try? FileManager.default.removeItem(at: root) }
        let tool = CommandLineToolLink(app: app, link: link)
        #expect(tool.state == .missing)
        try tool.install()  // makes bin/ too
        #expect(tool.state == .installed)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == tool.helper.path)
        try tool.install()  // again: nothing to do
        try tool.uninstall()
        #expect(tool.state == .missing)
        try tool.uninstall()
    }

    @Test func anotherCopysLinkIsReplacedAnotherProgramIsNot() throws {
        let (root, app, link) = try setUp()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        let moved = "/Volumes/Old/\(Branding.productName).app/Contents/Helpers/\(Branding.cliName)"
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: moved)
        let tool = CommandLineToolLink(app: app, link: link)
        #expect(tool.state == .otherCopy(moved))
        try tool.install()
        #expect(tool.state == .installed)

        try FileManager.default.removeItem(at: link)
        try Data("#!/bin/sh\n".utf8).write(to: link)
        #expect(tool.state == .otherProgram)
        #expect(throws: CommandLineToolLink.Failure.otherProgram(link.path)) { try tool.install() }
        #expect(throws: CommandLineToolLink.Failure.otherProgram(link.path)) { try tool.uninstall() }
        #expect(FileManager.default.fileExists(atPath: link.path))
    }

    @Test func pathHasTheFolderOrSaysWhatToAdd() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let tool = CommandLineToolLink(app: URL(fileURLWithPath: "/Applications/\(Branding.productName).app"))
        #expect(tool.link.path == "\(home)/.local/bin/\(Branding.cliName)")
        #expect(tool.isOnPath("/usr/bin:\(home)/.local/bin:/bin"))
        #expect(tool.isOnPath("~/.local/bin/:/usr/bin"))
        #expect(!tool.isOnPath("/usr/bin:/bin"))
        #expect(tool.pathLine == #"export PATH="$HOME/.local/bin:$PATH""#)
    }

    @Test func theLoginShellsPathIsRead() async {
        let path = await CommandLineToolLink.loginShellPath(environment: ["SHELL": "/bin/sh"])
        #expect(path?.split(separator: ":").contains("/usr/bin") == true)
    }

    @Test func aDiskImageOrTranslocatedAppCantBeLinked() {
        #expect(AppLocation.problem(with: URL(fileURLWithPath: "/private/var/folders/x/AppTranslocation/ABC/d/\(Branding.productName).app")) != nil)
        #expect(AppLocation.problem(with: FileManager.default.temporaryDirectory) == nil)
    }
}
