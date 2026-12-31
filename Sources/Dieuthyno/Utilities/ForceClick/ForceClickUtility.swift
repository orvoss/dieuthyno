import Foundation
import Observation
import DieuthynoCore
import SwiftUI

@MainActor
@Observable
public final class ForceClickUtility: DieuthynoUtility {
    private static let configStorageKey = "dieuthyno.utility.forceClick.configuration"

    public let descriptor = UtilityDescriptor(
        id: "force-click-middle-click",
        name: "Force Click",
        shortName: "Force Click",
        subtitle: "Bind Force Click on your trackpad to middle click",
        symbolName: "hand.tap"
    )

    public let requiresAccessibilityPermission = true
    public var onStateChange: (() -> Void)?
    @ObservationIgnored
    public var onHUDEvent: ((DieuthynoBridgeHUDEvent) -> Void)?

    public let permissionManager: AccessibilityPermissionManager

    public var configuration: ForceClickConfiguration {
        didSet {
            guard configuration != oldValue else { return }
            persistConfiguration()
            eventTap.configuration = configuration
            if configuration.toggleShortcut != oldValue.toggleShortcut {
                reconcileHotkey()
            }
            reconcileTapLifecycle()
            onStateChange?()
        }
    }

    public private(set) var isTapRunning: Bool = false
    public private(set) var sessionMiddleClickCount: Int = 0
    public private(set) var hotkeyRegistrationFailed: Bool = false

    private let store: CodableDefaultsStore<ForceClickConfiguration>
    private let eventTap: ForceClickEventTap
    private let hotkeyManager = GlobalHotkeyManager()

    public var isEnabled: Bool {
        get { configuration.isEnabled }
        set { configuration.isEnabled = newValue }
    }

    public var statusLine: String {
        if !isEnabled { return "Off" }
        if healthState.needsAttention { return healthState.statusLabel }
        return "Trackpad middle click"
    }

    public var healthState: UtilityHealthState {
        if !configuration.isEnabled {
            return .disabled
        }
        if !permissionManager.isTrusted {
            return .needsPermission("Accessibility access needed")
        }
        if !isTapRunning {
            return .error("Event tap paused")
        }
        return .active
    }

    public init(
        permissionManager: AccessibilityPermissionManager,
        defaults: UserDefaults = .standard
    ) {
        self.permissionManager = permissionManager
        let store = CodableDefaultsStore<ForceClickConfiguration>(
            key: Self.configStorageKey,
            defaults: defaults,
            category: "ForceClick"
        )
        self.store = store
        let initialConfig = store.load(default: ForceClickConfiguration())
        self.configuration = initialConfig
        self.eventTap = ForceClickEventTap(configuration: initialConfig)

        self.eventTap.onMiddleClickEmitted = { [weak self] in
            self?.sessionMiddleClickCount += 1
        }
        self.eventTap.onTapRunningChanged = { [weak self] running in
            self?.isTapRunning = running
            self?.onStateChange?()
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
        reconcileHotkey()
        reconcileTapLifecycle()
    }

    public func stop() {
        hotkeyManager.unregister()
        eventTap.stop()
        isTapRunning = false
        onStateChange?()
    }

    public func refreshPermissions() {
        _ = permissionManager.refresh()
        reconcileTapLifecycle()
    }

    public func restartTap() {
        eventTap.stop()
        _ = permissionManager.refresh()
        reconcileTapLifecycle()
    }

    public func resetSessionCount() {
        sessionMiddleClickCount = 0
    }

    public func requestAccessibilityPermission() {
        permissionManager.requestPermissionPrompt()
        reconcileTapLifecycle()
    }

    public func resetAndRequestAccessibilityPermission() {
        permissionManager.resetAndRequestPermission()
        reconcileTapLifecycle()
    }

    public func addExcludedBundle(_ bundleIdentifier: String) {
        var updated = configuration
        updated.addExcludedBundle(bundleIdentifier)
        configuration = updated
    }

    public func removeExcludedBundle(_ bundleIdentifier: String) {
        var updated = configuration
        updated.removeExcludedBundle(bundleIdentifier)
        configuration = updated
    }

    public func setToggleShortcut(_ shortcut: GlobalHotkey?) {
        var updated = configuration
        updated.toggleShortcut = shortcut
        configuration = updated
    }

    private func reconcileHotkey() {
        let succeeded = hotkeyManager.register(configuration.toggleShortcut)
        hotkeyRegistrationFailed = !succeeded && configuration.toggleShortcut != nil
    }

    public func makePopoverView(openSettings: @escaping () -> Void) -> AnyView {
        AnyView(
            ForceClickPopoverView(utility: self, openSettings: openSettings)
        )
    }

    public func makeSettingsView() -> AnyView {
        AnyView(
            ForceClickSettingsView(utility: self)
        )
    }

    private func reconcileTapLifecycle() {
        guard configuration.isEnabled else {
            eventTap.stop()
            isTapRunning = false
            onStateChange?()
            return
        }

        if permissionManager.isTrusted {
            let started = eventTap.start()
            isTapRunning = started
        } else {
            eventTap.stop()
            isTapRunning = false
            permissionManager.startPollingIfNeeded()
        }
        onStateChange?()
    }

    private func persistConfiguration() {
        store.save(configuration)
    }
}

// MARK: - Shortcuts

public extension ForceClickUtility {
    var settingsShortcuts: [UtilityShortcut] {
        [
            UtilityShortcut(
                id: hotkeyManager.bindingID,
                title: "Toggle Force Click",
                shortcut: Binding(
                    get: { self.configuration.toggleShortcut },
                    set: { self.configuration.toggleShortcut = $0 }
                ),
                registrationFailed: hotkeyRegistrationFailed
            )
        ]
    }
}
