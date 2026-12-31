import Foundation
import Observation
import DieuthynoCore
import SwiftUI

@MainActor
@Observable
public final class MouseFixUtility: DieuthynoUtility {
    private static let configStorageKey = "dieuthyno.utility.mouseFix.configuration"

    public let descriptor = UtilityDescriptor(
        id: "mouse-fix",
        name: "Mouse Fix",
        shortName: "Mouse",
        subtitle: "Smooth scrolling, reverse wheel, gestures, and pointer tuning",
        symbolName: "computermouse"
    )

    public let requiresAccessibilityPermission = true
    public var onStateChange: (() -> Void)?
    @ObservationIgnored
    public var onHUDEvent: ((DieuthynoBridgeHUDEvent) -> Void)?

    public let permissionManager: AccessibilityPermissionManager

    public var configuration: MouseFixConfiguration {
        didSet {
            guard configuration != oldValue else { return }
            persistConfiguration()
            eventTap.configuration = configuration
            if configuration.toggleShortcut != oldValue.toggleShortcut {
                reconcileHotkey()
            }
            if configuration.isEnabled != oldValue.isEnabled {
                reconcileDeviceMonitor()
            }
            if configuration.isEnabled != oldValue.isEnabled
                || configuration.pointerMode != oldValue.pointerMode
                || configuration.pointerSensitivity != oldValue.pointerSensitivity
                || configuration.disablePointerAcceleration != oldValue.disablePointerAcceleration {
                applyPointerSettings()
            }
            reconcileTapLifecycle()
            onStateChange?()
        }
    }

    public private(set) var isTapRunning: Bool = false
    public private(set) var sessionScrollCount: Int = 0
    public private(set) var sessionActionCount: Int = 0
    public private(set) var lastTriggeredActionTitle: String?
    public private(set) var connectedMice: [ConnectedMouseDevice] = []
    public private(set) var pointerStatusDescription: String = "Using macOS system pointer settings"
    public private(set) var hotkeyRegistrationFailed: Bool = false

    @ObservationIgnored
    private let store: CodableDefaultsStore<MouseFixConfiguration>
    @ObservationIgnored
    private let eventTap: MouseFixEventTap
    @ObservationIgnored
    private let deviceMonitor = MouseDeviceMonitor()
    @ObservationIgnored
    private let pointerController: MousePointerController
    @ObservationIgnored
    private let hotkeyManager = GlobalHotkeyManager()
    @ObservationIgnored
    private var isStarted: Bool = false

    public var isEnabled: Bool {
        get { configuration.isEnabled }
        set { configuration.isEnabled = newValue }
    }

    public var healthState: UtilityHealthState {
        if !configuration.isEnabled {
            return .disabled
        }
        if configuration.needsEventTap {
            if !permissionManager.isTrusted {
                return .needsPermission("Accessibility access needed")
            }
            if !isTapRunning {
                return .error("Event tap paused")
            }
        }
        return .active
    }

    public var statusLine: String { popoverSubtitle }

    public var popoverSubtitle: String {
        guard configuration.isEnabled else {
            return "Mouse enhancements off"
        }
        var parts: [String] = []
        if configuration.smoothnessPreset != .off {
            parts.append("Smooth \(configuration.smoothnessPreset.title.lowercased())")
        }
        if configuration.reverseScrollDirection {
            parts.append("Reverse scroll")
        }
        let bindings = configuration.activeBindingCount
        if bindings > 0 {
            parts.append("\(bindings) \(bindings == 1 ? "binding" : "bindings")")
        }
        if configuration.pointerMode == .custom && configuration.disablePointerAcceleration {
            parts.append("Linear pointer")
        }
        return parts.isEmpty ? "Active" : parts.prefix(2).joined(separator: " · ")
    }

    public init(
        permissionManager: AccessibilityPermissionManager,
        defaults: UserDefaults = .standard
    ) {
        self.permissionManager = permissionManager
        let store = CodableDefaultsStore<MouseFixConfiguration>(
            key: Self.configStorageKey,
            defaults: defaults,
            category: "MouseFix"
        )
        self.store = store
        self.pointerController = MousePointerController(defaults: defaults)
        let initialConfig = store.load(default: MouseFixConfiguration())
        self.configuration = initialConfig
        self.eventTap = MouseFixEventTap(configuration: initialConfig)
        self.connectedMice = initialConfig.isEnabled ? MouseDeviceMonitor.enumerateConnectedExternalMice() : []

        self.eventTap.onSmoothedScrollStarted = { [weak self] in
            self?.sessionScrollCount += 1
        }
        self.eventTap.onActionTriggered = { [weak self] action in
            self?.sessionActionCount += 1
            self?.lastTriggeredActionTitle = action.title
        }
        self.eventTap.onTapRunningChanged = { [weak self] running in
            self?.isTapRunning = running
            self?.onStateChange?()
        }
        self.deviceMonitor.onDevicesChanged = { [weak self] devices in
            guard let self else { return }
            self.connectedMice = devices
            if self.configuration.isEnabled && self.configuration.pointerMode == .custom {
                // Re-apply pointer properties automatically when an external mouse is plugged in.
                self.applyPointerSettings()
            }
            self.onStateChange?()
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
        isStarted = true
        reconcileHotkey()
        reconcileDeviceMonitor()
        applyPointerSettings()
        reconcileTapLifecycle()
    }

    public func stop() {
        isStarted = false
        hotkeyManager.unregister()
        deviceMonitor.stop()
        eventTap.stop()
        isTapRunning = false
        pointerController.restoreSystemDefaultsIfNeeded()
        pointerStatusDescription = pointerController.lastStatusDescription
        onStateChange?()
    }

    public func refreshPermissions() {
        _ = permissionManager.refresh()
        connectedMice = deviceMonitor.refresh(forceNotify: false)
        reconcileTapLifecycle()
    }

    public func restartTap() {
        eventTap.stop()
        _ = permissionManager.refresh()
        reconcileTapLifecycle()
    }

    public func resetSessionCounts() {
        sessionScrollCount = 0
        sessionActionCount = 0
        lastTriggeredActionTitle = nil
    }

    public func requestAccessibilityPermission() {
        permissionManager.requestPermissionPrompt()
        reconcileTapLifecycle()
    }

    public func resetAndRequestAccessibilityPermission() {
        permissionManager.resetAndRequestPermission()
        reconcileTapLifecycle()
    }

    // MARK: - Binding & Config Mutation Helpers

    public func addBinding(
        button: MouseButton? = nil,
        trigger: MouseButtonTrigger? = nil,
        action: MouseAction = .navigateBack
    ) {
        var updated = configuration
        // A row on an already used button and trigger would be shadowed and never fire.
        let slot = updated.firstUnusedBindingSlot()
        updated.buttonBindings.append(
            MouseButtonBinding(
                button: button ?? slot?.button ?? .button4,
                trigger: trigger ?? slot?.trigger ?? .click,
                action: action,
                isEnabled: true
            )
        )
        configuration = updated
    }

    public func removeBinding(id: UUID) {
        var updated = configuration
        updated.buttonBindings.removeAll { $0.id == id }
        configuration = updated
    }

    public func resetDefaultBindings() {
        var updated = configuration
        updated.buttonBindings = MouseFixConfiguration.defaultButtonBindings
        updated.dragToScrollButton = nil
        configuration = updated
    }

    public func setLinearPointerQuickToggle(_ enabled: Bool) {
        var updated = configuration
        if enabled {
            updated.pointerMode = .custom
            updated.disablePointerAcceleration = true
        } else {
            updated.disablePointerAcceleration = false
            if abs(updated.pointerSensitivity - MouseFixConfiguration.defaultPointerSensitivity) < 0.01 {
                updated.pointerMode = .systemDefault
            }
        }
        configuration = updated
    }

    public func reapplyPointerSettings() {
        applyPointerSettings()
        onStateChange?()
    }

    public func restoreSystemPointerDefaults() {
        var updated = configuration
        updated.pointerMode = .systemDefault
        updated.disablePointerAcceleration = false
        updated.pointerSensitivity = MouseFixConfiguration.defaultPointerSensitivity
        configuration = updated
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

    public func makePopoverView(openSettings: @escaping () -> Void) -> AnyView {
        AnyView(
            MouseFixPopoverView(utility: self, openSettings: openSettings)
        )
    }

    public func makeSettingsView() -> AnyView {
        AnyView(
            MouseFixSettingsView(utility: self)
        )
    }

    // MARK: - Private

    private func reconcileDeviceMonitor() {
        if isStarted && configuration.isEnabled {
            deviceMonitor.start()
        } else {
            deviceMonitor.stop()
        }
    }

    private func reconcileHotkey() {
        let succeeded = hotkeyManager.register(configuration.toggleShortcut)
        hotkeyRegistrationFailed = !succeeded && configuration.toggleShortcut != nil
    }

    private func applyPointerSettings() {
        pointerController.apply(configuration: configuration)
        pointerStatusDescription = pointerController.lastStatusDescription
    }

    private func reconcileTapLifecycle() {
        guard configuration.isEnabled, configuration.needsEventTap else {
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

public extension MouseFixUtility {
    var settingsShortcuts: [UtilityShortcut] {
        [
            UtilityShortcut(
                id: hotkeyManager.bindingID,
                title: "Toggle Mouse Fix",
                shortcut: Binding(
                    get: { self.configuration.toggleShortcut },
                    set: { self.configuration.toggleShortcut = $0 }
                ),
                registrationFailed: hotkeyRegistrationFailed
            )
        ]
    }
}
