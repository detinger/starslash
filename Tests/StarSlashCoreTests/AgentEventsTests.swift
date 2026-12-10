import Foundation
import Synchronization
import Testing
@testable import StarSlashCore

@Suite struct AgentEventsTests {
    private func report(_ json: String) -> AgentReport? { AgentReport.from(agentJSON: Data(json.utf8)) }

    @Test func claudeCodeHooks() {
        #expect(report(#"{"hook_event_name":"UserPromptSubmit","prompt":"secret"}"#) == .working)
        #expect(report(#"{"hook_event_name":"Stop","stop_hook_active":false}"#) == .done)
        #expect(report(#"{"hook_event_name":"StopFailure","error":"overloaded"}"#) == .failed)
        #expect(report(#"{"hook_event_name":"SessionEnd"}"#) == .ended)
        #expect(report(#"{"hook_event_name":"Notification","notification_type":"permission_prompt","message":"x"}"#) == .waitingForApproval)
        #expect(report(#"{"hook_event_name":"Notification","notification_type":"idle_prompt"}"#) == .waitingForInput)
        #expect(report(#"{"hook_event_name":"Notification","notification_type":"auth_success"}"#) == nil)
        #expect(report(#"{"hook_event_name":"Notification","message":"Claude needs your permission to use Bash"}"#) == .waitingForApproval)
        #expect(report(#"{"hook_event_name":"Notification","message":"Claude is waiting for your input"}"#) == .waitingForInput)
        #expect(report(#"{"hook_event_name":"PreCompact"}"#) == nil)
    }

    @Test func codexNotifyAndNonsense() {
        #expect(report(#"{"type":"agent-turn-complete","thread-id":"t","last-assistant-message":"secret"}"#) == .done)
        #expect(report(#"{"type":"something-new"}"#) == nil)
        #expect(report("not json") == nil)
        #expect(report("[1,2]") == nil)
    }

    @Test func socketNamesAndTokens() {
        let path = AgentBridge.socketPath(pid: 4242, directory: "/tmp/x")
        #expect(path == "/tmp/x/starslash-4242.sock")
        #expect(AgentBridge.pid(ofSocketNamed: "starslash-4242.sock") == 4242)
        #expect(AgentBridge.pid(ofSocketNamed: "other-4242.sock") == nil)
        let token = AgentBridge.newToken()
        #expect(token.count == 64 && token != AgentBridge.newToken())
        #expect(AgentBridge.claudeCodeHooks.contains(#"\"$STARSLASH_CLI\" agent-event"#))
        #expect(AgentBridge.codexNotify.hasPrefix(#"notify = ["/bin/sh", "-c""#))
    }

    /// The lines shown in Settings ▸ Agents parse, and do nothing (exit 0, no output) outside the
    /// app's terminals; inside, they run the CLI with the agent's JSON.
    @Test func configurationLinesAreHarmlessOutsideTheApp() async throws {
        let json = try JSONSerialization.jsonObject(with: Data("{\(AgentBridge.claudeCodeHooks)}".utf8)) as? [String: Any]
        let hooks = try #require(json?["hooks"] as? [String: [[String: Any]]])
        #expect(Set(hooks.keys) == ["UserPromptSubmit", "Notification", "Stop", "StopFailure", "SessionEnd"])
        let command = try #require((hooks["Stop"]?.first?["hooks"] as? [[String: String]])?.first?["command"])
        let shellScript = try #require(AgentBridge.codexNotify.split(separator: "\"-c\", \"").last?.split(separator: "\", \"").first)
            .replacingOccurrences(of: #"\""#, with: "\"")

        let temp = try TemporaryDirectory()
        let fake = temp.url.appendingPathComponent("fake-cli")
        try "#!/bin/sh\nprintf '%s|' \"$@\" > \"$0.out\"\n".write(to: fake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        for (environment, ran) in [([String: String](), false), ([AgentBridge.cliVariable: fake.path], true)] {
            let env = environment.merging(["PATH": "/usr/bin:/bin"]) { a, _ in a }
            let claude = try await ProcessRunner.run(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", command],
                                                     environment: env, timeout: .seconds(10))
            #expect(claude.succeeded && claude.stdoutText.isEmpty)
            #expect(FileManager.default.fileExists(atPath: fake.path + ".out") == ran)
            if ran { #expect(try String(contentsOfFile: fake.path + ".out", encoding: .utf8) == "agent-event|") }
            try? FileManager.default.removeItem(atPath: fake.path + ".out")
            let codex = try await ProcessRunner.run(executable: URL(fileURLWithPath: "/bin/sh"),
                                                    arguments: ["-c", shellScript, "starslash-notify", #"{"type":"agent-turn-complete"}"#],
                                                    environment: env, timeout: .seconds(10))
            #expect(codex.succeeded && codex.stdoutText.isEmpty)
            if ran { #expect(try String(contentsOfFile: fake.path + ".out", encoding: .utf8) == #"agent-event|{"type":"agent-turn-complete"}|"#) }
            try? FileManager.default.removeItem(atPath: fake.path + ".out")
        }
    }

    @Test func roundTripOverTheSocket() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ae-\(getpid())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let received = Mutex<[(UUID, AgentReport)]>([])
        let server = AppSocketServer(path: AgentBridge.socketPath(directory: directory.path)) { terminal, request, reply in
            if let state = request.state { received.withLock { $0.append((terminal, state)) } }
            reply(AppReply())
        }
        try server.start()
        defer { server.stop() }
        let attributes = try FileManager.default.attributesOfItem(atPath: server.path)
        #expect((attributes[.posixPermissions] as? Int ?? 0) & 0o077 == 0)

        let terminal = UUID()
        server.register(token: "abc", for: terminal)
        let ok = try AppSocketClient.send(AppRequest(token: "abc", state: .waitingForApproval), to: server.path)
        #expect(ok.ok)
        let refused = try AppSocketClient.send(AppRequest(token: "nope", state: .done), to: server.path)
        #expect(!refused.ok && refused.error != nil && refused.failure == .unknownTerminal)
        server.unregister(token: "abc")
        #expect(try !AppSocketClient.send(AppRequest(token: "abc", state: .done), to: server.path).ok)
        let events = received.withLock { $0 }
        #expect(events.count == 1 && events.first?.0 == terminal && events.first?.1 == .waitingForApproval)

        server.stop()
        #expect(!FileManager.default.fileExists(atPath: server.path))
        #expect(throws: (any Error).self) { try AppSocketClient.send(AppRequest(token: "abc", state: .done), to: server.path) }
    }

    /// Requests from a version-1 CLI (agent-event before commands existed) still work.
    @Test func olderRequestsAreUnderstood() throws {
        let old = #"{"version":1,"token":"t","state":"done"}"#
        let request = try JSONDecoder().decode(AppRequest.self, from: Data(old.utf8))
        #expect(request.state == .done && request.command == nil)
        let reply = try JSONDecoder().decode(AppReply.self, from: Data(#"{"ok":true}"#.utf8))
        #expect(reply.ok && reply.error == nil)
    }

    @Test func commandsGetTheirAnswer() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ac-\(getpid())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let seen = Mutex<[AppCommand]>([])
        let server = AppSocketServer(path: AgentBridge.socketPath(directory: directory.path)) { _, request, reply in
            guard let command = request.command else { return reply(AppReply()) }
            seen.withLock { $0.append(command) }
            switch command.action {
            case .status:
                var answer = AppReply()
                answer.status = AppStatus(workspace: "w", workspaceID: "id", shown: true, folders: ["/w"],
                                          documents: [.init(path: "/w/a.md", unsaved: true, active: true)])
                reply(answer)
            case .export:
                // Answered later, from another thread, as an export does.
                DispatchQueue.global().asyncAfter(deadline: .now() + 1.5) {
                    var answer = AppReply()
                    answer.output = "/w/a.pdf"
                    reply(answer)
                    reply(AppReply(failure: .failed, "a second answer is ignored"))
                }
            default:
                reply(AppReply(failure: .notFound, "no such file or folder: \(command.paths.first ?? "")"))
            }
        }
        try server.start()
        defer { server.stop() }
        server.register(token: "tok", for: UUID())

        let status = try AppSocketClient.send(AppRequest(token: "tok", command: AppCommand(action: .status)), to: server.path)
        #expect(status.status?.documents.first?.unsaved == true && status.status?.folders == ["/w"])

        // A slow export answers after more than the 1 s a connection gets for its request, and
        // an agent's event from another terminal meanwhile is not held up by it.
        let exported = Mutex<AppReply?>(nil)
        let exporting = Thread {
            let reply = try? AppSocketClient.send(AppRequest(token: "tok", command: AppCommand(action: .export, paths: ["/w/a.md"])), to: server.path)
            exported.withLock { $0 = reply }
        }
        exporting.start()
        Thread.sleep(forTimeInterval: 0.2)
        let started = Date()
        #expect(try AppSocketClient.send(AppRequest(token: "tok", state: .working), to: server.path).ok)
        #expect(Date().timeIntervalSince(started) < 1)
        for _ in 0..<40 where exported.withLock({ $0 }) == nil { Thread.sleep(forTimeInterval: 0.1) }
        #expect(exported.withLock { $0 }?.output == "/w/a.pdf")

        let missing = try AppSocketClient.send(AppRequest(token: "tok", command: AppCommand(action: .open, paths: ["/nope"], line: 3)), to: server.path)
        #expect(!missing.ok && missing.failure == .notFound)
        #expect(seen.withLock { $0.last } == AppCommand(action: .open, paths: ["/nope"], line: 3))

        // A request from a newer CLI than the app is answered, not misread.
        var newer = AppRequest(token: "tok", command: AppCommand(action: .status))
        newer.version = AppRequest.currentVersion + 1
        let refused = try AppSocketClient.send(newer, to: server.path)
        #expect(!refused.ok && refused.error?.contains("newer") == true)
    }

    @Test func fileLineArguments() {
        let files: Set<String> = ["notes.md", "a:1", "dir/x.md", "odd:name.md"]
        let exists = { files.contains($0) }
        func parse(_ s: String) -> String {
            let l = AppCommand.location(s, exists: exists)
            return "\(l.path)|\(l.line.map(String.init) ?? "-")|\(l.column.map(String.init) ?? "-")"
        }
        #expect(parse("notes.md") == "notes.md|-|-")
        #expect(parse("notes.md:12") == "notes.md|12|-")
        #expect(parse("notes.md:12:5") == "notes.md|12|5")
        #expect(parse("dir/x.md:3") == "dir/x.md|3|-")
        #expect(parse("a:1") == "a:1|-|-")                  // a file with that very name
        #expect(parse("a:1:4") == "a:1|4|-")
        #expect(parse("odd:name.md:7") == "odd:name.md|7|-")
        #expect(parse("notes.md:0") == "notes.md:0|-|-")    // not a line: left as a (missing) path
        #expect(parse("notes.md:x") == "notes.md:x|-|-")
        #expect(parse("missing.md:4") == "missing.md:4|-|-")
    }
}
