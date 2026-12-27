import AVFoundation
import Combine
import Defaults
import KeyboardShortcuts
import DieuthynoCore
import SwiftUI

/// High-level tab identifiers for controlling the Notch programmatically from dieuthyno.
public enum NotchQuickTab: String, CaseIterable, Identifiable, Sendable {
    case home
    case shelf
    case calendar
    case clipboard
    case aiUsage
    case omnia
    case protonPass

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .home: return "Home"
        case .shelf: return "Shelf"
        case .calendar: return "Calendar"
        case .clipboard: return "Maccy"
        case .aiUsage: return "AI Usage"
        case .omnia: return "omnia"
        case .protonPass: return "Proton Pass"
        }
    }

    public var symbolName: String {
        switch self {
        case .home: return "house.fill"
        case .shelf: return "tray.fill"
        case .calendar: return "calendar"
        case .clipboard: return "doc.on.clipboard"
        case .aiUsage: return "chart.bar.fill"
        case .omnia: return "bubble.left.and.bubble.right.fill"
        case .protonPass: return "key.fill"
        }
    }

    var notchView: NotchViews {
        switch self {
        case .home: return .home
        case .shelf: return .shelf
        case .calendar: return .calendar
        case .clipboard: return .clipboard
        case .aiUsage: return .aiUsage
        case .omnia: return .omnia
        case .protonPass: return .protonPass
        }
    }
}

/// Owns the full boring.notch window, multi-display, drag-detector, lock-screen,
/// onboarding, and keyboard-shortcut lifecycle inside dieuthyno.
@MainActor
public final class NotchController: NSObject, ObservableObject {
    public static let shared = NotchController()

    @Published public private(set) var isRunning: Bool = false

    var windows: [String: NSWindow] = [:] // UUID -> NSWindow
    var viewModels: [String: BoringViewModel] = [:] // UUID -> BoringViewModel
    var window: NSWindow?
    let vm: BoringViewModel = .init()
    var coordinator: BoringViewCoordinator { BoringViewCoordinator.shared }
    var quickShareService: QuickShareService { QuickShareService.shared }
    var closeNotchTask: Task<Void, Never>?

    private var previousScreens: [NSScreen]?
    private var onboardingWindowController: NSWindowController?
    private var notificationObservers: [NSObjectProtocol] = []
    private var screenLockedObserver: Any?
    private var screenUnlockedObserver: Any?
    private var isScreenLocked: Bool = false
    private var windowScreenDidChangeObservers: [ObjectIdentifier: Any] = [:]
    private var dragDetectors: [String: DragDetector] = [:] // UUID -> DragDetector
    private var shortcutsRegistered: Bool = false
    private var isShortcutRecordingSuspended: Bool = false
    private var shortcutSuspensionObserver: NSObjectProtocol?
    private var shortcutChangeObserver: NSObjectProtocol?

    private static let registryPrefix = "notch."
    /// Posted by the KeyboardShortcuts package whenever any named shortcut is changed or reset.
    private static let shortcutChangeNotification = Notification.Name("KeyboardShortcuts_shortcutByNameDidChange")

    /// Every global shortcut handler registered by `registerKeyboardShortcutsIfNeeded()`,
    /// with the label shown in `ShortcutRegistry` conflict warnings.
    private static let managedShortcuts: [(name: KeyboardShortcuts.Name, actionName: String)] = [
        (.toggleSneakPeek, "Toggle Sneak Peek"),
        (.toggleNotchOpen, "Toggle Notch"),
        (.openCalendar, "Open Calendar"),
        (.openOmniaNotch, "Open omnia"),
        (.clipboardHistoryPanel, "Clipboard History"),
        (.openProtonPass, "Open Proton Pass"),
        (.openAIUsage, "Open AI Usage")
    ]

    private static let managedShortcutNames: [KeyboardShortcuts.Name] = managedShortcuts.map(\.name)

    public var isNotchOpen: Bool {
        if Defaults[.showOnAllDisplays] {
            return viewModels.values.contains(where: { $0.notchState == .open })
        }
        return vm.notchState == .open
    }

    public var hasNotchDisplay: Bool {
        NSScreen.screens.contains { $0.safeAreaInsets.top > 0 }
    }

    public var availableQuickTabs: [NotchQuickTab] {
        var tabs: [NotchQuickTab] = [.home]
        if Defaults[.boringShelf] { tabs.append(.shelf) }
        if Defaults[.showCalendar] { tabs.append(.calendar) }
        if Defaults[.enableMaccyClipboard] { tabs.append(.clipboard) }
        if Defaults[.enableAIUsage] { tabs.append(.aiUsage) }
        if Defaults[.enableOmnia] { tabs.append(.omnia) }
        if Defaults[.enableProtonPass] { tabs.append(.protonPass) }
        return tabs
    }

    private override init() {
        super.init()
        // Permanent observer (the controller is a singleton): suspension state must stay
        // current even while the notch is stopped so `start()` never re-enables hotkeys mid-recording.
        shortcutSuspensionObserver = NotificationCenter.default.addObserver(
            forName: .dieuthynoShortcutRecordingSuspensionDidChange,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let suspended = notification.userInfo?[DieuthynoShortcutNotificationKey.isSuspended] as? Bool ?? false
            MainActor.assumeIsolated {
                self?.setShortcutRecordingSuspended(suspended)
            }
        }
    }

    // MARK: - Lifecycle

    public func start() {
        guard !isRunning else { return }
        NotchDefaultsMigration.migrateIfNeeded()
        isRunning = true

        // Touch shared coordinator & services so they initialize after migration
        _ = coordinator
        _ = quickShareService

        installObservers()
        registerKeyboardShortcutsIfNeeded()
        applyShortcutEnablement()
        startShortcutRegistrySync()

        OmniaManager.shared.startIfEnabled()
        DieuthynoManager.shared.startIfEnabled()

        if !Defaults[.showOnAllDisplays] {
            if let screen = NSScreen.main ?? NSScreen.screens.first {
                let viewModel = self.vm
                let window = createBoringNotchWindow(for: screen, with: viewModel)
                self.window = window
                adjustWindowPosition(changeAlpha: true)
            }
        } else {
            adjustWindowPosition(changeAlpha: true)
        }

        setupDragDetectors()

        if Defaults[.hudReplacement] {
            Task { @MainActor in
                let authorized = await XPCHelperClient.shared.isAccessibilityAuthorized()
                if authorized {
                    await MediaKeyInterceptor.shared.start(promptIfNeeded: false)
                }
            }
        }

        if coordinator.firstLaunch {
            // dieuthyno owns first-launch onboarding (Utility Bar), so the legacy boring.notch
            // welcome window and sound are skipped. Mark the notch as launched quietly.
            coordinator.firstLaunch = false
            coordinator.helloAnimationRunning = false
        } else if Defaults[.mediaController] == .nowPlaying {
            Task { @MainActor [weak self] in
                // The check is asynchronous and still running at launch.
                await MusicManager.shared.deprecationCheck?.value
                guard let self, self.isRunning, MusicManager.shared.isNowPlayingDeprecated else { return }
                self.showOnboardingWindow(step: .musicPermission)
            }
        }

        previousScreens = NSScreen.screens
    }

    public func stop() {
        guard isRunning else { return }
        isRunning = false
        // The unlock observer is removed below, so this would otherwise stay set.
        isScreenLocked = false
        applyShortcutEnablement()
        stopShortcutRegistrySync()

        closeNotchTask?.cancel()
        closeNotchTask = nil

        removeObservers()
        MediaKeyInterceptor.shared.stop()
        OmniaManager.shared.stop()
        DieuthynoManager.shared.stop()

        cleanupDragDetectors()
        cleanupAllWindows()

        onboardingWindowController?.close()
        onboardingWindowController = nil
    }

    public func shutdown() {
        stop()
        MusicManager.shared.destroy()
        XPCHelperClient.shared.stopMonitoringAccessibilityAuthorization()
    }

    // MARK: - Public Controls for dieuthyno UI

    public func toggleNotch() {
        guard isRunning else { return }
        let targetVM = activeViewModelForCursor()
        closeNotchTask?.cancel()
        closeNotchTask = nil

        if targetVM.notchState == .open {
            ProtonPassManager.shared.cancelKeepOpen()
            OmniaManager.shared.endComposing()
            CalendarManager.shared.endEditing()
            targetVM.close()
        } else {
            targetVM.open()
        }
    }

    public func openNotch(tab: NotchQuickTab? = nil) {
        guard isRunning else { return }
        let targetVM = activeViewModelForCursor()
        closeNotchTask?.cancel()
        closeNotchTask = nil

        if let tab {
            coordinator.currentView = tab.notchView
            switch tab {
            case .calendar:
                CalendarManager.shared.handleTabOpened()
                setNotchWindowsAllowKeyInput(true, makeKey: false, resignKey: false)
            case .aiUsage:
                AIUsageManager.shared.refreshIfStale(tabOpening: true)
            case .clipboard:
                setNotchWindowsAllowKeyInput(true, makeKey: true, resignKey: false)
                NotificationCenter.default.post(name: .maccyFocusSearch, object: nil)
            case .protonPass:
                let frontApp = NSWorkspace.shared.frontmostApplication
                let appName = frontApp?.bundleIdentifier == Bundle.main.bundleIdentifier
                    ? nil
                    : frontApp?.localizedName
                ProtonPassManager.shared.captureFrontmostApp(appName)
                setNotchWindowsAllowKeyInput(true, makeKey: true, resignKey: false)
                NotificationCenter.default.post(name: .protonPassFocusSearch, object: nil)
            case .omnia:
                setNotchWindowsAllowKeyInput(true, makeKey: false, resignKey: false)
            case .home, .shelf:
                break
            }
        }

        targetVM.open()
    }

    public func closeNotch() {
        guard isRunning else { return }
        closeNotchTask?.cancel()
        closeNotchTask = nil
        ProtonPassManager.shared.cancelKeepOpen()
        OmniaManager.shared.endComposing()
        CalendarManager.shared.endEditing()
        if Defaults[.showOnAllDisplays] {
            viewModels.values.forEach { $0.close() }
        } else {
            vm.close()
        }
    }

    public func showOnboarding() {
        showOnboardingWindow(step: .welcome)
    }

    // MARK: - Observers

    private func installObservers() {
        removeObservers()

        let nc = NotificationCenter.default

        notificationObservers.append(
            nc.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.screenConfigurationDidChange()
                }
            }
        )

        notificationObservers.append(
            nc.addObserver(
                forName: Notification.Name.selectedScreenChanged,
                object: nil,
                queue: nil
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.adjustWindowPosition(changeAlpha: true)
                    self?.setupDragDetectors()
                }
            }
        )

        notificationObservers.append(
            nc.addObserver(
                forName: Notification.Name.notchHeightChanged,
                object: nil,
                queue: nil
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.adjustWindowPosition()
                    self?.setupDragDetectors()
                }
            }
        )

        notificationObservers.append(
            nc.addObserver(
                forName: Notification.Name.automaticallySwitchDisplayChanged,
                object: nil,
                queue: nil
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.adjustWindowPosition(changeAlpha: true)
                    self?.setupDragDetectors()
                }
            }
        )

        notificationObservers.append(
            nc.addObserver(
                forName: Notification.Name.showOnAllDisplaysChanged,
                object: nil,
                queue: nil
            ) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.cleanupWindows(shouldInvert: true)
                    self.adjustWindowPosition(changeAlpha: true)
                    self.setupDragDetectors()
                }
            }
        )

        notificationObservers.append(
            nc.addObserver(
                forName: Notification.Name.expandedDragDetectionChanged,
                object: nil,
                queue: nil
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.setupDragDetectors()
                }
            }
        )

        notificationObservers.append(
            nc.addObserver(
                forName: Notification.Name.omniaKeyInputChanged,
                object: nil,
                queue: nil
            ) { [weak self] notification in
                let enabled = notification.userInfo?["enabled"] as? Bool ?? false
                let makeKey = notification.userInfo?["makeKey"] as? Bool ?? false
                let resignKey = notification.userInfo?["resignKey"] as? Bool ?? false
                Task { @MainActor in
                    self?.setNotchWindowsAllowKeyInput(enabled, makeKey: makeKey, resignKey: resignKey)
                }
            }
        )

        screenLockedObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name(rawValue: "com.apple.screenIsLocked"),
            object: nil,
            queue: .main
        ) { [weak self] notification in
            Task { @MainActor in
                self?.onScreenLocked(notification)
            }
        }

        screenUnlockedObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name(rawValue: "com.apple.screenIsUnlocked"),
            object: nil,
            queue: .main
        ) { [weak self] notification in
            Task { @MainActor in
                self?.onScreenUnlocked(notification)
            }
        }
    }

    private func removeObservers() {
        let nc = NotificationCenter.default
        for observer in notificationObservers {
            nc.removeObserver(observer)
        }
        notificationObservers.removeAll()

        if let observer = screenLockedObserver {
            DistributedNotificationCenter.default().removeObserver(observer)
            screenLockedObserver = nil
        }
        if let observer = screenUnlockedObserver {
            DistributedNotificationCenter.default().removeObserver(observer)
            screenUnlockedObserver = nil
        }
    }

    // MARK: - Keyboard Shortcuts

    private func setShortcutRecordingSuspended(_ suspended: Bool) {
        guard suspended != isShortcutRecordingSuspended else { return }
        isShortcutRecordingSuspended = suspended
        applyShortcutEnablement()
    }

    // MARK: Shortcut Registry Sync

    /// Mirrors the notch's `KeyboardShortcuts` into `ShortcutRegistry` and keeps them live
    /// while the user rebinds them, so conflicts with other dieuthyno shortcuts show up immediately.
    private func startShortcutRegistrySync() {
        if shortcutChangeObserver == nil {
            shortcutChangeObserver = NotificationCenter.default.addObserver(
                forName: Self.shortcutChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.syncShortcutRegistry()
                }
            }
        }
        syncShortcutRegistry()
    }

    private func stopShortcutRegistrySync() {
        if let observer = shortcutChangeObserver {
            NotificationCenter.default.removeObserver(observer)
            shortcutChangeObserver = nil
        }
        ShortcutRegistry.shared.removeBindings(withPrefix: Self.registryPrefix)
    }

    private func syncShortcutRegistry() {
        guard isRunning else { return }
        let registry = ShortcutRegistry.shared
        registry.removeBindings(withPrefix: Self.registryPrefix)
        for entry in Self.managedShortcuts {
            guard let shortcut = KeyboardShortcuts.getShortcut(for: entry.name) else { continue }
            registry.setBinding(
                id: Self.registryPrefix + entry.name.rawValue,
                ownerName: "Notch",
                actionName: entry.actionName,
                shortcut: Self.globalHotkey(from: shortcut)
            )
        }
    }

    private static func globalHotkey(from shortcut: KeyboardShortcuts.Shortcut) -> GlobalHotkey {
        var modifiers: GlobalHotkey.Modifiers = []
        let flags = shortcut.modifiers
        if flags.contains(.command) { modifiers.insert(.command) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.control) { modifiers.insert(.control) }
        if flags.contains(.shift) { modifiers.insert(.shift) }
        return GlobalHotkey(keyCode: UInt32(max(0, shortcut.carbonKeyCode)), modifiers: modifiers)
    }

    /// Notch global hotkeys are active only while the notch runs and no shortcut is being recorded.
    private func applyShortcutEnablement() {
        guard shortcutsRegistered else { return }
        if isRunning && !isShortcutRecordingSuspended {
            KeyboardShortcuts.enable(Self.managedShortcutNames)
        } else {
            KeyboardShortcuts.disable(Self.managedShortcutNames)
        }
    }

    private func registerKeyboardShortcutsIfNeeded() {
        guard !shortcutsRegistered else { return }
        shortcutsRegistered = true

        KeyboardShortcuts.onKeyDown(for: .toggleSneakPeek) { [weak self] in
            guard let self, self.isRunning else { return }
            if Defaults[.sneakPeekStyles] == .inline {
                let newStatus = !self.coordinator.expandingView.show
                self.coordinator.toggleExpandingView(status: newStatus, type: .music)
            } else {
                self.coordinator.toggleSneakPeek(
                    status: !self.coordinator.sneakPeek.show,
                    type: .music,
                    duration: 3.0
                )
            }
        }

        KeyboardShortcuts.onKeyDown(for: .toggleNotchOpen) { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isRunning else { return }

                let viewModel = self.activeViewModelForCursor()

                self.closeNotchTask?.cancel()
                self.closeNotchTask = nil

                switch viewModel.notchState {
                case .closed:
                    viewModel.open()

                    let task = Task { [weak self, weak viewModel] in
                        do {
                            try await Task.sleep(for: .seconds(3))
                            await MainActor.run {
                                guard let viewModel else { return }
                                let shouldPrevent = viewModel.isBatteryPopoverActive
                                    || viewModel.isUpdatePopoverActive
                                    || viewModel.isDieuthynoPopoverActive
                                    || viewModel.isOmniaPopoverActive
                                    || viewModel.isSearchFieldActive
                                    || SharingStateManager.shared.preventNotchClose
                                    || OmniaManager.shared.isComposing
                                    || ProtonPassManager.shared.isKeepingNotchOpen
                                    || MaccyManager.shared.notchState.isKeepingNotchOpen
                                    || CalendarManager.shared.isKeepingNotchOpen
                                    || self?.coordinator.currentView == .protonPass
                                    || self?.coordinator.currentView == .clipboard
                                    || self?.coordinator.currentView == .calendar
                                if !shouldPrevent {
                                    viewModel.close()
                                }
                            }
                        } catch { }
                    }
                    self.closeNotchTask = task
                case .open:
                    ProtonPassManager.shared.cancelKeepOpen()
                    OmniaManager.shared.endComposing()
                    CalendarManager.shared.endEditing()
                    viewModel.close()
                }
            }
        }

        KeyboardShortcuts.onKeyDown(for: .openCalendar) { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isRunning, Defaults[.showCalendar] else { return }

                let viewModel = self.activeViewModelForCursor()
                self.closeNotchTask?.cancel()
                self.closeNotchTask = nil

                if viewModel.notchState == .open && self.coordinator.currentView == .calendar {
                    CalendarManager.shared.endEditing()
                    viewModel.close()
                } else {
                    self.coordinator.currentView = .calendar
                    CalendarManager.shared.handleTabOpened()
                    viewModel.open()
                    self.setNotchWindowsAllowKeyInput(true, makeKey: false, resignKey: false)
                }
            }
        }

        KeyboardShortcuts.onKeyDown(for: .openOmniaNotch) { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isRunning, Defaults[.enableOmnia] else { return }

                let viewModel = self.activeViewModelForCursor()
                self.closeNotchTask?.cancel()
                self.closeNotchTask = nil

                if viewModel.notchState == .open && self.coordinator.currentView == .omnia {
                    OmniaManager.shared.endComposing()
                    viewModel.close()
                } else {
                    self.coordinator.currentView = .omnia
                    viewModel.open()
                    self.setNotchWindowsAllowKeyInput(true, makeKey: false, resignKey: false)
                }
            }
        }

        KeyboardShortcuts.onKeyDown(for: .clipboardHistoryPanel) { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isRunning, Defaults[.enableMaccyClipboard] else { return }

                let viewModel = self.activeViewModelForCursor()
                self.closeNotchTask?.cancel()
                self.closeNotchTask = nil

                if viewModel.notchState == .open && self.coordinator.currentView == .clipboard {
                    viewModel.close()
                } else {
                    self.coordinator.currentView = .clipboard
                    viewModel.open()
                    self.setNotchWindowsAllowKeyInput(true, makeKey: true, resignKey: false)
                    NotificationCenter.default.post(name: .maccyFocusSearch, object: nil)
                }
            }
        }

        KeyboardShortcuts.onKeyDown(for: .openProtonPass) { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isRunning, Defaults[.enableProtonPass] else { return }

                let viewModel = self.activeViewModelForCursor()
                self.closeNotchTask?.cancel()
                self.closeNotchTask = nil

                if viewModel.notchState == .open && self.coordinator.currentView == .protonPass {
                    ProtonPassManager.shared.cancelKeepOpen()
                    viewModel.close()
                } else {
                    let frontApp = NSWorkspace.shared.frontmostApplication
                    let appName = frontApp?.bundleIdentifier == Bundle.main.bundleIdentifier
                        ? nil
                        : frontApp?.localizedName
                    ProtonPassManager.shared.captureFrontmostApp(appName)
                    self.coordinator.currentView = .protonPass
                    viewModel.open()
                    self.setNotchWindowsAllowKeyInput(true, makeKey: true, resignKey: false)
                    NotificationCenter.default.post(name: .protonPassFocusSearch, object: nil)
                }
            }
        }

        KeyboardShortcuts.onKeyDown(for: .openAIUsage) { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isRunning, Defaults[.enableAIUsage] else { return }

                let viewModel = self.activeViewModelForCursor()
                self.closeNotchTask?.cancel()
                self.closeNotchTask = nil

                if viewModel.notchState == .open && self.coordinator.currentView == .aiUsage {
                    viewModel.close()
                } else {
                    self.coordinator.currentView = .aiUsage
                    AIUsageManager.shared.refreshIfStale(tabOpening: true)
                    viewModel.open()
                }
            }
        }
    }

    private func activeViewModelForCursor() -> BoringViewModel {
        let mouseLocation = NSEvent.mouseLocation
        if Defaults[.showOnAllDisplays] {
            for screen in NSScreen.screens {
                if screen.frame.contains(mouseLocation),
                   let uuid = screen.displayUUID,
                   let screenViewModel = viewModels[uuid] {
                    return screenViewModel
                }
            }
        }
        return vm
    }

    // MARK: - Screen Lock & SkyLight

    func onScreenLocked(_ notification: Notification) {
        isScreenLocked = true
        ProtonPassManager.shared.handleScreenLocked()
        guard isRunning else { return }
        if !Defaults[.showOnLockScreen] {
            cleanupWindows()
        } else {
            enableSkyLightOnAllWindows()
        }
    }

    func onScreenUnlocked(_ notification: Notification) {
        isScreenLocked = false
        guard isRunning else { return }
        if !Defaults[.showOnLockScreen] {
            adjustWindowPosition(changeAlpha: true)
        } else {
            disableSkyLightOnAllWindows()
        }
    }

    private func enableSkyLightOnAllWindows() {
        if Defaults[.showOnAllDisplays] {
            windows.values.forEach { window in
                if let skyWindow = window as? BoringNotchSkyLightWindow {
                    skyWindow.enableSkyLight()
                }
            }
        } else if let skyWindow = window as? BoringNotchSkyLightWindow {
            skyWindow.enableSkyLight()
        }
    }

    private func disableSkyLightOnAllWindows() {
        Task {
            try? await Task.sleep(for: .milliseconds(150))
            await MainActor.run {
                if Defaults[.showOnAllDisplays] {
                    self.windows.values.forEach { window in
                        if let skyWindow = window as? BoringNotchSkyLightWindow {
                            skyWindow.disableSkyLight()
                        }
                    }
                } else if let skyWindow = self.window as? BoringNotchSkyLightWindow {
                    skyWindow.disableSkyLight()
                }
            }
        }
    }

    // MARK: - Window & Drag Detector Management

    private func removeWindowObserver(for window: NSWindow) {
        if let obs = windowScreenDidChangeObservers.removeValue(forKey: ObjectIdentifier(window)) {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    private func cleanupAllWindows() {
        windows.values.forEach { window in
            removeWindowObserver(for: window)
            window.close()
            NotchSpaceManager.shared.notchSpace.windows.remove(window)
        }
        windows.removeAll()
        viewModels.removeAll()

        if let window = window {
            removeWindowObserver(for: window)
            window.close()
            NotchSpaceManager.shared.notchSpace.windows.remove(window)
            self.window = nil
        }
    }

    private func cleanupWindows(shouldInvert: Bool = false) {
        let shouldCleanupMulti = shouldInvert ? !Defaults[.showOnAllDisplays] : Defaults[.showOnAllDisplays]

        if shouldCleanupMulti {
            windows.values.forEach { window in
                removeWindowObserver(for: window)
                window.close()
                NotchSpaceManager.shared.notchSpace.windows.remove(window)
            }
            windows.removeAll()
            viewModels.removeAll()
        } else if let window = window {
            removeWindowObserver(for: window)
            window.close()
            NotchSpaceManager.shared.notchSpace.windows.remove(window)
            self.window = nil
        }
    }

    private func cleanupDragDetectors() {
        dragDetectors.values.forEach { $0.stopMonitoring() }
        dragDetectors.removeAll()
    }

    private func setupDragDetectors() {
        cleanupDragDetectors()

        guard isRunning, Defaults[.expandedDragDetection] else { return }

        if Defaults[.showOnAllDisplays] {
            for screen in NSScreen.screens {
                setupDragDetectorForScreen(screen)
            }
        } else {
            let preferredScreen: NSScreen? = window?.screen
                ?? NSScreen.screen(withUUID: coordinator.selectedScreenUUID)
                ?? NSScreen.main

            if let screen = preferredScreen {
                setupDragDetectorForScreen(screen)
            }
        }
    }

    private func setupDragDetectorForScreen(_ screen: NSScreen) {
        guard let uuid = screen.displayUUID else { return }

        let screenFrame = screen.frame
        let notchHeight = openNotchSize.height
        let notchWidth = openNotchSize.width

        let notchRegion = CGRect(
            x: screenFrame.midX - notchWidth / 2,
            y: screenFrame.maxY - notchHeight,
            width: notchWidth,
            height: notchHeight
        )

        let detector = DragDetector(notchRegion: notchRegion)
        detector.onDragEntersNotchRegion = { [weak self] in
            Task { @MainActor in
                self?.handleDragEntersNotchRegion(onScreen: screen)
            }
        }

        dragDetectors[uuid] = detector
        detector.startMonitoring()
    }

    private func handleDragEntersNotchRegion(onScreen screen: NSScreen) {
        guard isRunning, let uuid = screen.displayUUID else { return }

        if Defaults[.showOnAllDisplays], let viewModel = viewModels[uuid] {
            viewModel.open()
            coordinator.currentView = .shelf
        } else if !Defaults[.showOnAllDisplays], let windowScreen = window?.screen, screen == windowScreen {
            vm.open()
            coordinator.currentView = .shelf
        }
    }

    private func createBoringNotchWindow(for screen: NSScreen, with viewModel: BoringViewModel) -> NSWindow {
        let rect = NSRect(x: 0, y: 0, width: windowSize.width, height: windowSize.height)
        let styleMask: NSWindow.StyleMask = [.borderless, .nonactivatingPanel, .utilityWindow, .hudWindow]

        let window = BoringNotchSkyLightWindow(contentRect: rect, styleMask: styleMask, backing: .buffered, defer: false)

        if isScreenLocked {
            window.enableSkyLight()
        } else {
            window.disableSkyLight()
        }

        window.contentView = NSHostingView(
            rootView: ContentView()
                .environmentObject(viewModel)
        )

        window.orderFrontRegardless()
        NotchSpaceManager.shared.notchSpace.windows.insert(window)

        let observer = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeScreenNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.setupDragDetectors()
            }
        }
        windowScreenDidChangeObservers[ObjectIdentifier(window)] = observer
        return window
    }

    private func positionWindow(_ window: NSWindow, on screen: NSScreen, changeAlpha: Bool = false) {
        if changeAlpha {
            window.alphaValue = 0
        }

        let screenFrame = screen.frame
        window.setFrameOrigin(
            NSPoint(
                x: screenFrame.origin.x + (screenFrame.width / 2) - window.frame.width / 2,
                y: screenFrame.origin.y + screenFrame.height - window.frame.height
            )
        )
        window.alphaValue = 1
    }

    func screenConfigurationDidChange() {
        guard isRunning else { return }
        let currentScreens = NSScreen.screens

        let screensChanged =
            currentScreens.count != previousScreens?.count
            || Set(currentScreens.compactMap { $0.displayUUID })
                != Set(previousScreens?.compactMap { $0.displayUUID } ?? [])
            || Set(currentScreens.map { $0.frame }) != Set(previousScreens?.map { $0.frame } ?? [])

        previousScreens = currentScreens

        if screensChanged {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isRunning else { return }
                self.cleanupWindows()
                self.adjustWindowPosition()
                self.setupDragDetectors()
            }
        }
    }

    func adjustWindowPosition(changeAlpha: Bool = false) {
        guard isRunning else { return }
        // A screen change while locked must not bring the notch back over the lock screen.
        guard !isScreenLocked || Defaults[.showOnLockScreen] else { return }

        if Defaults[.showOnAllDisplays] {
            let currentScreenUUIDs = Set(NSScreen.screens.compactMap { $0.displayUUID })

            for uuid in windows.keys where !currentScreenUUIDs.contains(uuid) {
                if let window = windows[uuid] {
                    removeWindowObserver(for: window)
                    window.close()
                    NotchSpaceManager.shared.notchSpace.windows.remove(window)
                    windows.removeValue(forKey: uuid)
                    viewModels.removeValue(forKey: uuid)
                }
            }

            for screen in NSScreen.screens {
                guard let uuid = screen.displayUUID else { continue }

                if windows[uuid] == nil {
                    let viewModel = BoringViewModel(screenUUID: uuid)
                    let window = createBoringNotchWindow(for: screen, with: viewModel)

                    windows[uuid] = window
                    viewModels[uuid] = viewModel
                }

                if let window = windows[uuid], let viewModel = viewModels[uuid] {
                    positionWindow(window, on: screen, changeAlpha: changeAlpha)

                    if viewModel.notchState == .closed {
                        viewModel.close()
                    }
                }
            }
        } else {
            let selectedScreen: NSScreen

            if let preferredScreen = NSScreen.screen(withUUID: coordinator.preferredScreenUUID ?? "") {
                coordinator.selectedScreenUUID = coordinator.preferredScreenUUID ?? ""
                selectedScreen = preferredScreen
            } else if Defaults[.automaticallySwitchDisplay],
                      let mainScreen = NSScreen.main,
                      let mainUUID = mainScreen.displayUUID {
                coordinator.selectedScreenUUID = mainUUID
                selectedScreen = mainScreen
            } else {
                if let window = window {
                    window.alphaValue = 0
                }
                return
            }

            vm.screenUUID = selectedScreen.displayUUID
            vm.notchSize = getClosedNotchSize(screenUUID: selectedScreen.displayUUID)

            if window == nil {
                window = createBoringNotchWindow(for: selectedScreen, with: vm)
            }

            if let window = window {
                positionWindow(window, on: selectedScreen, changeAlpha: changeAlpha)

                if vm.notchState == .closed {
                    vm.close()
                }
            }
        }
    }

    private func setNotchWindowsAllowKeyInput(_ enabled: Bool, makeKey: Bool, resignKey: Bool) {
        let activeWindows: [NSWindow] = Defaults[.showOnAllDisplays]
            ? Array(windows.values)
            : (window.map { [$0] } ?? [])
        let activeVMs: [BoringViewModel] = Defaults[.showOnAllDisplays]
            ? Array(viewModels.values)
            : [vm]

        let keepReadyForInputTab = (coordinator.currentView == .omnia || coordinator.currentView == .calendar)
            && activeVMs.contains(where: { $0.notchState == .open })
        let effectiveAllowsKey = enabled || keepReadyForInputTab

        for win in activeWindows {
            if let skyWindow = win as? BoringNotchSkyLightWindow {
                skyWindow.allowsKeyInput = effectiveAllowsKey
            } else if let notchWindow = win as? BoringNotchWindow {
                notchWindow.allowsKeyInput = effectiveAllowsKey
            }
            if resignKey && win.isKeyWindow {
                win.resignKey()
            }
        }

        if enabled && makeKey {
            let mouseLocation = NSEvent.mouseLocation
            let target = activeWindows.first(where: { $0.screen?.frame.contains(mouseLocation) == true })
                ?? activeWindows.first
            target?.makeKey()
        }
    }

    private func showOnboardingWindow(step: OnboardingStep = .welcome) {
        if onboardingWindowController == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 400, height: 600),
                styleMask: [.titled, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            window.center()
            window.title = "Notch Onboarding"
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.contentView = NSHostingView(
                rootView: OnboardingView(
                    step: step,
                    onFinish: { [weak self] in
                        window.orderOut(nil)
                        window.close()
                        self?.onboardingWindowController = nil
                        NSApp.deactivate()
                    },
                    onOpenSettings: { [weak self] in
                        window.close()
                        self?.onboardingWindowController = nil
                        SettingsWindowController.shared.showWindow(tab: .general)
                    }
                )
            )
            window.isRestorable = false
            window.identifier = NSUserInterfaceItemIdentifier("DieuthynoNotchOnboardingWindow")

            onboardingWindowController = NSWindowController(window: window)
        }

        NSApp.activate(ignoringOtherApps: true)
        onboardingWindowController?.window?.makeKeyAndOrderFront(nil)
        onboardingWindowController?.window?.orderFrontRegardless()
    }
}

extension Notification.Name {
    static let selectedScreenChanged = Notification.Name("SelectedScreenChanged")
    static let notchHeightChanged = Notification.Name("NotchHeightChanged")
    static let automaticallySwitchDisplayChanged = Notification.Name("AutomaticallySwitchDisplayChanged")
    static let showOnAllDisplaysChanged = Notification.Name("ShowOnAllDisplaysChanged")
    static let expandedDragDetectionChanged = Notification.Name("ExpandedDragDetectionChanged")
}

extension CGRect: @retroactive Hashable {
    public func hash(into hasher: inout Hasher) {
        hasher.combine(origin.x)
        hasher.combine(origin.y)
        hasher.combine(size.width)
        hasher.combine(size.height)
    }

    public static func == (lhs: CGRect, rhs: CGRect) -> Bool {
        lhs.origin == rhs.origin && lhs.size == rhs.size
    }
}
