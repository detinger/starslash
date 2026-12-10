import Foundation

/// Every product-name-dependent identifier lives here, so a rename never touches the
/// architecture. StarSlash is the official name (docs/decisions/0006-official-name.md).
public enum Branding {
    public static let productName = "StarSlash"
    public static let cliName = "starslash"
    /// Placeholder. Replace with a reverse-DNS identifier based on a domain the developer controls,
    /// once, before a public release: changing it orphans the user's defaults (decision 0006).
    /// Must match the value Scripts/build-app.sh writes into Info.plist.
    public static let bundleIdentifier = "local.provisional.starslash"
    public static let projectConfigDirectoryName = ".starslash"
    public static let supportDirectoryName = "StarSlash"
    public static let iconAccessibilityLabel = "StarSlash"
    public static let previewURLScheme = "starslash"
}
