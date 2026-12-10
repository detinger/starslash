import Foundation
import Testing
@testable import StarSlashCore

@Suite struct DefaultsMigrationTests {
    @Test func earlierDefaultsAreCopiedOnceWithoutReplacingNewerOnes() {
        let defaults = UserDefaults.standard
        let old = "test.starslash.old-\(UUID().uuidString)", new = "test.starslash.new-\(UUID().uuidString)"
        defer { for name in [old, new] { defaults.removePersistentDomain(forName: name) } }
        defaults.setPersistentDomain(["recentURLs": ["/a"], "showSidebar": false], forName: old)
        defaults.setPersistentDomain(["showSidebar": true], forName: new)

        DefaultsMigration.run(current: new, earlier: [old], defaults: defaults)
        var domain = defaults.persistentDomain(forName: new) ?? [:]
        #expect(domain["recentURLs"] as? [String] == ["/a"])
        #expect(domain["showSidebar"] as? Bool == true)
        #expect(defaults.persistentDomain(forName: old)?["recentURLs"] != nil)

        // Only once: what the user removes afterwards stays removed.
        domain["recentURLs"] = nil
        defaults.setPersistentDomain(domain, forName: new)
        DefaultsMigration.run(current: new, earlier: [old], defaults: defaults)
        #expect(defaults.persistentDomain(forName: new)?["recentURLs"] == nil)

        DefaultsMigration.run(current: nil, earlier: [old], defaults: defaults)  // unbundled: nothing
    }
}
