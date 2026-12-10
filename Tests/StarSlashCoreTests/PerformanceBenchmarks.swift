import Foundation
import Testing
@testable import StarSlashCore

/// Timings for PLAN.md §8 item 3 (docs/P0-STATUS.md). Off by default; run with
///
///     Scripts/generate-large-fixtures.sh
///     STARSLASH_BENCH=1 swift test -c release -Xswiftc -enable-testing --filter PerformanceBenchmarks
///
/// Each benchmark prints `BENCH <name>: n=… p50=… p95=… max=…` (milliseconds). They measure the
/// core work only: the preview's Markdown → HTML step (which runs off the main actor after the
/// 150 ms debounce), and the per-key-press block scan. WebKit's update and the editor's
/// highlighting are not included.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["STARSLASH_BENCH"] == "1"), .serialized)
struct PerformanceBenchmarks {
    static let generated = TestEnvironment.fixturesDirectory.appendingPathComponent("generated", isDirectory: true)

    private func fixture(_ name: String) throws -> String {
        let url = Self.generated.appendingPathComponent(name)
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            Issue.record("Missing \(name): run Scripts/generate-large-fixtures.sh first")
            throw CancellationError()
        }
        return text
    }

    /// Runs `body` `samples` times after one warm-up and prints the distribution.
    private func measure(_ name: String, samples: Int, _ body: () -> Void) -> (p50: Double, p95: Double) {
        body()
        var times: [Double] = []
        let clock = ContinuousClock()
        for _ in 0..<samples {
            let elapsed = clock.measure(body)
            times.append(Double(elapsed.components.attoseconds) / 1e15 + Double(elapsed.components.seconds) * 1000)
        }
        times.sort()
        func percentile(_ p: Double) -> Double { times[min(times.count - 1, Int((Double(times.count) * p).rounded(.up)) - 1)] }
        let result = (percentile(0.5), percentile(0.95))
        print(String(format: "BENCH %@: n=%d p50=%.1f ms p95=%.1f ms max=%.1f ms", name, samples, result.0, result.1, times.last ?? 0))
        return result
    }

    @Test func previewRender100KB() throws {
        let text = try fixture("large-100k.md")
        _ = measure("render large-100k.md (\(text.utf8.count / 1000) KB)", samples: 30) {
            _ = MarkdownPreviewRenderer.render(text)
        }
    }

    @Test func previewRender1MB() throws {
        let text = try fixture("large-1m.md")
        _ = measure("render large-1m.md (\(text.utf8.count / 1000) KB)", samples: 20) {
            _ = MarkdownPreviewRenderer.render(text)
        }
    }

    /// Runs on every key press in the editor (highlighter regions; list editing reuses them).
    @Test func blockScan1MB() throws {
        let text = try fixture("large-1m.md") as NSString
        _ = measure("block scan large-1m.md (code fences, front matter)", samples: 30) {
            _ = MarkdownBlockScanner.regions(in: text)
        }
    }
}
