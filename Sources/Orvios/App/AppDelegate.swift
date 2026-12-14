import AppKit
import OrviosCore
import OrviosNotch

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate {
    private let preferences = AppPreferences()
    private let permissionManager = AccessibilityPermissionManager()
    private let launchAtLogin = LaunchAtLoginManager()
    private let updateManager = AppUpdateManager()
    private let registry = UtilityRegistry()

    private var boringNotchBridge: BoringNotchBridge?
    private var statusBarController: StatusBarController?
    private var settingsWindowController: SettingsWindowController?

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
        NotchController.shared.shutdown()
        statusBarController?.cleanup()
    }

    public func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            guard let deepLink = FotMobDeepLink.parse(url) else { continue }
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
        if let forceClick = registry.utilities.first(where: { $0 is ForceClickUtility }) as? ForceClickUtility {
            forceClick.onHotkeyToggled = { [weak bridge, weak forceClick] enabled in
                guard let bridge, let forceClick else { return }
                bridge.emitHUDEvent(
                    OrviosBridgePolicy.hudEventForUtilityToggle(
                        utilityID: forceClick.id,
                        name: forceClick.descriptor.name,
                        symbolName: forceClick.descriptor.symbolName,
                        isEnabled: enabled
                    )
                )
            }
        }

        if let mouseFix = registry.utilities.first(where: { $0 is MouseFixUtility }) as? MouseFixUtility {
            mouseFix.onHotkeyToggled = { [weak bridge, weak mouseFix] enabled in
                guard let bridge, let mouseFix else { return }
                bridge.emitHUDEvent(
                    OrviosBridgePolicy.hudEventForUtilityToggle(
                        utilityID: mouseFix.id,
                        name: mouseFix.descriptor.name,
                        symbolName: mouseFix.descriptor.symbolName,
                        isEnabled: enabled
                    )
                )
            }
        }

        if let battery = registry.utilities.first(where: { $0 is BatteryLimitUtility }) as? BatteryLimitUtility {
            battery.onHotkeyToggled = { [weak bridge, weak battery] enabled in
                guard let bridge, let battery else { return }
                bridge.emitHUDEvent(
                    OrviosBridgePolicy.hudEventForUtilityToggle(
                        utilityID: battery.id,
                        name: battery.descriptor.name,
                        symbolName: battery.descriptor.symbolName,
                        isEnabled: enabled
                    )
                )
            }
            battery.onTopUpChanged = { [weak bridge] isTopUpActive, limitPercent in
                bridge?.emitHUDEvent(
                    OrviosBridgePolicy.hudEventForTopUpChange(
                        isTopUpActive: isTopUpActive,
                        limitPercent: limitPercent
                    )
                )
            }
        }

        if let speedtest = registry.utilities.first(where: { $0 is SpeedtestUtility }) as? SpeedtestUtility {
            speedtest.onHotkeyTriggered = { [weak bridge] isRunning in
                bridge?.emitHUDEvent(
                    OrviosBridgePolicy.hudEventForSpeedtestState(isRunning: isRunning)
                )
            }
            speedtest.onTestCompleted = { [weak bridge] speedText, latencyMs in
                bridge?.emitHUDEvent(
                    OrviosBridgePolicy.hudEventForSpeedtestComplete(
                        speedText: speedText,
                        latencyMs: latencyMs
                    )
                )
            }
        }

        if let keepAwake = registry.utilities.first(where: { $0 is KeepAwakeUtility }) as? KeepAwakeUtility {
            keepAwake.onHotkeyToggled = { [weak bridge, weak keepAwake] enabled in
                guard let bridge, let keepAwake else { return }
                bridge.emitHUDEvent(
                    OrviosBridgePolicy.hudEventForUtilityToggle(
                        utilityID: keepAwake.id,
                        name: keepAwake.descriptor.name,
                        symbolName: keepAwake.menuBarSymbolName,
                        isEnabled: enabled
                    )
                )
            }
        }

        if let audio = registry.utilities.first(where: { $0 is AudioControlUtility }) as? AudioControlUtility {
            audio.onMicMuteToggled = { [weak bridge, weak audio] isMuted in
                guard let bridge, let audio else { return }
                bridge.emitHUDEvent(
                    OrviosBridgeHUDEvent(
                        utilityID: audio.id,
                        title: isMuted ? "Microphone Muted" : "Microphone Live",
                        subtitle: audio.activeInputDevice?.name ?? "Default Input",
                        symbolName: isMuted ? "mic.slash.fill" : "mic.fill",
                        accent: isMuted ? .orange : .green,
                        duration: 2.0
                    )
                )
            }
            audio.onBluetoothHijackBlocked = { [weak bridge, weak audio] reason in
                guard let bridge, let audio else { return }
                bridge.emitHUDEvent(
                    OrviosBridgeHUDEvent(
                        utilityID: audio.id,
                        title: "Bluetooth Mic Blocked",
                        subtitle: reason,
                        symbolName: "lock.shield.fill",
                        accent: .blue,
                        duration: 2.4
                    )
                )
            }
        }

        if let quickToggles = registry.utilities.first(where: { $0 is QuickSystemTogglesUtility }) as? QuickSystemTogglesUtility {
            quickToggles.onActionPerformed = { [weak bridge, weak quickToggles] title, subtitle, symbolName in
                guard let bridge, let quickToggles else { return }
                bridge.emitHUDEvent(
                    OrviosBridgeHUDEvent(
                        utilityID: quickToggles.id,
                        title: title,
                        subtitle: subtitle ?? "",
                        symbolName: symbolName,
                        accent: .blue,
                        duration: 1.8
                    )
                )
            }
        }

        if let screenCapture = registry.utilities.first(where: { $0 is ScreenCaptureToolsUtility }) as? ScreenCaptureToolsUtility {
            screenCapture.onClipboardCopied = { [weak bridge, weak screenCapture] title, subtitle, symbolName in
                guard let bridge, let screenCapture else { return }
                bridge.emitHUDEvent(
                    OrviosBridgeHUDEvent(
                        utilityID: screenCapture.id,
                        title: title,
                        subtitle: subtitle ?? "",
                        symbolName: symbolName,
                        accent: .green,
                        duration: 1.8
                    )
                )
            }
        }

        if let menuBarHider = registry.utilities.first(where: { $0 is MenuBarHiderUtility }) as? MenuBarHiderUtility {
            menuBarHider.onStateToggled = { [weak bridge, weak menuBarHider] state in
                guard let bridge, let menuBarHider else { return }
                let title: String
                switch state {
                case .collapsed:
                    title = "Menu Bar Icons Hidden"
                case .expandedHidden:
                    title = "Hidden Icons Shown"
                case .expandedAll:
                    title = "All Menu Bar Icons Shown"
                }
                bridge.emitHUDEvent(
                    OrviosBridgeHUDEvent(
                        utilityID: menuBarHider.id,
                        title: title,
                        subtitle: menuBarHider.statusLine,
                        symbolName: menuBarHider.descriptor.symbolName,
                        accent: state.isExpanded ? .blue : .gray,
                        duration: 1.6
                    )
                )
            }
        }

        if let keyRemaps = registry.utilities.first(where: { $0 is KeyRemapsUtility }) as? KeyRemapsUtility {
            keyRemaps.onHotkeyToggled = { [weak bridge, weak keyRemaps] enabled in
                guard let bridge, let keyRemaps else { return }
                bridge.emitHUDEvent(
                    OrviosBridgePolicy.hudEventForUtilityToggle(
                        utilityID: keyRemaps.id,
                        name: keyRemaps.descriptor.name,
                        symbolName: keyRemaps.descriptor.symbolName,
                        isEnabled: enabled
                    )
                )
            }
        }

        if let fileShelf = registry.utilities.first(where: { $0 is FileShelfUtility }) as? FileShelfUtility {
            fileShelf.onShelfVisibilityChanged = { [weak bridge, weak fileShelf] isVisible in
                guard let bridge, let fileShelf else { return }
                bridge.emitHUDEvent(
                    OrviosBridgeHUDEvent(
                        utilityID: fileShelf.id,
                        title: isVisible ? "File Shelf Shown" : "File Shelf Hidden",
                        subtitle: fileShelf.statusLine,
                        symbolName: fileShelf.menuBarSymbolName,
                        accent: isVisible ? .blue : .gray,
                        duration: 1.5
                    )
                )
            }
        }

        if let keyboardLock = registry.utilities.first(where: { $0 is KeyboardLockUtility }) as? KeyboardLockUtility {
            keyboardLock.onLockStateChanged = { [weak bridge, weak keyboardLock] isLocked, detail in
                guard let bridge, let keyboardLock else { return }
                bridge.emitHUDEvent(
                    OrviosBridgeHUDEvent(
                        utilityID: keyboardLock.id,
                        title: isLocked ? "Keyboard Locked" : "Keyboard Unlocked",
                        subtitle: detail ?? keyboardLock.statusLine,
                        symbolName: isLocked ? "lock.fill" : "lock.open.fill",
                        accent: isLocked ? .orange : .green,
                        duration: 2.2
                    )
                )
            }
        }

        if let deskflow = registry.utilities.first(where: { $0 is DeskflowUtility }) as? DeskflowUtility {
            deskflow.onSharingToggled = { [weak bridge, weak deskflow] isActive, detail in
                guard let bridge, let deskflow else { return }
                bridge.emitHUDEvent(
                    OrviosBridgeHUDEvent(
                        utilityID: deskflow.id,
                        title: isActive ? "Deskflow Active" : "Deskflow Stopped",
                        subtitle: detail,
                        symbolName: deskflow.menuBarSymbolName,
                        accent: isActive ? .green : .gray,
                        duration: 1.8
                    )
                )
            }
        }

        if let tailscale = registry.utilities.first(where: { $0 is TailscaleUtility }) as? TailscaleUtility {
            tailscale.onConnectionToggled = { [weak bridge, weak tailscale] isConnected, detail in
                guard let bridge, let tailscale else { return }
                bridge.emitHUDEvent(
                    OrviosBridgeHUDEvent(
                        utilityID: tailscale.id,
                        title: isConnected ? "Tailscale Connected" : "Tailscale Disconnected",
                        subtitle: detail,
                        symbolName: tailscale.menuBarSymbolName,
                        accent: isConnected ? .green : .gray,
                        duration: 1.8
                    )
                )
            }
        }

        if let airDrop = registry.utilities.first(where: { $0 is AirDropUtility }) as? AirDropUtility {
            airDrop.onModeChanged = { [weak bridge, weak airDrop] mode, detail in
                guard let bridge, let airDrop else { return }
                let accent: OrviosBridgeHUDAccent
                switch mode {
                case .off:
                    accent = .gray
                case .contactsOnly:
                    accent = .green
                case .everyone:
                    accent = .blue
                }
                bridge.emitHUDEvent(
                    OrviosBridgeHUDEvent(
                        utilityID: airDrop.id,
                        title: "AirDrop · \(mode.shortLabel)",
                        subtitle: detail,
                        symbolName: mode.symbolName,
                        accent: accent,
                        duration: 2.0
                    )
                )
            }
        }

        if let bluetooth = registry.utilities.first(where: { $0 is BluetoothUtility }) as? BluetoothUtility {
            bluetooth.onPowerToggled = { [weak bridge, weak bluetooth] isPoweredOn, detail in
                guard let bridge, let bluetooth else { return }
                bridge.emitHUDEvent(
                    OrviosBridgeHUDEvent(
                        utilityID: bluetooth.id,
                        title: isPoweredOn ? "Bluetooth On" : "Bluetooth Off",
                        subtitle: detail,
                        symbolName: bluetooth.menuBarSymbolName,
                        accent: isPoweredOn ? .blue : .gray,
                        duration: 1.8
                    )
                )
            }
            bluetooth.onDeviceConnectionChanged = { [weak bridge, weak bluetooth] deviceName, isConnected in
                guard let bridge, let bluetooth else { return }
                bridge.emitHUDEvent(
                    OrviosBridgeHUDEvent(
                        utilityID: bluetooth.id,
                        title: deviceName,
                        subtitle: isConnected ? "Connected" : "Disconnected",
                        symbolName: bluetooth.descriptor.symbolName,
                        accent: isConnected ? .blue : .gray,
                        duration: 1.8
                    )
                )
            }
        }

        if let usbCable = registry.utilities.first(where: { $0 is USBCableUtility }) as? USBCableUtility {
            usbCable.onFaultDetected = { [weak bridge, weak usbCable] portName, detail in
                guard let bridge, let usbCable else { return }
                bridge.emitHUDEvent(
                    OrviosBridgeHUDEvent(
                        utilityID: usbCable.id,
                        title: "\(portName) Fault",
                        subtitle: detail,
                        symbolName: "exclamationmark.triangle.fill",
                        accent: .orange,
                        duration: 3.0
                    )
                )
            }
        }
    }

    private func syncMenuBarPinningStates() {
        if let telemetry = registry.utilities.first(where: { $0 is SystemTelemetryUtility }) as? SystemTelemetryUtility {
            telemetry.setMenuBarPinned(preferences.isUtilityEffectivelyPinned(telemetry.id))
        }
        if let fotMob = registry.utilities.first(where: { $0 is FotMobUtility }) as? FotMobUtility {
            fotMob.setMenuBarPinned(preferences.isUtilityEffectivelyPinned(fotMob.id))
        }
        if let tailscale = registry.utilities.first(where: { $0 is TailscaleUtility }) as? TailscaleUtility {
            tailscale.setMenuBarPinned(preferences.isUtilityEffectivelyPinned(tailscale.id))
        }
        if let airDrop = registry.utilities.first(where: { $0 is AirDropUtility }) as? AirDropUtility {
            airDrop.setMenuBarPinned(preferences.isUtilityEffectivelyPinned(airDrop.id))
        }
        if let bluetooth = registry.utilities.first(where: { $0 is BluetoothUtility }) as? BluetoothUtility {
            bluetooth.setMenuBarPinned(preferences.isUtilityEffectivelyPinned(bluetooth.id))
        }
        if let usbCable = registry.utilities.first(where: { $0 is USBCableUtility }) as? USBCableUtility {
            usbCable.setMenuBarPinned(preferences.isUtilityEffectivelyPinned(usbCable.id))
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
        systemTelemetry.setMenuBarPinned(preferences.isUtilityEffectivelyPinned(systemTelemetry.id))
        registry.register(systemTelemetry)

        let keyRemaps = KeyRemapsUtility(permissionManager: permissionManager)
        registry.register(keyRemaps)

        let fileShelf = FileShelfUtility()
        registry.register(fileShelf)

        let keyboardLock = KeyboardLockUtility(permissionManager: permissionManager)
        registry.register(keyboardLock)

        let fotMob = FotMobUtility()
        fotMob.setMenuBarPinned(preferences.isUtilityEffectivelyPinned(fotMob.id))
        registry.register(fotMob)

        let deskflow = DeskflowUtility()
        deskflow.onOpenMenuBarHiderSettings = { [weak self, weak menuBarHider] in
            self?.settingsWindowController?.show(utilityID: menuBarHider?.id ?? "menu-bar-hider")
        }
        registry.register(deskflow)

        let tailscale = TailscaleUtility()
        tailscale.setMenuBarPinned(preferences.isUtilityEffectivelyPinned(tailscale.id))
        registry.register(tailscale)

        let airDrop = AirDropUtility()
        airDrop.setMenuBarPinned(preferences.isUtilityEffectivelyPinned(airDrop.id))
        registry.register(airDrop)

        let bluetooth = BluetoothUtility()
        bluetooth.setMenuBarPinned(preferences.isUtilityEffectivelyPinned(bluetooth.id))
        registry.register(bluetooth)

        let usbCable = USBCableUtility()
        usbCable.setMenuBarPinned(preferences.isUtilityEffectivelyPinned(usbCable.id))
        registry.register(usbCable)
    }

    private func wireNotchHostActions() {
        let host = NotchHostActions.shared
        host.openSettings = { [weak self] tab in
            self?.settingsWindowController?.show(notchTab: tab ?? .general)
        }
        host.openOrviosUtilitySettings = { [weak self] utilityID in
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

    /// Installs a minimal responder-chain main menu so ⌘C/⌘V/⌘A/⌘W/⌘Q work in the Settings window
    /// even though orvios runs as a menu-bar accessory app.
    private func installMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "orvios")
        appMenu.addItem(
            withTitle: "Quit orvios",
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
