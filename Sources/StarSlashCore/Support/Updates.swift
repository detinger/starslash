import CryptoKit
import Foundation

/// A version like 1.2.3 (a leading "v" is dropped), compared number by number: 1.10 > 1.9 and
/// 1.2 == 1.2.0.
public struct AppVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
    public let parts: [Int]

    public init?(_ text: String) {
        var text = text.trimmingCharacters(in: .whitespaces)
        if text.first == "v" || text.first == "V" { text.removeFirst() }
        let parts = text.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard (1...4).contains(parts.count), parts.allSatisfy({ ($0 ?? -1) >= 0 }) else { return nil }
        self.parts = parts.map { $0! }
    }

    public var description: String { parts.map(String.init).joined(separator: ".") }

    private func padded(to count: Int) -> [Int] { parts + Array(repeating: 0, count: max(0, count - parts.count)) }

    public static func < (a: AppVersion, b: AppVersion) -> Bool {
        let count = max(a.parts.count, b.parts.count)
        return a.padded(to: count).lexicographicallyPrecedes(b.padded(to: count))
    }

    public static func == (a: AppVersion, b: AppVersion) -> Bool {
        let count = max(a.parts.count, b.parts.count)
        return a.padded(to: count) == b.padded(to: count)
    }

    public func hash(into hasher: inout Hasher) {
        var parts = parts
        while parts.count > 1, parts.last == 0 { parts.removeLast() }
        hasher.combine(parts)
    }
}

/// A release on GitHub as its REST API gives it (only what updates use).
public struct GitHubRelease: Decodable, Sendable, Equatable {
    public struct Asset: Decodable, Sendable, Equatable {
        public let name: String
        public let url: URL
        public let size: Int

        enum CodingKeys: String, CodingKey { case name, url = "browser_download_url", size }
    }

    public let tag: String
    public let body: String?
    public let page: URL
    public let draft: Bool?
    public let prerelease: Bool?
    public let assets: [Asset]

    enum CodingKeys: String, CodingKey {
        case tag = "tag_name", body, page = "html_url", draft, prerelease, assets
    }
}

/// A newer release that has what an update needs: the disk image and its signature.
public struct AvailableUpdate: Sendable, Equatable {
    public let version: AppVersion
    public let notes: String
    public let page: URL
    public let diskImage: URL
    public let signature: URL
    public let size: Int
}

public enum UpdateFailure: LocalizedError, Equatable {
    case noRelease
    case server(Int)
    case unreadable
    case download(String)
    case signature
    case notTheApp(String)
    case wrongVersion(found: String, expected: String)
    case damaged(String)
    case diskImage(String)
    case notWritable(String)

    public var errorDescription: String? {
        switch self {
        case .noRelease: "GitHub has no published release of \(Branding.productName)."
        case .server(let status): "GitHub answered with status \(status)."
        case .unreadable: "GitHub’s answer couldn’t be read."
        case .download(let detail): "The download failed: \(detail)"
        case .signature: "The downloaded disk image isn’t signed with \(Branding.productName)’s key, so it wasn’t installed."
        case .notTheApp(let detail): "The disk image doesn’t hold \(Branding.productName): \(detail)"
        case .wrongVersion(let found, let expected): "The disk image holds version \(found), not \(expected)."
        case .damaged(let detail): "The app in the disk image fails its code signature check: \(detail)"
        case .diskImage(let detail): "The disk image couldn’t be opened: \(detail)"
        case .notWritable(let folder): "\(Branding.productName) can’t replace itself in \(folder) (no permission to write there). Install the new version from the disk image."
        }
    }
}

/// Looking for a newer release on GitHub (ADR 0012): one request to GitHub's API for the latest
/// release, with nothing about the user in it.
public enum UpdateCheck {
    public static var latestReleaseAPI: URL {
        URL(string: "https://api.github.com/repos/\(Branding.releasesRepository)/releases/latest")!
    }
    public static var releasesPage: URL { URL(string: "https://github.com/\(Branding.releasesRepository)/releases/latest")! }

    /// The update `release` offers over `current`; nil when it isn't newer, is a draft or a
    /// pre-release, or lacks `<Product>-<version>.dmg` and its `.sig`.
    public static func update(in release: GitHubRelease, over current: AppVersion) -> AvailableUpdate? {
        guard release.draft != true, release.prerelease != true,
              let version = AppVersion(release.tag), version > current else { return nil }
        let tag = release.tag.hasPrefix("v") || release.tag.hasPrefix("V") ? String(release.tag.dropFirst()) : release.tag
        let name = "\(Branding.productName)-\(tag).dmg"
        guard let image = release.assets.first(where: { $0.name == name }),
              let signature = release.assets.first(where: { $0.name == name + ".sig" }) else { return nil }
        return AvailableUpdate(version: version, notes: release.body ?? "", page: release.page,
                               diskImage: image.url, signature: signature.url, size: image.size)
    }

    public static func latestRelease(from url: URL = latestReleaseAPI, appVersion: String,
                                     session: URLSession = .shared) async throws -> GitHubRelease {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("\(Branding.productName)/\(appVersion)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse {
            if http.statusCode == 404 { throw UpdateFailure.noRelease }
            guard http.statusCode == 200 else { throw UpdateFailure.server(http.statusCode) }
        }
        guard let release = try? JSONDecoder().decode(GitHubRelease.self, from: data) else { throw UpdateFailure.unreadable }
        return release
    }
}

/// Ed25519 (CryptoKit's Curve25519.Signing) over the disk image's bytes, base64; made by
/// Scripts/update-signing.sh with the key in the developer's keychain.
public enum UpdateSignature {
    public static func isValid(_ signature: String, for data: Data, publicKey: String) -> Bool {
        guard let signature = Data(base64Encoded: signature.trimmingCharacters(in: .whitespacesAndNewlines)),
              let raw = Data(base64Encoded: publicKey),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw) else { return false }
        return key.isValidSignature(signature, for: data)
    }
}

/// Downloads a file to `destination`, telling the fraction done.
public final class UpdateDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destination: URL
    private let progress: @Sendable (Double) -> Void
    private var continuation: CheckedContinuation<Void, Error>?
    private var moveError: Error?
    private let lock = NSLock()

    private init(destination: URL, progress: @escaping @Sendable (Double) -> Void) {
        self.destination = destination
        self.progress = progress
    }

    public static func download(_ url: URL, to destination: URL, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        let delegate = UpdateDownload(destination: destination, progress: progress)
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        request.setValue("\(Branding.productName)", forHTTPHeaderField: "User-Agent")
        let task = session.downloadTask(with: request)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                delegate.lock.withLock { delegate.continuation = continuation }
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                           totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        progress(min(1, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
    }

    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        do {
            if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw UpdateFailure.download("status \(http.statusCode)")
            }
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
        } catch {
            lock.withLock { moveError = error }
        }
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let continuation = lock.withLock { () -> CheckedContinuation<Void, Error>? in
            defer { self.continuation = nil }
            return self.continuation
        }
        if let error = error ?? lock.withLock({ moveError }) {
            continuation?.resume(throwing: error as? UpdateFailure ?? UpdateFailure.download(error.localizedDescription))
        } else {
            continuation?.resume()
        }
    }
}

/// Putting a downloaded, signature-checked disk image's app in place of the running one.
public enum UpdateInstall {
    /// Beside the app, until the app quits: `.StarSlash-update.app`.
    public static var stagedName: String { ".\(Branding.productName)-update.app" }

    /// Why the app at `app` can't replace itself: it runs from the disk image or a translocated
    /// download, or its folder isn't writable.
    public static func problem(updating app: URL) -> String? {
        if let problem = AppLocation.problem(with: app) { return problem }
        let folder = app.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: folder.path),
              FileManager.default.isWritableFile(atPath: app.path) else {
            return UpdateFailure.notWritable((folder.path as NSString).abbreviatingWithTildeInPath).errorDescription
        }
        return nil
    }

    /// Mounts `diskImage` (read-only, out of sight), checks its app (the same bundle identifier,
    /// `version`, a valid code signature) and copies it beside `app` as `stagedName`.
    public static func stage(diskImage: URL, version: AppVersion, bundleIdentifier: String,
                             beside app: URL, work: URL) async throws -> URL {
        let mount = work.appendingPathComponent("mount-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        let attach = try await ProcessRunner.run(executable: URL(fileURLWithPath: "/usr/bin/hdiutil"),
                                                 arguments: ["attach", "-nobrowse", "-readonly", "-noautoopen", "-noverify",
                                                             "-mountpoint", mount.path, diskImage.path],
                                                 timeout: .seconds(120))
        guard attach.succeeded else { throw UpdateFailure.diskImage(attach.stderrText.trimmingCharacters(in: .whitespacesAndNewlines)) }
        do {
            let staged = try await copyApp(from: mount, version: version, bundleIdentifier: bundleIdentifier, beside: app)
            await detach(mount)
            return staged
        } catch {
            await detach(mount)
            throw error
        }
    }

    private static func copyApp(from mount: URL, version: AppVersion, bundleIdentifier: String, beside app: URL) async throws -> URL {
        let newApp = mount.appendingPathComponent("\(Branding.productName).app", isDirectory: true)
        guard let info = NSDictionary(contentsOf: newApp.appendingPathComponent("Contents/Info.plist")) else {
            throw UpdateFailure.notTheApp("no \(newApp.lastPathComponent) in it")
        }
        let identifier = info["CFBundleIdentifier"] as? String ?? ""
        guard identifier == bundleIdentifier else { throw UpdateFailure.notTheApp("its identifier is “\(identifier)”") }
        let found = info["CFBundleShortVersionString"] as? String ?? "?"
        guard AppVersion(found) == version else { throw UpdateFailure.wrongVersion(found: found, expected: version.description) }
        let check = try await ProcessRunner.run(executable: URL(fileURLWithPath: "/usr/bin/codesign"),
                                                arguments: ["--verify", "--deep", "--strict", newApp.path], timeout: .seconds(180))
        guard check.succeeded else { throw UpdateFailure.damaged(check.stderrText.trimmingCharacters(in: .whitespacesAndNewlines)) }

        let staged = app.deletingLastPathComponent().appendingPathComponent(stagedName, isDirectory: true)
        try? FileManager.default.removeItem(at: staged)
        let copy = try await ProcessRunner.run(executable: URL(fileURLWithPath: "/usr/bin/ditto"),
                                               arguments: [newApp.path, staged.path], timeout: .seconds(300))
        guard copy.succeeded else {
            try? FileManager.default.removeItem(at: staged)
            throw UpdateFailure.notWritable(copy.stderrText.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        // Checked above with the developer's key, as Sparkle does: the copy opens without asking.
        _ = try? await ProcessRunner.run(executable: URL(fileURLWithPath: "/usr/bin/xattr"),
                                         arguments: ["-dr", "com.apple.quarantine", staged.path], timeout: .seconds(60))
        return staged
    }

    private static func detach(_ mount: URL) async {
        let hdiutil = URL(fileURLWithPath: "/usr/bin/hdiutil")
        let detached = try? await ProcessRunner.run(executable: hdiutil, arguments: ["detach", "-quiet", mount.path], timeout: .seconds(60))
        if detached?.succeeded != true {
            _ = try? await ProcessRunner.run(executable: hdiutil, arguments: ["detach", "-force", "-quiet", mount.path], timeout: .seconds(60))
        }
        try? FileManager.default.removeItem(at: mount)
    }

    /// Run detached when the app quits: waits for the app's process to end, swaps the staged
    /// copy in (the old app is put back if that fails), and opens it again when asked. The
    /// paths are arguments, never part of the script.
    static let swapScript = #"""
        pid="$1" new="$2" app="$3" reopen="$4"
        tries=0
        while kill -0 "$pid" 2>/dev/null; do
          tries=$((tries + 1)); [ "$tries" -gt 600 ] && exit 1
          /bin/sleep 0.2
        done
        old="$(/usr/bin/dirname "$app")/.$(/usr/bin/basename "$app" .app)-old-$$.app"
        /bin/mv "$app" "$old" || exit 1
        if ! /bin/mv "$new" "$app"; then /bin/mv "$old" "$app"; exit 1; fi
        /bin/rm -rf "$old"
        [ "$reopen" = 1 ] && /usr/bin/open "$app"
        exit 0
        """#

    /// Starts the swap for when process `pid` (the app) has ended.
    public static func swapAfterExit(of pid: Int32, staged: URL, app: URL, reopen: Bool) throws {
        try ProcessRunner.startDetached(executable: URL(fileURLWithPath: "/bin/sh"),
                                        arguments: ["-c", swapScript, "starslash-update", String(pid), staged.path, app.path, reopen ? "1" : "0"])
    }

    /// Copies left beside the app by an update that never finished.
    public static func removeLeftovers(beside app: URL) {
        let folder = app.deletingLastPathComponent()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let old = ".\(app.deletingPathExtension().lastPathComponent)-old-"
        for name in names where name == stagedName || (name.hasPrefix(old) && name.hasSuffix(".app")) {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }
}
