import Foundation

/// `starslash mcp`: a Model Context Protocol server on standard input and output (one JSON-RPC
/// message per line), for Claude Code, Codex and other agents running in one of the app's
/// terminals. It is a thin client of the app's socket (`AppSocketClient`), with that terminal's
/// token, so it sees that terminal's workspace and nothing else. Read tools, showing a file,
/// editing an open document in the editor (one undoable edit, not saved), and the app's settings
/// and window arrangement (each change listed in Output and undoable; nothing that runs programs or
/// decides trust: those are not settings). Nothing here writes a document or runs a Git command
/// that changes anything. Requests are untrusted input: a tool's arguments become an `AppCommand`,
/// which the app checks again.
public struct MCPServer {
    /// Sends a command to the app; throws when the app cannot be reached.
    public typealias Send = (AppCommand) throws -> AppReply

    /// Bytes of old and new text one `edit_document` may carry, as sent (JSON-escaped): the app's
    /// requests are at most 1 MB.
    static let maximumEdit = 900 << 10

    /// The length of `text` in a JSON string at most: a control character takes six bytes
    /// (`\u0001`), a quote, backslash or slash two (`JSONEncoder` escapes slashes).
    static func jsonSize(_ text: String) -> Int {
        text.utf8.reduce(0) { size, byte in size + (byte < 0x20 ? 6 : byte == 0x22 || byte == 0x5C || byte == 0x2F ? 2 : 1) }
    }

    /// Newest first; the client's version is used when it is one of these.
    public static let protocolVersions = ["2025-06-18", "2025-03-26", "2024-11-05"]

    private let send: Send?
    private let resolve: (String) -> String
    private let version: String

    /// `send` is nil outside the app's terminals: every tool then says where it works.
    public init(version: String, send: Send?, resolve: @escaping (String) -> String) {
        self.version = version
        self.send = send
        self.resolve = resolve
    }

    struct Tool {
        let name: String
        let description: String
        let properties: [String: [String: String]]
        let required: [String]
    }

    /// Longest arrangement name taken.
    public static let maximumName = 100

    static let tools: [Tool] = [
        Tool(name: "workspace_status",
             description: """
                The \(Branding.productName) workspace this terminal belongs to: its folders, the \
                documents open in the editor, which one is active and which have unsaved changes \
                (for those, the file on disk is not what the user sees; use read_document), and, \
                while the workspace is on screen, its Git repositories: branch, upstream, ahead and \
                behind, changed files, an operation in progress, and every worktree.
                """,
             properties: [:], required: []),
        Tool(name: "read_document",
             description: """
                The text of a document open in \(Branding.productName), as the editor has it, \
                unsaved changes included. Only documents open in this terminal's workspace; read \
                other files from disk.
                """,
             properties: ["path": ["type": "string", "description": "The document's path, absolute or relative to the working directory."]],
             required: ["path"]),
        Tool(name: "get_selection",
             description: """
                The active document in \(Branding.productName) and the user's selection in it: \
                1-based start and end line and column, and the selected text. Works while the \
                terminal's workspace is on screen.
                """,
             properties: [:], required: []),
        Tool(name: "edit_document",
             description: """
                Replace text in a document open in \(Branding.productName)'s editor (this terminal's \
                workspace). old_text must occur exactly once in the editor's text, unsaved changes \
                included (read_document shows it). The change is one undoable edit in the editor and \
                is not saved: the user sees it, can undo it, and saves it. Use it for documents that \
                are open (writing such a file on disk would clash with the editor); edit other \
                files on disk as usual.
                """,
             properties: [
                "path": ["type": "string", "description": "The document's path, absolute or relative to the working directory."],
                "old_text": ["type": "string", "description": "The exact text to replace; it must occur once."],
                "new_text": ["type": "string", "description": "The text to put in its place (empty deletes)."],
             ],
             required: ["path", "old_text", "new_text"]),
        Tool(name: "open_in_editor",
             description: """
                Show a file in \(Branding.productName)'s editor, optionally at a line, in this \
                terminal's workspace (to point the user at something). Changes no file.
                """,
             properties: [
                "path": ["type": "string", "description": "The file's path, absolute or relative to the working directory."],
                "line": ["type": "integer", "description": "1-based line to show."],
             ],
             required: ["path"]),
        Tool(name: "get_settings",
             description: """
                \(Branding.productName)'s settings (those of settings.json): each key with its section, \
                what it does, what it takes, its default and its value now, and for a style or a \
                theme the names there are. Trust, agent hooks, terminal profiles' commands and \
                Settings ▸ Agents are not settings and cannot be read or changed here.
                """,
             properties: [:], required: []),
        Tool(name: "change_settings",
             description: """
                Change \(Branding.productName)'s settings: an object of keys (as get_settings lists \
                them) and new values, e.g. {"editor.fontSize": 18, "editor.lineNumbers": true}. All \
                or nothing: one value a setting does not take refuses the whole change. The app \
                writes settings.json and lists the change in Output; the user can undo it (Undo \
                Change in the palette, or the banner at the top of Settings). For the whole app, \
                not only this workspace.
                """,
             properties: ["settings": ["type": "object", "description": "Setting keys and their new values (true/false, a number, or text)."]],
             required: ["settings"]),
        Tool(name: "list_arrangements",
             description: """
                The saved window arrangements in \(Branding.productName), in order (⌘1–⌘4 apply the \
                first four): which panes each shows besides the editor, the sidebar's and panel's \
                views, and which one the window shows now.
                """,
             properties: [:], required: []),
        Tool(name: "apply_arrangement",
             description: """
                Show a saved arrangement (list_arrangements names them) in \(Branding.productName)'s \
                window, while this terminal's workspace is on screen. Undoable, like every change \
                made here. A terminal panel that would have to start a shell stays closed.
                """,
             properties: ["name": ["type": "string", "description": "The arrangement's name (case is ignored)."]],
             required: ["name"]),
        Tool(name: "save_arrangement",
             description: """
                Save \(Branding.productName)'s window as it is (which panes show, where, and how big) \
                as an arrangement, replacing one of that name, while this terminal's workspace is \
                on screen. Undoable.
                """,
             properties: ["name": ["type": "string", "description": "The name to save it as."]],
             required: ["name"]),
        Tool(name: "show_panes",
             description: """
                Show or hide panes of \(Branding.productName)'s window while this terminal's \
                workspace is on screen (e.g. the preview for writing slides): the sidebar, the \
                preview and the panel, and the view each shows. What is not given stays as it is. \
                Undoable. A terminal panel that would have to start a shell stays closed.
                """,
             properties: [
                "sidebar": ["type": "boolean", "description": "Show the sidebar."],
                "preview": ["type": "boolean", "description": "Show the preview beside the editor."],
                "panel": ["type": "boolean", "description": "Show the panel (terminal or Output)."],
                "sidebar_view": ["type": "string", "description": "The sidebar's view, and show it: \(AppCommand.PaneRequest.sidebarViews.joined(separator: ", "))."],
                "panel_view": ["type": "string", "description": "The panel's view, and show it: \(AppCommand.PaneRequest.panelViews.joined(separator: ", "))."],
             ],
             required: []),
    ]

    // MARK: Messages

    /// Handles one line from the client; returns the line to answer with (nil for notifications).
    public func handle(line: Data) -> Data? {
        guard let object = try? JSONSerialization.jsonObject(with: line) else {
            return encode(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"]])
        }
        guard let message = object as? [String: Any] else {
            return encode(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32600, "message": "Batches are not supported"]])
        }
        let id = message["id"]
        guard let method = message["method"] as? String else {
            // A response from the client (this server sends no requests): nothing to do.
            return nil
        }
        guard let id, !(id is NSNull) else { return nil }  // a notification (initialized, cancelled …)
        // A string or a finite number: anything else could not be written back (an infinite
        // number makes JSONSerialization raise, which would end the process).
        guard id is String || (id as? NSNumber).map({ $0.doubleValue.isFinite }) == true else {
            return encode(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32600, "message": "The id must be a string or a number"]])
        }
        let params = message["params"] as? [String: Any] ?? [:]
        switch method {
        case "initialize":
            let requested = params["protocolVersion"] as? String
            let chosen = requested.flatMap { Self.protocolVersions.contains($0) ? $0 : nil } ?? Self.protocolVersions[0]
            return result(id, [
                "protocolVersion": chosen,
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": Branding.cliName, "version": version],
                "instructions": """
                    Tools for the \(Branding.productName) app this terminal runs in: what is open in \
                    its editor (with unsaved changes), the user's selection, the workspace's Git \
                    repositories and worktrees, showing a file, editing a document that is open \
                    (as an undoable, unsaved edit), and the app's settings and window arrangement \
                    (each change undoable). Edit other files on disk as usual; the editor notices \
                    changes there.
                    """,
            ])
        case "ping":
            return result(id, [:])
        case "tools/list":
            return result(id, ["tools": Self.tools.map { tool in
                [
                    "name": tool.name,
                    "description": tool.description,
                    "inputSchema": ["type": "object", "properties": tool.properties, "required": tool.required] as [String: Any],
                ] as [String: Any]
            }])
        case "tools/call":
            guard let name = params["name"] as? String, Self.tools.contains(where: { $0.name == name }) else {
                return error(id, -32602, "Unknown tool: \(params["name"] as? String ?? "")")
            }
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            return result(id, call(name, arguments))
        default:
            return error(id, -32601, "Method not found: \(method)")
        }
    }

    // MARK: Tools

    /// A tool's result; failures are results too (`isError`), so the agent sees why.
    func call(_ name: String, _ arguments: [String: Any]) -> [String: Any] {
        guard let send else {
            return failure("""
                \(Branding.productName) is not reachable: `\(Branding.cliName) mcp` works when the agent \
                runs in a terminal of the running \(Branding.productName) app.
                """)
        }
        let command: AppCommand
        switch name {
        case "workspace_status":
            command = AppCommand(action: .status)
        case "get_selection":
            command = AppCommand(action: .selection)
        case "edit_document":
            guard let path = arguments["path"] as? String, !path.isEmpty else { return failure("“path” is required.") }
            guard let old = arguments["old_text"] as? String, !old.isEmpty else { return failure("“old_text” is required and cannot be empty.") }
            guard let new = arguments["new_text"] as? String else { return failure("“new_text” is required (empty deletes).") }
            guard Self.jsonSize(old) + Self.jsonSize(new) <= Self.maximumEdit else {
                return failure("The edit is too large to send to the editor; edit the file on disk instead, or in smaller parts.")
            }
            command = AppCommand(action: .edit, paths: [resolve(path)], edit: .init(oldText: old, newText: new))
        case "read_document", "open_in_editor":
            guard let path = arguments["path"] as? String, !path.isEmpty else { return failure("“path” is required.") }
            let line = (arguments["line"] as? NSNumber)?.intValue
            if let line, line < 1 { return failure("“line” starts at 1.") }
            command = AppCommand(action: name == "read_document" ? .read : .open, paths: [resolve(path)], line: line)
        case "get_settings":
            command = AppCommand(action: .settings)
        case "change_settings":
            guard let entries = arguments["settings"] as? [String: Any], !entries.isEmpty else {
                return failure("“settings” is required: an object of setting keys and new values (get_settings lists them).")
            }
            var values: [String: SettingValue] = [:]
            var problems: [String] = []
            for (key, raw) in entries {
                if let value = SettingValue(json: raw) { values[key] = value } else { problems.append("\(key): a setting takes true/false, a number or text") }
            }
            let checked = SettingsChange.check(values)
            problems += checked.problems
            guard problems.isEmpty else {
                return failure("Nothing was changed: " + problems.sorted().joined(separator: "; ") + ".")
            }
            command = AppCommand(action: .changeSettings, settings: checked.values)
        case "list_arrangements":
            command = AppCommand(action: .arrangements)
        case "apply_arrangement", "save_arrangement":
            guard let given = arguments["name"] as? String else { return failure("“name” is required.") }
            let trimmed = given.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.count <= Self.maximumName else {
                return failure("“name” takes 1–\(Self.maximumName) characters.")
            }
            command = AppCommand(action: name == "apply_arrangement" ? .applyArrangement : .saveArrangement, name: trimmed)
        case "show_panes":
            var panes = AppCommand.PaneRequest()
            for (key, path) in [("sidebar", \AppCommand.PaneRequest.sidebar), ("preview", \.preview), ("panel", \.panel)] {
                guard let raw = arguments[key] else { continue }
                guard let flag = SettingValue(json: raw)?.bool else { return failure("“\(key)” takes true or false.") }
                panes[keyPath: path] = flag
            }
            for (key, path, allowed) in [("sidebar_view", \AppCommand.PaneRequest.sidebarView, AppCommand.PaneRequest.sidebarViews),
                                         ("panel_view", \.panelView, AppCommand.PaneRequest.panelViews)] {
                guard let raw = arguments[key] else { continue }
                guard let view = raw as? String, allowed.contains(view) else {
                    return failure("“\(key)” takes one of \(allowed.joined(separator: ", ")).")
                }
                panes[keyPath: path] = view
            }
            guard !panes.isEmpty else { return failure("Nothing to change: give sidebar, preview, panel, sidebar_view or panel_view.") }
            command = AppCommand(action: .showPanes, panes: panes)
        default:
            return failure("Unknown tool: \(name)")
        }
        let reply: AppReply
        do {
            reply = try send(command)
        } catch {
            return failure("\(Branding.productName) did not answer (\(error.localizedDescription)).")
        }
        guard reply.ok else { return failure(reply.error ?? "\(Branding.productName) refused the request.") }
        switch name {
        case "workspace_status":
            return text(json(reply.status))
        case "read_document":
            guard let document = reply.document else { return failure("No document in the answer.") }
            var content = [["type": "text", "text": document.text]]
            if document.unsaved {
                content.append(["type": "text", "text": "Note: this text has unsaved changes; the file on disk differs."])
            }
            return ["content": content]
        case "get_selection":
            guard let document = reply.document else { return failure("No document in the answer.") }
            struct Answer: Encodable { let path: String; let unsaved: Bool; let selection: AppDocument.Selection? }
            return text(json(Answer(path: document.path, unsaved: document.unsaved, selection: document.selection)))
        case "get_settings":
            struct Answer: Encodable { let file: String?; let settings: [AppSetting] }
            return text(json(Answer(file: reply.settingsFile, settings: reply.settings ?? [])))
        case "list_arrangements":
            return text(json(reply.arrangements ?? []))
        default:
            return text(reply.message ?? "Done.")
        }
    }

    private func text(_ string: String) -> [String: Any] {
        ["content": [["type": "text", "text": string]]]
    }

    private func failure(_ message: String) -> [String: Any] {
        ["content": [["type": "text", "text": message]], "isError": true]
    }

    private func json<T: Encodable>(_ value: T) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(value)).flatMap { String(data: $0, encoding: .utf8) } ?? "null"
    }

    private func result(_ id: Any, _ value: [String: Any]) -> Data? {
        encode(["jsonrpc": "2.0", "id": id, "result": value])
    }

    private func error(_ id: Any, _ code: Int, _ message: String) -> Data? {
        encode(["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]])
    }

    /// One line: JSONSerialization escapes newlines inside strings and adds none of its own. An
    /// object it cannot write (it would raise, not throw) becomes an internal error.
    private func encode(_ object: [String: Any]) -> Data? {
        guard JSONSerialization.isValidJSONObject(object) else {
            return try? JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": NSNull(),
                                                                "error": ["code": -32603, "message": "Internal error"]] as [String: Any])
        }
        return try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])
    }
}
