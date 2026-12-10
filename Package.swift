// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "StarSlash",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "StarSlashCore", targets: ["StarSlashCore"]),
        .executable(name: "StarSlashApp", targets: ["StarSlashApp"]),
        .executable(name: "starslash", targets: ["starslash"]),
    ],
    dependencies: [
        .package(url: "https://github.com/swiftlang/swift-markdown.git", from: "0.5.0"),
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.5.0"),
        // Embedded Ghostty (docs/decisions/0005-terminal.md). Pinned EXACTLY; review the wrapper diff,
        // the binary checksum and rerun the spike's --selftest before any bump.
        // Tag 2.2.2026120701 = commit 54ceb7386c124b215b90793d21d7157bfac7e797;
        // GhosttyKit.xcframework.zip sha256 a80aeef0fe520f19d394a0cb692ec02070e7a63987d6fc3305d7bb1ca6dc97aa
        // built from ghostty-org/ghostty e92100b9874c33aa8a1d6b27304a19758ca42e04 (+ wrapper patches).
        .package(url: "https://github.com/Lakr233/libghostty-spm.git", exact: "2.2.2026120701"),
    ],
    targets: [
        .target(
            name: "StarSlashCore",
            dependencies: [.product(name: "Markdown", package: "swift-markdown")]
        ),
        .executableTarget(
            name: "StarSlashApp",
            dependencies: [
                "StarSlashCore",
                .product(name: "GhosttyTerminal", package: "libghostty-spm"),
                .product(name: "GhosttyTheme", package: "libghostty-spm"),
            ]
        ),
        .executableTarget(
            name: "starslash",
            dependencies: [
                "StarSlashCore",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        .testTarget(name: "StarSlashCoreTests", dependencies: ["StarSlashCore"]),
    ]
)
