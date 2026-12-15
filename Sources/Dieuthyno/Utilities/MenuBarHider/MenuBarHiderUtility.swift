import AppKit
import Foundation
import Observation
import DieuthynoCore
import SwiftUI

@MainActor
@Observable
public final class MenuBarHiderUtility: DieuthynoUtility {
    private static let configStorageKey = "dieuthyno.menuBarHider.configuration"
    private static let hasCompletedFirstEnableKey = "dieuthyno.menuBarHider.hasCompletedFirstEnable"

    public let descriptor = UtilityDescriptor(
        id: "menu-bar-hider",
        name: "Menu Bar Hider",
        shortName: "Bar Hider",
        subtitle: "Collapse third-party menu bar icons behind a divider",
        symbolName: "menubar.arrow.up.rectangle"
    )

    public let requiresAccessibilityPermission = false
    public var onStateChange: (() -> Void)?
    @ObservationIgnored
    public var onHUDEvent: ((DieuthynoBridgeHUDEvent) -> Void)?
    @ObservationIgnored
    public var onOpenSettingsRequested: (() -> Void)? {
        didSet {
            syncOpenSettingsHandler()
        }
    }

    public var configuration: MenuBarHiderConfiguration {
        didSet {
            guard configuration != oldValue else { return }
            persistConfiguration()
            handleConfigurationChange(from: oldValue, to: configuration)
        }
    }

    public private(set) var revealState: MenuBarRevealState = .collapsed
    public private(set) var hasScreenRecordingPermission: Bool = false
    public private(set) var hotkeyRegistrationFailed: Bool = false
    public private(set) var dividerOrderWarning: String?

    @ObservationIgnored
    private let defaults: UserDefaults
    @ObservationIgnored
    private let configurationStore: CodableDefaultsStore<MenuBarHiderConfiguration>
    @ObservationIgnored
    private let hotkeyManager = GlobalHotkeyManager()
    @ObservationIgnored
    private let separatorController = MenuBarSeparatorController()
    @ObservationIgnored
    private let floatingBarController = MenuBarFloatingBarController()
    @ObservationIgnored
    private var stateMachine = MenuBarHiderStateMachine()
    @ObservationIgnored
    private var isStarted: Bool = false
    @ObservationIgnored
    private var cachedOpenSettings: (() -> Void)?

    public var isEnabled: Bool {
        get { configuration.isEnabled }
        set { configuration.isEnabled = newValue }
    }

    public var healthState: UtilityHealthState {
        isEnabled ? .active : .disabled
    }

    public var statusLine: String {
        guard isEnabled else {
            return "Menu bar hider off"
        }
        if dividerOrderWarning != nil {
            return "Divider out of order"
        }
        switch revealState {
        case .collapsed:
            return "Hidden icons collapsed"
        case .expandedHidden:
            return "Hidden icons shown"
        case .expandedAll:
            return "All icons shown"
        }
    }

    public var directActionLabel: String? {
        isEnabled ? (revealState.isExpanded ? "Hide" : "Show") : nil
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let configurationStore = CodableDefaultsStore<MenuBarHiderConfiguration>(
            key: Self.configStorageKey,
            defaults: defaults,
            category: "MenuBarHider"
        )
        self.configurationStore = configurationStore
        self.configuration = configurationStore.load(default: MenuBarHiderConfiguration())
        self.hasScreenRecordingPermission = ScreenRecordingPermissionManager.shared.refresh()

        self.hotkeyManager.onHotKeyPressed = { [weak self] in
            self?.toggleHiddenIcons()
        }

        self.separatorController.onToggleHidden = { [weak self] in
            self?.toggleHiddenIcons()
        }
        self.separatorController.onToggleAll = { [weak self] in
            self?.toggleAllIcons()
        }
        self.separatorController.onHoverExpand = { [weak self] in
            self?.handleHoverExpand()
        }
        self.separatorController.onAutoRehideDue = { [weak self] in
            self?.handleAutoRehideDue()
        }
        self.separatorController.onClickOutside = { [weak self] in
            self?.collapseNow()
        }
        self.separatorController.shouldIgnoreOutsideClick = { [weak self] point in
            self?.floatingBarController.contains(screenPoint: point) ?? false
        }
        syncOpenSettingsHandler()
    }

    // MARK: - DieuthynoUtility

    public func start() {
        guard !isStarted else { return }
        isStarted = true
        refreshPermissions()
        reconcileHotkey()
        if configuration.isEnabled {
            if !defaults.bool(forKey: Self.hasCompletedFirstEnableKey) {
                defaults.set(true, forKey: Self.hasCompletedFirstEnableKey)
                _ = stateMachine.expandForSetup(useAlwaysHiddenSection: configuration.useAlwaysHiddenSection)
                applyCurrentState(
                    notifyToggle: false,
                    shouldRefreshFloatingBar: true,
                    suppressAutoRehide: true
                )
            } else {
                applyCurrentState(notifyToggle: false, shouldRefreshFloatingBar: true)
            }
        } else {
            separatorController.stop()
            floatingBarController.dismiss()
        }
        onStateChange?()
    }

    public func stop() {
        isStarted = false
        hotkeyManager.unregister()
        floatingBarController.dismiss()
        separatorController.stop()
        _ = stateMachine.collapse()
        revealState = .collapsed
        dividerOrderWarning = nil
    }

    public func refreshPermissions() {
        let granted = ScreenRecordingPermissionManager.shared.refresh()
        if granted != hasScreenRecordingPermission {
            hasScreenRecordingPermission = granted
            onStateChange?()
        }
    }

    public func performBridgeDirectAction() {
        toggleHiddenIcons()
    }

    public func makePopoverView(openSettings: @escaping () -> Void) -> AnyView {
        cachedOpenSettings = openSettings
        syncOpenSettingsHandler()
        return AnyView(
            MenuBarHiderPopoverView(utility: self, openSettings: openSettings)
        )
    }

    public func makeSettingsView() -> AnyView {
        AnyView(
            MenuBarHiderSettingsView(utility: self)
        )
    }

    // MARK: - Actions

    public func toggleHiddenIcons() {
        guard configuration.isEnabled else { return }
        _ = stateMachine.toggleHidden()
        applyCurrentState(notifyToggle: true, shouldRefreshFloatingBar: true)
    }

    public func toggleAllIcons() {
        guard configuration.isEnabled else { return }
        _ = stateMachine.toggleAll(useAlwaysHiddenSection: configuration.useAlwaysHiddenSection)
        applyCurrentState(notifyToggle: true, shouldRefreshFloatingBar: true)
    }

    public func collapseNow() {
        let previous = stateMachine.state
        _ = stateMachine.collapse()
        applyCurrentState(notifyToggle: previous != stateMachine.state, shouldRefreshFloatingBar: true)
    }

    public func requestScreenRecordingPermission() {
        hasScreenRecordingPermission = ScreenRecordingPermissionManager.shared.requestAccess()
        if !hasScreenRecordingPermission {
            openScreenRecordingSettings()
        }
        onStateChange?()
    }

    public func openScreenRecordingSettings() {
        ScreenRecordingPermissionManager.shared.openSystemSettings()
    }

    // MARK: - Private

    private func handleHoverExpand() {
        guard configuration.isEnabled, configuration.expandOnHover else { return }
        let previous = stateMachine.state
        let next = stateMachine.expandFromHover()
        guard next != previous else { return }
        applyCurrentState(notifyToggle: true, shouldRefreshFloatingBar: true)
    }

    private func handleAutoRehideDue() {
        if separatorController.isUserInteractingWithMenuBar {
            applyCurrentState(notifyToggle: false, shouldRefreshFloatingBar: false)
            return
        }
        guard stateMachine.evaluateAutoRehide(now: Date()) else { return }
        applyCurrentState(notifyToggle: true, shouldRefreshFloatingBar: true)
    }

    private func handleConfigurationChange(
        from oldValue: MenuBarHiderConfiguration,
        to newValue: MenuBarHiderConfiguration
    ) {
        if newValue.isEnabled != oldValue.isEnabled
            || newValue.toggleShortcut != oldValue.toggleShortcut {
            reconcileHotkey()
        }

        if !newValue.isEnabled {
            _ = stateMachine.collapse()
            revealState = .collapsed
            dividerOrderWarning = nil
            floatingBarController.dismiss()
            separatorController.stop()
            onStateChange?()
            return
        }

        var suppressAutoRehide = false
        if !oldValue.isEnabled && newValue.isEnabled {
            if !defaults.bool(forKey: Self.hasCompletedFirstEnableKey) {
                defaults.set(true, forKey: Self.hasCompletedFirstEnableKey)
                // Start expanded on first enable so dividers are visible for ⌘-dragging.
                _ = stateMachine.expandForSetup(useAlwaysHiddenSection: newValue.useAlwaysHiddenSection)
                suppressAutoRehide = true
            } else {
                _ = stateMachine.collapse()
            }
        }

        if newValue.useAlwaysHiddenSection != oldValue.useAlwaysHiddenSection {
            _ = stateMachine.reconcile(useAlwaysHiddenSection: newValue.useAlwaysHiddenSection)
        }

        if !newValue.useFloatingBarForNotch {
            floatingBarController.dismiss()
        } else if !oldValue.useFloatingBarForNotch {
            hasScreenRecordingPermission = ScreenRecordingPermissionManager.shared.refresh()
        }

        let shouldRefreshFloatingBar = newValue.isEnabled != oldValue.isEnabled
            || newValue.useAlwaysHiddenSection != oldValue.useAlwaysHiddenSection
            || newValue.useFloatingBarForNotch != oldValue.useFloatingBarForNotch

        if isStarted {
            applyCurrentState(
                notifyToggle: false,
                shouldRefreshFloatingBar: shouldRefreshFloatingBar,
                suppressAutoRehide: suppressAutoRehide
            )
        } else {
            revealState = stateMachine.state
            onStateChange?()
        }
    }

    private func applyCurrentState(
        notifyToggle: Bool,
        shouldRefreshFloatingBar: Bool,
        suppressAutoRehide: Bool = false
    ) {
        let currentState = stateMachine.state
        revealState = currentState

        guard configuration.isEnabled else {
            dividerOrderWarning = nil
            floatingBarController.dismiss()
            separatorController.stop()
            onStateChange?()
            return
        }

        let deadline: Date?
        if suppressAutoRehide {
            stateMachine.clearAutoRehideDeadline()
            deadline = nil
        } else {
            deadline = stateMachine.scheduleAutoRehide(now: Date(), config: configuration)
        }

        if isStarted {
            let orderStatus = separatorController.apply(
                state: currentState,
                configuration: configuration,
                autoRehideDeadline: deadline
            )

            switch orderStatus {
            case .valid:
                dividerOrderWarning = nil
            case .hiddenDividerRightOfToggle:
                dividerOrderWarning = "Divider is right of the toggle icon — hold ⌘ and drag it to the left before collapsing."
                if stateMachine.state == .collapsed {
                    _ = stateMachine.expandForSetup(useAlwaysHiddenSection: configuration.useAlwaysHiddenSection)
                    revealState = stateMachine.state
                }
            case .alwaysHiddenDividerRightOfHidden:
                dividerOrderWarning = "Always-Hidden divider must stay to the left of the main divider — hold ⌘ and drag it left."
            }

            if revealState.isExpanded && configuration.useFloatingBarForNotch {
                if shouldRefreshFloatingBar {
                    let granted = ScreenRecordingPermissionManager.shared.refresh()
                    hasScreenRecordingPermission = granted
                    if granted {
                        floatingBarController.showMenuBarPreview(
                            toggleButtonScreenRect: separatorController.toggleButtonScreenRect
                        )
                    } else {
                        floatingBarController.dismiss()
                    }
                }
            } else {
                floatingBarController.dismiss()
            }
        }

        onStateChange?()
        if notifyToggle {
            emitStateToggledHUD(revealState)
        }
    }

    private func emitStateToggledHUD(_ state: MenuBarRevealState) {
        let title: String
        switch state {
        case .collapsed:
            title = "Menu Bar Icons Hidden"
        case .expandedHidden:
            title = "Hidden Icons Shown"
        case .expandedAll:
            title = "All Menu Bar Icons Shown"
        }
        onHUDEvent?(
            DieuthynoBridgeHUDEvent(
                utilityID: id,
                title: title,
                subtitle: statusLine,
                symbolName: descriptor.symbolName,
                accent: state.isExpanded ? .blue : .gray,
                duration: 1.6
            )
        )
    }

    private func syncOpenSettingsHandler() {
        let hasHandler = onOpenSettingsRequested != nil || cachedOpenSettings != nil
        if hasHandler {
            separatorController.onOpenSettings = { [weak self] in
                guard let self else { return }
                if let handler = self.onOpenSettingsRequested ?? self.cachedOpenSettings {
                    handler()
                }
            }
        } else {
            separatorController.onOpenSettings = nil
        }
    }

    private func reconcileHotkey() {
        let shortcut = (isStarted && configuration.isEnabled) ? configuration.toggleShortcut : nil
        let succeeded = hotkeyManager.register(shortcut)
        hotkeyRegistrationFailed = !succeeded && shortcut != nil
    }

    private func persistConfiguration() {
        configurationStore.save(configuration)
    }
}
