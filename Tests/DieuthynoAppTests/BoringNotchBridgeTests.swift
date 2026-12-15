import Defaults
import Foundation
import DieuthynoCore
import XCTest
@testable import DieuthynoApp
@testable import DieuthynoNotch

@MainActor
final class BoringNotchBridgeTests: XCTestCase {
    private var savedIntegration = true
    private var savedHUDToasts = true

    private var registry: UtilityRegistry!
    private var updateManager: AppUpdateManager!
    private var bridge: BoringNotchBridge!

    private var openUtilityBarCount = 0
    private var openedSettingsIDs: [String?] = []
    private var presenceChanges: [Bool] = []

    private var manager: DieuthynoManager { DieuthynoManager.shared }

    // MARK: Lifecycle

    override func setUp() async throws {
        try await super.setUp()

        savedIntegration = Defaults[.enableDieuthynoIntegration]
        savedHUDToasts = Defaults[.showDieuthynoHUDToasts]
        Defaults[.enableDieuthynoIntegration] = true
        Defaults[.showDieuthynoHUDToasts] = true
        // Let any Defaults-publisher side effects from the writes above drain before starting from a clean slate.
        await settle()
        manager.stop()
        manager.inProcessCommandHandler = nil
        manager.notchState.activeHUDToast = nil

        openUtilityBarCount = 0
        openedSettingsIDs = []
        presenceChanges = []

        registry = UtilityRegistry()
        updateManager = AppUpdateManager()
        bridge = BoringNotchBridge(
            registry: registry,
            updateManager: updateManager,
            onOpenUtilityBar: { [weak self] in
                self?.openUtilityBarCount += 1
            },
            onOpenSettings: { [weak self] utilityID in
                self?.openedSettingsIDs.append(utilityID)
            }
        )
        bridge.onBoringNotchPresenceChanged = { [weak self] active in
            self?.presenceChanges.append(active)
        }
    }

    override func tearDown() async throws {
        bridge?.stop()
        Defaults[.enableDieuthynoIntegration] = savedIntegration
        Defaults[.showDieuthynoHUDToasts] = savedHUDToasts
        await settle()
        manager.stop()
        manager.inProcessCommandHandler = nil
        manager.notchState.activeHUDToast = nil

        bridge = nil
        updateManager = nil
        registry = nil
        try await super.tearDown()
    }

    private func settle() async {
        try? await Task.sleep(for: .milliseconds(100))
    }

    private func waitUntil(timeout: TimeInterval = 3, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    /// Starts the bridge, the in-process Notch manager and marks the integrated Notch active.
    private func bringUpIntegration() {
        bridge.start()
        manager.startIfEnabled()
        bridge.setIntegratedNotchActive(true)
    }

    private func makeHUDEvent(id: String = "hud-1", duration: TimeInterval = 2) -> DieuthynoBridgeHUDEvent {
        DieuthynoBridgeHUDEvent(
            id: id,
            utilityID: "alpha",
            title: "Alpha",
            subtitle: "On",
            symbolName: "star",
            accent: .green,
            duration: duration
        )
    }

    // MARK: Presence and snapshots

    func testInitialState() {
        XCTAssertFalse(bridge.isIntegratedNotchActive)
        XCTAssertFalse(bridge.isBoringNotchRunning)
        XCTAssertNil(manager.inProcessCommandHandler)
        XCTAssertNil(manager.snapshot)
    }

    func testStartInstallsCommandHandler() {
        bridge.start()
        XCTAssertNotNil(manager.inProcessCommandHandler)
    }

    func testStartDoesNotPublishUntilNotchIsActive() {
        registry.register(MockUtility(id: "alpha"))

        bridge.start()
        manager.startIfEnabled()

        XCTAssertNil(manager.snapshot)
        XCTAssertFalse(manager.isConnected)
    }

    func testSetIntegratedNotchActiveNotifiesPresenceAndPublishesSnapshot() throws {
        registry.register(MockUtility(id: "alpha", name: "Alpha Tool", shortName: "Alpha"))
        registry.register(MockUtility(id: "beta", isEnabled: false, healthState: .disabled))

        bringUpIntegration()

        XCTAssertEqual(presenceChanges, [true])
        XCTAssertTrue(bridge.isIntegratedNotchActive)
        XCTAssertTrue(bridge.isBoringNotchRunning)

        let snapshot = try XCTUnwrap(manager.snapshot)
        XCTAssertTrue(snapshot.isRunning)
        XCTAssertEqual(snapshot.schemaVersion, DieuthynoBridgeConstants.schemaVersion)
        XCTAssertEqual(snapshot.pid, ProcessInfo.processInfo.processIdentifier)
        XCTAssertEqual(snapshot.utilities.map(\.id), ["alpha", "beta"])
        XCTAssertEqual(snapshot.utilities.first?.name, "Alpha Tool")
        XCTAssertEqual(snapshot.utilities.first?.health, .active)
        XCTAssertEqual(snapshot.utilities.last?.health, .disabled)
        XCTAssertEqual(snapshot.activeUtilitiesCount, 1)
        XCTAssertFalse(snapshot.needsAttention)
        XCTAssertFalse(snapshot.hasUpdate)
        XCTAssertNil(snapshot.updateShortSha)
        XCTAssertNil(snapshot.batteryLimit)
        XCTAssertNil(snapshot.speedtest)

        XCTAssertTrue(manager.isConnected)
        XCTAssertTrue(manager.notchState.isConnected)
        XCTAssertFalse(manager.notchState.needsAttention)
        XCTAssertEqual(manager.utilities.map(\.id), ["alpha", "beta"])
    }

    func testPresenceCallbackFiresOnlyOnChanges() {
        bridge.start()

        bridge.setIntegratedNotchActive(true)
        bridge.setIntegratedNotchActive(true)
        bridge.setIntegratedNotchActive(false)
        bridge.setIntegratedNotchActive(false)
        bridge.setIntegratedNotchActive(true)

        XCTAssertEqual(presenceChanges, [true, false, true])
    }

    func testPresenceCallbackFiresEvenWhenBridgeNotStarted() {
        bridge.setIntegratedNotchActive(true)

        XCTAssertEqual(presenceChanges, [true])
        XCTAssertTrue(bridge.isBoringNotchRunning)
        XCTAssertNil(manager.snapshot, "Nothing is published while the bridge is stopped")
    }

    func testSnapshotReflectsAttentionStateAndHidesNotchUtilityFromManager() throws {
        registry.register(MockUtility(id: "alpha", healthState: .needsPermission("Grant Accessibility")))
        registry.register(MockUtility(id: "notch", shortName: "Notch"))

        bringUpIntegration()

        let snapshot = try XCTUnwrap(manager.snapshot)
        XCTAssertTrue(snapshot.needsAttention)
        XCTAssertEqual(snapshot.activeUtilitiesCount, 1)
        XCTAssertEqual(snapshot.utilities.map(\.id), ["alpha", "notch"])
        XCTAssertTrue(manager.notchState.needsAttention)
        XCTAssertEqual(manager.utilities.map(\.id), ["alpha"], "DieuthynoManager hides the notch utility itself")
    }

    func testPublishStateImmediateRefreshesSnapshotWithLatestUtilityState() throws {
        let mock = MockUtility(id: "alpha")
        registry.register(mock)
        bringUpIntegration()
        XCTAssertNil(try XCTUnwrap(manager.snapshot).utilities.first?.badgeText)

        mock.menuBarTitle = "80%"
        bridge.publishState(immediate: true)

        XCTAssertEqual(manager.snapshot?.utilities.first?.badgeText, "80%")
    }

    func testThrottledPublishEventuallyDeliversLatestState() async {
        let mock = MockUtility(id: "alpha")
        registry.register(mock)
        bringUpIntegration()

        mock.menuBarTitle = "55%"
        bridge.publishState()

        let delivered = await waitUntil { manager.snapshot?.utilities.first?.badgeText == "55%" }
        XCTAssertTrue(delivered)
    }

    func testPublishStateIsNoOpWhenNotchIsInactive() {
        registry.register(MockUtility(id: "alpha"))
        bridge.start()

        bridge.publishState(immediate: true)
        bridge.publishState()

        XCTAssertNil(manager.snapshot)
    }

    func testDisabledIntegrationPublishesNothing() async {
        registry.register(MockUtility(id: "alpha"))
        Defaults[.enableDieuthynoIntegration] = false
        await settle()

        bringUpIntegration()

        XCTAssertNil(manager.snapshot)
        XCTAssertFalse(manager.isConnected)
        XCTAssertTrue(manager.utilities.isEmpty)
        XCTAssertFalse(manager.notchState.isConnected)
    }

    // MARK: Incoming commands

    func testToggleUtilityCommandTogglesMockAndRepublishes() throws {
        let mock = MockUtility(id: "alpha")
        registry.register(mock)
        bringUpIntegration()
        XCTAssertEqual(try XCTUnwrap(manager.snapshot).utilities.first?.isEnabled, true)

        manager.toggleUtility(id: "alpha")

        XCTAssertFalse(mock.isEnabled)
        XCTAssertEqual(manager.snapshot?.utilities.first?.isEnabled, false)

        manager.toggleUtility(id: "alpha")
        XCTAssertTrue(mock.isEnabled)
        XCTAssertEqual(manager.snapshot?.utilities.first?.isEnabled, true)
    }

    func testToggleUtilityCommandOnlyAffectsTargetUtility() {
        let alpha = MockUtility(id: "alpha")
        let beta = MockUtility(id: "beta")
        registry.register(alpha)
        registry.register(beta)
        bridge.start()

        manager.toggleUtility(id: "beta")

        XCTAssertTrue(alpha.isEnabled)
        XCTAssertFalse(beta.isEnabled)
    }

    func testToggleUnknownUtilityIsIgnored() {
        let mock = MockUtility(id: "alpha")
        registry.register(mock)
        bridge.start()

        manager.toggleUtility(id: "ghost")

        XCTAssertTrue(mock.isEnabled)
    }

    func testSetUtilityEnabledCommandRoutesToMock() {
        let mock = MockUtility(id: "alpha")
        registry.register(mock)
        bridge.start()

        manager.setUtilityEnabled(id: "alpha", enabled: false)
        XCTAssertFalse(mock.isEnabled)

        manager.setUtilityEnabled(id: "alpha", enabled: false)
        XCTAssertFalse(mock.isEnabled, "Setting the same value is idempotent, unlike toggle")

        manager.setUtilityEnabled(id: "alpha", enabled: true)
        XCTAssertTrue(mock.isEnabled)
    }

    func testSetUtilityEnabledWithoutEnabledFlagIsIgnored() throws {
        let mock = MockUtility(id: "alpha")
        registry.register(mock)
        bridge.start()
        let handler = try XCTUnwrap(manager.inProcessCommandHandler)

        handler(DieuthynoBridgeCommand(action: .setUtilityEnabled, utilityID: "alpha"))

        XCTAssertTrue(mock.isEnabled)
    }

    func testPerformDirectActionCommandRoutesToMock() {
        let alpha = MockUtility(id: "alpha", prefersDirectTileAction: true)
        let beta = MockUtility(id: "beta")
        registry.register(alpha)
        registry.register(beta)
        bridge.start()

        manager.performDirectAction(utilityID: "alpha")

        XCTAssertEqual(alpha.performDirectActionCount, 1)
        XCTAssertEqual(beta.performDirectActionCount, 0)

        manager.performDirectAction(utilityID: "ghost")
        XCTAssertEqual(alpha.performDirectActionCount, 1)
    }

    func testOpenUtilityBarCommandInvokesCallback() {
        bridge.start()

        manager.openUtilityBar()
        manager.openUtilityBar()

        XCTAssertEqual(openUtilityBarCount, 2)
        XCTAssertTrue(openedSettingsIDs.isEmpty)
    }

    func testOpenSettingsCommandForwardsUtilityID() {
        bridge.start()

        manager.openSettings(utilityID: "alpha")
        manager.openSettings()

        XCTAssertEqual(openedSettingsIDs, ["alpha", nil])
        XCTAssertEqual(openUtilityBarCount, 0)
    }

    func testRequestSyncCommandPublishesSnapshot() throws {
        registry.register(MockUtility(id: "alpha"))
        bringUpIntegration()
        manager.stop()
        XCTAssertNil(manager.snapshot)
        manager.startIfEnabled()

        // `startIfEnabled` asks the host for a sync, which the bridge answers with a fresh snapshot.
        let snapshot = try XCTUnwrap(manager.snapshot)
        XCTAssertEqual(snapshot.utilities.map(\.id), ["alpha"])
    }

    func testCommandsWithUnsupportedSchemaVersionAreIgnored() throws {
        let mock = MockUtility(id: "alpha")
        registry.register(mock)
        bridge.start()
        let handler = try XCTUnwrap(manager.inProcessCommandHandler)

        handler(DieuthynoBridgeCommand(schemaVersion: 999, action: .toggleUtility, utilityID: "alpha"))
        handler(DieuthynoBridgeCommand(schemaVersion: 999, action: .openUtilityBar))

        XCTAssertTrue(mock.isEnabled)
        XCTAssertEqual(openUtilityBarCount, 0)
    }

    func testBatteryAndUpdateCommandsAreNoOpsWithoutMatchingUtilities() {
        let mock = MockUtility(id: "alpha")
        registry.register(mock)
        bridge.start()

        manager.setBatteryLimit(80)
        manager.toggleBatteryTopUp()
        manager.installBatteryHelper()
        manager.installUpdate()

        XCTAssertTrue(mock.isEnabled)
        XCTAssertEqual(updateManager.status, .idle)
        XCTAssertFalse(updateManager.isBusy)
    }

    func testCommandsAreDroppedWhenIntegrationIsDisabled() async {
        let mock = MockUtility(id: "alpha")
        registry.register(mock)
        bridge.start()
        Defaults[.enableDieuthynoIntegration] = false
        await settle()

        manager.toggleUtility(id: "alpha")
        manager.openUtilityBar()

        XCTAssertTrue(mock.isEnabled)
        XCTAssertEqual(openUtilityBarCount, 0)
    }

    func testCommandsAreDroppedBeforeStartAndAfterStop() {
        let mock = MockUtility(id: "alpha")
        registry.register(mock)

        manager.toggleUtility(id: "alpha")
        XCTAssertTrue(mock.isEnabled, "No handler installed before start()")

        bridge.start()
        manager.toggleUtility(id: "alpha")
        XCTAssertFalse(mock.isEnabled)

        bridge.stop()
        manager.toggleUtility(id: "alpha")
        XCTAssertFalse(mock.isEnabled, "Handler removed by stop(); the second toggle must not reach the mock")
    }

    // MARK: HUD events

    func testEmitHUDEventSetsActiveToast() {
        bringUpIntegration()
        let event = makeHUDEvent()

        bridge.emitHUDEvent(event)

        XCTAssertEqual(manager.notchState.activeHUDToast, event)
    }

    func testNewHUDEventReplacesPreviousToast() {
        bringUpIntegration()

        bridge.emitHUDEvent(makeHUDEvent(id: "first"))
        bridge.emitHUDEvent(makeHUDEvent(id: "second"))

        XCTAssertEqual(manager.notchState.activeHUDToast?.id, "second")
    }

    func testDismissHUDToastClearsActiveToast() {
        bringUpIntegration()
        bridge.emitHUDEvent(makeHUDEvent())
        XCTAssertNotNil(manager.notchState.activeHUDToast)

        manager.dismissHUDToast()

        XCTAssertNil(manager.notchState.activeHUDToast)
    }

    func testHUDEventIgnoredWhenToastsAreDisabled() {
        bringUpIntegration()
        Defaults[.showDieuthynoHUDToasts] = false

        bridge.emitHUDEvent(makeHUDEvent())

        XCTAssertNil(manager.notchState.activeHUDToast)
    }

    func testHUDEventIgnoredWhenNotchIsInactive() {
        bridge.start()
        manager.startIfEnabled()

        bridge.emitHUDEvent(makeHUDEvent())

        XCTAssertNil(manager.notchState.activeHUDToast)
    }

    func testHUDEventIgnoredWhenBridgeIsNotStarted() {
        manager.startIfEnabled()
        bridge.setIntegratedNotchActive(true)

        bridge.emitHUDEvent(makeHUDEvent())

        XCTAssertNil(manager.notchState.activeHUDToast)
    }

    func testHUDEventIgnoredWhenManagerIsNotStarted() {
        bridge.start()
        bridge.setIntegratedNotchActive(true)

        bridge.emitHUDEvent(makeHUDEvent())

        XCTAssertNil(manager.notchState.activeHUDToast)
    }

    func testHUDEventIgnoredWhenIntegrationIsDisabled() async {
        bringUpIntegration()
        Defaults[.enableDieuthynoIntegration] = false
        await settle()

        bridge.emitHUDEvent(makeHUDEvent())

        XCTAssertNil(manager.notchState.activeHUDToast)
    }

    // MARK: Stop

    func testStopClearsHandlerSnapshotAndToast() {
        registry.register(MockUtility(id: "alpha"))
        bringUpIntegration()
        bridge.emitHUDEvent(makeHUDEvent())
        XCTAssertNotNil(manager.inProcessCommandHandler)
        XCTAssertNotNil(manager.snapshot)
        XCTAssertNotNil(manager.notchState.activeHUDToast)

        bridge.stop()

        XCTAssertNil(manager.inProcessCommandHandler)
        XCTAssertNil(manager.snapshot)
        XCTAssertFalse(manager.isConnected)
        XCTAssertFalse(manager.notchState.isConnected)
        XCTAssertNil(manager.notchState.activeHUDToast)
        XCTAssertTrue(manager.utilities.isEmpty)
    }

    func testStopWithoutStartIsNoOp() {
        let sentinel: (DieuthynoBridgeCommand) -> Void = { _ in }
        manager.inProcessCommandHandler = sentinel

        bridge.stop()

        XCTAssertNotNil(manager.inProcessCommandHandler, "A bridge that never started must not clear another handler")
    }

    func testStopIsIdempotentAndEmitAfterStopIsIgnored() {
        bringUpIntegration()

        bridge.stop()
        bridge.stop()
        bridge.emitHUDEvent(makeHUDEvent())
        bridge.publishState(immediate: true)

        XCTAssertNil(manager.notchState.activeHUDToast)
        XCTAssertNil(manager.snapshot)
    }

    func testManagerStopClearsLiveSnapshotWhileBridgeStaysStarted() {
        registry.register(MockUtility(id: "alpha"))
        bringUpIntegration()
        XCTAssertNotNil(manager.snapshot)

        manager.stop()

        XCTAssertNil(manager.snapshot)
        XCTAssertFalse(manager.isConnected)
        XCTAssertNotNil(manager.inProcessCommandHandler, "Handler is owned by the bridge")
    }

    func testBridgeCanRestartAfterStop() throws {
        registry.register(MockUtility(id: "alpha"))
        bringUpIntegration()
        bridge.stop()
        XCTAssertNil(manager.snapshot)

        bridge.start()
        manager.startIfEnabled()

        XCTAssertNotNil(manager.inProcessCommandHandler)
        let snapshot = try XCTUnwrap(manager.snapshot, "Notch is still active, so start() republishes")
        XCTAssertEqual(snapshot.utilities.map(\.id), ["alpha"])
    }
}
