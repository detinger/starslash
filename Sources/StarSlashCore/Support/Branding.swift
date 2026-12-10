import Foundation

/// Every product-name-dependent identifier lives here, so a rename never touches the
/// architecture. StarSlash is the official name (docs/decisions/0006-official-name.md).
public enum Branding {
    public static let productName = "StarSlash"
    public static let cliName = "starslash"
    /// Reverse DNS on the developer's GitHub Pages domain (detinger.github.io), where the app's
    /// repository and releases are (ADR 0011). Don't change it: the user's defaults, Launch
    /// Services registrations and folder permissions are keyed to it.
    /// Scripts/build-app.sh writes it into Info.plist.
    public static let bundleIdentifier = "io.github.detinger.starslash"
    /// Identifiers the app had before; their defaults are copied once (`DefaultsMigration`).
    public static let earlierBundleIdentifiers = ["local.provisional.starslash"]
    /// The GitHub repository whose releases are the app's downloads and updates (ADR 0012).
    public static let releasesRepository = "detinger/starslash"
    /// Ed25519 public key (base64) of the key updates are signed with; its private key is in the
    /// developer's keychain (Scripts/update-signing.sh). Empty: the app installs no update.
    public static let updatePublicKey = "DHJTGFiIcUBCRj2rtL1QeXF6WAw8fZjWIZZOk+jNDtg="
    public static let projectConfigDirectoryName = ".starslash"
    public static let supportDirectoryName = "StarSlash"
    public static let iconAccessibilityLabel = "StarSlash"
    public static let previewURLScheme = "starslash"
}
