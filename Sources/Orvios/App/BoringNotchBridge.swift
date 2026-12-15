import AppKit
import Foundation
import Observation
import OrviosCore
import OrviosNotch

/// Coordinates live bidirectional state sync, commands, and HUD events between orvios
/// and the integrated Notch module (as well as any external standalone boring.notch instance).
@MainActor
@Observable
public final class BoringNotchBridge {
    private static let throttleIntervalMilliseconds: UInt64 = 150

    public private(set) var isBoringNotchRunning: Bool = false
    public private(set) var isIntegratedNotchActive: Bool = false

    @ObservationIgnored
    public var onBoringNotchPresenceChanged: ((Bool) -> Void)?

    @ObservationIgnored
    private let registry: UtilityRegistry
    @ObservationIgnored
    private let updateManager: AppUpdateManager
    @ObservationIgnored
    private let snapshotURL: URL
    @ObservationIgnored
    private let onOpenUtilityBar: () -> Void
    @ObservationIgnored
    private let onOpenSettings: (_ utilityID: String?) -> Void

    @ObservationIgnored
    private nonisolated(unsafe) var workspaceObservers: [NSObjectProtocol] = []
    @ObservationIgnored
    private nonisolated(unsafe) var commandObserver: NSObjectProtocol?
    @ObservationIgnored
    private var pendingPublishTask: Task<Void, Never>?
    @ObservationIgnored
    private var lastPublishedSnapshot: OrviosBridgeSnapshot?
    @ObservationIgnored
    private var lastPublishUptime: Double = 0
    @ObservationIgnored
    private var isStarted: Bool = false
    @ObservationIgnored
    private let snapshotWriteQueue = DispatchQueue(
        label: "com.orvoss.orvios.boring-notch-bridge",
        qos: .utility
    )

    public init(
        registry: UtilityRegistry,
        updateManager: AppUpdateManager,
        snapshotURL: URL = OrviosBridgeConstants.defaultSnapshotURL(),
        onOpenUtilityBar: @escaping () -> Void,
        onOpenSettings: @escaping (_ utilityID: String?) -> Void
    ) {
        self.registry = registry
        self.updateManager = updateManager
        self.snapshotURL = snapshotURL
        self.onOpenUtilityBar = onOpenUtilityBar
        self.onOpenSettings = onOpenSettings
        self.isBoringNotchRunning = Self.detectBoringNotchRunning()
    }

    deinit {
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers {
            workspaceCenter.removeObserver(observer)
        }
        if let commandObserver {
            DistributedNotificationCenter.default().removeObserver(commandObserver)
        }
    }

    public func start() {
        guard !isStarted else { return }
        isStarted = true

        OrviosManager.shared.inProcessCommandHandler = { [weak self] command in
            self?.handleCommand(command)
        }

        refreshBoringNotchPresence(notifyIfChanged: false)
        installWorkspaceObservers()
        installCommandObserver()
        if isBoringNotchRunning {
            publishState(immediate: true)
        }
    }

    public func setIntegratedNotchActive(_ active: Bool) {
        guard isIntegratedNotchActive != active else { return }
        isIntegratedNotchActive = active
        refreshBoringNotchPresence(notifyIfChanged: true)
        if active && isStarted {
            publishState(immediate: true)
        }
    }

    public func stop() {
        guard isStarted else { return }
        isStarted = false

        pendingPublishTask?.cancel()
        pendingPublishTask = nil
        removeObservers()
        OrviosManager.shared.inProcessCommandHandler = nil

        if isBoringNotchRunning || lastPublishedSnapshot != nil {
            let shutdownSnapshot = buildSnapshot(isRunning: false)
            if isIntegratedNotchActive {
                OrviosManager.shared.receiveInProcessSnapshot(shutdownSnapshot)
            }
            if Self.detectBoringNotchRunning() {
                writeSnapshotAndNotify(shutdownSnapshot, synchronous: true)
            }
            lastPublishedSnapshot = nil
        }
    }

    /// Publishes current orvios state for boring.notch to consume.
    /// Rapid streaming changes (such as Speedtest progress) are lightly coalesced,
    /// and updates are skipped entirely when boring.notch is not running.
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

    /// Sends a transient closed-notch HUD toast event to the integrated Notch (and any external boring.notch).
    public func emitHUDEvent(_ event: OrviosBridgeHUDEvent) {
        guard isStarted, isBoringNotchRunning else { return }

        if isIntegratedNotchActive {
            OrviosManager.shared.receiveInProcessHUDEvent(event)
        }

        if Self.detectBoringNotchRunning(),
           let payload = try? OrviosBridgeCodec.encodeToString(event) {
            DistributedNotificationCenter.default().postNotificationName(
                NSNotification.Name(OrviosBridgeConstants.hudEventNotification),
                object: payload,
                userInfo: nil,
                deliverImmediately: true
            )
        }
    }

    public func openBoringNotch() {
        if let app = NSRunningApplication.runningApplications(
            withBundleIdentifier: OrviosBridgeConstants.boringNotchBundleIdentifier
        ).first(where: { !$0.isTerminated }) {
            app.activate()
        }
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
        if isIntegratedNotchActive {
            OrviosManager.shared.receiveInProcessSnapshot(snapshot)
        }
        if Self.detectBoringNotchRunning() {
            writeSnapshotAndNotify(snapshot, synchronous: false)
        }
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

    private func writeSnapshotAndNotify(_ snapshot: OrviosBridgeSnapshot, synchronous: Bool) {
        let url = snapshotURL
        let work = {
            guard let data = try? OrviosBridgeCodec.encodeToData(snapshot) else { return }

            let fileManager = FileManager.default
            let directory = url.deletingLastPathComponent()
            if !fileManager.fileExists(atPath: directory.path) {
                try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            }

            try? data.write(to: url, options: .atomic)

            DistributedNotificationCenter.default().postNotificationName(
                NSNotification.Name(OrviosBridgeConstants.stateUpdatedNotification),
                object: nil,
                userInfo: nil,
                deliverImmediately: true
            )
        }

        if synchronous {
            snapshotWriteQueue.sync(execute: work)
        } else {
            snapshotWriteQueue.async(execute: work)
        }
    }

    // MARK: - Observers & Incoming Commands

    private func installWorkspaceObservers() {
        let center = NSWorkspace.shared.notificationCenter

        let launchObserver = center.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let bundleID = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?
                .bundleIdentifier
            guard bundleID == OrviosBridgeConstants.boringNotchBundleIdentifier else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.refreshBoringNotchPresence(notifyIfChanged: true)
                self.publishState(immediate: true)
            }
        }

        let terminateObserver = center.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let bundleID = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?
                .bundleIdentifier
            guard bundleID == OrviosBridgeConstants.boringNotchBundleIdentifier else { return }
            Task { @MainActor [weak self] in
                self?.refreshBoringNotchPresence(notifyIfChanged: true)
            }
        }

        workspaceObservers = [launchObserver, terminateObserver]
    }

    private func installCommandObserver() {
        commandObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name(OrviosBridgeConstants.commandNotification),
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let payload = notification.object as? String
            Task { @MainActor [weak self] in
                guard let self, let payload else { return }
                self.handleCommandPayload(payload)
            }
        }
    }

    private func removeObservers() {
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers {
            workspaceCenter.removeObserver(observer)
        }
        workspaceObservers.removeAll()

        if let commandObserver {
            DistributedNotificationCenter.default().removeObserver(commandObserver)
            self.commandObserver = nil
        }
    }

    private func refreshBoringNotchPresence(notifyIfChanged: Bool) {
        let running = isIntegratedNotchActive || Self.detectBoringNotchRunning()
        guard running != isBoringNotchRunning else { return }
        isBoringNotchRunning = running
        if notifyIfChanged {
            onBoringNotchPresenceChanged?(running)
        }
    }

    private static func detectBoringNotchRunning() -> Bool {
        NSRunningApplication.runningApplications(
            withBundleIdentifier: OrviosBridgeConstants.boringNotchBundleIdentifier
        ).contains { !$0.isTerminated }
    }

    private func handleCommandPayload(_ payload: String) {
        guard let command = try? OrviosBridgeCodec.decode(OrviosBridgeCommand.self, from: payload) else {
            return
        }
        handleCommand(command)
    }

    private func handleCommand(_ command: OrviosBridgeCommand) {
        guard command.schemaVersion == OrviosBridgeConstants.schemaVersion else { return }

        // Receiving a command also confirms notch consumer is live.
        refreshBoringNotchPresence(notifyIfChanged: true)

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
