import Foundation
import XCTest
@testable import DieuthynoNotch

final class NotchDefaultsMigrationTests: XCTestCase {
    func testMigratesLegacyBoringNotchKeysWithoutOverwritingExistingOrSystemKeys() {
        let suiteName = "com.orvoss.dieuthyno.test.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Unable to create isolated UserDefaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set(false, forKey: "existingPref")

        let legacy: [String: Any] = [
            "showOnAllDisplays": true,
            "firstLaunch": false,
            "KeyboardShortcuts_toggleNotchOpen": "{\"carbonKeyCode\":49}",
            "existingPref": true,
            "NSWindow Frame BoringNotchSettingsWindow": "0 0 700 600",
            "SUEnableAutomaticChecks": true,
            "AppleLanguages": ["en"]
        ]

        let migrated = NotchDefaultsMigration.migrate(sourceDomain: legacy, into: defaults)
        XCTAssertEqual(migrated, 3)
        XCTAssertEqual(defaults.bool(forKey: "showOnAllDisplays"), true)
        XCTAssertEqual(defaults.bool(forKey: "firstLaunch"), false)
        XCTAssertEqual(defaults.string(forKey: "KeyboardShortcuts_toggleNotchOpen"), "{\"carbonKeyCode\":49}")
        XCTAssertEqual(defaults.bool(forKey: "existingPref"), false)
        XCTAssertNil(defaults.object(forKey: "NSWindow Frame BoringNotchSettingsWindow"))
        XCTAssertNil(defaults.object(forKey: "SUEnableAutomaticChecks"))
        XCTAssertNil(defaults.persistentDomain(forName: suiteName)?["AppleLanguages"])
        XCTAssertFalse(NotchDefaultsMigration.shouldMigrateKey("AppleLanguages"))

        // Second run is a no-op once migration flag is set.
        let secondRun = NotchDefaultsMigration.migrate(sourceDomain: ["anotherKey": true], into: defaults)
        XCTAssertEqual(secondRun, 0)
        XCTAssertNil(defaults.object(forKey: "anotherKey"))
    }

    func testAllNotchSettingsTabsHaveTitlesAndSymbols() {
        XCTAssertEqual(NotchSettingsTab.allCases.count, 15)
        for tab in NotchSettingsTab.allCases {
            XCTAssertFalse(tab.title.isEmpty)
            XCTAssertFalse(tab.symbolName.isEmpty)
        }
    }
}
