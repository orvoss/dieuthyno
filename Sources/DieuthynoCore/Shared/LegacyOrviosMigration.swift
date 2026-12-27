import Foundation

/// One-time, non-destructive migration of settings, application support files, and caches
/// from the pre-rename `orvios` (`com.orvoss.orvios`) installation into `dieuthyno`
/// (`com.orvoss.dieuthyno`).
///
/// Must run once at app launch **before** `AppPreferences`, `UtilityRegistry`, or Notch
/// services read from `UserDefaults.standard` or `~/Library/Application Support/dieuthyno`.
public enum LegacyOrviosMigration {
    public static let legacyBundleIdentifier = "com.orvoss.orvios"
    public static let currentBundleIdentifier = "com.orvoss.dieuthyno"
    public static let legacyDirectoryName = "orvios"
    public static let currentDirectoryName = "dieuthyno"
    public static let migrationFlagKey = "dieuthyno.migration.didMigrateFromOrvios.v1"

    public struct MigrationResult: Equatable, Sendable {
        public let defaultsMigrated: Int
        public let filesMigrated: Int
        public let cacheMigrated: Bool

        public init(defaultsMigrated: Int, filesMigrated: Int, cacheMigrated: Bool) {
            self.defaultsMigrated = defaultsMigrated
            self.filesMigrated = filesMigrated
            self.cacheMigrated = cacheMigrated
        }
    }

    private static let legacyKeyPrefix = "orvios."
    private static let currentKeyPrefix = "dieuthyno."

    private static let exactKeyRemappings: [String: String] = [
        "showOrviosInHeader": "showDieuthynoInHeader",
        "showOrviosInBatteryPopover": "showDieuthynoInBatteryPopover",
        "showOrviosHUDToasts": "showDieuthynoHUDToasts",
        "NSWindow Frame OrviosSettingsWindow": "NSWindow Frame DieuthynoSettingsWindow"
    ]

    private static let ignoredExactKeys: Set<String> = [
        "orvios.updater.justUpdatedFromCommit",
        // There is no control for this setting any more, so a copied opt-out could never be undone.
        "enableOrviosIntegration"
    ]

    /// How many launches retry an incomplete copy. Bounded because a retry brings back copied
    /// files the user has since deleted.
    private static let maxAttempts = 3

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

    /// Files under `Application Support/orvios` that store credentials or private caches and
    /// must be copied with `0600` permissions and excluded from Time Machine backups.
    private static let privateFileNames: Set<String> = [
        "omnia-session.json",
        "omnia-sync-cache.json",
        "cliproxy-key",
        "proton-pass-cache.json"
    ]

    /// Maps a `com.orvoss.orvios` `UserDefaults` key to its `com.orvoss.dieuthyno` equivalent,
    /// returning `nil` for framework/system keys or ephemeral markers that should not be copied.
    public static func mappedKey(for legacyKey: String) -> String? {
        guard !legacyKey.isEmpty else { return nil }
        if ignoredExactKeys.contains(legacyKey) {
            return nil
        }

        if let remapped = exactKeyRemappings[legacyKey] {
            return remapped
        }

        if legacyKey.hasPrefix("NSStatusItem "), legacyKey.contains("orvios.menuBarHider.") {
            return legacyKey.replacingOccurrences(of: "orvios.menuBarHider.", with: "dieuthyno.menuBarHider.")
        }

        for prefix in ignoredPrefixes where legacyKey.hasPrefix(prefix) {
            return nil
        }

        if legacyKey.hasPrefix(legacyKeyPrefix) {
            return currentKeyPrefix + legacyKey.dropFirst(legacyKeyPrefix.count)
        }

        return legacyKey
    }

    /// Removes an integration opt-out that an earlier migration copied over and that no control can undo.
    public static func clearStrandedIntegrationOptOut(in target: UserDefaults) {
        let key = "enableDieuthynoIntegration"
        if target.object(forKey: key) as? Bool == false {
            target.removeObject(forKey: key)
        }
    }

    @discardableResult
    public static func migrateIfNeeded(
        target: UserDefaults = .standard,
        targetDomainName: String? = Bundle.main.bundleIdentifier ?? LegacyOrviosMigration.currentBundleIdentifier,
        fileManager: FileManager = .default
    ) -> MigrationResult {
        clearStrandedIntegrationOptOut(in: target)

        let alreadyMigrated: Bool
        if let targetDomainName {
            alreadyMigrated = (target.persistentDomain(forName: targetDomainName)?[migrationFlagKey] as? Bool) == true
        } else {
            alreadyMigrated = target.bool(forKey: migrationFlagKey)
        }
        guard !alreadyMigrated else {
            return MigrationResult(defaultsMigrated: 0, filesMigrated: 0, cacheMigrated: false)
        }

        let legacyDomain = target.persistentDomain(forName: legacyBundleIdentifier) ?? [:]

        let appSupportRoot = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        let legacyAppSupportURL = appSupportRoot?.appendingPathComponent(legacyDirectoryName, isDirectory: true)
        let currentAppSupportURL = appSupportRoot?.appendingPathComponent(currentDirectoryName, isDirectory: true)

        let cachesRoot = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first
        let legacyCacheURL = cachesRoot?.appendingPathComponent(legacyBundleIdentifier, isDirectory: true)
        let currentCacheURL = cachesRoot?.appendingPathComponent(currentBundleIdentifier, isDirectory: true)

        let result = migrate(
            sourceDomain: legacyDomain,
            into: target,
            targetDomainName: targetDomainName,
            legacyAppSupportURL: legacyAppSupportURL,
            currentAppSupportURL: currentAppSupportURL,
            legacyCacheURL: legacyCacheURL,
            currentCacheURL: currentCacheURL,
            fileManager: fileManager,
            flagKey: migrationFlagKey
        )

        if result.defaultsMigrated > 0 || result.filesMigrated > 0 || result.cacheMigrated {
            DieuthynoLog.persistence.info(
                "Migrated legacy orvios state into dieuthyno (defaults: \(result.defaultsMigrated), files: \(result.filesMigrated), cache: \(result.cacheMigrated))"
            )
        }

        return result
    }

    @discardableResult
    public static func migrate(
        sourceDomain: [String: Any],
        into target: UserDefaults,
        targetDomainName: String? = nil,
        legacyAppSupportURL: URL?,
        currentAppSupportURL: URL?,
        legacyCacheURL: URL?,
        currentCacheURL: URL?,
        fileManager: FileManager = .default,
        flagKey: String = migrationFlagKey
    ) -> MigrationResult {
        let existingDomain = targetDomainName.map { target.persistentDomain(forName: $0) ?? [:] }
        let alreadyMigrated = existingDomain.map { ($0[flagKey] as? Bool) == true } ?? target.bool(forKey: flagKey)
        guard !alreadyMigrated else {
            return MigrationResult(defaultsMigrated: 0, filesMigrated: 0, cacheMigrated: false)
        }

        // Settings are copied once: a retry must not bring back keys the user has since reset.
        let defaultsFlagKey = flagKey + ".defaults"
        let defaultsDone = existingDomain.map { ($0[defaultsFlagKey] as? Bool) == true }
            ?? target.bool(forKey: defaultsFlagKey)
        let defaultsMigrated = defaultsDone ? 0 : migrateDefaults(
            sourceDomain: sourceDomain,
            into: target,
            existingKeys: existingDomain.map { Set($0.keys) }
        )
        target.set(true, forKey: defaultsFlagKey)

        var copyFailed = false
        let filesMigrated: Int
        if let legacyAppSupportURL, let currentAppSupportURL {
            filesMigrated = migrateDirectoryContents(
                from: legacyAppSupportURL,
                to: currentAppSupportURL,
                fileManager: fileManager,
                failed: &copyFailed
            )
        } else {
            filesMigrated = 0
        }

        let cacheMigrated: Bool
        if let legacyCacheURL, let currentCacheURL {
            cacheMigrated = migrateCacheDirectory(
                from: legacyCacheURL,
                to: currentCacheURL,
                fileManager: fileManager,
                failed: &copyFailed
            )
        } else {
            cacheMigrated = false
        }

        let attemptsKey = flagKey + ".attempts"
        let attempts = target.integer(forKey: attemptsKey) + 1
        if !copyFailed || attempts >= maxAttempts {
            target.set(true, forKey: flagKey)
        } else {
            target.set(attempts, forKey: attemptsKey)
        }

        return MigrationResult(
            defaultsMigrated: defaultsMigrated,
            filesMigrated: filesMigrated,
            cacheMigrated: cacheMigrated
        )
    }

    // MARK: - Private Helpers

    private static func migrateDefaults(
        sourceDomain: [String: Any],
        into target: UserDefaults,
        existingKeys: Set<String>?
    ) -> Int {
        var migratedCount = 0
        var writtenKeys = existingKeys ?? []
        for (legacyKey, value) in sourceDomain {
            guard let destinationKey = mappedKey(for: legacyKey) else { continue }
            if existingKeys != nil {
                guard !writtenKeys.contains(destinationKey) else { continue }
            } else {
                guard target.object(forKey: destinationKey) == nil else { continue }
            }
            target.set(value, forKey: destinationKey)
            writtenKeys.insert(destinationKey)
            migratedCount += 1
        }
        return migratedCount
    }

    private static func migrateDirectoryContents(
        from sourceDir: URL,
        to destinationDir: URL,
        fileManager: FileManager,
        failed: inout Bool
    ) -> Int {
        var sourceIsDir: ObjCBool = false
        guard fileManager.fileExists(atPath: sourceDir.path, isDirectory: &sourceIsDir),
              sourceIsDir.boolValue else {
            return 0
        }

        guard let entries = try? fileManager.contentsOfDirectory(
            at: sourceDir,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: []
        ) else {
            failed = true
            return 0
        }

        guard !entries.isEmpty else { return 0 }

        do {
            try fileManager.createDirectory(
                at: destinationDir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: NSNumber(value: 0o700)]
            )
        } catch {
            DieuthynoLog.persistence.error(
                "Failed to create destination directory for orvios migration: \(error.localizedDescription, privacy: .public)"
            )
            failed = true
            return 0
        }

        var migratedCount = 0
        for sourceItem in entries {
            let name = sourceItem.lastPathComponent
            if name.hasPrefix("."), name.hasSuffix(".migrate.tmp") {
                continue
            }

            let destinationItem = destinationDir.appendingPathComponent(name, isDirectory: false)
            let values = try? sourceItem.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            let isSymlink = values?.isSymbolicLink == true
            let isDirectory = !isSymlink && (values?.isDirectory == true)

            if isDirectory {
                migratedCount += migrateDirectoryContents(
                    from: sourceItem,
                    to: destinationItem,
                    fileManager: fileManager,
                    failed: &failed
                )
                continue
            }

            // `attributesOfItem` also sees dangling links, which must not be replaced or removed.
            guard !fileManager.fileExists(atPath: destinationItem.path),
                  (try? fileManager.attributesOfItem(atPath: destinationItem.path)) == nil else {
                continue
            }

            if privateFileNames.contains(name), !isSymlink {
                if copyPrivateFile(from: sourceItem, to: destinationItem, fileManager: fileManager) {
                    migratedCount += 1
                } else {
                    failed = true
                }
            } else {
                do {
                    try fileManager.copyItem(at: sourceItem, to: destinationItem)
                    migratedCount += 1
                } catch {
                    DieuthynoLog.persistence.error(
                        "Failed to migrate orvios file \(name, privacy: .public): \(error.localizedDescription, privacy: .public)"
                    )
                    // Drop a partial copy so the retry does not treat it as already migrated.
                    try? fileManager.removeItem(at: destinationItem)
                    failed = true
                }
            }
        }

        return migratedCount
    }

    private static func copyPrivateFile(
        from sourceURL: URL,
        to destinationURL: URL,
        fileManager: FileManager
    ) -> Bool {
        guard let data = try? Data(contentsOf: sourceURL) else { return false }

        let dir = destinationURL.deletingLastPathComponent()
        let tempURL = dir.appendingPathComponent(
            ".\(destinationURL.lastPathComponent).\(UUID().uuidString).migrate.tmp",
            isDirectory: false
        )

        guard fileManager.createFile(
            atPath: tempURL.path,
            contents: data,
            attributes: [.posixPermissions: NSNumber(value: 0o600)]
        ) else {
            return false
        }

        do {
            try fileManager.moveItem(at: tempURL, to: destinationURL)
            try? fileManager.setAttributes(
                [.posixPermissions: NSNumber(value: 0o600)],
                ofItemAtPath: destinationURL.path
            )
            var excluded = URLResourceValues()
            excluded.isExcludedFromBackup = true
            var mutableDest = destinationURL
            try? mutableDest.setResourceValues(excluded)
            return true
        } catch {
            try? fileManager.removeItem(at: tempURL)
            return false
        }
    }

    private static func migrateCacheDirectory(
        from legacyCacheURL: URL,
        to currentCacheURL: URL,
        fileManager: FileManager,
        failed: inout Bool
    ) -> Bool {
        guard fileManager.fileExists(atPath: legacyCacheURL.path),
              !fileManager.fileExists(atPath: currentCacheURL.path) else {
            return false
        }

        do {
            try fileManager.createDirectory(
                at: currentCacheURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try fileManager.copyItem(at: legacyCacheURL, to: currentCacheURL)
            return true
        } catch {
            DieuthynoLog.persistence.error(
                "Failed to migrate orvios cache directory: \(error.localizedDescription, privacy: .public)"
            )
            try? fileManager.removeItem(at: currentCacheURL)
            failed = true
            return false
        }
    }
}
