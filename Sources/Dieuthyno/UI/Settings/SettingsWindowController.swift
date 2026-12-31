import AppKit
import DieuthynoNotch
import SwiftUI

@MainActor
public final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let registry: UtilityRegistry
    private let preferences: AppPreferences
    private let launchAtLogin: LaunchAtLoginManager
    private let updateManager: AppUpdateManager
    private let boringNotchBridge: BoringNotchBridge
    private let onQuit: () -> Void
    private let navigation = SettingsNavigationState()

    private var window: NSWindow?

    public init(
        registry: UtilityRegistry,
        preferences: AppPreferences,
        launchAtLogin: LaunchAtLoginManager,
        updateManager: AppUpdateManager,
        boringNotchBridge: BoringNotchBridge,
        onQuit: @escaping () -> Void
    ) {
        self.registry = registry
        self.preferences = preferences
        self.launchAtLogin = launchAtLogin
        self.updateManager = updateManager
        self.boringNotchBridge = boringNotchBridge
        self.onQuit = onQuit
        super.init()
    }

    public func show(utilityID: String? = nil) {
        if let utilityID {
            navigation.show(utilityID == "notch" ? .notch(.general) : .utility(utilityID))
        } else if window == nil {
            // An open window keeps its page, so ⌘, or reopening the app doesn't lose the user's place.
            navigation.show(.general)
        }
        presentWindow()
    }

    public func show(notchTab: NotchSettingsTab) {
        navigation.show(.notch(notchTab))
        presentWindow()
    }

    private func presentWindow() {

        if window == nil {
            let rootView = SettingsView(
                navigation: navigation,
                registry: registry,
                preferences: preferences,
                launchAtLogin: launchAtLogin,
                updateManager: updateManager,
                boringNotchBridge: boringNotchBridge,
                onQuit: onQuit
            )
            let hosting = NSHostingController(rootView: rootView)
            let newWindow = NSWindow(contentViewController: hosting)
            newWindow.title = "dieuthyno Settings"
            newWindow.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            newWindow.toolbarStyle = .unified
            newWindow.setContentSize(NSSize(width: 740, height: 560))
            newWindow.minSize = NSSize(width: 640, height: 460)
            newWindow.isReleasedWhenClosed = false
            newWindow.center()
            newWindow.setFrameAutosaveName("DieuthynoSettingsWindow")
            newWindow.delegate = self
            window = newWindow
        }

        guard let window else { return }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    public func windowDidBecomeKey(_ notification: Notification) {
        registry.refreshAllPermissions()
        launchAtLogin.refresh()
    }

    public func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow, closing === window else { return }
        closing.delegate = nil
        closing.contentViewController = nil
        window = nil
    }
}
