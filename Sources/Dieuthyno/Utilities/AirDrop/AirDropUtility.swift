import AppKit
import Foundation
import Observation
import DieuthynoCore
import SwiftUI

/// Controls macOS AirDrop discoverability (Off / Contacts Only / Everyone) with an automatic
/// privacy revert timer from Everyone and one-click file/clipboard/drag-and-drop AirDrop sharing.
@MainActor
@Observable
public final class AirDropUtility: DieuthynoUtility {
    private static let configStorageKey = "dieuthyno.utility.airdrop.configuration"

    public let descriptor = UtilityDescriptor(
        id: "airdrop",
        name: "AirDrop",
        shortName: "AirDrop",
        subtitle: "Discoverability mode and instant file sharing",
        symbolName: "antenna.radiowaves.left.and.right"
    )

    public let requiresAccessibilityPermission = false

    @ObservationIgnored
    public var onStateChange: (() -> Void)?

    /// Emitted when AirDrop discoverability changes or auto-reverts so `AppDelegate` can
    /// forward the event to the `BoringNotchBridge` closed-notch HUD.
    @ObservationIgnored
    public var onHUDEvent: ((DieuthynoBridgeHUDEvent) -> Void)?

    public var configuration: AirDropConfiguration {
        didSet {
            guard configuration != oldValue else { return }
            persistConfiguration()
            handleConfigurationChange(from: oldValue, to: configuration)
        }
    }

    public private(set) var snapshot: AirDropStatusSnapshot = .initial
    public private(set) var clipboardKind: AirDropClipboardKind = .empty
    public private(set) var isBusy: Bool = false
    public private(set) var hotkeyRegistrationFailed: Bool = false
    public private(set) var lastActionMessage: String?
    public private(set) var isPopoverVisible: Bool = false
    public private(set) var isMenuBarPinned: Bool = false
    /// Monotonically incremented only while a live countdown display needs UI updates.
    public private(set) var displayTick: Int = 0

    @ObservationIgnored
    private let configurationStore: CodableDefaultsStore<AirDropConfiguration>
    @ObservationIgnored
    private let bridge = AirDropBridge()
    @ObservationIgnored
    private let cycleHotkeyManager = GlobalHotkeyManager(property: "cycleHotkeyManager")
    @ObservationIgnored
    private let sendHotkeyManager = GlobalHotkeyManager(property: "sendHotkeyManager")
    @ObservationIgnored
    private var isStarted: Bool = false
    @ObservationIgnored
    private var modeUpdateTask: Task<Void, Never>?
    @ObservationIgnored
    private var modeUpdateGeneration: Int = 0
    @ObservationIgnored
    private var actionMessageTask: Task<Void, Never>?
    @ObservationIgnored
    private nonisolated(unsafe) var revertTimerTask: Task<Void, Never>?
    @ObservationIgnored
    private nonisolated(unsafe) var countdownDisplayTask: Task<Void, Never>?
    @ObservationIgnored
    private nonisolated(unsafe) var wakeRefreshTask: Task<Void, Never>?
    @ObservationIgnored
    private nonisolated(unsafe) var workspaceObservers: [NSObjectProtocol] = []
    @ObservationIgnored
    private nonisolated(unsafe) var distributedObservers: [NSObjectProtocol] = []

    // MARK: - DieuthynoUtility State

    public var isEnabled: Bool {
        get { configuration.isEnabled }
        set { configuration.isEnabled = newValue }
    }

    public var healthState: UtilityHealthState {
        guard configuration.isEnabled else { return .disabled }
        if hotkeyRegistrationFailed {
            return .error("Shortcut unavailable")
        }
        if snapshot.isRestrictedByPolicy {
            return .error("Disabled by policy")
        }
        return .active
    }

    public var menuBarSymbolName: String {
        guard configuration.isEnabled else {
            return "antenna.radiowaves.left.and.right.slash"
        }
        return snapshot.mode.menuBarSymbolName
    }

    public var menuBarTitle: String? {
        _ = displayTick
        return AirDropStateMachine.formatMenuBarTitle(
            snapshot: snapshot,
            configuration: configuration,
            now: Date()
        )
    }

    public var statusLine: String {
        _ = displayTick
        return AirDropStateMachine.formatStatusLine(
            snapshot: snapshot,
            configuration: configuration,
            now: Date()
        )
    }

    public var remainingAutoRevertSeconds: TimeInterval? {
        _ = displayTick
        guard snapshot.mode == .everyone else { return nil }
        return AirDropStateMachine.remainingSeconds(deadline: snapshot.everyoneRevertDeadline, now: Date())
    }

    public var directActionLabel: String? {
        guard isEnabled, !snapshot.isRestrictedByPolicy else { return nil }
        return snapshot.mode == .everyone ? "Revert" : "Send"
    }

    // MARK: - Lifecycle

    public init(defaults: UserDefaults = .standard) {
        let configurationStore = CodableDefaultsStore<AirDropConfiguration>(
            key: Self.configStorageKey,
            defaults: defaults,
            category: "AirDrop"
        )
        self.configurationStore = configurationStore
        self.configuration = configurationStore.load(default: AirDropConfiguration())

        cycleHotkeyManager.onHotKeyPressed = { [weak self] in
            self?.cycleDiscoverableMode(notifyHUD: true)
        }
        sendHotkeyManager.onHotKeyPressed = { [weak self] in
            self?.pickAndSendFiles()
        }
    }

    deinit {
        revertTimerTask?.cancel()
        countdownDisplayTask?.cancel()
        wakeRefreshTask?.cancel()
        if !workspaceObservers.isEmpty {
            let center = NSWorkspace.shared.notificationCenter
            for observer in workspaceObservers {
                center.removeObserver(observer)
            }
        }
        if !distributedObservers.isEmpty {
            let center = DistributedNotificationCenter.default()
            for observer in distributedObservers {
                center.removeObserver(observer)
            }
        }
    }

    public func start() {
        guard !isStarted else { return }
        isStarted = true
        installObserversIfNeeded()
        reconcileHotkeys()
        refreshStatus()
        onStateChange?()
    }

    public func stop() {
        isStarted = false
        cancelTimers()
        modeUpdateTask?.cancel()
        modeUpdateTask = nil
        actionMessageTask?.cancel()
        actionMessageTask = nil
        cycleHotkeyManager.unregister()
        sendHotkeyManager.unregister()
        removeObservers()
    }

    public func refreshPermissions() {
        refreshStatus()
    }

    public func performDirectAction() {
        guard configuration.isEnabled, !snapshot.isRestrictedByPolicy else { return }
        if snapshot.mode == .everyone {
            revertFromEveryoneNow()
        } else {
            pickAndSendFiles()
        }
    }

    public func makePopoverView(openSettings: @escaping () -> Void) -> AnyView {
        AnyView(
            AirDropPopoverView(utility: self, openSettings: openSettings)
        )
    }

    public func makeSettingsView() -> AnyView {
        AnyView(
            AirDropSettingsView(utility: self)
        )
    }

    // MARK: - Low-Energy Visibility & Pinning Controls

    public func setPopoverVisible(_ visible: Bool) {
        guard visible != isPopoverVisible else { return }
        isPopoverVisible = visible
        if visible && configuration.isEnabled {
            refreshStatus()
            refreshClipboardKind()
        }
        reconcileCountdownDisplayTask()
    }

    public func setMenuBarPinned(_ pinned: Bool) {
        guard pinned != isMenuBarPinned else { return }
        isMenuBarPinned = pinned
        if pinned && configuration.isEnabled {
            refreshStatus()
        }
        reconcileCountdownDisplayTask()
    }

    // MARK: - Public Actions

    public func refreshStatus() {
        guard configuration.isEnabled else { return }
        let now = Date()
        var next = bridge.readStatus(existingRevertDeadline: snapshot.everyoneRevertDeadline)
        next.everyoneRevertDeadline = AirDropStateMachine.reconciledRevertDeadline(
            currentMode: next.mode,
            existingDeadline: next.everyoneRevertDeadline,
            configuration: configuration,
            now: now
        )

        let changed = next != snapshot
        snapshot = next

        if let dueTarget = AirDropStateMachine.dueAutoRevertTarget(
            snapshot: next,
            configuration: configuration,
            now: now
        ) {
            applyMode(dueTarget, reason: "Auto-reverted for privacy", notifyHUD: true)
            return
        }

        reconcileRevertTimer()
        reconcileCountdownDisplayTask()
        if changed {
            onStateChange?()
        }
    }

    public func refreshClipboardKind() {
        clipboardKind = bridge.inspectClipboardKind()
    }

    public func setDiscoverableMode(_ mode: AirDropDiscoverableMode, notifyHUD: Bool = true) {
        guard configuration.isEnabled, !isBusy, !snapshot.isRestrictedByPolicy else { return }
        if mode == snapshot.mode && mode != .everyone {
            return
        }
        applyMode(mode, reason: nil, notifyHUD: notifyHUD)
    }

    public func cycleDiscoverableMode(notifyHUD: Bool = true) {
        guard configuration.isEnabled, !isBusy, !snapshot.isRestrictedByPolicy else { return }
        let next = snapshot.mode.nextMode
        applyMode(next, reason: nil, notifyHUD: notifyHUD)
    }

    /// Extends the active Everyone auto-revert timer by `minutes`.
    public func extendEveryoneTimer(byMinutes minutes: Int = 10) {
        guard configuration.isEnabled, snapshot.mode == .everyone else { return }
        let now = Date()
        let extended = AirDropStateMachine.extendedRevertDeadline(
            existingDeadline: snapshot.everyoneRevertDeadline,
            extraMinutes: minutes,
            now: now
        )
        snapshot.everyoneRevertDeadline = extended
        reconcileRevertTimer()
        reconcileCountdownDisplayTask()
        displayTick &+= 1
        showActionMessage("Extended Everyone timer by \(minutes)m")
        onStateChange?()
    }

    /// Keeps Everyone mode active without an auto-revert timer for the current session.
    public func cancelCurrentAutoRevert() {
        guard snapshot.mode == .everyone, snapshot.everyoneRevertDeadline != nil else { return }
        snapshot.everyoneRevertDeadline = nil
        reconcileRevertTimer()
        reconcileCountdownDisplayTask()
        displayTick &+= 1
        showActionMessage("Auto-revert paused for this session")
        onStateChange?()
    }

    /// Immediately reverts from Everyone to the configured safe target mode.
    public func revertFromEveryoneNow() {
        guard configuration.isEnabled, !isBusy, snapshot.mode == .everyone else { return }
        let target = AirDropConfiguration.normalizeAutoRevertTarget(configuration.autoRevertTargetMode)
        applyMode(target, reason: "Reverted to \(target.displayName)", notifyHUD: true)
    }

    public func pickAndSendFiles() {
        guard configuration.isEnabled else { return }
        let panel = NSOpenPanel()
        panel.title = "Send via AirDrop"
        panel.prompt = "AirDrop"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true

        NotificationCenter.default.post(name: .dieuthynoRequestDismissPopover, object: nil)
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }

        sendFiles(panel.urls)
    }

    public func sendFiles(_ urls: [URL]) {
        guard configuration.isEnabled else { return }
        let existing = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !existing.isEmpty else {
            showActionMessage("No valid files found to AirDrop")
            return
        }

        NotificationCenter.default.post(name: .dieuthynoRequestDismissPopover, object: nil)
        let countText = existing.count == 1 ? existing[0].lastPathComponent : "\(existing.count) items"
        _ = bridge.sendViaAirDrop(items: existing) { [weak self] succeeded, errorMessage in
            guard let self else { return }
            if succeeded {
                self.showActionMessage("Shared \(countText) via AirDrop")
            } else if let errorMessage {
                self.showActionMessage(errorMessage)
            }
        }
    }

    public func sendClipboardViaAirDrop() {
        guard configuration.isEnabled else { return }
        let items = bridge.clipboardShareItems()
        guard !items.isEmpty else {
            showActionMessage("Clipboard is empty")
            return
        }

        NotificationCenter.default.post(name: .dieuthynoRequestDismissPopover, object: nil)
        _ = bridge.sendViaAirDrop(items: items) { [weak self] succeeded, errorMessage in
            guard let self else { return }
            if succeeded {
                self.showActionMessage("Shared clipboard via AirDrop")
            } else if let errorMessage {
                self.showActionMessage(errorMessage)
            }
        }
    }

    public func openFinderAirDrop() {
        NotificationCenter.default.post(name: .dieuthynoRequestDismissPopover, object: nil)
        if !bridge.openFinderAirDropWindow() {
            showActionMessage("Could not open Finder AirDrop window")
        }
    }

    public func openAirDropSettings() {
        NotificationCenter.default.post(name: .dieuthynoRequestDismissPopover, object: nil)
        bridge.openAirDropSettings()
    }

    public func setCycleModeShortcut(_ shortcut: GlobalHotkey?) {
        var updated = configuration
        updated.cycleModeShortcut = shortcut
        configuration = updated
    }

    public func setSendFilesShortcut(_ shortcut: GlobalHotkey?) {
        var updated = configuration
        updated.sendFilesShortcut = shortcut
        configuration = updated
    }

    // MARK: - Private Implementation

    private func applyMode(_ mode: AirDropDiscoverableMode, reason: String?, notifyHUD: Bool) {
        isBusy = true
        lastActionMessage = nil
        let superseded = modeUpdateTask
        superseded?.cancel()
        modeUpdateGeneration &+= 1
        let generation = modeUpdateGeneration

        modeUpdateTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                // A superseded update must not clear the busy state of its replacement.
                if generation == self.modeUpdateGeneration {
                    self.isBusy = false
                    self.modeUpdateTask = nil
                    self.onStateChange?()
                }
            }

            // Cancelling does not stop a write already under way, so never run two at once.
            await superseded?.value
            guard !Task.isCancelled else { return }

            let succeeded = await self.bridge.setDiscoverableMode(mode)
            guard !Task.isCancelled else { return }

            let now = Date()
            let deadline = succeeded
                ? AirDropStateMachine.revertDeadline(for: mode, configuration: self.configuration, now: now)
                : self.snapshot.everyoneRevertDeadline
            var refreshed = self.bridge.readStatus(existingRevertDeadline: deadline)
            if succeeded {
                refreshed.mode = mode
                refreshed.everyoneRevertDeadline = deadline
            }
            self.snapshot = refreshed
            self.reconcileRevertTimer()
            self.reconcileCountdownDisplayTask()

            if succeeded {
                let subtitle: String
                if let reason {
                    subtitle = reason
                } else if mode == .everyone, let remaining = self.remainingAutoRevertSeconds {
                    subtitle = "Reverts in \(AirDropStateMachine.formatCompactCountdown(remaining))"
                } else {
                    subtitle = mode.displayName
                }
                self.showActionMessage(reason ?? "AirDrop set to \(mode.displayName)")
                if notifyHUD {
                    self.emitModeHUD(mode: mode, detail: subtitle)
                }
            } else {
                self.showActionMessage("Failed to update AirDrop discoverability")
            }
        }
    }

    private func handleConfigurationChange(
        from oldValue: AirDropConfiguration,
        to newValue: AirDropConfiguration
    ) {
        if newValue.isEnabled != oldValue.isEnabled
            || newValue.cycleModeShortcut != oldValue.cycleModeShortcut
            || newValue.sendFilesShortcut != oldValue.sendFilesShortcut
        {
            reconcileHotkeys()
        }

        if !newValue.isEnabled {
            cancelTimers()
            onStateChange?()
            return
        }

        let now = Date()
        if newValue.autoRevertEveryoneEnabled != oldValue.autoRevertEveryoneEnabled
            || newValue.autoRevertMinutes != oldValue.autoRevertMinutes
        {
            snapshot.everyoneRevertDeadline = AirDropStateMachine.revertDeadline(
                for: snapshot.mode,
                configuration: newValue,
                now: now
            )
            reconcileRevertTimer()
        }

        if !oldValue.isEnabled && newValue.isEnabled {
            refreshStatus()
        } else {
            reconcileCountdownDisplayTask()
            onStateChange?()
        }
    }

    private func reconcileHotkeys() {
        let cycleShortcut = (isStarted && configuration.isEnabled) ? configuration.cycleModeShortcut : nil
        let sendShortcut = (isStarted && configuration.isEnabled) ? configuration.sendFilesShortcut : nil
        let cycleOK = cycleHotkeyManager.register(cycleShortcut)
        let sendOK = sendHotkeyManager.register(sendShortcut)
        hotkeyRegistrationFailed = (!cycleOK && cycleShortcut != nil) || (!sendOK && sendShortcut != nil)
    }

    /// Schedules a single zero-polling one-shot sleep to fire exactly when the Everyone timer expires.
    private func reconcileRevertTimer() {
        revertTimerTask?.cancel()
        revertTimerTask = nil

        guard isStarted,
              configuration.isEnabled,
              configuration.autoRevertEveryoneEnabled,
              snapshot.mode == .everyone,
              let deadline = snapshot.everyoneRevertDeadline
        else {
            return
        }

        let remaining = max(0, deadline.timeIntervalSinceNow)
        revertTimerTask = Task { @MainActor [weak self] in
            if remaining > 0 {
                do {
                    try await Task.sleep(for: .seconds(remaining))
                } catch {
                    return
                }
            }
            guard !Task.isCancelled, let self else { return }
            self.revertTimerTask = nil
            if let target = AirDropStateMachine.dueAutoRevertTarget(
                snapshot: self.snapshot,
                configuration: self.configuration,
                now: Date()
            ) {
                self.applyMode(
                    target,
                    reason: "Auto-reverted to \(target.displayName)",
                    notifyHUD: true
                )
            }
        }
    }

    /// Drives live countdown display ONLY when a countdown is visibly rendered (popover open or
    /// pinned menu bar displaying countdown text). Completely idle otherwise.
    private func reconcileCountdownDisplayTask() {
        countdownDisplayTask?.cancel()
        countdownDisplayTask = nil

        let hasActiveCountdown = isStarted
            && configuration.isEnabled
            && snapshot.mode == .everyone
            && snapshot.everyoneRevertDeadline != nil

        let needsMenuBarTick = isMenuBarPinned && configuration.menuBarStyle != .iconOnly
        guard hasActiveCountdown && (isPopoverVisible || needsMenuBarTick) else {
            return
        }

        let intervalSeconds: Double = isPopoverVisible ? 1.0 : 15.0
        countdownDisplayTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(intervalSeconds))
                } catch {
                    return
                }
                guard !Task.isCancelled, let self else { return }
                guard self.snapshot.mode == .everyone, self.snapshot.everyoneRevertDeadline != nil else {
                    self.countdownDisplayTask = nil
                    return
                }
                self.displayTick &+= 1
                if self.isMenuBarPinned && self.configuration.menuBarStyle != .iconOnly {
                    self.onStateChange?()
                }
            }
        }
    }

    private func cancelTimers() {
        revertTimerTask?.cancel()
        revertTimerTask = nil
        countdownDisplayTask?.cancel()
        countdownDisplayTask = nil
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

    private func installObserversIfNeeded() {
        if workspaceObservers.isEmpty {
            let center = NSWorkspace.shared.notificationCenter

            let sleepObserver = center.addObserver(
                forName: NSWorkspace.willSleepNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.isStarted, self.configuration.isEnabled else { return }
                    if let target = AirDropStateMachine.sleepRevertTarget(
                        currentMode: self.snapshot.mode,
                        configuration: self.configuration
                    ) {
                        self.applyMode(target, reason: "Reverted on sleep", notifyHUD: false)
                    }
                }
            }

            let wakeObserver = center.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.isStarted, self.configuration.isEnabled else { return }
                    self.wakeRefreshTask?.cancel()
                    self.wakeRefreshTask = Task { @MainActor [weak self] in
                        try? await Task.sleep(for: .seconds(1.5))
                        guard !Task.isCancelled, let self, self.isStarted, self.configuration.isEnabled else {
                            return
                        }
                        self.wakeRefreshTask = nil
                        self.refreshStatus()
                    }
                }
            }

            workspaceObservers = [sleepObserver, wakeObserver]
        }

        if distributedObservers.isEmpty {
            let dnc = DistributedNotificationCenter.default()
            let modeObserver = dnc.addObserver(
                forName: NSNotification.Name("com.apple.sharingd.AirDropDiscoverableModeChanged"),
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.isStarted, self.configuration.isEnabled, !self.isBusy else { return }
                    self.refreshStatus()
                }
            }
            distributedObservers = [modeObserver]
        }
    }

    private func removeObservers() {
        if !workspaceObservers.isEmpty {
            let center = NSWorkspace.shared.notificationCenter
            for observer in workspaceObservers {
                center.removeObserver(observer)
            }
            workspaceObservers.removeAll()
        }
        if !distributedObservers.isEmpty {
            let center = DistributedNotificationCenter.default()
            for observer in distributedObservers {
                center.removeObserver(observer)
            }
            distributedObservers.removeAll()
        }
    }

    private func persistConfiguration() {
        configurationStore.save(configuration)
    }

    private func emitModeHUD(mode: AirDropDiscoverableMode, detail: String) {
        let accent: DieuthynoBridgeHUDAccent
        switch mode {
        case .off:
            accent = .gray
        case .contactsOnly:
            accent = .green
        case .everyone:
            accent = .blue
        }
        onHUDEvent?(
            DieuthynoBridgeHUDEvent(
                utilityID: id,
                title: "AirDrop · \(mode.shortLabel)",
                subtitle: detail,
                symbolName: mode.symbolName,
                accent: accent,
                duration: 2.0
            )
        )
    }
}

// MARK: - Shortcuts

public extension AirDropUtility {
    var settingsShortcuts: [UtilityShortcut] {
        [
            UtilityShortcut(
                id: cycleHotkeyManager.bindingID,
                title: "Cycle Discoverability Mode",
                shortcut: Binding(
                    get: { self.configuration.cycleModeShortcut },
                    set: { self.configuration.cycleModeShortcut = $0 }
                ),
                registrationFailed: hotkeyRegistrationFailed
            ),
            UtilityShortcut(
                id: sendHotkeyManager.bindingID,
                title: "Send Files via AirDrop…",
                shortcut: Binding(
                    get: { self.configuration.sendFilesShortcut },
                    set: { self.configuration.sendFilesShortcut = $0 }
                ),
                registrationFailed: hotkeyRegistrationFailed
            )
        ]
    }
}
