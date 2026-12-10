import Foundation

/// The user's Markdown snippets (the Snippets view): kept in `snippets.json` beside settings.json,
/// in VS Code's snippet format, so snippets from VS Code can be copied in:
///
///     { "Table": { "prefix": "table", "body": ["| ${1:Column} | Column |", "|---|---|"],
///                  "description": "A table with two columns" } }
///
/// A body is a string or a list of lines. Inserting one fills in VS Code's tabstops
/// (`$1`, `${1:placeholder}`, `${1|one,two|}`, `$0`) and a few of its variables
/// (`$TM_SELECTED_TEXT`, `$TM_FILENAME`, `$TM_FILENAME_BASE`, `$CURRENT_YEAR`, …), then selects
/// the first tabstop's text.
public struct Snippet: Equatable, Sendable, Identifiable {
    public var name: String
    public var body: String
    public var description: String?
    /// VS Code's trigger words, kept as written.
    public var prefixes: [String] = []
    /// Other string values of the entry (VS Code's `scope`, say), kept when the file is written.
    public var other: [String: String] = [:]
    public var id: String { name }

    public init(name: String, body: String, description: String? = nil, prefixes: [String] = [], other: [String: String] = [:]) {
        self.name = name
        self.body = body
        self.description = description
        self.prefixes = prefixes
        self.other = other
    }
}

public enum Snippets {
    public static let fileName = "snippets.json"
    public static let maximumBytes = 1 << 20
    public static let maximumNameLength = 100

    public enum Failure: LocalizedError, Equatable {
        case notAnObject
        case tooLarge
        case entry(String)

        public var errorDescription: String? {
            switch self {
            case .notAnObject: "the file is not a JSON object of snippets"
            case .tooLarge: "the file is larger than 1 MB"
            case .entry(let name): "the snippet “\(name)” has no body"
            }
        }
    }

    // MARK: The file

    /// The snippets in `data`, by name. Comments and trailing commas are allowed, as in VS Code.
    /// An entry whose value is not an object with a body makes the whole file unreadable, so the
    /// app never writes over something it could not read.
    public static func decode(_ data: Data) throws -> [Snippet] {
        guard data.count <= maximumBytes else { throw Failure.tooLarge }
        guard let object = try JSONSerialization.jsonObject(with: data, options: .json5Allowed) as? [String: Any] else {
            throw Failure.notAnObject
        }
        var result: [Snippet] = []
        for (name, value) in object {
            guard let entry = value as? [String: Any] else { throw Failure.entry(name) }
            let body: String
            if let lines = entry["body"] as? [String] {
                body = lines.joined(separator: "\n")
            } else if let text = entry["body"] as? String {
                body = text
            } else {
                throw Failure.entry(name)
            }
            let prefixes = (entry["prefix"] as? [String]) ?? (entry["prefix"] as? String).map { [$0] } ?? []
            var other: [String: String] = [:]
            for (key, value) in entry where !["body", "prefix", "description"].contains(key) {
                if let text = value as? String { other[key] = text }
            }
            result.append(Snippet(name: name, body: body, description: entry["description"] as? String,
                                  prefixes: prefixes, other: other))
        }
        return sorted(result)
    }

    /// The file's text: VS Code's format, a body as its lines, keys sorted.
    public static func encode(_ snippets: [Snippet]) -> Data {
        var object: [String: Any] = [:]
        for snippet in snippets {
            var entry: [String: Any] = ["body": snippet.body.components(separatedBy: "\n")]
            for (key, value) in snippet.other { entry[key] = value }
            if let description = snippet.description, !description.isEmpty { entry["description"] = description }
            if snippet.prefixes.count == 1 { entry["prefix"] = snippet.prefixes[0] }
            if snippet.prefixes.count > 1 { entry["prefix"] = snippet.prefixes }
            object[snippet.name] = entry
        }
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data("{}".utf8)
        return data + Data("\n".utf8)
    }

    /// By name, as the Snippets view lists them.
    public static func sorted(_ snippets: [Snippet]) -> [Snippet] {
        snippets.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Why `name` cannot name a new or renamed snippet among `others`, if it cannot.
    public static func problem(naming name: String, among others: [Snippet]) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "A snippet needs a name." }
        if trimmed.count > maximumNameLength { return "A name has at most \(maximumNameLength) characters." }
        if others.contains(where: { $0.name.compare(trimmed, options: .caseInsensitive) == .orderedSame }) {
            return "There is a snippet named “\(trimmed)” already."
        }
        return nil
    }

    // MARK: Inserting

    public struct Expansion: Equatable, Sendable {
        public var text: String
        /// What to select afterwards, in UTF-16 units from the start of `text`: the first
        /// tabstop's text, else where `$0` is, else the end.
        public var selection: NSRange
    }

    /// The values of the variables a body may use.
    public struct Context: Sendable {
        public var selectedText: String
        public var fileName: String
        public var date: Date
        public var timeZone: TimeZone

        public init(selectedText: String = "", fileName: String = "", date: Date = Date(), timeZone: TimeZone = .current) {
            self.selectedText = selectedText
            self.fileName = fileName
            self.date = date
            self.timeZone = timeZone
        }
    }

    public static func expand(_ body: String, context: Context = Context()) -> Expansion {
        var parser = Parser(characters: Array(body), context: context)
        let text = parser.parse(until: nil)
        let length = (text as NSString).length
        let stops = parser.stops
        let first = stops.filter { $0.index > 0 }.min { $0.index < $1.index }
            ?? stops.first { $0.index == 0 }
        return Expansion(text: text, selection: first?.range ?? NSRange(location: length, length: 0))
    }

    private struct Parser {
        let characters: [Character]
        let context: Context
        var position = 0
        var output = ""
        /// Each tabstop's first place in the output (UTF-16).
        var stops: [(index: Int, range: NSRange)] = []

        init(characters: [Character], context: Context) {
            self.characters = characters
            self.context = context
        }

        var outputLength: Int { (output as NSString).length }

        /// Reads to the end, or to an unescaped `terminator` (consumed), appending to `output`.
        /// Returns what this call appended.
        mutating func parse(until terminator: Character?) -> String {
            let start = output.endIndex
            while position < characters.count {
                let character = characters[position]
                if let terminator, character == terminator {
                    position += 1
                    break
                }
                if character == "\\", position + 1 < characters.count, "$}\\|,".contains(characters[position + 1]) {
                    output.append(characters[position + 1])
                    position += 2
                    continue
                }
                if character == "$" {
                    parseDollar()
                    continue
                }
                output.append(character)
                position += 1
            }
            return String(output[start...])
        }

        mutating func digits() -> Int? {
            var value = ""
            while position < characters.count, characters[position].isASCII, characters[position].isNumber {
                value.append(characters[position])
                position += 1
            }
            return Int(value)
        }

        mutating func name() -> String {
            var value = ""
            while position < characters.count, characters[position].isASCII,
                  characters[position].isLetter || characters[position].isNumber || characters[position] == "_" {
                value.append(characters[position])
                position += 1
            }
            return value
        }

        mutating func record(_ index: Int, from start: Int) {
            guard !stops.contains(where: { $0.index == index }) else { return }
            stops.append((index, NSRange(location: start, length: outputLength - start)))
        }

        mutating func parseDollar() {
            position += 1
            guard position < characters.count else { output.append("$"); return }
            let start = outputLength
            // $1, $0
            if characters[position].isASCII, characters[position].isNumber, let index = digits() {
                record(index, from: start)
                return
            }
            // $NAME
            if characters[position] != "{" {
                let variable = name()
                if variable.isEmpty { output.append("$"); return }
                output += value(of: variable) ?? variable
                return
            }
            // ${…}
            let opening = position
            position += 1
            if position < characters.count, characters[position].isASCII, characters[position].isNumber, let index = digits() {
                if position < characters.count, characters[position] == "}" {
                    position += 1
                } else if position < characters.count, characters[position] == ":" {
                    position += 1
                    _ = parse(until: "}")
                } else if position < characters.count, characters[position] == "|" {
                    // A choice: the first one.
                    position += 1
                    var choice = ""
                    var choosing = true
                    while position < characters.count, characters[position] != "}" {
                        let character = characters[position]
                        if character == "\\", position + 1 < characters.count {
                            if choosing { choice.append(characters[position + 1]) }
                            position += 2
                            continue
                        }
                        if character == "," || character == "|" { choosing = false } else if choosing { choice.append(character) }
                        position += 1
                    }
                    position = min(position + 1, characters.count)
                    output += choice
                } else {
                    // Not a tabstop after all: as written.
                    position = opening
                    output.append("$")
                    return
                }
                record(index, from: start)
                return
            }
            let variable = name()
            guard !variable.isEmpty, position < characters.count, characters[position] == "}" || characters[position] == ":" else {
                position = opening
                output.append("$")
                return
            }
            if characters[position] == "}" {
                position += 1
                output += value(of: variable) ?? variable
                return
            }
            // ${NAME:default}
            position += 1
            let before = output
            let fallback = parse(until: "}")
            if let known = value(of: variable), !known.isEmpty {
                output = before + known
            } else {
                _ = fallback
            }
        }

        func value(of variable: String) -> String? {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = context.timeZone
            let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: context.date)
            func two(_ value: Int?) -> String { String(format: "%02d", value ?? 0) }
            switch variable {
            case "TM_SELECTED_TEXT": return context.selectedText
            case "TM_FILENAME": return context.fileName
            case "TM_FILENAME_BASE": return (context.fileName as NSString).deletingPathExtension
            case "CURRENT_YEAR": return String(parts.year ?? 0)
            case "CURRENT_YEAR_SHORT": return String(format: "%02d", (parts.year ?? 0) % 100)
            case "CURRENT_MONTH": return two(parts.month)
            case "CURRENT_DATE": return two(parts.day)
            case "CURRENT_HOUR": return two(parts.hour)
            case "CURRENT_MINUTE": return two(parts.minute)
            case "CURRENT_SECOND": return two(parts.second)
            default: return nil
            }
        }
    }

    // MARK: To start with

    /// The snippets the Snippets view shows until the user changes the list; the first change
    /// writes them to the file with it, so a removed one stays removed.
    public static let defaults: [Snippet] = sorted([
        Snippet(name: "Front matter: book", body: """
            ---
            title: "${1:Title}"
            subtitle: "${2:Subtitle}"
            author: "${3:Author}"
            date: "$CURRENT_YEAR-$CURRENT_MONTH-$CURRENT_DATE"
            lang: ${4:en-US}
            toc: true
            number-sections: true
            ---

            $0
            """, description: "Pandoc metadata for a long document with chapters"),
        Snippet(name: "Front matter: note", body: """
            ---
            title: "${1:$TM_FILENAME_BASE}"
            date: "$CURRENT_YEAR-$CURRENT_MONTH-$CURRENT_DATE"
            tags: [${2:tag}]
            ---

            $0
            """, description: "A title, the date and tags"),
        Snippet(name: "Front matter: Marp deck", body: """
            ---
            marp: true
            theme: ${1:default}
            paginate: true
            title: "${2:Title}"
            ---

            <!-- _class: lead -->

            # ${2:Title}

            $0
            """, description: "Makes the note a slide deck"),
        Snippet(name: "Slide", body: """

            ---

            ## ${1:Title}

            - $0

            <!--
            ${2:Speaker notes}
            -->
            """, description: "A new slide in a Marp deck, with speaker notes"),
        Snippet(name: "Mermaid diagram", body: """
            ```mermaid
            flowchart LR
              A[${1:Start}] --> B[${2:Step}]
              B --> C[${3:End}]
            ```
            $0
            """, description: "A flowchart to start from"),
        Snippet(name: "Table", body: """
            | ${1:Column} | Column | Column |
            |--------|--------|--------|
            |        |        |        |
            |        |        |        |
            $0
            """, description: "Three columns, two rows"),
        Snippet(name: "Python code", body: """
            ```python
            ${TM_SELECTED_TEXT}$0
            ```
            """, description: "A Python code block (around the selection)"),
        Snippet(name: "Code block", body: """
            ```${1:language}
            ${TM_SELECTED_TEXT}$0
            ```
            """, description: "A fenced code block (around the selection)"),
        Snippet(name: "Math block", body: """
            $$
            ${1:E = mc^2}
            $$
            $0
            """, description: "Display math"),
        Snippet(name: "Figure", body: """
            ![${1:Caption}](${2:images/picture.png}){#fig:${3:label}}
            $0
            """, description: "An image with a caption and a label to refer to"),
        Snippet(name: "Task list", body: """
            - [ ] ${1:Task}
            - [ ] $0
            """, description: "Check boxes"),
    ])
}
