//
//  OrviosManager.swift
//  OrviosNotch
//
//  Directly syncs live utility & battery charge-limit state, displays closed-notch
//  HUD toasts, and dispatches user actions in-process inside orvios.
//

import AppKit
import Combine
import Defaults
import Foundation
import OrviosCore

/// Lightweight slice observed by ContentView / BoringHeader so layout doesn't re-render
/// on every streaming tick inside the popover.
@MainActor
public final class OrviosNotchState: ObservableObject {
    @Published public var isConnected: Bool = false
    @Published public var needsAttention: Bool = false
    @Published public var hasUpdate: Bool = false
    @Published public var isSpeedtestRunning: Bool = false
    @Published public var activeHUDToast: OrviosBridgeHUDEvent?
}

@MainActor
public final class OrviosManager: ObservableObject {
    public static let shared = OrviosManager()

    public let notchState = OrviosNotchState()

    @Published public private(set) var isOrviosRunning: Bool = true
    @Published public private(set) var isConnected: Bool = false
    @Published public private(set) var snapshot: OrviosBridgeSnapshot?

    /// Set by orvios's BoringNotchBridge to handle commands directly in-process with zero IPC.
    public var inProcessCommandHandler: ((OrviosBridgeCommand) -> Void)?

    private var isStarted = false
    private var cancellables = Set<AnyCancellable>()
    private var hudDismissTask: Task<Void, Never>?

    public var isIntegrationEnabled: Bool {
        Defaults[.enableOrviosIntegration]
    }

    /// Whether Maccy clipboard history is shown inside the Notch. Exposed here so the host app
    /// can read and change it without depending on `Defaults` directly.
    public var isNotchClipboardEnabled: Bool {
        get { Defaults[.enableMaccyClipboard] }
        set { Defaults[.enableMaccyClipboard] = newValue }
    }

    public var batteryLimit: OrviosBridgeBatteryState? {
        guard isIntegrationEnabled, isConnected else { return nil }
        return snapshot?.batteryLimit
    }

    public var activeBatteryLimit: OrviosBridgeBatteryState? {
        guard Defaults[.showOrviosInBatteryPopover], let battery = batteryLimit, battery.hasBattery else {
            return nil
        }
        return battery
    }

    public var utilities: [OrviosBridgeUtilitySummary] {
        guard isIntegrationEnabled, isConnected else { return [] }
        return (snapshot?.utilities ?? []).filter { $0.id != "notch" }
    }

    private init() {
        Defaults.publisher(.enableOrviosIntegration)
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

        Defaults.publisher(.showOrviosHUDToasts)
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
        isOrviosRunning = true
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
        isOrviosRunning = true
        guard isIntegrationEnabled else {
            clearLiveState(keepRunningFlag: true)
            return
        }

        if requestRemoteSync {
            sendCommand(OrviosBridgeCommand(action: .requestSync))
        } else {
            syncNotchState()
        }
    }

    // MARK: - In-Process Ingestion

    public func receiveInProcessSnapshot(_ newSnapshot: OrviosBridgeSnapshot) {
        isOrviosRunning = newSnapshot.isRunning
        guard isIntegrationEnabled, newSnapshot.isRunning else {
            clearLiveState(keepRunningFlag: newSnapshot.isRunning)
            return
        }
        applySnapshot(newSnapshot)
    }

    public func receiveInProcessHUDEvent(_ event: OrviosBridgeHUDEvent) {
        guard isStarted, isIntegrationEnabled, Defaults[.showOrviosHUDToasts] else { return }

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

    // MARK: - Commands to orvios

    public func toggleUtility(id: String) {
        sendCommand(OrviosBridgeCommand(action: .toggleUtility, utilityID: id))
    }

    public func setUtilityEnabled(id: String, enabled: Bool) {
        sendCommand(OrviosBridgeCommand(action: .setUtilityEnabled, utilityID: id, enabled: enabled))
    }

    public func performDirectAction(utilityID: String) {
        sendCommand(OrviosBridgeCommand(action: .performDirectAction, utilityID: utilityID))
    }

    public func setBatteryLimit(_ percent: Int) {
        let clamped = min(
            max(percent, OrviosBridgeConstants.minBatteryLimitPercent),
            OrviosBridgeConstants.maxBatteryLimitPercent
        )
        sendCommand(
            OrviosBridgeCommand(
                action: .batterySetLimit,
                utilityID: "battery-charge-limit",
                limitPercent: clamped
            )
        )
    }

    public func toggleBatteryTopUp() {
        sendCommand(
            OrviosBridgeCommand(
                action: .batteryToggleTopUp,
                utilityID: "battery-charge-limit"
            )
        )
    }

    public func installBatteryHelper() {
        sendCommand(
            OrviosBridgeCommand(
                action: .batteryInstallHelper,
                utilityID: "battery-charge-limit"
            )
        )
    }

    public func openUtilityBar() {
        sendCommand(OrviosBridgeCommand(action: .openUtilityBar))
    }

    public func openSettings(utilityID: String? = nil) {
        sendCommand(OrviosBridgeCommand(action: .openSettings, utilityID: utilityID))
    }

    public func installUpdate() {
        sendCommand(OrviosBridgeCommand(action: .installUpdate))
    }

    public func dismissHUDToast() {
        hudDismissTask?.cancel()
        hudDismissTask = nil
        if notchState.activeHUDToast != nil {
            notchState.activeHUDToast = nil
        }
    }

    // MARK: - Private

    private func sendCommand(_ command: OrviosBridgeCommand) {
        guard isIntegrationEnabled else { return }
        inProcessCommandHandler?(command)
    }

    private func applySnapshot(_ newSnapshot: OrviosBridgeSnapshot) {
        snapshot = newSnapshot
        isConnected = true
        syncNotchState()
    }

    private func clearLiveState(keepRunningFlag: Bool = false) {
        if !keepRunningFlag {
            isOrviosRunning = false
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
