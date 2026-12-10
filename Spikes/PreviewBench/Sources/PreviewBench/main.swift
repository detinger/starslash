// PreviewBench: measures the preview pipeline on the fixture corpus (PLAN.md §8 item 3, §10).
//
//   1. MarkdownPreviewRenderer.render (StarSlashCore, the exact function the app runs off the main
//      actor) on Fixtures/standard.md and the generated 100 KB / 1 MB fixtures.
//   2. The bundled preview page (Resources/Preview/preview.html + preview.js + KaTeX + Mermaid) in a
//      WKWebView, driven the way PreviewController drives it (`StarSlashPreview.update(html)`):
//        cold  = fresh page (empty KaTeX/Mermaid caches) → render → update → layout, then until
//                every Mermaid diagram is drawn;
//        edit  = one character typed into the middle of an already-shown document → render →
//                update → layout (steady state, caches warm). The app adds its 150 ms debounce.
//   3. Memory: this process's footprint and the WebKit processes' RSS after each fixture.
//
// The web view lives in a borderless window placed far off-screen (never visible) with
// `inactiveSchedulingPolicy = .none`. KNOWN LIMITATION: WebKit still reports the page as hidden
// (`document.visibilityState == "hidden"`) and throttles its timers, which slows Mermaid down
// several-fold and makes its timings vary from run to run. Diagram timings from this bench are
// therefore NOT valid for the app's visible preview; text render/update timings are unaffected
// (no timers involved). Switching WebKit's occlusion detection off (private
// `_windowOcclusionDetectionEnabled`) made the run hang; not resolved yet.
// "Layout" means a forced synchronous layout (`document.body.offsetHeight`); painting is not included.
//
// Usage: swift run -c release --package-path Spikes/PreviewBench PreviewBench [--samples N] [--cold N]
// Needs Fixtures/generated/ (Scripts/generate-large-fixtures.sh).

import AppKit
import Foundation
import StarSlashCore
import UniformTypeIdentifiers
import WebKit

// MARK: - Setup

let repo = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent() // PreviewBench
    .deletingLastPathComponent() // Sources
    .deletingLastPathComponent() // PreviewBench package
    .deletingLastPathComponent() // Spikes
    .deletingLastPathComponent() // repo

func intArgument(_ name: String, default value: Int) -> Int {
    let args = CommandLine.arguments
    guard let i = args.firstIndex(of: name), i + 1 < args.count, let n = Int(args[i + 1]), n > 0 else { return value }
    return n
}

let editSamples = intArgument("--samples", default: 30)
let coldSamples = intArgument("--cold", default: 5)
let diagramTimeout = intArgument("--diagram-timeout", default: 300)
/// `--only large-100k.md`: measure just that fixture.
let onlyFixture: String? = CommandLine.arguments.firstIndex(of: "--only").flatMap {
    $0 + 1 < CommandLine.arguments.count ? CommandLine.arguments[$0 + 1] : nil
}
/// `--same-diagrams` keeps the generated fixtures' repeated, identical diagrams. By default each
/// diagram gets a distinct `%% diagram N` comment line, as in a real document, so no Mermaid
/// cache can reuse an earlier drawing.
let distinctDiagrams = !CommandLine.arguments.contains("--same-diagrams")

func withDistinctDiagrams(_ text: String) -> String {
    let parts = text.components(separatedBy: "```mermaid\n")
    guard parts.count > 1 else { return text }
    var out = parts[0]
    for (index, part) in parts.dropFirst().enumerated() {
        out += "```mermaid\n%% diagram \(index + 1)\n" + part
    }
    return out
}

struct Fixture {
    var name: String
    var url: URL
}

let allFixtures = [
    Fixture(name: "standard.md", url: repo.appendingPathComponent("Fixtures/standard.md")),
    Fixture(name: "large-100k.md", url: repo.appendingPathComponent("Fixtures/generated/large-100k.md")),
    Fixture(name: "large-1m.md", url: repo.appendingPathComponent("Fixtures/generated/large-1m.md")),
]
let fixtures = allFixtures.filter { onlyFixture == nil || $0.name == onlyFixture }

// MARK: - Measurement helpers

func nowNanos() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
func millis(since start: UInt64) -> Double { Double(nowNanos() - start) / 1_000_000 }

struct Summary {
    var samples: [Double]
    func percentile(_ p: Double) -> Double {
        let sorted = samples.sorted()
        guard !sorted.isEmpty else { return .nan }
        return sorted[Int((p * Double(sorted.count - 1)).rounded())]
    }
    var p50: Double { percentile(0.5) }
    var p95: Double { percentile(0.95) }
    var max: Double { samples.max() ?? .nan }
    var cells: String { "\(f(p50)) | \(f(p95)) | \(f(max))" }
}

func f(_ value: Double) -> String { String(format: value >= 100 ? "%.0f" : "%.1f", value) }

func footprintMB() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : .nan
}

func run(_ tool: String, _ arguments: [String]) -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: tool)
    process.arguments = arguments
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    do { try process.run() } catch { return "" }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return String(decoding: data, as: UTF8.self)
}

func webKitPIDs(_ kind: String) -> Set<Int32> {
    Set(run("/usr/bin/pgrep", ["-f", "com.apple.WebKit.\(kind)"]).split(separator: "\n").compactMap { Int32($0) })
}

func rssMB(_ pids: Set<Int32>) -> Double {
    guard !pids.isEmpty else { return 0 }
    let out = run("/bin/ps", ["-o", "rss=", "-p", pids.map(String.init).joined(separator: ",")])
    return Double(out.split(separator: "\n").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }.reduce(0, +)) / 1024
}

// MARK: - Preview page host

/// Serves starslash://asset/… from Resources/Preview and starslash://doc/… from Fixtures/.
/// A bench-only stand-in for the app's PreviewSchemeHandler (same URL layout, no policy checks).
@MainActor
final class BenchSchemeHandler: NSObject, WKURLSchemeHandler {
    let assetRoot = repo.appendingPathComponent("Resources/Preview")
    let docRoot = repo.appendingPathComponent("Fixtures").path

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url else { return task.didFailWithError(URLError(.badURL)) }
        let path = url.path(percentEncoded: false)
        var file: URL?
        if url.host() == "asset" {
            file = assetRoot.appendingPathComponent(String(path.drop(while: { $0 == "/" })))
        } else if url.host() == "doc", path.hasPrefix(docRoot + "/") {
            file = URL(fileURLWithPath: path)
        }
        guard let file, let data = try? Data(contentsOf: file) else {
            return task.didFailWithError(URLError(.fileDoesNotExist))
        }
        let mime = UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": mime, "Content-Length": "\(data.count)"])!
        task.didReceive(response)
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
}

@MainActor
final class PageLoader: NSObject, WKNavigationDelegate {
    private var continuation: CheckedContinuation<Void, Never>?

    func load(_ webView: WKWebView, html: String, baseURL: URL) async {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            webView.loadHTMLString(html, baseURL: baseURL)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        continuation?.resume()
        continuation = nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        print("navigation failed: \(error)")
        continuation?.resume()
        continuation = nil
    }
}

@MainActor
final class PreviewHost {
    let webView: WKWebView
    let window: NSWindow
    let handler = BenchSchemeHandler()
    let loader = PageLoader()
    let page: String
    let baseURL: URL

    init() throws {
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(handler, forURLScheme: Branding.previewURLScheme)
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.inactiveSchedulingPolicy = .none
        let frame = NSRect(x: 0, y: 0, width: 900, height: 1100)
        webView = WKWebView(frame: frame, configuration: configuration)
        webView.navigationDelegate = loader
        window = NSWindow(contentRect: frame.offsetBy(dx: -30_000, dy: -30_000), styleMask: .borderless,
                          backing: .buffered, defer: false)
        window.contentView = webView
        window.orderFrontRegardless()

        // Same substitutions as PreviewResources.page(userStyle: nil) in the app.
        page = try String(contentsOf: repo.appendingPathComponent("Resources/Preview/preview.html"), encoding: .utf8)
            .replacingOccurrences(of: "{{HTML_CLASS}}", with: "theme-obsidianite")
            .replacingOccurrences(of: "{{COLOR_SCHEME}}", with: "dark")
            .replacingOccurrences(of: "{{USER_STYLE}}", with: "")
        baseURL = URL(string: "\(Branding.previewURLScheme)://doc\(repo.path)/Fixtures/generated/")!
    }

    func freshPage() async throws {
        await loader.load(webView, html: page, baseURL: baseURL)
        _ = try await webView.callAsyncJavaScript(
            "return StarSlashPreview.configure(config);", arguments: ["config": ["userStyle": false]],
            in: nil, contentWorld: .page)
    }

    /// Returns the in-page time (update + forced layout) in ms.
    func apply(_ html: String) async throws -> Double {
        let result = try await webView.callAsyncJavaScript("""
            const t0 = performance.now();
            StarSlashPreview.update(html);
            void document.body.offsetHeight;
            return performance.now() - t0;
            """, arguments: ["html": html], in: nil, contentWorld: .page)
        return (result as? NSNumber)?.doubleValue ?? .nan
    }

    struct Diagrams { var total: Int; var errors: Int; var mathErrors: Int; var math: Int; var timedOut: Bool; var firstError = "" }

    /// Waits until every Mermaid block is drawn (or failed), up to --diagram-timeout seconds.
    func waitForDiagrams() async throws -> Diagrams {
        let result = try await webView.callAsyncJavaScript("""
            const pending = () => document.querySelectorAll('pre.mermaid:not([data-processed="true"]):not(.mermaid-error)').length;
            const t0 = performance.now();
            let timedOut = false;
            while (pending() > 0) {
              if (performance.now() - t0 > limit) { timedOut = true; break; }
              await new Promise((r) => setTimeout(r, 5));
            }
            return {
              total: document.querySelectorAll('pre.mermaid').length,
              errors: document.querySelectorAll('pre.mermaid.mermaid-error').length,
              math: document.querySelectorAll('span.math').length,
              mathErrors: document.querySelectorAll('.math-error').length,
              firstError: (document.querySelector('pre.mermaid.mermaid-error .starslash-diagram-error > pre:not(.starslash-diagram-source)') || {}).textContent || '',
              timedOut,
            };
            """, arguments: ["limit": diagramTimeout * 1000], in: nil, contentWorld: .page) as? [String: Any] ?? [:]
        func int(_ key: String) -> Int { (result[key] as? NSNumber)?.intValue ?? -1 }
        return Diagrams(total: int("total"), errors: int("errors"), mathErrors: int("mathErrors"),
                        math: int("math"), timedOut: (result["timedOut"] as? NSNumber)?.boolValue ?? true,
                        firstError: result["firstError"] as? String ?? "")
    }

    var webContentPID: Int32? { (webView.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value }
}

/// The fixture with `count` characters typed before the middle "This is the **standard fixture**"
/// paragraph (a plain paragraph in every part, so each edit changes text but no math or diagram).
func edited(_ text: String, typed count: Int) -> String {
    var anchors: [String.Index] = []
    var search = text.startIndex..<text.endIndex
    while let range = text.range(of: "This is the **standard fixture**", range: search) {
        anchors.append(range.lowerBound)
        search = range.upperBound..<text.endIndex
    }
    guard !anchors.isEmpty else { return text + String(repeating: "x", count: count) }
    let at = anchors[anchors.count / 2]
    return String(text[..<at]) + String(repeating: "x", count: count) + " " + String(text[at...])
}

// MARK: - Main

@MainActor
func main() async throws {
    var texts: [(Fixture, String)] = []
    for fixture in fixtures {
        guard let raw = try? String(contentsOf: fixture.url, encoding: .utf8) else {
            print("Missing \(fixture.url.path). Run Scripts/generate-large-fixtures.sh first.")
            exit(2)
        }
        texts.append((fixture, distinctDiagrams ? withDistinctDiagrams(raw) : raw))
    }

    let host = ProcessInfo.processInfo
    print("# PreviewBench results")
    print("")
    print("- Date: \(ISO8601DateFormatter().string(from: Date()))")
    print("- Host: \(run("/usr/sbin/sysctl", ["-n", "hw.model"]).trimmingCharacters(in: .whitespacesAndNewlines)), "
        + "\(host.activeProcessorCount) cores, \(host.physicalMemory / 1_073_741_824) GB, macOS \(host.operatingSystemVersionString)")
    #if DEBUG
    print("- Build: **DEBUG** (numbers not representative; use -c release)")
    #else
    print("- Build: release")
    #endif
    print("- Samples: render and edit \(editSamples) each (after 3 warm-up runs), cold \(coldSamples)")
    print("- Diagrams: \(distinctDiagrams ? "made distinct (`%% diagram N` line), so none is drawn from a cache" : "as in the fixtures (identical repeats)"); wait limit \(diagramTimeout) s")
    print("")

    // 1. Renderer alone.
    print("## 1. MarkdownPreviewRenderer.render (ms)")
    print("")
    print("| Fixture | Size | Lines | HTML | p50 | p95 | max |")
    print("|---|---:|---:|---:|---:|---:|---:|")
    for (fixture, text) in texts {
        for _ in 0..<3 { _ = MarkdownPreviewRenderer.render(text) }
        var samples: [Double] = []
        var htmlBytes = 0
        for _ in 0..<editSamples {
            let start = nowNanos()
            let rendered = MarkdownPreviewRenderer.render(text)
            samples.append(millis(since: start))
            htmlBytes = rendered.html.utf8.count
        }
        let lines = text.reduce(into: 0) { if $1 == "\n" { $0 += 1 } }
        print("| \(fixture.name) | \(text.utf8.count / 1024) KB | \(lines) | \(htmlBytes / 1024) KB | \(Summary(samples: samples).cells) |")
    }
    print("")

    // 2 + 3. Preview page.
    let baseline = (gpu: webKitPIDs("GPU"), network: webKitPIDs("Networking"))
    let preview = try PreviewHost()
    try await preview.freshPage()

    // --probe: what one Mermaid render costs inside each fixture, by page state.
    if CommandLine.arguments.contains("--probe") {
        print("## Probe: one mermaid.render inside the shown document (ms, 3 runs each)")
        print("")
        for (fixture, text) in texts {
            try await preview.freshPage()
            _ = try await preview.apply(MarkdownPreviewRenderer.render(text).html)
            _ = try await preview.waitForDiagrams()
            let result = try await preview.webView.callAsyncJavaScript("""
                const src = document.querySelector('pre.mermaid').dataset.source;
                const blocks = Array.from(document.body.children).filter((e) => e.id !== 'starslash-mermaid-stage');
                let stage = document.getElementById('starslash-mermaid-stage');
                if (!stage) { stage = document.createElement('div'); stage.id = 'starslash-mermaid-stage'; document.body.appendChild(stage); }
                let n = 0;
                async function time(label) {
                  const t = [];
                  for (let i = 0; i < 3; i++) {
                    const t0 = performance.now();
                    await mermaid.render('probe' + (++n), src + '\\n%% probe ' + n, stage);
                    t.push(Math.round(performance.now() - t0));
                    stage.replaceChildren();
                  }
                  return label + ': ' + t.join(', ');
                }
                const out = [];
                const count = () => document.getElementsByTagName('*').length + ' el, head ' + document.head.children.length + ', body ' + document.body.children.length + ', style ' + document.getElementsByTagName('style').length;
                out.push('visibility ' + document.visibilityState + ', hidden ' + document.hidden + ', hasFocus ' + document.hasFocus());
                out.push('before: ' + count());
                for (let r = 0; r < 6; r++) {
                  const t0 = performance.now();
                  await mermaid.render('probe' + (++n), src + '\\n%% probe ' + n, stage);
                  const ms = Math.round(performance.now() - t0);
                  stage.replaceChildren();
                  out.push(ms + ' ms → ' + count());
                }
                return out.join(' | ');
                """, arguments: [:], in: nil, contentWorld: .page)
            print("- \(fixture.name): \(result as? String ?? "?")")
        }
        exit(0)
    }

    var cold: [(String, Summary, Summary, Summary, PreviewHost.Diagrams)] = []
    var edits: [(String, Summary, Summary, Summary)] = []
    var memory: [(String, Double, Double, Double)] = []

    for (fixture, text) in texts {
        // Cold: fresh page each time, so KaTeX and Mermaid caches start empty.
        var visible: [Double] = [], applyCold: [Double] = [], diagramsDone: [Double] = []
        var diagrams = PreviewHost.Diagrams(total: 0, errors: 0, mathErrors: 0, math: 0, timedOut: false)
        for _ in 0..<coldSamples {
            try await preview.freshPage()
            let start = nowNanos()
            let html = MarkdownPreviewRenderer.render(text).html
            applyCold.append(try await preview.apply(html))
            visible.append(millis(since: start))
            diagrams = try await preview.waitForDiagrams()
            diagramsDone.append(millis(since: start))
        }
        cold.append((fixture.name, Summary(samples: visible), Summary(samples: applyCold), Summary(samples: diagramsDone), diagrams))

        // Edit: page already shows the document (diagrams drawn), type one character at a time.
        var total: [Double] = [], render: [Double] = [], apply: [Double] = []
        for typed in 1...(editSamples + 3) {
            let start = nowNanos()
            let html = MarkdownPreviewRenderer.render(edited(text, typed: typed)).html
            let rendered = millis(since: start)
            let inPage = try await preview.apply(html)
            let elapsed = millis(since: start)
            if typed > 3 { total.append(elapsed); render.append(rendered); apply.append(inPage) }
        }
        _ = try await preview.waitForDiagrams()
        edits.append((fixture.name, Summary(samples: total), Summary(samples: render), Summary(samples: apply)))

        let gpu = webKitPIDs("GPU").subtracting(baseline.gpu)
        let network = webKitPIDs("Networking").subtracting(baseline.network)
        let content = preview.webContentPID.map { Set([$0]) } ?? []
        memory.append((fixture.name, footprintMB(), rssMB(content), rssMB(gpu) + rssMB(network)))
    }

    print("## 2a. Cold show (fresh page, empty caches; ms)")
    print("")
    print("Text visible = render + update + layout, measured from the start of rendering.")
    print("")
    print("| Fixture | Text visible p50 · p95 · max | of which update+layout in page (p50 · p95 · max) | All diagrams drawn (p50 · p95 · max) | Diagrams (errors) | Math (errors) |")
    print("|---|---|---|---|---|---|")
    for (name, visible, apply, done, d) in cold {
        let timeout = d.timedOut ? " **timed out**" : ""
        print("| \(name) | \(visible.cells.replacingOccurrences(of: " | ", with: " · ")) | "
            + "\(apply.cells.replacingOccurrences(of: " | ", with: " · ")) | \(done.cells.replacingOccurrences(of: " | ", with: " · "))\(timeout) | "
            + "\(d.total) (\(d.errors)) | \(d.math) (\(d.mathErrors)) |")
    }
    for (name, _, _, _, d) in cold where !d.firstError.isEmpty {
        print("")
        print("First diagram error in \(name): `\(d.firstError.prefix(300))`")
    }
    print("")
    print("## 2b. Edit cycle (one character typed, caches warm; ms)")
    print("")
    print("Key → preview updated ≈ 150 ms debounce + total. Total excludes painting.")
    print("")
    print("| Fixture | Total p50 | p95 | max | Render p50 · p95 | Update+layout in page p50 · p95 |")
    print("|---|---:|---:|---:|---|---|")
    for (name, total, render, apply) in edits {
        print("| \(name) | \(total.cells) | \(f(render.p50)) · \(f(render.p95)) | \(f(apply.p50)) · \(f(apply.p95)) |")
    }
    print("")
    print("## 3. Memory after each fixture (MB)")
    print("")
    print("Bench process = phys_footprint (renderer, Swift side). WebKit = RSS of this web view's WebContent process, and of the GPU + Networking processes started for it (RSS counts shared pages).")
    print("")
    print("| After fixture | Bench process | WebContent | GPU + Networking |")
    print("|---|---:|---:|---:|")
    for (name, own, content, other) in memory {
        print("| \(name) | \(f(own)) | \(f(content)) | \(f(other)) |")
    }
}

NSApplication.shared.setActivationPolicy(.prohibited)
Task { @MainActor in
    do {
        try await main()
        exit(0)
    } catch {
        print("PreviewBench failed: \(error)")
        exit(1)
    }
}
NSApplication.shared.run()
