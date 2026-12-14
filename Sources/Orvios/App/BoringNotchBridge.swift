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
        let utilities = registry.utilities.map { summarizeUtility($0) }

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

    private func summarizeUtility(_ utility: any OrviosUtility) -> OrviosBridgeUtilitySummary {
        let mappedHealth = mapHealth(utility.healthState)

        var statusText: String? = utility.healthState.statusLabel
        var badgeText: String? = utility.menuBarTitle
        var directActionLabel: String?
        var isBusy = false

        if let battery = utility as? BatteryLimitUtility {
            statusText = battery.statusLine
            badgeText = battery.snapshot.hasBattery ? "\(battery.configuration.limitPercent)%" : nil
            if battery.isEnabled && battery.isHelperInstalled && battery.snapshot.isPluggedIn {
                directActionLabel = battery.isTopUpActive ? "Cancel Top Up" : "Top Up"
            }
            isBusy = battery.isBusyWithHelper
        } else if let speedtest = utility as? SpeedtestUtility {
            statusText = speedtest.statusLine
            badgeText = speedtest.menuBarTitle
            if speedtest.isEnabled {
                directActionLabel = speedtest.isRunning ? "Stop" : "Run"
            }
            isBusy = speedtest.isRunning
        } else if let quickNote = utility as? QuickNoteUtility {
            statusText = quickNote.statusLine
            if quickNote.isEnabled {
                directActionLabel = quickNote.isNoteOpen ? "Hide" : "Open"
            }
        } else if let mouseFix = utility as? MouseFixUtility {
            statusText = mouseFix.popoverSubtitle
        } else if let forceClick = utility as? ForceClickUtility {
            if !forceClick.isEnabled {
                statusText = "Off"
            } else if forceClick.healthState.needsAttention {
                statusText = forceClick.healthState.statusLabel
            } else {
                statusText = "Trackpad middle click"
            }
        } else if let maccy = utility as? MaccyUtility {
            statusText = maccy.statusLine
            if maccy.isEnabled && maccy.isInstalled {
                directActionLabel = "Open"
            }
            isBusy = maccy.isBusyWithMaccy
        } else if let keepAwake = utility as? KeepAwakeUtility {
            statusText = keepAwake.statusLine
            badgeText = keepAwake.menuBarTitle
        } else if let windowSnap = utility as? WindowSnapUtility {
            statusText = windowSnap.statusLine
        } else if let audioControl = utility as? AudioControlUtility {
            statusText = audioControl.statusLine
            badgeText = audioControl.menuBarTitle
        } else if let displayControl = utility as? DisplayControlUtility {
            statusText = displayControl.statusLine
            badgeText = displayControl.menuBarTitle
            isBusy = displayControl.isProbingDisplays
        } else if let quickToggles = utility as? QuickSystemTogglesUtility {
            statusText = quickToggles.statusLine
        } else if let windowSwitcher = utility as? WindowSwitcherUtility {
            statusText = windowSwitcher.statusLine
            if windowSwitcher.isEnabled {
                directActionLabel = "Switch"
            }
        } else if let screenCapture = utility as? ScreenCaptureToolsUtility {
            statusText = screenCapture.statusLine
            if screenCapture.isEnabled {
                directActionLabel = "OCR"
            }
            isBusy = screenCapture.isCapturing
        } else if let menuBarHider = utility as? MenuBarHiderUtility {
            statusText = menuBarHider.statusLine
            if menuBarHider.isEnabled {
                directActionLabel = menuBarHider.revealState.isExpanded ? "Hide" : "Show"
            }
        } else if let telemetry = utility as? SystemTelemetryUtility {
            statusText = telemetry.statusLine
            badgeText = telemetry.menuBarTitle
        } else if let keyRemaps = utility as? KeyRemapsUtility {
            statusText = keyRemaps.statusLine
            badgeText = keyRemaps.menuBarTitle
        } else if let fileShelf = utility as? FileShelfUtility {
            statusText = fileShelf.statusLine
            badgeText = fileShelf.menuBarTitle
            if fileShelf.isEnabled {
                directActionLabel = fileShelf.isShelfVisible ? "Hide" : "Show"
            }
        } else if let keyboardLock = utility as? KeyboardLockUtility {
            statusText = keyboardLock.statusLine
            badgeText = keyboardLock.menuBarTitle
            if keyboardLock.isEnabled {
                directActionLabel = keyboardLock.isLocked ? "Unlock" : "Lock"
            }
        } else if let fotMob = utility as? FotMobUtility {
            statusText = fotMob.statusLine
            // The menu bar shows only the crest; the notch keeps the live/next-match badge.
            badgeText = fotMob.isEnabled
                ? FotMobParser.formatMenuBarTitle(snapshot: fotMob.snapshot, style: .liveOrNext)
                : nil
            isBusy = fotMob.isLoading
            if fotMob.isEnabled && fotMob.configuration.selectedTeamID != nil {
                directActionLabel = "Refresh"
            }
        } else if let deskflow = utility as? DeskflowUtility {
            statusText = deskflow.statusLine
            badgeText = deskflow.menuBarTitle
            isBusy = deskflow.isBusy
            if deskflow.isEnabled {
                directActionLabel = deskflow.isSharingActive ? "Stop" : "Start"
            }
        } else if let tailscale = utility as? TailscaleUtility {
            statusText = tailscale.statusLine
            badgeText = tailscale.menuBarTitle
            isBusy = tailscale.isBusy
            if tailscale.isEnabled && tailscale.isInstalled {
                directActionLabel = tailscale.isConnected ? "Disconnect" : "Connect"
            }
        } else if let airDrop = utility as? AirDropUtility {
            statusText = airDrop.statusLine
            badgeText = airDrop.menuBarTitle
            isBusy = airDrop.isBusy
            if airDrop.isEnabled && !airDrop.snapshot.isRestrictedByPolicy {
                directActionLabel = airDrop.snapshot.mode == .everyone ? "Revert" : "Send"
            }
        } else if let bluetooth = utility as? BluetoothUtility {
            statusText = bluetooth.statusLine
            badgeText = bluetooth.menuBarTitle
            isBusy = bluetooth.isBusy
            if bluetooth.isEnabled && bluetooth.snapshot.isHardwareAvailable {
                directActionLabel = bluetooth.snapshot.isPoweredOn ? "Turn Off" : "Turn On"
            }
        } else if let usbCable = utility as? USBCableUtility {
            statusText = usbCable.statusLine
            badgeText = usbCable.menuBarTitle
            isBusy = usbCable.isRefreshing
            if usbCable.isEnabled {
                directActionLabel = "Refresh"
            }
        } else if utility.prefersDirectTileAction && utility.isEnabled {
            directActionLabel = "Open"
        }

        return OrviosBridgeUtilitySummary(
            id: utility.id,
            name: utility.descriptor.name,
            shortName: utility.descriptor.shortName,
            symbolName: utility.menuBarSymbolName,
            isEnabled: utility.isEnabled,
            health: mappedHealth,
            healthLabel: utility.healthState.statusLabel,
            statusText: statusText,
            badgeText: badgeText,
            directActionLabel: directActionLabel,
            canToggle: true,
            isBusy: isBusy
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

    private func mapHealth(_ state: UtilityHealthState) -> OrviosBridgeHealth {
        switch state {
        case .active:
            return .active
        case .disabled:
            return .disabled
        case .needsPermission:
            return .needsPermission
        case .error:
            return .error
        }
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
            if let battery = utility as? BatteryLimitUtility {
                battery.toggleTopUp()
            } else if let quickNote = utility as? QuickNoteUtility {
                if quickNote.isNoteOpen {
                    quickNote.closeNote()
                } else {
                    quickNote.openNote()
                }
            } else if let windowSwitcher = utility as? WindowSwitcherUtility {
                windowSwitcher.openSwitcherNow()
            } else if let screenCapture = utility as? ScreenCaptureToolsUtility {
                screenCapture.triggerRegionOCR()
            } else if let menuBarHider = utility as? MenuBarHiderUtility {
                menuBarHider.toggleHiddenIcons()
            } else if let fotMob = utility as? FotMobUtility {
                fotMob.refreshNow()
            } else {
                utility.performDirectAction()
            }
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
