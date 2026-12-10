import AppKit
import StarSlashCore

/// File ▸ New from Template: templates from each workspace folder's `.starslash/templates` and
/// from this Mac's templates folder, listed off the main actor and kept in `templates`.
extension WorkspaceModel {
    var templateFolders: [URL] {
        roots.map(DocumentTemplates.workspaceFolder(root:)) + [DocumentTemplates.userFolder]
    }

    /// Lists the templates again (at launch, when the app becomes active, when the workspace or
    /// a workspace templates folder changes).
    func reloadTemplates() {
        let folders = templateFolders
        Task {
            let found = await Task.detached(priority: .utility) { DocumentTemplates.list(in: folders) }.value
            if found != templates { templates = found }
        }
    }

    /// Asks for a name (in the folder New File uses), then creates the file from the template.
    func beginNewFile(from template: DocumentTemplates.Template) {
        guard let folder = newItemFolder else {
            newFileWithSavePanel(template: template)
            return
        }
        newItemRequest = NewItemRequest(folder: folder, isFolder: false,
                                        name: FileNaming.availableName("\(template.name).md", in: folder), template: template)
    }

    /// The template's text with its placeholders filled for a file named `fileName`. Reads the
    /// template coordinated; call off the main actor.
    nonisolated static func templateContents(_ template: DocumentTemplates.Template, fileName: String) throws -> Data {
        let (data, _) = try CoordinatedFileIO.read(template.url)
        let text = try TextFileCodec.decode(data).text
        let title = (fileName as NSString).deletingPathExtension
        return Data(DocumentTemplates.fill(text, title: title, date: Date()).utf8)
    }

    /// File ▸ New from Template ▸ Open Templates Folder: this Mac's folder (created if needed).
    func openTemplatesFolder() {
        let folder = DocumentTemplates.userFolder
        do {
            try AppPaths.ensureDirectory(folder)
        } catch {
            showError("Couldn’t create the templates folder", error)
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([folder])
        reloadTemplates()
    }
}
