import Foundation
import XCTest
@testable import DieuthynoCore

final class MenuBarPinningTests: XCTestCase {
    func testDefaultsAreEnabledAndEmpty() {
        let state = MenuBarPinningState()
        XCTAssertTrue(state.isEnabled)
        XCTAssertTrue(state.pinnedUtilityIDs.isEmpty)
        XCTAssertFalse(state.isEffectivelyPinned("speedtest"))
        XCTAssertEqual(state.effectivePinnedIDs(registeredIDs: ["speedtest", "battery-charge-limit"]), [])
    }

    func testPerUtilityToggleWorksImmediatelyByDefault() {
        var state = MenuBarPinningState()
        state.setPinned(true, for: "speedtest")

        XCTAssertTrue(state.isPinned("speedtest"))
        XCTAssertTrue(state.isEffectivelyPinned("speedtest"))
        XCTAssertEqual(state.effectivePinnedIDs(registeredIDs: ["speedtest", "keep-awake"]), ["speedtest"])

        state.setPinned(false, for: "speedtest")
        XCTAssertFalse(state.isPinned("speedtest"))
        XCTAssertFalse(state.isEffectivelyPinned("speedtest"))
        XCTAssertEqual(state.effectivePinnedIDs(registeredIDs: ["speedtest", "keep-awake"]), [])
    }

    func testPinningPreservesPreferenceWhenExplicitlyDisabled() {
        var state = MenuBarPinningState(isEnabled: false)
        state.setPinned(true, for: "speedtest")

        XCTAssertTrue(state.isPinned("speedtest"))
        XCTAssertFalse(state.isEffectivelyPinned("speedtest"))
        XCTAssertEqual(state.effectivePinnedIDs(registeredIDs: ["speedtest"]), [])

        state.isEnabled = true
        XCTAssertTrue(state.isEffectivelyPinned("speedtest"))
        XCTAssertEqual(state.effectivePinnedIDs(registeredIDs: ["speedtest"]), ["speedtest"])
    }

    func testNormalizedForPerUtilityTogglesClearsLegacyHiddenPins() {
        let legacyDisabled = MenuBarPinningState(isEnabled: false, pinnedUtilityIDs: ["speedtest"])
        let migratedDisabled = legacyDisabled.normalizedForPerUtilityToggles()
        XCTAssertTrue(migratedDisabled.isEnabled)
        XCTAssertTrue(migratedDisabled.pinnedUtilityIDs.isEmpty)

        let legacyEnabled = MenuBarPinningState(isEnabled: true, pinnedUtilityIDs: ["speedtest", "fotmob"])
        let migratedEnabled = legacyEnabled.normalizedForPerUtilityToggles()
        XCTAssertTrue(migratedEnabled.isEnabled)
        XCTAssertEqual(migratedEnabled.pinnedUtilityIDs, ["speedtest", "fotmob"])
    }

    func testEffectivePinnedIDsFollowRegistrationOrderAndIgnoreUnknownIDs() {
        var state = MenuBarPinningState(isEnabled: true, pinnedUtilityIDs: ["b", "unknown", "a", "b"])
        XCTAssertEqual(state.pinnedUtilityIDs, ["b", "unknown", "a"])

        let effective = state.effectivePinnedIDs(registeredIDs: ["a", "b", "c"])
        XCTAssertEqual(effective, ["a", "b"])

        XCTAssertFalse(state.togglePinned(for: "b"))
        XCTAssertEqual(state.effectivePinnedIDs(registeredIDs: ["a", "b", "c"]), ["a"])
        XCTAssertTrue(state.togglePinned(for: "c"))
        XCTAssertEqual(state.effectivePinnedIDs(registeredIDs: ["a", "b", "c"]), ["a", "c"])

        state.unpinAll()
        XCTAssertTrue(state.pinnedUtilityIDs.isEmpty)
        XCTAssertEqual(state.effectivePinnedIDs(registeredIDs: ["a", "b", "c"]), [])
    }

    func testCodableRoundTrip() throws {
        let original = MenuBarPinningState(isEnabled: true, pinnedUtilityIDs: ["speedtest", "quick-note"])
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(MenuBarPinningState.self, from: data)
        XCTAssertEqual(decoded, original)
    }
}
