import Foundation
import Testing
@testable import StarSlashCore

/// `starslash mcp`: JSON-RPC over lines, with the app's socket replaced by a closure.
@Suite struct MCPServerTests {
    /// Records the commands it gets and answers with `reply`.
    final class FakeApp: @unchecked Sendable {
        var commands: [AppCommand] = []
        var reply: (AppCommand) throws -> AppReply

        init(_ reply: @escaping (AppCommand) throws -> AppReply = { _ in AppReply() }) { self.reply = reply }

        var server: MCPServer {
            MCPServer(version: "1.2.3", send: { command in
                self.commands.append(command)
                return try self.reply(command)
            }, resolve: { $0.hasPrefix("/") ? $0 : "/work/" + $0 })
        }
    }

    private func call(_ server: MCPServer, _ message: [String: Any]) throws -> [String: Any]? {
        let line = try JSONSerialization.data(withJSONObject: message)
        guard let answer = server.handle(line: line) else { return nil }
        #expect(!answer.contains(UInt8(ascii: "\n")), "one line per message")
        return try JSONSerialization.jsonObject(with: answer) as? [String: Any]
    }

    private func tool(_ server: MCPServer, _ name: String, _ arguments: [String: Any] = [:]) throws -> (text: [String], isError: Bool) {
        let answer = try #require(try call(server, ["jsonrpc": "2.0", "id": 7, "method": "tools/call",
                                                    "params": ["name": name, "arguments": arguments]]))
        let result = try #require(answer["result"] as? [String: Any])
        let content = result["content"] as? [[String: Any]] ?? []
        return (content.compactMap { $0["text"] as? String }, result["isError"] as? Bool ?? false)
    }

    @Test func initializeNegotiatesTheVersion() throws {
        let server = FakeApp().server
        let answer = try #require(try call(server, ["jsonrpc": "2.0", "id": 1, "method": "initialize",
                                                    "params": ["protocolVersion": "2025-03-26", "capabilities": [:]]]))
        #expect(answer["id"] as? Int == 1)
        let result = try #require(answer["result"] as? [String: Any])
        #expect(result["protocolVersion"] as? String == "2025-03-26")
        #expect((result["serverInfo"] as? [String: Any])?["version"] as? String == "1.2.3")
        #expect((result["capabilities"] as? [String: Any])?["tools"] != nil)

        let newer = try #require(try call(server, ["jsonrpc": "2.0", "id": "a", "method": "initialize",
                                                   "params": ["protocolVersion": "2099-01-01"]]))
        #expect(newer["id"] as? String == "a")
        #expect((newer["result"] as? [String: Any])?["protocolVersion"] as? String == MCPServer.protocolVersions[0])
    }

    @Test func notificationsAndResponsesGetNoAnswer() throws {
        let server = FakeApp().server
        #expect(try call(server, ["jsonrpc": "2.0", "method": "notifications/initialized"]) == nil)
        #expect(try call(server, ["jsonrpc": "2.0", "id": NSNull(), "method": "ping"]) == nil)
        #expect(try call(server, ["jsonrpc": "2.0", "id": 3, "result": [:]]) == nil)
        let ping = try #require(try call(server, ["jsonrpc": "2.0", "id": 4, "method": "ping"]))
        #expect(ping["result"] as? [String: Any] != nil)
    }

    @Test func malformedRequestsGetErrors() throws {
        let server = FakeApp().server
        func code(_ data: Data) throws -> Int? {
            let answer = try #require(server.handle(line: data))
            let object = try #require(try JSONSerialization.jsonObject(with: answer) as? [String: Any])
            return (object["error"] as? [String: Any])?["code"] as? Int
        }
        #expect(try code(Data("{not json".utf8)) == -32700)
        #expect(try code(Data("[{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}]".utf8)) == -32600)
        #expect(try code(Data("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"resources/list\"}".utf8)) == -32601)
        #expect(try code(Data("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"rm_rf\"}}".utf8)) == -32602)
        // An id JSONSerialization reads as infinity cannot be written back: refused, no crash.
        #expect(try code(Data("{\"jsonrpc\":\"2.0\",\"id\":-1e999,\"method\":\"ping\"}".utf8)) == -32600)
        #expect(try code(Data("{\"jsonrpc\":\"2.0\",\"id\":{\"a\":1},\"method\":\"ping\"}".utf8)) == -32600)
    }

    @Test func toolsAreListedWithSchemas() throws {
        let answer = try #require(try call(FakeApp().server, ["jsonrpc": "2.0", "id": 2, "method": "tools/list"]))
        let tools = try #require((answer["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        #expect(tools.compactMap { $0["name"] as? String } == [
            "workspace_status", "read_document", "get_selection", "edit_document", "open_in_editor",
            "get_settings", "change_settings", "list_arrangements", "apply_arrangement", "save_arrangement", "show_panes",
        ])
        let read = try #require(tools.first { $0["name"] as? String == "read_document" })
        let schema = try #require(read["inputSchema"] as? [String: Any])
        #expect(schema["type"] as? String == "object" && schema["required"] as? [String] == ["path"])
    }

    @Test func toolsBecomeAppCommands() throws {
        let app = FakeApp { command in
            var reply = AppReply()
            switch command.action {
            case .status:
                reply.status = AppStatus(workspace: "Notes", workspaceID: "id", shown: true, folders: ["/work"],
                                         documents: [.init(path: "/work/a.md", unsaved: true, active: true)])
            case .read:
                reply.document = AppDocument(path: command.paths[0], text: "# Draft\n", unsaved: true)
            case .selection:
                reply.document = AppDocument(path: "/work/a.md", text: "ab\ncd", unsaved: false,
                                             selection: .init(startLine: 2, startColumn: 1, endLine: 2, endColumn: 3, text: "cd"))
            default:
                reply.message = "Opened “a.md”."
            }
            return reply
        }
        let server = app.server

        let status = try tool(server, "workspace_status")
        #expect(!status.isError && status.text[0].contains("\"workspace\" : \"Notes\""))
        let read = try tool(server, "read_document", ["path": "a.md"])
        #expect(read.text == ["# Draft\n", "Note: this text has unsaved changes; the file on disk differs."])
        let selection = try tool(server, "get_selection")
        #expect(selection.text[0].contains("\"startLine\" : 2") && selection.text[0].contains("\"text\" : \"cd\""))
        let open = try tool(server, "open_in_editor", ["path": "/work/a.md", "line": 12])
        #expect(open.text == ["Opened “a.md”."])

        #expect(app.commands.map(\.action) == [.status, .read, .selection, .open])
        #expect(app.commands[1].paths == ["/work/a.md"])
        #expect(app.commands[3].paths == ["/work/a.md"] && app.commands[3].line == 12)
    }

    @Test func editsBecomeEditCommands() throws {
        let app = FakeApp { _ in AppReply(message: "Replaced in “a.md” at line 3, in the editor: not saved; the user can undo it.") }
        let done = try tool(app.server, "edit_document", ["path": "a.md", "old_text": "teh", "new_text": "the"])
        #expect(!done.isError && done.text[0].contains("line 3"))
        #expect(app.commands.first == AppCommand(action: .edit, paths: ["/work/a.md"], edit: .init(oldText: "teh", newText: "the")))

        let deletes = try tool(app.server, "edit_document", ["path": "a.md", "old_text": "x", "new_text": ""])
        #expect(!deletes.isError && app.commands.last?.edit?.newText == "")
        // Refused before reaching the app: no text to find, no replacement given, too large.
        #expect(try tool(app.server, "edit_document", ["path": "a.md", "old_text": "", "new_text": "y"]).isError)
        #expect(try tool(app.server, "edit_document", ["path": "a.md", "old_text": "x"]).isError)
        let huge = String(repeating: "x", count: MCPServer.maximumEdit)
        #expect(try tool(app.server, "edit_document", ["path": "a.md", "old_text": "x", "new_text": huge]).isError)
        // Counted as sent: control characters grow sixfold in JSON.
        let escaped = String(repeating: "\u{1}", count: MCPServer.maximumEdit / 5)
        #expect(try tool(app.server, "edit_document", ["path": "a.md", "old_text": "x", "new_text": escaped]).isError)
        #expect(MCPServer.jsonSize("a\"\\\n/") == 1 + 2 + 2 + 6 + 2)
        #expect(app.commands.count == 2)

        // What the server allows fits in one request to the app.
        let largest = AppRequest(token: String(repeating: "t", count: 64), command: AppCommand(
            action: .edit, paths: ["/" + String(repeating: "p", count: 1000)],
            edit: .init(oldText: String(repeating: "/", count: MCPServer.maximumEdit / 4), newText: String(repeating: "\u{1}", count: MCPServer.maximumEdit / 12))))
        #expect(try JSONEncoder().encode(largest).count < AppSocketServer.maxLine)
    }

    @Test func settingsToolsBecomeCheckedCommands() throws {
        let definition = try #require(SettingsCatalog.definition("editor.fontSize"))
        let app = FakeApp { command in
            var reply = AppReply(message: "Changed editor.fontSize 16 → 18. The user can undo it.")
            if command.action == .settings {
                reply.settings = [AppSetting(definition, value: .number(18))]
                reply.settingsFile = "/support/settings.json"
            }
            return reply
        }
        let list = try tool(app.server, "get_settings")
        #expect(!list.isError && list.text[0].contains("\"file\" : \"/support/settings.json\""))
        #expect(list.text[0].contains("\"key\" : \"editor.fontSize\"") && list.text[0].contains("\"allowed\" : \"10–32\""))

        let changed = try tool(app.server, "change_settings", ["settings": ["editor.fontSize": 40, "editor.lineNumbers": true]])
        #expect(!changed.isError && changed.text[0].contains("undo"))
        // Brought into range before it is sent; the app checks again.
        #expect(app.commands.last == AppCommand(action: .changeSettings,
                                                settings: ["editor.fontSize": .number(32), "editor.lineNumbers": .bool(true)]))

        // Refused before reaching the app, the whole change: an unknown key, a wrong kind, null.
        let refused = try tool(app.server, "change_settings", ["settings": ["editor.fontSize": 18, "editor.lineNumbers": "yes"]])
        #expect(refused.isError && refused.text[0].hasPrefix("Nothing was changed: editor.lineNumbers takes true or false"))
        #expect(try tool(app.server, "change_settings", ["settings": ["agents.hooks": true]]).isError)
        #expect(try tool(app.server, "change_settings", ["settings": ["editor.fontSize": NSNull()]]).isError)
        #expect(try tool(app.server, "change_settings", ["settings": [:]]).isError)
        #expect(try tool(app.server, "change_settings").isError)
        #expect(app.commands.map(\.action) == [.settings, .changeSettings])
    }

    @Test func windowToolsBecomeCommands() throws {
        let app = FakeApp { command in
            var reply = AppReply(message: "Done.")
            if command.action == .arrangements {
                reply.arrangements = [AppArrangement(name: "Writing", shortcut: "⌘1", shows: [], sidebarView: nil, panelView: nil, current: true)]
            }
            return reply
        }
        let list = try tool(app.server, "list_arrangements")
        #expect(list.text[0].contains("\"name\" : \"Writing\"") && list.text[0].contains("\"current\" : true"))
        _ = try tool(app.server, "apply_arrangement", ["name": "  Writing "])
        _ = try tool(app.server, "save_arrangement", ["name": "Slides"])
        _ = try tool(app.server, "show_panes", ["preview": true, "sidebar_view": "outline", "panel": false])
        #expect(app.commands == [
            AppCommand(action: .arrangements),
            AppCommand(action: .applyArrangement, name: "Writing"),
            AppCommand(action: .saveArrangement, name: "Slides"),
            AppCommand(action: .showPanes, panes: .init(preview: true, panel: false, sidebarView: "outline")),
        ])

        // Refused before reaching the app.
        #expect(try tool(app.server, "apply_arrangement", ["name": "   "]).isError)
        #expect(try tool(app.server, "save_arrangement", ["name": String(repeating: "x", count: MCPServer.maximumName + 1)]).isError)
        #expect(try tool(app.server, "show_panes").isError)
        #expect(try tool(app.server, "show_panes", ["preview": 1]).isError)
        #expect(try tool(app.server, "show_panes", ["sidebar_view": "settings"]).isError)
        #expect(try tool(app.server, "show_panes", ["panel_view": "problems"]).isError)
        #expect(app.commands.count == 4)

        // The new fields travel; a request without them (an older CLI's) still decodes.
        let request = AppRequest(token: "t", command: app.commands[3])
        #expect(try JSONDecoder().decode(AppRequest.self, from: JSONEncoder().encode(request)) == request)
        let older = Data(#"{"version":4,"token":"t","command":{"action":"status","paths":[]}}"#.utf8)
        #expect(try JSONDecoder().decode(AppRequest.self, from: older).command?.settings == nil)
    }

    @Test func failuresAreToolResults() throws {
        let app = FakeApp { _ in AppReply(failure: .notFound, "“b.md” is not open in “Notes”; read the file itself") }
        let refused = try tool(app.server, "read_document", ["path": "b.md"])
        #expect(refused.isError && refused.text[0].contains("read the file itself"))

        #expect(try tool(app.server, "read_document").isError)
        #expect(try tool(app.server, "open_in_editor", ["path": "a.md", "line": 0]).isError)
        #expect(app.commands.count == 1)

        struct Gone: Error {}
        let unreachable = try tool(FakeApp { _ in throw Gone() }.server, "workspace_status")
        #expect(unreachable.isError && unreachable.text[0].contains("did not answer"))

        // Outside the app's terminals every tool says where it works.
        let outside = MCPServer(version: "1", send: nil, resolve: { $0 })
        let answer = try tool(outside, "get_selection")
        #expect(answer.isError && answer.text[0].contains("terminal of the running"))
    }

    @Test func selectionsAreCountedInCharactersAndLines() throws {
        let text = "Prvi red\nDrugi 👋🏽 red\r\nTreći"
        let ns = text as NSString
        let range = ns.range(of: "👋🏽 red\r\nTre")
        let selection = try #require(AppDocument.Selection.of(range, in: text))
        #expect(selection.startLine == 2 && selection.startColumn == 7)
        #expect(selection.endLine == 3 && selection.endColumn == 4)
        #expect(selection.text == "👋🏽 red\r\nTre")

        let caret = try #require(AppDocument.Selection.of(NSRange(location: 0, length: 0), in: text))
        #expect(caret.startLine == 1 && caret.startColumn == 1 && caret.text.isEmpty)
        #expect(AppDocument.Selection.of(NSRange(location: 5, length: 999), in: text) == nil)
        #expect(AppDocument.Selection.of(NSRange(location: NSNotFound, length: 0), in: text) == nil)
    }

    @Test func statusWithRepositoriesTravelsAndOlderRepliesStillDecode() throws {
        var reply = AppReply()
        reply.status = AppStatus(workspace: "W", workspaceID: "id", shown: true, folders: ["/w"], documents: [], repositories: [
            .init(root: "/w", branch: "main", upstream: "origin/main", ahead: 1, behind: 0, changedFiles: 2, operation: "rebase",
                  worktrees: [.init(path: "/w", branch: "main", current: true), .init(path: "/w-x", branch: nil, current: false)]),
        ])
        let decoded = try JSONDecoder().decode(AppReply.self, from: JSONEncoder().encode(reply))
        #expect(decoded.status == reply.status)
        let older = Data(#"{"ok":true,"status":{"workspace":"W","workspaceID":"id","shown":false,"folders":[],"documents":[]}}"#.utf8)
        #expect(try JSONDecoder().decode(AppReply.self, from: older).status?.repositories == nil)
    }

    @Test func documentsTravelInReplies() throws {
        var reply = AppReply()
        reply.document = AppDocument(path: "/w/a.md", text: "x", unsaved: true,
                                     selection: .init(startLine: 1, startColumn: 1, endLine: 1, endColumn: 2, text: "x"))
        let decoded = try JSONDecoder().decode(AppReply.self, from: JSONEncoder().encode(reply))
        #expect(decoded.document == reply.document)
        #expect(AppCommand(action: .selection).replyTimeout == .seconds(15))
    }
}
