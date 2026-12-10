import AppKit
import StarSlashCore
import SwiftUI

/// Hosts a document's native editor (the active one's, or one pane's of the split editor).
/// Switching tabs swaps in that document's own scroll view, so text, undo, selection and scroll
/// position survive tab changes. A document's editor is in one place at a time: the split editor
/// never shows a document in both panes (`SplitPanes`).
struct EditorView: NSViewRepresentable {
    let session: DocumentSession
    let registry: EditorRegistry
    /// Whether a newly shown document takes keyboard focus (false for the split editor's pane
    /// that is not focused).
    var takesFocus = true

    func makeNSView(context: Context) -> NSView {
        let container = MovableViewContainer()
        install(in: container)
        return container
    }

    func updateNSView(_ container: NSView, context: Context) {
        guard let container = container as? MovableViewContainer else { return }
        install(in: container)
    }

    private func install(in container: MovableViewContainer) {
        let editor = registry.editor(for: session)
        // A container on its way out does not take back an editor its successor holds.
        guard editor.claim.mayInstall(in: container, showing: session.id) else { return }
        container.onEnterWindow = { [weak container] in
            if let container { install(in: container) }
        }
        let scrollView = editor.scrollView
        guard scrollView.superview !== container else { return }
        container.subviews.forEach { $0.removeFromSuperview() }
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: container.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        if takesFocus { DispatchQueue.main.async { registry.focus(session) } }
    }
}
