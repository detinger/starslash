import Darwin
import Foundation
import Synchronization

public struct ProcessResult: Sendable {
    /// Exit status; for a child killed by a signal this is 128 + signal number (shell convention).
    public var exitCode: Int32
    public var stdout: Data
    public var stderr: Data
    public var wasCancelled: Bool
    public var timedOut: Bool
    /// The signal that terminated the child, if it did not exit normally.
    public var terminationSignal: Int32?

    public var succeeded: Bool { exitCode == 0 && !wasCancelled && !timedOut }
    public var stderrText: String { String(decoding: stderr, as: UTF8.self) }
    public var stdoutText: String { String(decoding: stdout, as: UTF8.self) }
}

/// Runs an external executable with an argument array (never a shell string), explicit cwd and
/// environment.
///
/// - The child is spawned with `posix_spawn` in its own process group, stdin = /dev/null and no
///   inherited file descriptors except stdout/stderr pipes.
/// - stdout/stderr are drained concurrently, so a chatty child cannot deadlock on a full pipe.
/// - Task cancellation or timeout sends SIGTERM to the whole process group and to every
///   descendant (pandoc → xelatex, sh → sleep), then SIGKILL after a grace period.
/// - When the child exits, anything it left behind in its process group (or that still holds its
///   output pipes) is killed, so no orphans survive an export.
/// - The child stays an unreaped zombie until all of that is done, so its pid — and therefore its
///   process-group id — cannot be recycled while we may still signal it.
public enum ProcessRunner {
    /// Time between SIGTERM and SIGKILL when cancelling or timing out.
    public static let terminationGrace: Duration = .seconds(2)

    public static func run(
        executable: URL,
        arguments: [String],
        currentDirectory: URL? = nil,
        environment: [String: String]? = nil,
        timeout: Duration? = nil
    ) async throws -> ProcessResult {
        let outPipe = try makePipe()
        let errPipe: (read: Int32, write: Int32)
        do { errPipe = try makePipe() } catch {
            close(outPipe.read); close(outPipe.write); throw error
        }

        let pid: pid_t
        do {
            pid = try spawn(executable: executable, arguments: arguments, currentDirectory: currentDirectory,
                            environment: environment ?? ProcessInfo.processInfo.environment,
                            stdout: outPipe.write, stderr: errPipe.write)
        } catch {
            for fd in [outPipe.read, outPipe.write, errPipe.read, errPipe.write] { close(fd) }
            throw error
        }
        close(outPipe.write)
        close(errPipe.write)

        let child = Child(pid: pid)
        let stdoutReader = PipeReader(fd: outPipe.read)
        let stderrReader = PipeReader(fd: errPipe.read)

        let timeoutTask: Task<Void, Never>? = timeout.map { limit in
            Task.detached {
                try? await Task.sleep(for: limit)
                guard !Task.isCancelled else { return }
                child.timedOut.withLock { $0 = true }
                child.terminate()
            }
        }

        let status: Int32 = await withTaskCancellationHandler {
            await child.waitForExit()
        } onCancel: {
            child.cancelled.withLock { $0 = true }
            child.terminate()
        }
        timeoutTask?.cancel()

        // The leader has exited (still a zombie). Give well-behaved output a moment to drain, then
        // kill whatever is left in the group and stop reading even if an escaped process holds a pipe.
        _ = await waitForEOF([stdoutReader, stderrReader], within: .milliseconds(500))
        child.killLeftovers()
        let drained = await waitForEOF([stdoutReader, stderrReader], within: .seconds(1))
        if !drained { stdoutReader.stop(); stderrReader.stop() }
        _ = await waitForEOF([stdoutReader, stderrReader], within: .seconds(1))
        child.reap()

        let signalled = (status & 0x7f) != 0 && (status & 0x7f) != 0x7f
        let signal = signalled ? status & 0x7f : nil
        let exitCode = signal.map { 128 + $0 } ?? ((status >> 8) & 0xff)
        return ProcessResult(
            exitCode: exitCode,
            stdout: stdoutReader.data,
            stderr: stderrReader.data,
            wasCancelled: child.cancelled.withLock { $0 },
            timedOut: child.timedOut.withLock { $0 },
            terminationSignal: signal
        )
    }

    // MARK: - Spawning

    /// Starts a process that outlives this one (an update's swap after the app quits): its own
    /// session, standard input and output on /dev/null, nothing waited for. Still an argument
    /// array, never a command line.
    public static func startDetached(executable: URL, arguments: [String]) throws {
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        var noSignals = sigset_t()
        sigemptyset(&noSignals)
        posix_spawnattr_setsigmask(&attributes, &noSignals)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGMASK))

        let argv = ([executable.path] + arguments).map { strdup($0) }
        let envp: [UnsafeMutablePointer<CChar>?] = [strdup("PATH=/usr/bin:/bin:/usr/sbin:/sbin")]
        defer { (argv + envp).forEach { free($0) } }
        var cArgv = argv + [nil]
        var cEnvp = envp + [nil]
        var pid: pid_t = 0
        let rc = posix_spawn(&pid, executable.path, &actions, &attributes, &cArgv, &cEnvp)
        guard rc == 0 else { throw POSIXError(POSIXErrorCode(rawValue: rc) ?? .EIO) }
    }

    private static func makePipe() throws -> (read: Int32, write: Int32) {
        var fds: [Int32] = [-1, -1]
        guard pipe(&fds) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return (fds[0], fds[1])
    }

    private static func spawn(
        executable: URL, arguments: [String], currentDirectory: URL?, environment: [String: String],
        stdout: Int32, stderr: Int32
    ) throws -> pid_t {
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, stdout, 1)
        posix_spawn_file_actions_adddup2(&actions, stderr, 2)
        if let currentDirectory {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: currentDirectory.path, isDirectory: &isDir), isDir.boolValue else {
                throw POSIXError(.ENOENT)
            }
            posix_spawn_file_actions_addchdir_np(&actions, currentDirectory.path)
        }

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // Own process group (pgid = child pid); close every fd not named above; default signal
        // dispositions and an empty mask, whatever the parent has.
        let flags = POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK
        posix_spawnattr_setflags(&attributes, Int16(flags))
        posix_spawnattr_setpgroup(&attributes, 0)
        var allSignals = sigset_t(), noSignals = sigset_t()
        sigfillset(&allSignals)
        sigdelset(&allSignals, SIGKILL)
        sigdelset(&allSignals, SIGSTOP)
        sigemptyset(&noSignals)
        posix_spawnattr_setsigdefault(&attributes, &allSignals)
        posix_spawnattr_setsigmask(&attributes, &noSignals)

        let argv = ([executable.path] + arguments).map { strdup($0) }
        let envp = environment.map { strdup("\($0.key)=\($0.value)") }
        defer { (argv + envp).forEach { free($0) } }
        var cArgv = argv + [nil]
        var cEnvp = envp + [nil]

        var pid: pid_t = 0
        let rc = posix_spawn(&pid, executable.path, &actions, &attributes, &cArgv, &cEnvp)
        guard rc == 0 else { throw POSIXError(POSIXErrorCode(rawValue: rc) ?? .EIO) }
        return pid
    }

    // MARK: - Child bookkeeping

    private final class Child: Sendable {
        let pid: pid_t
        let cancelled = Mutex(false)
        let timedOut = Mutex(false)
        /// true once the zombie has been reaped; after that neither pid nor pgid may be signalled.
        private let reaped = Mutex(false)

        init(pid: pid_t) { self.pid = pid }

        /// Waits (on a dedicated thread) until the child exits, without reaping it.
        func waitForExit() async -> Int32 {
            let pid = self.pid
            return await withCheckedContinuation { continuation in
                Thread.detachNewThread {
                    var info = siginfo_t()
                    while waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT) == -1 {
                        if errno != EINTR { break }
                    }
                    // Rebuild a wait(2)-style status from siginfo.
                    let status: Int32 = switch info.si_code {
                    case CLD_EXITED: (info.si_status & 0xff) << 8
                    case CLD_KILLED, CLD_DUMPED: info.si_status & 0x7f
                    default: (info.si_status & 0xff) << 8
                    }
                    continuation.resume(returning: status)
                }
            }
        }

        /// SIGTERM the group and all descendants now, SIGKILL after the grace period.
        func terminate() {
            signalTree(SIGTERM)
            Task.detached { [self] in
                try? await Task.sleep(for: ProcessRunner.terminationGrace)
                signalTree(SIGKILL)
            }
        }

        /// After the leader exited: kill anything still in its group or descended from it.
        func killLeftovers() {
            reaped.withLock { done in
                guard !done else { return }
                if kill(-pid, 0) == 0 { kill(-pid, SIGKILL) }
                for child in ProcessRunner.descendants(of: pid) { kill(child, SIGKILL) }
            }
        }

        func signalTree(_ signal: Int32) {
            reaped.withLock { done in
                guard !done else { return }
                let tree = ProcessRunner.descendants(of: pid)
                kill(-pid, signal)
                kill(pid, signal)
                for child in tree { kill(child, signal) }
            }
        }

        func reap() {
            reaped.withLock { done in
                guard !done else { return }
                var status: Int32 = 0
                while waitpid(pid, &status, 0) == -1 && errno == EINTR {}
                done = true
            }
        }
    }

    /// Reads one pipe to EOF on a dedicated thread; `stop()` abandons it (e.g. an escaped process
    /// keeps the write end open).
    private final class PipeReader: Sendable {
        private let buffer = Mutex(Data())
        private let finished = Mutex(false)
        private let stopRequested = Mutex(false)

        init(fd: Int32) {
            Thread.detachNewThread { [self] in
                var chunk = [UInt8](repeating: 0, count: 64 * 1024)
                var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                loop: while !stopRequested.withLock({ $0 }) {
                    let ready = poll(&pfd, 1, 100)
                    if ready < 0 { if errno == EINTR { continue } else { break } }
                    if ready == 0 { continue }
                    let n = chunk.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
                    switch n {
                    case 0: break loop
                    case ..<0: if errno == EINTR || errno == EAGAIN { continue } else { break loop }
                    default: buffer.withLock { $0.append(contentsOf: chunk[0..<n]) }
                    }
                }
                close(fd)
                finished.withLock { $0 = true }
            }
        }

        var isFinished: Bool { finished.withLock { $0 } }
        var data: Data { buffer.withLock { $0 } }
        func stop() { stopRequested.withLock { $0 = true } }
    }

    private static func waitForEOF(_ readers: [PipeReader], within limit: Duration) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + limit
        while !readers.allSatisfy(\.isFinished) {
            if clock.now >= deadline { return false }
            await pause(milliseconds: 5)
        }
        return true
    }

    /// A sleep that ignores task cancellation: cleanup after a cancelled run must still wait.
    private static func pause(milliseconds: Int) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(milliseconds)) {
                continuation.resume()
            }
        }
    }

    static func descendants(of pid: pid_t) -> [pid_t] {
        var buffer = [pid_t](repeating: 0, count: 512)
        let bytes = proc_listchildpids(pid, &buffer, Int32(buffer.count * MemoryLayout<pid_t>.size))
        guard bytes > 0 else { return [] }
        // proc_listchildpids returns a count of pids on current macOS (bytes on some older ones).
        let count = min(Int(bytes), buffer.count)
        let children = Array(buffer.prefix(count)).filter { $0 > 0 }
        return children.flatMap { descendants(of: $0) + [$0] }
    }
}
