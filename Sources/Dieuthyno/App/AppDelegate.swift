import AppKit
import DieuthynoCore
import DieuthynoNotch
import SwiftUI

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate {
    private let preferences: AppPreferences
    private let permissionManager: AccessibilityPermissionManager
    private let launchAtLogin: LaunchAtLoginManager
    private let updateManager: AppUpdateManager
    private let registry: UtilityRegistry

    private var boringNotchBridge: BoringNotchBridge?
    private var statusBarController: StatusBarController?
    private var settingsWindowController: SettingsWindowController?
    /// Deep links delivered before launch finished (cold launch from the widget).
    private var pendingURLs: [URL] = []

    public override init() {
        LegacyOrviosMigration.migrateIfNeeded()
        self.preferences = AppPreferences()
        self.permissionManager = AccessibilityPermissionManager()
        self.launchAtLogin = LaunchAtLoginManager()
        self.updateManager = AppUpdateManager()
        self.registry = UtilityRegistry()
        super.init()
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        if terminateIfDuplicateInstanceRunning() {
            return
        }

        installMainMenu()
        NotchDefaultsMigration.migrateIfNeeded()
        registerUtilities()
        wireNotchHostActions()

        let bridge = BoringNotchBridge(
            registry: registry,
            updateManager: updateManager,
            onOpenUtilityBar: { [weak self] in
                self?.statusBarController?.showPanel(autoSelectAttentionUtility: false)
            },
            onOpenSettings: { [weak self] utilityID in
                self?.settingsWindowController?.show(utilityID: utilityID)
            }
        )
        boringNotchBridge = bridge

        wireBridgeHUDEvents(bridge)

        bridge.onBoringNotchPresenceChanged = { [weak self] running in
            self?.statusBarController?.isBoringNotchRunning = running
        }

        permissionManager.onTrustChanged = { [weak self] _ in
            self?.registry.refreshAllPermissions()
            self?.statusBarController?.updateStatusIcon()
            self?.boringNotchBridge?.publishState()
        }

        registry.onStateChanged = { [weak self] in
            self?.statusBarController?.updateStatusIcon()
            self?.syncIntegratedNotchPresence()
            self?.boringNotchBridge?.publishState()
        }

        registry.onUtilityUpdated = { [weak self] utilityID, metadataChanged in
            guard !metadataChanged else { return }
            if let utilityID {
                self?.statusBarController?.updatePinnedStatusItem(for: utilityID)
            }
            self?.boringNotchBridge?.publishState()
        }

        preferences.onChanged = { [weak self] in
            self?.statusBarController?.updateStatusIcon()
            self?.syncMenuBarPinningStates()
            self?.syncNotchHostState()
        }

        preferences.onAutoUpdatesChanged = { [weak self] enabled in
            self?.updateManager.setAutoCheckEnabled(enabled)
            self?.syncNotchHostState()
        }

        updateManager.onStateChanged = { [weak self] in
            self?.statusBarController?.updateStatusIcon()
            self?.syncNotchHostState()
            self?.boringNotchBridge?.publishState()
        }

        settingsWindowController = SettingsWindowController(
            registry: registry,
            preferences: preferences,
            launchAtLogin: launchAtLogin,
            updateManager: updateManager,
            boringNotchBridge: bridge,
            onQuit: { NSApp.terminate(nil) }
        )

        statusBarController = StatusBarController(
            registry: registry,
            preferences: preferences,
            launchAtLogin: launchAtLogin,
            updateManager: updateManager,
            onOpenSettings: { [weak self] utilityID in
                self?.settingsWindowController?.show(utilityID: utilityID)
            },
            onQuit: { NSApp.terminate(nil) }
        )
        statusBarController?.isBoringNotchRunning = bridge.isBoringNotchRunning

        registry.startAll()
        syncIntegratedNotchPresence()
        syncNotchHostState()
        updateManager.start(autoCheckEnabled: preferences.automaticallyCheckForUpdates)
        bridge.start()
        statusBarController?.updateStatusIcon()

        if !pendingURLs.isEmpty {
            let urls = pendingURLs
            pendingURLs = []
            DispatchQueue.main.async { [weak self] in
                self?.application(NSApp, open: urls)
            }
            return
        }

        // On first launch (or whenever an enabled utility needs permission), reveal the utility bar
        // so the user immediately sees the icon hub and one-click permission setup.
        if registry.needsAttention {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                self?.statusBarController?.showPanel(autoSelectAttentionUtility: true)
            }
        }
    }

    public func applicationWillTerminate(_ notification: Notification) {
        boringNotchBridge?.stop()
        updateManager.stop()
        permissionManager.stopPolling()
        registry.stopAll()
        ProtectionIndicatorHider.shared.stopWatchersForTermination()
        NotchController.shared.shutdown()
        statusBarController?.cleanup()
    }

    /// Opening dieuthyno while it's already running shows Settings. There is no Dock icon, so
    /// otherwise nothing would happen, with no way in when the menu bar icon is hidden.
    /// `hasVisibleWindows` is ignored because the notch and overlay panels can count as visible.
    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        settingsWindowController?.show()
        return false
    }

    public func application(_ application: NSApplication, open urls: [URL]) {
        guard statusBarController != nil else {
            pendingURLs.append(contentsOf: urls)
            return
        }
        for url in urls {
            guard let deepLink = FotMobDeepLink.parse(url) else {
                if FotMobDeepLink.isFotMobWebURL(url) {
                    NSWorkspace.shared.open(url)
                }
                continue
            }
            switch deepLink {
            case .settings:
                statusBarController?.dismissAllPopovers()
                settingsWindowController?.show(utilityID: "fotmob")
            case .open:
                statusBarController?.showUtility("fotmob")
            case .refresh:
                if let fotMob = registry.utility(withID: "fotmob") as? FotMobUtility {
                    fotMob.refreshNow()
                    fotMob.reloadNotificationCenterWidget()
                }
                statusBarController?.showUtility("fotmob")
            }
        }
    }

    private func wireBridgeHUDEvents(_ bridge: BoringNotchBridge) {
        for utility in registry.utilities {
            utility.onHUDEvent = { [weak bridge] event in
                bridge?.emitHUDEvent(event)
            }
        }
    }

    private func syncMenuBarPinningStates() {
        for utility in registry.utilities {
            utility.setMenuBarPinned(preferences.isUtilityEffectivelyPinned(utility.id))
        }
    }

    private func registerUtilities() {
        let notch = NotchUtility()
        registry.register(notch)

        let forceClick = ForceClickUtility(permissionManager: permissionManager)
        registry.register(forceClick)

        let mouseFix = MouseFixUtility(permissionManager: permissionManager)
        registry.register(mouseFix)

        let batteryLimit = BatteryLimitUtility()
        registry.register(batteryLimit)

        let speedtest = SpeedtestUtility()
        registry.register(speedtest)

        let quickNote = QuickNoteUtility()
        registry.register(quickNote)

        let maccy = MaccyUtility(permissionManager: permissionManager)
        registry.register(maccy)

        let keepAwake = KeepAwakeUtility()
        registry.register(keepAwake)

        let windowSnap = WindowSnapUtility(permissionManager: permissionManager)
        registry.register(windowSnap)

        let audioControl = AudioControlUtility()
        registry.register(audioControl)

        let displayControl = DisplayControlUtility(permissionManager: permissionManager)
        registry.register(displayControl)

        let quickSystemToggles = QuickSystemTogglesUtility(permissionManager: permissionManager)
        registry.register(quickSystemToggles)
        // Runs independently of the Quick System Toggles on/off switch: once turned on, the
        // Protection Override icon stays hidden until the user turns it back off.
        ProtectionIndicatorHider.shared.start()

        let windowSwitcher = WindowSwitcherUtility(permissionManager: permissionManager)
        registry.register(windowSwitcher)

        let screenCaptureTools = ScreenCaptureToolsUtility()
        registry.register(screenCaptureTools)

        let menuBarHider = MenuBarHiderUtility()
        menuBarHider.onOpenSettingsRequested = { [weak self, weak menuBarHider] in
            self?.settingsWindowController?.show(utilityID: menuBarHider?.id)
        }
        registry.register(menuBarHider)

        let systemTelemetry = SystemTelemetryUtility()
        registry.register(systemTelemetry)

        let keyRemaps = KeyRemapsUtility(permissionManager: permissionManager)
        registry.register(keyRemaps)

        let fileShelf = FileShelfUtility()
        registry.register(fileShelf)

        let keyboardLock = KeyboardLockUtility(permissionManager: permissionManager)
        registry.register(keyboardLock)

        let fotMob = FotMobUtility()
        registry.register(fotMob)

        let deskflow = DeskflowUtility()
        deskflow.onOpenMenuBarHiderSettings = { [weak self, weak menuBarHider] in
            self?.settingsWindowController?.show(utilityID: menuBarHider?.id ?? "menu-bar-hider")
        }
        registry.register(deskflow)

        let tailscale = TailscaleUtility()
        registry.register(tailscale)

        let airDrop = AirDropUtility()
        registry.register(airDrop)

        let bluetooth = BluetoothUtility()
        registry.register(bluetooth)

        let usbCable = USBCableUtility()
        registry.register(usbCable)

        syncMenuBarPinningStates()
    }

    private func wireNotchHostActions() {
        let host = NotchHostActions.shared
        host.openSettings = { [weak self] tab in
            self?.settingsWindowController?.show(notchTab: tab ?? .general)
        }
        host.openDieuthynoUtilitySettings = { [weak self] utilityID in
            self?.settingsWindowController?.show(utilityID: utilityID)
        }
        host.setMenuBarIconVisible = { [weak self] visible in
            self?.preferences.hideMenuBarIconWhenBoringNotchRunning = !visible
        }
        host.setLaunchAtLoginEnabled = { [weak self] enabled in
            self?.launchAtLogin.setEnabled(enabled)
            self?.syncNotchHostState()
        }
        host.setAutoCheckUpdatesEnabled = { [weak self] enabled in
            self?.preferences.automaticallyCheckForUpdates = enabled
        }
        host.checkForUpdates = { [weak self] in
            self?.updateManager.checkForUpdates(userInitiated: true)
        }
        host.downloadAndInstallUpdate = { [weak self] in
            self?.updateManager.downloadAndInstallUpdate()
        }
        host.cancelUpdate = { [weak self] in
            self?.updateManager.cancelUpdate()
        }
        host.openReleasePage = { [weak self] in
            self?.updateManager.openReleasePage()
        }
        host.makeShortcutRecorder = { shortcut, bindingID in
            AnyView(HotkeyRecorderControl(shortcut: shortcut, excludingBindingID: bindingID))
        }
    }

    private func syncIntegratedNotchPresence() {
        let active = (registry.utility(withID: "notch") as? NotchUtility)?.isEnabled ?? false
        boringNotchBridge?.setIntegratedNotchActive(active)
    }

    private func syncNotchHostState() {
        let host = NotchHostActions.shared
        let menuBarVisible = !preferences.hideMenuBarIconWhenBoringNotchRunning
        if host.menuBarIconVisible != menuBarVisible {
            host.menuBarIconVisible = menuBarVisible
        }
        if host.launchAtLoginEnabled != launchAtLogin.isEnabled {
            host.launchAtLoginEnabled = launchAtLogin.isEnabled
        }
        if host.autoCheckUpdatesEnabled != preferences.automaticallyCheckForUpdates {
            host.autoCheckUpdatesEnabled = preferences.automaticallyCheckForUpdates
        }

        let statusText: String
        switch updateManager.status {
        case .idle:
            statusText = updateManager.hasUpdate
                ? "Available: \(updateManager.latestRelease?.shortSha ?? "")"
                : "Not checked yet"
        case .checking:
            statusText = "Checking…"
        case .upToDate:
            statusText = "Up to date"
        case .updateAvailable:
            statusText = "Available: \(updateManager.latestRelease?.shortSha ?? "")"
        case .downloading(let progress):
            statusText = "Downloading \(Int((progress * 100).rounded()))%"
        case .installing:
            statusText = "Installing & relaunching…"
        case .failed(let message):
            statusText = message
        }

        let snapshot = NotchUpdateSnapshot(
            hasUpdate: updateManager.hasUpdate,
            isChecking: updateManager.isChecking,
            isDownloading: updateManager.isDownloading,
            isInstalling: updateManager.isInstalling,
            downloadProgress: updateManager.downloadProgress,
            shortSha: updateManager.latestRelease?.shortSha,
            title: updateManager.latestRelease?.title ?? "",
            noteLines: updateManager.latestRelease?.noteLines ?? [],
            formattedSize: updateManager.latestRelease?.formattedSize,
            installedBuildLabel: updateManager.installedBuildLabel,
            statusText: statusText,
            errorMessage: updateManager.errorMessage
        )
        if host.updateSnapshot != snapshot {
            host.updateSnapshot = snapshot
        }
    }

    /// Prevents duplicate menu bar icons and competing `CGEventTap`s when a second copy is launched.
    private func terminateIfDuplicateInstanceRunning() -> Bool {
        guard let bundleID = Bundle.main.bundleIdentifier, !bundleID.isEmpty else {
            return false
        }
        let currentPID = ProcessInfo.processInfo.processIdentifier
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { $0.processIdentifier != currentPID && !$0.isTerminated }
        guard !others.isEmpty else {
            return false
        }
        NSApp.terminate(nil)
        return true
    }

    @objc private func openSettingsFromMainMenu() {
        settingsWindowController?.show()
    }

    /// Installs a minimal responder-chain main menu so ⌘,/⌘C/⌘V/⌘A/⌘W/⌘Q work in the Settings window
    /// even though dieuthyno runs as a menu-bar accessory app.
    private func installMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "dieuthyno")
        let settingsItem = NSMenuItem(
            title: "Settings…",
            action: #selector(openSettingsFromMainMenu),
            keyEquivalent: ","
        )
        settingsItem.target = self
        appMenu.addItem(settingsItem)
        appMenu.addItem(.separator())
        appMenu.addItem(
            withTitle: "Quit dieuthyno",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redoItem = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redoItem)
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        NSApp.mainMenu = mainMenu
    }
}
