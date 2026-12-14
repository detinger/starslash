#if DEBUG
import AppKit
import GhosttyTerminal
import StarSlashCore
import WebKit

/// Debug builds only: `STARSLASH_SNAPSHOT=/path/out.png` saves a PNG of the main window a few
/// seconds after launch, for visual checks without screen-recording permission. The web preview is
/// composited separately with WKWebView.takeSnapshot.
private extension Array where Element == Substring {
    /// Steps split at commas, with a step's own comma (`sel:120,8@3`) put back.
    func joinedSelections() -> [String] {
        var result: [String] = []
        for piece in self {
            if let last = result.last, !last.contains("@") {
                result[result.count - 1] = last + " " + piece
            } else {
                result.append(String(piece))
            }
        }
        return result
    }
}

@MainActor
enum DebugSnapshot {
    /// One line of state for STARSLASH_SNAPSHOT_TERMINAL_TABS.
    @MainActor
    static func printTerminalTabs(after step: String) {
        let model = WorkspaceModel.shared
        let terminals = model.terminals
        func number(_ id: UUID) -> String {
            let index = terminals.sessions.firstIndex { $0.id == id } ?? -1
            return "term#\(index)"
        }
        func name(_ tab: EditorTab?) -> String {
            guard let tab else { return "-" }
            switch tab {
            case .document(let id): return model.sessions.first { $0.id == id }?.displayName ?? "doc?"
            case .terminal(let id): return number(id)
            case .viewer(let id): return "view:" + (model.viewer(id)?.displayName ?? "?")
            case .settings: return "settings"
            }
        }
        var split = "none"
        if let editorSplit = model.editorSplit {
            split = "[" + name(editorSplit.first) + " | " + name(editorSplit.second) + " focus " + editorSplit.focused.rawValue + "]"
        }
        let tabs: [String] = model.tabs.map { name($0) }
        let panel: [String] = terminals.panelSessions.map { number($0.id) }
        let panelActive: String = terminals.activeID.map(number) ?? "-"
        var keys = "-"
        if let responder = NSApp.windows.first(where: { $0.isVisible })?.firstResponder { keys = String(describing: type(of: responder)) }
        var line = "tabs: " + step + ": " + tabs.joined(separator: ", ") + " active " + name(model.activeTab)
        line += " split " + split + " panel " + panel.joined(separator: ",") + " panelActive " + panelActive
        line += " shown \(model.showBottomPanel) keys " + keys
        line += " context " + (model.contextDocument?.displayName ?? "-")
        line += " move " + (model.terminalToMove.map { number($0.id) + ($0.inEditor ? " to panel" : " to editor") } ?? "-") + "\n"
        FileHandle.standardError.write(Data(line.utf8))
    }

    static func scheduleIfRequested() {
        // STARSLASH_DEBUG_TERMINAL_ACTIONS=1 logs the terminal library's actions (bell,
        // notifications, title) to stderr.
        if ProcessInfo.processInfo.environment["STARSLASH_DEBUG_TERMINAL_ACTIONS"] == "1" {
            TerminalDebugLog.sink = { FileHandle.standardError.write(Data(($0 + "\n").utf8)) }
            TerminalDebugLog.enable([.actions, .lifecycle])
        }
        // STARSLASH_DEBUG_APPEARANCE=light|dark forces one (to check the macOS skin in both).
        switch ProcessInfo.processInfo.environment["STARSLASH_DEBUG_APPEARANCE"] {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: break
        }
        guard let path = ProcessInfo.processInfo.environment["STARSLASH_SNAPSHOT"], !path.isEmpty else { return }
        if ProcessInfo.processInfo.environment["STARSLASH_SNAPSHOT_TERMINAL"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated {
                    WorkspaceModel.shared.bottomPanelTab = .terminal
                    WorkspaceModel.shared.showBottomPanel = true
                }
            }
        }
        // STARSLASH_SNAPSHOT_WIDTH=points makes the window that wide (down to its minimum).
        if let width = ProcessInfo.processInfo.environment["STARSLASH_SNAPSHOT_WIDTH"].flatMap(Double.init) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                MainActor.assumeIsolated {
                    guard let window = NSApp.windows.first(where: { $0.isVisible && $0.sheetParent == nil }) else { return }
                    var frame = window.frame
                    frame.size.width = max(width, window.minSize.width)
                    window.setFrame(frame, display: true)
                }
            }
        }
        // STARSLASH_SNAPSHOT_SIDEBAR=explorer|outline|previewStyle|export picks the sidebar view.
        if let raw = ProcessInfo.processInfo.environment["STARSLASH_SNAPSHOT_SIDEBAR"],
           let mode = WorkspaceModel.SidebarMode(rawValue: raw) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated {
                    WorkspaceModel.shared.sidebarMode = mode
                    WorkspaceModel.shared.showSidebar = true
                }
            }
        }
        // STARSLASH_SNAPSHOT_SWITCH=n switches to the next workspace n times, a second apart
        // (with STARSLASH_WORKSPACES_FILE pointing at a test store).
        // STARSLASH_SNAPSHOT_TERMINAL_COMMAND=cmd starts a terminal running cmd after a second.
        if let command = ProcessInfo.processInfo.environment["STARSLASH_SNAPSHOT_TERMINAL_COMMAND"], !command.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                MainActor.assumeIsolated {
                    let model = WorkspaceModel.shared
                    model.terminals.newSession(in: model.currentDirectory, command: command)
                    model.bottomPanelTab = .terminal
                    model.showBottomPanel = true
                }
            }
        }
        // STARSLASH_SNAPSHOT_UNDO_AGENT_AT=4,4.5 undoes the last change an agent made at each of
        // those seconds (Undo Change), printing what is left and the settings that matter.
        if let times = ProcessInfo.processInfo.environment["STARSLASH_SNAPSHOT_UNDO_AGENT_AT"] {
            for time in times.split(separator: ",").compactMap({ Double($0) }) {
                DispatchQueue.main.asyncAfter(deadline: .now() + time) {
                    MainActor.assumeIsolated {
                        let model = WorkspaceModel.shared
                        model.undoAgentChange()
                        let state = "agent undo: \(model.agentChanges.count) left; fontSize \(model.settings.editorFontSize), "
                            + "lineNumbers \(model.settings.lineNumbers), arrangements \(model.arrangements.map(\.name)), "
                            + "sidebar \(model.showSidebar) \(model.sidebarMode), preview \(model.showPreview)\n"
                        FileHandle.standardError.write(Data(state.utf8))
                    }
                }
            }
        }
        // STARSLASH_SNAPSHOT_DECK_THEME=name@4,undo@6 picks a deck theme as a card does (or
        // undoes in the active editor) at those seconds, printing the deck's theme after each.
        if let steps = ProcessInfo.processInfo.environment["STARSLASH_SNAPSHOT_DECK_THEME"] {
            for step in steps.split(separator: ",") {
                let parts = step.split(separator: "@")
                guard parts.count == 2, let time = Double(parts[1]) else { continue }
                let name = String(parts[0])
                DispatchQueue.main.asyncAfter(deadline: .now() + time) {
                    MainActor.assumeIsolated {
                        let model = WorkspaceModel.shared
                        if name == "undo" {
                            if let session = model.activeSession {
                                // As ⌘Z in the editor: the editor has the focus.
                                let textView = model.editors.editor(for: session).textView
                                textView.window?.makeKeyAndOrderFront(nil)
                                textView.window?.makeFirstResponder(textView)
                                let revision = session.revision
                                textView.undoManager?.undo()
                                FileHandle.standardError.write(Data("undo: the document heard of it: \(session.revision != revision), edited \(session.isDirty)\n".utf8))
                            }
                        } else {
                            model.setDeckTheme(name)
                        }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                            MainActor.assumeIsolated {
                                let theme = model.activeDeckTheme ?? "not a deck"
                                let text = model.activeSession.flatMap { FrontMatter.split($0.text).0?.value(for: "theme") } ?? "none"
                                FileHandle.standardError.write(Data("deck theme after \(name): \(theme) (the text: \(text))\n".utf8))
                            }
                        }
                    }
                }
            }
        }
        // STARSLASH_SNAPSHOT_SNIPPET=sel:120,8@3,Python code@3.5,undo@4.5,edit:Table@6 selects
        // (location,length), inserts a snippet by name as its row does, undoes, or opens the editor
        // sheet for one (`new` for a new one), at those seconds; prints the document after each.
        // save:Name saves a new one ("Hello ${1:world}"), remove:Name deletes one without asking,
        // starters adds the missing starter snippets back.
        if let steps = ProcessInfo.processInfo.environment["STARSLASH_SNAPSHOT_SNIPPET"] {
            for step in steps.split(separator: ",", omittingEmptySubsequences: false).joinedSelections() {
                guard let at = step.lastIndex(of: "@"), let time = Double(step[step.index(after: at)...]) else { continue }
                let action = String(step[..<at])
                DispatchQueue.main.asyncAfter(deadline: .now() + time) {
                    MainActor.assumeIsolated {
                        let model = WorkspaceModel.shared
                        guard let session = model.activeSession else { return }
                        let textView = model.editors.editor(for: session).textView
                        if action.hasPrefix("sel:") {
                            let numbers = action.dropFirst(4).split(separator: " ").compactMap { Int($0) }
                            if numbers.count == 2 { textView.setSelectedRange(NSRange(location: numbers[0], length: numbers[1])) }
                        } else if action == "undo" {
                            textView.window?.makeFirstResponder(textView)
                            textView.undoManager?.undo()
                        } else if action == "new" {
                            model.beginNewSnippet()
                        } else if action.hasPrefix("save:") {
                            let name = String(action.dropFirst(5))
                            let problem = model.saveSnippet(SnippetDraft(original: nil, name: name, description: "", body: "Hello ${1:world}$0"))
                            FileHandle.standardError.write(Data("snippet saved \(name): \(problem ?? "ok")\n".utf8))
                        } else if action.hasPrefix("remove:") {
                            model.removeSnippet(named: String(action.dropFirst(7)))
                        } else if action == "starters" {
                            model.addMissingStarterSnippets()
                        } else if action.hasPrefix("edit:"), let snippet = model.snippets.list.first(where: { $0.name == action.dropFirst(5) }) {
                            model.beginEditing(snippet)
                        } else if let snippet = model.snippets.list.first(where: { $0.name == action }) {
                            model.insertSnippet(snippet)
                        }
                        let selection = textView.selectedRange()
                        let selected = (textView.string as NSString).substring(with: selection)
                        FileHandle.standardError.write(Data("snippet step \(action): revision \(session.revision), selection \(selection.location),\(selection.length) “\(selected)”\n\(textView.string)\n---\n".utf8))
                    }
                }
            }
        }
        // STARSLASH_SNAPSHOT_COMMIT=message stages every change of the first repository, then commits.
        if let message = ProcessInfo.processInfo.environment["STARSLASH_SNAPSHOT_COMMIT"], !message.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                MainActor.assumeIsolated {
                    let model = WorkspaceModel.shared
                    guard let repository = model.git.repositories.first else { return }
                    model.stage(repository.entries.filter(\.isUnstaged), in: repository.root)
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                MainActor.assumeIsolated {
                    let model = WorkspaceModel.shared
                    guard let repository = model.git.repositories.first else { return }
                    model.commitMessages[repository.root.path] = message
                    model.commit(in: repository.root)
                }
            }
        }
        // STARSLASH_SNAPSHOT_MERGE=branch opens Merge “branch” into… for the worktree on that branch.
        if let branch = ProcessInfo.processInfo.environment["STARSLASH_SNAPSHOT_MERGE"], !branch.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                MainActor.assumeIsolated {
                    let model = WorkspaceModel.shared
                    if let worktree = model.worktreeGroups.joined().first(where: { $0.branch == branch }) { model.beginMerge(from: worktree) }
                }
            }
        }
        // STARSLASH_SNAPSHOT_GIT=branches|history|history:relative/path opens that sheet for the
        // first repository; step:continue|step:skip steps the operation in progress; fetch, pull,
        // pull:rebase, push and stash:pop do that; amend starts Amend Last Commit…, amend:message
        // also amends with that message; tag:name tags HEAD (annotated, "Debug") and opens History.
        if let what = ProcessInfo.processInfo.environment["STARSLASH_SNAPSHOT_GIT"], !what.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                MainActor.assumeIsolated {
                    let model = WorkspaceModel.shared
                    guard let root = model.git.repositories.first?.root else { return }
                    switch what {
                    case "branches": model.showBranches(in: root)
                    case "history": model.showHistory(in: root)
                    case "step:continue": model.stepOperation(.continue, in: root)
                    case "step:skip": model.stepOperation(.skip, in: root)
                    case "fetch": model.fetch(in: root)
                    case "pull": model.pull(in: root)
                    case "pull:rebase": model.pull(in: root, mode: .rebase)
                    case "push": model.push(in: root)
                    case "stash:pop":
                        if let entry = model.git.stashes[root.path]?.first { model.applyStash(entry, pop: true, in: root) }
                    case "amend": model.beginAmend(in: root)
                    case let tag where tag.hasPrefix("tag:"):
                        Task {
                            guard let git = await model.git.executable(),
                                  let head = try? await GitHistory.log(in: root, limit: 1, git: git).first else { return }
                            model.createTag(String(tag.dropFirst(4)), at: head, message: "Debug", in: root)
                            try? await Task.sleep(for: .seconds(1.5))
                            model.showHistory(in: root)
                        }
                    case let amend where amend.hasPrefix("amend:"):
                        model.beginAmend(in: root)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                            MainActor.assumeIsolated {
                                guard model.amending[root.path] != nil else { return }
                                model.commitMessages[root.path] = String(amend.dropFirst(6))
                                model.commit(in: root)
                            }
                        }
                    case let file where file.hasPrefix("history:"):
                        model.showHistory(in: root, file: root.appendingPathComponent(String(file.dropFirst(8))))
                    default: break
                    }
                }
            }
        }
        // STARSLASH_SNAPSHOT_EXPORT_SLIDES=/path/out.pdf (or .html) exports the active deck there (no panel).
        if let path = ProcessInfo.processInfo.environment["STARSLASH_SNAPSHOT_EXPORT_SLIDES"], !path.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                MainActor.assumeIsolated {
                    let model = WorkspaceModel.shared
                    guard let session = model.activeSession else { return }
                    let destination = URL(fileURLWithPath: path)
                    if destination.pathExtension.lowercased() == "html" {
                        model.writeSlidesHTML(of: session, to: destination)
                    } else {
                        model.writeSlidesPDF(of: session, to: destination)
                    }
                }
            }
        }
        // STARSLASH_SNAPSHOT_MOVE_PANEL_AT=seconds moves the panel (bottom ↔ right) then.
        if let at = Double(ProcessInfo.processInfo.environment["STARSLASH_SNAPSHOT_MOVE_PANEL_AT"] ?? "") {
            DispatchQueue.main.asyncAfter(deadline: .now() + at) {
                MainActor.assumeIsolated { WorkspaceModel.shared.togglePanelPosition() }
            }
        }
        // STARSLASH_SNAPSHOT_EXPORT_AGAIN_AT=seconds runs File ▸ Export Again then (seed its set in
        // the check domain's `export.lastSetsByDocument`).
        if let at = Double(ProcessInfo.processInfo.environment["STARSLASH_SNAPSHOT_EXPORT_AGAIN_AT"] ?? "") {
            DispatchQueue.main.asyncAfter(deadline: .now() + at) {
                MainActor.assumeIsolated {
                    let model = WorkspaceModel.shared
                    FileHandle.standardError.write(Data("export again: enabled \(model.canExportAgain)\n".utf8))
                    model.exportAgain()
                }
            }
        }
        // STARSLASH_SNAPSHOT_SPLIT=editor,terminal splits the editor and/or the terminal panel at
        // STARSLASH_SNAPSHOT_SPLIT_AT seconds (default 2.5); a second later
        // STARSLASH_SNAPSHOT_SPLIT_FOCUS=first|second focuses that editor pane and
        // STARSLASH_SNAPSHOT_TERMINAL_FOCUS=first|second that terminal pane.
        if let kinds = ProcessInfo.processInfo.environment["STARSLASH_SNAPSHOT_SPLIT"]?.split(separator: ","), !kinds.isEmpty {
            let at = Double(ProcessInfo.processInfo.environment["STARSLASH_SNAPSHOT_SPLIT_AT"] ?? "") ?? 2.5
            DispatchQueue.main.asyncAfter(deadline: .now() + at) {
                MainActor.assumeIsolated {
                    let model = WorkspaceModel.shared
                    if kinds.contains("editor") { model.splitEditor() }
                    if kinds.contains("terminal") { model.toggleTerminalSplit() }
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + at + 1) {
                MainActor.assumeIsolated {
                    let model = WorkspaceModel.shared
                    let environment = ProcessInfo.processInfo.environment
                    if let pane = environment["STARSLASH_SNAPSHOT_SPLIT_FOCUS"].flatMap(SplitPane.init) { model.focusEditorPane(pane) }
                    if let pane = environment["STARSLASH_SNAPSHOT_TERMINAL_FOCUS"].flatMap(SplitPane.init) { model.terminals.focusPane(pane) }
                }
            }
        }
        // STARSLASH_SNAPSHOT_ARRANGE=step,step,… arranges the window, a second apart from 2.5 s, and
        // prints the arrangement after each: arrange, done, undo, apply:N (⌘N), panel (⌥⌘J),
        // swap:PANE:PANE, dock:PANE:EDGE:PANE|window, hide:PANE, show:PANE, save:NAME, rename:N:NAME,
        // delete:N, switch (the next workspace). A snapshot taken meanwhile shows the cards.
        if let steps = ProcessInfo.processInfo.environment["STARSLASH_SNAPSHOT_ARRANGE"]?.split(separator: ","), !steps.isEmpty {
            for (index, step) in steps.enumerated() {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5 + Double(index)) {
                    MainActor.assumeIsolated {
                        let model = WorkspaceModel.shared
                        let parts = step.split(separator: ":").map(String.init)
                        func pane(_ index: Int) -> WorkbenchPane? { parts.indices.contains(index) ? WorkbenchPane(rawValue: parts[index]) : nil }
                        switch parts[0] {
                        case "arrange": model.beginArranging()
                        case "done": model.endArranging()
                        case "undo": model.undoArrangement()
                        case "apply": model.applyArrangement(number: Int(parts[1]) ?? 0)
                        case "panel": model.togglePanelPosition()
                        case "swap": if let a = pane(1), let b = pane(2) { model.drop(a, .swap(b)) }
                        case "dock":
                            if let moved = pane(1), let edge = WorkbenchEdge(rawValue: parts[2]) {
                                model.drop(moved, .dock(parts[3] == "window" ? .window : .pane(pane(3) ?? .editor), edge))
                            }
                        case "hide": if let hidden = pane(1) { model.setShown(hidden, false) }
                        case "show": if let shown = pane(1) { model.setShown(shown, true) }
                        case "save": model.saveArrangement(named: parts[1])
                        case "rename": if let number = Int(parts[1]) { model.renameArrangement(model.arrangements[number - 1].id, to: parts[2]) }
                        case "delete": if let number = Int(parts[1]) { model.deleteArrangement(model.arrangements[number - 1].id) }
                        case "switch":
                            let ids = model.workspaceState.workspaces.map(\.id)
                            if let at = ids.firstIndex(of: model.activeWorkspaceID) { model.switchWorkspace(to: ids[(at + 1) % ids.count]) }
                        default: break
                        }
                        let current = model.currentArrangement
                        func describe(_ node: WorkbenchNode) -> String {
                            switch node {
                            case .pane(let pane): return pane.rawValue
                            case .split(let split):
                                let size = split.fixedSize.map { " \(Int($0))" } ?? ""
                                return "[" + describe(split.first) + (split.axis == .horizontal ? " | " : " / ") + describe(split.second) + size + "]"
                            }
                        }
                        var line = "arrange: \(step): " + describe(current.layout)
                        line += " hidden " + WorkbenchPane.allCases.filter(current.hidden.contains).map(\.rawValue).joined(separator: ",")
                        line += " sidebar \(current.sidebarView ?? "-") arranging \(model.isArranging) undo \(model.arrangeHistory.count)"
                        line += " saved " + model.arrangements.map(\.name).joined(separator: ",") + "\n"
                        FileHandle.standardError.write(Data(line.utf8))
                    }
                }
            }
        }
        // STARSLASH_SNAPSHOT_TERMINAL_TABS=step,step,… runs terminal-tab steps a second apart from
        // 2.5 s and prints the tabs after each: editor (a new terminal tab), panel (a new panel
        // terminal), toEditor (the panel's active terminal to the editor), toPanel (the active
        // terminal tab to the panel), side (the active tab to the other pane), doc (the first
        // document), split, close (Close Tab), next (Next Tab), prev, start (the active stopped
        // terminal tab), restart (it, as Start Shell There from its menu does with a profile),
        // tab:N (the Nth tab), side:N (the Nth tab to the other pane), switch (the next
        // workspace), focus (the panel's active terminal takes the keys), move (Move Terminal).
        if let steps = ProcessInfo.processInfo.environment["STARSLASH_SNAPSHOT_TERMINAL_TABS"]?.split(separator: ","), !steps.isEmpty {
            for (index, step) in steps.enumerated() {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5 + Double(index)) {
                    MainActor.assumeIsolated {
                        let model = WorkspaceModel.shared
                        switch step {
                        case "editor": model.newTerminalTab()
                        case "panel":
                            model.terminals.newSession(in: model.currentDirectory)
                            model.bottomPanelTab = .terminal
                            model.showBottomPanel = true
                        case "toEditor": if let id = model.terminals.activeID { model.moveTerminalToEditor(id) }
                        case "toPanel": if let id = model.activeTab?.terminalID { model.moveTerminalToPanel(id) }
                        case "side": if let tab = model.activeTab { model.openToTheSide(tab) }
                        case "doc": if let first = model.sessions.first { model.activate(first) }
                        case "split": model.toggleEditorSplit()
                        case "close": model.closeActiveTab()
                        case "next": model.activateAdjacentTab(1)
                        case "prev": model.activateAdjacentTab(-1)
                        case "restart":
                            if let entry = model.activeTab?.terminalID.flatMap(model.terminals.stoppedEntry) { model.restart(entry, with: .shell) }
                        case "switch": model.switchToAdjacentWorkspace(1)
                        case "focus": model.terminals.active?.focus()
                        case "move": model.moveTerminal()
                        case _ where step.hasPrefix("tab:"):
                            if let n = Int(step.dropFirst(4)), model.tabs.indices.contains(n) { model.activate(model.tabs[n]) }
                        case _ where step.hasPrefix("side:"):
                            if let n = Int(step.dropFirst(5)), model.tabs.indices.contains(n) { model.openToTheSide(model.tabs[n]) }
                        case "start":
                            if let entry = model.activeTab?.terminalID.flatMap(model.terminals.stoppedEntry) { model.terminals.start(entry) }
                        default: break
                        }
                        DispatchQueue.main.async { Self.printTerminalTabs(after: String(step)) }
                    }
                }
            }
        }
        // STARSLASH_SNAPSHOT_AGENT=command starts it as an agent profile after a second.
        if let command = ProcessInfo.processInfo.environment["STARSLASH_SNAPSHOT_AGENT"], !command.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                MainActor.assumeIsolated {
                    WorkspaceModel.shared.openTerminal(TerminalProfile(name: "Fake Agent", kind: .custom, arguments: [command], isAgent: true))
                }
            }
        }
        // STARSLASH_SNAPSHOT_SWITCH_AT=seconds delays the first switch (default 1.5).
        let switchAt = Double(ProcessInfo.processInfo.environment["STARSLASH_SNAPSHOT_SWITCH_AT"] ?? "") ?? 1.5
        if let count = Int(ProcessInfo.processInfo.environment["STARSLASH_SNAPSHOT_SWITCH"] ?? ""), count > 0 {
            for step in 0..<count {
                DispatchQueue.main.asyncAfter(deadline: .now() + switchAt + Double(step)) {
                    MainActor.assumeIsolated { WorkspaceModel.shared.switchToAdjacentWorkspace(1) }
                }
            }
        }
        // STARSLASH_SNAPSHOT_PALETTE=text opens the palette with that text ("~" the switcher).
        if let text = ProcessInfo.processInfo.environment["STARSLASH_SNAPSHOT_PALETTE"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                MainActor.assumeIsolated { WorkspaceModel.shared.showPalette(text) }
            }
        }
        // STARSLASH_SNAPSHOT_NEW_WORKTREE=/path/sheet.png opens New Worktree… and captures its sheet.
        if let sheetPath = ProcessInfo.processInfo.environment["STARSLASH_SNAPSHOT_NEW_WORKTREE"], !sheetPath.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                MainActor.assumeIsolated { WorkspaceModel.shared.beginNewWorktree() }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 4.5) {
                Task { @MainActor in
                    if let sheet = NSApp.windows.compactMap(\.attachedSheet).first {
                        await capture(sheet, to: URL(fileURLWithPath: sheetPath))
                    }
                }
            }
        }
        // STARSLASH_SNAPSHOT_SETTINGS=path also captures the Settings tab, opened through the app
        // menu's Settings… item; STARSLASH_SNAPSHOT_SETTINGS_TAB=general|keyboard|agents scrolls to
        // that part, STARSLASH_SNAPSHOT_SETTINGS_QUERY=text searches (STARSLASH_SETTINGS_FOLDER and
        // STARSLASH_KEYBINDINGS_FOLDER keep the user's files out of it).
        let settingsPath = ProcessInfo.processInfo.environment["STARSLASH_SNAPSHOT_SETTINGS"]
        let settingsGroup = ProcessInfo.processInfo.environment["STARSLASH_SNAPSHOT_SETTINGS_TAB"].flatMap(SettingsGroup.init)
        let delay = Double(ProcessInfo.processInfo.environment["STARSLASH_SNAPSHOT_DELAY"] ?? "") ?? 5
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            Task { @MainActor in
                await capture(to: URL(fileURLWithPath: path))
                if let settingsPath, !settingsPath.isEmpty {
                    openSettingsFromMenu()
                    if let settingsGroup { WorkspaceModel.shared.settingsJump = settingsGroup }
                    try? await Task.sleep(for: .seconds(1.5))
                    await capture(to: URL(fileURLWithPath: settingsPath))
                    FileHandle.standardError.write(Data("settings: tabs \(WorkspaceModel.shared.tabs), active \(String(describing: WorkspaceModel.shared.activeTab))\n".utf8))
                }
                // STARSLASH_SNAPSHOT_QUIT=1 quits normally afterwards (what is saved at quit runs).
                if ProcessInfo.processInfo.environment["STARSLASH_SNAPSHOT_QUIT"] == "1" {
                    // From a run-loop timer, as a menu's Quit comes from an event: not from inside a
                    // main-queue block, which would hold up the saves a quit waits for.
                    NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0.5)
                }
            }
        }
    }

    /// StarSlash ▸ Settings… (⌘,) in the app menu.
    private static func openSettingsFromMenu() {
        guard let appMenu = NSApp.mainMenu?.items.first?.submenu,
              let index = appMenu.items.firstIndex(where: { $0.keyEquivalent == "," && $0.keyEquivalentModifierMask == .command })
        else { return }
        appMenu.performActionForItem(at: index)
    }

    static func capture(to url: URL) async {
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil && $0.sheetParent == nil })
        else {
            let windows = NSApp.windows.map { "\(type(of: $0)) visible=\($0.isVisible) \($0.frame)" }
            FileHandle.standardError.write(Data("snapshot: no visible window among \(windows)\n".utf8))
            return
        }
        await capture(window, to: url)
        // Alerts don't draw into a capture; their text goes to stderr instead.
        if let alert = WorkspaceModel.shared.alert {
            FileHandle.standardError.write(Data("snapshot: alert “\(alert.title)”: \(alert.message)\n".utf8))
        }
        if let note = WorkspaceModel.shared.statusNote {
            FileHandle.standardError.write(Data("snapshot: note \(note)\n".utf8))
        }
        // STARSLASH_SNAPSHOT_SHEET=path also captures a sheet shown on the window.
        if let path = ProcessInfo.processInfo.environment["STARSLASH_SNAPSHOT_SHEET"], let sheet = window.attachedSheet {
            await capture(sheet, to: URL(fileURLWithPath: path))
        }
    }

    static func capture(_ window: NSWindow, to url: URL) async {
        // STARSLASH_SNAPSHOT_SCREEN=1: the window as the screen shows it, with Liquid Glass,
        // materials and the desktop behind (cacheDisplay draws none of those). Needs Screen
        // Recording permission for whatever started the app.
        if ProcessInfo.processInfo.environment["STARSLASH_SNAPSHOT_SCREEN"] == "1" {
            let result = try? await ProcessRunner.run(executable: URL(fileURLWithPath: "/usr/sbin/screencapture"),
                                                      arguments: ["-x", "-o", "-l\(window.windowNumber)", url.path],
                                                      timeout: .seconds(20))
            FileHandle.standardError.write(Data("snapshot: screencapture exit \(result?.exitCode ?? -1) \(result?.stderrText ?? "")\n".utf8))
            return
        }
        guard let frameView = window.contentView?.superview else { return }
        // STARSLASH_SNAPSHOT_VIEWS_AT=x,y (points from the window's top left): the views there,
        // innermost last, to find what draws a part of a capture.
        if let spec = ProcessInfo.processInfo.environment["STARSLASH_SNAPSHOT_VIEWS_AT"] {
            let numbers = spec.split(separator: ",").compactMap { Double($0) }
            if numbers.count == 2 {
                let point = NSPoint(x: numbers[0], y: frameView.bounds.height - numbers[1])
                for view in allSubviews(of: frameView)
                where !view.isHiddenOrHasHiddenAncestor && view.convert(view.bounds, to: frameView).contains(point) {
                    let frame = view.convert(view.bounds, to: frameView)
                    FileHandle.standardError.write(Data("snapshot: view \(type(of: view)) \(frame) layer \(view.layer.map { "\(type(of: $0)) bg \(String(describing: $0.backgroundColor))" } ?? "none")\n".utf8))
                    func layers(_ layer: CALayer, _ depth: Int) {
                        for sub in layer.sublayers ?? [] where depth < 4 {
                            FileHandle.standardError.write(Data("snapshot:   \(String(repeating: "  ", count: depth))layer \(type(of: sub)) \(sub.name ?? "") \(sub.frame) hidden \(sub.isHidden) bg \(sub.backgroundColor.map { "\($0.components ?? [])" } ?? "nil")\n".utf8))
                            layers(sub, depth + 1)
                        }
                    }
                    if view is NSScrollView, let layer = view.layer { layers(layer, 0) }
                }
            }
        }
        let bounds = frameView.bounds
        guard let rep = frameView.bitmapImageRepForCachingDisplay(in: bounds) else { return }
        frameView.cacheDisplay(in: bounds, to: rep)

        // SwiftUI's scroll views (a tab bar touching nothing but the window's background) come out
        // of cacheDisplay as holes: put the drawing on the window's background, then each such
        // scroll view's content where it is. (The window's own background colour is clear.)
        let image = NSImage(size: bounds.size)
        image.lockFocus()
        AppTheme.background.setFill()
        bounds.fill()
        rep.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
        for scrollView in allSubviews(of: frameView).compactMap({ $0 as? NSScrollView })
        where !scrollView.isHiddenOrHasHiddenAncestor && "\(type(of: scrollView))".contains("HostingScrollView") {
            let clip = scrollView.contentView
            // Only where cacheDisplay left a hole (its middle is transparent).
            let frame = clip.convert(clip.bounds, to: frameView)
            let scale = CGFloat(rep.pixelsWide) / bounds.width
            let pixelX = Int(frame.midX * scale), pixelY = Int((frameView.isFlipped ? frame.midY : bounds.height - frame.midY) * scale)
            guard (0..<rep.pixelsWide).contains(pixelX), (0..<rep.pixelsHigh).contains(pixelY),
                  (rep.colorAt(x: pixelX, y: pixelY)?.alphaComponent ?? 1) < 0.01 else { continue }
            guard let content = clip.bitmapImageRepForCachingDisplay(in: clip.bounds) else { continue }
            clip.cacheDisplay(in: clip.bounds, to: content)
            content.draw(in: clip.convert(clip.bounds, to: frameView), from: .zero, operation: .sourceOver,
                         fraction: 1, respectFlipped: false, hints: nil)
        }
        for webView in allSubviews(of: frameView).compactMap({ $0 as? WKWebView }) where !webView.isHiddenOrHasHiddenAncestor {
            // STARSLASH_SNAPSHOT_PREVIEW_JS=body of an async function: its result goes to stderr.
            if let script = ProcessInfo.processInfo.environment["STARSLASH_SNAPSHOT_PREVIEW_JS"], !script.isEmpty {
                let result = try? await webView.callAsyncJavaScript(script, contentWorld: .page)
                FileHandle.standardError.write(Data("snapshot: preview js → \(String(describing: result))\n".utf8))
            }
            if let shot = try? await webView.takeSnapshot(configuration: nil) {
                let rect = webView.convert(webView.bounds, to: frameView)
                shot.draw(in: rect)
            }
        }
        image.unlockFocus()

        if let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
           let png = bitmap.representation(using: .png, properties: [:]) {
            try? png.write(to: url)
        }
    }

    private static func allSubviews(of view: NSView) -> [NSView] {
        view.subviews + view.subviews.flatMap(allSubviews)
    }
}
#endif
