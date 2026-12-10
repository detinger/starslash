import Darwin
import Foundation

/// One row of `ps` output. The spike inspects the process tree externally,
/// the same way a user would with `ps`/`pgrep`, so it does not depend on any
/// wrapper API for evidence about the shell.
struct ProcessRow: CustomStringConvertible, Sendable {
    let pid: pid_t
    let ppid: pid_t
    let pgid: pid_t
    let tpgid: pid_t
    let tty: String
    let stat: String
    let command: String

    var description: String {
        "pid=\(pid) ppid=\(ppid) pgid=\(pgid) tpgid=\(tpgid) tty=\(tty) stat=\(stat) cmd=\(command)"
    }

    /// Basename of argv[0] without a leading login dash: "-zsh" -> "zsh".
    var executableName: String {
        let first = command.split(separator: " ").first.map(String.init) ?? command
        let base = (first as NSString).lastPathComponent
        return base.hasPrefix("-") ? String(base.dropFirst()) : base
    }
}

enum ProcessProbe {
    static func run(_ launchPath: String, _ args: [String]) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: launchPath)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    static func all() -> [ProcessRow] {
        let out = run("/bin/ps", ["-A", "-ww", "-o", "pid=,ppid=,pgid=,tpgid=,tty=,stat=,args="])
        return out.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: " ", maxSplits: 6, omittingEmptySubsequences: true)
            guard parts.count >= 7,
                  let pid = pid_t(parts[0]), let ppid = pid_t(parts[1]),
                  let pgid = pid_t(parts[2]), let tpgid = pid_t(parts[3])
            else { return nil }
            return ProcessRow(
                pid: pid, ppid: ppid, pgid: pgid, tpgid: tpgid,
                tty: String(parts[4]), stat: String(parts[5]),
                command: String(parts[6]).trimmingCharacters(in: .whitespaces),
            )
        }
    }

    /// Every transitive descendant of `root` (excluding the ps we spawn).
    static func descendants(of root: pid_t = getpid()) -> [ProcessRow] {
        let rows = all()
        var result: [ProcessRow] = []
        var frontier: Set<pid_t> = [root]
        while !frontier.isEmpty {
            let next = rows.filter { frontier.contains($0.ppid) && !$0.command.hasPrefix("/bin/ps ") }
            result.append(contentsOf: next)
            frontier = Set(next.map(\.pid))
        }
        return result
    }

    static func isAlive(_ pid: pid_t) -> Bool {
        // kill(pid, 0) == 0, or EPERM (exists but owned by another user, e.g. setuid login).
        if kill(pid, 0) == 0 { return true }
        return errno == EPERM
    }

    /// Rows of processes whose environment carries `tag` (works for our own
    /// uid only; `ps -E` cannot read root-owned processes like /usr/bin/login).
    static func taggedProcesses(_ tag: String) -> [ProcessRow] {
        let out = run("/bin/ps", ["-A", "-E", "-ww", "-o", "pid=,args="])
        let pids = Set(out.split(separator: "\n").compactMap { line -> pid_t? in
            guard line.contains(tag) else { return nil }
            return pid_t(line.split(separator: " ", maxSplits: 1).first ?? "")
        })
        return all().filter { pids.contains($0.pid) && !$0.command.hasPrefix("/bin/ps ") }
    }
}
