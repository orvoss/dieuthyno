import AppKit
import ApplicationServices
import Foundation
import Observation
import DieuthynoCore
import SwiftUI

@MainActor
@Observable
public final class WindowSnapUtility: DieuthynoUtility {
    private static let configStorageKey = "dieuthyno.utility.windowSnap.configuration"

    public let descriptor = UtilityDescriptor(
        id: "window-snap",
        name: "Window Snap",
        shortName: "Windows",
        subtitle: "Keyboard snapping & modifier move/resize",
        symbolName: "macwindow.on.rectangle"
    )

    public let requiresAccessibilityPermission = true
    public var onStateChange: (() -> Void)?
    @ObservationIgnored
    public var onActionPerformed: ((WindowSnapAction) -> Void)?

    public let permissionManager: AccessibilityPermissionManager

    public var configuration: WindowSnapConfiguration {
        didSet {
            guard configuration != oldValue else { return }
            persistConfiguration()
            eventTap.configuration = configuration
            reconcileActiveComponents()
            onStateChange?()
        }
    }

    public private(set) var isTapRunning: Bool = false
    public private(set) var lastActionLabel: String?
    public private(set) var failedShortcutActions: Set<WindowSnapAction> = []

    @ObservationIgnored
    private let configStore: CodableDefaultsStore<WindowSnapConfiguration>
    @ObservationIgnored
    private let windowController = AccessibilityWindowController()
    @ObservationIgnored
    private let previewOverlay = SnapPreviewOverlayController()
    @ObservationIgnored
    private let hotkeyRouter = WindowSnapHotkeyRouter()
    @ObservationIgnored
    private let eventTap: WindowSnapEventTap
    @ObservationIgnored
    private var restoreStore = WindowRestoreStore()
    @ObservationIgnored
    private var lastExternalAppPID: pid_t?
    @ObservationIgnored
    private var lastExternalAppBundleID: String?
    @ObservationIgnored
    private nonisolated(unsafe) var workspaceObserver: NSObjectProtocol?
    @ObservationIgnored
    private var isStarted: Bool = false
    @ObservationIgnored
    private var registeredShortcuts: [WindowSnapAction: GlobalHotkey]?

    public var isEnabled: Bool {
        get { configuration.isEnabled }
        set { configuration.isEnabled = newValue }
    }

    public var healthState: UtilityHealthState {
        guard configuration.isEnabled else {
            return .disabled
        }
        if !permissionManager.isTrusted {
            return .needsPermission("Accessibility access needed")
        }
        if configuration.needsEventTap && !isTapRunning {
            return .error("Event tap paused")
        }
        return .active
    }

    public var statusLine: String {
        guard configuration.isEnabled else {
            return "Window snapping off"
        }
        if !permissionManager.isTrusted {
            return "Accessibility permission required"
        }
        if configuration.needsEventTap && !isTapRunning {
            return "Event tap paused"
        }
        if let lastActionLabel {
            return "Last: \(lastActionLabel)"
        }
        let boundCount = configuration.shortcuts.count
        return "\(boundCount) shortcut\(boundCount == 1 ? "" : "s") active"
    }

    public init(
        permissionManager: AccessibilityPermissionManager,
        defaults: UserDefaults = .standard
    ) {
        self.permissionManager = permissionManager
        let configStore = CodableDefaultsStore<WindowSnapConfiguration>(
            key: Self.configStorageKey,
            defaults: defaults,
            category: "WindowSnap"
        )
        self.configStore = configStore
        let loaded = configStore.load(default: WindowSnapConfiguration())
        self.configuration = loaded
        self.eventTap = WindowSnapEventTap(configuration: loaded, windowController: windowController)

        if let front = NSWorkspace.shared.frontmostApplication,
           front.bundleIdentifier != Bundle.main.bundleIdentifier {
            self.lastExternalAppPID = front.processIdentifier
            self.lastExternalAppBundleID = front.bundleIdentifier
        }

        self.hotkeyRouter.onActionTriggered = { [weak self] action in
            self?.performSnap(action)
        }

        self.eventTap.onTapRunningChanged = { [weak self] running in
            guard let self else { return }
            self.isTapRunning = running
            self.onStateChange?()
        }

        self.eventTap.onEdgePreviewChanged = { [weak self] rect, primaryHeight in
            guard let self else { return }
            if let rect {
                self.previewOverlay.show(quartzRect: rect, primaryScreenHeight: primaryHeight)
            } else {
                self.previewOverlay.hide()
            }
        }

        self.eventTap.onEdgeSnapCommitted = { [weak self] window, pid, action, initialFrame, targetRect in
            self?.commitEdgeSnap(
                window: window,
                pid: pid,
                action: action,
                initialFrame: initialFrame,
                targetRect: targetRect
            )
        }
    }

    deinit {
        if let workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver)
        }
    }

    public func start() {
        guard !isStarted else { return }
        isStarted = true
        installWorkspaceObserver()
        reconcileActiveComponents()
        onStateChange?()
    }

    public func stop() {
        isStarted = false
        removeWorkspaceObserver()
        hotkeyRouter.unregisterAll()
        registeredShortcuts = nil
        eventTap.stop()
        previewOverlay.cleanup()
        isTapRunning = false
    }

    public func refreshPermissions() {
        _ = permissionManager.refresh()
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

    public func performSnap(_ action: WindowSnapAction) {
        guard permissionManager.isTrusted else {
            permissionManager.startPollingIfNeeded()
            return
        }

        guard let target = resolveTargetApplication() else { return }
        guard !configuration.isExcluded(bundleIdentifier: target.bundleID) else { return }
        guard let window = windowController.focusedWindow(for: target.pid),
              !windowController.isFullScreen(window),
              let currentFrame = windowController.frame(of: window)
        else {
            return
        }

        let key = windowController.windowKey(for: window, pid: target.pid)

        if action == .restore {
            if let original = restoreStore.popOriginalFrame(for: key) {
                if windowController.setFrame(original, on: window) {
                    lastActionLabel = action.displayName
                    onActionPerformed?(action)
                    onStateChange?()
                }
            }
            return
        }

        let displays = windowController.availableDisplays()
        guard let currentDisplay = WindowSnapLayoutEngine.displayForWindow(currentFrame, in: displays),
              let targetFrame = WindowSnapLayoutEngine.targetFrame(
                for: action,
                currentFrame: currentFrame,
                display: currentDisplay,
                allDisplays: displays,
                windowGap: configuration.windowGap,
                screenEdgeGap: configuration.screenEdgeGap
              )
        else {
            return
        }

        restoreStore.recordSnap(windowKey: key, currentFrame: currentFrame, targetFrame: targetFrame)
        if windowController.setFrame(targetFrame, on: window) {
            recordActualFrame(of: window, key: key)
            lastActionLabel = action.displayName
            onActionPerformed?(action)
            onStateChange?()
        }
    }

    public func setShortcut(_ shortcut: GlobalHotkey?, for action: WindowSnapAction) {
        var updated = configuration
        updated.setShortcut(shortcut, for: action)
        configuration = updated
    }

    public func resetShortcutsToDefaults() {
        var updated = configuration
        updated.resetShortcutsToDefaults()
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
            WindowSnapPopoverView(utility: self, openSettings: openSettings)
        )
    }

    public func makeSettingsView() -> AnyView {
        AnyView(
            WindowSnapSettingsView(utility: self)
        )
    }

    // MARK: - Private

    private func commitEdgeSnap(
        window: AXUIElement,
        pid: pid_t,
        action: WindowSnapAction,
        initialFrame: WindowRect,
        targetRect: WindowRect
    ) {
        guard !windowController.isFullScreen(window) else { return }
        let key = windowController.windowKey(for: window, pid: pid)
        restoreStore.recordSnap(windowKey: key, currentFrame: initialFrame, targetFrame: targetRect)
        if windowController.setFrame(targetRect, on: window) {
            recordActualFrame(of: window, key: key)
            lastActionLabel = action.displayName
            onActionPerformed?(action)
            onStateChange?()
        }
    }

    private func recordActualFrame(of window: AXUIElement, key: String) {
        guard let actual = windowController.frame(of: window) else { return }
        restoreStore.recordActualFrame(actual, for: key)
    }

    private func resolveTargetApplication() -> (pid: pid_t, bundleID: String?)? {
        let ownBundleID = Bundle.main.bundleIdentifier
        if let front = NSWorkspace.shared.frontmostApplication,
           !front.isTerminated,
           front.bundleIdentifier != ownBundleID {
            return (front.processIdentifier, front.bundleIdentifier)
        }
        if let pid = lastExternalAppPID {
            if let running = NSRunningApplication(processIdentifier: pid), !running.isTerminated {
                return (pid, running.bundleIdentifier ?? lastExternalAppBundleID)
            }
            lastExternalAppPID = nil
            lastExternalAppBundleID = nil
        }
        return nil
    }

    private func reconcileActiveComponents() {
        guard isStarted else { return }

        guard configuration.isEnabled else {
            hotkeyRouter.unregisterAll()
            registeredShortcuts = nil
            failedShortcutActions.removeAll()
            eventTap.stop()
            previewOverlay.hide()
            return
        }

        if !permissionManager.isTrusted {
            permissionManager.startPollingIfNeeded()
            hotkeyRouter.unregisterAll()
            registeredShortcuts = nil
            failedShortcutActions.removeAll()
            eventTap.stop()
            previewOverlay.hide()
            return
        }

        if registeredShortcuts != configuration.shortcuts {
            hotkeyRouter.register(shortcuts: configuration.shortcuts)
            registeredShortcuts = configuration.shortcuts
            failedShortcutActions = hotkeyRouter.failedActions
        }

        if configuration.needsEventTap {
            _ = eventTap.start()
        } else {
            eventTap.stop()
            previewOverlay.hide()
        }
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
            Task { @MainActor [weak self] in
                guard let self, bundleID != Bundle.main.bundleIdentifier else { return }
                self.lastExternalAppPID = pid
                self.lastExternalAppBundleID = bundleID
            }
        }
    }

    private func removeWorkspaceObserver() {
        if let workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver)
            self.workspaceObserver = nil
        }
    }

    private func persistConfiguration() {
        configStore.save(configuration)
    }
}

// MARK: - Shortcuts

public extension WindowSnapUtility {
    var settingsShortcuts: [UtilityShortcut] {
        WindowSnapCategory.allCases.flatMap { WindowSnapAction.actions(in: $0) }.map { action in
            UtilityShortcut(
                id: WindowSnapHotkeyRouter.bindingID(for: action),
                title: action.displayName,
                shortcut: Binding(
                    get: { self.configuration.shortcuts[action] },
                    set: { self.setShortcut($0, for: action) }
                ),
                registrationFailed: failedShortcutActions.contains(action)
            )
        }
    }
}
