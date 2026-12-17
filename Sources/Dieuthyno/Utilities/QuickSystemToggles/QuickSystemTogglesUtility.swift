import AppKit
import Foundation
import Observation
import DieuthynoCore
import SwiftUI

@MainActor
@Observable
public final class QuickSystemTogglesUtility: DieuthynoUtility {
    private static let configStorageKey = "dieuthyno.quickSystemToggles.configuration"
    private nonisolated static let interfaceThemeChangedNotification = Notification.Name("AppleInterfaceThemeChangedNotification")

    private struct ActionTaskEntry {
        let id: UUID
        let task: Task<Void, Never>
    }

    public let descriptor = UtilityDescriptor(
        id: "quick-system-toggles",
        name: "Quick System Toggles",
        shortName: "Toggles",
        subtitle: "Hold-⌘Q guard, Finder & system switches",
        symbolName: "switch.2"
    )

    public var onStateChange: (() -> Void)?
    @ObservationIgnored
    public var onHUDEvent: ((DieuthynoBridgeHUDEvent) -> Void)?

    public let permissionManager: AccessibilityPermissionManager

    public var configuration: QuickSystemTogglesConfiguration {
        didSet {
            guard configuration != oldValue else { return }
            persistConfiguration()
            eventTap.configuration = configuration
            if configuration.isEnabled && configuration.holdCmdQEnabled && !permissionManager.isTrusted {
                permissionManager.startPollingIfNeeded()
            }
            reconcileEventTap()
            onStateChange?()
        }
    }

    public private(set) var isDesktopIconsHidden: Bool = false
    public private(set) var isShowingHiddenFiles: Bool = false
    public private(set) var isDarkModeEnabled: Bool = false
    public private(set) var isTapRunning: Bool = false
    public private(set) var busyItems: Set<QuickSystemToggleItem> = []
    public private(set) var lastErrorMessage: String?

    public var isProtectionOverrideIndicatorHidden: Bool {
        ProtectionIndicatorController.shared.isHidden
    }

    public var protectionIndicatorNeedsRestart: Bool {
        ProtectionIndicatorController.shared.needsRestart
    }

    @ObservationIgnored
    private let configStore: CodableDefaultsStore<QuickSystemTogglesConfiguration>
    @ObservationIgnored
    private let eventTap: HoldCmdQEventTap
    @ObservationIgnored
    private let hudController = HoldCmdQHUDController()
    @ObservationIgnored
    private var isStarted: Bool = false
    @ObservationIgnored
    private nonisolated(unsafe) var actionTasks: [QuickSystemToggleItem: ActionTaskEntry] = [:]
    @ObservationIgnored
    private nonisolated(unsafe) var themeObserver: NSObjectProtocol?
    @ObservationIgnored
    private var bundleDisplayNameCache: [String: String] = [:]

    public var isEnabled: Bool {
        get { configuration.isEnabled }
        set { configuration.isEnabled = newValue }
    }

    public var requiresAccessibilityPermission: Bool {
        configuration.isEnabled && configuration.holdCmdQEnabled
    }

    public var healthState: UtilityHealthState {
        guard configuration.isEnabled else {
            return .disabled
        }
        if configuration.holdCmdQEnabled {
            if !permissionManager.isTrusted {
                return .needsPermission("Accessibility required for Hold ⌘Q")
            }
            if !isTapRunning {
                return .error("Hold ⌘Q event tap paused")
            }
        }
        return .active
    }

    public var formattedHoldDuration: String {
        String(format: "%.1fs", configuration.holdCmdQDurationSeconds)
    }

    public var statusLine: String {
        guard configuration.isEnabled else {
            return "Toggles off"
        }
        if configuration.holdCmdQEnabled {
            if !permissionManager.isTrusted {
                return "Accessibility required for Hold ⌘Q"
            }
            if !isTapRunning {
                return "Hold ⌘Q event tap paused"
            }
            return "Hold ⌘Q (\(formattedHoldDuration)) · \(isDarkModeEnabled ? "Dark" : "Light")"
        }
        return "\(isDarkModeEnabled ? "Dark" : "Light") Mode · \(isDesktopIconsHidden ? "Desktop hidden" : "Ready")"
    }

    // MARK: - Lifecycle

    public init(
        permissionManager: AccessibilityPermissionManager,
        defaults: UserDefaults = .standard
    ) {
        self.permissionManager = permissionManager
        let configStore = CodableDefaultsStore<QuickSystemTogglesConfiguration>(
            key: Self.configStorageKey,
            defaults: defaults,
            category: "QuickSystemToggles"
        )
        self.configStore = configStore
        let loaded = configStore.load(default: QuickSystemTogglesConfiguration())
        self.configuration = loaded
        self.eventTap = HoldCmdQEventTap(configuration: loaded)

        self.eventTap.onTapRunningChanged = { [weak self] running in
            guard let self else { return }
            self.isTapRunning = running
            self.onStateChange?()
        }

        self.eventTap.onHoldProgress = { [weak self] appName, appIcon, progress in
            self?.hudController.show(appName: appName, appIcon: appIcon, progress: progress)
        }

        self.eventTap.onHoldCancelled = { [weak self] in
            self?.hudController.hide(animated: true)
        }

        self.eventTap.onHoldCommitted = { [weak self] _, appName, appIcon in
            self?.hudController.showCommittedAndDismiss(appName: appName, appIcon: appIcon)
        }
    }

    deinit {
        for entry in actionTasks.values {
            entry.task.cancel()
        }
        if let themeObserver {
            DistributedNotificationCenter.default().removeObserver(themeObserver)
        }
    }

    public func start() {
        guard !isStarted else { return }
        isStarted = true
        installThemeObserver()
        refreshSystemStates()
        reconcileEventTap()
        if configuration.isEnabled && configuration.holdCmdQEnabled && !permissionManager.isTrusted {
            permissionManager.startPollingIfNeeded()
        }
        onStateChange?()
    }

    public func stop() {
        isStarted = false
        removeThemeObserver()
        for entry in actionTasks.values {
            entry.task.cancel()
        }
        actionTasks.removeAll()
        busyItems.removeAll()
        eventTap.stop()
        hudController.cleanup()
        isTapRunning = false
    }

    public func refreshPermissions() {
        _ = permissionManager.refresh()
        reconcileEventTap()
        onStateChange?()
    }

    public func requestAccessibilityPermission() {
        permissionManager.requestPermissionPrompt()
    }

    public func resetAndRequestAccessibilityPermission() {
        permissionManager.resetAndRequestPermission()
    }

    public func restartTap() {
        eventTap.stop()
        reconcileEventTap()
        onStateChange?()
    }

    /// Reads live Finder and Appearance system preferences without any background polling.
    public func refreshSystemStates() {
        let desktopHidden = SystemToggleExecutor.isDesktopIconsHidden()
        let hiddenFiles = SystemToggleExecutor.isShowingHiddenFiles()
        let darkMode = SystemToggleExecutor.isDarkModeEnabled()
        let previousProtectionHidden = ProtectionIndicatorController.shared.isHidden
        ProtectionIndicatorController.shared.refresh()
        let protectionHidden = ProtectionIndicatorController.shared.isHidden

        var didChange = false
        if desktopHidden != isDesktopIconsHidden {
            isDesktopIconsHidden = desktopHidden
            didChange = true
        }
        if hiddenFiles != isShowingHiddenFiles {
            isShowingHiddenFiles = hiddenFiles
            didChange = true
        }
        if darkMode != isDarkModeEnabled {
            isDarkModeEnabled = darkMode
            didChange = true
        }
        if protectionHidden != previousProtectionHidden {
            didChange = true
        }
        if didChange {
            onStateChange?()
        }
    }

    // MARK: - Toggles & Actions

    private func emitActionHUD(_ title: String, _ subtitle: String?, _ symbolName: String) {
        onHUDEvent?(
            DieuthynoBridgeHUDEvent(
                utilityID: id,
                title: title,
                subtitle: subtitle ?? "",
                symbolName: symbolName,
                accent: .blue,
                duration: 1.8
            )
        )
    }

    public func setHoldCmdQEnabled(_ enabled: Bool) {
        guard configuration.holdCmdQEnabled != enabled else { return }
        lastErrorMessage = nil
        configuration.holdCmdQEnabled = enabled
        emitActionHUD(
            "Hold ⌘Q",
            enabled ? "Enabled (\(formattedHoldDuration))" : "Disabled",
            QuickSystemToggleItem.holdCmdQ.symbolName
        )
    }

    public func setDesktopIconsHidden(_ hidden: Bool) {
        lastErrorMessage = nil
        isDesktopIconsHidden = hidden
        runToggleTask(for: .hideDesktopIcons) { [weak self] in
            let ok = await SystemToggleExecutor.setDesktopIconsHidden(hidden)
            guard !Task.isCancelled, let self else { return }
            self.isDesktopIconsHidden = SystemToggleExecutor.isDesktopIconsHidden()
            if ok {
                self.emitActionHUD(
                    "Desktop Icons",
                    hidden ? "Hidden" : "Visible",
                    hidden ? "eye.slash" : "eye"
                )
            } else {
                self.lastErrorMessage = "Could not update Finder desktop icons preference."
            }
            self.onStateChange?()
        }
    }

    public func setShowingHiddenFiles(_ show: Bool) {
        lastErrorMessage = nil
        isShowingHiddenFiles = show
        runToggleTask(for: .showHiddenFiles) { [weak self] in
            let ok = await SystemToggleExecutor.setShowingHiddenFiles(show)
            guard !Task.isCancelled, let self else { return }
            self.isShowingHiddenFiles = SystemToggleExecutor.isShowingHiddenFiles()
            if ok {
                self.emitActionHUD(
                    "Hidden Files",
                    show ? "Shown in Finder" : "Hidden in Finder",
                    QuickSystemToggleItem.showHiddenFiles.symbolName
                )
            } else {
                self.lastErrorMessage = "Could not update Finder hidden files preference."
            }
            self.onStateChange?()
        }
    }

    public func setDarkModeEnabled(_ enabled: Bool) {
        lastErrorMessage = nil
        isDarkModeEnabled = enabled
        runToggleTask(for: .darkMode) { [weak self] in
            let ok = await SystemToggleExecutor.setDarkModeEnabled(enabled)
            guard !Task.isCancelled, let self else { return }
            if ok {
                self.isDarkModeEnabled = enabled
                self.emitActionHUD(
                    "Appearance",
                    enabled ? "Dark Mode" : "Light Mode",
                    enabled ? "moon.fill" : "sun.max.fill"
                )
            } else {
                self.isDarkModeEnabled = SystemToggleExecutor.isDarkModeEnabled()
                self.lastErrorMessage = "Could not switch Appearance. Allow Automation for System Events in Privacy & Security."
            }
            self.onStateChange?()
        }
    }

    public func setProtectionOverrideIndicatorHidden(_ hidden: Bool) {
        lastErrorMessage = nil
        runToggleTask(for: .hideProtectionOverrideIndicator) { [weak self] in
            let ok = await ProtectionIndicatorController.shared.setHidden(hidden)
            guard !Task.isCancelled, let self else { return }
            if ok {
                self.emitActionHUD(
                    "Protection Indicator",
                    hidden ? "Hidden (restart Mac to apply)" : "Restored (restart Mac to apply)",
                    QuickSystemToggleItem.hideProtectionOverrideIndicator.symbolName
                )
            } else if let error = ProtectionIndicatorController.shared.lastErrorMessage {
                self.lastErrorMessage = error
            }
            self.onStateChange?()
        }
    }

    public func sleepDisplay() {
        lastErrorMessage = nil
        NotificationCenter.default.post(name: .dieuthynoRequestDismissPopover, object: nil)
        runToggleTask(for: .sleepDisplay) { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            let ok = await SystemToggleExecutor.sleepDisplay()
            guard !Task.isCancelled, let self else { return }
            if ok {
                self.emitActionHUD(
                    "Sleep Display",
                    "Putting display to sleep",
                    QuickSystemToggleItem.sleepDisplay.symbolName
                )
            } else {
                self.lastErrorMessage = "Could not put display to sleep."
            }
        }
    }

    public func lockScreen() {
        lastErrorMessage = nil
        NotificationCenter.default.post(name: .dieuthynoRequestDismissPopover, object: nil)
        runToggleTask(for: .lockScreen) { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            let ok = await SystemToggleExecutor.lockScreen()
            guard !Task.isCancelled, let self else { return }
            if ok {
                self.emitActionHUD(
                    "Lock Screen",
                    nil,
                    QuickSystemToggleItem.lockScreen.symbolName
                )
            } else {
                self.lastErrorMessage = "Could not lock the screen."
            }
        }
    }

    // MARK: - Configuration Helpers

    public func addHoldCmdQApp(_ bundleIdentifier: String) {
        var updated = configuration
        updated.addHoldCmdQApp(bundleIdentifier)
        configuration = updated
    }

    public func removeHoldCmdQApp(_ bundleIdentifier: String) {
        var updated = configuration
        updated.removeHoldCmdQApp(bundleIdentifier)
        configuration = updated
    }

    public func setItemVisible(_ item: QuickSystemToggleItem, visible: Bool) {
        var updated = configuration
        updated.setItemVisible(item, visible: visible)
        configuration = updated
    }

    public func resetVisibleItems() {
        var updated = configuration
        updated.resetVisibleItems()
        configuration = updated
    }

    public func resetDefaults() {
        var reset = QuickSystemTogglesConfiguration()
        reset.isEnabled = configuration.isEnabled
        configuration = reset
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

    // MARK: - Views

    public func makePopoverView(openSettings: @escaping () -> Void) -> AnyView {
        AnyView(
            QuickSystemTogglesPopoverView(utility: self, openSettings: openSettings)
        )
    }

    public func makeSettingsView() -> AnyView {
        AnyView(
            QuickSystemTogglesSettingsView(utility: self)
        )
    }

    // MARK: - Private

    private func runToggleTask(
        for item: QuickSystemToggleItem,
        operation: @escaping @MainActor () async -> Void
    ) {
        actionTasks[item]?.task.cancel()
        let launchID = UUID()
        busyItems.insert(item)
        let task = Task { @MainActor [weak self] in
            defer {
                if let self, self.actionTasks[item]?.id == launchID {
                    self.busyItems.remove(item)
                    self.actionTasks[item] = nil
                }
            }
            await operation()
        }
        actionTasks[item] = ActionTaskEntry(id: launchID, task: task)
    }

    private func installThemeObserver() {
        guard themeObserver == nil else { return }
        themeObserver = DistributedNotificationCenter.default().addObserver(
            forName: Self.interfaceThemeChangedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isStarted else { return }
                let darkMode = SystemToggleExecutor.isDarkModeEnabled()
                if darkMode != self.isDarkModeEnabled {
                    self.isDarkModeEnabled = darkMode
                    self.onStateChange?()
                }
            }
        }
    }

    private func removeThemeObserver() {
        if let themeObserver {
            DistributedNotificationCenter.default().removeObserver(themeObserver)
            self.themeObserver = nil
        }
    }

    private func reconcileEventTap() {
        let shouldRun = isStarted
            && configuration.isEnabled
            && configuration.holdCmdQEnabled
            && permissionManager.isTrusted

        if shouldRun {
            isTapRunning = eventTap.start()
        } else {
            eventTap.stop()
            hudController.hide(animated: false)
            isTapRunning = false
        }
    }

    private func persistConfiguration() {
        configStore.save(configuration)
    }
}
