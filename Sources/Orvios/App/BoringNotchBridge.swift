import Foundation
import Observation
import OrviosCore
import OrviosNotch

/// Coordinates live bidirectional state sync, commands, and HUD events between orvios
/// and the integrated in-process Notch module.
@MainActor
@Observable
public final class BoringNotchBridge {
    private static let throttleIntervalMilliseconds: UInt64 = 150

    public private(set) var isIntegratedNotchActive: Bool = false

    /// Whether the integrated Notch is currently live. Mirrors `isIntegratedNotchActive`.
    public var isBoringNotchRunning: Bool { isIntegratedNotchActive }

    @ObservationIgnored
    public var onBoringNotchPresenceChanged: ((Bool) -> Void)?

    @ObservationIgnored
    private let registry: UtilityRegistry
    @ObservationIgnored
    private let updateManager: AppUpdateManager
    @ObservationIgnored
    private let onOpenUtilityBar: () -> Void
    @ObservationIgnored
    private let onOpenSettings: (_ utilityID: String?) -> Void

    @ObservationIgnored
    private var pendingPublishTask: Task<Void, Never>?
    @ObservationIgnored
    private var lastPublishedSnapshot: OrviosBridgeSnapshot?
    @ObservationIgnored
    private var lastPublishUptime: Double = 0
    @ObservationIgnored
    private var isStarted: Bool = false

    public init(
        registry: UtilityRegistry,
        updateManager: AppUpdateManager,
        onOpenUtilityBar: @escaping () -> Void,
        onOpenSettings: @escaping (_ utilityID: String?) -> Void
    ) {
        self.registry = registry
        self.updateManager = updateManager
        self.onOpenUtilityBar = onOpenUtilityBar
        self.onOpenSettings = onOpenSettings
    }

    public func start() {
        guard !isStarted else { return }
        isStarted = true

        OrviosManager.shared.inProcessCommandHandler = { [weak self] command in
            self?.handleCommand(command)
        }

        if isBoringNotchRunning {
            publishState(immediate: true)
        }
    }

    public func setIntegratedNotchActive(_ active: Bool) {
        guard isIntegratedNotchActive != active else { return }
        isIntegratedNotchActive = active
        onBoringNotchPresenceChanged?(active)
        if active && isStarted {
            publishState(immediate: true)
        }
    }

    public func stop() {
        guard isStarted else { return }
        isStarted = false

        pendingPublishTask?.cancel()
        pendingPublishTask = nil
        OrviosManager.shared.inProcessCommandHandler = nil

        if isBoringNotchRunning || lastPublishedSnapshot != nil {
            let shutdownSnapshot = buildSnapshot(isRunning: false)
            if isIntegratedNotchActive {
                OrviosManager.shared.receiveInProcessSnapshot(shutdownSnapshot)
            }
            lastPublishedSnapshot = nil
        }
    }

    /// Publishes current orvios state to the integrated Notch.
    /// Rapid streaming changes (such as Speedtest progress) are lightly coalesced,
    /// and updates are skipped entirely when the Notch is not active.
    public func publishState(immediate: Bool = false) {
        guard isStarted, isBoringNotchRunning else { return }

        if immediate {
            pendingPublishTask?.cancel()
            pendingPublishTask = nil
            flushSnapshot(force: true)
            return
        }

        let elapsedMs = (ProcessInfo.processInfo.systemUptime - lastPublishUptime) * 1000
        if elapsedMs >= Double(Self.throttleIntervalMilliseconds) && pendingPublishTask == nil {
            flushSnapshot(force: false)
            return
        }

        guard pendingPublishTask == nil else { return }
        pendingPublishTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(Int(Self.throttleIntervalMilliseconds)))
            guard !Task.isCancelled, let self else { return }
            self.pendingPublishTask = nil
            self.flushSnapshot(force: false)
        }
    }

    /// Sends a transient closed-notch HUD toast event to the integrated Notch.
    public func emitHUDEvent(_ event: OrviosBridgeHUDEvent) {
        guard isStarted, isIntegratedNotchActive else { return }
        OrviosManager.shared.receiveInProcessHUDEvent(event)
    }

    // MARK: - Snapshot Construction

    private func flushSnapshot(force: Bool) {
        guard isBoringNotchRunning else { return }
        let snapshot = buildSnapshot(isRunning: true)
        if !force, let last = lastPublishedSnapshot, snapshot.hasSameContent(as: last) {
            return
        }
        lastPublishedSnapshot = snapshot
        lastPublishUptime = ProcessInfo.processInfo.systemUptime
        OrviosManager.shared.receiveInProcessSnapshot(snapshot)
    }

    private func buildSnapshot(isRunning: Bool) -> OrviosBridgeSnapshot {
        let shortVersion = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0.1.0"
        let utilities = registry.utilities.map { $0.makeBridgeSummary() }

        let batteryState = (registry.utilities.first { $0 is BatteryLimitUtility } as? BatteryLimitUtility)
            .map { buildBatteryState(from: $0) }

        let speedtestState = (registry.utilities.first { $0 is SpeedtestUtility } as? SpeedtestUtility)
            .map { buildSpeedtestState(from: $0) }

        return OrviosBridgeSnapshot(
            schemaVersion: OrviosBridgeConstants.schemaVersion,
            pid: ProcessInfo.processInfo.processIdentifier,
            isRunning: isRunning,
            updatedAt: Date(),
            appVersion: shortVersion,
            needsAttention: registry.needsAttention,
            activeUtilitiesCount: registry.activeUtilitiesCount,
            hasUpdate: updateManager.hasUpdate && !updateManager.isBusy,
            updateShortSha: updateManager.latestRelease?.shortSha,
            utilities: utilities,
            batteryLimit: batteryState,
            speedtest: speedtestState
        )
    }

    private func buildBatteryState(from battery: BatteryLimitUtility) -> OrviosBridgeBatteryState {
        OrviosBridgeBatteryState(
            hasBattery: battery.snapshot.hasBattery,
            isEnabled: battery.isEnabled,
            levelPercent: battery.snapshot.levelPercent,
            limitPercent: battery.configuration.limitPercent,
            resumeThresholdPercent: battery.configuration.resumeThresholdPercent,
            isPluggedIn: battery.snapshot.isPluggedIn,
            isCharging: battery.snapshot.isCharging,
            isTopUpActive: battery.isTopUpActive,
            isHelperInstalled: battery.isHelperInstalled,
            helperNeedsUpdate: battery.helperNeedsUpdate,
            isBusyWithHelper: battery.isBusyWithHelper,
            isFirmwareBlocked: battery.isFirmwareBlocked,
            enforcesHardwareTarget: battery.enforcesHardwareTarget,
            backendDisplayName: battery.backendDisplayName,
            phase: mapBatteryPhase(battery.phase),
            statusLine: battery.statusLine,
            lastErrorMessage: battery.lastErrorMessage
        )
    }

    private func buildSpeedtestState(from speedtest: SpeedtestUtility) -> OrviosBridgeSpeedtestState {
        var progress: Double?
        var currentSpeedText: String?

        if case .downloading(let pct, let bps) = speedtest.phase {
            progress = pct
            if bps > 0 {
                currentSpeedText = speedtest.configuration.unit.compactReadout(bitsPerSecond: bps)
            }
        }

        let lastSpeedText = speedtest.latestResult.map {
            speedtest.configuration.unit.compactReadout(bitsPerSecond: $0.downloadBitsPerSecond)
        }

        return OrviosBridgeSpeedtestState(
            isEnabled: speedtest.isEnabled,
            isRunning: speedtest.isRunning,
            progress: progress,
            currentSpeedText: currentSpeedText,
            lastSpeedText: lastSpeedText,
            lastLatencyMs: speedtest.latestResult?.latencyMilliseconds,
            statusLine: speedtest.statusLine
        )
    }

    private func mapBatteryPhase(_ phase: BatteryLimitPhase) -> OrviosBridgeBatteryPhase {
        switch phase {
        case .unavailable:
            return .unavailable
        case .disabled:
            return .disabled
        case .topUpOverride:
            return .topUpOverride
        case .holdingAtLimit:
            return .holdingAtLimit
        case .chargingToLimit:
            return .chargingToLimit
        case .onBattery:
            return .onBattery
        }
    }

    // MARK: - Incoming Commands

    private func handleCommand(_ command: OrviosBridgeCommand) {
        guard command.schemaVersion == OrviosBridgeConstants.schemaVersion else { return }

        switch command.action {
        case .requestSync:
            publishState(immediate: true)

        case .toggleUtility:
            guard let id = command.utilityID, let utility = registry.utility(withID: id) else { return }
            utility.toggle()
            publishState(immediate: true)

        case .setUtilityEnabled:
            guard let id = command.utilityID,
                  let enabled = command.enabled,
                  let utility = registry.utility(withID: id)
            else { return }
            utility.isEnabled = enabled
            publishState(immediate: true)

        case .performDirectAction:
            guard let id = command.utilityID, let utility = registry.utility(withID: id) else { return }
            utility.performBridgeDirectAction()
            publishState(immediate: true)

        case .batterySetLimit:
            guard let limit = command.limitPercent,
                  let battery = registry.utilities.first(where: { $0 is BatteryLimitUtility }) as? BatteryLimitUtility
            else { return }
            battery.setLimitPercent(limit)
            publishState(immediate: true)

        case .batteryToggleTopUp:
            guard let battery = registry.utilities.first(where: { $0 is BatteryLimitUtility }) as? BatteryLimitUtility
            else { return }
            battery.toggleTopUp()
            publishState(immediate: true)

        case .batteryInstallHelper:
            guard let battery = registry.utilities.first(where: { $0 is BatteryLimitUtility }) as? BatteryLimitUtility
            else { return }
            battery.installHelper()
            publishState(immediate: true)

        case .openUtilityBar:
            onOpenUtilityBar()

        case .openSettings:
            onOpenSettings(command.utilityID)

        case .installUpdate:
            if updateManager.hasUpdate && !updateManager.isBusy {
                updateManager.downloadAndInstallUpdate()
                publishState(immediate: true)
            }
        }
    }
}
