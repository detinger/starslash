import Foundation
import UniformTypeIdentifiers

/// Opening files that a document links to. A link is someone else's text: following one must
/// never run anything (PLAN.md §12), so apps, scripts, installers, executables and folders are
/// revealed in Finder instead of opened.
public enum FileOpening {
    /// Kinds that launch or run something when opened, by extension (UTType does not know all).
    static let runnableExtensions: Set<String> = [
        "app", "command", "tool", "terminal", "workflow", "action", "pkg", "mpkg", "jar",
        "webloc", "inetloc", "fileloc", "url", "scpt", "scptd", "applescript", "osax", "prefpane",
        "kext", "plugin", "bundle", "framework", "dylib", "so", "sh", "zsh", "bash", "csh", "fish",
        // Open in a browser, which runs their scripts.
        "html", "htm", "xhtml", "xht", "shtml", "svg", "svgz", "webarchive", "mhtml",
    ]

    /// Whether opening `url` in its default app is harmless; false means reveal it instead.
    /// Symbolic links are judged by what they point to (`guide.pdf` → `tool.app` is not safe);
    /// open `url.resolvingSymlinksInPath()`, the file that was checked.
    public static func isSafeToOpen(_ url: URL) -> Bool {
        let resolved = url.resolvingSymlinksInPath()
        return isSafeItself(url) && (resolved == url || isSafeItself(resolved))
    }

    static func isSafeItself(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if runnableExtensions.contains(ext) { return false }
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .isExecutableKey, .isRegularFileKey, .isSymbolicLinkKey])
        if values?.isSymbolicLink == true, url.resolvingSymlinksInPath() == url { return false }  // a dangling or looping link
        if values?.isDirectory == true || values?.isPackage == true { return false }
        if values?.isRegularFile == true, values?.isExecutable == true { return false }
        if let type = UTType(filenameExtension: ext) {
            for runnable in [UTType.executable, .application, .applicationBundle, .script, .unixExecutable, .package] where type.conforms(to: runnable) {
                return false
            }
        }
        return true
    }
}
