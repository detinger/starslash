import AppKit
import StarSlashCore

/// StarSlash ▸ Install Command Line Tool…: links ~/.local/bin/starslash to the tool inside the
/// app (`CommandLineToolLink`), says whether a new Terminal window will find it, and offers to
/// remove it again. The app's own terminals have the command without it.
@MainActor
enum CommandLineToolActions {
    private static var command: String { Branding.cliName }

    static func show() {
        let app = Bundle.main.bundleURL
        guard app.pathExtension == "app" else {
            return inform("The command-line tool comes with the built app",
                          "This is a development run without the app around it. Build StarSlash.app with Scripts/build-app.sh, or install the command with Scripts/install-cli.sh.")
        }
        if let problem = AppLocation.problem(with: app) {
            return inform("Move \(Branding.productName) to Applications first", problem)
        }
        let tool = CommandLineToolLink(app: app)
        let link = (tool.link.path as NSString).abbreviatingWithTildeInPath
        switch tool.state {
        case .installed:
            let alert = NSAlert()
            alert.messageText = "The \(command) command is installed"
            alert.informativeText = "\(link) runs the command-line tool inside \(Branding.productName): open files and folders in the app, export documents and more. Type “\(command) --help” in Terminal to see what it does."
            alert.addButton(withTitle: "OK")
            alert.addButton(withTitle: "Uninstall")
            if alert.runModal() == .alertSecondButtonReturn {
                do {
                    try tool.uninstall()
                    inform("The \(command) command is removed", "\(link) is gone. Install it again from the \(Branding.productName) menu.")
                } catch {
                    fail(error)
                }
            }
        case .otherProgram:
            fail(CommandLineToolLink.Failure.otherProgram(link))
        case .missing, .otherCopy:
            let alert = NSAlert()
            alert.messageText = "Install the \(command) command?"
            var text = "Adds \(link), a link to the command-line tool inside \(Branding.productName), so Terminal knows “\(command)”: open files and folders in the app, export documents and more. It needs no administrator password, and updating the app updates it."
            if case .otherCopy(let path) = tool.state {
                text += "\n\nIt replaces the link to another copy of \(Branding.productName): \((path as NSString).abbreviatingWithTildeInPath)."
            }
            alert.informativeText = text
            alert.addButton(withTitle: "Install")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            do {
                try tool.install()
            } catch {
                return fail(error)
            }
            Task {
                let path = await CommandLineToolLink.loginShellPath()
                installed(tool, onPath: path.map(tool.isOnPath))
            }
        }
    }

    private static func installed(_ tool: CommandLineToolLink, onPath: Bool?) {
        let alert = NSAlert()
        alert.messageText = "The \(command) command is installed"
        let folder = (tool.link.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
        if onPath == true {
            alert.informativeText = "Open a new Terminal window and type “\(command) --help”."
            alert.addButton(withTitle: "OK")
            alert.runModal()
            return
        }
        let why = onPath == nil ? "\(Branding.productName) couldn’t tell whether your shell looks in \(folder)." : "Your shell doesn’t look in \(folder) yet."
        alert.informativeText = "\(why) Add this line to ~/.zprofile, then open a new Terminal window:\n\n\(tool.pathLine)"
        alert.addButton(withTitle: "Copy Line")
        alert.addButton(withTitle: "OK")
        if alert.runModal() == .alertFirstButtonReturn {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(tool.pathLine, forType: .string)
        }
    }

    private static func inform(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.runModal()
    }

    private static func fail(_ error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "The \(command) command isn’t installed"
        alert.informativeText = error.localizedDescription
        alert.runModal()
    }
}
