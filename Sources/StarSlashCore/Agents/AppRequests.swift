import Foundation

/// One request on the app's socket (`AppSocketServer`), a JSON line: an agent's state
/// (`starslash agent-event`) or a command from `starslash` in one of the app's terminals.
/// The token says which terminal it comes from; a command acts on that terminal's workspace.
public struct AppRequest: Codable, Sendable, Equatable {
    /// Requests this app understands; a newer CLI talking to an older app is told so.
    /// 3: `read` and `selection` (an older app answers that it needs updating); 4: `edit`;
    /// 5: settings and arrangements.
    public static let currentVersion = 5

    public var version = AppRequest.currentVersion
    public var token: String
    public var state: AgentReport?
    public var command: AppCommand?

    public init(token: String, state: AgentReport) {
        self.token = token
        self.state = state
    }

    public init(token: String, command: AppCommand) {
        self.token = token
        self.command = command
    }
}

/// What `starslash` asks the running app to do. Paths are absolute (the CLI resolves them
/// against its own working directory) and are checked again by the app.
public struct AppCommand: Codable, Sendable, Equatable {
    public enum Action: String, Codable, Sendable, CaseIterable {
        /// Open files (at `line`/`column`) and folders in the terminal's workspace.
        case open
        /// Show a file or folder in the explorer, without opening it.
        case reveal
        /// Open a document with the preview shown (`pandoc`: rendered by Pandoc).
        case preview
        /// Open a document's changes for review: against the last commit, or `against` a file.
        case diff
        /// Export a document as the app would (its text there, its last export settings).
        case export
        /// The terminal's workspace: folders, open documents, which are unsaved.
        case status
        /// The text of a document open in the terminal's workspace, as the editor has it (unsaved
        /// changes included). Only open documents: a file that is not open is read from disk.
        case read
        /// The active document of the terminal's workspace and the selection in it (the workspace
        /// must be on screen: a hidden one has no selection).
        case selection
        /// Replace text in a document open in the terminal's workspace (`edit`), as one undoable
        /// edit in the editor. Nothing is written: the document is then unsaved.
        case edit
        /// The app's settings (`SettingsCatalog`): each with what it does, what it takes and its
        /// value now.
        case settings
        /// Change settings (`settings`), all or none; the app writes settings.json. Undoable.
        case changeSettings
        /// The saved window arrangements, in order.
        case arrangements
        /// Show the saved arrangement `name` (the terminal's workspace must be on screen). Undoable.
        case applyArrangement
        /// Save the window as it is as `name`, replacing one of that name. Undoable.
        case saveArrangement
        /// Show or hide the sidebar, preview and panel, and pick their views (`panes`). Undoable.
        case showPanes
    }

    /// For `showPanes`: what to change; nil leaves it as it is.
    public struct PaneRequest: Codable, Sendable, Equatable {
        public var sidebar: Bool?
        public var preview: Bool?
        public var panel: Bool?
        /// One of `sidebarViews`; shows the sidebar.
        public var sidebarView: String?
        /// One of `panelViews`; shows the panel.
        public var panelView: String?

        public init(sidebar: Bool? = nil, preview: Bool? = nil, panel: Bool? = nil, sidebarView: String? = nil,
                    panelView: String? = nil) {
            self.sidebar = sidebar
            self.preview = preview
            self.panel = panel
            self.sidebarView = sidebarView
            self.panelView = panelView
        }

        public static let sidebarViews = ["explorer", "search", "outline", "sourceControl", "previewStyle", "export", "snippets", "terminals"]
        public static let panelViews = ["terminal", "output"]

        public var isEmpty: Bool { self == PaneRequest() }
    }

    /// For `edit`: `oldText` must occur exactly once in the editor's text.
    public struct TextEdit: Codable, Sendable, Equatable {
        public var oldText: String
        public var newText: String

        public init(oldText: String, newText: String) {
            self.oldText = oldText
            self.newText = newText
        }
    }

    public var action: Action
    public var paths: [String] = []
    /// 1-based, for `open`, `preview` and `diff`.
    public var line: Int?
    public var column: Int?
    public var pandoc: Bool?
    public var against: String?
    public var export: ExportOptions?
    public var edit: TextEdit?
    /// For `changeSettings`: keys of `SettingsCatalog` and their new values.
    public var settings: [String: SettingValue]?
    /// For `applyArrangement` and `saveArrangement`.
    public var name: String?
    public var panes: PaneRequest?

    public init(action: Action, paths: [String] = [], line: Int? = nil, column: Int? = nil,
                pandoc: Bool? = nil, against: String? = nil, export: ExportOptions? = nil, edit: TextEdit? = nil,
                settings: [String: SettingValue]? = nil, name: String? = nil, panes: PaneRequest? = nil) {
        self.action = action
        self.paths = paths
        self.line = line
        self.column = column
        self.pandoc = pandoc
        self.against = against
        self.export = export
        self.edit = edit
        self.settings = settings
        self.name = name
        self.panes = panes
    }

    /// What is not given comes from the document's last export from the app (Export Again), else
    /// the export defaults: the front matter's `mdx-style`, next to the document, xelatex.
    public struct ExportOptions: Codable, Sendable, Equatable {
        public var format: ExportFormat?
        public var style: String?
        public var engine: PDFEngine?
        /// Exact destination, or a folder for `<name>.<format>`.
        public var output: String?
        public var outDirectory: String?
        /// Replace an existing destination (never done otherwise).
        public var force = false
        public var timeoutSeconds = 300

        public init(format: ExportFormat? = nil, style: String? = nil, engine: PDFEngine? = nil, output: String? = nil,
                    outDirectory: String? = nil, force: Bool = false, timeoutSeconds: Int = 300) {
            self.format = format
            self.style = style
            self.engine = engine
            self.output = output
            self.outDirectory = outDirectory
            self.force = force
            self.timeoutSeconds = timeoutSeconds
        }
    }

    /// The longest an export may run: a day.
    public static let maximumTimeoutSeconds = 86_400
    /// Lines and columns past this are the end of any document anyway.
    public static let maximumPosition = 10_000_000

    /// The command with its numbers in range: lines and columns 1…`maximumPosition`, the export
    /// timeout 1…`maximumTimeoutSeconds`. A request is untrusted input, and `Int.min` or
    /// `Int.max` would trap in the arithmetic done with them.
    public var clamped: AppCommand {
        var command = self
        command.line = line.map { min(max($0, 1), Self.maximumPosition) }
        command.column = column.map { min(max($0, 1), Self.maximumPosition) }
        if var options = export {
            options.timeoutSeconds = min(max(options.timeoutSeconds, 1), Self.maximumTimeoutSeconds)
            command.export = options
        }
        return command
    }

    /// How long the CLI waits for the answer.
    public var replyTimeout: Duration {
        action == .export ? .seconds((clamped.export?.timeoutSeconds ?? 300) + 30) : .seconds(15)
    }

    /// `notes.md:12` or `notes.md:12:5` → the path and the position. The suffix counts only when
    /// the whole argument is not itself an existing file and the part before it is, so a file
    /// literally named `a:1` still opens as itself.
    public static func location(_ argument: String, exists: (String) -> Bool) -> (path: String, line: Int?, column: Int?) {
        guard !exists(argument) else { return (argument, nil, nil) }
        let parts = argument.split(separator: ":", omittingEmptySubsequences: false)
        for count in [2, 1] where parts.count > count {
            let numbers = parts.suffix(count).map { Int($0) }
            guard numbers.allSatisfy({ ($0 ?? 0) > 0 }) else { continue }
            let path = parts.dropLast(count).joined(separator: ":")
            guard !path.isEmpty, exists(path) else { continue }
            return (path, numbers[0], count == 2 ? numbers[1] : nil)
        }
        return (argument, nil, nil)
    }
}

/// The app's answer, a JSON line.
public struct AppReply: Codable, Sendable, Equatable {
    public enum Failure: String, Codable, Sendable {
        case malformed, unknownTerminal = "unknown-terminal", busy, notFound = "not-found", refused, failed
        /// Export failures, named as `starslash export --json` names them.
        case exportFailed = "export-failed", destinationExists = "destination-exists", missingDependency = "missing-dependency"
    }

    public var ok: Bool
    public var error: String?
    public var failure: Failure?
    /// What the app did, in a sentence (`starslash` prints it with --verbose).
    public var message: String?
    /// `export`: the file written, and Pandoc's warnings.
    public var output: String?
    public var warnings: [String]?
    public var status: AppStatus?
    public var document: AppDocument?
    /// `settings`: every setting, and the file they are kept in.
    public var settings: [AppSetting]?
    public var settingsFile: String?
    /// `arrangements`.
    public var arrangements: [AppArrangement]?

    public init(ok: Bool = true, message: String? = nil) {
        self.ok = ok
        self.message = message
    }

    public init(failure: Failure, _ error: String) {
        self.ok = false
        self.failure = failure
        self.error = error
    }
}

/// A setting as an agent sees it (`settings`).
public struct AppSetting: Codable, Sendable, Equatable {
    public var key: String
    public var section: String
    public var title: String
    public var summary: String
    /// What it takes: "true or false", "10–32", "\"block\", \"bar\" or \"underline\"", "text".
    public var allowed: String
    /// For a setting that takes a name (`preview.style`, `terminal.theme`): the names there are.
    public var names: [String]?
    public var defaultValue: SettingValue
    public var value: SettingValue

    public init(_ definition: SettingDefinition, value: SettingValue, names: [String]? = nil) {
        key = definition.key
        section = definition.section
        title = definition.title
        summary = definition.summary
        allowed = definition.allowed
        self.names = names
        defaultValue = definition.defaultValue
        self.value = value
    }
}

/// A saved window arrangement (`arrangements`).
public struct AppArrangement: Codable, Sendable, Equatable {
    public var name: String
    /// ⌘1–⌘4 apply the first four.
    public var shortcut: String?
    /// The panes it shows besides the editor: of sidebar, preview and panel.
    public var shows: [String]
    public var sidebarView: String?
    public var panelView: String?
    /// The window shows it now (sizes aside).
    public var current: Bool

    public init(name: String, shortcut: String?, shows: [String], sidebarView: String?, panelView: String?, current: Bool) {
        self.name = name
        self.shortcut = shortcut
        self.shows = shows
        self.sidebarView = sidebarView
        self.panelView = panelView
        self.current = current
    }
}

/// `starslash status`: the calling terminal's workspace as the app has it.
/// A document as the editor has it (`read`, `selection`).
public struct AppDocument: Codable, Sendable, Equatable {
    /// Lines and columns are 1-based; columns count characters; `end` is just past the selection.
    public struct Selection: Codable, Sendable, Equatable {
        public var startLine: Int
        public var startColumn: Int
        public var endLine: Int
        public var endColumn: Int
        public var text: String

        public init(startLine: Int, startColumn: Int, endLine: Int, endColumn: Int, text: String) {
            self.startLine = startLine
            self.startColumn = startColumn
            self.endLine = endLine
            self.endColumn = endColumn
            self.text = text
        }

        /// The selection `range` (UTF-16, as `NSTextView` has it) in `text`.
        public static func of(_ range: NSRange, in text: String) -> Selection? {
            let string = text as NSString
            guard range.location != NSNotFound, NSMaxRange(range) <= string.length,
                  let swiftRange = Range(range, in: text) else { return nil }
            // Lines counted in UTF-16 (fast on a long document); columns in characters.
            func position(_ index: String.Index) -> (line: Int, column: Int) {
                let offset = index.utf16Offset(in: text)
                var line = 1, lineStart = 0
                for (i, unit) in text.utf16.prefix(offset).enumerated() where unit == 10 {
                    line += 1
                    lineStart = i + 1
                }
                let start = String.Index(utf16Offset: lineStart, in: text)
                return (line, text[start..<index].count + 1)
            }
            let start = position(swiftRange.lowerBound), end = position(swiftRange.upperBound)
            return Selection(startLine: start.line, startColumn: start.column, endLine: end.line, endColumn: end.column,
                             text: String(text[swiftRange]))
        }
    }

    public var path: String
    public var text: String
    /// Changed in the editor and not saved: the file on disk differs.
    public var unsaved: Bool
    public var selection: Selection?

    public init(path: String, text: String, unsaved: Bool, selection: Selection? = nil) {
        self.path = path
        self.text = text
        self.unsaved = unsaved
        self.selection = selection
    }
}

public struct AppStatus: Codable, Sendable, Equatable {
    public struct Document: Codable, Sendable, Equatable {
        public var path: String
        /// Changed in the editor and not saved: the file on disk is not what the user sees.
        public var unsaved: Bool
        public var active: Bool

        public init(path: String, unsaved: Bool, active: Bool) {
            self.path = path
            self.unsaved = unsaved
            self.active = active
        }
    }

    public var workspace: String
    public var workspaceID: String
    /// Whether the workspace is the one on screen.
    public var shown: Bool
    public var folders: [String]
    public var documents: [Document]

    /// The Git repositories of the workspace's folders, when the workspace is on screen (the app
    /// keeps their status; a hidden workspace's are not read for a terminal). Nil otherwise.
    public var repositories: [Repository]?

    public struct Repository: Codable, Sendable, Equatable {
        public var root: String
        /// Nil when detached.
        public var branch: String?
        public var upstream: String?
        /// Commits the branch and its upstream have that the other has not, as of the last fetch.
        public var ahead: Int
        public var behind: Int
        /// Files with uncommitted changes, staged or not.
        public var changedFiles: Int
        /// A merge, rebase, cherry-pick or revert in progress.
        public var operation: String?
        /// Every worktree of the repository, this one included.
        public var worktrees: [Worktree]

        public init(root: String, branch: String?, upstream: String?, ahead: Int, behind: Int, changedFiles: Int,
                    operation: String?, worktrees: [Worktree]) {
            self.root = root
            self.branch = branch
            self.upstream = upstream
            self.ahead = ahead
            self.behind = behind
            self.changedFiles = changedFiles
            self.operation = operation
            self.worktrees = worktrees
        }
    }

    public struct Worktree: Codable, Sendable, Equatable {
        public var path: String
        /// Nil when detached.
        public var branch: String?
        /// The worktree that is this repository's `root`.
        public var current: Bool

        public init(path: String, branch: String?, current: Bool) {
            self.path = path
            self.branch = branch
            self.current = current
        }
    }

    public init(workspace: String, workspaceID: String, shown: Bool, folders: [String], documents: [Document],
                repositories: [Repository]? = nil) {
        self.workspace = workspace
        self.workspaceID = workspaceID
        self.shown = shown
        self.folders = folders
        self.documents = documents
        self.repositories = repositories
    }
}
