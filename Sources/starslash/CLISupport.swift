import ArgumentParser
import Darwin
import Foundation
import StarSlashCore

extension ExportFormat: ExpressibleByArgument {}
extension PDFEngine: ExpressibleByArgument {}

enum CLIPaths {
    static var currentDirectory: URL {
        URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
    }

    /// Resolves a command-line path against the cwd. No tilde or glob expansion: the shell has
    /// already done that, and a file literally named "~x" must stay "~x".
    static func resolve(_ path: String) -> URL {
        URL(fileURLWithPath: path, relativeTo: currentDirectory).standardizedFileURL.absoluteURL
    }
}

enum Output {
    static func error(_ message: String) {
        FileHandle.standardError.write(Data("\(Branding.cliName): \(message)\n".utf8))
    }

    static func stderr(_ text: String) {
        FileHandle.standardError.write(Data((text.hasSuffix("\n") ? text : text + "\n").utf8))
    }

    static func json<T: Encodable>(_ value: T) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        if let data = try? encoder.encode(value), let text = String(data: data, encoding: .utf8) {
            print(text)
        }
    }
}

/// SIGINT/SIGTERM/SIGHUP cancel `task` instead of killing the CLI outright. Children run in their
/// own process group (ProcessRunner), so without this Ctrl-C would orphan pandoc/xelatex.
final class InterruptForwarder: Sendable {
    private let sources: [any DispatchSourceSignal]
    static let signals = [SIGINT, SIGTERM, SIGHUP]

    init(onInterrupt: @escaping @Sendable () -> Void) {
        sources = Self.signals.map { sig in
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .global())
            source.setEventHandler(handler: onInterrupt)
            source.resume()
            return source
        }
    }

    func cancel() {
        sources.forEach { $0.cancel() }
        Self.signals.forEach { signal($0, SIG_DFL) }
    }
}
