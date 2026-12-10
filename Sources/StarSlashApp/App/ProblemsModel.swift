import Foundation
import StarSlashCore

/// The Outline's Problems: what the export would quietly get wrong in the active document.
/// Links, images and footnotes are checked off the main actor after each preview render and when
/// files in the workspace change; citations are checked against the cached bibliography whenever
/// the view asks.
extension WorkspaceModel {
    func checkProblems(in session: DocumentSession) {
        let id = session.id, text = session.text, url = session.url
        let anchors = Set((outlines[id] ?? []).map(\.anchor))
        problemChecks[id]?.cancel()
        problemChecks[id] = Task {
            let found = await Task.detached(priority: .utility) {
                DocumentProblems.check(text, document: url, anchors: anchors, fileExists: Self.fileExists,
                                       defines: LinkedAnchors.shared.defines)
            }.value
            guard !Task.isCancelled, sessions.contains(where: { $0.id == id }) else { return }
            if fileProblems[id] != found { fileProblems[id] = found }
        }
    }

    /// A file or folder; a cloud-only file whose placeholder (`.name.icloud`) is all there is
    /// counts too.
    nonisolated static func fileExists(_ url: URL) -> Bool {
        let manager = FileManager.default
        if manager.fileExists(atPath: url.path) { return true }
        let placeholder = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).icloud")
        return manager.fileExists(atPath: placeholder.path)
    }

    /// All problems of `session`, by line: links and footnotes as last checked, citations now.
    func problems(for session: DocumentSession) -> [DocumentProblems.Problem] {
        let bibliography = bibliography(for: session)
        let frontMatter = frontMatters[session.id] ?? FrontMatter.split(session.text).0
        let remote = Citations.remoteResources(in: frontMatter)
        let citations = DocumentProblems.citations(citationUses[session.id] ?? [], hasBibliography: !bibliography.isEmpty,
                                                   remote: remote, lacks: bibliography.lacks)
        return DocumentProblems.sorted((fileProblems[session.id] ?? []) + citations)
    }

    func showProblems() {
        sidebarMode = .outline
        showSidebar = true
    }

    /// Go ▸ Next Problem (F8) and Previous Problem (⇧F8): selects the next problem after the
    /// caret (or before it), wrapping around, and says what it is in the status bar.
    func goToProblem(next: Bool) {
        guard let session = activeSession else { return }
        let problems = problems(for: session)
        guard !problems.isEmpty else {
            showStatusNote("No problems in this document")
            return
        }
        let here = (cursor.line, cursor.column)
        let target = next
            ? problems.first { ($0.line, $0.column) > here } ?? problems[0]
            : problems.last { ($0.line, $0.column) < here } ?? problems[problems.count - 1]
        openDocument(session.url, line: target.line, column: target.column, length: target.length)
        let index = problems.firstIndex(of: target).map { $0 + 1 } ?? 1
        showStatusNote("\(index) of \(problems.count): \(target.message)")
    }

    func showStatusNote(_ text: String) {
        statusNote = text
        statusNoteTask?.cancel()
        statusNoteTask = Task {
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            statusNote = nil
        }
    }
}

