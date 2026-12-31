import AppKit
import Foundation
import Observation
import DieuthynoCore
import SwiftUI

/// Event-driven macOS Bluetooth manager with native power toggle, paired/connected device list,
/// one-click connect/disconnect, live battery levels (AirPods L/R/Case & HID peripherals),
/// and optional menu bar battery/count readout.
@MainActor
@Observable
public final class BluetoothUtility: DieuthynoUtility {
    private static let configStorageKey = "dieuthyno.utility.bluetooth.configuration"

    public let descriptor = UtilityDescriptor(
        id: "bluetooth",
        name: "Bluetooth",
        shortName: "Bluetooth",
        subtitle: "Power toggle, paired devices, and battery levels",
        symbolName: "wave.3.right"
    )

    public let requiresAccessibilityPermission = false

    @ObservationIgnored
    public var onStateChange: (() -> Void)?

    /// Emitted when Bluetooth power is toggled or a user-triggered device connect/disconnect completes,
    /// so `AppDelegate` can forward it to the `BoringNotchBridge` closed-notch HUD.
    @ObservationIgnored
    public var onHUDEvent: ((DieuthynoBridgeHUDEvent) -> Void)?

    public var configuration: BluetoothConfiguration {
        didSet {
            guard configuration != oldValue else { return }
            persistConfiguration()
            handleConfigurationChange(from: oldValue, to: configuration)
        }
    }

    public private(set) var snapshot: BluetoothSnapshot = .empty
    public private(set) var isPowerBusy: Bool = false
    public private(set) var busyDeviceAddresses: Set<String> = []
    public private(set) var hotkeyRegistrationFailed: Bool = false
    public private(set) var lastActionMessage: String?
    public private(set) var isPopoverVisible: Bool = false
    public private(set) var isMenuBarPinned: Bool = false

    @ObservationIgnored
    private let configurationStore: CodableDefaultsStore<BluetoothConfiguration>
    @ObservationIgnored
    private let bridge = BluetoothBridge()
    @ObservationIgnored
    private let hotkeyManager = GlobalHotkeyManager()
    @ObservationIgnored
    private var isStarted: Bool = false
    @ObservationIgnored
    private var isSystemAsleep: Bool = false
    @ObservationIgnored
    private var hasActivatedIOBluetooth: Bool = false
    @ObservationIgnored
    private var powerTask: Task<Void, Never>?
    @ObservationIgnored
    private var deviceTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored
    private var actionMessageTask: Task<Void, Never>?
    @ObservationIgnored
    private nonisolated(unsafe) var batteryRefreshTask: Task<Void, Never>?
    @ObservationIgnored
    private nonisolated(unsafe) var wakeRefreshTask: Task<Void, Never>?
    @ObservationIgnored
    private nonisolated(unsafe) var workspaceObservers: [NSObjectProtocol] = []
    @ObservationIgnored
    private var cachedMenuBarImages: [BluetoothIconState: NSImage] = [:]

    // MARK: - DieuthynoUtility State

    public var isEnabled: Bool {
        get { configuration.isEnabled }
        set { configuration.isEnabled = newValue }
    }

    public var prefersDirectTileAction: Bool {
        configuration.isEnabled && configuration.openDirectActionTogglesPower
    }

    public var isBusy: Bool {
        isPowerBusy || !busyDeviceAddresses.isEmpty
    }

    public var healthState: UtilityHealthState {
        guard configuration.isEnabled else { return .disabled }
        if hotkeyRegistrationFailed {
            return .error("Shortcut unavailable")
        }
        if snapshot.authorization.needsUserPermissionSettings {
            return .needsPermission("Bluetooth access required")
        }
        if !snapshot.isHardwareAvailable {
            return .error("Bluetooth unavailable")
        }
        return .active
    }

    public var iconState: BluetoothIconState {
        guard configuration.isEnabled, snapshot.isPoweredOn else {
            return .off
        }
        return snapshot.connectedCount > 0 ? .connected : .onIdle
    }

    public var menuBarSymbolName: String {
        guard configuration.isEnabled, snapshot.isPoweredOn else {
            return "antenna.radiowaves.left.and.right.slash"
        }
        return "wave.3.right"
    }

    public var menuBarImage: NSImage? {
        let state = iconState
        if let cached = cachedMenuBarImages[state] {
            return cached
        }
        let rendered = BluetoothIconRenderer.menuBarTemplateImage(state: state)
        cachedMenuBarImages[state] = rendered
        return rendered
    }

    public var menuBarImageKey: String? {
        "bluetooth.rune.\(iconState.rawValue)"
    }

    public var menuBarTitle: String? {
        BluetoothDevicePolicy.formatMenuBarTitle(
            snapshot: snapshot,
            configuration: configuration
        )
    }

    public var statusLine: String {
        BluetoothDevicePolicy.formatStatusLine(
            snapshot: snapshot,
            isEnabled: configuration.isEnabled
        )
    }

    public var directActionLabel: String? {
        guard isEnabled, snapshot.isHardwareAvailable else { return nil }
        return snapshot.isPoweredOn ? "Turn Off" : "Turn On"
    }

    // MARK: - Lifecycle

    public init(defaults: UserDefaults = .standard) {
        let configurationStore = CodableDefaultsStore<BluetoothConfiguration>(
            key: Self.configStorageKey,
            defaults: defaults,
            category: "Bluetooth"
        )
        self.configurationStore = configurationStore
        self.configuration = configurationStore.load(default: BluetoothConfiguration())

        hotkeyManager.onHotKeyPressed = { [weak self] in
            self?.togglePower(notifyHUD: true)
        }

        bridge.onEventReceived = { [weak self] _, _ in
            guard let self, self.isStarted, self.configuration.isEnabled else { return }
            self.refreshStatus(allowAuthorizationPrompt: false)
        }
    }

    deinit {
        batteryRefreshTask?.cancel()
        wakeRefreshTask?.cancel()
        if !workspaceObservers.isEmpty {
            let center = NSWorkspace.shared.notificationCenter
            for observer in workspaceObservers {
                center.removeObserver(observer)
            }
        }
    }

    public func start() {
        guard !isStarted else { return }
        isStarted = true
        installWorkspaceObserversIfNeeded()
        reconcileHotkey()

        if configuration.isEnabled {
            // Avoid surprising users with a Bluetooth TCC dialog at first launch unless permission
            // was already granted or the utility is pinned directly in the menu bar.
            let auth = bridge.currentAuthorizationState()
            if auth == .allowed || isMenuBarPinned {
                activateAndRefresh(allowAuthorizationPrompt: isMenuBarPinned)
            } else {
                snapshot = BluetoothSnapshot(
                    isHardwareAvailable: true,
                    isPoweredOn: bridge.readLightweightPowerState() ?? false,
                    authorization: auth,
                    controllerAddress: nil,
                    devices: [],
                    lastUpdatedAt: Date()
                )
            }
        }

        reconcileBatteryRefreshTask()
        onStateChange?()
    }

    public func stop() {
        isStarted = false
        stopBatteryRefreshTask()
        powerTask?.cancel()
        powerTask = nil
        for task in deviceTasks.values {
            task.cancel()
        }
        deviceTasks.removeAll()
        busyDeviceAddresses.removeAll()
        actionMessageTask?.cancel()
        actionMessageTask = nil
        hotkeyManager.unregister()
        bridge.stopMonitoring()
        hasActivatedIOBluetooth = false
        removeWorkspaceObservers()
    }

    public func refreshPermissions() {
        refreshStatus(allowAuthorizationPrompt: false)
    }

    public func performDirectAction() {
        NotificationCenter.default.post(name: .dieuthynoRequestDismissPopover, object: nil)
        togglePower(notifyHUD: true)
    }

    public func makePopoverView(openSettings: @escaping () -> Void) -> AnyView {
        AnyView(
            BluetoothPopoverView(utility: self, openSettings: openSettings)
        )
    }

    public func makeSettingsView() -> AnyView {
        AnyView(
            BluetoothSettingsView(utility: self)
        )
    }

    // MARK: - Low-Energy Visibility & Pinning Controls

    public func setPopoverVisible(_ visible: Bool) {
        guard visible != isPopoverVisible else { return }
        isPopoverVisible = visible
        if visible && configuration.isEnabled {
            activateAndRefresh(allowAuthorizationPrompt: true)
        }
        reconcileBatteryRefreshTask()
    }

    public func setMenuBarPinned(_ pinned: Bool) {
        guard pinned != isMenuBarPinned else { return }
        isMenuBarPinned = pinned
        if pinned && configuration.isEnabled && isStarted {
            activateAndRefresh(allowAuthorizationPrompt: true)
        }
        reconcileBatteryRefreshTask()
    }

    // MARK: - Public Actions

    public func refreshStatus(allowAuthorizationPrompt: Bool = true) {
        guard configuration.isEnabled else { return }
        let auth = bridge.currentAuthorizationState()
        if auth == .notDetermined && !allowAuthorizationPrompt && !hasActivatedIOBluetooth {
            let next = BluetoothSnapshot(
                isHardwareAvailable: true,
                isPoweredOn: bridge.readLightweightPowerState() ?? snapshot.isPoweredOn,
                authorization: auth,
                controllerAddress: snapshot.controllerAddress,
                devices: [],
                lastUpdatedAt: Date()
            )
            if next != snapshot {
                snapshot = next
                onStateChange?()
            }
            return
        }

        activateAndRefresh(allowAuthorizationPrompt: allowAuthorizationPrompt)
    }

    public func togglePower(notifyHUD: Bool = true) {
        setPower(enabled: !snapshot.isPoweredOn, notifyHUD: notifyHUD)
    }

    public func setPower(enabled: Bool, notifyHUD: Bool = true) {
        guard configuration.isEnabled, !isPowerBusy else { return }
        isPowerBusy = true
        lastActionMessage = nil
        powerTask?.cancel()

        powerTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.isPowerBusy = false
                self.powerTask = nil
                self.onStateChange?()
            }

            let succeeded = await self.bridge.setBluetoothPower(enabled: enabled)
            // Disabling the utility does not cancel this task, so it must not restart monitoring.
            guard !Task.isCancelled, self.configuration.isEnabled else { return }

            self.activateAndRefresh(allowAuthorizationPrompt: true)

            if succeeded {
                let detail = enabled ? "Powered On" : "Powered Off"
                self.showActionMessage("Bluetooth \(enabled ? "turned on" : "turned off")")
                if notifyHUD {
                    self.emitPowerHUD(isPoweredOn: enabled, detail: detail)
                }
            } else {
                self.showActionMessage("Could not change Bluetooth power state")
            }
        }
    }

    public func toggleDeviceConnection(_ device: BluetoothDeviceInfo) {
        guard configuration.isEnabled, snapshot.isPoweredOn else { return }
        let address = device.address
        guard !busyDeviceAddresses.contains(address) else { return }

        let shouldConnect = !device.isConnected
        busyDeviceAddresses.insert(address)
        lastActionMessage = nil
        deviceTasks[address]?.cancel()

        deviceTasks[address] = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.busyDeviceAddresses.remove(address)
                self.deviceTasks.removeValue(forKey: address)
                self.onStateChange?()
            }

            let result = await self.bridge.setDeviceConnection(address: address, connect: shouldConnect)
            guard !Task.isCancelled else { return }

            // Brief settle pause so IOBluetooth updates connected state and battery properties.
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, self.configuration.isEnabled else { return }
            self.activateAndRefresh(allowAuthorizationPrompt: false)

            switch result {
            case .success:
                let verb = shouldConnect ? "Connected to" : "Disconnected"
                self.showActionMessage("\(verb) \(device.name)")
                self.emitDeviceConnectionHUD(deviceName: device.name, isConnected: shouldConnect)
            case .failure(let error):
                self.showActionMessage(error.localizedDescription)
            }
        }
    }

    public func togglePinnedBatteryDevice(_ device: BluetoothDeviceInfo) {
        var updated = configuration
        if updated.pinnedDeviceAddress == device.address {
            updated.pinnedDeviceAddress = nil
            showActionMessage("Menu bar battery set to automatic")
        } else {
            updated.pinnedDeviceAddress = device.address
            showActionMessage("Pinned \(device.name) for menu bar battery")
        }
        configuration = updated
    }

    public func setTogglePowerShortcut(_ shortcut: GlobalHotkey?) {
        var updated = configuration
        updated.togglePowerShortcut = shortcut
        configuration = updated
    }

    public func openBluetoothSettings() {
        NotificationCenter.default.post(name: .dieuthynoRequestDismissPopover, object: nil)
        bridge.openBluetoothSettings()
    }

    public func openBluetoothPrivacySettings() {
        NotificationCenter.default.post(name: .dieuthynoRequestDismissPopover, object: nil)
        bridge.openBluetoothPrivacySettings()
    }

    // MARK: - Private Helpers

    private func activateAndRefresh(allowAuthorizationPrompt: Bool) {
        let auth = bridge.currentAuthorizationState()
        if !auth.needsUserPermissionSettings && (auth == .allowed || allowAuthorizationPrompt) {
            if !hasActivatedIOBluetooth {
                hasActivatedIOBluetooth = true
                bridge.startMonitoring()
            }
        }

        let next = bridge.fetchSnapshot(pinnedAddress: configuration.pinnedDeviceAddress)
        let changed = next != snapshot
        snapshot = next
        reconcileBatteryRefreshTask()
        if changed {
            onStateChange?()
        }
    }

    private func handleConfigurationChange(
        from oldValue: BluetoothConfiguration,
        to newValue: BluetoothConfiguration
    ) {
        if newValue.isEnabled != oldValue.isEnabled || newValue.togglePowerShortcut != oldValue.togglePowerShortcut {
            reconcileHotkey()
        }

        if !newValue.isEnabled {
            stopBatteryRefreshTask()
            bridge.stopMonitoring()
            hasActivatedIOBluetooth = false
            onStateChange?()
            return
        }

        if newValue.pinnedDeviceAddress != oldValue.pinnedDeviceAddress {
            snapshot.devices = BluetoothDevicePolicy.sortDevices(
                snapshot.devices,
                pinnedAddress: newValue.pinnedDeviceAddress
            )
        }

        if !oldValue.isEnabled && newValue.isEnabled {
            refreshStatus(allowAuthorizationPrompt: true)
        } else {
            reconcileBatteryRefreshTask()
            onStateChange?()
        }
    }

    private func reconcileHotkey() {
        let shortcut = (isStarted && configuration.isEnabled) ? configuration.togglePowerShortcut : nil
        let succeeded = hotkeyManager.register(shortcut)
        hotkeyRegistrationFailed = !succeeded && shortcut != nil
    }

    /// Connect/disconnect/power transitions are 100% event-driven via IOBluetooth notifications.
    /// A gentle battery refresh runs ONLY while the popover is open or the menu bar is pinned
    /// with a battery readout AND at least one device is connected — zero wakeups at idle.
    private var shouldRefreshBatteryPeriodically: Bool {
        guard isStarted,
              configuration.isEnabled,
              !isSystemAsleep,
              snapshot.isPoweredOn,
              snapshot.connectedCount > 0,
              !snapshot.authorization.needsUserPermissionSettings
        else {
            return false
        }
        let pinnedShowsBattery = isMenuBarPinned
            && (configuration.menuBarStyle == .batteryPercent || configuration.menuBarStyle == .deviceAndBattery)
        return isPopoverVisible || pinnedShowsBattery
    }

    private func reconcileBatteryRefreshTask() {
        guard shouldRefreshBatteryPeriodically else {
            stopBatteryRefreshTask()
            return
        }
        guard batteryRefreshTask == nil else { return }

        batteryRefreshTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, self.shouldRefreshBatteryPeriodically else {
                    self?.batteryRefreshTask = nil
                    return
                }
                let intervalSeconds: Double = self.isPopoverVisible ? 15.0 : 60.0
                do {
                    try await Task.sleep(for: .seconds(intervalSeconds))
                } catch {
                    return
                }
                guard !Task.isCancelled, self.shouldRefreshBatteryPeriodically else {
                    self.batteryRefreshTask = nil
                    return
                }
                if !self.isBusy {
                    self.refreshStatus(allowAuthorizationPrompt: false)
                }
            }
        }
    }

    private func stopBatteryRefreshTask() {
        batteryRefreshTask?.cancel()
        batteryRefreshTask = nil
        wakeRefreshTask?.cancel()
        wakeRefreshTask = nil
    }

    private func showActionMessage(_ message: String) {
        actionMessageTask?.cancel()
        lastActionMessage = message
        actionMessageTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, let self else { return }
            self.lastActionMessage = nil
            self.actionMessageTask = nil
        }
    }

    private func installWorkspaceObserversIfNeeded() {
        guard workspaceObservers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter

        let sleepObserver = center.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isSystemAsleep = true
                self.stopBatteryRefreshTask()
            }
        }

        let wakeObserver = center.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isSystemAsleep = false
                guard self.isStarted, self.configuration.isEnabled else { return }
                self.wakeRefreshTask?.cancel()
                self.wakeRefreshTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(2.0))
                    guard !Task.isCancelled, let self, self.isStarted, self.configuration.isEnabled else {
                        return
                    }
                    self.wakeRefreshTask = nil
                    self.refreshStatus(allowAuthorizationPrompt: false)
                    self.reconcileBatteryRefreshTask()
                }
            }
        }

        workspaceObservers = [sleepObserver, wakeObserver]
    }

    private func removeWorkspaceObservers() {
        guard !workspaceObservers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers {
            center.removeObserver(observer)
        }
        workspaceObservers.removeAll()
    }

    private func persistConfiguration() {
        configurationStore.save(configuration)
    }

    private func emitPowerHUD(isPoweredOn: Bool, detail: String) {
        onHUDEvent?(
            DieuthynoBridgeHUDEvent(
                utilityID: id,
                title: isPoweredOn ? "Bluetooth On" : "Bluetooth Off",
                subtitle: detail,
                symbolName: menuBarSymbolName,
                accent: isPoweredOn ? .blue : .gray,
                duration: 1.8
            )
        )
    }

    private func emitDeviceConnectionHUD(deviceName: String, isConnected: Bool) {
        onHUDEvent?(
            DieuthynoBridgeHUDEvent(
                utilityID: id,
                title: deviceName,
                subtitle: isConnected ? "Connected" : "Disconnected",
                symbolName: descriptor.symbolName,
                accent: isConnected ? .blue : .gray,
                duration: 1.8
            )
        )
    }
}

// MARK: - Shortcuts

public extension BluetoothUtility {
    var settingsShortcuts: [UtilityShortcut] {
        [
            UtilityShortcut(
                id: hotkeyManager.bindingID,
                title: "Toggle Bluetooth Power",
                shortcut: Binding(
                    get: { self.configuration.togglePowerShortcut },
                    set: { self.configuration.togglePowerShortcut = $0 }
                ),
                registrationFailed: hotkeyRegistrationFailed
            )
        ]
    }
}
