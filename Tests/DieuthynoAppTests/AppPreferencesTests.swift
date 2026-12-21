import Foundation
import DieuthynoCore
import XCTest
@testable import DieuthynoApp

@MainActor
final class AppPreferencesTests: XCTestCase {
    private enum RawKeys {
        static let menuBarIcon = "dieuthyno.preferences.menuBarIcon"
        static let tileClickBehavior = "dieuthyno.preferences.tileClickBehavior"
        static let autoCloseAfterQuickToggle = "dieuthyno.preferences.autoCloseAfterQuickToggle"
        static let automaticallyCheckForUpdates = "dieuthyno.preferences.automaticallyCheckForUpdates"
        static let menuBarPinningState = "dieuthyno.preferences.menuBarPinningState"
        static let hiddenHubUtilityIDs = "dieuthyno.preferences.hiddenHubUtilityIDs"
        static let favoriteHubUtilityIDs = "dieuthyno.preferences.favoriteHubUtilityIDs"
        static let customHubOrder = "dieuthyno.preferences.customHubOrder"
    }

    /// Runs `body` with a throw-away `UserDefaults` suite that is wiped afterwards.
    private func withIsolatedDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let suite = "com.orvoss.dieuthyno.test.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(defaults)
    }

    private func makeEntries(_ ids: [String]) -> [RegisteredUtility] {
        ids.map { RegisteredUtility(utility: MockUtility(id: $0)) }
    }

    // MARK: Defaults

    func testDefaultValues() throws {
        try withIsolatedDefaults { defaults in
            let prefs = AppPreferences(defaults: defaults)

            XCTAssertEqual(prefs.menuBarIcon, .grid)
            XCTAssertEqual(prefs.tileClickBehavior, .openControls)
            XCTAssertFalse(prefs.autoCloseAfterQuickToggle)
            XCTAssertTrue(prefs.automaticallyCheckForUpdates)
            XCTAssertFalse(prefs.hideMenuBarIconWhenBoringNotchRunning)
            XCTAssertEqual(prefs.pinningState, MenuBarPinningState())
            XCTAssertTrue(prefs.pinningState.isEnabled)
            XCTAssertTrue(prefs.pinningState.pinnedUtilityIDs.isEmpty)
            XCTAssertTrue(prefs.hiddenHubUtilityIDs.isEmpty)
            XCTAssertTrue(prefs.favoriteHubUtilityIDs.isEmpty)
            XCTAssertTrue(prefs.customHubOrder.isEmpty)
            XCTAssertNil(prefs.onChanged)
            XCTAssertNil(prefs.onAutoUpdatesChanged)
        }
    }

    func testInvalidStoredEnumValuesFallBackToDefaults() throws {
        try withIsolatedDefaults { defaults in
            defaults.set("not-a-style", forKey: RawKeys.menuBarIcon)
            defaults.set("not-a-behavior", forKey: RawKeys.tileClickBehavior)

            let prefs = AppPreferences(defaults: defaults)

            XCTAssertEqual(prefs.menuBarIcon, .grid)
            XCTAssertEqual(prefs.tileClickBehavior, .openControls)
        }
    }

    func testExplicitlyStoredFalseDisablesAutomaticUpdates() throws {
        try withIsolatedDefaults { defaults in
            defaults.set(false, forKey: RawKeys.automaticallyCheckForUpdates)
            XCTAssertFalse(AppPreferences(defaults: defaults).automaticallyCheckForUpdates)
        }
    }

    func testMenuBarIconStyleMetadata() {
        XCTAssertEqual(MenuBarIconStyle.allCases.count, 4)
        for style in MenuBarIconStyle.allCases {
            XCTAssertEqual(style.id, style.rawValue)
            XCTAssertFalse(style.title.isEmpty)
            XCTAssertFalse(style.symbolName.isEmpty)
            XCTAssertFalse(style.activeSymbolName.isEmpty)
        }
        XCTAssertEqual(MenuBarIconStyle.grid.symbolName, "square.grid.2x2")
        XCTAssertEqual(MenuBarIconStyle.grid.activeSymbolName, "square.grid.2x2.fill")
        XCTAssertEqual(MenuBarIconStyle.diamond.symbolName, MenuBarIconStyle.diamond.activeSymbolName)
    }

    func testTileClickBehaviorMetadata() {
        XCTAssertEqual(UtilityTileClickBehavior.allCases.count, 2)
        XCTAssertEqual(UtilityTileClickBehavior.openControls.title, "Open Utility Controls")
        XCTAssertEqual(UtilityTileClickBehavior.quickToggle.title, "Toggle On / Off")
        XCTAssertNotEqual(
            UtilityTileClickBehavior.openControls.hint,
            UtilityTileClickBehavior.quickToggle.hint
        )
        XCTAssertEqual(UtilityTileClickBehavior.quickToggle.id, "quickToggle")
    }

    // MARK: Simple settings and persistence

    func testSimpleSettingsPersistAcrossInstances() throws {
        try withIsolatedDefaults { defaults in
            let prefs = AppPreferences(defaults: defaults)
            prefs.menuBarIcon = .diamond
            prefs.tileClickBehavior = .quickToggle
            prefs.autoCloseAfterQuickToggle = true
            prefs.automaticallyCheckForUpdates = false
            prefs.hideMenuBarIconWhenBoringNotchRunning = true

            let reloaded = AppPreferences(defaults: defaults)

            XCTAssertEqual(reloaded.menuBarIcon, .diamond)
            XCTAssertEqual(reloaded.tileClickBehavior, .quickToggle)
            XCTAssertTrue(reloaded.autoCloseAfterQuickToggle)
            XCTAssertFalse(reloaded.automaticallyCheckForUpdates)
            XCTAssertTrue(reloaded.hideMenuBarIconWhenBoringNotchRunning)
        }
    }

    func testSettingsWriteExpectedRawValuesToDefaults() throws {
        try withIsolatedDefaults { defaults in
            let prefs = AppPreferences(defaults: defaults)
            prefs.menuBarIcon = .stack
            prefs.tileClickBehavior = .quickToggle

            XCTAssertEqual(defaults.string(forKey: RawKeys.menuBarIcon), "stack")
            XCTAssertEqual(defaults.string(forKey: RawKeys.tileClickBehavior), "quickToggle")
        }
    }

    // MARK: Callbacks

    func testOnChangedFiresForEachSetting() throws {
        try withIsolatedDefaults { defaults in
            let prefs = AppPreferences(defaults: defaults)
            var changeCount = 0
            prefs.onChanged = { changeCount += 1 }

            prefs.menuBarIcon = .stack
            XCTAssertEqual(changeCount, 1)
            prefs.tileClickBehavior = .quickToggle
            XCTAssertEqual(changeCount, 2)
            prefs.autoCloseAfterQuickToggle = true
            XCTAssertEqual(changeCount, 3)
            prefs.hideMenuBarIconWhenBoringNotchRunning = true
            XCTAssertEqual(changeCount, 4)
            prefs.setUtilityPinned(true, id: "alpha")
            XCTAssertEqual(changeCount, 5)
            prefs.setUtilityHiddenInHub(true, id: "alpha")
            XCTAssertEqual(changeCount, 6)
            prefs.toggleUtilityFavoriteInHub("alpha")
            XCTAssertEqual(changeCount, 7)
            prefs.customHubOrder = ["alpha"]
            XCTAssertEqual(changeCount, 8)
        }
    }

    func testAutomaticUpdatesToggleFiresBothCallbacks() throws {
        try withIsolatedDefaults { defaults in
            let prefs = AppPreferences(defaults: defaults)
            var changeCount = 0
            var autoUpdateValues: [Bool] = []
            prefs.onChanged = { changeCount += 1 }
            prefs.onAutoUpdatesChanged = { autoUpdateValues.append($0) }

            prefs.automaticallyCheckForUpdates = false
            prefs.automaticallyCheckForUpdates = true

            XCTAssertEqual(autoUpdateValues, [false, true])
            XCTAssertEqual(changeCount, 2)
        }
    }

    func testUnchangedCollectionsDoNotFireOnChanged() throws {
        try withIsolatedDefaults { defaults in
            let prefs = AppPreferences(defaults: defaults)
            var changeCount = 0
            prefs.onChanged = { changeCount += 1 }

            prefs.setUtilityHiddenInHub(false, id: "never-hidden")
            prefs.unhideAllHubUtilities()
            prefs.unpinAllUtilities()
            prefs.hideMenuBarIconWhenBoringNotchRunning = false
            prefs.customHubOrder = []
            prefs.favoriteHubUtilityIDs = []

            XCTAssertEqual(changeCount, 0)

            prefs.setUtilityHiddenInHub(true, id: "alpha")
            prefs.setUtilityHiddenInHub(true, id: "alpha")
            XCTAssertEqual(changeCount, 1)
        }
    }

    // MARK: Pinning

    func testSetUtilityPinnedAndUnpinned() throws {
        try withIsolatedDefaults { defaults in
            let prefs = AppPreferences(defaults: defaults)

            prefs.setUtilityPinned(true, id: "alpha")
            prefs.setUtilityPinned(true, id: "beta")
            XCTAssertTrue(prefs.isUtilityPinned("alpha"))
            XCTAssertTrue(prefs.isUtilityEffectivelyPinned("beta"))
            XCTAssertEqual(prefs.pinningState.pinnedUtilityIDs, ["alpha", "beta"])

            prefs.setUtilityPinned(true, id: "alpha")
            XCTAssertEqual(prefs.pinningState.pinnedUtilityIDs, ["alpha", "beta"], "Pinning is idempotent")

            prefs.setUtilityPinned(false, id: "alpha")
            XCTAssertFalse(prefs.isUtilityPinned("alpha"))
            XCTAssertFalse(prefs.isUtilityEffectivelyPinned("alpha"))
            XCTAssertEqual(prefs.pinningState.pinnedUtilityIDs, ["beta"])
        }
    }

    func testToggleUtilityPinnedFlipsState() throws {
        try withIsolatedDefaults { defaults in
            let prefs = AppPreferences(defaults: defaults)

            prefs.toggleUtilityPinned("alpha")
            XCTAssertTrue(prefs.isUtilityEffectivelyPinned("alpha"))

            prefs.toggleUtilityPinned("alpha")
            XCTAssertFalse(prefs.isUtilityEffectivelyPinned("alpha"))
            XCTAssertFalse(prefs.isUtilityPinned("alpha"))
        }
    }

    func testPinningReEnablesGloballyDisabledPinningState() throws {
        try withIsolatedDefaults { defaults in
            let prefs = AppPreferences(defaults: defaults)
            prefs.setUtilityPinned(true, id: "alpha")
            prefs.pinningState.isEnabled = false

            XCTAssertTrue(prefs.isUtilityPinned("alpha"))
            XCTAssertFalse(prefs.isUtilityEffectivelyPinned("alpha"), "Global switch off hides effective pins")

            prefs.setUtilityPinned(true, id: "beta")

            XCTAssertTrue(prefs.pinningState.isEnabled)
            XCTAssertTrue(prefs.isUtilityEffectivelyPinned("alpha"))
            XCTAssertTrue(prefs.isUtilityEffectivelyPinned("beta"))
        }
    }

    func testToggleOnPinnedButIneffectiveUtilityReEnablesIt() throws {
        try withIsolatedDefaults { defaults in
            let prefs = AppPreferences(defaults: defaults)
            prefs.setUtilityPinned(true, id: "alpha")
            prefs.pinningState.isEnabled = false

            prefs.toggleUtilityPinned("alpha")

            XCTAssertTrue(prefs.pinningState.isEnabled)
            XCTAssertTrue(prefs.isUtilityEffectivelyPinned("alpha"))
        }
    }

    func testUnpinAllUtilitiesClearsPins() throws {
        try withIsolatedDefaults { defaults in
            let prefs = AppPreferences(defaults: defaults)
            prefs.setUtilityPinned(true, id: "alpha")
            prefs.setUtilityPinned(true, id: "beta")

            prefs.unpinAllUtilities()

            XCTAssertTrue(prefs.pinningState.pinnedUtilityIDs.isEmpty)
            XCTAssertFalse(prefs.isUtilityPinned("alpha"))
            XCTAssertFalse(prefs.isUtilityPinned("beta"))
        }
    }

    func testPinningStatePersistsAcrossInstances() throws {
        try withIsolatedDefaults { defaults in
            let prefs = AppPreferences(defaults: defaults)
            prefs.setUtilityPinned(true, id: "beta")
            prefs.setUtilityPinned(true, id: "alpha")

            let reloaded = AppPreferences(defaults: defaults)

            XCTAssertEqual(reloaded.pinningState.pinnedUtilityIDs, ["beta", "alpha"])
            XCTAssertTrue(reloaded.isUtilityEffectivelyPinned("alpha"))
        }
    }

    func testLegacyDisabledPinningStateIsNormalizedOnLoad() throws {
        try withIsolatedDefaults { defaults in
            let legacy = MenuBarPinningState(isEnabled: false, pinnedUtilityIDs: ["alpha"])
            let data = try JSONEncoder().encode(legacy)
            defaults.set(data, forKey: RawKeys.menuBarPinningState)

            let prefs = AppPreferences(defaults: defaults)

            XCTAssertTrue(prefs.pinningState.isEnabled)
            XCTAssertTrue(prefs.pinningState.pinnedUtilityIDs.isEmpty)
        }
    }

    func testCorruptPinningDataFallsBackToDefaultState() throws {
        try withIsolatedDefaults { defaults in
            defaults.set(Data("not json".utf8), forKey: RawKeys.menuBarPinningState)

            let prefs = AppPreferences(defaults: defaults)

            XCTAssertEqual(prefs.pinningState, MenuBarPinningState())
        }
    }

    // MARK: Favorites

    func testToggleUtilityFavoriteInHubPreservesOrder() throws {
        try withIsolatedDefaults { defaults in
            let prefs = AppPreferences(defaults: defaults)

            prefs.toggleUtilityFavoriteInHub("b")
            prefs.toggleUtilityFavoriteInHub("a")
            prefs.toggleUtilityFavoriteInHub("c")
            XCTAssertEqual(prefs.favoriteHubUtilityIDs, ["b", "a", "c"])
            XCTAssertTrue(prefs.isUtilityFavoriteInHub("a"))

            prefs.toggleUtilityFavoriteInHub("a")
            XCTAssertEqual(prefs.favoriteHubUtilityIDs, ["b", "c"])
            XCTAssertFalse(prefs.isUtilityFavoriteInHub("a"))
        }
    }

    func testFavoritesPersistAcrossInstancesInOrder() throws {
        try withIsolatedDefaults { defaults in
            let prefs = AppPreferences(defaults: defaults)
            prefs.toggleUtilityFavoriteInHub("z")
            prefs.toggleUtilityFavoriteInHub("m")

            XCTAssertEqual(defaults.stringArray(forKey: RawKeys.favoriteHubUtilityIDs), ["z", "m"])
            XCTAssertEqual(AppPreferences(defaults: defaults).favoriteHubUtilityIDs, ["z", "m"])
        }
    }

    // MARK: Hiding

    func testSetUtilityHiddenInHubAndUnhideAll() throws {
        try withIsolatedDefaults { defaults in
            let prefs = AppPreferences(defaults: defaults)

            prefs.setUtilityHiddenInHub(true, id: "a")
            prefs.setUtilityHiddenInHub(true, id: "b")
            XCTAssertTrue(prefs.isUtilityHiddenInHub("a"))
            XCTAssertTrue(prefs.isUtilityHiddenInHub("b"))
            XCTAssertEqual(prefs.hiddenHubUtilityIDs, ["a", "b"])

            prefs.setUtilityHiddenInHub(false, id: "a")
            XCTAssertFalse(prefs.isUtilityHiddenInHub("a"))
            XCTAssertTrue(prefs.isUtilityHiddenInHub("b"))

            prefs.setUtilityHiddenInHub(true, id: "c")
            prefs.unhideAllHubUtilities()
            XCTAssertTrue(prefs.hiddenHubUtilityIDs.isEmpty)
            XCTAssertFalse(prefs.isUtilityHiddenInHub("b"))
        }
    }

    func testHiddenUtilitiesPersistAsSortedArray() throws {
        try withIsolatedDefaults { defaults in
            let prefs = AppPreferences(defaults: defaults)
            prefs.setUtilityHiddenInHub(true, id: "zeta")
            prefs.setUtilityHiddenInHub(true, id: "alpha")
            prefs.setUtilityHiddenInHub(true, id: "mid")

            XCTAssertEqual(defaults.stringArray(forKey: RawKeys.hiddenHubUtilityIDs), ["alpha", "mid", "zeta"])
            XCTAssertEqual(
                AppPreferences(defaults: defaults).hiddenHubUtilityIDs,
                ["alpha", "mid", "zeta"]
            )
        }
    }

    // MARK: Ordering

    func testOrderedHubEntriesDefaultsToRegistrationOrder() throws {
        try withIsolatedDefaults { defaults in
            let prefs = AppPreferences(defaults: defaults)
            let entries = makeEntries(["a", "b", "c"])

            XCTAssertEqual(prefs.orderedHubEntries(from: entries).map(\.id), ["a", "b", "c"])
        }
    }

    func testOrderedHubEntriesPrioritisesFavoritesThenCustomOrderThenRegistration() throws {
        try withIsolatedDefaults { defaults in
            let prefs = AppPreferences(defaults: defaults)
            let entries = makeEntries(["a", "b", "c", "d", "e", "f"])
            prefs.favoriteHubUtilityIDs = ["d", "b"]
            prefs.customHubOrder = ["c", "a", "d"]

            let ids = prefs.orderedHubEntries(from: entries).map(\.id)

            XCTAssertEqual(ids, ["d", "b", "c", "a", "e", "f"])
        }
    }

    func testOrderedHubEntriesExcludesHiddenUnlessRequested() throws {
        try withIsolatedDefaults { defaults in
            let prefs = AppPreferences(defaults: defaults)
            let entries = makeEntries(["a", "b", "c", "d", "e", "f"])
            prefs.favoriteHubUtilityIDs = ["d", "b"]
            prefs.customHubOrder = ["c", "a", "d"]
            prefs.setUtilityHiddenInHub(true, id: "b")
            prefs.setUtilityHiddenInHub(true, id: "e")

            XCTAssertEqual(
                prefs.orderedHubEntries(from: entries).map(\.id),
                ["d", "c", "a", "f"]
            )
            XCTAssertEqual(
                prefs.orderedHubEntries(from: entries, includeHidden: true).map(\.id),
                ["d", "b", "c", "a", "e", "f"]
            )
        }
    }

    func testOrderedHubEntriesIgnoresUnknownIDs() throws {
        try withIsolatedDefaults { defaults in
            let prefs = AppPreferences(defaults: defaults)
            let entries = makeEntries(["a", "b"])
            prefs.favoriteHubUtilityIDs = ["ghost", "b"]
            prefs.customHubOrder = ["phantom", "a"]

            XCTAssertEqual(prefs.orderedHubEntries(from: entries).map(\.id), ["b", "a"])
        }
    }

    func testOrderedHubEntriesDeduplicatesRepeatedEntriesAndOrderIDs() throws {
        try withIsolatedDefaults { defaults in
            let prefs = AppPreferences(defaults: defaults)
            let first = MockUtility(id: "a")
            let duplicate = MockUtility(id: "a")
            let entries = [
                RegisteredUtility(utility: first),
                RegisteredUtility(utility: MockUtility(id: "b")),
                RegisteredUtility(utility: duplicate)
            ]
            prefs.favoriteHubUtilityIDs = ["a", "a"]
            prefs.customHubOrder = ["b", "b", "a"]

            let ordered = prefs.orderedHubEntries(from: entries)

            XCTAssertEqual(ordered.map(\.id), ["a", "b"])
            XCTAssertTrue(ordered[0].utility === first, "First entry for a duplicated ID wins")
        }
    }

    func testOrderedHubEntriesWithEmptyInput() throws {
        try withIsolatedDefaults { defaults in
            let prefs = AppPreferences(defaults: defaults)
            prefs.favoriteHubUtilityIDs = ["a"]
            XCTAssertTrue(prefs.orderedHubEntries(from: []).isEmpty)
        }
    }

    func testCustomHubOrderPersistsAndAffectsOrderingAfterReload() throws {
        try withIsolatedDefaults { defaults in
            let prefs = AppPreferences(defaults: defaults)
            prefs.customHubOrder = ["c", "b", "a"]
            prefs.toggleUtilityFavoriteInHub("b")

            let reloaded = AppPreferences(defaults: defaults)
            let entries = makeEntries(["a", "b", "c"])

            XCTAssertEqual(reloaded.customHubOrder, ["c", "b", "a"])
            XCTAssertEqual(reloaded.orderedHubEntries(from: entries).map(\.id), ["b", "c", "a"])
        }
    }

    // MARK: Hub shortcut

    func testHubShortcutPersistsAndClears() throws {
        try withIsolatedDefaults { defaults in
            let prefs = AppPreferences(defaults: defaults)
            XCTAssertNil(prefs.hubShortcut)

            var changes = 0
            prefs.onHubShortcutChanged = { changes += 1 }
            let shortcut = GlobalHotkey(keyCode: 49, modifiers: [.control, .command])

            prefs.hubShortcut = shortcut
            XCTAssertEqual(AppPreferences(defaults: defaults).hubShortcut, shortcut)

            prefs.hubShortcut = nil
            XCTAssertNil(AppPreferences(defaults: defaults).hubShortcut)
            XCTAssertEqual(changes, 2)
        }
    }

    // MARK: Hub content

    func testHubContentHidesInactiveUntilExpandedAndSearchesEverything() throws {
        try withIsolatedDefaults { defaults in
            let prefs = AppPreferences(defaults: defaults)
            let registry = UtilityRegistry()
            for (id, enabled) in [("on", true), ("off", false), ("starred", true)] {
                let utility = MockUtility(id: id)
                utility.isEnabled = enabled
                utility.healthState = enabled ? .active : .disabled
                registry.register(utility)
            }
            prefs.toggleUtilityFavoriteInHub("starred")
            let session = HubPanelSessionState()

            @MainActor func sections() -> [[String]] {
                HubContent(registry: registry, preferences: prefs, session: session).navigationSections
            }

            XCTAssertEqual(sections(), [["starred"], ["on"], []])
            session.showInactiveUtilities = true
            XCTAssertEqual(sections(), [["starred"], ["on"], ["off"]])

            session.searchText = "zzz-no-match"
            XCTAssertEqual(sections(), [[]])
        }
    }
}
