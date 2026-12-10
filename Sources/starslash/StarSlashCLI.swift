import ArgumentParser
import StarSlashCore

/// Exit statuses of the `starslash` command (also listed in `starslash --help`).
enum CLIExit: Int32 {
    /// Success.
    case ok = 0
    /// Export failed: pandoc/LaTeX error, unknown style, style without that format, timeout.
    case exportFailed = 1
    /// A file or folder named on the command line is missing or unreadable.
    case inputNotFound = 2
    /// A required tool or the style library is missing (pandoc, xelatex/lualatex, zip, any export style).
    case missingDependency = 3
    /// The destination exists and --force was not given.
    case destinationExists = 4
    /// The StarSlash app could not be found, opened or reached.
    case appNotFound = 5
    /// The command needs a terminal of the running app, or the app refused the request.
    case notInAppTerminal = 6
    /// Interrupted (Ctrl-C / SIGTERM); the export was cancelled and its processes killed.
    case interrupted = 130

    var exitCode: ExitCode { ExitCode(rawValue) }
}

@main
struct StarSlashCLI: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: Branding.cliName,
        abstract: "Open Markdown files and folders in \(Branding.productName), or export them headlessly.",
        discussion: """
        Without a subcommand, the arguments are paths to open (same as `\(Branding.cliName) open`):

          \(Branding.cliName) .                 open the current folder as a workspace
          \(Branding.cliName) paper.md notes/   open several files and folders
          \(Branding.cliName) -- -draft.md      a path that starts with a hyphen
          \(Branding.cliName) open export       a file literally named like a subcommand

          \(Branding.cliName) export paper.md --format docx --style tokyo
          \(Branding.cliName) styles            list export styles
          \(Branding.cliName) doctor            check pandoc, LaTeX and other dependencies
          \(Branding.cliName) agent-event       an agent's hook reports its state

        In a terminal of the running app, these act on that terminal's workspace:

          \(Branding.cliName) notes.md:42        open a file at a line (or file:line:col)
          \(Branding.cliName) reveal notes/      show it in the explorer
          \(Branding.cliName) preview paper.md   open it with its preview
          \(Branding.cliName) diff paper.md      review its changes since the last commit
          \(Branding.cliName) export --app x.md  export as the app has it (unsaved text too)
          \(Branding.cliName) status             folders and open documents, unsaved marked

        EXIT STATUS
          0    success
          1    export failed (pandoc/LaTeX error, unknown style, style lacks the format, timeout)
          2    a file or folder named on the command line is missing or unreadable
          3    a required dependency is missing (pandoc, the PDF engine, zip, any export style)
          4    the destination exists and --force was not given
          5    the \(Branding.productName) app could not be found, opened or reached
          6    the command needs a terminal of the running app, or the app refused it
          64   invalid usage (unknown option, bad value)
          130  interrupted; the export was cancelled and its child processes were killed
        """,
        version: ExecutableLocator.enclosingAppVersion ?? "dev",
        subcommands: [OpenCommand.self, ExportCommand.self, StylesCommand.self, DoctorCommand.self,
                      RevealCommand.self, PreviewCommand.self, DiffCommand.self, StatusCommand.self, AgentEventCommand.self,
                      MCPCommand.self],
        defaultSubcommand: OpenCommand.self
    )
}
