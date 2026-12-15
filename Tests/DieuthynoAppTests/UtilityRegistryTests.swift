import AppKit
import DieuthynoCore
import SwiftUI
import XCTest
@testable import DieuthynoApp

// MARK: - Test doubles

/// Lightweight configurable utility used across the DieuthynoApp test suite.
/// It deliberately relies on the protocol-extension defaults for `directActionLabel`,
/// `bridgeBadgeText`, `toggle()`, `performBridgeDirectAction()` and `makeBridgeSummary()`.
@MainActor
final class MockUtility: DieuthynoUtility {
    let descriptor: UtilityDescriptor

    var isEnabled: Bool
    var healthState: UtilityHealthState
    var requiresAccessibilityPermission: Bool
    var onStateChange: (() -> Void)?

    var menuBarTitle: String?
    var menuBarSymbolName: String
    var menuBarImageKey: String?
    var prefersDirectTileAction: Bool
    var statusLineOverride: String?
    var isBusy: Bool
    var onHUDEvent: ((DieuthynoBridgeHUDEvent) -> Void)?

    var statusLine: String { statusLineOverride ?? healthState.statusLabel }

    private(set) var startCount = 0
    private(set) var stopCount = 0
    private(set) var refreshPermissionsCount = 0
    private(set) var performDirectActionCount = 0
    private(set) var pinnedCalls: [Bool] = []

    /// Optional hook executed inside `refreshPermissions()` to simulate a permission change.
    var onRefreshPermissions: (() -> Void)?

    init(
        id: String,
        name: String? = nil,
        shortName: String? = nil,
        symbolName: String = "star",
        isEnabled: Bool = true,
        healthState: UtilityHealthState = .active,
        requiresAccessibilityPermission: Bool = false,
        prefersDirectTileAction: Bool = false,
        isBusy: Bool = false
    ) {
        self.descriptor = UtilityDescriptor(
            id: id,
            name: name ?? "Mock \(id)",
            shortName: shortName ?? id,
            subtitle: "Mock utility",
            symbolName: symbolName
        )
        self.isEnabled = isEnabled
        self.healthState = healthState
        self.requiresAccessibilityPermission = requiresAccessibilityPermission
        self.menuBarSymbolName = symbolName
        self.prefersDirectTileAction = prefersDirectTileAction
        self.isBusy = isBusy
    }

    func start() { startCount += 1 }
    func stop() { stopCount += 1 }

    func refreshPermissions() {
        refreshPermissionsCount += 1
        onRefreshPermissions?()
    }

    func performDirectAction() { performDirectActionCount += 1 }

    func setMenuBarPinned(_ pinned: Bool) { pinnedCalls.append(pinned) }

    func makePopoverView(openSettings: @escaping () -> Void) -> AnyView {
        AnyView(EmptyView())
    }

    func makeSettingsView() -> AnyView {
        AnyView(EmptyView())
    }

    /// Simulates a utility pushing a HUD event through its callback.
    func emitHUD(_ event: DieuthynoBridgeHUDEvent) {
        onHUDEvent?(event)
    }
}

/// Minimal utility that implements only the protocol requirements without defaults overrides.
@MainActor
final class BareUtility: DieuthynoUtility {
    let descriptor = UtilityDescriptor(
        id: "bare",
        name: "Bare Utility",
        shortName: "Bare",
        subtitle: "No overrides",
        symbolName: "circle"
    )
    var isEnabled = true
    var healthState: UtilityHealthState = .active
    var requiresAccessibilityPermission = false
    var onStateChange: (() -> Void)?

    func start() {}
    func stop() {}
    func refreshPermissions() {}
    func makePopoverView(openSettings: @escaping () -> Void) -> AnyView { AnyView(EmptyView()) }
    func makeSettingsView() -> AnyView { AnyView(EmptyView()) }
}

// MARK: - Registry tests

@MainActor
final class UtilityRegistryTests: XCTestCase {
    private struct UpdateEvent: Equatable {
        let id: String?
        let metadataChanged: Bool
    }

    private final class Recorder {
        var stateChangedCount = 0
        var updates: [UpdateEvent] = []
    }

    private func makeRegistry() -> (UtilityRegistry, Recorder) {
        let registry = UtilityRegistry()
        let recorder = Recorder()
        registry.onStateChanged = { recorder.stateChangedCount += 1 }
        registry.onUtilityUpdated = { id, changed in
            recorder.updates.append(UpdateEvent(id: id, metadataChanged: changed))
        }
        return (registry, recorder)
    }

    // MARK: Registration

    func testInitialStateIsEmpty() {
        let registry = UtilityRegistry()
        XCTAssertTrue(registry.entries.isEmpty)
        XCTAssertTrue(registry.utilities.isEmpty)
        XCTAssertEqual(registry.metadataRevision, 0)
        XCTAssertEqual(registry.liveRevision, 0)
        XCTAssertEqual(registry.stateRevision, 0)
        XCTAssertNil(registry.selectedUtilityID)
        XCTAssertNil(registry.selectedUtility)
    }

    func testRegisterAppendsEntryAndBumpsBothRevisions() {
        let (registry, recorder) = makeRegistry()
        let mock = MockUtility(id: "alpha")

        registry.register(mock)

        XCTAssertEqual(registry.entries.map(\.id), ["alpha"])
        XCTAssertTrue(registry.utility(withID: "alpha") === mock)
        XCTAssertEqual(registry.metadataRevision, 1)
        XCTAssertEqual(registry.liveRevision, 1)
        XCTAssertEqual(registry.stateRevision, 1)
        XCTAssertEqual(recorder.stateChangedCount, 1)
        XCTAssertEqual(recorder.updates, [UpdateEvent(id: "alpha", metadataChanged: true)])
        XCTAssertNotNil(mock.onStateChange, "Registry should wire the utility's onStateChange callback")
    }

    func testRegisterDeduplicatesByIDWithoutBumpingRevisions() {
        let (registry, recorder) = makeRegistry()
        let first = MockUtility(id: "alpha")
        let duplicate = MockUtility(id: "alpha", name: "Imposter")

        registry.register(first)
        registry.register(duplicate)

        XCTAssertEqual(registry.entries.count, 1)
        XCTAssertTrue(registry.utility(withID: "alpha") === first)
        XCTAssertEqual(registry.metadataRevision, 1)
        XCTAssertEqual(registry.liveRevision, 1)
        XCTAssertEqual(recorder.stateChangedCount, 1)
        XCTAssertEqual(recorder.updates.count, 1)
        XCTAssertNil(duplicate.onStateChange, "Rejected duplicates must not be wired to the registry")
    }

    func testRegisterPreservesRegistrationOrder() {
        let registry = UtilityRegistry()
        registry.register(MockUtility(id: "c"))
        registry.register(MockUtility(id: "a"))
        registry.register(MockUtility(id: "b"))
        XCTAssertEqual(registry.utilities.map(\.id), ["c", "a", "b"])
        XCTAssertEqual(registry.metadataRevision, 3)
        XCTAssertEqual(registry.liveRevision, 3)
    }

    func testUtilityLookupReturnsNilForUnknownID() {
        let registry = UtilityRegistry()
        registry.register(MockUtility(id: "alpha"))
        XCTAssertNil(registry.utility(withID: "missing"))
    }

    func testSelectedUtilityResolvesFromSelectedID() {
        let registry = UtilityRegistry()
        let mock = MockUtility(id: "alpha")
        registry.register(mock)

        registry.selectedUtilityID = "alpha"
        XCTAssertTrue(registry.selectedUtility === mock)

        registry.selectedUtilityID = "missing"
        XCTAssertNil(registry.selectedUtility)
    }

    func testRegisteredUtilityCapturesDescriptorID() {
        let mock = MockUtility(id: "alpha")
        let entry = RegisteredUtility(utility: mock)
        XCTAssertEqual(entry.id, "alpha")
        XCTAssertTrue(entry.utility === mock)
    }

    // MARK: High-frequency ticks vs. metadata changes

    func testHighFrequencyTickBumpsOnlyLiveRevision() {
        let (registry, recorder) = makeRegistry()
        let mock = MockUtility(id: "alpha")
        registry.register(mock)
        let metadataBefore = registry.metadataRevision
        let liveBefore = registry.liveRevision
        let stateChangedBefore = recorder.stateChangedCount
        recorder.updates.removeAll()

        mock.menuBarTitle = "342 Mbps"
        registry.notifyStateChanged(forUtilityID: "alpha")

        XCTAssertEqual(registry.liveRevision, liveBefore + 1)
        XCTAssertEqual(registry.metadataRevision, metadataBefore)
        XCTAssertEqual(recorder.stateChangedCount, stateChangedBefore)
        XCTAssertEqual(recorder.updates, [UpdateEvent(id: "alpha", metadataChanged: false)])
    }

    func testStatusLineChangeIsTreatedAsHighFrequencyTick() {
        let (registry, recorder) = makeRegistry()
        let mock = MockUtility(id: "alpha")
        registry.register(mock)
        let metadataBefore = registry.metadataRevision
        let liveBefore = registry.liveRevision
        let stateChangedBefore = recorder.stateChangedCount
        recorder.updates.removeAll()

        mock.statusLineOverride = "Downloading 42%"
        mock.isBusy = true
        mock.onStateChange?()

        XCTAssertEqual(registry.liveRevision, liveBefore + 1)
        XCTAssertEqual(registry.metadataRevision, metadataBefore)
        XCTAssertEqual(recorder.stateChangedCount, stateChangedBefore)
        XCTAssertEqual(recorder.updates, [UpdateEvent(id: "alpha", metadataChanged: false)])
    }

    func testRepeatedTicksAccumulateOnlyLiveRevision() {
        let (registry, _) = makeRegistry()
        let mock = MockUtility(id: "alpha")
        registry.register(mock)
        let metadataBefore = registry.metadataRevision
        let liveBefore = registry.liveRevision

        for index in 0..<5 {
            mock.menuBarTitle = "\(index)%"
            mock.onStateChange?()
        }

        XCTAssertEqual(registry.liveRevision, liveBefore + 5)
        XCTAssertEqual(registry.metadataRevision, metadataBefore)
    }

    func testTogglingEnabledBumpsMetadata() {
        let (registry, recorder) = makeRegistry()
        let mock = MockUtility(id: "alpha")
        registry.register(mock)
        let metadataBefore = registry.metadataRevision
        let liveBefore = registry.liveRevision
        let stateChangedBefore = recorder.stateChangedCount
        recorder.updates.removeAll()

        mock.isEnabled = false
        registry.notifyStateChanged(forUtilityID: "alpha")

        XCTAssertEqual(registry.liveRevision, liveBefore + 1)
        XCTAssertEqual(registry.metadataRevision, metadataBefore + 1)
        XCTAssertEqual(recorder.stateChangedCount, stateChangedBefore + 1)
        XCTAssertEqual(recorder.updates, [UpdateEvent(id: "alpha", metadataChanged: true)])
    }

    func testHealthStateChangeBumpsMetadata() {
        let (registry, recorder) = makeRegistry()
        let mock = MockUtility(id: "alpha")
        registry.register(mock)
        let metadataBefore = registry.metadataRevision
        let liveBefore = registry.liveRevision
        recorder.updates.removeAll()

        mock.healthState = .error("Boom")
        mock.onStateChange?()

        XCTAssertEqual(registry.liveRevision, liveBefore + 1)
        XCTAssertEqual(registry.metadataRevision, metadataBefore + 1)
        XCTAssertEqual(recorder.updates, [UpdateEvent(id: "alpha", metadataChanged: true)])
    }

    func testHealthStateAssociatedValueChangeBumpsMetadata() {
        let (registry, _) = makeRegistry()
        let mock = MockUtility(id: "alpha", healthState: .needsPermission("Grant Access"))
        registry.register(mock)
        let metadataBefore = registry.metadataRevision

        mock.healthState = .needsPermission("Grant Screen Recording")
        mock.onStateChange?()

        XCTAssertEqual(registry.metadataRevision, metadataBefore + 1)
    }

    func testMenuBarSymbolChangeBumpsMetadata() {
        let (registry, recorder) = makeRegistry()
        let mock = MockUtility(id: "alpha", symbolName: "bolt")
        registry.register(mock)
        let metadataBefore = registry.metadataRevision
        let liveBefore = registry.liveRevision
        recorder.updates.removeAll()

        mock.menuBarSymbolName = "bolt.fill"
        mock.onStateChange?()

        XCTAssertEqual(registry.liveRevision, liveBefore + 1)
        XCTAssertEqual(registry.metadataRevision, metadataBefore + 1)
        XCTAssertEqual(recorder.updates, [UpdateEvent(id: "alpha", metadataChanged: true)])
    }

    func testMenuBarImageKeyChangeBumpsMetadata() {
        let (registry, recorder) = makeRegistry()
        let mock = MockUtility(id: "alpha")
        registry.register(mock)
        let metadataBefore = registry.metadataRevision
        let liveBefore = registry.liveRevision
        recorder.updates.removeAll()

        mock.menuBarImageKey = "crest-v1"
        mock.onStateChange?()

        XCTAssertEqual(registry.liveRevision, liveBefore + 1)
        XCTAssertEqual(registry.metadataRevision, metadataBefore + 1)
        XCTAssertEqual(recorder.updates, [UpdateEvent(id: "alpha", metadataChanged: true)])
    }

    func testMetadataChangeIsOnlyReportedOnce() {
        let (registry, _) = makeRegistry()
        let mock = MockUtility(id: "alpha")
        registry.register(mock)

        mock.isEnabled = false
        mock.onStateChange?()
        let metadataAfterChange = registry.metadataRevision

        // Same fingerprint again → plain tick.
        mock.onStateChange?()
        XCTAssertEqual(registry.metadataRevision, metadataAfterChange)
    }

    func testNotifyWithoutIDDetectsMetadataChangesAcrossAllUtilities() {
        let (registry, recorder) = makeRegistry()
        let a = MockUtility(id: "a")
        let b = MockUtility(id: "b")
        registry.register(a)
        registry.register(b)
        let metadataBefore = registry.metadataRevision
        recorder.updates.removeAll()

        b.isEnabled = false
        registry.notifyStateChanged()

        XCTAssertEqual(registry.metadataRevision, metadataBefore + 1)
        XCTAssertEqual(recorder.updates, [UpdateEvent(id: nil, metadataChanged: true)])

        // Nothing changed now → global tick only.
        registry.notifyStateChanged()
        XCTAssertEqual(registry.metadataRevision, metadataBefore + 1)
        XCTAssertEqual(recorder.updates.last, UpdateEvent(id: nil, metadataChanged: false))
    }

    func testForceMetadataBumpAlwaysBumpsMetadata() {
        let (registry, recorder) = makeRegistry()
        registry.register(MockUtility(id: "alpha"))
        let metadataBefore = registry.metadataRevision
        let stateChangedBefore = recorder.stateChangedCount

        registry.notifyStateChanged(forUtilityID: "alpha", forceMetadataBump: true)

        XCTAssertEqual(registry.metadataRevision, metadataBefore + 1)
        XCTAssertEqual(recorder.stateChangedCount, stateChangedBefore + 1)
    }

    func testNotifyForUnknownIDReportsNoMetadataChange() {
        let (registry, recorder) = makeRegistry()
        registry.register(MockUtility(id: "alpha"))
        let metadataBefore = registry.metadataRevision
        let liveBefore = registry.liveRevision
        recorder.updates.removeAll()

        registry.notifyStateChanged(forUtilityID: "ghost")

        XCTAssertEqual(registry.liveRevision, liveBefore + 1)
        XCTAssertEqual(registry.metadataRevision, metadataBefore)
        XCTAssertEqual(recorder.updates, [UpdateEvent(id: "ghost", metadataChanged: false)])
    }

    // MARK: Lifecycle fan-out

    func testStartAllStartsEveryUtilityAndBumpsMetadata() {
        let (registry, recorder) = makeRegistry()
        let a = MockUtility(id: "a")
        let b = MockUtility(id: "b")
        registry.register(a)
        registry.register(b)
        let metadataBefore = registry.metadataRevision
        let liveBefore = registry.liveRevision
        let stateChangedBefore = recorder.stateChangedCount
        recorder.updates.removeAll()

        registry.startAll()

        XCTAssertEqual(a.startCount, 1)
        XCTAssertEqual(b.startCount, 1)
        XCTAssertEqual(registry.metadataRevision, metadataBefore + 1)
        XCTAssertEqual(registry.liveRevision, liveBefore + 1)
        XCTAssertEqual(recorder.stateChangedCount, stateChangedBefore + 1)
        XCTAssertEqual(recorder.updates, [UpdateEvent(id: nil, metadataChanged: true)])
    }

    func testStopAllStopsEveryUtilityAndBumpsMetadata() {
        let (registry, recorder) = makeRegistry()
        let a = MockUtility(id: "a")
        let b = MockUtility(id: "b")
        registry.register(a)
        registry.register(b)
        let metadataBefore = registry.metadataRevision
        recorder.updates.removeAll()

        registry.stopAll()

        XCTAssertEqual(a.stopCount, 1)
        XCTAssertEqual(b.stopCount, 1)
        XCTAssertEqual(a.startCount, 0)
        XCTAssertEqual(registry.metadataRevision, metadataBefore + 1)
        XCTAssertEqual(recorder.updates, [UpdateEvent(id: nil, metadataChanged: true)])
    }

    func testRefreshAllPermissionsDoesNotBumpMetadataWhenNothingChanged() {
        let (registry, recorder) = makeRegistry()
        let a = MockUtility(id: "a")
        let b = MockUtility(id: "b")
        registry.register(a)
        registry.register(b)
        let metadataBefore = registry.metadataRevision
        let liveBefore = registry.liveRevision
        let stateChangedBefore = recorder.stateChangedCount
        recorder.updates.removeAll()

        registry.refreshAllPermissions()

        XCTAssertEqual(a.refreshPermissionsCount, 1)
        XCTAssertEqual(b.refreshPermissionsCount, 1)
        XCTAssertEqual(registry.liveRevision, liveBefore + 1)
        XCTAssertEqual(registry.metadataRevision, metadataBefore)
        XCTAssertEqual(recorder.stateChangedCount, stateChangedBefore)
        XCTAssertEqual(recorder.updates, [UpdateEvent(id: nil, metadataChanged: false)])
    }

    func testRefreshAllPermissionsBumpsMetadataWhenHealthChanges() {
        let (registry, recorder) = makeRegistry()
        let mock = MockUtility(id: "alpha", requiresAccessibilityPermission: true)
        registry.register(mock)
        mock.onRefreshPermissions = { [unowned mock] in
            mock.healthState = .needsPermission("Accessibility access needed")
        }
        let metadataBefore = registry.metadataRevision
        recorder.updates.removeAll()

        registry.refreshAllPermissions()

        XCTAssertEqual(registry.metadataRevision, metadataBefore + 1)
        XCTAssertEqual(recorder.updates, [UpdateEvent(id: nil, metadataChanged: true)])
        XCTAssertTrue(registry.needsAttention)
    }

    // MARK: Aggregates

    func testActiveUtilitiesCountCountsOnlyHealthyActive() {
        let registry = UtilityRegistry()
        registry.register(MockUtility(id: "a", healthState: .active))
        registry.register(MockUtility(id: "b", healthState: .active))
        registry.register(MockUtility(id: "c", isEnabled: false, healthState: .disabled))
        registry.register(MockUtility(id: "d", healthState: .needsPermission("Grant")))
        registry.register(MockUtility(id: "e", healthState: .error("Boom")))

        XCTAssertEqual(registry.activeUtilitiesCount, 2)
    }

    func testNeedsAttentionReflectsPermissionAndErrorStates() {
        let registry = UtilityRegistry()
        let healthy = MockUtility(id: "a", healthState: .active)
        let off = MockUtility(id: "b", isEnabled: false, healthState: .disabled)
        registry.register(healthy)
        registry.register(off)
        XCTAssertFalse(registry.needsAttention)

        registry.register(MockUtility(id: "c", healthState: .needsPermission("Grant")))
        XCTAssertTrue(registry.needsAttention)
    }

    func testNeedsAttentionForErrorState() {
        let registry = UtilityRegistry()
        registry.register(MockUtility(id: "a", healthState: .error("Boom")))
        XCTAssertTrue(registry.needsAttention)
    }

    func testRequiresAccessibilityPermissionOnlyWhenEnabledAndRequired() {
        let registry = UtilityRegistry()
        XCTAssertFalse(registry.requiresAccessibilityPermission)

        let disabledRequiring = MockUtility(
            id: "a",
            isEnabled: false,
            healthState: .disabled,
            requiresAccessibilityPermission: true
        )
        let enabledNotRequiring = MockUtility(id: "b")
        registry.register(disabledRequiring)
        registry.register(enabledNotRequiring)
        XCTAssertFalse(registry.requiresAccessibilityPermission)

        disabledRequiring.isEnabled = true
        XCTAssertTrue(registry.requiresAccessibilityPermission)
    }

    func testStatusSummaryWithNoUtilities() {
        XCTAssertEqual(UtilityRegistry().statusSummary, "dieuthyno — No utilities active")
    }

    func testStatusSummaryWithNoActiveUtilities() {
        let registry = UtilityRegistry()
        registry.register(MockUtility(id: "a", isEnabled: false, healthState: .disabled))
        XCTAssertEqual(registry.statusSummary, "dieuthyno — No utilities active")
    }

    func testStatusSummaryListsActiveShortNames() {
        let registry = UtilityRegistry()
        registry.register(MockUtility(id: "a", shortName: "Snap"))
        registry.register(MockUtility(id: "b", shortName: "Off", isEnabled: false, healthState: .disabled))
        registry.register(MockUtility(id: "c", shortName: "Awake"))
        XCTAssertEqual(registry.statusSummary, "dieuthyno — Snap, Awake active")
    }

    func testStatusSummaryPrioritisesFirstAttentionUtility() {
        let registry = UtilityRegistry()
        registry.register(MockUtility(id: "a", shortName: "Snap"))
        registry.register(MockUtility(id: "b", shortName: "Keys", healthState: .needsPermission("Needs Accessibility")))
        registry.register(MockUtility(id: "c", shortName: "Awake", healthState: .error("Failed")))
        XCTAssertEqual(registry.statusSummary, "dieuthyno — Keys: Needs Accessibility")
    }

    // MARK: Protocol defaults

    func testBridgeSummaryForActiveUtility() {
        let mock = MockUtility(id: "alpha", name: "Alpha Tool", shortName: "Alpha", symbolName: "star")
        mock.menuBarTitle = "80%"

        let summary = mock.makeBridgeSummary()

        XCTAssertEqual(summary.id, "alpha")
        XCTAssertEqual(summary.name, "Alpha Tool")
        XCTAssertEqual(summary.shortName, "Alpha")
        XCTAssertEqual(summary.symbolName, "star")
        XCTAssertTrue(summary.isEnabled)
        XCTAssertEqual(summary.health, .active)
        XCTAssertEqual(summary.healthLabel, "Active")
        XCTAssertEqual(summary.statusText, "Active")
        XCTAssertEqual(summary.badgeText, "80%")
        XCTAssertNil(summary.directActionLabel)
        XCTAssertTrue(summary.canToggle)
        XCTAssertFalse(summary.isBusy)
    }

    func testBridgeSummaryForDisabledUtility() {
        let mock = MockUtility(id: "alpha", isEnabled: false, healthState: .disabled)
        let summary = mock.makeBridgeSummary()

        XCTAssertFalse(summary.isEnabled)
        XCTAssertEqual(summary.health, .disabled)
        XCTAssertEqual(summary.healthLabel, "Off")
        XCTAssertEqual(summary.statusText, "Off")
        XCTAssertNil(summary.badgeText)
    }

    func testBridgeSummaryForNeedsPermissionUtility() {
        let mock = MockUtility(id: "alpha", healthState: .needsPermission("Grant Accessibility"))
        let summary = mock.makeBridgeSummary()

        XCTAssertEqual(summary.health, .needsPermission)
        XCTAssertTrue(summary.health.needsAttention)
        XCTAssertEqual(summary.healthLabel, "Grant Accessibility")
        XCTAssertEqual(summary.statusText, "Grant Accessibility")
    }

    func testBridgeSummaryForErrorUtility() {
        let mock = MockUtility(id: "alpha", healthState: .error("Helper crashed"))
        let summary = mock.makeBridgeSummary()

        XCTAssertEqual(summary.health, .error)
        XCTAssertTrue(summary.health.needsAttention)
        XCTAssertEqual(summary.healthLabel, "Helper crashed")
        XCTAssertEqual(summary.statusText, "Helper crashed")
    }

    func testBridgeSummaryUsesStatusLineSymbolOverrideAndBusyFlag() {
        let mock = MockUtility(id: "alpha", symbolName: "star", isBusy: true)
        mock.statusLineOverride = "Running 42%"
        mock.menuBarSymbolName = "star.fill"

        let summary = mock.makeBridgeSummary()

        XCTAssertEqual(summary.statusText, "Running 42%")
        XCTAssertEqual(summary.healthLabel, "Active")
        XCTAssertEqual(summary.symbolName, "star.fill")
        XCTAssertTrue(summary.isBusy)
    }

    func testPrefersDirectTileActionProducesDirectActionLabelWhenEnabled() {
        let enabled = MockUtility(id: "a", prefersDirectTileAction: true)
        XCTAssertEqual(enabled.directActionLabel, "Open")
        XCTAssertEqual(enabled.makeBridgeSummary().directActionLabel, "Open")

        let disabled = MockUtility(
            id: "b",
            isEnabled: false,
            healthState: .disabled,
            prefersDirectTileAction: true
        )
        XCTAssertNil(disabled.directActionLabel)
        XCTAssertNil(disabled.makeBridgeSummary().directActionLabel)

        let regular = MockUtility(id: "c", prefersDirectTileAction: false)
        XCTAssertNil(regular.directActionLabel)
    }

    func testBridgeBadgeTextDefaultsToMenuBarTitle() {
        let mock = MockUtility(id: "alpha")
        XCTAssertNil(mock.bridgeBadgeText)
        mock.menuBarTitle = "12 Mbps"
        XCTAssertEqual(mock.bridgeBadgeText, "12 Mbps")
    }

    func testDefaultToggleFlipsEnabledState() {
        let mock = MockUtility(id: "alpha")
        mock.toggle()
        XCTAssertFalse(mock.isEnabled)
        mock.toggle()
        XCTAssertTrue(mock.isEnabled)
    }

    func testBridgeDirectActionDelegatesToPerformDirectAction() {
        let mock = MockUtility(id: "alpha")
        mock.performBridgeDirectAction()
        XCTAssertEqual(mock.performDirectActionCount, 1)
        mock.performDirectAction()
        XCTAssertEqual(mock.performDirectActionCount, 2)
    }

    func testIDProxiesDescriptorID() {
        XCTAssertEqual(MockUtility(id: "alpha").id, "alpha")
    }

    func testBareUtilityUsesProtocolDefaults() {
        let bare = BareUtility()

        XCTAssertNil(bare.menuBarTitle)
        XCTAssertEqual(bare.menuBarSymbolName, "circle")
        XCTAssertNil(bare.menuBarImage)
        XCTAssertNil(bare.menuBarImageKey)
        XCTAssertFalse(bare.prefersDirectTileAction)
        XCTAssertEqual(bare.statusLine, "Active")
        XCTAssertNil(bare.bridgeBadgeText)
        XCTAssertNil(bare.directActionLabel)
        XCTAssertFalse(bare.isBusy)
        bare.setMenuBarPinned(true)
        bare.performDirectAction()
        bare.performBridgeDirectAction()
    }

    func testBareUtilityDefaultHUDCallbackIsInertNoOp() {
        let bare = BareUtility()
        XCTAssertNil(bare.onHUDEvent)
        bare.onHUDEvent = { _ in XCTFail("Default onHUDEvent storage must be a no-op") }
        XCTAssertNil(bare.onHUDEvent)
    }

    func testHUDEventCallbackRoutesThroughUtility() {
        let mock = MockUtility(id: "alpha")
        var received: [DieuthynoBridgeHUDEvent] = []
        mock.onHUDEvent = { received.append($0) }

        let event = DieuthynoBridgeHUDEvent(
            id: "evt-1",
            utilityID: "alpha",
            title: "Alpha",
            subtitle: "On",
            symbolName: "star"
        )
        mock.emitHUD(event)
        mock.emitHUD(event)

        XCTAssertEqual(received, [event, event])
    }

    func testHUDEventWithoutCallbackIsDropped() {
        let mock = MockUtility(id: "alpha")
        XCTAssertNil(mock.onHUDEvent)
        mock.emitHUD(
            DieuthynoBridgeHUDEvent(utilityID: "alpha", title: "t", subtitle: "s", symbolName: "star")
        )
    }

    func testMenuBarPinnedCallsAreRecorded() {
        let mock = MockUtility(id: "alpha")
        mock.setMenuBarPinned(true)
        mock.setMenuBarPinned(false)
        XCTAssertEqual(mock.pinnedCalls, [true, false])
    }

    func testPopoverAndSettingsViewsAreConstructible() {
        let mock = MockUtility(id: "alpha")
        _ = mock.makePopoverView(openSettings: {})
        _ = mock.makeSettingsView()
    }
}
