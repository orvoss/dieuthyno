import AppKit
import Foundation
import Observation
import DieuthynoCore
import DieuthynoNotch
import SwiftUI

/// Surfaces the Maccy clipboard manager inside dieuthyno: one tile / pinned menu bar icon / hotkey
/// that opens Maccy's history popup, so Maccy's own menu bar icon can stay hidden.
@MainActor
@Observable
public final class MaccyUtility: DieuthynoUtility {
    private static let configStorageKey = "dieuthyno.utility.maccy.configuration"

    public let descriptor = UtilityDescriptor(
        id: "maccy-clipboard",
        name: "Maccy Clipboard",
        shortName: "Clipboard",
        subtitle: "Access Maccy clipboard history through dieuthyno",
        symbolName: "clipboard"
    )

    /// Needed to synthesize Maccy's popup shortcut with `CGEvent`.
    public let requiresAccessibilityPermission = true
    public var onStateChange: (() -> Void)?

    public let permissionManager: AccessibilityPermissionManager

    public var configuration: MaccyConfiguration {
        didSet {
            guard configuration != oldValue else { return }
            persistConfiguration()
            if configuration.dieuthynoTriggerShortcut != oldValue.dieuthynoTriggerShortcut
                || configuration.customPopupShortcut != oldValue.customPopupShortcut
                || configuration.isEnabled != oldValue.isEnabled {
                reconcileHotkey()
            }
            if configuration.isEnabled != oldValue.isEnabled {
                reconcilePermissionWatching()
            }
            onStateChange?()
        }
    }

    public private(set) var bridgeState: MaccyBridgeState
    public private(set) var hotkeyRegistrationFailed: Bool = false
    /// Short, user-facing note about the last action that did not fully succeed.
    public private(set) var lastActionMessage: String?
    /// `true` after a preference was changed while Maccy was running.
    public private(set) var needsMaccyRestart: Bool = false
    public private(set) var isBusyWithMaccy: Bool = false
    public private(set) var isRequestingPreferencesAccess: Bool = false

    private let configStore: CodableDefaultsStore<MaccyConfiguration>
    private let bridge: MaccyBridge
    private let hotkeyManager = GlobalHotkeyManager()

    @ObservationIgnored
    private var triggerTask: Task<Void, Never>?
    @ObservationIgnored
    private var refreshTask: Task<Void, Never>?
    @ObservationIgnored
    private var refreshGeneration: UInt64 = 0
    @ObservationIgnored
    private var maintenanceTask: Task<Void, Never>?
    @ObservationIgnored
    private var preferencesAccessTask: Task<Void, Never>?
    @ObservationIgnored
    private nonisolated(unsafe) var workspaceCenter: NotificationCenter?
    @ObservationIgnored
    private nonisolated(unsafe) var workspaceObservers: [NSObjectProtocol] = []
    @ObservationIgnored
    private nonisolated(unsafe) var appActiveObserver: NSObjectProtocol?

    public var isEnabled: Bool {
        get { configuration.isEnabled }
        set { configuration.isEnabled = newValue }
    }

    // MARK: - Derived state

    public var installationState: MaccyInstallationState { bridgeState.installationState }
    public var isInstalled: Bool { bridgeState.applicationURL != nil }
    public var isRunning: Bool { bridgeState.isRunning }
    public var isMaccySandboxed: Bool { bridgeState.isSandboxed }
    public var isMaccyAppStoreBuild: Bool { bridgeState.hasAppStoreReceipt }
    public var maccyPreferencesAccess: MaccyPreferencesAccess { bridgeState.preferencesAccess }
    public var isMaccyPreferencesBlocked: Bool { bridgeState.preferencesAccess == .permissionDenied }
    public var maccyApplicationURL: URL? { bridgeState.applicationURL }
    public var maccyPreferences: MaccyPreferencesSnapshot { bridgeState.preferences }

    public var resolvedShortcut: MaccyResolvedShortcut {
        configuration.resolvePopupShortcut(detected: bridgeState.preferences.popupShortcut)
    }

    public var effectiveShortcut: GlobalHotkey {
        resolvedShortcut.shortcut
    }

    /// `true` when the optional dieuthyno trigger shortcut matches Maccy's popup shortcut,
    /// which would otherwise cause an infinite self-triggering loop.
    public var hasConflictingTriggerShortcut: Bool {
        configuration.hasTriggerShortcutConflict(detected: bridgeState.preferences.popupShortcut)
    }

    public var healthState: UtilityHealthState {
        if !configuration.isEnabled {
            return .disabled
        }
        if !isInstalled {
            return .error("Maccy not installed")
        }
        if !permissionManager.isTrusted {
            return .needsPermission("Accessibility permission needed")
        }
        return .active
    }

    public var prefersDirectTileAction: Bool {
        configuration.isEnabled
            && configuration.openMaccyOnTileClick
            && isInstalled
            && permissionManager.isTrusted
    }

    public var directActionLabel: String? {
        (isEnabled && (isInstalled || DieuthynoManager.shared.isNotchClipboardEnabled)) ? "Open" : nil
    }

    public var isBusy: Bool { isBusyWithMaccy }

    /// One-line status for the popover header.
    public var statusLine: String {
        if !configuration.isEnabled {
            return "Off"
        }
        switch installationState {
        case .notInstalled:
            return "Maccy not installed"
        case .installedStopped:
            return "Stopped"
        case .running:
            return "Running · Shortcut \(effectiveShortcut.displayString)"
        }
    }

    // MARK: - Lifecycle

    public init(
        permissionManager: AccessibilityPermissionManager,
        defaults: UserDefaults = .standard
    ) {
        let bridge = MaccyBridge()
        let initialBridgeState = bridge.quickState()
        self.permissionManager = permissionManager
        let configStore = CodableDefaultsStore<MaccyConfiguration>(
            key: Self.configStorageKey,
            defaults: defaults,
            category: "Maccy"
        )
        self.configStore = configStore
        self.bridge = bridge
        self.bridgeState = initialBridgeState
        self.configuration = configStore.load(
            default: MaccyConfiguration(isEnabled: initialBridgeState.installationState.isInstalled)
        )

        self.hotkeyManager.onHotKeyPressed = { [weak self] in
            guard let self, !self.hasConflictingTriggerShortcut else { return }
            self.openMaccyHistory()
        }
    }

    deinit {
        if let workspaceCenter {
            for observer in workspaceObservers {
                workspaceCenter.removeObserver(observer)
            }
        }
        if let appActiveObserver {
            NotificationCenter.default.removeObserver(appActiveObserver)
        }
    }

    public func start() {
        installWorkspaceObservers()
        refreshMaccyState()
        reconcileHotkey()
        reconcilePermissionWatching()
    }

    public func stop() {
        removeWorkspaceObservers()
        hotkeyManager.unregister()
        triggerTask?.cancel()
        triggerTask = nil
        refreshTask?.cancel()
        refreshTask = nil
        maintenanceTask?.cancel()
        maintenanceTask = nil
        preferencesAccessTask?.cancel()
        preferencesAccessTask = nil
        isBusyWithMaccy = false
        isRequestingPreferencesAccess = false
        onStateChange?()
    }

    public func refreshPermissions() {
        _ = permissionManager.refresh()
        refreshMaccyState()
        reconcilePermissionWatching()
    }

    /// Re-reads whether Maccy is installed / running and its preferences off the main thread.
    public func refreshMaccyState() {
        refreshGeneration &+= 1
        let generation = refreshGeneration
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            guard let self else { return }
            let newState = await self.bridge.readCurrentState()
            guard !Task.isCancelled, self.refreshGeneration == generation else { return }
            let shortcutChanged = newState.preferences.popupShortcut != self.bridgeState.preferences.popupShortcut
            guard newState != self.bridgeState else { return }
            self.bridgeState = newState
            if shortcutChanged {
                self.reconcileHotkey()
            }
            self.onStateChange?()
        }
    }

    public func requestAccessibilityPermission() {
        permissionManager.requestPermissionPrompt()
    }

    public func resetAndRequestAccessibilityPermission() {
        permissionManager.resetAndRequestPermission()
    }

    // MARK: - Direct action

    public func performDirectAction() {
        openMaccyHistory()
    }

    /// Notch-hub tile action: opens the Notch's Clipboard tab when Notch Clipboard is on and the
    /// Notch is running, otherwise falls back to Maccy's own popup.
    public func performBridgeDirectAction() {
        if DieuthynoManager.shared.isNotchClipboardEnabled && NotchController.shared.isRunning {
            NotchController.shared.openNotch(tab: .clipboard)
        } else {
            performDirectAction()
        }
    }

    /// Dismisses the dieuthyno popover and opens Maccy's history popup.
    public func openMaccyHistory() {
        guard configuration.isEnabled else { return }
        guard isInstalled else {
            lastActionMessage = "Maccy is not installed."
            return
        }
        guard permissionManager.isTrusted else {
            lastActionMessage = "Grant Accessibility permission so dieuthyno can open Maccy."
            onStateChange?()
            return
        }

        if configuration.customPopupShortcut == nil && bridgeState.preferences.isPopupShortcutDisabled {
            lastActionMessage = "Maccy's popup shortcut is turned off. Set one in Maccy or set Custom Popup Shortcut."
            onStateChange?()
            return
        }

        let shortcut = effectiveShortcut
        let autoLaunch = configuration.autoLaunchMaccyIfNotRunning
        triggerTask?.cancel()
        triggerTask = Task { [weak self] in
            guard let self else { return }
            let result = await self.bridge.triggerPopup(shortcut: shortcut, autoLaunchIfNeeded: autoLaunch)
            guard !Task.isCancelled else { return }
            self.handleTriggerResult(result)
        }
    }

    private func handleTriggerResult(_ result: MaccyTriggerResult) {
        switch result {
        case .posted:
            lastActionMessage = nil
        case .notInstalled:
            lastActionMessage = "Maccy is not installed."
        case .notRunning:
            lastActionMessage = "Maccy is not running. Launch it first or turn on Launch Maccy If Not Running."
        case .launchFailed:
            lastActionMessage = "Could not launch Maccy."
        case .eventCreationFailed:
            lastActionMessage = "Could not send Maccy's shortcut. Check Accessibility permission."
        }
        refreshMaccyState()
        onStateChange?()
    }

    // MARK: - Maccy app management

    public func launchMaccy() {
        runMaintenance { bridge in
            await bridge.launchMaccy() ? nil : "Could not launch Maccy."
        }
    }

    public func quitMaccy() {
        if !bridge.quitMaccy() {
            lastActionMessage = "Maccy is not running."
        }
    }

    public func restartMaccy() {
        runMaintenance { bridge in
            await bridge.restartMaccy() ? nil : "Could not restart Maccy."
        }
    }

    public func openMaccyWebsite() {
        bridge.openMaccyWebsite()
    }

    /// Asks macOS to re-prompt for App Data access so dieuthyno can read Maccy's sandbox container
    /// plist and detect its popup shortcut automatically.
    public func requestMaccyPreferencesAccess() {
        guard !isRequestingPreferencesAccess else { return }
        isRequestingPreferencesAccess = true
        lastActionMessage = nil

        preferencesAccessTask?.cancel()
        preferencesAccessTask = Task { [weak self] in
            guard let self else { return }
            let newState = await self.bridge.requestContainerPreferencesAccess()
            guard !Task.isCancelled else { return }

            self.isRequestingPreferencesAccess = false
            self.preferencesAccessTask = nil
            self.bridgeState = newState
            self.reconcileHotkey()
            if newState.preferencesAccess == .permissionDenied {
                self.lastActionMessage = "macOS still blocked reading Maccy’s settings. Grant Full Disk Access to dieuthyno, or set Custom Popup Shortcut below."
            } else {
                self.lastActionMessage = nil
            }
            self.onStateChange?()
        }
    }

    public func openFullDiskAccessSettings() {
        bridge.openFullDiskAccessSettings()
    }

    private func runMaintenance(_ work: @escaping @MainActor (MaccyBridge) async -> String?) {
        guard maintenanceTask == nil else { return }
        isBusyWithMaccy = true
        lastActionMessage = nil
        maintenanceTask = Task { [weak self] in
            guard let self else { return }
            let failure = await work(self.bridge)
            guard !Task.isCancelled else { return }
            if let failure {
                self.lastActionMessage = failure
            }
            self.maintenanceTask = nil
            self.isBusyWithMaccy = false
            self.refreshMaccyState()
            self.onStateChange?()
        }
    }

    // MARK: - Maccy preferences

    public func setMaccyMenuBarIconVisible(_ visible: Bool) {
        let outcome = bridge.setShowInStatusBar(visible)
        handlePreferenceWrite(outcome, manualHint: "Turn the menu bar icon \(visible ? "on" : "off") in Maccy's Settings.")
    }

    public func setMaccyClipboardCapturePaused(_ paused: Bool) {
        let outcome = bridge.setIgnoreEvents(paused)
        handlePreferenceWrite(outcome, manualHint: "Pause or resume clipboard capture from Maccy's own menu.")
    }

    private static let restartMessage = "Restart Maccy for this change to take effect."

    private func handlePreferenceWrite(_ outcome: MaccyPreferenceWriteOutcome, manualHint: String) {
        switch outcome {
        case .applied:
            lastActionMessage = nil
        case .restartRecommended:
            needsMaccyRestart = true
            lastActionMessage = Self.restartMessage
        case .manualActionRequired:
            lastActionMessage = "Sandboxed Maccy keeps its settings private. \(manualHint)"
        case .failed:
            lastActionMessage = "Could not update Maccy's preferences."
        }
        refreshMaccyState()
        onStateChange?()
    }

    // MARK: - Configuration helpers

    public func setCustomPopupShortcut(_ shortcut: GlobalHotkey?) {
        var updated = configuration
        updated.customPopupShortcut = shortcut
        configuration = updated
    }

    public func setDieuthynoTriggerShortcut(_ shortcut: GlobalHotkey?) {
        var updated = configuration
        updated.dieuthynoTriggerShortcut = shortcut
        configuration = updated
    }

    // MARK: - Views

    public func makePopoverView(openSettings: @escaping () -> Void) -> AnyView {
        AnyView(
            MaccyPopoverView(utility: self, openSettings: openSettings)
        )
    }

    public func makeSettingsView() -> AnyView {
        AnyView(
            MaccySettingsView(utility: self)
        )
    }

    // MARK: - Private

    private func reconcileHotkey() {
        let candidate = configuration.isEnabled ? configuration.dieuthynoTriggerShortcut : nil
        // Refuse to register a global hotkey that equals Maccy's own popup shortcut so
        // synthesizing Maccy's shortcut can never re-trigger dieuthyno in a loop.
        let shortcut = (candidate != nil && candidate == effectiveShortcut) ? nil : candidate
        let succeeded = hotkeyManager.register(shortcut)
        hotkeyRegistrationFailed = !succeeded && shortcut != nil
    }

    private func reconcilePermissionWatching() {
        if configuration.isEnabled && !permissionManager.isTrusted {
            permissionManager.startPollingIfNeeded()
        }
    }

    /// Keeps `isRunning` and the preferences snapshot fresh from NSWorkspace launch / terminate
    /// notifications for Maccy only — no polling.
    private func installWorkspaceObservers() {
        guard workspaceObservers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        workspaceCenter = center

        let names: [(name: Notification.Name, launched: Bool)] = [
            (NSWorkspace.didLaunchApplicationNotification, true),
            (NSWorkspace.didTerminateApplicationNotification, false)
        ]

        workspaceObservers = names.map { entry in
            center.addObserver(forName: entry.name, object: nil, queue: .main) { [weak self] notification in
                let application = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                guard application?.bundleIdentifier == MaccyDefaultsParser.bundleIdentifier else { return }
                let launched = entry.launched
                Task { @MainActor [weak self] in
                    self?.handleMaccyProcessEvent(launched: launched)
                }
            }
        }

        if appActiveObserver == nil {
            appActiveObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.isInstalled else { return }
                    self.refreshMaccyState()
                }
            }
        }
    }

    private func removeWorkspaceObservers() {
        if let workspaceCenter {
            for observer in workspaceObservers {
                workspaceCenter.removeObserver(observer)
            }
        }
        workspaceObservers = []
        workspaceCenter = nil
        if let appActiveObserver {
            NotificationCenter.default.removeObserver(appActiveObserver)
            self.appActiveObserver = nil
        }
    }

    private func handleMaccyProcessEvent(launched: Bool) {
        if launched {
            needsMaccyRestart = false
            if lastActionMessage == Self.restartMessage {
                lastActionMessage = nil
                onStateChange?()
            }
        }
        refreshMaccyState()
    }

    private func persistConfiguration() {
        configStore.save(configuration)
    }
}

// MARK: - Shortcuts

public extension MaccyUtility {
    var settingsShortcuts: [UtilityShortcut] {
        [
            UtilityShortcut(
                id: hotkeyManager.bindingID,
                title: "Open Clipboard History",
                shortcut: Binding(
                    get: { self.configuration.dieuthynoTriggerShortcut },
                    set: { self.configuration.dieuthynoTriggerShortcut = $0 }
                ),
                registrationFailed: hotkeyRegistrationFailed
            )
        ]
    }
}
