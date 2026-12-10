import ArgumentParser
import Foundation
import StarSlashCore

struct StylesCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "styles",
        abstract: "List the export styles and the formats each supports (like `mdx -l`).",
        discussion: "The default style ($MDX_STYLE, else corporate) is marked, and so are your own styles (a style of yours replaces a built-in one of the same name). Exit status 3 if there are no styles at all."
    )

    @Option(name: .long, help: ArgumentHelp("Your styles folder, instead of the one in Settings (mdx layout, or style folders).", valueName: "dir"))
    var styleLibrary: String?

    @Flag(name: .long, help: "Print JSON.")
    var json = false

    struct Entry: Encodable {
        var name: String
        var formats: [String]
        var isDefault: Bool
        var directory: String
        /// "built-in" or "user".
        var origin: String
    }

    struct Listing: Encodable {
        /// Your styles folder (whether or not it exists yet).
        var library: String
        var builtIn: String?
        var luaFilter: String?
        var defaultStyle: String
        var styles: [Entry]
    }

    func run() async throws {
        guard let library = StyleLibrary.discover(explicit: styleLibrary.map { CLIPaths.resolve($0).path }, setting: StyleLibrary.savedFolderSetting()) else {
            Output.error(ExportError.noStyleLibrary.errorDescription ?? "No style library.")
            throw CLIExit.missingDependency.exitCode
        }
        let defaultName = StyleLibrary.defaultStyleName()
        let entries = library.styles().map {
            Entry(name: $0.name, formats: $0.supportedFormats.map(\.rawValue), isDefault: $0.name == defaultName,
                  directory: $0.directory.path, origin: $0.origin.rawValue)
        }
        if json {
            Output.json(Listing(library: (library.userFolder?.root ?? library.root).path, builtIn: library.builtIn?.root.path,
                                luaFilter: library.luaFilter?.path,
                                defaultStyle: defaultName, styles: entries))
            return
        }
        for entry in entries {
            let formats = entry.formats.isEmpty ? " (no formats)" : " " + entry.formats.joined(separator: " ")
            let name = entry.name.padding(toLength: max(16, entry.name.count + 1), withPad: " ", startingAt: 0)
            let notes = [entry.origin == StyleFolder.Origin.user.rawValue ? "yours" : nil, entry.isDefault ? "default" : nil].compactMap { $0 }
            print(name + formats + (notes.isEmpty ? "" : "   (" + notes.joined(separator: ", ") + ")"))
        }
        if let folder = library.userFolder {
            print("\nYour styles: \((folder.root.path as NSString).abbreviatingWithTildeInPath)" + (folder.exists ? "" : " (not made yet)"))
        }
    }
}
