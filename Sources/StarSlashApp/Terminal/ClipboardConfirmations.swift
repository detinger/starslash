import AppKit
import GhosttyTerminal
import StarSlashCore

/// Asks the user about terminal clipboard requests, one at a time, as a sheet on the main window.
/// Cancel is the default button: Return never lets a program read the clipboard or a pasted
/// command run. What the request concerns is shown in the alert only, never in a notification.
@MainActor
final class ClipboardConfirmations {
    private struct Pending {
        let session: TerminalSession
        let request: TerminalClipboardConfirmationRequest
        let prompt: ClipboardPrompt
    }

    private var queue: [Pending] = []
    private var asking = false
    #if DEBUG
    private var debugAnswered = 0
    #endif

    func ask(_ request: TerminalClipboardConfirmationRequest, from session: TerminalSession, workspace: String?) {
        let kind: ClipboardPrompt.Kind = switch request.kind {
        case .paste: .paste
        case .osc52Read: .read
        case .osc52Write: .write
        }
        let prompt = ClipboardPrompt(kind: kind, terminal: session.title, workspace: workspace, contents: request.contents)
        queue.append(Pending(session: session, request: request, prompt: prompt))
        // Asked after Ghostty's callback has returned.
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.next() } }
    }

    private func next() {
        guard !asking, !queue.isEmpty else { return }
        let pending = queue.removeFirst()
        // A terminal closed while its request waited: Ghostty has already denied it.
        guard pending.session.view != nil else { pending.request.respond(allow: false); return next() }
        asking = true

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = pending.prompt.title
        alert.informativeText = pending.prompt.message
        alert.accessoryView = Self.previewView(pending.prompt.preview)
        let cancel = alert.addButton(withTitle: pending.request.kind == .paste ? "Cancel" : "Deny")
        cancel.keyEquivalent = "\r"
        let allow = alert.addButton(withTitle: pending.prompt.allowLabel)
        allow.keyEquivalent = ""
        if let remember = pending.prompt.rememberLabel { alert.addButton(withTitle: remember) }

        let finish: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            switch response {
            case .alertSecondButtonReturn:
                pending.request.respond(allow: true)
            case .alertThirdButtonReturn:
                pending.session.clipboardAllowed.insert(pending.request.kind)
                pending.request.respond(allow: true)
            default:
                pending.request.respond(allow: false)
            }
            self?.asking = false
            self?.next()
        }
        if !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
        #if DEBUG
        if debugAnswer(alert, pending.request.kind, finish) { return }
        #endif
        if let window = NSApp.mainWindow ?? NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }) {
            alert.beginSheetModal(for: window, completionHandler: finish)
        } else {
            finish(alert.runModal())
        }
    }

    /// The text concerned, selectable, in a small scrolling monospaced box.
    private static func previewView(_ text: String) -> NSView {
        let scroll = NSTextView.scrollableTextView()
        scroll.frame = NSRect(x: 0, y: 0, width: 360, height: 110)
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        if let textView = scroll.documentView as? NSTextView {
            textView.string = text
            textView.isEditable = false
            textView.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
            textView.textContainerInset = NSSize(width: 4, height: 4)
        }
        return scroll
    }

    #if DEBUG
    /// STARSLASH_DEBUG_CLIPBOARD=deny|allow|always[,…] answers, in order, without the user, after saving the
    /// alert's own window to STARSLASH_DEBUG_CLIPBOARD_IMAGE (sheets are not in window snapshots).
    private func debugAnswer(_ alert: NSAlert, _ kind: TerminalClipboardRequestKind,
                             _ finish: @escaping (NSApplication.ModalResponse) -> Void) -> Bool {
        let env = ProcessInfo.processInfo.environment
        guard let answers = env["STARSLASH_DEBUG_CLIPBOARD"]?.split(separator: ",") else { return false }
        let answer = answers[min(debugAnswered, answers.count - 1)]
        debugAnswered += 1
        alert.layout()
        print("clipboard prompt: \(kind) – \(alert.messageText) – \(alert.informativeText)")
        if let path = env["STARSLASH_DEBUG_CLIPBOARD_IMAGE"], let view = alert.window.contentView,
           let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        }
        let response: NSApplication.ModalResponse = switch answer {
        case "allow": .alertSecondButtonReturn
        case "always": .alertThirdButtonReturn
        default: .alertFirstButtonReturn
        }
        print("clipboard answer: \(answer)")
        finish(response)
        return true
    }
    #endif
}
