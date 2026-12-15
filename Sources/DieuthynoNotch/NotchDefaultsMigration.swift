import Foundation

/// One-time migration that imports saved preferences from standalone boring.notch
/// (`theboringteam.boringnotch`) into dieuthyno's `UserDefaults.standard` so existing
/// users keep all notch settings, shortcuts, and onboarding completion state.
public enum NotchDefaultsMigration {
    public static let legacyDomainName = "theboringteam.boringnotch"
    public static let migrationFlagKey = "dieuthyno.notch.didMigrateLegacyDefaults.v1"

    private static let ignoredPrefixes: [String] = [
        "NS",
        "Apple",
        "SU",
        "WebKit",
        "Metal",
        "AK",
        "com.apple.",
        "org.sparkle-project."
    ]

    @discardableResult
    public static func migrateIfNeeded(target: UserDefaults = .standard) -> Int {
        guard !target.bool(forKey: migrationFlagKey) else { return 0 }
        let legacyDomain = target.persistentDomain(forName: legacyDomainName) ?? [:]
        return migrate(sourceDomain: legacyDomain, into: target)
    }

    @discardableResult
    public static func migrate(
        sourceDomain: [String: Any],
        into target: UserDefaults,
        flagKey: String = migrationFlagKey
    ) -> Int {
        guard !target.bool(forKey: flagKey) else { return 0 }

        var migratedCount = 0
        for (key, value) in sourceDomain {
            guard shouldMigrateKey(key) else { continue }
            guard target.object(forKey: key) == nil else { continue }
            target.set(value, forKey: key)
            migratedCount += 1
        }

        target.set(true, forKey: flagKey)
        return migratedCount
    }

    public static func shouldMigrateKey(_ key: String) -> Bool {
        guard !key.isEmpty else { return false }
        for prefix in ignoredPrefixes where key.hasPrefix(prefix) {
            return false
        }
        return true
    }
}
