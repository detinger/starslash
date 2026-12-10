import Foundation
import Testing
@testable import StarSlashCore

@Suite struct TerminalProfilesTests {
    @Test func quotesEveryArgumentSoNothingIsShellCode() async throws {
        let nasty = ["/Users/a b/bin/claude", "it's", "$(touch pwned)", "`id`", "a;b && c", "line\nbreak", "", "*"]
        let line = TerminalProfile.commandLine(nasty)
        #expect(line.hasPrefix("'/Users/a b/bin/claude' 'it'\\''s' '$(touch pwned)'"))
        // A real shell reads back exactly the arguments, and runs nothing.
        let temp = try TemporaryDirectory()
        let result = try await ProcessRunner.run(
            executable: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "cd \"$1\" && printf '%s\\0' " + TerminalProfile.commandLine(Array(nasty.dropFirst())), "sh", temp.url.path],
            timeout: .seconds(10))
        #expect(result.succeeded)
        #expect(result.stdoutText.split(separator: "\0", omittingEmptySubsequences: false).dropLast().map(String.init)
                == Array(nasty.dropFirst()))
        #expect(!FileManager.default.fileExists(atPath: temp.url.appendingPathComponent("pwned").path))
    }

    @Test func profilesBuildTheirCommands() {
        let exe = URL(fileURLWithPath: "/opt/homebrew/bin/codex")
        #expect(TerminalProfile.shell.command(executable: nil, shell: "/bin/zsh") == nil)
        #expect(TerminalProfile.codex.command(executable: exe, shell: "/bin/zsh") == "'/opt/homebrew/bin/codex'")
        #expect(TerminalProfile.codex.command(executable: nil, shell: "/bin/zsh") == nil, "unresolved: not run by name")
        let custom = TerminalProfile(name: "Tests", kind: .custom, arguments: ["swift test && echo done"])
        #expect(custom.command(executable: nil, shell: "/bin/zsh") == "'/bin/zsh' '-lc' 'swift test && echo done'")
        #expect(TerminalProfile(name: "Empty", kind: .custom, arguments: ["  "]).command(executable: nil, shell: "/bin/zsh") == nil)
        #expect(TerminalProfile.builtIn.map(\.id) == ["shell", "claude", "codex"])
        #expect(TerminalProfile.claudeCode.isAgent && !TerminalProfile.shell.isAgent)
    }

    @Test func locatesProgramsThroughTheShellNotTheAppsPath() async throws {
        let temp = try TemporaryDirectory()
        let bin = temp.url.appendingPathComponent("my bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let tool = bin.appendingPathComponent("fake-agent")
        try "#!/bin/sh\n".write(to: tool, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        // The shell's PATH (from its environment here) has the folder; the name is an argument.
        let env = ["PATH": bin.path + ":/usr/bin:/bin", "HOME": temp.url.path]
        let found = try await ShellProgramLocator.locate("fake-agent", shell: "/bin/sh", environment: env)
        #expect(found.path == tool.path)
        await #expect(throws: ShellProgramLocator.Failure.notFound("no-such-agent-xyz")) {
            try await ShellProgramLocator.locate("no-such-agent-xyz", shell: "/bin/sh", environment: env)
        }
        await #expect(throws: ShellProgramLocator.Failure.notFound("-x")) {
            try await ShellProgramLocator.locate("-x", shell: "/bin/sh", environment: env)
        }
        // A name that is shell code is looked up literally, not run.
        let marker = temp.url.appendingPathComponent("pwned")
        _ = try? await ShellProgramLocator.locate("x; touch '\(marker.path)'", shell: "/bin/sh", environment: env)
        #expect(!FileManager.default.fileExists(atPath: marker.path))
        #expect(try await ShellProgramLocator.locate(tool.path).path == tool.path)
    }

    @Test func activityIsInferredAndSaysSo() {
        var activity = AgentActivity.running
        activity = activity.applying(.attention)
        #expect(activity == .wantsAttention)
        activity = activity.applying(.viewed)
        #expect(activity == .running)
        activity = activity.applying(.viewed)
        #expect(activity == .running)
        activity = activity.applying(.processGone)
        #expect(activity == .exited)
        #expect(activity.applying(.attention) == .exited && activity.applying(.processAlive) == .exited)
        #expect(AgentActivity.wantsAttention.explanation.contains("bell"))
        #expect(AgentActivity.exited.explanation.contains("not proof"))
    }
}
