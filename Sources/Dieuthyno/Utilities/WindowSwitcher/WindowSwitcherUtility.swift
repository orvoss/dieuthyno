import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import Observation
import DieuthynoCore
import SwiftUI

@MainActor
@Observable
public final class WindowSwitcherUtility: DieuthynoUtility {
    private nonisolated static let shortcutBindingID = "window-switcher.trigger"
    private static let configStorageKey = "dieuthyno.windowSwitcher.configuration"

    public let descriptor = UtilityDescriptor(
        id: "window-switcher",
        name: "Window Switcher",
        shortName: "Switcher",
        subtitle: "Per-window AltTab switcher with previews",
        symbolName: "rectangle.stack"
    )

    public let requiresAccessibilityPermission = true
    public var onStateChange: (() -> Void)?

    public let permissionManager: AccessibilityPermissionManager

    public var configuration: WindowSwitcherConfiguration {
        didSet {
            guard configuration != oldValue else { return }
            persistConfiguration()
            eventTap.configuration = configuration
            reconcileActiveComponents()
            onStateChange?()
        }
    }

    public private(set) var isTapRunning: Bool = false
    public private(set) var hasScreenRecordingPermission: Bool = WindowEnumerator.hasScreenRecordingPermission
    public private(set) var isSwitcherOpen: Bool = false
    public private(set) var lastEnumeratedWindowCount: Int = 0

    @ObservationIgnored
    private let configStore: CodableDefaultsStore<WindowSwitcherConfiguration>
    @ObservationIgnored
    private let windowEnumerator = WindowEnumerator()
    @ObservationIgnored
    private let hudController = WindowSwitcherHUDController()
    @ObservationIgnored
    private let eventTap: WindowSwitcherEventTap
    @ObservationIgnored
    private var mruTracker = WindowMRUTracker()
    @ObservationIgnored
    private var session = WindowSwitcherSession()
    @ObservationIgnored
    private var axWindowsByItemID: [String: AXUIElement] = [:]
    @ObservationIgnored
    private var iconsByPID: [Int32: NSImage] = [:]
    @ObservationIgnored
    private nonisolated(unsafe) var workspaceObserver: NSObjectProtocol?
    @ObservationIgnored
    private nonisolated(unsafe) var thumbnailTask: Task<Void, Never>?
    @ObservationIgnored
    private var isStarted: Bool = false

    public var isEnabled: Bool {
        get { configuration.isEnabled }
        set { configuration.isEnabled = newValue }
    }

    public var healthState: UtilityHealthState {
        guard configuration.isEnabled else {
            return .disabled
        }
        if !permissionManager.isTrusted {
            return .needsPermission("Accessibility required")
        }
        if !isTapRunning {
            return .error("Event tap paused")
        }
        return .active
    }

    public var statusLine: String {
        guard configuration.isEnabled else {
            return "Window switcher off"
        }
        if !permissionManager.isTrusted {
            return "Accessibility required"
        }
        if !isTapRunning {
            return "Event tap unavailable"
        }
        return "\(configuration.triggerShortcut.displayString) · \(configuration.filterScope.displayName)"
    }

    public var directActionLabel: String? {
        isEnabled ? "Switch" : nil
    }

    public func performBridgeDirectAction() {
        openSwitcherNow()
    }

    public init(
        permissionManager: AccessibilityPermissionManager,
        defaults: UserDefaults = .standard
    ) {
        self.permissionManager = permissionManager
        let configStore = CodableDefaultsStore<WindowSwitcherConfiguration>(
            key: Self.configStorageKey,
            defaults: defaults,
            category: "WindowSwitcher"
        )
        self.configStore = configStore
        let loaded = configStore.load(default: WindowSwitcherConfiguration())
        self.configuration = loaded
        self.eventTap = WindowSwitcherEventTap(configuration: loaded)

        if let front = NSWorkspace.shared.frontmostApplication,
           front.bundleIdentifier != Bundle.main.bundleIdentifier {
            mruTracker.recordAppActivation(
                pid: front.processIdentifier,
                at: ProcessInfo.processInfo.systemUptime
            )
        }

        self.eventTap.onTapRunningChanged = { [weak self] running in
            guard let self else { return }
            self.isTapRunning = running
            self.onStateChange?()
        }

        self.eventTap.onTrigger = { [weak self] reverse in
            guard let self else { return }
            if self.session.isOpen {
                self.handleKeyCommand(reverse ? .cyclePrevious : .cycleNext)
            } else {
                self.openSwitcher(reverse: reverse, confirmOnModifierRelease: true)
            }
        }

        self.eventTap.onKeyCommand = { [weak self] command in
            self?.handleKeyCommand(command)
        }

        self.hudController.onSelectIndex = { [weak self] index in
            guard let self, self.session.isOpen else { return }
            self.session.select(index: index)
            self.hudController.updateSelection(self.session.selectedIndex)
        }

        self.hudController.onConfirmIndex = { [weak self] index in
            guard let self, self.session.isOpen else { return }
            self.session.select(index: index)
            self.confirmSelection()
        }

        self.hudController.onDismissRequested = { [weak self] in
            self?.dismissSwitcher()
        }
    }

    deinit {
        thumbnailTask?.cancel()
        if let workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver)
        }
    }

    // MARK: - DieuthynoUtility Lifecycle

    public func start() {
        guard !isStarted else { return }
        isStarted = true
        refreshScreenRecordingPermission()
        reconcileActiveComponents()
        onStateChange?()
    }

    public func stop() {
        isStarted = false
        syncShortcutRegistry()
        removeWorkspaceObserver()
        dismissSwitcher()
        eventTap.stop()
        hudController.cleanup()
        isTapRunning = false
    }

    public func refreshPermissions() {
        _ = permissionManager.refresh()
        refreshScreenRecordingPermission()
        reconcileActiveComponents()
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
        reconcileActiveComponents()
        onStateChange?()
    }

    public func refreshScreenRecordingPermission() {
        let granted = WindowEnumerator.hasScreenRecordingPermission
        if granted != hasScreenRecordingPermission {
            hasScreenRecordingPermission = granted
        }
    }

    public func requestScreenRecordingPermission() {
        let granted = WindowEnumerator.requestScreenRecordingPermission()
        hasScreenRecordingPermission = granted
        if !granted {
            WindowEnumerator.openScreenRecordingSettings()
        }
    }

    public func openScreenRecordingSettings() {
        WindowEnumerator.openScreenRecordingSettings()
    }

    // MARK: - Public Actions & Configuration Helpers

    /// Dismisses any open menu bar popover and opens the Window Switcher HUD immediately.
    public func openSwitcherNow() {
        NotificationCenter.default.post(name: .dieuthynoRequestDismissPopover, object: nil)

        guard permissionManager.isTrusted else {
            permissionManager.startPollingIfNeeded()
            return
        }

        if !isTapRunning {
            _ = eventTap.start()
        }

        // Brief delay lets the menu bar popover dismiss before showing the centered HUD.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(40))
            self?.openSwitcher(reverse: false, confirmOnModifierRelease: false)
        }
    }

    public func setTriggerShortcut(_ shortcut: GlobalHotkey?) {
        var updated = configuration
        if let shortcut, shortcut.isValidGlobalShortcut {
            updated.triggerShortcut = shortcut
        } else {
            updated.resetTriggerShortcut()
        }
        configuration = updated
    }

    public func resetTriggerShortcut() {
        var updated = configuration
        updated.resetTriggerShortcut()
        configuration = updated
    }

    public func addExcludedApp(_ bundleIdentifier: String) {
        var updated = configuration
        updated.addExcludedApp(bundleIdentifier)
        configuration = updated
    }

    public func removeExcludedApp(_ bundleIdentifier: String) {
        var updated = configuration
        updated.removeExcludedApp(bundleIdentifier)
        configuration = updated
    }

    public func displayName(forBundleID bundleID: String) -> String {
        if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return appURL.deletingPathExtension().lastPathComponent
        }
        return bundleID
    }

    public func makePopoverView(openSettings: @escaping () -> Void) -> AnyView {
        AnyView(
            WindowSwitcherPopoverView(utility: self, openSettings: openSettings)
        )
    }

    public func makeSettingsView() -> AnyView {
        AnyView(
            WindowSwitcherSettingsView(utility: self)
        )
    }

    // MARK: - Switcher Session Flow

    private func openSwitcher(reverse: Bool, confirmOnModifierRelease: Bool) {
        guard permissionManager.isTrusted else {
            permissionManager.startPollingIfNeeded()
            return
        }

        thumbnailTask?.cancel()
        thumbnailTask = nil

        let enumerated = windowEnumerator.enumerateWindows()
        var axMap: [String: AXUIElement] = [:]
        var framesByItemID: [String: CGRect] = [:]
        var items: [SwitcherWindowItem] = []
        items.reserveCapacity(enumerated.count)

        for entry in enumerated {
            items.append(entry.item)
            if let ax = entry.axWindow {
                axMap[entry.item.id] = ax
            }
            if let frame = entry.frame {
                framesByItemID[entry.item.id] = frame
            }
        }

        let activeDisplayID = windowEnumerator.activeDisplayID()
        let ranked = WindowSwitcherEngine.filterAndRank(
            items,
            configuration: configuration,
            activeDisplayID: activeDisplayID,
            mruTracker: mruTracker,
            ownBundleIdentifier: Bundle.main.bundleIdentifier ?? WindowSwitcherEngine.dieuthynoBundleIdentifier
        )

        lastEnumeratedWindowCount = ranked.count

        guard !ranked.isEmpty else {
            dismissSwitcher()
            return
        }

        axWindowsByItemID = axMap

        session.open(with: ranked, selectNext: true, reverse: reverse)

        // If the user already released the hold modifier before enumeration finished (quick ⌘Tab tap),
        // confirm immediately instead of flashing or sticking the HUD open.
        if confirmOnModifierRelease {
            let liveFlags = CGEventSource.flagsState(.combinedSessionState)
            let liveModifiers = WindowSwitcherEventTap.modifiers(from: liveFlags)
            if WindowSwitcherEngine.areHoldModifiersReleased(
                currentModifiers: liveModifiers,
                trigger: configuration.triggerShortcut
            ) {
                confirmSelection()
                return
            }
        }

        var iconMap: [Int32: NSImage] = [:]
        for item in ranked where iconMap[item.pid] == nil {
            iconMap[item.pid] = windowEnumerator.appIcon(for: item.pid)
        }
        iconsByPID = iconMap

        isSwitcherOpen = session.isOpen
        eventTap.isSwitcherOpen = session.isOpen
        eventTap.confirmOnModifierRelease = confirmOnModifierRelease

        let canShowThumbnails = configuration.showWindowThumbnails && WindowEnumerator.hasScreenRecordingPermission
        hasScreenRecordingPermission = WindowEnumerator.hasScreenRecordingPermission

        let thumbnailRequests: [WindowEnumerator.ThumbnailRequest]
        let initialThumbnails: [UInt32: NSImage]
        if canShowThumbnails {
            thumbnailRequests = session.items.compactMap { item in
                guard let wid = item.windowID else { return nil }
                return WindowEnumerator.ThumbnailRequest(windowID: wid, frame: framesByItemID[item.id])
            }
            initialThumbnails = windowEnumerator.cachedThumbnails(for: thumbnailRequests)
        } else {
            thumbnailRequests = []
            initialThumbnails = [:]
        }

        hudController.show(
            items: session.items,
            selectedIndex: session.selectedIndex,
            scope: configuration.filterScope,
            showThumbnails: canShowThumbnails,
            iconsByPID: iconsByPID,
            thumbnailsByWindowID: initialThumbnails
        )

        if canShowThumbnails && !thumbnailRequests.isEmpty {
            thumbnailTask = Task { @MainActor [weak self] in
                guard let self else { return }
                await self.windowEnumerator.streamThumbnails(for: thumbnailRequests) { [weak self] windowID, image in
                    guard let self, self.session.isOpen else { return }
                    self.hudController.updateThumbnail(image, for: windowID)
                }
            }
        }
    }

    private func handleKeyCommand(_ command: WindowSwitcherKeyCommand) {
        guard session.isOpen else { return }

        switch command {
        case .cycleNext, .moveRight:
            session.selectNext()
            hudController.updateSelection(session.selectedIndex)

        case .cyclePrevious, .moveLeft:
            session.selectPrevious()
            hudController.updateSelection(session.selectedIndex)

        case .moveDown:
            session.moveSelection(by: max(1, hudController.currentColumnCount))
            hudController.updateSelection(session.selectedIndex)

        case .moveUp:
            session.moveSelection(by: -max(1, hudController.currentColumnCount))
            hudController.updateSelection(session.selectedIndex)

        case .confirm:
            confirmSelection()

        case .cancel:
            dismissSwitcher()

        case .performAction(let action):
            performWindowAction(action)
        }
    }

    private func confirmSelection() {
        let chosen = session.selectedItem
        let axWindow = chosen.flatMap { axWindowsByItemID[$0.id] }

        dismissSwitcher()

        guard let chosen else { return }
        mruTracker.recordWindowActivation(
            itemID: chosen.id,
            pid: chosen.pid,
            at: ProcessInfo.processInfo.systemUptime
        )
        windowEnumerator.activate(window: chosen, axWindow: axWindow)
    }

    private func performWindowAction(_ action: WindowSwitcherAction) {
        guard let target = session.selectedItem else { return }
        let axWindow = axWindowsByItemID[target.id]

        switch action {
        case .activate:
            confirmSelection()

        case .close:
            if windowEnumerator.close(window: target, axWindow: axWindow) {
                axWindowsByItemID.removeValue(forKey: target.id)
                mruTracker.removeWindow(itemID: target.id)
                session.removeItem(id: target.id)
                syncHUDAfterMutation()
            }

        case .minimize:
            if let newMinimized = windowEnumerator.toggleMinimize(window: target, axWindow: axWindow) {
                if !configuration.includeMinimizedWindows && newMinimized {
                    axWindowsByItemID.removeValue(forKey: target.id)
                    session.removeItem(id: target.id)
                } else {
                    session.updateItem(target.updating(isMinimized: newMinimized))
                }
                syncHUDAfterMutation()
            }

        case .hideApp:
            if windowEnumerator.hideApp(pid: target.pid) {
                if configuration.includeHiddenApps {
                    for item in session.items where item.pid == target.pid {
                        session.updateItem(item.updating(isHidden: true))
                    }
                } else {
                    let removedIDs = session.items.filter { $0.pid == target.pid }.map(\.id)
                    for id in removedIDs {
                        axWindowsByItemID.removeValue(forKey: id)
                    }
                    session.removeItems(pid: target.pid)
                }
                syncHUDAfterMutation()
            }

        case .quitApp:
            if windowEnumerator.quitApp(pid: target.pid) {
                let removedIDs = session.items.filter { $0.pid == target.pid }.map(\.id)
                for id in removedIDs {
                    axWindowsByItemID.removeValue(forKey: id)
                    mruTracker.removeWindow(itemID: id)
                }
                mruTracker.removeApp(pid: target.pid)
                session.removeItems(pid: target.pid)
                syncHUDAfterMutation()
            }
        }
    }

    private func syncHUDAfterMutation() {
        if !session.isOpen || session.items.isEmpty {
            dismissSwitcher()
        } else {
            hudController.updateItems(session.items, selectedIndex: session.selectedIndex)
        }
    }

    private func dismissSwitcher() {
        thumbnailTask?.cancel()
        thumbnailTask = nil
        session.close()
        isSwitcherOpen = false
        eventTap.isSwitcherOpen = false
        eventTap.confirmOnModifierRelease = false
        axWindowsByItemID.removeAll()
        iconsByPID.removeAll()
        hudController.hide()
    }

    // MARK: - Tap & Workspace Observer Lifecycle

    /// The switcher listens through an event tap rather than `GlobalHotkeyManager`, so it has to
    /// publish its shortcut itself for other utilities to see the conflict.
    private func syncShortcutRegistry() {
        ShortcutRegistry.shared.setBinding(
            id: Self.shortcutBindingID,
            ownerName: descriptor.name,
            actionName: "Cycle Windows",
            shortcut: isStarted && configuration.isEnabled ? configuration.triggerShortcut : nil
        )
    }

    private func reconcileActiveComponents() {
        syncShortcutRegistry()
        guard isStarted else { return }

        guard configuration.isEnabled else {
            removeWorkspaceObserver()
            dismissSwitcher()
            eventTap.stop()
            return
        }

        installWorkspaceObserver()

        if !permissionManager.isTrusted {
            dismissSwitcher()
            eventTap.stop()
            permissionManager.startPollingIfNeeded()
            return
        }

        _ = eventTap.start()
    }

    private func installWorkspaceObserver() {
        guard workspaceObserver == nil else { return }
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                return
            }
            let pid = app.processIdentifier
            let bundleID = app.bundleIdentifier
            let uptime = ProcessInfo.processInfo.systemUptime
            Task { @MainActor [weak self] in
                guard let self, self.isStarted, self.configuration.isEnabled else { return }
                guard bundleID != Bundle.main.bundleIdentifier else { return }
                if self.permissionManager.isTrusted,
                   let focusedID = self.windowEnumerator.focusedWindowItemID(for: pid) {
                    self.mruTracker.recordWindowActivation(itemID: focusedID, pid: pid, at: uptime)
                } else {
                    self.mruTracker.recordAppActivation(pid: pid, at: uptime)
                }
            }
        }
    }

    private func removeWorkspaceObserver() {
        if let workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver)
            self.workspaceObserver = nil
        }
    }

    // MARK: - Persistence

    private func persistConfiguration() {
        configStore.save(configuration)
    }
}

// MARK: - Shortcuts

public extension WindowSwitcherUtility {
    var settingsShortcuts: [UtilityShortcut] {
        [
            UtilityShortcut(
                id: Self.shortcutBindingID,
                title: "Cycle Windows",
                shortcut: Binding(
                    get: { self.configuration.triggerShortcut },
                    set: { self.setTriggerShortcut($0) }
                ),
                allowClear: false
            )
        ]
    }
}
