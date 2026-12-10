import Foundation
import Testing
@testable import StarSlashCore

/// Shared helpers for the core tests. Every test that touches recovery must call
/// `TestEnvironment.prepare()` first so snapshots land in a temporary directory,
/// never in the user's Application Support.
enum TestEnvironment {
    static let recoveryDirectory: URL = {
        // One fixed directory, emptied at the start of each test process, so runs do not accumulate.
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("StarSlashTests-Recovery", isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        AppPaths.recoveryOverride.withLock { $0 = dir }
        return dir
    }()

    static func prepare() {
        _ = recoveryDirectory
    }

    /// The repository's Fixtures directory, located relative to this source file.
    static var fixturesDirectory: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures", isDirectory: true)
    }
}

/// A unique temporary directory removed when the value is deinitialised.
final class TemporaryDirectory: @unchecked Sendable {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("StarSlashTests-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    func file(_ name: String) -> URL { url.appendingPathComponent(name) }

    @discardableResult
    func write(_ name: String, _ text: String) throws -> URL {
        let target = file(name)
        try Data(text.utf8).write(to: target)
        return target
    }
}

/// Polls `condition` on the main actor until it holds or `timeout` elapses. Returns the final value.
@MainActor
@discardableResult
func waitUntil(timeout: Duration = .seconds(5), _ condition: () -> Bool) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now + timeout
    while !condition() {
        if clock.now >= deadline { return false }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return true
}
