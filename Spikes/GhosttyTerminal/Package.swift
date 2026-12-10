// swift-tools-version: 6.2
// StarSlash Phase 0 spike: embedded Ghostty surface + real PTY-backed zsh.
// Standalone package. NOT part of the root Package.swift; the app must not import it.
import PackageDescription

let package = Package(
    name: "GhosttyTerminalSpike",
    platforms: [.macOS(.v15)],
    dependencies: [
        // Pinned exactly (no `from:`). Tag 2.2.2026120701 = commit 54ceb7386c124b215b90793d21d7157bfac7e797,
        // binaryTarget libghostty = upstream.e92100b9874c/GhosttyKit.xcframework.zip
        // checksum a80aeef0fe520f19d394a0cb692ec02070e7a63987d6fc3305d7bb1ca6dc97aa
        // built from ghostty-org/ghostty e92100b9874c33aa8a1d6b27304a19758ca42e04 (+ wrapper patch stack).
        .package(url: "https://github.com/Lakr233/libghostty-spm.git", exact: "2.2.2026120701"),
        // Transitive dependency of GhosttyTerminal (declared upstream as `from: "3.0.1"`);
        // pinned exactly here so resolution cannot float. Revision 41bea2661e04bebcb1c4f15fc0b6197850100fdd.
        .package(url: "https://github.com/Lakr233/DisplayLink.git", exact: "3.0.1"),
    ],
    targets: [
        .executableTarget(
            name: "GhosttySpike",
            dependencies: [
                .product(name: "GhosttyTerminal", package: "libghostty-spm"),
            ],
            path: "Sources/GhosttySpike",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
