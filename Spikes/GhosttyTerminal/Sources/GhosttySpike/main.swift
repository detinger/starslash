import AppKit
import GhosttyTerminal

// StarSlash Phase 0 terminal spike.
//
//   swift run GhosttySpike                      interactive window (manual checks)
//   swift run GhosttySpike --selftest --out DIR non-interactive gate tests, then quit
//
// Options: --command "<cmd>" (default: nil = Ghostty's default login shell),
//          --cwd DIR, --iterations N (surface destroy loop, default 20)

struct Options {
    var selftest = false
    var outDir = FileManager.default.currentDirectoryPath + "/results"
    var command: String?
    var cwd: String?
    var iterations = 20

    init(_ args: [String]) {
        var it = args.dropFirst().makeIterator()
        while let a = it.next() {
            switch a {
            case "--selftest": selftest = true
            case "--out": outDir = it.next() ?? outDir
            case "--command": command = it.next()
            case "--cwd": cwd = it.next()
            case "--iterations": iterations = Int(it.next() ?? "") ?? iterations
            default: break
            }
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let options = Options(CommandLine.arguments)
    var controller: TerminalController!
    var panes: [TerminalPane] = []

    func applicationDidFinishLaunching(_: Notification) {
        NSApp.mainMenu = makeMenu()
        // Default Ghostty config rendered by the wrapper; user ~/.config/ghostty is NOT read.
        controller = TerminalController { builder in
            builder.withCustom("clipboard-read", "ask")
            builder.withCustom("clipboard-write", "ask")
        }
        if let issue = controller.lastConfigurationIssue {
            print("config issue: \(issue)")
        }
        NSApp.activate(ignoringOtherApps: true)
        if options.selftest {
            let harness = SelfTest(controller: controller, options: options)
            Task { @MainActor in
                let ok = await harness.runAll()
                NSApp.reply(toApplicationShouldTerminate: true)
                exit(ok ? 0 : 1)
            }
        } else {
            let pane = TerminalPane(
                controller: controller,
                tag: "interactive-\(getpid())",
                workingDirectory: options.cwd ?? NSHomeDirectory(),
                command: options.command,
            )
            panes.append(pane)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool { !options.selftest }

    private func makeMenu() -> NSMenu {
        let main = NSMenu()
        let appItem = NSMenuItem()
        main.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit GhosttySpike", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        let editItem = NSMenuItem()
        main.addItem(editItem)
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Copy", action: Selector(("copy:")), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: Selector(("paste:")), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: Selector(("selectAll:")), keyEquivalent: "a")
        editItem.submenu = edit
        return main
    }
}

setvbuf(stdout, nil, _IOLBF, 0)
let app = NSApplication.shared
app.setActivationPolicy(.regular)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
