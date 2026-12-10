import Foundation

/// Names for files and folders the app creates (File ▸ New File, New Folder).
public enum FileNaming {
    /// The name the user typed, cleaned up: trimmed, and with ".md" added to a file name that has
    /// no extension (dot files such as ".gitignore" stay as typed). Nil when it cannot name an
    /// item in a folder: empty, ".", "..", or containing "/" or ":" (which Finder shows as "/").
    public static func newItemName(_ typed: String, isFolder: Bool) -> String? {
        let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains(":") else { return nil }
        if !isFolder, !name.hasPrefix("."), (name as NSString).pathExtension.isEmpty {
            return name + ".md"
        }
        return name
    }

    /// `name`, or "name 2", "name 3" … (before the extension) when `exists` says it is taken.
    public static func availableName(_ name: String, exists: (String) -> Bool) -> String {
        let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        var candidate = name, n = 2
        while exists(candidate) {
            candidate = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
            n += 1
        }
        return candidate
    }

    public static func availableName(_ name: String, in folder: URL) -> String {
        availableName(name) { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path) }
    }
}
