import AppKit
import StarSlashCore
import SwiftUI

struct ExplorerView: View {
    @Environment(WorkspaceModel.self) private var model
    @State private var selection: URL?
    @State private var pendingRename: FileEntry?
    @State private var nameField = ""
    /// Selected by `starslash reveal`: shown, not opened.
    @State private var revealed: URL?
    /// Workspace folders folded away (the macOS skin's sections).
    @State private var collapsedRoots: Set<URL> = []

    var body: some View {
        ScrollViewReader { proxy in
        List(selection: $selection) {
            if model.roots.isEmpty {
                ContentUnavailableView {
                    Label("No Folder Open", systemImage: "folder")
                } description: {
                    Text("Open a folder of Markdown notes. Files stay where they are; nothing is imported.")
                } actions: {
                    Button("Open Folder…") { model.openFolderPanel() }
                }
            }
            if !model.favorites.isEmpty {
                Section {
                    ForEach(model.favorites, id: \.self) { url in
                        FavoriteRow(url: url)
                    }
                } header: {
                    Text("Favorites").font(model.settings.font(11, weight: .semibold))
                }
            }
            WorktreesSection()
            ForEach(model.roots, id: \.self) { root in
                if Workbench.native {
                    // A Mac sidebar's section: folds away from its heading (shown on hover).
                    Section(isExpanded: rootExpansion(root)) {
                        DirectoryChildren(directory: root, depth: 0, actions: actions)
                    } header: {
                        RootHeader(root: root).contextMenu { rootMenu(root) }
                    }
                } else {
                    Section {
                        DirectoryChildren(directory: root, depth: 0, actions: actions)
                    } header: {
                        RootHeader(root: root).contextMenu { rootMenu(root) }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .font(model.settings.font(13))
        .listPaneHeader { header }
        .onAppear {
            model.roots.forEach { model.directoryCache.load($0) }
            selection = model.activeSession?.url
        }
        .onChange(of: model.activeTab) { _, _ in selection = model.activeSession?.url ?? model.activeViewer?.url }
        .onChange(of: model.explorerReveal) { _, request in
            guard let url = request?.url.standardizedFileURL else { return }
            if !model.directoryCache.isDirectory(url) {
                revealed = url
                selection = url
            }
            // The rows of folders just expanded are listed on the next update.
            Task {
                try? await Task.sleep(for: .milliseconds(150))
                withAnimation { proxy.scrollTo(url, anchor: .center) }
            }
        }
        .onChange(of: model.roots) { _, roots in roots.forEach { model.directoryCache.load($0) } }
        // Keyboard navigation moves the selection; clicks open through FileRow's tap action,
        // because a row with a drag source does not reliably change the List selection on macOS.
        .onChange(of: selection) { _, url in
            guard let url, url != model.activeSession?.url, url != model.activeViewer?.url, url != revealed,
                  !model.directoryCache.isDirectory(url) else { return }
            revealed = nil
            model.openDocument(url)
        }
        .alert("Rename", isPresented: Binding(get: { pendingRename != nil }, set: { if !$0 { pendingRename = nil } })) {
            TextField("Name", text: $nameField)
            Button("Rename") { if let entry = pendingRename { rename(entry, to: nameField) } }
            Button("Cancel", role: .cancel) {}
        }
        }
    }

    private var header: some View {
        PaneHeader(title: "Explorer") {
            if Workbench.native {
                // One add button for what can be added, as a Mac sidebar's.
                Menu {
                    Button("New File…") { model.beginNewFile() }
                    Button("New Folder…") { model.beginNewFolder() }
                        .disabled(model.roots.isEmpty)
                    Divider()
                    Button("Open Folder…") { model.openFolderPanel() }
                } label: {
                    Image(systemName: "plus")
                }
                .fixedSize()
                .help("New File, New Folder or Open Folder")
            } else {
                Button { model.beginNewFile() } label: { Image(systemName: "square.and.pencil") }
                    .help(model.keys.label("New File…", "file.newFile"))
                Button { model.openFolderPanel() } label: { Image(systemName: "folder.badge.plus") }
                    .help(model.keys.label("Open Folder…", "file.open"))
            }
            Button { model.directoryCache.collapseAll() } label: { Image(systemName: "chevron.up.chevron.down") }
                .help("Collapse All")
                .disabled(model.directoryCache.expanded.isEmpty)
        }
    }

    @ViewBuilder
    private func rootMenu(_ root: URL) -> some View {
        Button("New File…") { model.beginNewFile(in: root) }
        Button("New Folder…") { model.beginNewFolder(in: root) }
        Button(model.isFavorite(root) ? "Remove from Favorites" : "Add to Favorites") { model.toggleFavorite(root) }
        Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([root]) }
        Button("Open Terminal Here") { model.openTerminal(at: root) }
        Button("Open in Ghostty App") { ExternalTerminal.open(at: root, model: model) }
        Divider()
        Button("Remove Folder from Workspace") { model.removeRoot(root) }
    }

    private func rootExpansion(_ root: URL) -> Binding<Bool> {
        Binding(get: { !collapsedRoots.contains(root) },
                set: { expanded in
                    if expanded { collapsedRoots.remove(root) } else { collapsedRoots.insert(root) }
                })
    }

    private var actions: ExplorerActions {
        ExplorerActions(
            rename: { entry in nameField = entry.name; pendingRename = entry },
            newFile: { dir in model.beginNewFile(in: dir) },
            newFolder: { dir in model.beginNewFolder(in: dir) }
        )
    }

    private func rename(_ entry: FileEntry, to name: String) {
        model.rename(entry.url, to: name)
    }
}

struct ExplorerActions {
    var rename: (FileEntry) -> Void
    var newFile: (URL) -> Void
    var newFolder: (URL) -> Void
}

private struct DirectoryChildren: View {
    @Environment(WorkspaceModel.self) private var model
    let directory: URL
    let depth: Int
    let actions: ExplorerActions

    var body: some View {
        if let entries = model.directoryCache.entries(for: directory) {
            if let error = model.directoryCache.errors[directory] {
                Text(error).font(.caption).foregroundStyle(.secondary)
            }
            ForEach(entries) { entry in
                if entry.isDirectory {
                    DisclosureGroup(isExpanded: expansion(entry.url)) {
                        DirectoryChildren(directory: entry.url, depth: depth + 1, actions: actions)
                    } label: {
                        FileRow(entry: entry, actions: actions)
                    }
                    .id(entry.url.standardizedFileURL)
                } else {
                    FileRow(entry: entry, actions: actions).tag(entry.url.standardizedFileURL)
                        .id(entry.url.standardizedFileURL)
                }
            }
        } else {
            ProgressView().controlSize(.small)
                .onAppear { model.directoryCache.load(directory) }
        }
    }

    private func expansion(_ url: URL) -> Binding<Bool> {
        Binding(
            get: { model.directoryCache.isExpanded(url) },
            set: { newValue in
                if newValue != model.directoryCache.isExpanded(url) { model.directoryCache.toggle(url) }
            }
        )
    }
}

private struct FileRow: View {
    @Environment(WorkspaceModel.self) private var model
    let entry: FileEntry
    let actions: ExplorerActions
    @State private var isDropTarget = false

    var body: some View {
        // A plain HStack rather than Label, and a font on the text and icon themselves: the
        // sidebar list style pins row text to the system sidebar size, which would ignore the
        // app zoom (a font set on the row is not enough).
        HStack(spacing: 6) {
            // Folders in the accent colour in the macOS skin, as Finder's and Notes' sidebars.
            Image(systemName: icon).font(model.settings.font(13))
                .foregroundStyle(entry.isDirectory ? (Workbench.native ? Color.themeAccent : Color.themeChevron)
                                 : Color.themeSidebarText.opacity(0.7))
                .frame(width: 18 * model.settings.zoom)
            HStack(spacing: 4) {
                Text(entry.name).lineLimit(1).truncationMode(.middle)
                    .font(model.settings.font(13))
                    .foregroundStyle(entry.isDirectory || entry.isMarkdown ? Color.themeSidebarText : Color.themeSidebarText.opacity(0.6))
                if entry.cloudStatus == .notDownloaded {
                    Image(systemName: "icloud.and.arrow.down").font(model.settings.font(11)).foregroundStyle(.secondary)
                        .help("In iCloud only — opening downloads it")
                } else if entry.cloudStatus == .downloading {
                    ProgressView().controlSize(.mini)
                }
                Spacer(minLength: 4)
                GitBadge(url: entry.url, isDirectory: entry.isDirectory)
            }
        }
        .font(model.settings.font(13))
        .contentShape(Rectangle())
        .onTapGesture {
            if entry.isDirectory {
                model.directoryCache.toggle(entry.url)
            } else {
                model.openDocument(entry.url)
            }
        }
        .contextMenu {
            if entry.isDirectory {
                Button("New File…") { actions.newFile(entry.url) }
                Button("New Folder…") { actions.newFolder(entry.url) }
            } else {
                Button("Open") { model.openDocument(entry.url) }
                Button("Open With Default App") { NSWorkspace.shared.open(entry.url) }
                if let repository = model.git.repository(for: entry.url) {
                    Button("Git History") { model.showHistory(in: repository.root, file: entry.url) }
                }
            }
            Button(model.isFavorite(entry.url) ? "Remove from Favorites" : "Add to Favorites") { model.toggleFavorite(entry.url) }
            Divider()
            Button("Rename…") { actions.rename(entry) }
            Button("Duplicate") { duplicate() }
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(entry.url.path, forType: .string)
            }
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([entry.url]) }
            Button("Open Terminal Here") {
                model.openTerminal(at: entry.isDirectory ? entry.url : entry.url.deletingLastPathComponent())
            }
            Button("Open in Ghostty App") {
                ExternalTerminal.open(at: entry.isDirectory ? entry.url : entry.url.deletingLastPathComponent(), model: model)
            }
            Divider()
            Button("Move to Trash", role: .destructive) { trash() }
        }
        .onDrag { NSItemProvider(object: entry.url as NSURL) }
        // Dropping on a folder moves into it; on a file, into the file's folder (as in VS Code).
        .onDrop(of: [.fileURL], isTargeted: $isDropTarget) { providers in
            model.acceptDrop(providers, into: entry.isDirectory ? entry.url : entry.url.deletingLastPathComponent())
        }
        .background(isDropTarget ? Color.themeAccent.opacity(0.22) : Color.clear, in: RoundedRectangle(cornerRadius: 4))
    }

    private var icon: String {
        if entry.isDirectory { return "folder" }
        if entry.isMarkdown { return "doc.text" }
        switch entry.url.pathExtension.lowercased() {
        case "png", "jpg", "jpeg", "gif", "svg", "webp", "heic": return "photo"
        case "pdf": return "doc.richtext"
        case "css", "json", "yaml", "yml", "toml", "bib", "lua", "tex": return "curlybraces"
        default: return "doc"
        }
    }

    private func duplicate() {
        let base = entry.url.deletingPathExtension().lastPathComponent
        let ext = entry.url.pathExtension
        let dir = entry.url.deletingLastPathComponent()
        var n = 1
        var target: URL
        repeat {
            let name = n == 1 ? "\(base) copy" : "\(base) copy \(n)"
            target = dir.appendingPathComponent(ext.isEmpty ? name : "\(name).\(ext)")
            n += 1
        } while FileManager.default.fileExists(atPath: target.path)
        do { try FileManager.default.copyItem(at: entry.url, to: target) } catch {
            model.alert = .init(title: "Couldn’t duplicate", message: error.localizedDescription)
        }
    }

    private func trash() {
        if let open = model.allSessions.first(where: { $0.url == entry.url }), open.isDirty {
            model.alert = .init(title: "“\(entry.name)” has unsaved changes", message: "Save or close it before moving it to the Trash.")
            return
        }
        NSWorkspace.shared.recycle([entry.url]) { _, error in
            if let error {
                Task { @MainActor in model.alert = .init(title: "Couldn’t move to Trash", message: error.localizedDescription) }
            }
        }
    }
}

/// A workspace folder's section header; files dropped on it move to the folder's top level.
private struct RootHeader: View {
    @Environment(WorkspaceModel.self) private var model
    let root: URL
    @State private var isDropTarget = false

    var body: some View {
        HStack {
            Text(root.lastPathComponent).font(model.settings.font(11, weight: .semibold))
            Spacer()
        }
        .contentShape(Rectangle())
        .onDrop(of: [.fileURL], isTargeted: $isDropTarget) { providers in model.acceptDrop(providers, into: root) }
        .background(isDropTarget ? Color.themeAccent.opacity(0.22) : Color.clear, in: RoundedRectangle(cornerRadius: 4))
    }
}

/// A pinned file or folder; dimmed when it no longer exists.
/// VS Code's letters for Git changes; a dot on a folder with changes inside.
struct GitBadge: View {
    @Environment(WorkspaceModel.self) private var model
    let url: URL
    let isDirectory: Bool

    var body: some View {
        if isDirectory {
            if model.git.containsChanges(in: url) {
                Circle().fill(Color.themeSidebarText.opacity(0.45))
                    .frame(width: 5 * model.settings.zoom, height: 5 * model.settings.zoom)
                    .help("Contains changes")
            }
        } else if let change = model.git.change(for: url) {
            Text(change.rawValue)
                .font(model.settings.font(11, weight: .semibold).monospaced())
                .foregroundStyle(Self.color(change))
                .help(Self.description(change))
                .accessibilityLabel(Self.description(change))
        }
    }

    /// AppKit system colours: SwiftUI's own (`.yellow` …) lost their colour in the sidebar list.
    /// Yellow is hard to read on the light macOS skin, so it is orange there.
    static func color(_ change: GitStatus.Change) -> Color {
        switch change {
        case .modified, .renamed: Color(nsColor: Workbench.native ? .systemOrange : .systemYellow)
        case .added, .untracked: Color(nsColor: .systemGreen)
        case .deleted, .conflicted: Color(nsColor: .systemRed)
        }
    }

    static func description(_ change: GitStatus.Change) -> String {
        switch change {
        case .modified: "Modified"
        case .added: "Added"
        case .deleted: "Deleted"
        case .renamed: "Renamed"
        case .untracked: "Untracked"
        case .conflicted: "Conflict"
        }
    }
}

private struct FavoriteRow: View {
    @Environment(WorkspaceModel.self) private var model
    let url: URL

    var body: some View {
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
        return HStack(spacing: 6) {
            Image(systemName: isDirectory.boolValue ? "folder" : "star").font(model.settings.font(13))
                .foregroundStyle(isDirectory.boolValue ? Color.themeChevron : Color.themeAccent)
                .frame(width: 18 * model.settings.zoom)
            Text(url.lastPathComponent).font(model.settings.font(13)).lineLimit(1).truncationMode(.middle)
                .foregroundStyle(Color.themeSidebarText.opacity(exists ? 1 : 0.45))
                .strikethrough(!exists)
        }
        .font(model.settings.font(13))
        .contentShape(Rectangle())
        .onTapGesture { model.openFavorite(url) }
        .help(exists ? url.path : "\(url.path) (no longer exists)")
        .contextMenu {
            Button("Open") { model.openFavorite(url) }.disabled(!exists)
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }.disabled(!exists)
            Divider()
            Button("Remove from Favorites") { model.toggleFavorite(url) }
        }
    }
}

extension DirectoryCache {
    func isDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }
}
