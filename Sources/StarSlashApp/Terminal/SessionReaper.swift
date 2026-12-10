import Darwin
import Foundation

/// Host-side backstop for terminal teardown.
///
/// Measured in this spike: freeing a Ghostty `.exec` surface hangs up the
/// shell, but a *background job* (`sleep 201 &`) in its own process group can
/// survive, reparented to launchd. Ghostty signals the process group of the
/// child it spawned (`/usr/bin/login`), and zsh does not always re-HUP its
/// jobs when the PTY is torn down underneath it. So before freeing the surface
/// the host snapshots every process attached to the surface's tty and, after
/// the free, SIGHUPs then SIGKILLs any of those that are still alive. A
/// process that `setsid`/`nohup`-detached itself on purpose is out of scope,
/// exactly as in Terminal.app or Ghostty.app.
/// Ported from Spikes/GhosttyTerminal (docs/decisions/0005-terminal.md, finding 1).
enum SessionReaper {
    struct Member: Sendable, CustomStringConvertible {
        let pid: pid_t
        let pgid: pid_t
        let uid: uid_t
        let startSec: Int
        let startUsec: Int32
        let name: String
        var description: String { "\(pid)(\(name),pgid \(pgid))" }
    }

    /// All processes whose controlling terminal is `ttyPath` (e.g. /dev/ttys004).
    static func members(ofTTY ttyPath: String?) -> [Member] {
        guard let ttyPath else { return [] }
        var st = stat()
        guard stat(ttyPath, &st) == 0 else { return [] }
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_TTY, Int32(bitPattern: UInt32(st.st_rdev))]
        var size = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &size, nil, 0) == 0, size > 0 else { return [] }
        let count = size / MemoryLayout<kinfo_proc>.stride + 8
        var procs = [kinfo_proc](repeating: kinfo_proc(), count: count)
        size = count * MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, UInt32(mib.count), &procs, &size, nil, 0) == 0 else { return [] }
        let n = size / MemoryLayout<kinfo_proc>.stride
        return procs.prefix(n).map { kp in
            var comm = kp.kp_proc.p_comm
            let name = withUnsafeBytes(of: &comm) { raw in
                String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
            }
            return Member(
                pid: kp.kp_proc.p_pid,
                pgid: kp.kp_eproc.e_pgid,
                uid: kp.kp_eproc.e_ucred.cr_uid,
                startSec: kp.kp_proc.p_un.__p_starttime.tv_sec,
                startUsec: kp.kp_proc.p_un.__p_starttime.tv_usec,
                name: name,
            )
        }.filter { $0.pid != getpid() }
    }

    /// True if `m.pid` still names the same process (guards against PID reuse).
    static func stillSame(_ m: Member) -> Bool {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, m.pid]
        var kp = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, UInt32(mib.count), &kp, &size, nil, 0) == 0, size > 0 else { return false }
        let t = kp.kp_proc.p_un.__p_starttime
        return t.tv_sec == m.startSec && t.tv_usec == m.startUsec
    }

    /// SIGHUP survivors after `graceMs`, SIGKILL after `killMs` more. Only
    /// processes owned by the current user are signalled (setuid login is
    /// root-owned; it exits by itself when the PTY master closes).
    static func reap(_ members: [Member], graceMs: Int = 300, killMs: Int = 1500, log: (@Sendable (String) -> Void)? = nil) {
        let me = getuid()
        let targets = members.filter { $0.uid == me }
        guard !targets.isEmpty else { return }
        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(graceMs)) {
            let alive = targets.filter(stillSame)
            if !alive.isEmpty { log?("reaper: SIGHUP \(alive)") }
            for m in alive { kill(m.pid, SIGHUP); kill(m.pid, SIGCONT) }
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(killMs)) {
                let stubborn = alive.filter(stillSame)
                if !stubborn.isEmpty { log?("reaper: SIGKILL \(stubborn)") }
                for m in stubborn { kill(m.pid, SIGKILL) }
            }
        }
    }
}
