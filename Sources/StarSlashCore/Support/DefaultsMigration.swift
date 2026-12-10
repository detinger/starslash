import Foundation

/// Once, at launch: the defaults kept under an earlier bundle identifier (recent folders,
/// favourites, trusted repositories, arrangements, terminal profiles, window frames) are copied
/// into the current one, so a new identifier (ADR 0011) loses nothing. Keys the current domain
/// already has win. The earlier domain is left in place, for an earlier build.
public enum DefaultsMigration {
    static let marker = "defaultsCopiedFromEarlierIdentifier"

    /// Copies into `current`'s persistent domain; nothing for an unbundled run (no identifier).
    public static func run(current: String? = Bundle.main.bundleIdentifier,
                           earlier: [String] = Branding.earlierBundleIdentifiers,
                           defaults: UserDefaults = .standard) {
        guard let current else { return }
        var domain = defaults.persistentDomain(forName: current) ?? [:]
        guard domain[marker] == nil else { return }
        for name in earlier where name != current {
            for (key, value) in defaults.persistentDomain(forName: name) ?? [:] where domain[key] == nil {
                domain[key] = value
            }
        }
        domain[marker] = true
        defaults.setPersistentDomain(domain, forName: current)
    }
}
