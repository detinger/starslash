import AppKit
import StarSlashCore
import SwiftUI

/// File ▸ Local History…: the copies of the active document kept in the local recovery store
/// (text before a Replace or link update, discarded edits, the disk version from a conflict,
/// unsaved text), the saved file when the text has unsaved changes, in a Git repository the last
/// committed version, and any file chosen with Compare with File… (another revision of a
/// manuscript), each with its changes against the current text, word by word within a changed
/// line. Restoring one is an undoable edit; the current text is kept as a new snapshot first.
struct LocalHistorySheet: View {
    @Environment(WorkspaceModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let session: DocumentSession

    @State private var versions: [Version]?
    @State private var selection: Version.ID?
    @State private var diff: [LineDiff.Line]?
    @State private var diffState: DiffState = .idle

    private enum DiffState: Equatable { case idle, computing, identical, tooDifferent, ready }

    /// A recovery snapshot, the saved file, the last commit or another file.
    private struct Version: Identifiable, Equatable {
        let id: String
        let title: String
        let detail: String?
        let date: Date
        let text: String
        var isOtherFile = false
    }

    private var selected: Version? { versions?.first { $0.id == selection } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Local History of “\(session.displayName)”").font(.title3.bold())
            Text("Copies kept on this Mac when text could otherwise be lost (never synced), and the last Git commit.")
                .font(.callout).foregroundStyle(.secondary)

            HSplitView {
                list.frame(minWidth: 220, idealWidth: 250, maxWidth: 320)
                changes.frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(minHeight: 320)

            HStack {
                Button("Compare with File…") { chooseFile() }
                if let repository = model.git.repository(for: session.url) {
                    Button("Git History…") {
                        dismiss()
                        // After this sheet has gone: one sheet at a time.
                        Task {
                            try? await Task.sleep(for: .milliseconds(350))
                            model.showHistory(in: repository.root, file: session.url)
                        }
                    }
                    .help("Every commit that changed this file, with what each changed")
                }
                if ExecutableLocator.find("opendiff") != nil {
                    Button("Compare in FileMerge") { if let selected { compare(selected) } }
                        .disabled(selected == nil)
                }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(selected?.isOtherFile == true ? "Replace with This Text" : "Restore This Version") {
                    if let selected {
                        model.restore(selected.text, from: "\(selected.title), \(selected.date.formatted())", in: session)
                        dismiss()
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(selected == nil || diffState == .identical)
            }
        }
        .padding(20)
        .frame(minWidth: 720, idealWidth: 860, minHeight: 480, idealHeight: 560)
        .task {
            if model.localHistoryChoosesFile {
                model.localHistoryChoosesFile = false
                chooseFile()
            } else if let other = model.localHistoryCompareURL {
                model.localHistoryCompareURL = nil
                add(other)
            }
            let url = session.url, current = session.text
            let snapshots = await Task.detached(priority: .userInitiated) { RecoveryStore.snapshots(for: url) }.value
            var found = snapshots.map {
                Version(id: $0.id, title: Self.title(of: $0.kind), detail: nil, date: $0.savedAt, text: $0.text)
            }
            // The file as saved, when the text has changed since (Compare with Saved).
            if let saved = await Task.detached(priority: .userInitiated, operation: { Self.read(url) }).value, saved.text != current {
                found.insert(Version(id: "saved", title: "Saved on disk", detail: "Unsaved changes", date: saved.date, text: saved.text), at: 0)
            }
            if let git = await model.git.executable(),
               let committed = try? await GitStatus.lastCommitted(url, git: git) {
                found.insert(Version(id: "git-\(committed.commit)", title: "Last commit",
                                     detail: "\(committed.commit) \(committed.summary)", date: committed.date, text: committed.text), at: 0)
            }
            // A file chosen meanwhile stays first and selected.
            let chosen = versions?.filter(\.isOtherFile) ?? []
            versions = chosen + found
            if selection == nil { selection = versions?.first?.id }
        }
        .task(id: selection) { await computeDiff() }
    }

    @ViewBuilder
    private var list: some View {
        if let versions, versions.isEmpty {
            ContentUnavailableView("No Local History", systemImage: "clock.arrow.circlepath",
                                   description: Text("Nothing has been kept for this document."))
        } else {
            List(versions ?? [], selection: $selection) { version in
                VStack(alignment: .leading, spacing: 2) {
                    Text(version.title)
                    if let detail = version.detail {
                        Text(detail).font(.caption).lineLimit(1).foregroundStyle(.secondary)
                    }
                    Text(version.date.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
                .tag(version.id)
            }
        }
    }

    @ViewBuilder
    private var changes: some View {
        switch diffState {
        case .idle:
            Color.clear
        case .computing:
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        case .identical:
            ContentUnavailableView("Same as Now", systemImage: "checkmark.circle",
                                   description: Text("This version is the same as the current text."))
        case .tooDifferent:
            ContentUnavailableView("Too Many Changes", systemImage: "doc.on.doc",
                                   description: Text("The versions differ too much to show line by line. Compare them in FileMerge, or restore and look."))
        case .ready:
            VStack(alignment: .leading, spacing: 6) {
                Text("Changes from this version to the current text")
                    .font(.caption).foregroundStyle(.secondary)
                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array((diff ?? []).enumerated()), id: \.offset) { _, line in
                            DiffLineRow(line: line)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .background(Color.themeBackground)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.themePaneBorder))
            }
            .padding(.leading, 8)
        }
    }

    private func computeDiff() async {
        guard let selected else { diffState = .idle; return }
        diffState = .computing
        let old = selected.text, current = session.text
        let task = Task.detached(priority: .userInitiated) { () -> [LineDiff.Line]?? in
            guard let lines = LineDiff.diff(old, current) else { return .some(nil) }
            return LineDiff.highlightingWords(LineDiff.hunks(lines))
        }
        // Clicking through the list cancels the diff of the version left behind.
        let lines = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        guard !Task.isCancelled else { return }
        switch lines {
        case .some(.some(let hunks)):
            diff = hunks
            diffState = hunks.isEmpty ? .identical : .ready
        default:
            diff = nil
            diffState = .tooDifferent
        }
    }

    /// Adds a file to compare the document with, first in the list, and selects it.
    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Compare"
        panel.message = "Choose a file to compare “\(session.displayName)” with."
        panel.directoryURL = session.url.deletingLastPathComponent()
        guard panel.runModal() == .OK, let url = panel.url?.standardizedFileURL else { return }
        add(url)
    }

    /// Puts another file at the top of the list, selected.
    private func add(_ url: URL) {
        Task {
            guard let file = await Task.detached(priority: .userInitiated, operation: { Self.read(url) }).value else {
                model.alert = .init(title: "Couldn’t compare", message: "“\(url.lastPathComponent)” could not be read as text.")
                return
            }
            let version = Version(id: "file-\(url.path)", title: url.lastPathComponent, detail: url.deletingLastPathComponent().path,
                                  date: file.date, text: file.text, isOtherFile: true)
            versions = [version] + (versions ?? []).filter { $0.id != version.id }
            selection = version.id
        }
    }

    /// A text file's contents and modification date (coordinated read; call off the main actor).
    nonisolated private static func read(_ url: URL) -> (text: String, date: Date)? {
        guard let (data, _) = try? CoordinatedFileIO.read(url), let decoded = try? TextFileCodec.decode(data) else { return nil }
        let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
        return (decoded.text, date)
    }

    private func compare(_ version: Version) {
        do {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("\(Branding.supportDirectoryName)-history-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let then = dir.appendingPathComponent("\(version.title) – \(session.displayName)")
            let now = dir.appendingPathComponent("Current – \(session.displayName)")
            try Data(version.text.utf8).write(to: then)
            try Data(session.text.utf8).write(to: now)
            if let opendiff = ExecutableLocator.find("opendiff") {
                Task { _ = try? await ProcessRunner.run(executable: opendiff, arguments: [then.path, now.path]) }
            }
        } catch {
            model.alert = .init(title: "Couldn’t prepare comparison", message: error.localizedDescription)
        }
    }

    static func title(of kind: RecoveryStore.Kind) -> String {
        switch kind {
        case .unsavedBuffer: "Unsaved text"
        case .externalVersion: "Disk version from a conflict"
        case .discardedLocal: "Edits set aside"
        case .beforeReplace: "Before Replace or link update"
        }
    }
}

/// One line of a diff, its changed words marked (also used by the Git History sheet).
struct DiffLineRow: View {
    let line: LineDiff.Line

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(number).frame(width: 44, alignment: .trailing).foregroundStyle(.secondary)
            Text(marker).frame(width: 10)
            if case .skipped = line.kind {
                Text(line.text.isEmpty ? " " : line.text).fixedSize()
            } else {
                Text(highlighted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.system(size: 11.5, design: .monospaced))
        .padding(.horizontal, 8)
        .padding(.vertical, 1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(background)
        .foregroundStyle(isSkipped ? Color.secondary : Color.themeText)
    }

    private var isSkipped: Bool { if case .skipped = line.kind { true } else { false } }

    /// The line with its changed words on a stronger background.
    private var highlighted: AttributedString {
        let text = line.text as NSString
        guard !line.changes.isEmpty else { return AttributedString(line.text.isEmpty ? " " : line.text) }
        var result = AttributedString()
        var location = 0
        let strong = line.kind == .removed ? Color.red.opacity(0.38) : Color.green.opacity(0.38)
        for range in line.changes where range.location >= location && NSMaxRange(range) <= text.length {
            result += AttributedString(text.substring(with: NSRange(location: location, length: range.location - location)))
            var changed = AttributedString(text.substring(with: range))
            changed.backgroundColor = strong
            result += changed
            location = NSMaxRange(range)
        }
        result += AttributedString(text.substring(from: location))
        return result
    }

    private var number: String {
        switch line.kind {
        case .removed: line.oldNumber.map(String.init) ?? ""
        case .skipped: ""
        default: line.newNumber.map(String.init) ?? ""
        }
    }

    private var marker: String {
        switch line.kind {
        case .removed: "−"
        case .added: "+"
        case .same: ""
        case .skipped(let count): "⋯ \(count) unchanged \(count == 1 ? "line" : "lines")"
        }
    }

    private var background: Color {
        switch line.kind {
        case .removed: Color.red.opacity(0.18)
        case .added: Color.green.opacity(0.18)
        default: Color.clear
        }
    }
}
