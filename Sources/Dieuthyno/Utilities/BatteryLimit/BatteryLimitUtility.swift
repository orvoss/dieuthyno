import AppKit
import Foundation
import Observation
import DieuthynoCore
import SwiftUI

@MainActor
@Observable
public final class BatteryLimitUtility: DieuthynoUtility {
    private static let configStorageKey = "dieuthyno.utility.batteryLimit.configuration"

    public let descriptor = UtilityDescriptor(
        id: "battery-charge-limit",
        name: "Charge Limit",
        shortName: "Battery",
        subtitle: "Cap MacBook charging at a custom battery level",
        symbolName: "battery.75percent"
    )

    public let requiresAccessibilityPermission = false
    public var onStateChange: (() -> Void)?
    @ObservationIgnored
    public var onHUDEvent: ((DieuthynoBridgeHUDEvent) -> Void)?

    public var configuration: BatteryLimitConfiguration {
        didSet {
            guard configuration != oldValue else { return }
            persistConfiguration()
            if configuration.toggleShortcut != oldValue.toggleShortcut {
                reconcileHotkey()
            }
            let limitOnlyChanged = configuration.isEnabled == oldValue.isEnabled
                && configuration.limitPercent != oldValue.limitPercent
            scheduleEvaluation(debounceMilliseconds: limitOnlyChanged ? 180 : 0)
            onStateChange?()
        }
    }

    public private(set) var snapshot: BatterySnapshot = .noBattery
    public private(set) var phase: BatteryLimitPhase = .disabled
    public private(set) var isHardwareInhibited: Bool = false
    public private(set) var isTopUpActive: Bool = false
    public private(set) var isHelperInstalled: Bool = false
    public private(set) var helperNeedsUpdate: Bool = false
    public private(set) var isBusyWithHelper: Bool = false
    public private(set) var activeStrategy: String?
    public private(set) var enforcesHardwareTarget: Bool = false
    public private(set) var isFirmwareBlocked: Bool = false
    public private(set) var lastErrorMessage: String?
    public private(set) var hotkeyRegistrationFailed: Bool = false

    @ObservationIgnored
    private let store: CodableDefaultsStore<BatteryLimitConfiguration>
    @ObservationIgnored
    private let powerMonitor = BatteryPowerMonitor()
    @ObservationIgnored
    private let helper = BatteryHelperManager()
    @ObservationIgnored
    private let hotkeyManager = GlobalHotkeyManager()
    @ObservationIgnored
    private var stateMachine = BatteryLimitStateMachine()
    @ObservationIgnored
    private var hardwareWorkerTask: Task<Void, Never>?
    @ObservationIgnored
    private var debounceTask: Task<Void, Never>?
    @ObservationIgnored
    private var versionCheckTask: Task<Void, Never>?
    @ObservationIgnored
    private var setupTask: Task<Void, Never>?
    @ObservationIgnored
    private var isStarted = false
    @ObservationIgnored
    private var hasSyncedHardwareStatus = false
    @ObservationIgnored
    private var pendingHardwareSync = false
    @ObservationIgnored
    private var pendingHardwareProbe = false
    @ObservationIgnored
    private var pendingEvaluation = false

    public var isEnabled: Bool {
        get { configuration.isEnabled }
        set { configuration.isEnabled = newValue }
    }

    public var menuBarTitle: String? {
        guard snapshot.hasBattery else { return nil }
        return "\(snapshot.levelPercent)%"
    }

    public var isUsingNativePowerUI: Bool {
        activeStrategy == "PowerUI"
    }

    public var backendDisplayName: String? {
        guard let activeStrategy else { return nil }
        if activeStrategy == "PowerUI" {
            return "macOS PowerUI"
        }
        return activeStrategy
    }

    public var healthState: UtilityHealthState {
        if !snapshot.hasBattery {
            return .disabled
        }
        if !configuration.isEnabled {
            return .disabled
        }
        if isFirmwareBlocked {
            return .error("Blocked by macOS firmware")
        }
        if !isHelperInstalled {
            return .needsPermission("Helper setup needed")
        }
        if helperNeedsUpdate {
            return .needsPermission("Helper update needed")
        }
        if lastErrorMessage != nil {
            return .error("Charge limit paused")
        }
        return .active
    }

    public var statusLine: String {
        guard snapshot.hasBattery else {
            return "No internal battery detected"
        }
        guard configuration.isEnabled else {
            return "\(snapshot.levelPercent)% · Charge limit off"
        }
        switch phase {
        case .topUpOverride:
            return "\(snapshot.levelPercent)% · Topping up to 100%"
        case .holdingAtLimit:
            return "\(snapshot.levelPercent)% · Holding at \(configuration.limitPercent)% on AC"
        case .chargingToLimit:
            if snapshot.isCharging {
                return "\(snapshot.levelPercent)% · Charging to \(configuration.limitPercent)%"
            }
            return "\(snapshot.levelPercent)% · Ready on AC (limit \(configuration.limitPercent)%)"
        case .onBattery:
            return "\(snapshot.levelPercent)% · On battery (limit \(configuration.limitPercent)%)"
        case .disabled:
            return "\(snapshot.levelPercent)% · Charge limit off"
        case .unavailable:
            return "No internal battery detected"
        }
    }

    public var bridgeBadgeText: String? {
        snapshot.hasBattery ? "\(configuration.limitPercent)%" : nil
    }

    public var directActionLabel: String? {
        guard isEnabled, isHelperInstalled, snapshot.isPluggedIn else { return nil }
        return isTopUpActive ? "Cancel Top Up" : "Top Up"
    }

    public var isBusy: Bool { isBusyWithHelper }

    public func performBridgeDirectAction() {
        toggleTopUp()
    }

    public init(defaults: UserDefaults = .standard) {
        let store = CodableDefaultsStore<BatteryLimitConfiguration>(
            key: Self.configStorageKey,
            defaults: defaults,
            category: "BatteryLimit"
        )
        self.store = store
        self.configuration = store.load(default: BatteryLimitConfiguration())
        self.snapshot = BatteryPowerMonitor.readCurrentSnapshot()
        refreshHelperInstallFlags(triggerAsyncVersionCheck: false)

        self.powerMonitor.onSnapshotChanged = { [weak self] newSnapshot in
            guard let self else { return }
            self.snapshot = newSnapshot
            self.scheduleEvaluation(debounceMilliseconds: 0)
            self.onStateChange?()
        }

        self.powerMonitor.onDidWake = { [weak self] in
            guard let self else { return }
            guard self.snapshot.hasBattery, self.isHelperInstalled else { return }
            self.hasSyncedHardwareStatus = false
            self.syncAndEvaluate()
        }

        self.hotkeyManager.onHotKeyPressed = { [weak self] in
            guard let self else { return }
            self.toggle()
            self.onHUDEvent?(
                DieuthynoBridgePolicy.hudEventForUtilityToggle(
                    utilityID: self.id,
                    name: self.descriptor.name,
                    symbolName: self.descriptor.symbolName,
                    isEnabled: self.isEnabled
                )
            )
        }
    }

    public func start() {
        guard !isStarted else { return }
        isStarted = true

        refreshHelperInstallFlags(triggerAsyncVersionCheck: true)
        reconcileHotkey()
        powerMonitor.start()

        guard snapshot.hasBattery else {
            phase = .unavailable
            onStateChange?()
            return
        }

        if isHelperInstalled {
            syncAndEvaluate()
        } else {
            probeHardwareInBackground()
        }
    }

    public func stop() {
        isStarted = false
        debounceTask?.cancel()
        debounceTask = nil
        hardwareWorkerTask?.cancel()
        hardwareWorkerTask = nil
        versionCheckTask?.cancel()
        versionCheckTask = nil
        setupTask?.cancel()
        setupTask = nil
        pendingHardwareSync = false
        pendingHardwareProbe = false
        pendingEvaluation = false
        hotkeyManager.unregister()
        powerMonitor.stop()

        if configuration.restoreChargingOnQuit && stateMachine.isHardwareInhibited && isHelperInstalled {
            helper.allowChargingSynchronously()
            stateMachine.syncHardwareState(isInhibited: false)
            isHardwareInhibited = false
        }
    }

    public func refreshPermissions() {
        refreshHelperInstallFlags(triggerAsyncVersionCheck: true)
        snapshot = powerMonitor.refresh(forceNotify: false)
        if isHelperInstalled && !hasSyncedHardwareStatus && snapshot.hasBattery {
            syncAndEvaluate()
        } else {
            scheduleEvaluation(debounceMilliseconds: 0)
        }
        onStateChange?()
    }

    public func setLimitPercent(_ percent: Int) {
        var updated = configuration
        updated.limitPercent = BatteryLimitConfiguration.clampLimit(percent)
        configuration = updated
    }

    public func setResumeDeltaPercent(_ delta: Int) {
        var updated = configuration
        updated.resumeDeltaPercent = BatteryLimitConfiguration.clampResumeDelta(delta)
        configuration = updated
    }

    public func setToggleShortcut(_ shortcut: GlobalHotkey?) {
        var updated = configuration
        updated.toggleShortcut = shortcut
        configuration = updated
    }

    public var canStartTopUp: Bool {
        snapshot.hasBattery
            && configuration.isEnabled
            && isHelperInstalled
            && !isFirmwareBlocked
            && snapshot.isPluggedIn
            && configuration.limitPercent < 100
            && snapshot.levelPercent < 100
    }

    public func toggleTopUp() {
        guard snapshot.hasBattery, configuration.isEnabled else { return }
        let next = !stateMachine.isTopUpActive
        if next && !canStartTopUp {
            return
        }
        stateMachine.setTopUpActive(next)
        isTopUpActive = next
        scheduleEvaluation(debounceMilliseconds: 0)
        onHUDEvent?(
            DieuthynoBridgePolicy.hudEventForTopUpChange(
                isTopUpActive: next,
                limitPercent: configuration.limitPercent
            )
        )
        onStateChange?()
    }

    public func installHelper() {
        guard !isBusyWithHelper else { return }
        isBusyWithHelper = true
        lastErrorMessage = nil
        isFirmwareBlocked = false
        onStateChange?()

        setupTask?.cancel()
        setupTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.isBusyWithHelper = false
                self.onStateChange?()
            }
            do {
                self.debounceTask?.cancel()
                self.debounceTask = nil
                self.pendingHardwareSync = false
                self.pendingHardwareProbe = false
                self.pendingEvaluation = false
                await self.hardwareWorkerTask?.value
                try await self.helper.installHelper()
                await self.refreshHelperInstallFlagsAsync()
                self.hasSyncedHardwareStatus = false
                self.syncAndEvaluate()
            } catch BatteryHelperError.authorizationCancelled {
                // User cancelled Touch ID / password sheet; leave state clean without scary error.
            } catch {
                self.lastErrorMessage = error.localizedDescription
            }
        }
    }

    public func uninstallHelper() {
        guard !isBusyWithHelper else { return }
        isBusyWithHelper = true
        lastErrorMessage = nil
        onStateChange?()

        setupTask?.cancel()
        setupTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.isBusyWithHelper = false
                self.onStateChange?()
            }
            do {
                self.debounceTask?.cancel()
                self.debounceTask = nil
                self.pendingHardwareSync = false
                self.pendingHardwareProbe = false
                self.pendingEvaluation = false
                await self.hardwareWorkerTask?.value
                try await self.helper.uninstallHelper()
                self.stateMachine.syncHardwareState(isInhibited: false)
                self.stateMachine.setTopUpActive(false)
                self.isHardwareInhibited = false
                self.isTopUpActive = false
                self.hasSyncedHardwareStatus = false
                self.isFirmwareBlocked = false
                await self.refreshHelperInstallFlagsAsync()
            } catch BatteryHelperError.authorizationCancelled {
                // User cancelled authorization.
            } catch {
                self.lastErrorMessage = error.localizedDescription
            }
        }
    }

    public func retryApply() {
        lastErrorMessage = nil
        isFirmwareBlocked = false
        hasSyncedHardwareStatus = false
        refreshHelperInstallFlags(triggerAsyncVersionCheck: true)
        if isHelperInstalled {
            syncAndEvaluate()
        } else {
            probeHardwareInBackground()
        }
        onStateChange?()
    }

    public func openBatterySettings() {
        let candidates = [
            "x-apple.systempreferences:com.apple.Battery-Settings.extension",
            "x-apple.systempreferences:com.apple.preference.battery"
        ]
        for raw in candidates {
            if let url = URL(string: raw), NSWorkspace.shared.open(url) {
                return
            }
        }
    }

    public func makePopoverView(openSettings: @escaping () -> Void) -> AnyView {
        AnyView(
            BatteryLimitPopoverView(utility: self, openSettings: openSettings)
        )
    }

    public func makeSettingsView() -> AnyView {
        AnyView(
            BatteryLimitSettingsView(utility: self)
        )
    }

    // MARK: - Private

    private func refreshHelperInstallFlags(triggerAsyncVersionCheck: Bool) {
        let installed = helper.isHelperInstalled
        isHelperInstalled = installed
        guard installed else {
            versionCheckTask?.cancel()
            versionCheckTask = nil
            helperNeedsUpdate = false
            return
        }

        if let cachedVersion = helper.cachedInstalledHelperVersion() {
            helperNeedsUpdate = (cachedVersion != BatteryHelperManager.expectedHelperVersion)
            return
        }

        guard triggerAsyncVersionCheck else { return }
        versionCheckTask?.cancel()
        versionCheckTask = Task { [weak self] in
            guard let self else { return }
            let version = await self.helper.fetchInstalledHelperVersion()
            guard !Task.isCancelled, self.isHelperInstalled else { return }
            let needsUpdate = (version != BatteryHelperManager.expectedHelperVersion)
            if self.helperNeedsUpdate != needsUpdate {
                self.helperNeedsUpdate = needsUpdate
                self.onStateChange?()
            }
        }
    }

    private func refreshHelperInstallFlagsAsync() async {
        let installed = helper.isHelperInstalled
        isHelperInstalled = installed
        guard installed else {
            versionCheckTask?.cancel()
            versionCheckTask = nil
            helperNeedsUpdate = false
            return
        }
        let version = await helper.fetchInstalledHelperVersion()
        guard !Task.isCancelled, isHelperInstalled else { return }
        helperNeedsUpdate = (version != BatteryHelperManager.expectedHelperVersion)
    }

    private func probeHardwareInBackground() {
        pendingHardwareProbe = true
        ensureHardwareWorkerRunning()
    }

    private func syncAndEvaluate() {
        debounceTask?.cancel()
        debounceTask = nil
        pendingHardwareSync = true
        pendingEvaluation = true
        ensureHardwareWorkerRunning()
    }

    private func scheduleEvaluation(debounceMilliseconds: UInt64) {
        debounceTask?.cancel()
        debounceTask = nil
        if debounceMilliseconds == 0 {
            pendingEvaluation = true
            ensureHardwareWorkerRunning()
            return
        }
        debounceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(debounceMilliseconds))
            guard !Task.isCancelled, let self else { return }
            self.debounceTask = nil
            self.pendingEvaluation = true
            self.ensureHardwareWorkerRunning()
        }
    }

    private func ensureHardwareWorkerRunning() {
        guard hardwareWorkerTask == nil else { return }
        hardwareWorkerTask = Task { [weak self] in
            guard let self else { return }
            await self.runHardwareWorkerLoop()
        }
    }

    private func runHardwareWorkerLoop() async {
        defer {
            hardwareWorkerTask = nil
        }

        while !Task.isCancelled {
            if pendingHardwareSync {
                pendingHardwareSync = false
                pendingHardwareProbe = false
                let syncSucceeded = await performHardwareSync()
                if !syncSucceeded {
                    pendingEvaluation = false
                }
                continue
            }

            if pendingHardwareProbe {
                pendingHardwareProbe = false
                await performHardwareProbe()
                continue
            }

            if pendingEvaluation {
                pendingEvaluation = false
                await performEvaluateAndApply()
                continue
            }

            break
        }
    }

    private func performHardwareProbe() async {
        do {
            let result = try await helper.probeHardware()
            guard !Task.isCancelled else { return }
            activeStrategy = result.strategy
            enforcesHardwareTarget = result.enforcesHardwareTarget
                ?? (result.strategy == "PowerUI" || result.strategy == "BCLM")
            isFirmwareBlocked = false
            lastErrorMessage = nil
        } catch BatteryHelperError.commandFailed(let message, let code) {
            guard !Task.isCancelled else { return }
            if code == "unsupported_hardware" || code == "firmware_blocked" {
                isFirmwareBlocked = true
                lastErrorMessage = message
            }
        } catch {
            // Non-fatal during initial probe.
        }
        onStateChange?()
    }

    private func performHardwareSync() async -> Bool {
        guard isHelperInstalled, snapshot.hasBattery else { return false }
        do {
            let status = try await helper.readStatus()
            guard !Task.isCancelled else { return false }
            activeStrategy = status.strategy
            enforcesHardwareTarget = status.enforcesHardwareTarget
                ?? (status.strategy == "PowerUI" || status.strategy == "BCLM")
            if let reportedVersion = status.helperVersion {
                helperNeedsUpdate = (reportedVersion != BatteryHelperManager.expectedHelperVersion)
            }
            hasSyncedHardwareStatus = true
            isFirmwareBlocked = false
            lastErrorMessage = nil
            let isInhibited = status.inhibited ?? false
            stateMachine.syncHardwareState(
                isInhibited: isInhibited,
                appliedLimitPercent: isInhibited ? (status.activeLimitPercent ?? configuration.limitPercent) : nil
            )
            isHardwareInhibited = stateMachine.isHardwareInhibited
            return true
        } catch BatteryHelperError.commandFailed(let message, let code) {
            guard !Task.isCancelled else { return false }
            if code == "unsupported_hardware" || code == "firmware_blocked" {
                isFirmwareBlocked = true
            }
            lastErrorMessage = message
            onStateChange?()
            return false
        } catch BatteryHelperError.helperNotInstalled {
            guard !Task.isCancelled else { return false }
            await refreshHelperInstallFlagsAsync()
            reportHelperRefusalIfStillInstalled()
            stateMachine.syncHardwareState(isInhibited: false)
            isHardwareInhibited = false
            onStateChange?()
            return false
        } catch {
            guard !Task.isCancelled else { return false }
            lastErrorMessage = error.localizedDescription
            onStateChange?()
            return false
        }
    }

    private func performEvaluateAndApply() async {
        let previousInhibited = stateMachine.isHardwareInhibited
        let previousAppliedLimit = stateMachine.lastAppliedLimitPercent

        // Compute desired phase and hardware action.
        let mode: ChargeEnforcementMode = enforcesHardwareTarget ? .hardwareTarget : .softwareInhibit
        let action = stateMachine.evaluate(
            snapshot: snapshot,
            configuration: configuration,
            enforcementMode: mode
        )
        phase = stateMachine.phase
        isTopUpActive = stateMachine.isTopUpActive
        isHardwareInhibited = stateMachine.isHardwareInhibited

        guard action != .noChange else {
            onStateChange?()
            return
        }

        guard isHelperInstalled else {
            // Roll back assumed hardware state until helper is installed.
            stateMachine.syncHardwareState(isInhibited: false)
            isHardwareInhibited = false
            onStateChange?()
            return
        }

        do {
            let result: SMCHelperResult
            switch action {
            case .inhibitCharging(let limitPercent):
                result = try await helper.inhibitCharging(limitPercent: limitPercent)
            case .allowCharging:
                result = try await helper.allowCharging()
            case .noChange:
                return
            }

            guard !Task.isCancelled else { return }
            switch action {
            case .inhibitCharging:
                activeStrategy = result.strategy ?? activeStrategy
                if let enforces = result.enforcesHardwareTarget {
                    enforcesHardwareTarget = enforces
                } else if let strategy = result.strategy {
                    enforcesHardwareTarget = (strategy == "PowerUI" || strategy == "BCLM")
                }
            case .allowCharging:
                // `--allow` clears every available backend and reports the first that succeeded;
                // never downgrade an already-known hardware-target strategy (e.g. PowerUI).
                if activeStrategy == nil, let strategy = result.strategy {
                    activeStrategy = strategy
                }
                if !enforcesHardwareTarget {
                    if let enforces = result.enforcesHardwareTarget {
                        enforcesHardwareTarget = enforces
                    } else if let strategy = result.strategy {
                        enforcesHardwareTarget = (strategy == "PowerUI" || strategy == "BCLM")
                    }
                }
            case .noChange:
                break
            }

            if let reportedVersion = result.helperVersion {
                helperNeedsUpdate = (reportedVersion != BatteryHelperManager.expectedHelperVersion)
            }
            isFirmwareBlocked = false
            lastErrorMessage = nil

            if let actualInhibited = result.inhibited {
                let actualLimit: Int?
                if actualInhibited {
                    switch action {
                    case .inhibitCharging(let requestedLimit):
                        actualLimit = result.activeLimitPercent ?? requestedLimit
                    case .allowCharging, .noChange:
                        actualLimit = result.activeLimitPercent ?? previousAppliedLimit
                    }
                } else {
                    actualLimit = nil
                }
                stateMachine.syncHardwareState(
                    isInhibited: actualInhibited,
                    appliedLimitPercent: actualLimit
                )
                isHardwareInhibited = actualInhibited
            }
        } catch BatteryHelperError.commandFailed(let message, let code) {
            guard !Task.isCancelled else { return }
            // Roll back optimistic state so a retry will re-attempt the write.
            stateMachine.syncHardwareState(
                isInhibited: previousInhibited,
                appliedLimitPercent: previousAppliedLimit
            )
            isHardwareInhibited = stateMachine.isHardwareInhibited
            if code == "firmware_blocked" || code == "unsupported_hardware" {
                isFirmwareBlocked = true
            }
            lastErrorMessage = message
        } catch BatteryHelperError.helperNotInstalled {
            guard !Task.isCancelled else { return }
            await refreshHelperInstallFlagsAsync()
            reportHelperRefusalIfStillInstalled()
            stateMachine.syncHardwareState(isInhibited: false)
            isHardwareInhibited = false
        } catch {
            guard !Task.isCancelled else { return }
            stateMachine.syncHardwareState(
                isInhibited: previousInhibited,
                appliedLimitPercent: previousAppliedLimit
            )
            isHardwareInhibited = stateMachine.isHardwareInhibited
            lastErrorMessage = error.localizedDescription
        }

        onStateChange?()
    }

    /// `helperNotInstalled` with the files still in place means `sudo -n` refused the command,
    /// for example because the account is not in the `admin` group.
    private func reportHelperRefusalIfStillInstalled() {
        guard isHelperInstalled else { return }
        lastErrorMessage = "macOS did not allow the battery helper to run. Charge Limit needs an administrator account."
    }

    private func reconcileHotkey() {
        let succeeded = hotkeyManager.register(configuration.toggleShortcut)
        hotkeyRegistrationFailed = !succeeded && configuration.toggleShortcut != nil
    }

    private func persistConfiguration() {
        store.save(configuration)
    }
}

// MARK: - Shortcuts

public extension BatteryLimitUtility {
    var settingsShortcuts: [UtilityShortcut] {
        [
            UtilityShortcut(
                id: hotkeyManager.bindingID,
                title: "Toggle Charge Limit",
                shortcut: Binding(
                    get: { self.configuration.toggleShortcut },
                    set: { self.configuration.toggleShortcut = $0 }
                ),
                registrationFailed: hotkeyRegistrationFailed
            )
        ]
    }
}
