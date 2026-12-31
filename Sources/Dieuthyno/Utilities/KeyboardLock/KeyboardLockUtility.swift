import AppKit
import Foundation
import Observation
import DieuthynoCore
import SwiftUI

@MainActor
@Observable
public final class KeyboardLockUtility: DieuthynoUtility {
    private static let configStorageKey = "dieuthyno.keyboardLock.configuration"
    private nonisolated static let screenLockedNotification = Notification.Name("com.apple.screenIsLocked")
    private nonisolated static let accessibilityChangedNotification = Notification.Name("com.apple.accessibility.api")
    /// Posted on `NotificationCenter.default` whenever Keyboard Clean Lock engages or disengages
    /// so companion input utilities (e.g. `KeyRemapsUtility`'s Hyper Key tap) can reset in-flight state.
    public nonisolated static let lockStateDidChangeNotification = Notification.Name("dieuthyno.keyboardLock.lockStateDidChange")

    public let descriptor = UtilityDescriptor(
        id: "keyboard-lock",
        name: "Keyboard Clean Lock",
        shortName: "Key Lock",
        subtitle: "Temporarily block all keyboard input for cleaning",
        symbolName: "keyboard"
    )

    public let requiresAccessibilityPermission = true
    public var onStateChange: (() -> Void)?

    /// Emits a closed-notch HUD event whenever keyboard lock engages or disengages.
    @ObservationIgnored
    public var onHUDEvent: ((DieuthynoBridgeHUDEvent) -> Void)?

    public let permissionManager: AccessibilityPermissionManager

    public var configuration: KeyboardLockConfiguration {
        didSet {
            guard configuration != oldValue else { return }
            persistConfiguration()
            handleConfigurationChange(from: oldValue, to: configuration)
        }
    }

    public private(set) var isLocked: Bool = false
    public private(set) var blockedEventCount: Int = 0
    public private(set) var remainingSeconds: TimeInterval?
    public private(set) var lastUnlockReason: KeyboardUnlockReason?
    public private(set) var lastErrorMessage: String?
    public private(set) var hotkeyRegistrationFailed: Bool = false
    public private(set) var hardwareSnapshot: KeyboardHardwareSnapshot

    @ObservationIgnored
    private let configurationStore: CodableDefaultsStore<KeyboardLockConfiguration>
    @ObservationIgnored
    private let eventTap = KeyboardLockEventTap()
    @ObservationIgnored
    private let hudController = KeyboardLockHUDController()
    @ObservationIgnored
    private let hotkeyManager = GlobalHotkeyManager()
    @ObservationIgnored
    private var stateMachine = KeyboardLockStateMachine()
    @ObservationIgnored
    private var isStarted: Bool = false
    @ObservationIgnored
    private nonisolated(unsafe) var workspaceObservers: [NSObjectProtocol] = []
    @ObservationIgnored
    private nonisolated(unsafe) var distributedObservers: [NSObjectProtocol] = []
    @ObservationIgnored
    private nonisolated(unsafe) var countdownTask: Task<Void, Never>?
    @ObservationIgnored
    private nonisolated(unsafe) var hudCoalesceTask: Task<Void, Never>?
    @ObservationIgnored
    private var lastHUDBlockedUpdateUptime: TimeInterval = 0

    public var isEnabled: Bool {
        get { configuration.isEnabled }
        set { configuration.isEnabled = newValue }
    }

    public var healthState: UtilityHealthState {
        guard configuration.isEnabled else {
            return .disabled
        }
        if !permissionManager.isTrusted {
            return .needsPermission("Accessibility required to lock keyboard")
        }
        if let lastErrorMessage {
            return .error(lastErrorMessage)
        }
        return .active
    }

    public var menuBarSymbolName: String {
        isLocked ? "lock.fill" : "keyboard"
    }

    public var menuBarTitle: String? {
        guard isLocked else { return nil }
        return KeyboardLockStateMachine.formatMenuBarTitle(state: stateMachine.state, now: Date())
    }

    public var statusLine: String {
        guard configuration.isEnabled else {
            return "Keyboard lock off"
        }
        if !permissionManager.isTrusted {
            return "Accessibility required"
        }
        if isLocked {
            if let remaining = remainingSeconds {
                return "Locked · \(KeyboardLockStateMachine.formatCountdown(seconds: remaining)) remaining"
            }
            if blockedEventCount > 0 {
                return "Locked · \(blockedEventCount) \(blockedEventCount == 1 ? "key" : "keys") blocked"
            }
            return "Keyboard locked for cleaning"
        }
        if configuration.autoUnlockSeconds > 0 {
            return "Ready · Auto-unlock \(KeyboardLockConfiguration.formatAutoUnlockPreset(configuration.autoUnlockSeconds))"
        }
        return "Ready · Manual unlock"
    }

    public var directActionLabel: String? {
        isEnabled ? (isLocked ? "Unlock" : "Lock") : nil
    }

    // MARK: - Lifecycle

    public init(
        permissionManager: AccessibilityPermissionManager,
        defaults: UserDefaults = .standard
    ) {
        self.permissionManager = permissionManager
        let configurationStore = CodableDefaultsStore<KeyboardLockConfiguration>(
            key: Self.configStorageKey,
            defaults: defaults,
            category: "KeyboardLock"
        )
        self.configurationStore = configurationStore
        self.configuration = configurationStore.load(default: KeyboardLockConfiguration())
        self.hardwareSnapshot = BuiltInKeyboardDetector.snapshot()

        self.hudController.onUnlockRequested = { [weak self] in
            self?.unlockKeyboard(reason: .manual)
        }

        self.hotkeyManager.onHotKeyPressed = { [weak self] in
            self?.handleGlobalHotkeyPressed()
        }

        self.eventTap.setCallbacks(
            onBlockedKeystroke: { [weak self] in
                self?.handleBlockedKeystroke()
            },
            onToggleHotkeyPressed: { [weak self] in
                self?.unlockKeyboard(reason: .hotkey)
            },
            onTapRunningChanged: { [weak self] running in
                guard let self else { return }
                if !running && self.isLocked {
                    self.lastErrorMessage = "Keyboard event tap stopped unexpectedly."
                    self.unlockKeyboard(reason: .tapFailed)
                }
            }
        )
    }

    deinit {
        countdownTask?.cancel()
        hudCoalesceTask?.cancel()
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers {
            workspaceCenter.removeObserver(observer)
        }
        let distributedCenter = DistributedNotificationCenter.default()
        for observer in distributedObservers {
            distributedCenter.removeObserver(observer)
        }
        let tap = eventTap
        Task { @MainActor in
            tap.stop()
        }
    }

    public func start() {
        guard !isStarted else { return }
        isStarted = true
        installFailsafeObservers()
        reconcileHotkey()
        if configuration.isEnabled && !permissionManager.isTrusted {
            permissionManager.startPollingIfNeeded()
        }
        onStateChange?()
    }

    public func stop() {
        isStarted = false
        unlockKeyboard(reason: .appTermination)
        stopCountdownTask()
        cancelHUDCoalesceTask()
        removeFailsafeObservers()
        hotkeyManager.unregister()
        eventTap.stop()
        hudController.cleanup()
    }

    public func toggle() {
        if !configuration.isEnabled {
            configuration.isEnabled = true
        }
        toggleLock()
    }

    public func performDirectAction() {
        toggleLock()
    }

    public func refreshPermissions() {
        let trusted = permissionManager.refresh()
        if trusted {
            lastErrorMessage = nil
        } else if isLocked {
            unlockKeyboard(reason: .permissionRevoked)
            return
        }
        onStateChange?()
    }

    public func requestAccessibilityPermission() {
        permissionManager.requestPermissionPrompt()
    }

    public func resetAndRequestAccessibilityPermission() {
        permissionManager.resetAndRequestPermission()
    }

    // MARK: - Lock / Unlock Actions

    public func lockKeyboard(triggeredByHotkey: Bool = false) {
        guard configuration.isEnabled else { return }
        guard !isLocked else { return }

        let trusted = permissionManager.refresh()
        guard trusted else {
            permissionManager.startPollingIfNeeded()
            onStateChange?()
            return
        }

        lastErrorMessage = nil
        let latestHardware = BuiltInKeyboardDetector.snapshot()
        hardwareSnapshot = latestHardware

        eventTap.configure(
            isLocked: true,
            scope: configuration.lockScope,
            hardwareSnapshot: latestHardware,
            toggleHotkey: configuration.toggleHotkey,
            lockedViaHotkey: triggeredByHotkey
        )

        guard eventTap.start() else {
            eventTap.stop()
            lastErrorMessage = "Could not create keyboard event tap. Verify Accessibility permission."
            lastUnlockReason = .tapFailed
            onStateChange?()
            return
        }

        let now = Date()
        _ = stateMachine.lock(now: now, autoUnlockSeconds: configuration.autoUnlockSeconds)
        isLocked = true
        blockedEventCount = 0
        remainingSeconds = stateMachine.remainingSeconds(at: now)
        lastUnlockReason = nil
        lastHUDBlockedUpdateUptime = 0
        cancelHUDCoalesceTask()

        if configuration.showFloatingHUD {
            NotificationCenter.default.post(name: .dieuthynoRequestDismissPopover, object: nil)
            updateHUD(now: now)
        }

        NotificationCenter.default.post(
            name: Self.lockStateDidChangeNotification,
            object: nil,
            userInfo: ["isLocked": true]
        )

        reconcileCountdownTask()
        onStateChange?()

        let detail: String
        if configuration.autoUnlockSeconds > 0 {
            detail = "Auto-unlock in \(KeyboardLockConfiguration.formatAutoUnlockPreset(configuration.autoUnlockSeconds))"
        } else {
            detail = configuration.lockScope == .builtInOnly ? "Built-in keyboard blocked" : "All keyboards blocked"
        }
        emitLockStateHUD(detail: detail)
    }

    public func unlockKeyboard(reason: KeyboardUnlockReason = .manual) {
        // Always tear down the event tap unconditionally as a failsafe.
        eventTap.setLocked(false)
        eventTap.stop()
        stopCountdownTask()
        cancelHUDCoalesceTask()
        hudController.hide(animated: reason != .appTermination)

        let didUnlock = stateMachine.unlock(reason: reason)
        isLocked = false
        blockedEventCount = 0
        remainingSeconds = nil

        if didUnlock {
            lastUnlockReason = reason
            NotificationCenter.default.post(
                name: Self.lockStateDidChangeNotification,
                object: nil,
                userInfo: ["isLocked": false]
            )
            onStateChange?()
            emitLockStateHUD(detail: reason.displayMessage)
        }
    }

    public func toggleLock() {
        if isLocked {
            unlockKeyboard(reason: .manual)
        } else {
            lockKeyboard()
        }
    }

    public func refreshHardwareSnapshot() {
        hardwareSnapshot = BuiltInKeyboardDetector.snapshot()
    }

    // MARK: - Views

    public func makePopoverView(openSettings: @escaping () -> Void) -> AnyView {
        AnyView(
            KeyboardLockPopoverView(utility: self, openSettings: openSettings)
        )
    }

    public func makeSettingsView() -> AnyView {
        AnyView(
            KeyboardLockSettingsView(utility: self)
        )
    }

    // MARK: - Private

    private func handleGlobalHotkeyPressed() {
        guard configuration.isEnabled else { return }
        if isLocked {
            unlockKeyboard(reason: .hotkey)
        } else {
            lockKeyboard(triggeredByHotkey: true)
        }
    }

    private func handleBlockedKeystroke() {
        guard isLocked else { return }
        let updated = stateMachine.recordBlockedEvent()
        blockedEventCount = updated
        guard configuration.showFloatingHUD else { return }

        // Coalesce HUD updates to ~10Hz during rapid keyboard wiping so we never flood
        // MainActor, StatusBarController, or BoringNotchBridge on every keystroke.
        let nowUptime = ProcessInfo.processInfo.systemUptime
        let elapsed = nowUptime - lastHUDBlockedUpdateUptime
        if elapsed >= 0.1 {
            cancelHUDCoalesceTask()
            lastHUDBlockedUpdateUptime = nowUptime
            updateHUD(now: Date())
        } else if hudCoalesceTask == nil {
            let remainingMs = max(10, Int(((0.1 - elapsed) * 1000.0).rounded()))
            hudCoalesceTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(remainingMs))
                guard !Task.isCancelled, let self, self.isLocked else { return }
                self.hudCoalesceTask = nil
                self.lastHUDBlockedUpdateUptime = ProcessInfo.processInfo.systemUptime
                self.updateHUD(now: Date())
            }
        }
    }

    private func handleConfigurationChange(
        from oldValue: KeyboardLockConfiguration,
        to newValue: KeyboardLockConfiguration
    ) {
        if !newValue.isEnabled {
            unlockKeyboard(reason: .utilityDisabled)
            reconcileHotkey()
            onStateChange?()
            return
        }

        if newValue.isEnabled != oldValue.isEnabled && !permissionManager.isTrusted {
            permissionManager.startPollingIfNeeded()
        }

        if newValue.isEnabled != oldValue.isEnabled || newValue.toggleHotkey != oldValue.toggleHotkey {
            reconcileHotkey()
        }

        if isLocked {
            if newValue.autoUnlockSeconds != oldValue.autoUnlockSeconds {
                let now = Date()
                _ = stateMachine.updateAutoUnlock(seconds: newValue.autoUnlockSeconds, now: now)
                remainingSeconds = stateMachine.remainingSeconds(at: now)
                stopCountdownTask()
                reconcileCountdownTask()
            }

            eventTap.updateScope(newValue.lockScope, toggleHotkey: newValue.toggleHotkey)
            if newValue.showFloatingHUD {
                updateHUD(now: Date())
            } else {
                cancelHUDCoalesceTask()
                hudController.hide(animated: true)
            }
        }

        onStateChange?()
    }

    private func updateHUD(now: Date) {
        guard isLocked, configuration.showFloatingHUD else { return }
        let countdownText = stateMachine.remainingSeconds(at: now).map {
            KeyboardLockStateMachine.formatCountdown(seconds: $0)
        }
        hudController.showOrUpdate(
            remainingCountdownText: countdownText,
            blockedEventCount: blockedEventCount,
            showBlockedKeyCount: configuration.showBlockedKeyCount,
            showHardwareKeyNote: configuration.showHardwareKeyNote,
            lockScope: configuration.lockScope,
            unlockShortcutDisplay: configuration.toggleHotkey?.displayString
        )
    }

    private func reconcileCountdownTask() {
        guard isLocked, stateMachine.state.autoUnlockAt != nil else {
            stopCountdownTask()
            return
        }
        guard countdownTask == nil else { return }

        countdownTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                self.handleCountdownTick()
            }
        }
    }

    private func handleCountdownTick() {
        guard isLocked else {
            stopCountdownTask()
            return
        }

        if !permissionManager.refresh() {
            unlockKeyboard(reason: .permissionRevoked)
            return
        }

        let now = Date()
        switch stateMachine.tick(now: now) {
        case .autoUnlocked:
            eventTap.setLocked(false)
            eventTap.stop()
            stopCountdownTask()
            cancelHUDCoalesceTask()
            hudController.hide(animated: true)
            isLocked = false
            blockedEventCount = 0
            remainingSeconds = nil
            lastUnlockReason = .autoUnlockTimer
            NotificationCenter.default.post(
                name: Self.lockStateDidChangeNotification,
                object: nil,
                userInfo: ["isLocked": false]
            )
            onStateChange?()
            emitLockStateHUD(detail: KeyboardUnlockReason.autoUnlockTimer.displayMessage)

        case .locked(let remaining, _):
            remainingSeconds = remaining
            if configuration.showFloatingHUD {
                updateHUD(now: now)
            }
            onStateChange?()

        case .unlocked:
            stopCountdownTask()
        }
    }

    private func stopCountdownTask() {
        countdownTask?.cancel()
        countdownTask = nil
    }

    private func cancelHUDCoalesceTask() {
        hudCoalesceTask?.cancel()
        hudCoalesceTask = nil
    }

    private func installFailsafeObservers() {
        guard workspaceObservers.isEmpty && distributedObservers.isEmpty else { return }

        let workspaceCenter = NSWorkspace.shared.notificationCenter
        let willSleepObserver = workspaceCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.unlockKeyboard(reason: .systemSleep)
            }
        }

        let screensDidSleepObserver = workspaceCenter.addObserver(
            forName: NSWorkspace.screensDidSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.unlockKeyboard(reason: .screenSleep)
            }
        }

        workspaceObservers = [willSleepObserver, screensDidSleepObserver]

        let distributedCenter = DistributedNotificationCenter.default()
        let screenLockObserver = distributedCenter.addObserver(
            forName: Self.screenLockedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.unlockKeyboard(reason: .screenLocked)
            }
        }

        let accessibilityObserver = distributedCenter.addObserver(
            forName: Self.accessibilityChangedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if !self.permissionManager.refresh() && self.isLocked {
                    self.unlockKeyboard(reason: .permissionRevoked)
                }
            }
        }

        distributedObservers = [screenLockObserver, accessibilityObserver]
    }

    private func removeFailsafeObservers() {
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers {
            workspaceCenter.removeObserver(observer)
        }
        workspaceObservers.removeAll()

        let distributedCenter = DistributedNotificationCenter.default()
        for observer in distributedObservers {
            distributedCenter.removeObserver(observer)
        }
        distributedObservers.removeAll()
    }

    private func reconcileHotkey() {
        let shortcut = (isStarted && configuration.isEnabled) ? configuration.toggleHotkey : nil
        let succeeded = hotkeyManager.register(shortcut)
        hotkeyRegistrationFailed = !succeeded && shortcut != nil
    }

    private func persistConfiguration() {
        configurationStore.save(configuration)
    }

    private func emitLockStateHUD(detail: String?) {
        onHUDEvent?(
            DieuthynoBridgeHUDEvent(
                utilityID: id,
                title: isLocked ? "Keyboard Locked" : "Keyboard Unlocked",
                subtitle: detail ?? statusLine,
                symbolName: isLocked ? "lock.fill" : "lock.open.fill",
                accent: isLocked ? .orange : .green,
                duration: 2.2
            )
        )
    }
}

// MARK: - Shortcuts

public extension KeyboardLockUtility {
    var settingsShortcuts: [UtilityShortcut] {
        [
            UtilityShortcut(
                id: hotkeyManager.bindingID,
                title: "Toggle Keyboard Clean Lock",
                shortcut: Binding(
                    get: { self.configuration.toggleHotkey },
                    set: { self.configuration.toggleHotkey = $0 }
                ),
                registrationFailed: hotkeyRegistrationFailed
            )
        ]
    }
}
