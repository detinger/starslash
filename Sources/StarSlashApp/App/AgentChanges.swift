import AppKit
import StarSlashCore
import SwiftUI

/// A change an agent made over `starslash mcp` to the settings, the window or the saved
/// arrangements, with what was there before, so Undo Change can put it back. Nothing an agent can
/// reach here runs a program or decides trust: settings.json holds neither, and a terminal panel
/// that would have to start a shell is never opened for an agent.
struct AgentChange: Identifiable {
    let id = UUID()
    let date = Date()
    /// The agent's name (its terminal profile's), or "A terminal".
    let who: String
    /// What it did, as a phrase after its name: "changed editor.fontSize 16 → 18".
    let summary: String
    /// The values the changed settings had.
    var settings: [String: SettingValue] = [:]
    /// The window as it was, in the workspace that was on screen.
    var window: (workspace: UUID, arrangement: WorkbenchArrangement)?
    /// The saved arrangements as they were.
    var arrangements: [NamedArrangement]?
}

extension WorkspaceModel {
    /// The changes Undo Change can still take back, most recent last.
    static let agentChangesKept = 20

    // MARK: Settings

    /// `get_settings`: every setting with its value now, and the names a style or theme can take.
    func settingsForAgent() -> AppReply {
        var reply = AppReply()
        reply.settings = SettingsCatalog.all.map { definition in
            let names: [String]? = switch definition.key {
            case "preview.style": styleLibrary?.styles().map(\.name) ?? []
            case "terminal.theme": TerminalThemes.names
            default: nil
            }
            return AppSetting(definition, value: settings.currentValue(definition.key) ?? definition.defaultValue, names: names)
        }
        reply.settingsFile = settings.fileURL.path
        return reply
    }

    /// `change_settings`: checked again here (the request is untrusted), all or none, then made as
    /// Settings makes them (settings.json written, applied at once).
    func changeSettingsForAgent(_ requested: [String: SettingValue], who: String) -> AppReply {
        let checked = SettingsChange.check(requested)
        var problems = checked.problems
        if let style = checked.values["preview.style"]?.text, !style.isEmpty, styleLibrary?.style(named: style) == nil {
            problems.append("there is no preview style named “\(style)” (get_settings lists them)")
        }
        if let theme = checked.values["terminal.theme"]?.text, !theme.isEmpty, !TerminalThemes.names.contains(theme) {
            problems.append("there is no terminal theme named “\(theme)” (get_settings lists them)")
        }
        guard problems.isEmpty else { return AppReply(failure: .refused, "nothing was changed: " + problems.joined(separator: "; ")) }
        guard !checked.values.isEmpty else { return AppReply(failure: .malformed, "no settings to change") }
        if let blocker = settings.writeBlocker { return AppReply(failure: .refused, "nothing was changed: \(blocker)") }

        var before: [String: SettingValue] = [:]
        var changes: [String] = []
        for key in checked.values.keys.sorted() {
            guard let new = checked.values[key], let old = settings.currentValue(key), old != new else { continue }
            before[key] = old
            changes.append("\(key) \(old) → \(new)")
        }
        guard !changes.isEmpty else { return AppReply(message: "Nothing to change: the settings already have these values.") }
        for key in before.keys.sorted() {
            if let value = checked.values[key] { settings.set(value, for: key) }
        }
        record(AgentChange(who: who, summary: "changed " + changes.joined(separator: ", "), settings: before))
        let notes = checked.notes.isEmpty ? "" : " (" + checked.notes.joined(separator: "; ") + ")"
        return AppReply(message: "Changed \(changes.joined(separator: ", "))\(notes). The user can undo it.")
    }

    // MARK: The window

    /// `list_arrangements`.
    func arrangementsForAgent() -> AppReply {
        let current = matchingArrangement?.id
        var reply = AppReply()
        reply.arrangements = arrangements.enumerated().map { index, named in
            let hidden = named.arrangement.hidden
            return AppArrangement(
                name: named.name,
                shortcut: index < 4 ? keys.symbols("view.layout\(index + 1)") : nil,
                shows: [WorkbenchPane.sidebar, .preview, .panel].filter { !hidden.contains($0) }.map(\.rawValue),
                sidebarView: hidden.contains(.sidebar) ? nil : named.arrangement.sidebarView,
                panelView: hidden.contains(.panel) ? nil : named.arrangement.panelView,
                current: named.id == current)
        }
        return reply
    }

    /// Why the window cannot be changed for a terminal of `workspaceID` now, if it cannot.
    private func windowRefusal(for workspaceID: UUID) -> AppReply? {
        guard workspaceID == activeWorkspaceID else {
            let title = workspaceState[workspaceID]?.title ?? ""
            return AppReply(failure: .refused, "“\(title)” is not on screen; the window shows another workspace")
        }
        if isArranging { return AppReply(failure: .refused, "the user is arranging the window (Arrange Workspace)") }
        return nil
    }

    /// `apply_arrangement`.
    func applyArrangementForAgent(named name: String, who: String, workspaceID: UUID) -> AppReply {
        if let refusal = windowRefusal(for: workspaceID) { return refusal }
        guard let named = arrangements.first(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) else {
            return AppReply(failure: .notFound, "there is no arrangement named “\(name)” (list_arrangements lists them)")
        }
        let before = currentArrangement
        // As a workspace's own arrangement comes back: a terminal panel that would start a shell
        // stays closed.
        withAnimation(.smooth(duration: 0.25)) { show(named.arrangement, restoring: true) }
        guard currentArrangement != before else { return AppReply(message: "The window already shows “\(named.name)”.") }
        record(AgentChange(who: who, summary: "showed the arrangement “\(named.name)”", window: (workspaceID, before)))
        var message = "Showing “\(named.name)”. The user can undo it."
        if !named.arrangement.hidden.contains(.panel), !showBottomPanel {
            message += " Its terminal panel stays closed: opening it would start a shell, which the user does."
        }
        return AppReply(message: message)
    }

    /// `save_arrangement`: the window as it is, under `name`; one of that name is replaced.
    func saveArrangementForAgent(named name: String, who: String, workspaceID: UUID) -> AppReply {
        if let refusal = windowRefusal(for: workspaceID) { return refusal }
        let before = arrangements
        let replaced = arrangements.first { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }
        saveArrangement(named: name)
        guard arrangements != before else { return AppReply(message: "“\(name)” already holds the window as it is.") }
        let summary = replaced.map { "replaced the arrangement “\($0.name)” with the window as it is" }
            ?? "saved the window as the arrangement “\(name)”"
        record(AgentChange(who: who, summary: summary, arrangements: before))
        let number = arrangements.firstIndex { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }.map { $0 + 1 }
        let shortcut = number.flatMap { $0 <= 4 ? keys.symbols("view.layout\($0)") : nil }
        return AppReply(message: (replaced == nil ? "Saved as “\(name)”" : "Replaced “\(name)”")
                        + (shortcut.map { " (\($0) shows it)" } ?? "") + ". The user can undo it.")
    }

    /// `show_panes`: what is given changes, the rest stays.
    func showPanesForAgent(_ panes: AppCommand.PaneRequest, who: String, workspaceID: UUID) -> AppReply {
        if let refusal = windowRefusal(for: workspaceID) { return refusal }
        let before = currentArrangement
        var notes: [String] = []
        if let view = panes.sidebarView {
            guard let mode = SidebarMode(rawValue: view) else { return AppReply(failure: .malformed, "no sidebar view “\(view)”") }
            sidebarMode = mode
            showSidebar = panes.sidebar ?? true
        } else if let shown = panes.sidebar {
            showSidebar = shown
        }
        if let shown = panes.preview { showPreview = shown }
        var tab: BottomPanelTab?
        if let view = panes.panelView {
            guard let found = BottomPanelTab.allCases.first(where: { $0.rawValue.lowercased() == view.lowercased() }) else {
                return AppReply(failure: .malformed, "no panel view “\(view)”")
            }
            tab = found
        }
        if let shown = tab != nil ? (panes.panel ?? true) : panes.panel {
            let target = tab ?? bottomPanelTab
            if !shown {
                showBottomPanel = false
            } else if target == .terminal, !(showBottomPanel && bottomPanelTab == .terminal),
                      terminals.panelSessions.isEmpty, terminals.panelStopped.isEmpty {
                // The panel's terminal would start a shell: that is the user's to do.
                notes.append("the terminal panel stays closed: opening it would start a shell, which the user does")
            } else {
                bottomPanelTab = target
                showBottomPanel = true
            }
        }
        let after = currentArrangement
        var done: [String] = []
        for pane in [WorkbenchPane.sidebar, .preview, .panel] where before.hidden.contains(pane) != after.hidden.contains(pane) {
            done.append((after.hidden.contains(pane) ? "hid the " : "showed the ") + pane.rawValue)
        }
        if !after.hidden.contains(.sidebar), before.sidebarView != after.sidebarView, let view = after.sidebarView {
            done.append("put \(view) in the sidebar")
        }
        if !after.hidden.contains(.panel), before.panelView != after.panelView, let view = after.panelView {
            done.append("put \(view) in the panel")
        }
        let tail = notes.isEmpty ? "" : " Note: " + notes.joined(separator: "; ") + "."
        guard !done.isEmpty else { return AppReply(message: "Nothing to change: the window already shows that." + tail) }
        record(AgentChange(who: who, summary: done.joined(separator: ", "), window: (workspaceID, before)))
        return AppReply(message: "Done: " + done.joined(separator: ", ") + ". The user can undo it." + tail)
    }

    // MARK: Undo

    /// Lists the change in Output and the status bar, and keeps it for Undo Change.
    private func record(_ change: AgentChange) {
        agentChanges.append(change)
        if agentChanges.count > Self.agentChangesKept { agentChanges.removeFirst(agentChanges.count - Self.agentChangesKept) }
        log("\(change.who) \(change.summary).")
        showStatusNote("\(change.who) \(change.summary); Undo Change (palette) takes it back.")
    }

    /// Takes back the last change an agent made: the settings get their earlier values, the
    /// window its earlier arrangement (when its workspace is on screen), the saved arrangements
    /// their earlier list.
    func undoAgentChange() {
        guard let change = agentChanges.popLast() else { NSSound.beep(); return }
        for key in change.settings.keys.sorted() {
            if let value = change.settings[key] { settings.set(value, for: key) }
        }
        if let window = change.window {
            if window.workspace == activeWorkspaceID, !isArranging {
                withAnimation(.smooth(duration: 0.25)) { show(window.arrangement, restoring: true) }
            } else {
                log("The window was left as it is: the workspace \(change.who) changed it in is not on screen.")
            }
        }
        if let list = change.arrangements { arrangements = list }
        log("Undid: \(change.who) \(change.summary).")
        showStatusNote("Undid: \(change.who) \(change.summary).")
    }
}
