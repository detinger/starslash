// swift-tools-version: 6.0
// StarSlash Phase 0 spike, item 3: preview render/apply latency and memory (PLAN.md §8, §10).
// Standalone package. NOT part of the root Package.swift; the app must not import it.
// Run in release: swift run -c release --package-path Spikes/PreviewBench PreviewBench
import PackageDescription

let package = Package(
    name: "PreviewBench",
    platforms: [.macOS(.v15)],
    dependencies: [
        // The repository itself, for StarSlashCore's MarkdownPreviewRenderer.
        .package(path: "../.."),
    ],
    targets: [
        .executableTarget(
            name: "PreviewBench",
            dependencies: [.product(name: "StarSlashCore", package: "starslash")],
            path: "Sources/PreviewBench",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
