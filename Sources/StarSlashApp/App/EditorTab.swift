import Foundation

/// A tab of the editor: an open document, a terminal that was opened in or moved to the editor
/// (its running session, or the stopped entry it was when the app last quit), or a file shown
/// read-only in a viewer (`ViewerFile`: an image, a PDF, an office file), or Settings (one for
/// the app, in the shown workspace's tabs: `WorkspaceModel.showSettings`). Tabs are in one order
/// (`WorkspaceModel.tabOrder`); the split editor's panes show tabs of any kind.
enum EditorTab: Hashable, Sendable {
    case document(UUID)
    case terminal(UUID)
    case viewer(UUID)
    case settings

    var documentID: UUID? {
        if case .document(let id) = self { id } else { nil }
    }

    var terminalID: UUID? {
        if case .terminal(let id) = self { id } else { nil }
    }

    var viewerID: UUID? {
        if case .viewer(let id) = self { id } else { nil }
    }
}
