import AppKit
import Foundation
import Observation
import DieuthynoCore
import SwiftUI

/// Surfaces Deskflow keyboard & mouse sharing inside dieuthyno with live role/layout readout,
/// one-click Start/Stop/Restart (GUI app or headless `deskflow-core`), pairing IP copy,
/// and optional global shortcut.
@MainActor
@Observable
public final class DeskflowUtility: DieuthynoUtility {
    private static let configStorageKey = "dieuthyno.utility.deskflow.configuration"

    public let descriptor = UtilityDescriptor(
        id: "deskflow",
        name: "Deskflow",
        shortName: "Deskflow",
        subtitle: "Keyboard & mouse sharing control and status",
        symbolName: "rectangle.connected.to.line.below"
    )

    public let requiresAccessibilityPermission = false

    @ObservationIgnored
    public var onStateChange: (() -> Void)?
    /// Emitted when sharing is started, stopped, restarted, or toggled so `AppDelegate` can
    /// forward the event to the `BoringNotchBridge` closed-notch HUD.
    @ObservationIgnored
    public var onHUDEvent: ((DieuthynoBridgeHUDEvent) -> Void)?
    /// Invoked when the user clicks "Configure Menu Bar Hider" in the popover or settings.
    @ObservationIgnored
    public var onOpenMenuBarHiderSettings: (() -> Void)?

    public var configuration: DeskflowConfiguration {
        didSet {
            guard configuration != oldValue else { return }
            persistConfiguration()
            if configuration.toggleShortcut != oldValue.toggleShortcut
                || configuration.isEnabled != oldValue.isEnabled {
                reconcileHotkey()
            }
            if !configuration.isEnabled && bridge.isManagedCoreRunning {
                bridge.terminateManagedCoreSynchronously()
                refreshStatus()
            }
            if configuration.isEnabled != oldValue.isEnabled
                || configuration.autoConnectEnabled != oldValue.autoConnectEnabled
                || configuration.trustedWiFiSSIDs != oldValue.trustedWiFiSSIDs
                || configuration.disconnectGracePeriodMinutes != oldValue.disconnectGracePeriodMinutes {
                reconcileAutoConnectMonitoring()
                evaluateAutoConnect()
            }
            onStateChange?()
        }
    }

    public private(set) var snapshot: DeskflowStatusSnapshot
    public private(set) var isBusy: Bool = false
    public private(set) var hotkeyRegistrationFailed: Bool = false
    public private(set) var lastActionMessage: String?
    public private(set) var copiedPairingFeedback: String?
    public private(set) var autoConnectStatus: DeskflowAutoConnectStatus = .disabled
    public private(set) var currentWiFiObservation: DeskflowWiFiObservation = .permissionRequired
    public private(set) var locationAuthorization: DeskflowLocationAuthorization = .notDetermined

    @ObservationIgnored
    private let configurationStore: CodableDefaultsStore<DeskflowConfiguration>
    @ObservationIgnored
    private let bridge: DeskflowBridge
    @ObservationIgnored
    private let hotkeyManager = GlobalHotkeyManager()
    @ObservationIgnored
    private let networkMonitor = DeskflowNetworkMonitor()
    @ObservationIgnored
    private var autoConnectStateMachine = DeskflowAutoConnectStateMachine()
    @ObservationIgnored
    private var isStarted: Bool = false
    @ObservationIgnored
    private var hasCompletedInitialSnapshot: Bool = false
    @ObservationIgnored
    private var pendingAutoConnectReevaluation: Bool = false

    @ObservationIgnored
    private var refreshTask: Task<Void, Never>?
    @ObservationIgnored
    private var actionTask: Task<Void, Never>?
    @ObservationIgnored
    private var copyFeedbackTask: Task<Void, Never>?
    @ObservationIgnored
    private nonisolated(unsafe) var autoQuitDeadlineTask: Task<Void, Never>?
    @ObservationIgnored
    private var scheduledQuitDeadline: Date?
    /// Brief post-wake grace window so `autoQuitDeadlineTask` never fires while Wi-Fi is still
    /// re-associating right after macOS wakes from sleep.
    @ObservationIgnored
    private var wakeGraceUntil: Date?
    @ObservationIgnored
    private nonisolated(unsafe) var workspaceCenter: NotificationCenter?
    @ObservationIgnored
    private nonisolated(unsafe) var workspaceObservers: [NSObjectProtocol] = []

    // MARK: - DieuthynoUtility State

    public var isEnabled: Bool {
        get { configuration.isEnabled }
        set { configuration.isEnabled = newValue }
    }

    public var isInstalled: Bool {
        snapshot.isInstalled
    }

    public var isSharingActive: Bool {
        snapshot.isSharingActive
    }

    public var effectiveRole: DeskflowRole {
        configuration.effectiveRole(detected: snapshot.settings.role)
    }

    public var effectiveServerAddress: String? {
        configuration.effectiveServerAddress(detected: snapshot.settings.serverAddress)
    }

    public var effectiveScreenName: String? {
        configuration.effectiveScreenName(
            detected: snapshot.settings.screenName,
            fallback: snapshot.networkInfo.hostName
        )
    }

    public var currentWiFiSSID: String? {
        currentWiFiObservation.ssid
    }

    public var isAutoConnectActive: Bool {
        configuration.isEnabled && configuration.autoConnectEnabled
    }

    public func autoConnectStatusSummary(at date: Date = Date()) -> String {
        DeskflowAutoConnectStateMachine.formatStatusSummary(status: autoConnectStatus, now: date)
    }

    public var healthState: UtilityHealthState {
        if !configuration.isEnabled {
            return .disabled
        }
        if !snapshot.isInstalled {
            return .error("Deskflow not installed")
        }
        return .active
    }

    public var menuBarSymbolName: String {
        "rectangle.connected.to.line.below"
    }

    public var menuBarTitle: String? {
        DeskflowConfigParser.formatMenuBarTitle(snapshot: snapshot, configuration: configuration)
    }

    public var statusLine: String {
        DeskflowConfigParser.formatStatusLine(snapshot: snapshot, configuration: configuration)
    }

    public var directActionLabel: String? {
        isEnabled ? (isSharingActive ? "Stop" : "Start") : nil
    }

    // MARK: - Lifecycle

    public init(defaults: UserDefaults = .standard) {
        let bridge = DeskflowBridge()
        let initialSnapshot = bridge.initialSnapshot()
        let configurationStore = CodableDefaultsStore<DeskflowConfiguration>(
            key: Self.configStorageKey,
            defaults: defaults,
            category: "Deskflow"
        )
        self.configurationStore = configurationStore
        self.bridge = bridge
        self.snapshot = initialSnapshot
        self.configuration = configurationStore.load(
            default: DeskflowConfiguration(isEnabled: initialSnapshot.isInstalled)
        )

        self.hotkeyManager.onHotKeyPressed = { [weak self] in
            self?.toggleSharing()
        }

        self.bridge.onManagedCoreExited = { [weak self] exitCode, stderrDetail in
            guard let self else { return }
            if exitCode != 0 {
                if let stderrDetail, !stderrDetail.isEmpty {
                    self.lastActionMessage = "deskflow-core exited (\(exitCode)): \(stderrDetail)"
                } else {
                    self.lastActionMessage = "deskflow-core exited with status \(exitCode)."
                }
            }
            self.refreshStatus()
        }

        self.networkMonitor.onObservationChanged = { [weak self] observation, authorization in
            guard let self else { return }
            self.currentWiFiObservation = observation
            self.locationAuthorization = authorization
            self.evaluateAutoConnect()
        }

        self.networkMonitor.onDidWake = { [weak self] in
            guard let self else { return }
            let graceDeadline = Date().addingTimeInterval(8)
            self.wakeGraceUntil = graceDeadline
            if let existing = self.scheduledQuitDeadline, existing < graceDeadline {
                self.reconcileAutoQuitDeadline(existing)
            }
        }
    }

    deinit {
        autoQuitDeadlineTask?.cancel()
        if let workspaceCenter {
            for observer in workspaceObservers {
                workspaceCenter.removeObserver(observer)
            }
        }
    }

    public func start() {
        guard !isStarted else { return }
        isStarted = true
        installWorkspaceObservers()
        reconcileHotkey()
        reconcileAutoConnectMonitoring()
        refreshStatus()
    }

    public func stop() {
        isStarted = false
        hasCompletedInitialSnapshot = false
        pendingAutoConnectReevaluation = false
        removeWorkspaceObservers()
        hotkeyManager.unregister()
        networkMonitor.stopMonitoring()
        cancelAutoQuitDeadline()

        refreshTask?.cancel()
        refreshTask = nil
        actionTask?.cancel()
        actionTask = nil
        copyFeedbackTask?.cancel()
        copyFeedbackTask = nil

        bridge.terminateManagedCoreSynchronously()
        isBusy = false
        autoConnectStatus = .disabled
        onStateChange?()
    }

    public func refreshPermissions() {
        refreshStatus()
        if configuration.autoConnectEnabled {
            networkMonitor.refreshNow()
        }
    }

    /// Refreshes installation, live app / `deskflow-core` process state, local settings, and
    /// LAN IP/hostname off the main thread without keeping any idle polling timer alive.
    public func refreshStatus() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            guard let self else { return }
            let latest = await self.bridge.refreshSnapshot()
            guard !Task.isCancelled else { return }
            let changed = latest != self.snapshot
            let wasInitial = !self.hasCompletedInitialSnapshot
            self.hasCompletedInitialSnapshot = true
            if changed {
                self.snapshot = latest
            }
            if wasInitial || changed {
                self.reconcileAutoConnectMonitoring()
                self.evaluateAutoConnect()
                self.onStateChange?()
            }
            self.refreshTask = nil
        }
    }

    // MARK: - Actions

    public func performDirectAction() {
        if !snapshot.isInstalled {
            openDownloadPage()
            return
        }
        toggleSharing()
    }

    public func startSharing() {
        guard !isBusy else { return }
        guard configuration.isEnabled else {
            lastActionMessage = "Enable Deskflow in dieuthyno first."
            return
        }
        guard snapshot.isInstalled else {
            lastActionMessage = "Deskflow is not installed."
            return
        }

        autoConnectStateMachine.recordManualStart(
            observation: currentWiFiObservation,
            config: configuration
        )
        cancelAutoQuitDeadline()

        runAction { utility in
            let started = await utility.performStart()
            let updated = await utility.bridge.refreshSnapshot()
            utility.snapshot = updated
            utility.evaluateAutoConnect(allowActions: false)
            if started {
                utility.emitSharingHUD(isActive: true, detail: utility.statusLine)
            }
        }
    }

    public func stopSharing() {
        guard !isBusy else { return }

        autoConnectStateMachine.recordManualStop(
            observation: currentWiFiObservation,
            config: configuration
        )
        cancelAutoQuitDeadline()

        runAction { utility in
            let wasRunning = utility.snapshot.isSharingActive
                || utility.bridge.isAppRunning
                || utility.bridge.isManagedCoreRunning
            await utility.performStop()
            let updated = await utility.bridge.refreshSnapshot()
            utility.snapshot = updated
            utility.evaluateAutoConnect(allowActions: false)
            if wasRunning && !updated.isSharingActive {
                utility.emitSharingHUD(isActive: false, detail: utility.statusLine)
            }
        }
    }

    public func restartSharing() {
        guard !isBusy else { return }
        guard configuration.isEnabled else {
            lastActionMessage = "Enable Deskflow in dieuthyno first."
            return
        }
        guard snapshot.isInstalled else {
            lastActionMessage = "Deskflow is not installed."
            return
        }

        autoConnectStateMachine.recordManualStart(
            observation: currentWiFiObservation,
            config: configuration
        )
        cancelAutoQuitDeadline()

        runAction { utility in
            await utility.performStop()
            let started = await utility.performStart()
            let updated = await utility.bridge.refreshSnapshot()
            utility.snapshot = updated
            utility.evaluateAutoConnect(allowActions: false)
            if started {
                utility.emitSharingHUD(isActive: true, detail: utility.statusLine)
            }
        }
    }

    public func toggleSharing() {
        guard !isBusy else { return }
        if isSharingActive {
            stopSharing()
        } else {
            startSharing()
        }
    }

    public func openDeskflow() {
        guard snapshot.isInstalled else {
            openDownloadPage()
            return
        }
        NotificationCenter.default.post(name: .dieuthynoRequestDismissPopover, object: nil)
        Task { [weak self] in
            guard let self else { return }
            let opened = await self.bridge.openDeskflowApp()
            if !opened {
                self.lastActionMessage = "Could not open Deskflow."
            }
            self.refreshStatus()
        }
    }

    public func openDownloadPage() {
        bridge.openReleasesPage()
    }

    public func copyPairingAddress() {
        let info = DeskflowBridge.currentNetworkInfo()
        if info != snapshot.networkInfo {
            snapshot.networkInfo = info
        }
        guard let target = info.preferredPairingTarget else {
            lastActionMessage = "No local IP address or hostname available."
            return
        }
        bridge.copyToPasteboard(target)
        showCopyFeedback("Copied \(target)")
    }

    public func copyHostName() {
        let info = DeskflowBridge.currentNetworkInfo()
        if info != snapshot.networkInfo {
            snapshot.networkInfo = info
        }
        let host = info.hostName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else {
            lastActionMessage = "Local hostname is unavailable."
            return
        }
        bridge.copyToPasteboard(host)
        showCopyFeedback("Copied \(host)")
    }

    public func openMenuBarHiderSettings() {
        onOpenMenuBarHiderSettings?()
    }

    public func setToggleShortcut(_ shortcut: GlobalHotkey?) {
        var updated = configuration
        updated.toggleShortcut = shortcut
        configuration = updated
    }

    public func addTrustedWiFiSSID(_ ssid: String) {
        var updated = configuration
        updated.addTrustedWiFiSSID(ssid)
        configuration = updated
    }

    public func removeTrustedWiFiSSID(_ ssid: String) {
        var updated = configuration
        updated.removeTrustedWiFiSSID(ssid)
        configuration = updated
    }

    public func addCurrentWiFiNetwork() {
        guard let ssid = currentWiFiSSID else { return }
        addTrustedWiFiSSID(ssid)
    }

    public func requestLocationPermissionForAutoConnect() {
        networkMonitor.requestLocationPermission()
    }

    public func openLocationSettings() {
        networkMonitor.openLocationSettings()
    }

    public func refreshNetworkState() {
        networkMonitor.refreshNow()
        locationAuthorization = networkMonitor.locationAuthorization
        currentWiFiObservation = networkMonitor.currentObservation
    }

    // MARK: - Views

    public func makePopoverView(openSettings: @escaping () -> Void) -> AnyView {
        AnyView(
            DeskflowPopoverView(utility: self, openSettings: openSettings)
        )
    }

    public func makeSettingsView() -> AnyView {
        AnyView(
            DeskflowSettingsView(utility: self)
        )
    }

    // MARK: - Private Execution Helpers

    private func runAction(_ work: @escaping @MainActor (DeskflowUtility) async -> Void) {
        actionTask?.cancel()
        isBusy = true
        lastActionMessage = nil
        onStateChange?()

        actionTask = Task { [weak self] in
            guard let self else { return }
            await work(self)
            guard !Task.isCancelled else { return }
            self.isBusy = false
            self.actionTask = nil
            self.onStateChange?()
            if self.pendingAutoConnectReevaluation {
                self.pendingAutoConnectReevaluation = false
                self.evaluateAutoConnect()
            }
        }
    }

    // MARK: - Auto-Connect Coordination

    private func reconcileAutoConnectMonitoring() {
        guard isStarted, configuration.isEnabled, configuration.autoConnectEnabled, snapshot.isInstalled else {
            networkMonitor.stopMonitoring()
            cancelAutoQuitDeadline()
            return
        }
        if !networkMonitor.isMonitoring {
            networkMonitor.startMonitoring()
        }
        locationAuthorization = networkMonitor.locationAuthorization
        currentWiFiObservation = networkMonitor.currentObservation
    }

    private func evaluateAutoConnect(allowActions: Bool = true) {
        if !configuration.isEnabled || !configuration.autoConnectEnabled {
            let evaluation = autoConnectStateMachine.evaluate(
                now: Date(),
                observation: currentWiFiObservation,
                isSharingActive: snapshot.isSharingActive,
                config: configuration
            )
            let statusChanged = evaluation.status != autoConnectStatus
            autoConnectStatus = evaluation.status
            cancelAutoQuitDeadline()
            if statusChanged {
                onStateChange?()
            }
            return
        }

        if allowActions {
            guard hasCompletedInitialSnapshot else { return }
            if isBusy {
                pendingAutoConnectReevaluation = true
                return
            }
        } else if pendingAutoConnectReevaluation {
            // A status-only pass would record the trigger and drop its action, so leave the
            // state machine for the re-evaluation that runs when this action finishes.
            return
        }

        let evaluation = autoConnectStateMachine.evaluate(
            now: Date(),
            observation: currentWiFiObservation,
            isSharingActive: snapshot.isSharingActive,
            config: configuration
        )

        let statusChanged = evaluation.status != autoConnectStatus
        autoConnectStatus = evaluation.status
        reconcileAutoQuitDeadline(evaluation.nextDeadline)

        if statusChanged {
            onStateChange?()
        }

        guard allowActions, snapshot.isInstalled else {
            return
        }

        switch evaluation.action {
        case .none:
            break
        case .startSharing(let reasonSSID):
            performAutoStart(reasonSSID: reasonSSID)
        case .stopSharing:
            performAutoStop()
        }
    }

    private func performAutoStart(reasonSSID: String) {
        runAction { utility in
            let started = await utility.performStart()
            let updated = await utility.bridge.refreshSnapshot()
            utility.snapshot = updated
            if !started || !updated.isSharingActive {
                utility.autoConnectStateMachine.recordAutoStartFailed(ssid: reasonSSID)
            }
            utility.evaluateAutoConnect(allowActions: false)
            if started && updated.isSharingActive {
                utility.emitSharingHUD(isActive: true, detail: "Connected on \(reasonSSID)")
            }
        }
    }

    private func performAutoStop() {
        runAction { utility in
            let wasRunning = utility.snapshot.isSharingActive
                || utility.bridge.isAppRunning
                || utility.bridge.isManagedCoreRunning
            await utility.performStop()
            let updated = await utility.bridge.refreshSnapshot()
            utility.snapshot = updated
            utility.evaluateAutoConnect(allowActions: false)
            if wasRunning && !updated.isSharingActive {
                utility.emitSharingHUD(isActive: false, detail: "Stopped (off trusted Wi-Fi)")
            }
        }
    }

    private func reconcileAutoQuitDeadline(_ deadline: Date?) {
        guard let deadline else {
            cancelAutoQuitDeadline()
            return
        }
        let effectiveFireDate: Date
        if let wakeGraceUntil, wakeGraceUntil > deadline {
            effectiveFireDate = wakeGraceUntil
        } else {
            effectiveFireDate = deadline
        }
        if scheduledQuitDeadline == effectiveFireDate, autoQuitDeadlineTask != nil {
            return
        }
        cancelAutoQuitDeadline()
        scheduledQuitDeadline = effectiveFireDate

        autoQuitDeadlineTask = Task { @MainActor [weak self] in
            let delay = max(0.25, effectiveFireDate.timeIntervalSinceNow)
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }

            // If macOS just woke while we were sleeping, wait for Wi-Fi re-association before probing.
            if let wakeGraceUntil = self.wakeGraceUntil {
                let extra = wakeGraceUntil.timeIntervalSinceNow
                if extra > 0.1 {
                    try? await Task.sleep(for: .seconds(extra))
                    guard !Task.isCancelled else { return }
                }
            }

            self.scheduledQuitDeadline = nil
            self.autoQuitDeadlineTask = nil

            // Re-probe Wi-Fi right at the deadline so a missed OS event can never cause a false quit.
            let freshObservation = await self.networkMonitor.probeCurrentObservation()
            guard !Task.isCancelled else { return }
            self.currentWiFiObservation = freshObservation
            self.locationAuthorization = self.networkMonitor.locationAuthorization
            self.evaluateAutoConnect()
        }
    }

    private func cancelAutoQuitDeadline() {
        autoQuitDeadlineTask?.cancel()
        autoQuitDeadlineTask = nil
        scheduledQuitDeadline = nil
    }

    private func performStart() async -> Bool {
        // Refresh settings just before starting so CLI flags reflect any recent Deskflow changes.
        let latest = await bridge.refreshSnapshot()
        snapshot = latest
        // The utility may have been disabled or stopped while the refresh was running.
        guard !Task.isCancelled, configuration.isEnabled else { return false }

        switch configuration.launchMode {
        case .app:
            let launched = await bridge.launchApp(activate: false)
            if !launched {
                lastActionMessage = "Could not launch Deskflow."
                return false
            }
            try? await Task.sleep(for: .milliseconds(300))
            return true

        case .headlessCore:
            guard let corePath = latest.coreBinaryPath else {
                lastActionMessage = "deskflow-core binary was not found inside Deskflow.app."
                return false
            }

            let planResult = DeskflowConfigParser.buildCoreArguments(
                settings: latest.settings,
                configuration: configuration,
                resolvedServerConfigPath: latest.detectedServerConfigPath,
                fallbackScreenName: latest.networkInfo.hostName
            )

            switch planResult {
            case .failure(let error):
                lastActionMessage = error.userMessage
                return false
            case .success(let plan):
                let result = bridge.startHeadlessCore(
                    binaryURL: URL(fileURLWithPath: corePath),
                    arguments: plan.arguments
                )
                switch result {
                case .success:
                    try? await Task.sleep(for: .milliseconds(250))
                    if !bridge.isManagedCoreRunning {
                        if lastActionMessage == nil {
                            if let stderrLine = bridge.lastCoreStderrLine, !stderrLine.isEmpty {
                                lastActionMessage = "deskflow-core exited immediately: \(stderrLine)"
                            } else {
                                lastActionMessage = "deskflow-core exited immediately. Check your Deskflow settings."
                            }
                        }
                        return false
                    }
                    return true
                case .failure(let error):
                    lastActionMessage = error.message
                    return false
                }
            }
        }
    }

    private func performStop() async {
        var failed = false
        if bridge.isAppRunning {
            let terminated = await bridge.terminateApp()
            if !terminated {
                failed = true
            }
        }
        _ = await bridge.stopHeadlessCore()
        if failed {
            lastActionMessage = "Deskflow did not quit in time."
        }
    }

    private func showCopyFeedback(_ text: String) {
        copiedPairingFeedback = text
        copyFeedbackTask?.cancel()
        copyFeedbackTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.2))
            guard !Task.isCancelled, let self else { return }
            self.copiedPairingFeedback = nil
            self.copyFeedbackTask = nil
        }
    }

    private func reconcileHotkey() {
        let shortcut = (isStarted && configuration.isEnabled) ? configuration.toggleShortcut : nil
        let succeeded = hotkeyManager.register(shortcut)
        hotkeyRegistrationFailed = !succeeded && shortcut != nil
    }

    /// Keeps installation/running state fresh via NSWorkspace notifications for `org.deskflow.deskflow`
    /// only — zero idle polling timers.
    private func installWorkspaceObservers() {
        guard workspaceObservers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        workspaceCenter = center

        let names: [Notification.Name] = [
            NSWorkspace.didLaunchApplicationNotification,
            NSWorkspace.didTerminateApplicationNotification
        ]

        workspaceObservers = names.map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                let application = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                guard application?.bundleIdentifier == DeskflowConfigParser.bundleIdentifier else { return }
                Task { @MainActor [weak self] in
                    self?.refreshStatus()
                }
            }
        }
    }

    private func removeWorkspaceObservers() {
        if let workspaceCenter {
            for observer in workspaceObservers {
                workspaceCenter.removeObserver(observer)
            }
        }
        workspaceObservers = []
        workspaceCenter = nil
    }

    // MARK: - Persistence

    private func persistConfiguration() {
        configurationStore.save(configuration)
    }

    private func emitSharingHUD(isActive: Bool, detail: String) {
        onHUDEvent?(
            DieuthynoBridgeHUDEvent(
                utilityID: id,
                title: isActive ? "Deskflow Active" : "Deskflow Stopped",
                subtitle: detail,
                symbolName: menuBarSymbolName,
                accent: isActive ? .green : .gray,
                duration: 1.8
            )
        )
    }
}

// MARK: - Shortcuts

public extension DeskflowUtility {
    var settingsShortcuts: [UtilityShortcut] {
        [
            UtilityShortcut(
                id: hotkeyManager.bindingID,
                title: "Toggle Sharing",
                shortcut: Binding(
                    get: { self.configuration.toggleShortcut },
                    set: { self.configuration.toggleShortcut = $0 }
                ),
                registrationFailed: hotkeyRegistrationFailed
            )
        ]
    }
}
