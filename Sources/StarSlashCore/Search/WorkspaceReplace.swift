import Foundation

/// Replace in the workspace search (⇧⌘H). Matching is the search's own (`WorkspaceSearch.compile`)
/// and is redone at replace time on the current text, so a file edited since the search is
/// replaced as it is now, never by stale offsets. Files that are not open are rewritten on disk
/// (`replaceInFile`); the app replaces open documents in their buffers instead.
public enum WorkspaceReplace {
    public enum ReplaceError: LocalizedError, Equatable {
        /// Re-encoding would change more than the matches (e.g. mixed line endings).
        case wouldNormalize(String)

        public var errorDescription: String? {
            switch self {
            case .wouldNormalize(let name):
                "“\(name)” was left unchanged: saving it would also change its line endings or encoding."
            }
        }
    }

    /// A file rewritten by `replaceInFile`, kept so the replacement can be undone.
    public struct Change: Sendable {
        public let url: URL
        public let count: Int
        let original: Data
        let written: DiskState
    }

    /// The NSRegularExpression template for what the user typed. Literal searches replace
    /// literally; with regular expressions `$1` refers to a group and `\n`, `\t` are a newline
    /// and a tab, as in VS Code.
    public static func template(_ replacement: String, options: WorkspaceSearch.Options) -> String {
        guard options.regularExpression else { return NSRegularExpression.escapedTemplate(for: replacement) }
        var result = ""
        var escaped = false
        for character in replacement {
            if escaped {
                switch character {
                case "n": result += "\n"
                case "t": result += "\t"
                default: result += "\\" + String(character)
                }
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else {
                result.append(character)
            }
        }
        if escaped { result += "\\\\" }
        return result
    }

    /// `text` with every match replaced. Empty matches are skipped, as in the search.
    public static func replacing(in text: String, regex: NSRegularExpression, template: String) -> (text: String, count: Int) {
        let ns = text as NSString
        let result = NSMutableString()
        var last = 0, count = 0
        regex.enumerateMatches(in: text, options: [], range: NSRange(location: 0, length: ns.length)) { match, _, _ in
            guard let match, match.range.length > 0 else { return }
            result.append(ns.substring(with: NSRange(location: last, length: match.range.location - last)))
            result.append(regex.replacementString(for: match, in: text, offset: 0, template: template))
            last = NSMaxRange(match.range)
            count += 1
        }
        guard count > 0 else { return (text, 0) }
        result.append(ns.substring(from: last))
        return (result as String, count)
    }

    /// What one match becomes, for showing the replacement next to a search result. `line` is
    /// the match's line; nil if the match is not found there again.
    public static func preview(of match: NSRange, inLine line: String, regex: NSRegularExpression, template: String) -> String? {
        let ns = line as NSString
        guard NSMaxRange(match) <= ns.length,
              // Transparent bounds: lookbehind sees the text before the match.
              let found = regex.firstMatch(in: line, options: [.withTransparentBounds, .withoutAnchoringBounds],
                                           range: NSRange(location: match.location, length: ns.length - match.location)),
              found.range == match else { return nil }
        return regex.replacementString(for: found, in: line, offset: 0, template: template)
    }

    /// Replaces every match in a file on disk. Coordinated read, then compare-and-write against
    /// what was read, so a change made in between is never overwritten. The file keeps its
    /// encoding, BOM and line endings; one that would not survive re-encoding byte for byte is
    /// left alone. The original text goes to the recovery store first. Nil when nothing matched.
    /// Blocks: call off the main actor.
    public static func replaceInFile(_ url: URL, regex: NSRegularExpression, template: String) throws -> Change? {
        try rewriteFile(url) { replacing(in: $0, regex: regex, template: template) }
    }

    /// Rewrites a file on disk with `transform` (new text and number of changes), with the same
    /// safeguards as `replaceInFile`. Nil when the transform changes nothing.
    public static func rewriteFile(_ url: URL, _ transform: (String) -> (text: String, count: Int)) throws -> Change? {
        let (data, state) = try CoordinatedFileIO.read(url)
        let decoded = try TextFileCodec.decode(data)
        let (text, count) = transform(decoded.text)
        guard count > 0 else { return nil }
        guard try TextFileCodec.encode(decoded.text, format: decoded.format) == data else {
            throw ReplaceError.wouldNormalize(url.lastPathComponent)
        }
        let replaced = try TextFileCodec.encode(text, format: decoded.format)
        try RecoveryStore.save(decoded.text, for: url, kind: .beforeReplace)
        let written = try CoordinatedFileIO.write(replaced, to: url, expectedBase: state)
        return Change(url: url, count: count, original: data, written: written)
    }

    /// Puts a file back as it was before `change`, unless it has changed since (then it throws
    /// `FileIOError.conflict` and the file is left as it is).
    public static func revert(_ change: Change) throws {
        _ = try CoordinatedFileIO.write(change.original, to: change.url, expectedBase: change.written)
    }
}
