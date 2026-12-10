#if DEBUG
import AppKit
import Darwin
import StarSlashCore

/// Debug builds only: `STARSLASH_BENCH=/path/out.json` measures what WORKTREE-SPEC §13 asks for,
/// "warm switching latency and background CPU/memory with at least five worktrees and ten
/// terminals". Every worktree of the launch folder's repository gets a workspace with a document
/// and two shells; then the workspaces are switched in turn (each switch timed through the
/// window's layout and drawing), and the app is left idle for 10 s while its CPU time and memory
/// are read. The result is written as JSON and the app quits.
@MainActor
enum DebugBenchmark {
    static func scheduleIfRequested() {
        guard let output = ProcessInfo.processInfo.environment["STARSLASH_BENCH"], !output.isEmpty else { return }
        Task { @MainActor in
            let model = WorkspaceModel.shared
            try? await Task.sleep(for: .seconds(2))
            model.refreshWorktrees()
            for _ in 0..<20 where model.shownRepositoryWorktrees.count < 2 { try? await Task.sleep(for: .milliseconds(250)) }
            let worktrees = model.shownRepositoryWorktrees.filter { !$0.isBare && !$0.isPrunable }
            for worktree in worktrees {
                model.openWorktree(worktree.url.path)
                let readme = worktree.url.appendingPathComponent("README.md")
                if FileManager.default.fileExists(atPath: readme.path) { model.openDocument(readme) }
                model.openTerminal(.shell, at: worktree.url)
                model.openTerminal(.shell, at: worktree.url)
                try? await Task.sleep(for: .milliseconds(600))
            }
            model.showBottomPanel = true
            model.bottomPanelTab = .terminal
            try? await Task.sleep(for: .seconds(5))

            let ids = model.workspaceState.workspaces.map(\.id)
            let window = NSApp.windows.first { $0.isVisible && $0.sheetParent == nil && $0.contentView != nil }
            var switches: [Double] = []
            for round in 0..<25 {
                let target = ids[(round + 1) % ids.count]
                let started = ContinuousClock.now
                model.switchWorkspace(to: target)
                window?.contentView?.layoutSubtreeIfNeeded()
                window?.displayIfNeeded()
                switches.append(milliseconds(started.duration(to: .now)))
                try? await Task.sleep(for: .milliseconds(300))
            }

            let cpuBefore = cpuSeconds(), wallBefore = ContinuousClock.now
            try? await Task.sleep(for: .seconds(10))
            let idleCPU = (cpuSeconds() - cpuBefore) / seconds(wallBefore.duration(to: .now)) * 100

            let sorted = switches.sorted()
            let result: [String: Any] = [
                "worktrees": worktrees.count,
                "workspaces": ids.count,
                "terminals": model.terminals.sessions.count,
                "switchMillisecondsMedian": sorted[sorted.count / 2],
                "switchMillisecondsP90": sorted[Int(Double(sorted.count - 1) * 0.9)],
                "switchMillisecondsMax": sorted.last ?? 0,
                "switchMilliseconds": switches,
                "idleCPUPercent": idleCPU,
                "memoryMegabytes": Double(footprint()) / 1_048_576,
            ]
            if let data = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: URL(fileURLWithPath: output))
            }
            NSApp.terminate(nil)
        }
    }

    private static func milliseconds(_ duration: Duration) -> Double { seconds(duration) * 1000 }

    private static func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }

    /// User and system CPU time of this process, every thread (Ghostty's renderers included).
    private static func cpuSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func value(_ time: timeval) -> Double { Double(time.tv_sec) + Double(time.tv_usec) / 1e6 }
        return value(usage.ru_utime) + value(usage.ru_stime)
    }

    /// The memory Activity Monitor shows ("phys_footprint").
    private static func footprint() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : 0
    }
}
#endif
