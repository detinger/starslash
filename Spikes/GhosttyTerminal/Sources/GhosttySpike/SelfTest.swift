import AppKit
import CoreImage
import IOSurface
import Darwin
import GhosttyTerminal

/// Non-interactive gate checks. Every observation about the shell comes from
/// outside the wrapper (ps, files the shell writes) or from Ghostty's own grid
/// (select_all + read selection), so results do not trust wrapper claims.
@MainActor
final class SelfTest {
    let controller: TerminalController
    let options: Options
    let out: URL
    let workDir: String
    private var log: [String] = []
    private var failures: [String] = []

    init(controller: TerminalController, options: Options) {
        self.controller = controller
        self.options = options
        out = URL(fileURLWithPath: options.outDir, isDirectory: true)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        // A cwd with spaces + non-ASCII to exercise path handling.
        let wd = out.appendingPathComponent("work dir é ✱", isDirectory: true)
        try? FileManager.default.createDirectory(at: wd, withIntermediateDirectories: true)
        workDir = wd.path
    }

    // MARK: - Utilities

    func note(_ s: String) {
        print(s)
        log.append(s)
    }

    func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
        let d = detail()
        note("\(ok ? "PASS" : "FAIL") \(name)\(d.isEmpty ? "" : " — \(d)")")
        if !ok { failures.append(name) }
    }

    func sleep(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }

    @discardableResult
    func waitUntil(_ timeoutMs: Int, poll: Int = 200, _ cond: () -> Bool) async -> Bool {
        var waited = 0
        while waited < timeoutMs {
            if cond() { return true }
            await sleep(poll)
            waited += poll
        }
        return cond()
    }

    func readFile(_ name: String) -> String? {
        try? String(contentsOf: out.appendingPathComponent(name), encoding: .utf8)
    }

    func removeFile(_ name: String) { try? FileManager.default.removeItem(at: out.appendingPathComponent(name)) }

    func shellQuote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    /// The interactive zsh under our process (through /usr/bin/login when Ghostty wraps it).
    /// NOTE: `ps -E` cannot show the environment of a zsh started through the
    /// setuid /usr/bin/login wrapper (P_SUGID taint), so shells are identified
    /// as *new* zsh descendants of this process rather than by env tag.
    func shellRow(for pane: TerminalPane) -> ProcessRow? {
        let baseline = baselines[pane.tag] ?? []
        return ProcessProbe.descendants().first { $0.executableName == "zsh" && !baseline.contains($0.pid) }
    }

    private var baselines: [String: Set<pid_t>] = [:]

    func makePane(_ tag: String, size: NSSize = NSSize(width: 820, height: 520)) -> TerminalPane {
        baselines[tag] = Set(ProcessProbe.descendants().map(\.pid))
        return TerminalPane(controller: controller, tag: tag, workingDirectory: workDir, command: options.command, size: size)
    }

    /// zsh/login processes reparented to launchd (ppid 1) that did not exist at start.
    var initialOrphans: Set<pid_t> = []
    func newOrphans() -> [ProcessRow] {
        ProcessProbe.all().filter {
            $0.ppid == 1 && !initialOrphans.contains($0.pid)
                && ($0.executableName == "zsh" || $0.command.hasPrefix("/usr/bin/login") || $0.command.hasPrefix("sleep "))
        }
    }

    /// Wait until the shell has printed a prompt, i.e. is reading input.
    func waitForShell(_ pane: TerminalPane, timeoutMs: Int = 8000) async -> ProcessRow? {
        var row: ProcessRow?
        _ = await waitUntil(timeoutMs) {
            row = shellRow(for: pane)
            return row != nil
        }
        // Give zsh time to finish rc files and draw a prompt (OSC 133/7 from integration).
        _ = await waitUntil(3000) { !pane.pwd.isEmpty }
        await sleep(400)
        // Re-read: zsh moves itself into its own process group only once job control is up.
        return shellRow(for: pane) ?? row
    }

    func runAndWait(_ pane: TerminalPane, _ cmd: String, file: String, timeoutMs: Int = 5000) async -> String? {
        removeFile(file)
        let path = out.appendingPathComponent(file).path
        pane.run("{ \(cmd) ; } > \(shellQuote(path)) 2>&1")
        var text: String?
        _ = await waitUntil(timeoutMs) {
            text = readFile(file)
            return text.map { !$0.isEmpty } ?? false
        }
        await sleep(150)
        return readFile(file) ?? text
    }

    // MARK: - Tests

    func runAll() async -> Bool {
        initialOrphans = Set(ProcessProbe.all().filter { $0.ppid == 1 }.map(\.pid))
        note("== GhosttySpike selftest pid=\(getpid()) date=\(Date())")
        note("command option: \(options.command ?? "<nil: Ghostty default shell>")  cwd: \(workDir)")
        note("GHOSTTY_RESOURCES_DIR=\(ProcessInfo.processInfo.environment["GHOSTTY_RESOURCES_DIR"] ?? "<unset>") resources=\(GhosttyRuntimeResources.directoryURL?.path ?? "nil")")

        await testMainPane()
        await testCloseWhileChildrenRun(reaper: false)
        await testCloseWhileChildrenRun(reaper: true)
        await testShellExitClosesSurface()
        await testTUIAndAgents()
        await testDestroyLoop(options.iterations)

        await sleep(1000)
        let leftovers = ProcessProbe.descendants()
        check("no descendants at end", leftovers.isEmpty, leftovers.map(\.description).joined(separator: "; "))

        note("== \(failures.isEmpty ? "ALL PASS" : "FAILURES: \(failures.joined(separator: ", "))")")
        try? log.joined(separator: "\n").appending("\n")
            .write(to: out.appendingPathComponent("selftest.log"), atomically: true, encoding: .utf8)
        return failures.isEmpty
    }

    /// T1–T5: start, environment, cwd, resize, Ctrl-C, screenshot, teardown.
    func testMainPane() async {
        note("-- T1 start real zsh under a PTY")
        let pane = makePane("main-\(getpid())")
        let t0 = Date()
        let shell = await waitForShell(pane)
        note(String(format: "shell detected after %.0f ms", Date().timeIntervalSince(t0) * 1000))
        let tree = ProcessProbe.descendants()
        note("process tree under spike:\n  " + tree.map(\.description).joined(separator: "\n  "))
        guard let shell else {
            check("zsh child exists", false, "no tagged zsh found")
            pane.destroy()
            return
        }
        check("zsh child exists", true, shell.description)
        check("zsh has controlling tty", shell.tty != "??" && !shell.tty.isEmpty, shell.tty)
        check("zsh is session/pgrp leader of its tty", shell.pgid == shell.pid, "pgid=\(shell.pgid) pid=\(shell.pid)")
        check("zsh is a login shell (argv0 starts with -)", shell.command.hasPrefix("-") || shell.command.contains(" -l"), shell.command)
        note("wrapper foregroundPid=\(pane.foregroundPid.map(String.init) ?? "nil") ttyName=\(pane.ttyName ?? "nil")")
        check("wrapper foregroundPid == shell pid at idle prompt", pane.foregroundPid == shell.pid)
        check("wrapper ttyName matches ps tty", pane.ttyName.map { $0.hasSuffix(shell.tty) } ?? false, "\(pane.ttyName ?? "nil") vs \(shell.tty)")
        check("OSC 7 pwd reported via shell integration", pane.pwd.contains("work dir"), pane.pwd)

        note("-- T2 environment / cwd / output")
        let env = await runAndWait(pane, #"echo "TERM=$TERM"; echo "COLORTERM=$COLORTERM"; echo "TERM_PROGRAM=$TERM_PROGRAM"; echo "PWD=$PWD"; echo "COLS=$COLUMNS LINES=$LINES"; echo "STTY=$(stty size)"; echo "TTY=$(tty)"; echo "SHELL=$SHELL"; echo "LANG=$LANG"; echo "GHOSTTY_RESOURCES_DIR=$GHOSTTY_RESOURCES_DIR"; echo "TAG=$STARSLASH_TERMINAL_TAG"; echo "ZSH=$ZSH_VERSION"; echo "IA=$([[ -o interactive ]] && echo y) LOGIN=$([[ -o login ]] && echo y)"; infocmp -x xterm-ghostty >/dev/null 2>&1 && echo TERMINFO_OK; echo "TERMINFO=$TERMINFO""#, file: "t2-env.txt")
        note("t2-env.txt:\n" + (env ?? "<none>"))
        check("command executed in PTY (output file written)", env != nil)
        let envText = env ?? ""
        check("TERM is xterm-ghostty", envText.contains("TERM=xterm-ghostty"))
        check("terminfo resolvable", envText.contains("TERMINFO_OK"))
        check("cwd honoured (spaces + unicode)", envText.contains("PWD=\(workDir)"))
        check("tty is a /dev/ttys*", envText.contains("TTY=/dev/ttys"))
        check("interactive login zsh", envText.contains("IA=y LOGIN=y"))
        check("host env var injected", envText.contains("TAG=\(pane.tag)"))
        let cols1 = envText.split(separator: "\n").first { $0.hasPrefix("COLS=") }.map(String.init) ?? ""
        note("grid via delegate: \(pane.grid.cols)x\(pane.grid.rows); shell says \(cols1)")
        check("zsh COLUMNS/LINES match Ghostty grid", cols1.hasPrefix("COLS=\(pane.grid.cols) LINES=\(pane.grid.rows)"))
        check("stty size matches Ghostty grid", envText.contains("STTY=\(pane.grid.rows) \(pane.grid.cols)"))

        // Read back what Ghostty rendered into its grid.
        pane.run("printf 'GRID_MARK_%s\\n' ✓ 漢字")
        await sleep(700)
        let screen = pane.readScreenText()
        try? (screen ?? "<nil>").write(to: out.appendingPathComponent("t2-screen.txt"), atomically: true, encoding: .utf8)
        check("grid contains rendered output (select_all+readSelection)", screen?.contains("GRID_MARK_✓") ?? false)
        check("wide CJK glyphs in grid", screen?.contains("漢字") ?? false)

        note("-- T3 resize -> TIOCSWINSZ / SIGWINCH")
        let before = pane.grid
        pane.window.setContentSize(NSSize(width: 1240, height: 700))
        await waitUntil(2000) { pane.grid.cols != before.cols }
        await sleep(300)
        let after = pane.grid
        let sz = await runAndWait(pane, "stty size; echo $COLUMNS", file: "t3-size.txt")
        note("before \(before.cols)x\(before.rows) after \(after.cols)x\(after.rows); stty/tput: \(sz?.replacingOccurrences(of: "\n", with: " | ") ?? "nil")")
        check("grid grew on window resize", after.cols > before.cols && after.rows > before.rows)
        check("PTY winsize follows grid", sz?.contains("\(after.rows) \(after.cols)") ?? false)
        check("SIGWINCH reached zsh ($COLUMNS updated)", sz?.contains("\n\(after.cols)") ?? false)
        // Shrink again (common split/drag case).
        pane.window.setContentSize(NSSize(width: 640, height: 400))
        await waitUntil(2000) { pane.grid.cols < after.cols }
        await sleep(300)
        let sz2 = await runAndWait(pane, "stty size", file: "t3-size2.txt")
        check("PTY winsize follows shrink", sz2?.contains("\(pane.grid.rows) \(pane.grid.cols)") ?? false, "\(pane.grid) vs \(sz2 ?? "nil")")

        note("-- T4 Ctrl-C to foreground job")
        pane.window.setContentSize(NSSize(width: 820, height: 520))
        await sleep(300)
        pane.run("sleep 100")
        var sleepRow: ProcessRow?
        await waitUntil(3000) {
            sleepRow = ProcessProbe.descendants().first { $0.command == "sleep 100" }
            return sleepRow != nil
        }
        if let sleepRow {
            note("sleep: \(sleepRow)")
            check("sleep is foreground pgrp of tty", sleepRow.tpgid == sleepRow.pgid && sleepRow.pgid != shell.pid)
            check("wrapper foregroundPid reports the job", pane.foregroundPid == sleepRow.pgid, "\(pane.foregroundPid.map(String.init) ?? "nil")")
            pane.ctrlC()
            let gone = await waitUntil(2000) { !ProcessProbe.isAlive(sleepRow.pid) }
            check("Ctrl-C (sendKey .c+.ctrl) killed sleep", gone)
            check("shell survived Ctrl-C", ProcessProbe.isAlive(shell.pid))
            let st = await runAndWait(pane, "echo LAST_STATUS=$?", file: "t4-status.txt")
            note("after ^C: \(st ?? "nil")")
            check("exit status 130 after ^C", st?.contains("LAST_STATUS=130") ?? false)

            note("-- T4b Ctrl-Z suspends foreground job")
            pane.run("sleep 101")
            var z: ProcessRow?
            await waitUntil(3000) { z = ProcessProbe.descendants().first { $0.command == "sleep 101" }; return z != nil }
            if let z0 = z {
                pane.ctrlZ()
                await waitUntil(2000) { ProcessProbe.all().first { $0.pid == z0.pid }?.stat.hasPrefix("T") ?? false }
                let row = ProcessProbe.all().first { $0.pid == z0.pid }
                check("Ctrl-Z stopped job (stat T)", row?.stat.hasPrefix("T") ?? false, row?.description ?? "gone")
                let jobs = await runAndWait(pane, "jobs -l", file: "t4-jobs.txt")
                note("jobs: \(jobs ?? "nil")")
                pane.run("kill -9 %1")
                let gone = await waitUntil(2000) { !ProcessProbe.isAlive(z0.pid) }
                check("stopped job killed via job control", gone)
            } else {
                check("sleep 101 started", false)
            }
        } else {
            check("sleep 100 started", false)
        }

        note("-- T5 screenshot")
        note("window visible(occlusion)=\(pane.window.occlusionState.contains(.visible)) isKey=\(pane.window.isKeyWindow) appActive=\(NSApp.isActive)")
        pane.window.orderFrontRegardless()
        await sleep(500)
        note("after orderFrontRegardless: visible=\(pane.window.occlusionState.contains(.visible))")
        pane.run("clear; printf '\\e[1;32mStarSlash\\e[0m embedded Ghostty \\e[38;2;255;120;0mtruecolor\\e[0m ✓ 漢字 🙂\\n'; ls -la; echo $TERM $COLORTERM")
        await sleep(1200)
        if let img = pane.view?.snapshotImage(), let tiff = img.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff), let png = rep.representation(using: .png, properties: [:])
        {
            try? png.write(to: out.appendingPathComponent("t5-cacheDisplay.png"))
            note("cacheDisplay snapshot: \(rep.pixelsWide)x\(rep.pixelsHigh)")
        }
        // cacheDisplay is best-effort for Metal; read the presented IOSurface directly.
        if let view = pane.view, let png = Self.presentedSurfacePNG(view.layer) {
            try? png.write(to: out.appendingPathComponent("t5-iosurface.png"))
            note("IOSurface capture: \(png.count) bytes")
        } else {
            note("IOSurface capture: no IOSurface-backed layer found")
        }
        let shot = out.appendingPathComponent("t5-window.png").path
        _ = ProcessProbe.run("/usr/sbin/screencapture", ["-x", "-o", "-l", String(pane.window.windowNumber), shot])
        note("screencapture -l (needs Screen Recording TCC): \(FileManager.default.fileExists(atPath: shot) ? "ok" : "not produced")")

        note("-- T6 destroy surface with idle shell")
        let loginRows = ProcessProbe.descendants()
        pane.destroy()
        let dead = await waitUntil(3000) { !ProcessProbe.isAlive(shell.pid) }
        check("shell terminated after surface free", dead)
        let stragglers = loginRows.filter { ProcessProbe.isAlive($0.pid) }
        check("no descendants survive", stragglers.isEmpty, stragglers.map(\.description).joined(separator: "; "))
        check("no new orphan (ppid 1) zsh/login", newOrphans().isEmpty, newOrphans().map(\.description).joined(separator: "; "))
    }

    /// Close while a foreground job AND a background job run (PLAN §8.2).
    func testCloseWhileChildrenRun(reaper: Bool) async {
        note("-- T7\(reaper ? "b" : "a") close window while fg + bg children run (host reaper \(reaper ? "ON" : "OFF"))")
        let pane = makePane("busy\(reaper)-\(getpid())")
        pane.reapSessionOnDestroy = reaper
        guard let shell = await waitForShell(pane) else { check("busy shell started", false); pane.destroy(); return }
        pane.run("sleep 201 &")
        await sleep(400)
        pane.run("sleep 202")
        await waitUntil(3000) { ProcessProbe.descendants().contains { $0.command == "sleep 202" } }
        let before = ProcessProbe.descendants()
        note("before close:\n  " + before.map(\.description).joined(separator: "\n  "))
        let bg = before.first { $0.command == "sleep 201" }
        let fg = before.first { $0.command == "sleep 202" }
        check("bg + fg jobs running", bg != nil && fg != nil)
        pane.window.performClose(nil) // window close path -> windowWillClose -> destroy
        let allDead = await waitUntil(4000) { before.allSatisfy { !ProcessProbe.isAlive($0.pid) } }
        let survivors = before.filter { ProcessProbe.isAlive($0.pid) }
        let orphanSleeps = ProcessProbe.all().filter { $0.command == "sleep 201" || $0.command == "sleep 202" }
        note("survivors: \(survivors.map(\.description))  orphan sleeps: \(orphanSleeps.map(\.description))")
        if reaper {
            check("shell + fg + bg all terminated on close (with host reaper)", allDead && !ProcessProbe.isAlive(shell.pid))
        } else {
            note("OBSERVATION (Ghostty-only teardown): shell dead=\(!ProcessProbe.isAlive(shell.pid)) fg dead=\(fg.map { !ProcessProbe.isAlive($0.pid) } ?? false) bg dead=\(bg.map { !ProcessProbe.isAlive($0.pid) } ?? false)")
        }
        // Clean up anything we leaked so later tests stay meaningful.
        for row in orphanSleeps { kill(row.pid, SIGKILL) }
    }

    /// `exit` in the shell -> surface reports close, no zombie left.
    func testShellExitClosesSurface() async {
        note("-- T8 shell exits by itself (Ctrl-D at empty prompt)")
        let pane = makePane("exit-\(getpid())")
        guard let shell = await waitForShell(pane) else { check("exit shell started", false); pane.destroy(); return }
        pane.ctrlD()
        let fired = await waitUntil(3000) { pane.closed.fired }
        check("close delegate fired after Ctrl-D", fired, "processAlive=\(pane.closed.processAlive)")
        check("shell reaped", !ProcessProbe.isAlive(shell.pid))
        let zombies = ProcessProbe.descendants().filter { $0.stat.hasPrefix("Z") }
        check("no zombies", zombies.isEmpty, zombies.map(\.description).joined(separator: "; "))
        pane.destroy()
    }

    /// Repeated create/destroy: PLAN gate "no orphan processes after repeated surface destruction".
    func testDestroyLoop(_ n: Int) async {
        note("-- T9 create/destroy surface x\(n)")
        var seen: [pid_t] = []
        var started = 0
        let t0 = Date()
        for i in 0 ..< n {
            let pane = makePane("loop\(i)-\(getpid())", size: NSSize(width: 500, height: 300))
            if let sh = await waitForShell(pane, timeoutMs: 8000) {
                started += 1
                seen.append(contentsOf: ProcessProbe.descendants().map(\.pid))
                seen.append(sh.pid)
            }
            // Alternate teardown paths: explicit destroy vs. window close.
            if i.isMultiple(of: 2) { pane.destroy() } else { pane.window.performClose(nil) }
            await sleep(150)
        }
        await sleep(1500)
        let alive = seen.filter { ProcessProbe.isAlive($0) }
        let tagged = newOrphans()
        note(String(format: "loop took %.1f s; shells started %d/%d; pids tracked %d", Date().timeIntervalSince(t0), started, n, seen.count))
        check("all \(n) shells started", started == n)
        check("no tracked pid alive after \(n) destroys", alive.isEmpty, "\(alive)")
        check("no new orphan (ppid 1) zsh/login/sleep", tagged.isEmpty, tagged.map(\.description).joined(separator: "; "))
        check("no zombies under spike", !ProcessProbe.descendants().contains { $0.stat.hasPrefix("Z") })
    }

    /// Find a layer whose `contents` is an IOSurface (what Ghostty's Metal
    /// renderer presents) and encode it as PNG.
    static func presentedSurfacePNG(_ layer: CALayer?) -> Data? {
        guard let layer else { return nil }
        if let c = layer.contents, CFGetTypeID(c as CFTypeRef) == IOSurfaceGetTypeID() {
            let surface = unsafeDowncast(c as AnyObject, to: IOSurface.self)
            let ci = CIImage(ioSurface: surface)
            let rep = NSBitmapImageRep(ciImage: ci)
            return rep.representation(using: .png, properties: [:])
        }
        for sub in layer.sublayers ?? [] {
            if let d = presentedSurfacePNG(sub) { return d }
        }
        return nil
    }

    /// T10 full-screen TUI (vim, alternate screen) + T11 agent CLIs resolvable on the login PATH.
    func testTUIAndAgents() async {
        note("-- T10 full-screen TUI (vim) in alternate screen")
        let pane = makePane("tui-\(getpid())")
        guard await waitForShell(pane) != nil else { check("tui shell started", false); pane.destroy(); return }
        pane.run("vim -u NONE -N +'set number' +'call setline(1, [\"StarSlash TUI line 1\", \"äöü ✓ 漢字\"])'")
        var vimRow: ProcessRow?
        await waitUntil(4000) { vimRow = ProcessProbe.descendants().first { $0.executableName == "vim" }; return vimRow != nil }
        await sleep(1200)
        let screen = pane.readScreenText() ?? ""
        try? screen.write(to: out.appendingPathComponent("t10-vim-screen.txt"), atomically: true, encoding: .utf8)
        if let view = pane.view, let png = Self.presentedSurfacePNG(view.layer) {
            try? png.write(to: out.appendingPathComponent("t10-vim.png"))
        }
        check("vim running as foreground job", vimRow.map { pane.foregroundPid == $0.pid } ?? false)
        check("vim buffer rendered in grid", screen.contains("StarSlash TUI line 1") && screen.contains("漢字"))
        // Resize while the TUI runs.
        pane.window.setContentSize(NSSize(width: 1000, height: 600))
        await sleep(700)
        // Quit with real key events: Esc : q ! Enter.
        pane.view?.sendKey(.escape)
        for ch in ":q!" { if let k = TerminalKeyPress(typing: ch) { pane.view?.sendKey(k) } }
        pane.view?.sendKey(.enter)
        let vimGone = await waitUntil(3000) { vimRow.map { !ProcessProbe.isAlive($0.pid) } ?? false }
        check("vim quit via typed keys (:q!)", vimGone)
        await sleep(400)
        let after = pane.readScreenText() ?? ""
        try? after.write(to: out.appendingPathComponent("t10-after-screen.txt"), atomically: true, encoding: .utf8)
        // vim's numbered rows ("  2 äöü") and "~" filler exist only on the alternate screen.
        check("alternate screen restored after vim exits", !after.contains("2 äöü") && !after.contains("~      "))

        note("-- T11 agent CLIs on the login shell PATH (version only; interactive use is manual)")
        let agents = await runAndWait(pane, "for a in claude codex gemini; do printf '%s: ' $a; command -v $a >/dev/null && { $a --version 2>&1 | head -1; } || echo 'not installed'; done", file: "t11-agents.txt", timeoutMs: 20000)
        await sleep(3000)
        let agentsFinal = readFile("t11-agents.txt") ?? agents ?? "nil"
        note("agents:\n" + agentsFinal)
        check("at least one agent CLI resolvable from embedded login shell", agentsFinal.contains("claude: ") && !agentsFinal.contains("claude: not installed"))
        pane.destroy()
        await sleep(500)
    }
}
