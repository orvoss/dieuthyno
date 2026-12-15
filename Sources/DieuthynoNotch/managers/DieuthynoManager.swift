//
//  DieuthynoManager.swift
//  DieuthynoNotch
//
//  Directly syncs live utility & battery charge-limit state, displays closed-notch
//  HUD toasts, and dispatches user actions in-process inside dieuthyno.
//

import AppKit
import Combine
import Defaults
import Foundation
import DieuthynoCore

/// Lightweight slice observed by ContentView / BoringHeader so layout doesn't re-render
/// on every streaming tick inside the popover.
@MainActor
public final class DieuthynoNotchState: ObservableObject {
    @Published public var isConnected: Bool = false
    @Published public var needsAttention: Bool = false
    @Published public var hasUpdate: Bool = false
    @Published public var isSpeedtestRunning: Bool = false
    @Published public var activeHUDToast: DieuthynoBridgeHUDEvent?
}

@MainActor
public final class DieuthynoManager: ObservableObject {
    public static let shared = DieuthynoManager()

    public let notchState = DieuthynoNotchState()

    @Published public private(set) var isDieuthynoRunning: Bool = true
    @Published public private(set) var isConnected: Bool = false
    @Published public private(set) var snapshot: DieuthynoBridgeSnapshot?

    /// Set by dieuthyno's BoringNotchBridge to handle commands directly in-process with zero IPC.
    public var inProcessCommandHandler: ((DieuthynoBridgeCommand) -> Void)?

    private var isStarted = false
    private var cancellables = Set<AnyCancellable>()
    private var hudDismissTask: Task<Void, Never>?

    public var isIntegrationEnabled: Bool {
        Defaults[.enableDieuthynoIntegration]
    }

    /// Whether Maccy clipboard history is shown inside the Notch. Exposed here so the host app
    /// can read and change it without depending on `Defaults` directly.
    public var isNotchClipboardEnabled: Bool {
        get { Defaults[.enableMaccyClipboard] }
        set { Defaults[.enableMaccyClipboard] = newValue }
    }

    public var batteryLimit: DieuthynoBridgeBatteryState? {
        guard isIntegrationEnabled, isConnected else { return nil }
        return snapshot?.batteryLimit
    }

    public var activeBatteryLimit: DieuthynoBridgeBatteryState? {
        guard Defaults[.showDieuthynoInBatteryPopover], let battery = batteryLimit, battery.hasBattery else {
            return nil
        }
        return battery
    }

    public var utilities: [DieuthynoBridgeUtilitySummary] {
        guard isIntegrationEnabled, isConnected else { return [] }
        return (snapshot?.utilities ?? []).filter { $0.id != "notch" }
    }

    private init() {
        Defaults.publisher(.enableDieuthynoIntegration)
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] change in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if change.newValue {
                        self.startIfEnabled()
                        self.refreshState(requestRemoteSync: true)
                    } else {
                        self.clearLiveState()
                    }
                }
            }
            .store(in: &cancellables)

        Defaults.publisher(.showDieuthynoHUDToasts)
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] change in
                Task { @MainActor [weak self] in
                    if !change.newValue {
                        self?.dismissHUDToast()
                    }
                }
            }
            .store(in: &cancellables)
    }

    public func startIfEnabled() {
        isDieuthynoRunning = true
        if !isStarted {
            isStarted = true
        }
        if isIntegrationEnabled {
            refreshState(requestRemoteSync: true)
        } else {
            clearLiveState()
        }
    }

    public func stop() {
        hudDismissTask?.cancel()
        hudDismissTask = nil
        isStarted = false
        clearLiveState(keepRunningFlag: true)
    }

    public func refreshState(requestRemoteSync: Bool = false) {
        isDieuthynoRunning = true
        guard isIntegrationEnabled else {
            clearLiveState(keepRunningFlag: true)
            return
        }

        if requestRemoteSync {
            sendCommand(DieuthynoBridgeCommand(action: .requestSync))
        } else {
            syncNotchState()
        }
    }

    // MARK: - In-Process Ingestion

    public func receiveInProcessSnapshot(_ newSnapshot: DieuthynoBridgeSnapshot) {
        isDieuthynoRunning = newSnapshot.isRunning
        guard isIntegrationEnabled, newSnapshot.isRunning else {
            clearLiveState(keepRunningFlag: newSnapshot.isRunning)
            return
        }
        applySnapshot(newSnapshot)
    }

    public func receiveInProcessHUDEvent(_ event: DieuthynoBridgeHUDEvent) {
        guard isStarted, isIntegrationEnabled, Defaults[.showDieuthynoHUDToasts] else { return }

        hudDismissTask?.cancel()
        notchState.activeHUDToast = event

        let clampedDuration = event.duration.isFinite ? min(max(event.duration, 1.0), 5.0) : 2.2
        hudDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(Int((clampedDuration * 1000).rounded())))
            guard !Task.isCancelled, let self else { return }
            if self.notchState.activeHUDToast?.id == event.id {
                self.notchState.activeHUDToast = nil
            }
        }
    }

    // MARK: - Commands to dieuthyno

    public func toggleUtility(id: String) {
        sendCommand(DieuthynoBridgeCommand(action: .toggleUtility, utilityID: id))
    }

    public func setUtilityEnabled(id: String, enabled: Bool) {
        sendCommand(DieuthynoBridgeCommand(action: .setUtilityEnabled, utilityID: id, enabled: enabled))
    }

    public func performDirectAction(utilityID: String) {
        sendCommand(DieuthynoBridgeCommand(action: .performDirectAction, utilityID: utilityID))
    }

    public func setBatteryLimit(_ percent: Int) {
        let clamped = min(
            max(percent, DieuthynoBridgeConstants.minBatteryLimitPercent),
            DieuthynoBridgeConstants.maxBatteryLimitPercent
        )
        sendCommand(
            DieuthynoBridgeCommand(
                action: .batterySetLimit,
                utilityID: "battery-charge-limit",
                limitPercent: clamped
            )
        )
    }

    public func toggleBatteryTopUp() {
        sendCommand(
            DieuthynoBridgeCommand(
                action: .batteryToggleTopUp,
                utilityID: "battery-charge-limit"
            )
        )
    }

    public func installBatteryHelper() {
        sendCommand(
            DieuthynoBridgeCommand(
                action: .batteryInstallHelper,
                utilityID: "battery-charge-limit"
            )
        )
    }

    public func openUtilityBar() {
        sendCommand(DieuthynoBridgeCommand(action: .openUtilityBar))
    }

    public func openSettings(utilityID: String? = nil) {
        sendCommand(DieuthynoBridgeCommand(action: .openSettings, utilityID: utilityID))
    }

    public func installUpdate() {
        sendCommand(DieuthynoBridgeCommand(action: .installUpdate))
    }

    public func dismissHUDToast() {
        hudDismissTask?.cancel()
        hudDismissTask = nil
        if notchState.activeHUDToast != nil {
            notchState.activeHUDToast = nil
        }
    }

    // MARK: - Private

    private func sendCommand(_ command: DieuthynoBridgeCommand) {
        guard isIntegrationEnabled else { return }
        inProcessCommandHandler?(command)
    }

    private func applySnapshot(_ newSnapshot: DieuthynoBridgeSnapshot) {
        snapshot = newSnapshot
        isConnected = true
        syncNotchState()
    }

    private func clearLiveState(keepRunningFlag: Bool = false) {
        if !keepRunningFlag {
            isDieuthynoRunning = false
        }
        isConnected = false
        snapshot = nil
        dismissHUDToast()
        syncNotchState()
    }

    private func syncNotchState() {
        let connected = isIntegrationEnabled && isConnected
        if notchState.isConnected != connected {
            notchState.isConnected = connected
        }
        let attention = connected && (snapshot?.needsAttention ?? false)
        if notchState.needsAttention != attention {
            notchState.needsAttention = attention
        }
        let hasUpdate = connected && (snapshot?.hasUpdate ?? false)
        if notchState.hasUpdate != hasUpdate {
            notchState.hasUpdate = hasUpdate
        }
        let speedRunning = connected && (snapshot?.speedtest?.isRunning ?? false)
        if notchState.isSpeedtestRunning != speedRunning {
            notchState.isSpeedtestRunning = speedRunning
        }
    }
}
