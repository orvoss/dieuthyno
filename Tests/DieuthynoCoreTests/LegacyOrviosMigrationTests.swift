import Foundation
import XCTest
@testable import DieuthynoCore

final class LegacyOrviosMigrationTests: XCTestCase {
    func testMappedKeyRemapsOrviosKeysAndFiltersSystemKeys() {
        XCTAssertEqual(
            LegacyOrviosMigration.mappedKey(for: "orvios.preferences.menuBarIcon"),
            "dieuthyno.preferences.menuBarIcon"
        )
        XCTAssertEqual(
            LegacyOrviosMigration.mappedKey(for: "orvios.utility.batteryLimit.configuration"),
            "dieuthyno.utility.batteryLimit.configuration"
        )
        XCTAssertEqual(
            LegacyOrviosMigration.mappedKey(for: "orvios.notch.didMigrateLegacyDefaults.v1"),
            "dieuthyno.notch.didMigrateLegacyDefaults.v1"
        )
        XCTAssertNil(LegacyOrviosMigration.mappedKey(for: "enableOrviosIntegration"))
        XCTAssertEqual(
            LegacyOrviosMigration.mappedKey(for: "showOrviosInHeader"),
            "showDieuthynoInHeader"
        )
        XCTAssertEqual(
            LegacyOrviosMigration.mappedKey(for: "showOrviosInBatteryPopover"),
            "showDieuthynoInBatteryPopover"
        )
        XCTAssertEqual(
            LegacyOrviosMigration.mappedKey(for: "showOrviosHUDToasts"),
            "showDieuthynoHUDToasts"
        )
        XCTAssertEqual(
            LegacyOrviosMigration.mappedKey(for: "NSWindow Frame OrviosSettingsWindow"),
            "NSWindow Frame DieuthynoSettingsWindow"
        )
        XCTAssertEqual(
            LegacyOrviosMigration.mappedKey(for: "NSStatusItem Preferred Position orvios.menuBarHider.toggle"),
            "NSStatusItem Preferred Position dieuthyno.menuBarHider.toggle"
        )
        XCTAssertEqual(
            LegacyOrviosMigration.mappedKey(for: "enableOmnia"),
            "enableOmnia"
        )
        XCTAssertEqual(
            LegacyOrviosMigration.mappedKey(for: "KeyboardShortcuts_toggleNotchOpen"),
            "KeyboardShortcuts_toggleNotchOpen"
        )

        XCTAssertNil(LegacyOrviosMigration.mappedKey(for: ""))
        XCTAssertNil(LegacyOrviosMigration.mappedKey(for: "orvios.updater.justUpdatedFromCommit"))
        XCTAssertNil(LegacyOrviosMigration.mappedKey(for: "NSWindow Frame SomeOtherWindow"))
        XCTAssertNil(LegacyOrviosMigration.mappedKey(for: "AppleLanguages"))
        XCTAssertNil(LegacyOrviosMigration.mappedKey(for: "SUEnableAutomaticChecks"))
        XCTAssertNil(LegacyOrviosMigration.mappedKey(for: "com.apple.trackpad.scaling"))
    }

    func testMigratesDefaultsAppSupportAndCacheWithoutOverwritingAndOnlyRunsOnce() throws {
        let suiteName = "com.orvoss.dieuthyno.test.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Unable to create isolated UserDefaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("dieuthyno-orvios-migration-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let legacyAppSupport = tempRoot.appendingPathComponent("AppSupport/orvios", isDirectory: true)
        let currentAppSupport = tempRoot.appendingPathComponent("AppSupport/dieuthyno", isDirectory: true)
        let legacyCache = tempRoot.appendingPathComponent("Caches/com.orvoss.orvios", isDirectory: true)
        let currentCache = tempRoot.appendingPathComponent("Caches/com.orvoss.dieuthyno", isDirectory: true)

        try FileManager.default.createDirectory(
            at: legacyAppSupport.appendingPathComponent("Shelf", isDirectory: true),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: currentAppSupport,
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: legacyCache.appendingPathComponent("avatars", isDirectory: true),
            withIntermediateDirectories: true
        )

        try Data("{\"token\":\"secret\"}".utf8).write(
            to: legacyAppSupport.appendingPathComponent("omnia-session.json")
        )
        try Data("old note".utf8).write(
            to: legacyAppSupport.appendingPathComponent("quick-note.md")
        )
        try Data("existing note".utf8).write(
            to: currentAppSupport.appendingPathComponent("quick-note.md")
        )
        try Data("[]".utf8).write(
            to: legacyAppSupport.appendingPathComponent("Shelf/items.json")
        )
        try Data("avatar-bytes".utf8).write(
            to: legacyCache.appendingPathComponent("avatars/a.img")
        )

        // Pre-existing preference should never be overwritten.
        defaults.set("stack", forKey: "dieuthyno.preferences.menuBarIcon")

        let legacyDomain: [String: Any] = [
            "orvios.preferences.menuBarIcon": "diamond",
            "orvios.preferences.tileClickBehavior": "quickToggle",
            "orvios.utility.fotmob.configuration": Data("{}".utf8),
            "enableOrviosIntegration": false,
            "showOrviosInHeader": false,
            "NSWindow Frame OrviosSettingsWindow": "10 20 800 600",
            "NSStatusItem Preferred Position orvios.menuBarHider.toggle": 123,
            "enableOmnia": true,
            "orvios.updater.justUpdatedFromCommit": "abc1234",
            "AppleLanguages": ["en"]
        ]

        let result = LegacyOrviosMigration.migrate(
            sourceDomain: legacyDomain,
            into: defaults,
            targetDomainName: suiteName,
            legacyAppSupportURL: legacyAppSupport,
            currentAppSupportURL: currentAppSupport,
            legacyCacheURL: legacyCache,
            currentCacheURL: currentCache
        )

        XCTAssertEqual(result.defaultsMigrated, 6)
        XCTAssertEqual(result.filesMigrated, 2)
        XCTAssertTrue(result.cacheMigrated)

        // Existing preference preserved, missing preferences migrated & remapped.
        XCTAssertEqual(defaults.string(forKey: "dieuthyno.preferences.menuBarIcon"), "stack")
        XCTAssertEqual(defaults.string(forKey: "dieuthyno.preferences.tileClickBehavior"), "quickToggle")
        XCTAssertEqual(defaults.data(forKey: "dieuthyno.utility.fotmob.configuration"), Data("{}".utf8))
        XCTAssertNil(defaults.persistentDomain(forName: suiteName)?["enableDieuthynoIntegration"])
        XCTAssertEqual(defaults.object(forKey: "showDieuthynoInHeader") as? Bool, false)
        XCTAssertEqual(defaults.string(forKey: "NSWindow Frame DieuthynoSettingsWindow"), "10 20 800 600")
        XCTAssertEqual(defaults.integer(forKey: "NSStatusItem Preferred Position dieuthyno.menuBarHider.toggle"), 123)
        XCTAssertEqual(defaults.object(forKey: "enableOmnia") as? Bool, true)
        XCTAssertNil(defaults.object(forKey: "dieuthyno.updater.justUpdatedFromCommit"))
        XCTAssertNil(defaults.persistentDomain(forName: suiteName)?["AppleLanguages"])

        // Application Support files: private file migrated with 0600 + backup exclusion,
        // nested file migrated, existing file NOT overwritten.
        let migratedSessionURL = currentAppSupport.appendingPathComponent("omnia-session.json")
        XCTAssertEqual(try Data(contentsOf: migratedSessionURL), Data("{\"token\":\"secret\"}".utf8))
        let sessionAttrs = try FileManager.default.attributesOfItem(atPath: migratedSessionURL.path)
        let sessionPerms = (sessionAttrs[.posixPermissions] as? NSNumber)?.uint16Value ?? 0
        XCTAssertEqual(sessionPerms & 0o777, 0o600)
        XCTAssertEqual(
            try migratedSessionURL.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup,
            true
        )
        XCTAssertEqual(
            try Data(contentsOf: currentAppSupport.appendingPathComponent("quick-note.md")),
            Data("existing note".utf8)
        )
        XCTAssertEqual(
            try Data(contentsOf: currentAppSupport.appendingPathComponent("Shelf/items.json")),
            Data("[]".utf8)
        )

        // Cache migrated losslessly.
        XCTAssertEqual(
            try Data(contentsOf: currentCache.appendingPathComponent("avatars/a.img")),
            Data("avatar-bytes".utf8)
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: legacyCache.path))

        // Deleting a migrated file and re-running migration must NOT resurrect it.
        try FileManager.default.removeItem(at: migratedSessionURL)
        let secondResult = LegacyOrviosMigration.migrate(
            sourceDomain: ["anotherKey": true],
            into: defaults,
            targetDomainName: suiteName,
            legacyAppSupportURL: legacyAppSupport,
            currentAppSupportURL: currentAppSupport,
            legacyCacheURL: legacyCache,
            currentCacheURL: currentCache
        )
        XCTAssertEqual(secondResult, LegacyOrviosMigration.MigrationResult(defaultsMigrated: 0, filesMigrated: 0, cacheMigrated: false))
        XCTAssertFalse(FileManager.default.fileExists(atPath: migratedSessionURL.path))
        XCTAssertNil(defaults.object(forKey: "anotherKey"))
    }

    func testFailedFileCopyIsRetriedWithoutReapplyingDefaults() throws {
        let suiteName = "com.orvoss.dieuthyno.test.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("dieuthyno-orvios-retry-\(UUID().uuidString)", isDirectory: true)
        let legacy = tempRoot.appendingPathComponent("orvios", isDirectory: true)
        let current = tempRoot.appendingPathComponent("dieuthyno", isDirectory: true)
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        try Data("note".utf8).write(to: legacy.appendingPathComponent("quick-note.md"))
        // A regular file where the destination directory belongs makes the copy fail.
        try Data().write(to: current)

        func run() -> LegacyOrviosMigration.MigrationResult {
            LegacyOrviosMigration.migrate(
                sourceDomain: ["orvios.preferences.menuBarIcon": "diamond"],
                into: defaults,
                targetDomainName: suiteName,
                legacyAppSupportURL: legacy,
                currentAppSupportURL: current,
                legacyCacheURL: nil,
                currentCacheURL: nil
            )
        }

        XCTAssertEqual(run().filesMigrated, 0)
        XCTAssertNil(defaults.persistentDomain(forName: suiteName)?[LegacyOrviosMigration.migrationFlagKey])

        try FileManager.default.removeItem(at: current)
        defaults.removeObject(forKey: "dieuthyno.preferences.menuBarIcon")
        let retry = run()

        XCTAssertEqual(retry.filesMigrated, 1)
        XCTAssertEqual(retry.defaultsMigrated, 0)
        XCTAssertNil(defaults.persistentDomain(forName: suiteName)?["dieuthyno.preferences.menuBarIcon"])
        XCTAssertEqual(
            defaults.persistentDomain(forName: suiteName)?[LegacyOrviosMigration.migrationFlagKey] as? Bool,
            true
        )
    }

    func testStrandedIntegrationOptOutIsCleared() throws {
        let suiteName = "com.orvoss.dieuthyno.test.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(false, forKey: "enableDieuthynoIntegration")

        LegacyOrviosMigration.clearStrandedIntegrationOptOut(in: defaults)

        XCTAssertNil(defaults.persistentDomain(forName: suiteName)?["enableDieuthynoIntegration"])
    }
}
