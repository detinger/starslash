import AppKit
import GhosttyTerminal

/// One window hosting one embedded Ghostty surface whose backend is
/// Ghostty's own `.exec` termio (Ghostty allocates the PTY and spawns the
/// shell). This is the shape a StarSlash `TerminalAdapter` would wrap.
@MainActor
final class TerminalPane: NSObject, NSWindowDelegate {
    let tag: String
    let window: NSWindow
    private(set) var view: AppTerminalView?
    private(set) var surface: TerminalSurface?

    var title = ""
    var pwd = ""
    var grid: (cols: Int, rows: Int) = (0, 0)
    var closed: (fired: Bool, processAlive: Bool) = (false, false)
    var commandsFinished: [Int?] = []
    var onWindowClose: ((TerminalPane) -> Void)?

    init(
        controller: TerminalController,
        tag: String,
        workingDirectory: String,
        command: String?,
        size: NSSize = NSSize(width: 820, height: 520),
    ) {
        self.tag = tag
        window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false,
        )
        super.init()
        window.isReleasedWhenClosed = false
        window.title = "StarSlash Ghostty spike [\(tag)]"
        window.delegate = self

        let view = AppTerminalView(frame: NSRect(origin: .zero, size: size))
        view.delegate = self
        view.configuration = TerminalSurfaceOptions(
            backend: .exec,
            workingDirectory: workingDirectory,
            envVars: [
                "STARSLASH_TERMINAL_TAG": tag,
                "COLORTERM": "truecolor",
            ],
            command: command,
            waitAfterCommand: false,
        )
        view.controller = controller
        view.autoresizingMask = [.width, .height]
        window.contentView = view
        self.view = view
        window.center()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)
    }

    /// Explicit teardown: frees the ghostty surface (which hangs up the PTY
    /// and signals the child), then drops the view. Mirrors what an app tab
    /// close must do; relying on `deinit` alone is discouraged by the wrapper.
    /// Host backstop (see SessionReaper). Off = measure Ghostty-only behaviour.
    var reapSessionOnDestroy = true
    private(set) var reaped: [SessionReaper.Member] = []

    func destroy(closeWindow: Bool = true) {
        let members = reapSessionOnDestroy ? SessionReaper.members(ofTTY: view?.ttyName) : []
        view?.controller = nil // tearDownSurface -> ghostty_surface_free
        if !members.isEmpty {
            reaped = members
            SessionReaper.reap(members) { print($0) }
        }
        view?.removeFromSuperview()
        view = nil
        surface = nil
        if closeWindow { window.close() }
    }

    // MARK: Input helpers

    func run(_ commandLine: String) {
        guard let view else { return }
        view.paste(text: commandLine)
        view.sendKey(.enter)
    }

    func ctrlC() { view?.sendKey(.c, modifiers: .ctrl) }
    func ctrlZ() { view?.sendKey(.z, modifiers: .ctrl) }
    func ctrlD() { view?.sendKey(.d, modifiers: .ctrl) }

    /// Reads the whole screen + scrollback through Ghostty's own grid:
    /// `select_all` then read the selection (no pasteboard involved).
    func readScreenText() -> String? {
        guard let view, let surface else { return nil }
        guard view.performBindingAction("select_all") else { return nil }
        let text = surface.readSelection()
        _ = view.performBindingAction("clear_selection")
        return text
    }

    var foregroundPid: pid_t? { view?.foregroundPid }
    var ttyName: String? { view?.ttyName }

    // MARK: NSWindowDelegate

    func windowWillClose(_: Notification) {
        onWindowClose?(self)
        if view != nil { destroy(closeWindow: false) }
    }
}

extension TerminalPane:
    TerminalSurfaceLifecycleDelegate,
    TerminalSurfaceCloseDelegate,
    TerminalSurfaceTitleDelegate,
    TerminalSurfacePwdDelegate,
    TerminalSurfaceResizeDelegate,
    TerminalSurfaceCommandFinishedDelegate
{
    func terminalDidAttachSurface(_ surface: TerminalSurface) { self.surface = surface }
    func terminalDidDetachSurface() { surface = nil }
    func terminalDidClose(processAlive: Bool) { closed = (true, processAlive) }
    func terminalDidChangeTitle(_ title: String) {
        self.title = title
        window.title = "[\(tag)] \(title)"
    }
    func terminalDidChangeWorkingDirectory(_ path: String) { pwd = path }
    func terminalDidResize(columns: Int, rows: Int) { grid = (columns, rows) }
    func terminalDidFinishCommand(exitCode: Int?, durationNanos _: UInt64) {
        commandsFinished.append(exitCode)
    }
}
