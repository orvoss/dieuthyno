import AppKit
import Foundation
import Observation
import DieuthynoCore
import SwiftUI

@MainActor
@Observable
public final class KeepAwakeUtility: DieuthynoUtility {
    private static let configStorageKey = "dieuthyno.utility.keepAwake.configuration"

    public let descriptor = UtilityDescriptor(
        id: "keep-awake",
        name: "Keep Awake",
        shortName: "Awake",
        subtitle: "Prevent display or system sleep",
        symbolName: "cup.and.saucer"
    )

    public let requiresAccessibilityPermission = false
    public var onStateChange: (() -> Void)?
    @ObservationIgnored
    public var onHUDEvent: ((DieuthynoBridgeHUDEvent) -> Void)?

    public var configuration: KeepAwakeConfiguration {
        didSet {
            guard configuration != oldValue else { return }
            persistConfiguration()
            if configuration.toggleShortcut != oldValue.toggleShortcut {
                reconcileHotkey()
            }
            reconcileObservers()
            evaluateAndApply(notify: true)
        }
    }

    public private(set) var status: KeepAwakeStatus = .inactive
    public private(set) var batterySnapshot: BatterySnapshot = .noBattery
    public private(set) var assertionFailed: Bool = false
    public private(set) var hotkeyRegistrationFailed: Bool = false
    public private(set) var closedLidState: KeepAwakeClosedLidState = .off
    public let lidSleep: LidSleepController
    /// Closed-lid and power-adapter options only apply to Macs with a battery.
    public let isPortableMac = BatteryPowerMonitor.readCurrentSnapshot().hasBattery

    private enum StatusCase: Equatable {
        case inactive
        case activeIndefinite(KeepAwakeTrigger)
        case activeTimed
        case pausedLowBattery(Int, Int, Bool)

        init(_ status: KeepAwakeStatus) {
            switch status {
            case .inactive:
                self = .inactive
            case .activeIndefinite(let trigger):
                self = .activeIndefinite(trigger)
            case .activeTimed:
                self = .activeTimed
            case .pausedLowBattery(let percent, let threshold, let wasAppTriggered):
                self = .pausedLowBattery(percent, threshold, wasAppTriggered)
            }
        }
    }

    private struct RenderedState: Equatable {
        let menuBarTitle: String?
        let menuBarSymbolName: String
        let healthState: UtilityHealthState
        let statusCase: StatusCase
        let sleepMode: KeepAwakeSleepMode
        let watchedAppCount: Int
    }

    private struct CountdownScheduleKey: Equatable {
        let expiresAt: Date
        let sleepUntilExpiryOnly: Bool
    }

    @ObservationIgnored
    private let configStore: CodableDefaultsStore<KeepAwakeConfiguration>
    @ObservationIgnored
    private let assertionManager = PowerAssertionManager()
    @ObservationIgnored
    private let batteryMonitor = BatteryPowerMonitor()
    @ObservationIgnored
    private let hotkeyManager = GlobalHotkeyManager()
    @ObservationIgnored
    private var stateMachine = KeepAwakeStateMachine()
    @ObservationIgnored
    private var isStarted: Bool = false
    @ObservationIgnored
    private var isBatteryMonitorRunning: Bool = false
    @ObservationIgnored
    private var isMenuBarPinned: Bool?
    @ObservationIgnored
    private var isPopoverVisible: Bool = false
    @ObservationIgnored
    private var bundleDisplayNameCache: [String: String] = [:]
    @ObservationIgnored
    private var lastNotifiedRenderedState: RenderedState?
    @ObservationIgnored
    private var countdownScheduleKey: CountdownScheduleKey?
    @ObservationIgnored
    private nonisolated(unsafe) var workspaceObservers: [NSObjectProtocol] = []
    @ObservationIgnored
    private nonisolated(unsafe) var thermalObserver: NSObjectProtocol?
    @ObservationIgnored
    private nonisolated(unsafe) var countdownTask: Task<Void, Never>?

    public var isEnabled: Bool {
        get { status.isSessionActive }
        set {
            if newValue {
                startSession(preset: configuration.defaultDuration)
            } else {
                stopSession()
            }
        }
    }

    public var healthState: UtilityHealthState {
        if assertionFailed {
            return .error("Could not create sleep assertion")
        }
        if let message = closedLidErrorMessage {
            return .error(message)
        }
        return status.shouldHoldAssertion ? .active : .disabled
    }

    public var menuBarSymbolName: String {
        status.shouldHoldAssertion ? "cup.and.saucer.fill" : "cup.and.saucer"
    }

    public var menuBarTitle: String? {
        guard configuration.showStatusInMenuBarWhenPinned else { return nil }
        return KeepAwakeStateMachine.formatMenuBarReadout(status: status)
    }

    public var statusLine: String {
        if assertionFailed {
            return "Sleep assertion failed"
        }
        switch status {
        case .inactive:
            if configuration.autoActivateForApps && !configuration.triggerAppBundleIdentifiers.isEmpty {
                return "Idle · Watching \(configuration.triggerAppBundleIdentifiers.count) app\(configuration.triggerAppBundleIdentifiers.count == 1 ? "" : "s")"
            }
            return "Sleep allowed"
        case .activeIndefinite(let trigger):
            switch trigger {
            case .manual:
                return "Awake indefinitely · \(configuration.sleepMode.displayName)"
            case .appRunning(let bundleID):
                return "Awake for \(displayName(forBundleID: bundleID))"
            case .powerAdapter:
                return "Awake while on power"
            }
        case .activeTimed(let expiresAt, _):
            // Not the stored remaining time: nothing re-evaluates it while the countdown is hidden.
            let remaining = max(0, expiresAt.timeIntervalSinceNow)
            return "\(KeepAwakeStateMachine.formatCountdown(seconds: remaining)) remaining"
        case .pausedLowBattery(let percent, _, _):
            return "Paused · Battery at \(percent)%"
        }
    }

    /// Set while closed-lid mode should be active but could not be applied.
    public var closedLidErrorMessage: String? {
        closedLidState == .active ? lidSleep.errorMessage : nil
    }

    public var closedLidStatusText: String? {
        if let message = lidSleep.errorMessage {
            return message
        }
        switch closedLidState {
        case .off:
            return nil
        case .idle:
            return "Applies while Keep Awake is on."
        case .waitingForPower:
            return "Waiting for the power adapter. Closing the lid will sleep the Mac."
        case .pausedHot:
            return "Paused because the Mac is hot. Closing the lid will sleep the Mac."
        case .active:
            return "You can close the lid and the Mac keeps running."
        }
    }

    public init(defaults: UserDefaults = .standard) {
        let configStore = CodableDefaultsStore<KeepAwakeConfiguration>(
            key: Self.configStorageKey,
            defaults: defaults,
            category: "KeepAwake"
        )
        self.configStore = configStore
        self.configuration = configStore.load(default: KeepAwakeConfiguration())
        self.lidSleep = LidSleepController(defaults: defaults)

        self.lidSleep.onChange = { [weak self] in
            self?.notifyStateChangeIfNeeded()
        }

        self.batteryMonitor.onSnapshotChanged = { [weak self] snapshot in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.batterySnapshot = snapshot
                self.evaluateAndApply(notify: true)
            }
        }

        self.hotkeyManager.onHotKeyPressed = { [weak self] in
            guard let self else { return }
            self.toggle()
            self.onHUDEvent?(
                DieuthynoBridgePolicy.hudEventForUtilityToggle(
                    utilityID: self.id,
                    name: self.descriptor.name,
                    symbolName: self.menuBarSymbolName,
                    isEnabled: self.isEnabled
                )
            )
        }
    }

    deinit {
        countdownTask?.cancel()
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers {
            workspaceCenter.removeObserver(observer)
        }
        if let thermalObserver {
            NotificationCenter.default.removeObserver(thermalObserver)
        }
    }

    public func start() {
        guard !isStarted else { return }
        isStarted = true
        reconcileHotkey()
        if configuration.startSessionAtLaunch {
            stateMachine.startManual(preset: configuration.defaultDuration, now: Date())
        }
        reconcileObservers()
        evaluateAndApply(notify: true)
    }

    public func stop() {
        isStarted = false
        stopCountdownTask()
        removeWorkspaceObservers()
        stopBatteryMonitorIfNeeded()
        hotkeyManager.unregister()
        removeThermalObserver()
        assertionManager.release()
        lidSleep.restoreSynchronously()
        closedLidState = .off
        stateMachine = KeepAwakeStateMachine()
        bundleDisplayNameCache.removeAll()
        status = .inactive
        assertionFailed = false
        notifyStateChangeIfNeeded()
    }

    public func refreshPermissions() {
        lidSleep.refreshAuthorization()
    }

    /// Turns closed-lid mode on or off, asking for administrator approval the first time.
    public func setKeepAwakeWithLidClosed(_ enabled: Bool) {
        guard enabled else {
            configuration.keepAwakeWithLidClosed = false
            return
        }
        Task {
            guard await lidSleep.authorize() else { return }
            if configuration.keepAwakeWithLidClosed {
                evaluateAndApply(notify: true)
            } else {
                configuration.keepAwakeWithLidClosed = true
            }
        }
    }

    public func removeLidAuthorization() {
        Task {
            guard await lidSleep.removeAuthorization() else { return }
            configuration.keepAwakeWithLidClosed = false
        }
    }

    public func openLockScreenSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Lock-Screen-Settings.extension") else { return }
        NSWorkspace.shared.open(url)
    }

    /// Notifies the utility when it is pinned to or unpinned from the macOS menu bar so
    /// multi-hour countdowns can sleep straight until expiry when unpinned.
    public func setMenuBarPinned(_ pinned: Bool) {
        guard isMenuBarPinned != pinned else { return }
        isMenuBarPinned = pinned
        reconcileCountdownTask()
    }

    /// Keeps the countdown in the popover header current while it is on screen.
    public func setPopoverVisible(_ visible: Bool) {
        guard isPopoverVisible != visible else { return }
        isPopoverVisible = visible
        if visible {
            evaluateAndApply(notify: false)
        } else {
            reconcileCountdownTask()
        }
    }

    public func startSession(preset: KeepAwakeDurationPreset) {
        stateMachine.startManual(preset: preset, now: Date())
        reconcileObservers()
        evaluateAndApply(notify: true)
    }

    public func startCustomSession() {
        startSession(preset: configuration.customDurationPreset)
    }

    public func extendSession(byMinutes minutes: Int) {
        stateMachine.extendSession(byMinutes: minutes, now: Date())
        reconcileObservers()
        evaluateAndApply(notify: true)
    }

    public func stopSession() {
        stateMachine.stop(runningAppBundleIDs: currentRunningBundleIDs(), config: configuration)
        evaluateAndApply(notify: true)
        reconcileObservers()
    }

    public func addTriggerApp(_ bundleIdentifier: String) {
        var updated = configuration
        updated.addTriggerApp(bundleIdentifier)
        configuration = updated
    }

    public func removeTriggerApp(_ bundleIdentifier: String) {
        bundleDisplayNameCache.removeValue(forKey: bundleIdentifier.lowercased())
        var updated = configuration
        updated.removeTriggerApp(bundleIdentifier)
        configuration = updated
    }

    public func displayName(forBundleID bundleID: String) -> String {
        let key = bundleID.lowercased()
        if let cached = bundleDisplayNameCache[key] {
            return cached
        }
        let resolved: String
        if let running = NSWorkspace.shared.runningApplications.first(where: {
            $0.bundleIdentifier?.lowercased() == key
        }), let name = running.localizedName, !name.isEmpty {
            resolved = name
        } else if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            resolved = appURL.deletingPathExtension().lastPathComponent
        } else {
            resolved = bundleID
        }
        bundleDisplayNameCache[key] = resolved
        return resolved
    }

    public func makePopoverView(openSettings: @escaping () -> Void) -> AnyView {
        AnyView(
            KeepAwakePopoverView(utility: self, openSettings: openSettings)
        )
    }

    public func makeSettingsView() -> AnyView {
        AnyView(
            KeepAwakeSettingsView(utility: self)
        )
    }

    // MARK: - Private

    private var currentRenderedState: RenderedState {
        RenderedState(
            menuBarTitle: menuBarTitle,
            menuBarSymbolName: menuBarSymbolName,
            healthState: healthState,
            statusCase: StatusCase(status),
            sleepMode: configuration.sleepMode,
            watchedAppCount: configuration.autoActivateForApps ? configuration.triggerAppBundleIdentifiers.count : 0
        )
    }

    private func notifyStateChangeIfNeeded() {
        let current = currentRenderedState
        guard current != lastNotifiedRenderedState else { return }
        lastNotifiedRenderedState = current
        onStateChange?()
    }

    private func evaluateAndApply(notify: Bool) {
        let needsBatterySnapshot = configuration.disableOnLowBattery
            || configuration.autoActivateOnPowerAdapter
            || configuration.keepAwakeWithLidClosed
        if needsBatterySnapshot && !isBatteryMonitorRunning {
            batterySnapshot = BatteryPowerMonitor.readCurrentSnapshot()
        }

        let newStatus = stateMachine.evaluate(
            now: Date(),
            battery: batterySnapshot,
            runningAppBundleIDs: currentRunningBundleIDs(),
            config: configuration
        )
        status = newStatus

        if newStatus.shouldHoldAssertion {
            let acquired = assertionManager.acquire(mode: configuration.sleepMode)
            assertionFailed = !acquired
        } else {
            assertionManager.release()
            assertionFailed = false
        }

        let thermalState = ProcessInfo.processInfo.thermalState
        closedLidState = KeepAwakeClosedLidState.evaluate(
            status: newStatus,
            battery: batterySnapshot,
            isThermallyConstrained: thermalState == .serious || thermalState == .critical,
            config: configuration
        )
        if isStarted {
            lidSleep.setLidAwake(closedLidState == .active)
        }

        reconcileCountdownTask()
        reconcileBatteryMonitor()

        _ = notify
        notifyStateChangeIfNeeded()
    }

    private func currentRunningBundleIDs() -> Set<String> {
        guard configuration.autoActivateForApps && !configuration.triggerAppBundleIdentifiers.isEmpty else {
            return []
        }
        var result: Set<String> = []
        for app in NSWorkspace.shared.runningApplications where !app.isTerminated {
            if let bundleID = app.bundleIdentifier?.lowercased() {
                result.insert(bundleID)
            }
        }
        return result
    }

    private func reconcileObservers() {
        guard isStarted else { return }
        reconcileBatteryMonitor()

        if configuration.keepAwakeWithLidClosed && configuration.lidClosedPauseWhenHot {
            installThermalObserverIfNeeded()
        } else {
            removeThermalObserver()
        }

        let needsWorkspaceWatch = configuration.autoActivateForApps && !configuration.triggerAppBundleIdentifiers.isEmpty
        if needsWorkspaceWatch {
            installWorkspaceObserversIfNeeded()
        } else {
            removeWorkspaceObservers()
        }
    }

    private func reconcileBatteryMonitor() {
        guard isStarted else { return }
        let needsLowBatteryWatch = configuration.disableOnLowBattery && (
            status.isSessionActive ||
            (configuration.autoActivateForApps && !configuration.triggerAppBundleIdentifiers.isEmpty)
        )
        let needsLidPowerWatch = configuration.keepAwakeWithLidClosed
            && configuration.lidClosedOnlyOnPowerAdapter
            && status.isSessionActive
        let needsBatteryWatch = needsLowBatteryWatch
            || needsLidPowerWatch
            || configuration.autoActivateOnPowerAdapter

        if needsBatteryWatch {
            if !isBatteryMonitorRunning {
                isBatteryMonitorRunning = true
                batteryMonitor.start()
            }
        } else {
            stopBatteryMonitorIfNeeded()
        }
    }

    private func stopBatteryMonitorIfNeeded() {
        guard isBatteryMonitorRunning else { return }
        isBatteryMonitorRunning = false
        batteryMonitor.stop()
    }

    private func installThermalObserverIfNeeded() {
        guard thermalObserver == nil else { return }
        thermalObserver = NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.evaluateAndApply(notify: true)
            }
        }
    }

    private func removeThermalObserver() {
        guard let thermalObserver else { return }
        NotificationCenter.default.removeObserver(thermalObserver)
        self.thermalObserver = nil
    }

    private func installWorkspaceObserversIfNeeded() {
        guard workspaceObservers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        let launchObserver = center.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.evaluateAndApply(notify: true)
            }
        }
        let terminateObserver = center.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.evaluateAndApply(notify: true)
            }
        }
        workspaceObservers = [launchObserver, terminateObserver]
    }

    private func removeWorkspaceObservers() {
        guard !workspaceObservers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers {
            center.removeObserver(observer)
        }
        workspaceObservers.removeAll()
    }

    private var shouldSleepUntilExpiryOnly: Bool {
        if case .pausedLowBattery = status {
            return true
        }
        if isPopoverVisible {
            return false
        }
        if !configuration.showStatusInMenuBarWhenPinned {
            return true
        }
        if isMenuBarPinned == false {
            return true
        }
        return false
    }

    private func nextCountdownSleepSeconds(now: Date) -> TimeInterval? {
        guard case .timed(let expiresAt) = stateMachine.manualSession else {
            return nil
        }
        let remaining = expiresAt.timeIntervalSince(now)
        guard remaining > 0 else {
            return 0.05
        }

        if shouldSleepUntilExpiryOnly {
            return remaining + 0.1
        }

        // Sleep straight to the next minute boundary while > 60s remain;
        // switch to 1s ticks only during the final minute.
        if remaining > 60.0 {
            let currentCeilingMinutes = Int(ceil(remaining / 60.0))
            let nextBoundarySeconds = Double(max(1, currentCeilingMinutes - 1)) * 60.0
            let delay = max(0.25, remaining - nextBoundarySeconds)
            return delay + 0.05
        }
        return min(1.0, max(0.1, remaining + 0.05))
    }

    private func reconcileCountdownTask() {
        guard case .timed(let expiresAt) = stateMachine.manualSession else {
            stopCountdownTask()
            return
        }

        let newKey = CountdownScheduleKey(
            expiresAt: expiresAt,
            sleepUntilExpiryOnly: shouldSleepUntilExpiryOnly
        )
        if countdownTask != nil && countdownScheduleKey == newKey {
            return
        }

        stopCountdownTask()
        countdownScheduleKey = newKey
        countdownTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let delay = self?.nextCountdownSleepSeconds(now: Date()) else {
                    return
                }
                do {
                    try await Task.sleep(for: .seconds(delay))
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                self?.evaluateAndApply(notify: false)
            }
        }
    }

    private func stopCountdownTask() {
        countdownTask?.cancel()
        countdownTask = nil
        countdownScheduleKey = nil
    }

    private func reconcileHotkey() {
        let shortcut = configuration.toggleShortcut
        let succeeded = hotkeyManager.register(shortcut)
        hotkeyRegistrationFailed = !succeeded && shortcut != nil
    }

    private func persistConfiguration() {
        configStore.save(configuration)
    }
}

// MARK: - Shortcuts

public extension KeepAwakeUtility {
    var settingsShortcuts: [UtilityShortcut] {
        [
            UtilityShortcut(
                id: hotkeyManager.bindingID,
                title: "Toggle Keep Awake",
                shortcut: Binding(
                    get: { self.configuration.toggleShortcut },
                    set: { self.configuration.toggleShortcut = $0 }
                ),
                registrationFailed: hotkeyRegistrationFailed
            )
        ]
    }
}
