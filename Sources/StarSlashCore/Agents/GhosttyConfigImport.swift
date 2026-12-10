import Foundation

/// Reads the appearance settings of the user's own Ghostty app, once, when they ask (Settings ▸
/// Terminal ▸ Import from Ghostty). Only how the terminal looks is taken: theme, font, line
/// spacing and cursor. Commands, working directories, keybindings, window and clipboard settings
/// are left out: the app decides those for its embedded terminal (clipboard access stays "ask").
public struct GhosttyConfigImport: Equatable, Sendable {
    public var theme: String?
    public var fontFamily: String?
    public var fontSize: Double?
    /// `adjust-cell-height` as a percentage (Ghostty also accepts pixels; those are not taken).
    public var cellHeightPercent: Int?
    /// block, bar or underline.
    public var cursorStyle: String?
    public var cursorBlink: Bool?
    /// Settings found but not taken, with the reason, for the user to see.
    public var notTaken: [String] = []

    public init() {}

    public var isEmpty: Bool {
        theme == nil && fontFamily == nil && fontSize == nil && cellHeightPercent == nil
            && cursorStyle == nil && cursorBlink == nil
    }

    /// Where Ghostty reads its config on macOS, in the order it reads them (later files win).
    public static func configFiles(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                                   environment: [String: String] = ProcessInfo.processInfo.environment) -> [URL] {
        let xdg = environment["XDG_CONFIG_HOME"].flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : nil }
            ?? home.appendingPathComponent(".config")
        let appSupport = home.appendingPathComponent("Library/Application Support/com.mitchellh.ghostty")
        return [xdg.appendingPathComponent("ghostty"), appSupport].flatMap {
            [$0.appendingPathComponent("config"), $0.appendingPathComponent("config.ghostty")]
        }
    }

    /// Reads the files that exist. `isKnownTheme` says whether a theme name can be used.
    public static func read(_ files: [URL], isKnownTheme: (String) -> Bool) -> (result: GhosttyConfigImport, read: [URL]) {
        var lines: [String] = []
        var read: [URL] = []
        for file in files {
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            read.append(file)
            lines += text.components(separatedBy: .newlines)
        }
        return (parse(lines.joined(separator: "\n"), isKnownTheme: isKnownTheme), read)
    }

    /// Ghostty's syntax: `key = value`, `#` starting a comment line, values optionally in double quotes.
    public static func parse(_ text: String, isKnownTheme: (String) -> Bool) -> GhosttyConfigImport {
        var result = GhosttyConfigImport()
        var notTaken: [String: String] = [:]
        var fontFamilies: [String] = []
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#"), let equals = line.firstIndex(of: "=") else { continue }
            let key = line[..<equals].trimmingCharacters(in: .whitespaces)
            var value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") { value = String(value.dropFirst().dropLast()) }
            notTaken[key] = nil
            switch key {
            case "theme":
                // "light:A,dark:B" picks the dark one: the app is dark.
                var name = value
                if value.contains(":") {
                    let parts = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                    name = parts.first { $0.hasPrefix("dark:") }.map { String($0.dropFirst(5)) } ?? name
                }
                if isKnownTheme(name) { result.theme = name } else { notTaken[key] = "theme “\(name)” is not one of Ghostty’s built-in themes" }
            case "font-family":
                // Each line adds a fallback and an empty value starts over; the first one is the font.
                if value.isEmpty { fontFamilies = [] } else { fontFamilies.append(value) }
            case "font-size":
                if let size = Double(value), size >= 6, size <= 72 { result.fontSize = size } else { notTaken[key] = "font-size “\(value)” is not a size" }
            case "adjust-cell-height":
                if value.hasSuffix("%"), let percent = Int(value.dropLast()), (-50...100).contains(percent) {
                    result.cellHeightPercent = percent
                } else {
                    notTaken[key] = "adjust-cell-height in pixels (\(value)); only a percentage is taken"
                }
            case "cursor-style":
                if ["block", "bar", "underline"].contains(value) { result.cursorStyle = value }
                else if value == "block_hollow" { result.cursorStyle = "block" }
                else { notTaken[key] = "cursor-style “\(value)”" }
            case "cursor-style-blink":
                switch value {
                case "true": result.cursorBlink = true
                case "false": result.cursorBlink = false
                default: result.cursorBlink = nil
                }
            case "clipboard-read", "clipboard-write":
                notTaken[key] = "\(key): programs in the app’s terminal always ask before using the clipboard"
            case "scrollback-limit":
                notTaken[key] = "scrollback-limit: the app keeps Ghostty’s default (10 MB per terminal)"
            case "copy-on-select":
                notTaken[key] = "copy-on-select: selecting text does not replace the clipboard in the app; use ⌘C"
            case "command", "initial-command", "working-directory", "config-file", "keybind", "env", "custom-shader":
                notTaken[key] = "\(key): decided by the app for each terminal"
            default:
                break  // window, titlebar, opacity and the like do not apply to a terminal inside the app.
            }
        }
        result.fontFamily = fontFamilies.first
        result.notTaken = notTaken.keys.sorted().compactMap { notTaken[$0] }
        return result
    }
}
