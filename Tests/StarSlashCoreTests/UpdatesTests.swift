import CryptoKit
import Foundation
import Testing
@testable import StarSlashCore

@Suite struct UpdatesTests {
    @Test func versionsCompareNumberByNumber() throws {
        let v = { (text: String) in try #require(AppVersion(text)) }
        #expect(try v("1.10.0") > v("1.9.9"))
        #expect(try v("v0.2") == v("0.2.0"))
        #expect(try v("0.1.0") < v("0.1.1"))
        #expect(try Set([v("1.2"), v("1.2.0")]).count == 1)
        #expect(try v("v1.2.3").description == "1.2.3")
        for bad in ["", "1..2", "1.x", "-1.0", "1.2.3.4.5"] { #expect(AppVersion(bad) == nil, "\(bad)") }
    }

    private func release(tag: String, assets: [String], draft: Bool = false, prerelease: Bool = false) throws -> GitHubRelease {
        let list = assets.map { #"{"name": "\#($0)", "browser_download_url": "https://example.com/\#($0)", "size": 7}"# }
        let json = #"{"tag_name": "\#(tag)", "html_url": "https://example.com/r", "body": "Notes", "draft": \#(draft), "prerelease": \#(prerelease), "assets": [\#(list.joined(separator: ","))]}"#
        return try JSONDecoder().decode(GitHubRelease.self, from: Data(json.utf8))
    }

    @Test func aNewerReleaseWithTheImageAndItsSignatureIsAnUpdate() throws {
        let current = try #require(AppVersion("0.1.0"))
        let name = "\(Branding.productName)-0.2.0.dmg"
        let update = try #require(UpdateCheck.update(in: release(tag: "v0.2.0", assets: [name, name + ".sha256", name + ".sig"]), over: current))
        #expect(update.version.description == "0.2.0")
        #expect(update.diskImage.lastPathComponent == name)
        #expect(update.signature.lastPathComponent == name + ".sig")
        #expect(update.notes == "Notes")
        // Not newer, unsigned, a draft or a pre-release: no update.
        #expect(UpdateCheck.update(in: try release(tag: "v0.1.0", assets: [name, name + ".sig"]), over: current) == nil)
        #expect(UpdateCheck.update(in: try release(tag: "v0.2.0", assets: [name]), over: current) == nil)
        #expect(UpdateCheck.update(in: try release(tag: "v0.2.0", assets: [name, name + ".sig"], draft: true), over: current) == nil)
        #expect(UpdateCheck.update(in: try release(tag: "v0.2.0", assets: [name, name + ".sig"], prerelease: true), over: current) == nil)
        #expect(UpdateCheck.latestReleaseAPI.absoluteString == "https://api.github.com/repos/\(Branding.releasesRepository)/releases/latest")
    }

    @Test func onlyTheKeysSignatureIsAccepted() {
        let key = Curve25519.Signing.PrivateKey()
        let other = Curve25519.Signing.PrivateKey()
        let data = Data("disk image".utf8)
        let signature = (try? key.signature(for: data))?.base64EncodedString() ?? ""
        let publicKey = key.publicKey.rawRepresentation.base64EncodedString()
        #expect(UpdateSignature.isValid(signature + "\n", for: data, publicKey: publicKey))
        #expect(!UpdateSignature.isValid(signature, for: Data("disk image!".utf8), publicKey: publicKey))
        #expect(!UpdateSignature.isValid(signature, for: data, publicKey: other.publicKey.rawRepresentation.base64EncodedString()))
        #expect(!UpdateSignature.isValid(signature, for: data, publicKey: ""))
    }

    @Test func aFileDownloadsToItsPlace() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ss-dl-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("source.bin")
        try Data(repeating: 7, count: 300_000).write(to: source)
        let destination = folder.appendingPathComponent("copy.bin")
        try await UpdateDownload.download(source, to: destination)
        #expect(try Data(contentsOf: destination).count == 300_000)
        await #expect(throws: UpdateFailure.self) {
            try await UpdateDownload.download(folder.appendingPathComponent("missing.bin"), to: destination)
        }
    }

    /// The swap that runs when the app has quit: the staged copy takes the app's place, the old
    /// one is gone, and a failed move puts the old app back.
    @Test func theStagedCopyReplacesTheAppOnceItHasQuit() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ss-swap-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let app = folder.appendingPathComponent("\(Branding.productName).app", isDirectory: true)
        let staged = folder.appendingPathComponent(UpdateInstall.stagedName, isDirectory: true)
        for (bundle, text) in [(app, "old"), (staged, "new")] {
            try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
            try Data(text.utf8).write(to: bundle.appendingPathComponent("version"))
        }
        // A process that has already ended stands for the quit app.
        let ended = try await ProcessRunner.run(executable: URL(fileURLWithPath: "/usr/bin/true"), arguments: [])
        #expect(ended.succeeded)
        let result = try await ProcessRunner.run(executable: URL(fileURLWithPath: "/bin/sh"),
                                                 arguments: ["-c", UpdateInstall.swapScript, "test", "999999", staged.path, app.path, "0"])
        #expect(result.succeeded, "\(result.stderrText)")
        #expect(try String(contentsOf: app.appendingPathComponent("version"), encoding: .utf8) == "new")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == [app.lastPathComponent])

        // Nothing staged: the move fails and the app stays.
        let failed = try await ProcessRunner.run(executable: URL(fileURLWithPath: "/bin/sh"),
                                                 arguments: ["-c", UpdateInstall.swapScript, "test", "999999", staged.path, app.path, "0"])
        #expect(!failed.succeeded)
        #expect(try String(contentsOf: app.appendingPathComponent("version"), encoding: .utf8) == "new")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == [app.lastPathComponent])
    }

    @Test func leftoversBesideTheAppAreRemoved() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ss-left-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let app = folder.appendingPathComponent("\(Branding.productName).app", isDirectory: true)
        let names = [app.lastPathComponent, UpdateInstall.stagedName, ".\(Branding.productName)-old-123.app", "Other.app"]
        for name in names { try FileManager.default.createDirectory(at: folder.appendingPathComponent(name), withIntermediateDirectories: true) }
        UpdateInstall.removeLeftovers(beside: app)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["Other.app", app.lastPathComponent].sorted())
        #expect(UpdateInstall.problem(updating: app) == nil)
    }
}
