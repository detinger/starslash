import Darwin
import Foundation
import Testing
@testable import StarSlashCore

@Suite("ProcessRunner")
struct ProcessRunnerTests {
    let sh = URL(fileURLWithPath: "/bin/sh")

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ss-proc-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func isAlive(_ pid: pid_t) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }

    /// Polls `file` until it contains a pid.
    private func readPid(_ file: URL, within seconds: Double = 5) async throws -> pid_t {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if let text = try? String(contentsOf: file, encoding: .utf8),
               let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                return pid
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw POSIXError(.ETIMEDOUT)
    }

    private func waitUntilDead(_ pid: pid_t, within seconds: Double = 3) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if !isAlive(pid) { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return !isAlive(pid)
    }

    @Test func capturesLargeStdoutAndStderrWithoutDeadlock() async throws {
        // 4 MiB on each stream, interleaved, far beyond the 64 KiB pipe buffer.
        let script = """
        i=0; while [ $i -lt 8 ]; do
          head -c 524288 /dev/zero | tr '\\0' o
          head -c 524288 /dev/zero | tr '\\0' e >&2
          i=$((i+1)); done
        """
        let result = try await ProcessRunner.run(executable: sh, arguments: ["-c", script], timeout: .seconds(60))
        #expect(result.exitCode == 0)
        #expect(result.stdout.count == 8 * 524_288)
        #expect(result.stderr.count == 8 * 524_288)
        #expect(result.stdout.allSatisfy { $0 == UInt8(ascii: "o") })
        #expect(result.stderr.allSatisfy { $0 == UInt8(ascii: "e") })
    }

    @Test func reportsExitCodes() async throws {
        let ok = try await ProcessRunner.run(executable: sh, arguments: ["-c", "echo hi"])
        #expect(ok.exitCode == 0 && ok.succeeded && ok.stdoutText == "hi\n" && ok.terminationSignal == nil)

        let failed = try await ProcessRunner.run(executable: sh, arguments: ["-c", "echo bad >&2; exit 7"])
        #expect(failed.exitCode == 7)
        #expect(!failed.succeeded)
        #expect(failed.stderrText == "bad\n")

        let killed = try await ProcessRunner.run(executable: sh, arguments: ["-c", "kill -9 $$"])
        #expect(killed.terminationSignal == SIGKILL)
        #expect(killed.exitCode == 128 + SIGKILL)
        #expect(!killed.wasCancelled && !killed.timedOut)
    }

    @Test func passesArgumentsVerbatimWithCwdAndEnvironment() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let tricky = ["a b", "it's", "$HOME", "-n", "", "Čudna;rm -rf /", "*"]
        let result = try await ProcessRunner.run(
            executable: sh,
            arguments: ["-c", #"pwd -P; printf '%s\n' "$FOO"; for a in "$@"; do printf '[%s]\n' "$a"; done"#, "sh"] + tricky,
            currentDirectory: dir,
            environment: ["FOO": "bar baz", "PATH": "/usr/bin:/bin"]
        )
        let lines = result.stdoutText.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        #expect(lines[0] == realpath(dir.path, nil).map { defer { free($0) }; return String(cString: $0) })
        #expect(lines[1] == "bar baz")
        #expect(Array(lines[2..<(2 + tricky.count)]) == tricky.map { "[\($0)]" })
    }

    @Test func stdinIsEmptyAndNoExtraDescriptorsLeak() async throws {
        let cat = try await ProcessRunner.run(executable: URL(fileURLWithPath: "/bin/cat"), arguments: [], timeout: .seconds(5))
        #expect(cat.exitCode == 0 && cat.stdout.isEmpty && !cat.timedOut)

        // A descriptor the parent opened without O_CLOEXEC must not reach the child: only 0, 1, 2
        // (plus the two ls itself opens to read /dev/fd) may be open there.
        // Placed at 64 or above: with tests running in parallel, a plain open() can get 3 or 4,
        // the numbers ls uses itself, which made this test fail now and then without a leak.
        let opened = open("/dev/null", O_RDONLY)
        let parentFD = fcntl(opened, F_DUPFD, 64)
        close(opened)
        defer { close(parentFD) }
        #expect(parentFD >= 64)
        let fds = try await ProcessRunner.run(executable: URL(fileURLWithPath: "/bin/ls"), arguments: ["/dev/fd"])
        let inChild = Set(fds.stdoutText.split(separator: "\n").compactMap { Int32($0) })
        #expect(!inChild.contains(parentFD))
        #expect(inChild.isSubset(of: [0, 1, 2, 3, 4]), "leaked descriptors: \(inChild.sorted())")
    }

    @Test func missingExecutableThrows() async {
        await #expect(throws: (any Error).self) {
            _ = try await ProcessRunner.run(executable: URL(fileURLWithPath: "/nonexistent/tool"), arguments: [])
        }
        await #expect(throws: (any Error).self) {
            _ = try await ProcessRunner.run(executable: URL(fileURLWithPath: "/bin/echo"), arguments: [],
                                            currentDirectory: URL(fileURLWithPath: "/nonexistent-dir"))
        }
    }

    @Test func cancellationKillsChildAndGrandchild() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let pidFile = dir.appendingPathComponent("pids")
        let sh = self.sh
        let script = "sleep 30 & echo $! > '\(pidFile.path)'; wait"
        let started = Date()
        let task = Task {
            try await ProcessRunner.run(executable: sh, arguments: ["-c", script])
        }
        let grandchild = try await readPid(pidFile)
        #expect(isAlive(grandchild))
        task.cancel()
        let result = try await task.value
        #expect(result.wasCancelled)
        #expect(!result.succeeded)
        #expect(Date().timeIntervalSince(started) < 10)
        #expect(await waitUntilDead(grandchild), "grandchild \(grandchild) survived cancellation")
    }

    @Test func cancellationEscalatesToSIGKILLWhenTermIsIgnored() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let pidFile = dir.appendingPathComponent("pids")
        let sh = self.sh
        // Ignored signals are inherited, so neither sh nor sleep reacts to SIGTERM.
        let script = "trap '' TERM; sleep 30 & echo $! > '\(pidFile.path)'; wait; wait"
        let task = Task { try await ProcessRunner.run(executable: sh, arguments: ["-c", script]) }
        let grandchild = try await readPid(pidFile)
        let cancelledAt = Date()
        task.cancel()
        let result = try await task.value
        let elapsed = Date().timeIntervalSince(cancelledAt)
        #expect(result.wasCancelled)
        #expect(result.terminationSignal == SIGKILL)
        #expect(elapsed >= 1.5 && elapsed < 8, "escalation took \(elapsed) s")
        #expect(await waitUntilDead(grandchild))
    }

    @Test func leftoverBackgroundProcessesAreKilledWhenTheChildExits() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let pidFile = dir.appendingPathComponent("pids")
        // sh exits at once, leaving sleep behind holding stdout open.
        let started = Date()
        let result = try await ProcessRunner.run(
            executable: sh, arguments: ["-c", "sleep 30 & echo $! > '\(pidFile.path)'; echo done"])
        #expect(result.exitCode == 0)
        #expect(result.stdoutText == "done\n")
        #expect(Date().timeIntervalSince(started) < 5)
        let grandchild = try await readPid(pidFile, within: 1)
        #expect(await waitUntilDead(grandchild), "orphan \(grandchild) survived")
    }

    @Test func timeoutTerminatesTheChild() async throws {
        let started = Date()
        let result = try await ProcessRunner.run(executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"],
                                                 timeout: .milliseconds(300))
        #expect(result.timedOut)
        #expect(!result.wasCancelled)
        #expect(!result.succeeded)
        #expect(result.terminationSignal == SIGTERM)
        #expect(Date().timeIntervalSince(started) < 5)
    }

    @Test func alreadyCancelledTaskDoesNotLeaveTheChildRunning() async throws {
        let sh = self.sh
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await ProcessRunner.run(executable: sh, arguments: ["-c", "sleep 30"])
        }
        let started = Date()
        let result = try await task.value
        #expect(result.wasCancelled)
        #expect(Date().timeIntervalSince(started) < 5)
    }
}
