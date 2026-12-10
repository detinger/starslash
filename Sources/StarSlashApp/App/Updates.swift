import AppKit
import StarSlashCore
import SwiftUI

/// Updates from the app's GitHub releases (ADR 0012): a check at most once a day (Settings ▸
/// Updates) or from StarSlash ▸ Check for Updates…, “Update to …” in the status bar, then the
/// download, the signature and app checks, and the swap once the app quits.
@MainActor @Observable
final class UpdateController {
    static let shared = UpdateController()

    enum State: Equatable {
        case idle
        case available(AvailableUpdate)
        case downloading(AvailableUpdate, progress: Double)
        case preparing(AvailableUpdate)
        case ready(AvailableUpdate, staged: URL)
        case failed(AvailableUpdate, message: String)

        /// Downloading or ready: a check finding the same release changes nothing.
        var isUnderway: Bool {
            switch self {
            case .downloading, .preparing, .ready: true
            default: false
            }
        }
    }

    enum CheckResult {
        case development
        case upToDate(AppVersion)
        case available(AvailableUpdate)
        case failed(String)
    }

    private(set) var state: State = .idle
    private var reopenAfterInstall = false
    private static let lastCheckKey = "updates.lastChecked"
    private let environment = ProcessInfo.processInfo.environment

    /// The running app's version; nil for a development run, which never updates.
    var currentVersion: AppVersion? {
        guard Bundle.main.bundleURL.pathExtension == "app",
              let text = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String else { return nil }
        return AppVersion(text)
    }

    private var feed: URL {
        #if DEBUG
        // Checks: a local copy of GitHub's answer, with file: links to a disk image.
        if let text = environment["STARSLASH_DEBUG_UPDATE_FEED"], let url = URL(string: text) { return url }
        #endif
        return UpdateCheck.latestReleaseAPI
    }

    private var publicKey: String {
        #if DEBUG
        if let key = environment["STARSLASH_DEBUG_UPDATE_KEY"], !key.isEmpty { return key }
        #endif
        return Branding.updatePublicKey
    }

    /// Checks: check at once, install what is found and quit (the swap then runs, no reopening).
    private var updatesAtOnce: Bool {
        #if DEBUG
        return environment["STARSLASH_DEBUG_UPDATE_NOW"] == "1"
        #else
        return false
        #endif
    }

    // MARK: Checking

    func launched() {
        guard currentVersion != nil else { return }
        UpdateInstall.removeLeftovers(beside: Bundle.main.bundleURL)
        Task {
            try? await Task.sleep(for: .seconds(updatesAtOnce ? 1 : 8))
            checkIfDue()
        }
    }

    /// The automatic check: switched on, a built app, and a day since the last one.
    func checkIfDue() {
        guard WorkspaceModel.shared.settings.checkForUpdates, currentVersion != nil, state == .idle else { return }
        if !updatesAtOnce, let last = UserDefaults.standard.object(forKey: Self.lastCheckKey) as? Date,
           Date().timeIntervalSince(last) < 24 * 60 * 60 { return }
        Task { _ = await check() }
    }

    /// Asks GitHub for the latest release; a newer one puts “Update to …” in the status bar.
    func check() async -> CheckResult {
        guard let current = currentVersion else { return .development }
        do {
            let release = try await UpdateCheck.latestRelease(from: feed, appVersion: current.description)
            UserDefaults.standard.set(Date(), forKey: Self.lastCheckKey)
            guard let update = UpdateCheck.update(in: release, over: current) else {
                if !state.isUnderway { state = .idle }
                return .upToDate(current)
            }
            if !state.isUnderway { state = .available(update) }
            if updatesAtOnce { install(update) }
            return .available(update)
        } catch {
            return .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    // MARK: Installing

    /// Downloads `update`, checks its signature and its app, and puts the app beside this one;
    /// the status bar then says “Restart to Update”.
    func install(_ update: AvailableUpdate) {
        guard !state.isUnderway else { return }
        let app = Bundle.main.bundleURL
        if let problem = UpdateInstall.problem(updating: app) {
            state = .failed(update, message: problem)
            return
        }
        let key = publicKey
        guard !key.isEmpty else {
            state = .failed(update, message: "This build of \(Branding.productName) has no key to check updates with. Download the new version from GitHub.")
            return
        }
        state = .downloading(update, progress: 0)
        Task {
            do {
                let work = try Self.workFolder()
                let name = update.diskImage.lastPathComponent
                let image = work.appendingPathComponent(name), signatureFile = work.appendingPathComponent(name + ".sig")
                try await UpdateDownload.download(update.signature, to: signatureFile)
                try await UpdateDownload.download(update.diskImage, to: image) { fraction in
                    Task { @MainActor in self.downloaded(fraction, of: update) }
                }
                state = .preparing(update)
                let data = try Data(contentsOf: image, options: .mappedIfSafe)
                let signature = try String(contentsOf: signatureFile, encoding: .utf8)
                guard UpdateSignature.isValid(signature, for: data, publicKey: key) else { throw UpdateFailure.signature }
                let staged = try await UpdateInstall.stage(diskImage: image, version: update.version,
                                                           bundleIdentifier: Bundle.main.bundleIdentifier ?? Branding.bundleIdentifier,
                                                           beside: app, work: work)
                try? FileManager.default.removeItem(at: work)
                state = .ready(update, staged: staged)
                if updatesAtOnce { NSApp.terminate(nil) }
            } catch {
                state = .failed(update, message: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
        }
    }

    private func downloaded(_ fraction: Double, of update: AvailableUpdate) {
        guard case .downloading(let current, let shown) = state, current == update, Int(fraction * 100) != Int(shown * 100) else { return }
        state = .downloading(update, progress: fraction)
    }

    /// ~/Library/Caches/StarSlash/Updates, emptied: machine-local, never in a synced folder.
    private static func workFolder() throws -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let folder = caches.appendingPathComponent("\(Branding.supportDirectoryName)/Updates", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Quits the app the usual way (unsaved documents and running terminal programs are asked
    /// about) and opens the new version once it is in place. If quitting is cancelled, the
    /// update stays ready, and the next quit installs it and opens the app again.
    func restartToUpdate() {
        reopenAfterInstall = true
        NSApp.terminate(nil)
    }

    /// From applicationWillTerminate: a ready update replaces the app once its process has ended.
    func installAtQuit() {
        guard case .ready(_, let staged) = state, FileManager.default.fileExists(atPath: staged.path) else { return }
        try? UpdateInstall.swapAfterExit(of: getpid(), staged: staged, app: Bundle.main.bundleURL, reopen: reopenAfterInstall)
    }

    func showFailure(_ update: AvailableUpdate, _ message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "\(Branding.productName) \(update.version.description) isn’t installed"
        alert.informativeText = message
        alert.addButton(withTitle: "Try Again")
        alert.addButton(withTitle: "Download from GitHub")
        alert.addButton(withTitle: "Cancel")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            state = .available(update)
            install(update)
        case .alertSecondButtonReturn:
            NSWorkspace.shared.open(update.page)
        default:
            break
        }
    }
}

/// StarSlash ▸ Check for Updates… and Settings ▸ Updates ▸ Check Now: the answer in an alert.
@MainActor
enum UpdateActions {
    static func checkNow() {
        let controller = UpdateController.shared
        switch controller.state {
        case .downloading(let update, _), .preparing(let update):
            return inform("\(Branding.productName) \(update.version.description) is being downloaded", "The status bar shows how far it is.")
        case .ready(let update, _):
            return inform("\(Branding.productName) \(update.version.description) is ready",
                          "Click “Restart to Update” in the status bar, or quit the app: it is installed then.")
        default:
            break
        }
        Task {
            switch await controller.check() {
            case .development:
                inform("Updates are for the built app", "This is a development run without the app around it, so it doesn’t update.")
            case .upToDate(let version):
                inform("\(Branding.productName) \(version.description) is up to date", "It’s the newest release on GitHub.")
            case .failed(let message):
                let alert = NSAlert()
                alert.messageText = "Couldn’t check for updates"
                alert.informativeText = message
                alert.addButton(withTitle: "OK")
                alert.addButton(withTitle: "Open Releases Page")
                if alert.runModal() == .alertSecondButtonReturn { NSWorkspace.shared.open(UpdateCheck.releasesPage) }
            case .available(let update):
                let alert = NSAlert()
                alert.messageText = "\(Branding.productName) \(update.version.description) is available"
                var text = "You have \(controller.currentVersion?.description ?? "an earlier version"). Update downloads it, checks it and installs it when \(Branding.productName) restarts."
                let notes = update.notes.trimmingCharacters(in: .whitespacesAndNewlines)
                if !notes.isEmpty { text += "\n\n" + (notes.count > 700 ? notes.prefix(700) + "…" : notes) }
                alert.informativeText = text
                alert.addButton(withTitle: "Update")
                alert.addButton(withTitle: "Later")
                alert.addButton(withTitle: "Release Notes")
                switch alert.runModal() {
                case .alertFirstButtonReturn: controller.install(update)
                case .alertThirdButtonReturn: NSWorkspace.shared.open(update.page)
                default: break
                }
            }
        }
    }

    private static func inform(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.runModal()
    }
}

/// The status bar's update item: “Update to 0.2.0”, the download's progress, “Restart to Update”.
struct UpdateStatusItem: View {
    @Environment(WorkspaceModel.self) private var model
    private var controller: UpdateController { .shared }

    var body: some View {
        switch controller.state {
        case .idle:
            EmptyView()
        case .available(let update):
            Button { controller.install(update) } label: {
                Label("Update to \(update.version.description)", systemImage: "arrow.down.circle")
            }
            .buttonStyle(.borderless)
            .foregroundStyle(Color.themeAccent)
            .help("\(Branding.productName) \(update.version.description) is available: click to download and install it")
        case .downloading(let update, let progress):
            Label("Downloading \(update.version.description)… \(Int(progress * 100)) %", systemImage: "arrow.down.circle")
                .monospacedDigit()
        case .preparing(let update):
            Label("Checking \(update.version.description)…", systemImage: "checkmark.shield")
        case .ready(let update, _):
            Button { controller.restartToUpdate() } label: {
                Label("Restart to Update", systemImage: "arrow.clockwise.circle")
            }
            .buttonStyle(.borderless)
            .foregroundStyle(Color.themeAccent)
            .help("\(Branding.productName) \(update.version.description) is ready: restart now, or it is installed when you quit")
        case .failed(let update, let message):
            Button { controller.showFailure(update, message) } label: {
                Label("Update Failed", systemImage: "exclamationmark.triangle")
            }
            .buttonStyle(.borderless)
            .foregroundStyle(Color.orange)
            .help(message)
        }
    }
}

/// Settings ▸ Updates.
struct UpdateSettings: View {
    @Environment(WorkspaceModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        LabeledContent("Version") {
            Text(UpdateController.shared.currentVersion?.description ?? "Development build")
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        Toggle("Check for updates automatically", isOn: $settings.checkForUpdates)
        HStack {
            Button("Check Now") { UpdateActions.checkNow() }
            Spacer()
            Button("Releases on GitHub") { NSWorkspace.shared.open(UpdateCheck.releasesPage) }
        }
    }
}
