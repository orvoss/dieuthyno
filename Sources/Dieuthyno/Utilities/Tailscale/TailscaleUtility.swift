import AppKit
import Foundation
import Observation
import DieuthynoCore
import SwiftUI

/// Surfaces Tailscale VPN status, quick connect/disconnect, exit node switching, peer IP/DNS copy,
/// and Taildrop file transfers directly inside dieuthyno.
@MainActor
@Observable
public final class TailscaleUtility: DieuthynoUtility {
    private static let configStorageKey = "dieuthyno.utility.tailscale.configuration"

    public let descriptor = UtilityDescriptor(
        id: "tailscale",
        name: "Tailscale",
        shortName: "Tailscale",
        subtitle: "Mesh VPN status, exit nodes, and devices",
        symbolName: "circle.grid.3x3.fill"
    )

    public let requiresAccessibilityPermission = false

    @ObservationIgnored
    public var onStateChange: (() -> Void)?

    /// Emitted when Tailscale connects, disconnects, or switches exit nodes so `AppDelegate` can
    /// forward the event to the `BoringNotchBridge` closed-notch HUD.
    @ObservationIgnored
    public var onHUDEvent: ((DieuthynoBridgeHUDEvent) -> Void)?

    public var configuration: TailscaleConfiguration {
        didSet {
            guard configuration != oldValue else { return }
            persistConfiguration()
            handleConfigurationChange(from: oldValue, to: configuration)
        }
    }

    public private(set) var snapshot: TailscaleStatusSnapshot = .empty
    public private(set) var isBusy: Bool = false
    public private(set) var isRefreshing: Bool = false
    /// Describes the Taildrop upload in progress. Kept apart from `isBusy` so a long upload
    /// does not block connecting, disconnecting, or switching exit nodes.
    public private(set) var fileTransferDescription: String?
    public private(set) var hotkeyRegistrationFailed: Bool = false
    public private(set) var lastActionMessage: String?
    public private(set) var copiedFeedback: String?
    public private(set) var isPopoverVisible: Bool = false
    public private(set) var isMenuBarPinned: Bool = false

    @ObservationIgnored
    private let configurationStore: CodableDefaultsStore<TailscaleConfiguration>
    @ObservationIgnored
    private let bridge: TailscaleBridge
    @ObservationIgnored
    private let hotkeyManager = GlobalHotkeyManager()
    @ObservationIgnored
    private var isStarted: Bool = false
    @ObservationIgnored
    private var isSystemAsleep: Bool = false
    public private(set) var hasCompletedInitialRefresh: Bool = false
    @ObservationIgnored
    private var refreshTask: Task<Void, Never>?
    @ObservationIgnored
    private var actionTask: Task<Void, Never>?
    @ObservationIgnored
    private var fileTransferTask: Task<Void, Never>?
    @ObservationIgnored
    private var feedbackTask: Task<Void, Never>?
    @ObservationIgnored
    private var actionMessageTask: Task<Void, Never>?
    @ObservationIgnored
    private nonisolated(unsafe) var pollingTask: Task<Void, Never>?
    @ObservationIgnored
    private nonisolated(unsafe) var wakeRefreshTask: Task<Void, Never>?
    @ObservationIgnored
    private nonisolated(unsafe) var workspaceObservers: [NSObjectProtocol] = []

    // MARK: - DieuthynoUtility State

    public var isEnabled: Bool {
        get { configuration.isEnabled }
        set { configuration.isEnabled = newValue }
    }

    public var prefersDirectTileAction: Bool {
        configuration.isEnabled && configuration.openDirectActionTogglesConnection
    }

    public var isInstalled: Bool {
        snapshot.isInstalled
    }

    public var isConnected: Bool {
        snapshot.isConnected
    }

    public var healthState: UtilityHealthState {
        guard configuration.isEnabled else { return .disabled }
        if hotkeyRegistrationFailed {
            return .error("Shortcut unavailable")
        }
        if hasCompletedInitialRefresh && !snapshot.isInstalled {
            return .error("Tailscale not installed")
        }
        if snapshot.backendState == .needsLogin {
            return .needsPermission("Sign in required")
        }
        if snapshot.backendState == .needsMachineAuth {
            return .needsPermission("Approval required")
        }
        return .active
    }

    public var menuBarSymbolName: String {
        guard configuration.isEnabled else {
            return "circle.grid.3x3"
        }
        if snapshot.isConnected {
            return snapshot.activeExitNode != nil ? "globe.badge.chevron.backward" : "circle.grid.3x3.fill"
        }
        return "circle.grid.3x3"
    }

    public var menuBarTitle: String? {
        guard configuration.isEnabled else { return nil }
        return TailscaleStatusParser.formatMenuBarTitle(
            snapshot: snapshot,
            style: configuration.menuBarStyle
        )
    }

    public var statusLine: String {
        guard configuration.isEnabled else {
            return "Tailscale off"
        }
        if !hasCompletedInitialRefresh {
            return "Checking Tailscale…"
        }
        if !snapshot.isInstalled {
            return "Tailscale not installed"
        }
        if !snapshot.daemonReachable {
            return snapshot.lastError ?? "Tailscale not running"
        }
        switch snapshot.backendState {
        case .running:
            if let exitNode = snapshot.activeExitNode {
                return "Exit: \(exitNode.displayName) · \(snapshot.onlinePeerCount) online"
            }
            if let ip = snapshot.primaryIPv4 {
                let online = snapshot.onlinePeerCount
                let peerLabel = online == 1 ? "1 device" : "\(online) devices"
                return "\(ip) · \(peerLabel)"
            }
            return "Connected"
        case .stopped:
            return "Disconnected"
        case .needsLogin:
            return "Sign in required"
        case .needsMachineAuth:
            return "Machine approval required"
        case .starting:
            return "Connecting…"
        case .noState:
            return "Tailscale not running"
        case .inUseOtherUser:
            return "In use by another user"
        case .unknown:
            return snapshot.lastError ?? "Status unavailable"
        }
    }

    public var directActionLabel: String? {
        (isEnabled && isInstalled) ? (isConnected ? "Disconnect" : "Connect") : nil
    }

    // MARK: - Lifecycle

    public init(defaults: UserDefaults = .standard) {
        let configurationStore = CodableDefaultsStore<TailscaleConfiguration>(
            key: Self.configStorageKey,
            defaults: defaults,
            category: "Tailscale"
        )
        self.configurationStore = configurationStore
        self.bridge = TailscaleBridge()
        self.configuration = configurationStore.load(default: TailscaleConfiguration())
        hotkeyManager.onHotKeyPressed = { [weak self] in
            self?.toggleConnection()
        }
    }

    deinit {
        pollingTask?.cancel()
        wakeRefreshTask?.cancel()
        if !workspaceObservers.isEmpty {
            let center = NSWorkspace.shared.notificationCenter
            for observer in workspaceObservers {
                center.removeObserver(observer)
            }
        }
    }

    public func start() {
        guard !isStarted else { return }
        isStarted = true
        installWorkspaceObserversIfNeeded()
        reconcileHotkey()
        refreshStatus()
        reconcilePolling()
        onStateChange?()
    }

    public func stop() {
        isStarted = false
        stopPolling()
        refreshTask?.cancel()
        refreshTask = nil
        actionTask?.cancel()
        actionTask = nil
        cancelFileTransfer()
        feedbackTask?.cancel()
        feedbackTask = nil
        actionMessageTask?.cancel()
        actionMessageTask = nil
        hotkeyManager.unregister()
        removeWorkspaceObservers()
    }

    public func refreshPermissions() {
        refreshStatus()
    }

    public func performDirectAction() {
        NotificationCenter.default.post(name: .dieuthynoRequestDismissPopover, object: nil)
        toggleConnection()
    }

    public func makePopoverView(openSettings: @escaping () -> Void) -> AnyView {
        AnyView(
            TailscalePopoverView(utility: self, openSettings: openSettings)
        )
    }

    public func makeSettingsView() -> AnyView {
        AnyView(
            TailscaleSettingsView(utility: self)
        )
    }

    // MARK: - Low-Energy Visibility & Pinning Controls

    public func setPopoverVisible(_ visible: Bool) {
        guard visible != isPopoverVisible else { return }
        isPopoverVisible = visible
        if visible && configuration.isEnabled {
            refreshStatus()
        }
        reconcilePolling()
    }

    public func setMenuBarPinned(_ pinned: Bool) {
        guard pinned != isMenuBarPinned else { return }
        isMenuBarPinned = pinned
        if pinned && configuration.isEnabled {
            refreshStatus()
        }
        reconcilePolling()
    }

    // MARK: - Public Actions

    public func refreshStatus() {
        guard configuration.isEnabled else { return }
        refreshTask?.cancel()
        isRefreshing = true
        let customPath = configuration.customCLIPath

        refreshTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let nextSnapshot = await self.bridge.fetchStatus(customCLIPath: customPath)
            guard !Task.isCancelled else { return }
            let changed = (self.snapshot != nextSnapshot) || !self.hasCompletedInitialRefresh
            self.snapshot = nextSnapshot
            self.hasCompletedInitialRefresh = true
            self.isRefreshing = false
            self.refreshTask = nil
            if changed {
                self.onStateChange?()
            }
        }
    }

    public func toggleConnection() {
        guard configuration.isEnabled, !isBusy else { return }
        if snapshot.isConnected {
            disconnect()
        } else {
            connect()
        }
    }

    public func connect() {
        guard configuration.isEnabled, !isBusy else { return }
        isBusy = true
        lastActionMessage = nil
        let customPath = configuration.customCLIPath

        actionTask?.cancel()
        actionTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.isBusy = false
                self.actionTask = nil
                self.onStateChange?()
            }

            if !self.snapshot.daemonReachable && self.snapshot.appPath != nil {
                _ = self.bridge.launchTailscaleApp()
                try? await Task.sleep(for: .milliseconds(900))
            }

            let result = await self.bridge.connect(customCLIPath: customPath)
            let updated = await self.bridge.fetchStatus(customCLIPath: customPath)
            guard !Task.isCancelled else { return }
            self.snapshot = updated
            self.hasCompletedInitialRefresh = true

            switch result {
            case .success:
                let detail = updated.primaryIPv4 ?? updated.tailnetName ?? "Connected"
                self.showActionMessage("Connected to Tailscale")
                self.emitConnectionHUD(isConnected: true, detail: detail)
            case .failure(let error):
                self.showActionMessage(error.localizedDescription)
            }
        }
    }

    public func disconnect() {
        guard configuration.isEnabled, !isBusy else { return }
        isBusy = true
        lastActionMessage = nil
        let customPath = configuration.customCLIPath

        actionTask?.cancel()
        actionTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.isBusy = false
                self.actionTask = nil
                self.onStateChange?()
            }

            let result = await self.bridge.disconnect(customCLIPath: customPath)
            let updated = await self.bridge.fetchStatus(customCLIPath: customPath)
            guard !Task.isCancelled else { return }
            self.snapshot = updated
            self.hasCompletedInitialRefresh = true

            switch result {
            case .success:
                self.showActionMessage("Disconnected")
                self.emitConnectionHUD(isConnected: false, detail: "Disconnected")
            case .failure(let error):
                self.showActionMessage(error.localizedDescription)
            }
        }
    }

    public func selectExitNode(_ peer: TailscalePeer?) {
        guard configuration.isEnabled, !isBusy else { return }
        isBusy = true
        lastActionMessage = nil
        let customPath = configuration.customCLIPath
        let allowLAN = configuration.allowExitNodeLANAccess
        let target = peer?.cliTarget
        let targetName = peer?.displayName

        actionTask?.cancel()
        actionTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.isBusy = false
                self.actionTask = nil
                self.onStateChange?()
            }

            let result = await self.bridge.setExitNode(
                target: target,
                allowLANAccess: allowLAN,
                customCLIPath: customPath
            )
            let updated = await self.bridge.fetchStatus(customCLIPath: customPath)
            guard !Task.isCancelled else { return }
            self.snapshot = updated
            self.hasCompletedInitialRefresh = true

            switch result {
            case .success:
                if let targetName {
                    self.showActionMessage("Exit node set to \(targetName)")
                    self.emitConnectionHUD(isConnected: true, detail: "Exit node: \(targetName)")
                } else {
                    self.showActionMessage("Exit node disabled")
                    self.emitConnectionHUD(isConnected: true, detail: "Exit node off")
                }
            case .failure(let error):
                self.showActionMessage(error.localizedDescription)
            }
        }
    }

    public func sendFilesViaTaildrop(to peer: TailscalePeer) {
        guard configuration.isEnabled, snapshot.isConnected, fileTransferTask == nil else { return }
        let panel = NSOpenPanel()
        panel.title = "Send Files to \(peer.displayName) via Taildrop"
        panel.prompt = "Send"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true

        NotificationCenter.default.post(name: .dieuthynoRequestDismissPopover, object: nil)
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }

        let urls = panel.urls
        let customPath = configuration.customCLIPath
        let countText = urls.count == 1 ? "1 file" : "\(urls.count) files"
        fileTransferDescription = "Sending \(countText) to \(peer.displayName)…"
        onStateChange?()

        fileTransferTask = Task { @MainActor [weak self, bridge = self.bridge] in
            let result = await bridge.sendFilesViaTaildrop(
                fileURLs: urls,
                toPeer: peer.cliTarget,
                customCLIPath: customPath
            )
            // A cancelled transfer was already cleared by `cancelFileTransfer`.
            guard !Task.isCancelled, let self else { return }
            self.fileTransferDescription = nil
            self.fileTransferTask = nil
            defer { self.onStateChange?() }
            switch result {
            case .success:
                self.showActionMessage("Sent \(countText) to \(peer.displayName)")
                self.emitConnectionHUD(isConnected: true, detail: "Sent \(countText) to \(peer.displayName)")
            case .failure(let error):
                self.showActionMessage(error.localizedDescription)
            }
        }
    }

    public func cancelFileTransfer() {
        guard fileTransferTask != nil else { return }
        fileTransferTask?.cancel()
        fileTransferTask = nil
        fileTransferDescription = nil
        onStateChange?()
    }

    public func copyToClipboard(_ value: String, label: String) {
        guard !value.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(value, forType: .string)

        feedbackTask?.cancel()
        copiedFeedback = "Copied \(label)"
        feedbackTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1600))
            guard !Task.isCancelled, let self else { return }
            self.copiedFeedback = nil
            self.feedbackTask = nil
        }
    }

    public func setToggleShortcut(_ shortcut: GlobalHotkey?) {
        var updated = configuration
        updated.toggleShortcut = shortcut
        configuration = updated
    }

    public func launchTailscaleApp() {
        if bridge.launchTailscaleApp() {
            showActionMessage("Launching Tailscale…")
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(1400))
                self?.refreshStatus()
            }
        } else {
            openDownloadPage()
        }
    }

    public func openAdminConsole() {
        NSWorkspace.shared.open(TailscaleBridge.adminConsoleURL)
    }

    public func openDownloadPage() {
        NSWorkspace.shared.open(TailscaleBridge.downloadURL)
    }

    public func openAuthURL() {
        if let raw = snapshot.authURL, let url = URL(string: raw) {
            NSWorkspace.shared.open(url)
        } else {
            launchTailscaleApp()
        }
    }

    // MARK: - Private Helpers

    private var shouldPollInBackground: Bool {
        isStarted && configuration.isEnabled && !isSystemAsleep && (isPopoverVisible || isMenuBarPinned)
    }

    private func handleConfigurationChange(
        from oldValue: TailscaleConfiguration,
        to newValue: TailscaleConfiguration
    ) {
        if newValue.isEnabled != oldValue.isEnabled || newValue.toggleShortcut != oldValue.toggleShortcut {
            reconcileHotkey()
        }

        if !newValue.isEnabled {
            stopPolling()
            cancelFileTransfer()
            refreshTask?.cancel()
            refreshTask = nil
            onStateChange?()
            return
        }

        if newValue.customCLIPath != oldValue.customCLIPath || (!oldValue.isEnabled && newValue.isEnabled) {
            refreshStatus()
        }

        if newValue.pollIntervalSeconds != oldValue.pollIntervalSeconds
            || newValue.isEnabled != oldValue.isEnabled
        {
            // Restart the loop so it does not sleep out the old interval first.
            pollingTask?.cancel()
            pollingTask = nil
            reconcilePolling()
        }

        onStateChange?()
    }

    private func reconcileHotkey() {
        let shortcut = (isStarted && configuration.isEnabled) ? configuration.toggleShortcut : nil
        let succeeded = hotkeyManager.register(shortcut)
        hotkeyRegistrationFailed = !succeeded && shortcut != nil
    }

    private func reconcilePolling() {
        guard shouldPollInBackground else {
            stopPolling()
            return
        }
        guard pollingTask == nil else { return }

        pollingTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, self.shouldPollInBackground else { return }
                let interval = max(10, self.configuration.pollIntervalSeconds)
                do {
                    try await Task.sleep(for: .seconds(interval))
                } catch {
                    return
                }
                guard !Task.isCancelled, self.shouldPollInBackground else { return }
                if !self.isBusy && !self.isRefreshing {
                    self.refreshStatus()
                }
            }
        }
    }

    private func stopPolling() {
        pollingTask?.cancel()
        pollingTask = nil
        wakeRefreshTask?.cancel()
        wakeRefreshTask = nil
    }

    private func showActionMessage(_ message: String) {
        actionMessageTask?.cancel()
        lastActionMessage = message
        actionMessageTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, let self else { return }
            self.lastActionMessage = nil
            self.actionMessageTask = nil
        }
    }

    private func installWorkspaceObserversIfNeeded() {
        guard workspaceObservers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter

        let sleepObserver = center.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isSystemAsleep = true
                self.stopPolling()
            }
        }

        let wakeObserver = center.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isSystemAsleep = false
                guard self.isStarted, self.configuration.isEnabled else { return }
                self.wakeRefreshTask?.cancel()
                self.wakeRefreshTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(2.5))
                    guard !Task.isCancelled, let self, self.isStarted, self.configuration.isEnabled else {
                        return
                    }
                    self.wakeRefreshTask = nil
                    self.refreshStatus()
                    self.reconcilePolling()
                }
            }
        }

        workspaceObservers = [sleepObserver, wakeObserver]
    }

    private func removeWorkspaceObservers() {
        guard !workspaceObservers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers {
            center.removeObserver(observer)
        }
        workspaceObservers.removeAll()
    }

    private func persistConfiguration() {
        configurationStore.save(configuration)
    }

    private func emitConnectionHUD(isConnected: Bool, detail: String) {
        onHUDEvent?(
            DieuthynoBridgeHUDEvent(
                utilityID: id,
                title: isConnected ? "Tailscale Connected" : "Tailscale Disconnected",
                subtitle: detail,
                symbolName: menuBarSymbolName,
                accent: isConnected ? .green : .gray,
                duration: 1.8
            )
        )
    }
}

// MARK: - Shortcuts

public extension TailscaleUtility {
    var settingsShortcuts: [UtilityShortcut] {
        [
            UtilityShortcut(
                id: hotkeyManager.bindingID,
                title: "Toggle Tailscale Connection",
                shortcut: Binding(
                    get: { self.configuration.toggleShortcut },
                    set: { self.configuration.toggleShortcut = $0 }
                ),
                registrationFailed: hotkeyRegistrationFailed
            )
        ]
    }
}
