import AppKit
import StarSlashCore
import SwiftUI

/// Where export styles come from (ADR 0010): the ones built into the app, and the user's folder
/// on top of them (Settings ▸ Export ▸ Styles folder), where a style of a built-in one's name
/// replaces it. The app only reads both; it makes the default folder when asked to show it.
extension WorkspaceModel {
    /// The user's styles folder as the settings name it, whether or not it exists.
    var userStylesFolder: StyleFolder {
        styleLibrary?.userFolder
            ?? StyleFolder(root: StyleLibrary.userFolderURL(setting: settings.stylesFolder), origin: .user)
    }

    /// The default folder, made when it is not there yet: nothing to choose, nowhere else to look.
    private var usesDefaultStylesFolder: Bool {
        settings.stylesFolder.isEmpty && (ProcessInfo.processInfo.environment[StyleLibrary.environmentKey] ?? "").isEmpty
    }

    /// Opens the user's styles folder in Finder (its `styles/` in the mdx layout). The default
    /// one is made first when it is not there; a chosen one that is gone (a disk not connected)
    /// is reported instead.
    func showStylesFolder() {
        let folder = userStylesFolder
        if !folder.exists {
            guard usesDefaultStylesFolder else {
                alert = AlertItem(title: "The styles folder isn’t there",
                                  message: "\(folder.root.path) can’t be found. Connect the disk it is on, or choose another folder in Settings ▸ Export.")
                return
            }
            do {
                try FileManager.default.createDirectory(at: folder.root, withIntermediateDirectories: true)
            } catch {
                alert = AlertItem(title: "Couldn’t make the styles folder", message: "\(folder.root.path): \(error.localizedDescription)")
                return
            }
        }
        NSWorkspace.shared.open(folder.isValid ? folder.stylesDirectory : folder.root)
    }

    /// Opens the built-in styles in Finder, to copy one into the user's folder and change it.
    func showBuiltInStyles() {
        guard let builtIn = styleLibrary?.builtIn else { NSSound.beep(); return }
        NSWorkspace.shared.open(builtIn.stylesDirectory)
    }

    func chooseStylesFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Use Folder"
        panel.message = "Your export styles: a folder of style folders (each with a style.css, style.tex or reference.docx), or an mdx library with a styles folder."
        panel.directoryURL = userStylesFolder.exists ? userStylesFolder.root : AppPaths.applicationSupport
        guard panel.runModal() == .OK, let url = panel.url else { return }
        settings.stylesFolder = (url.path as NSString).abbreviatingWithTildeInPath
    }
}

/// Under the style cards: which styles are built in and where the user's own are, with buttons
/// that show both folders.
struct StylesFolderNote: View {
    @Environment(WorkspaceModel.self) private var model

    var body: some View {
        let folder = model.userStylesFolder
        let path = (folder.root.path as NSString).abbreviatingWithTildeInPath
        let own = model.styleLibrary?.styles().filter { $0.origin == .user }.count ?? 0
        VStack(alignment: .leading, spacing: 6) {
            Group {
                if model.styleLibrary?.builtIn == nil {
                    Text("This build has no built-in styles (Resources/Styles is missing); the styles are the ones in \(path).")
                } else if own > 0 {
                    Text("Built-in styles, and \(own == 1 ? "one" : String(own)) of yours from \(path); one of yours with a built-in style’s name replaces it.")
                } else {
                    Text("Built-in styles. For your own, copy a built-in style’s folder into \(path), rename it and change it (Settings ▸ Export chooses another folder).")
                }
            }
            .font(model.settings.font(11))
            .foregroundStyle(Color.themeSidebarText.opacity(0.65))
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                Button("Your Styles Folder") { model.showStylesFolder() }
                    .help("Opens \(path) in Finder")
                if model.styleLibrary?.builtIn != nil {
                    Button("Built-in Styles") { model.showBuiltInStyles() }
                        .help("Opens the app’s own styles in Finder, to copy one")
                }
            }
            .buttonStyle(.link)
            .font(model.settings.font(11))
        }
    }
}

/// Settings ▸ Export: the user's styles folder.
struct StylesFolderSettings: View {
    @Environment(WorkspaceModel.self) private var model

    var body: some View {
        let folder = model.userStylesFolder
        LabeledContent("Your styles") {
            Text((folder.root.path as NSString).abbreviatingWithTildeInPath + (folder.exists ? "" : " (not made yet)"))
                .lineLimit(1)
                .truncationMode(.head)
                .foregroundStyle(.secondary)
                .help(folder.root.path)
        }
        HStack {
            Button("Choose Folder…") { model.chooseStylesFolder() }
            if !model.settings.stylesFolder.isEmpty {
                Button("Use the Default") { model.settings.stylesFolder = "" }
            }
            Spacer()
            Button("Show in Finder") { model.showStylesFolder() }
            if model.styleLibrary?.builtIn != nil {
                Button("Show Built-in Styles") { model.showBuiltInStyles() }
            }
        }
    }
}
