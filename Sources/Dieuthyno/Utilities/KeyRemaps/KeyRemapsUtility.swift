import AppKit
import Foundation
import IOKit
import Observation
import DieuthynoCore
import SwiftUI

@MainActor
@Observable
public final class KeyRemapsUtility: DieuthynoUtility {
    private static let configStorageKey = "dieuthyno.keyRemaps.configuration"

    public let descriptor = UtilityDescriptor(
        id: "key-remaps",
        name: "Key Remaps",
        shortName: "Key Remaps",
        subtitle: "Karabiner-lite HID remaps and Hyper Key",
        symbolName: "keyboard.badge.ellipsis"
    )

    public var onStateChange: (() -> Void)?
    @ObservationIgnored
    public var onHUDEvent: ((DieuthynoBridgeHUDEvent) -> Void)?

    public let permissionManager: AccessibilityPermissionManager

    public var configuration: KeyRemapsConfiguration {
        didSet {
            guard configuration != oldValue else { return }
            persistConfiguration()
            handleConfigurationChange(from: oldValue, to: configuration)
        }
    }

    public private(set) var isHyperTapRunning: Bool = false
    public private(set) var compiledMappings: [HIDKeyMappingPair] = []
    public private(set) var activeBackend: HIDRemapBackend = .iokit
    public private(set) var detectedKeyboards: [KeyboardDeviceDescriptor] = []
    public private(set) var matchedKeyboardCount: Int = 0
    public private(set) var lastApplyError: String?
    public private(set) var hotkeyRegistrationFailed: Bool = false

    @ObservationIgnored
    private let configurationStore: CodableDefaultsStore<KeyRemapsConfiguration>
    @ObservationIgnored
    private let driver: HIDKeyRemapDriver
    @ObservationIgnored
    private let hyperEventTap: HyperKeyEventTap
    @ObservationIgnored
    private let hotkeyManager = GlobalHotkeyManager()
    @ObservationIgnored
    private nonisolated(unsafe) let keyboardHotplugMonitor = HIDKeyboardHotplugMonitor()
    @ObservationIgnored
    private var isStarted: Bool = false
    @ObservationIgnored
    private var isReconcilingRuntime: Bool = false
    /// Serial worker for all `HIDKeyRemapDriver` calls (`hidutil` may block on `waitUntilExit()`),
    /// so the main actor is never blocked by hardware remap work.
    @ObservationIgnored
    private let driverQueue = DispatchQueue(
        label: "com.orvoss.dieuthyno.keyRemaps.driver",
        qos: .userInitiated
    )
    /// Bumped on every hardware apply/restore request; results from older requests are dropped.
    @ObservationIgnored
    private var hardwareOpGeneration: UInt64 = 0
    @ObservationIgnored
    private var pendingHardwareWorkItem: DispatchWorkItem?
    @ObservationIgnored
    private nonisolated(unsafe) var workspaceObservers: [NSObjectProtocol] = []
    @ObservationIgnored
    private nonisolated(unsafe) var lockStateObserver: NSObjectProtocol?

    public var isEnabled: Bool {
        get { configuration.isEnabled }
        set { configuration.isEnabled = newValue }
    }

    public var requiresAccessibilityPermission: Bool {
        configuration.requiresEventTap
    }

    public var healthState: UtilityHealthState {
        guard configuration.isEnabled else {
            return .disabled
        }
        if configuration.requiresEventTap {
            if !permissionManager.isTrusted {
                return .needsPermission("Accessibility required for Hyper Key")
            }
            if !isHyperTapRunning {
                return .error("Hyper Key event tap paused")
            }
        }
        if let lastApplyError {
            return .error(lastApplyError)
        }
        return .active
    }

    public var statusLine: String {
        guard configuration.isEnabled else {
            return "Remaps off"
        }
        if configuration.requiresEventTap {
            if !permissionManager.isTrusted {
                return "Accessibility required for Hyper Key"
            }
            if !isHyperTapRunning {
                return "Hyper Key event tap paused"
            }
        }
        if let lastApplyError {
            return lastApplyError
        }
        let count = compiledMappings.count
        guard count > 0 else {
            return "No active remaps"
        }
        if configuration.capsLockPreset == .hyperKey {
            let extra = max(0, count - 1)
            let tapNote = configuration.hyperTapForEscape ? " + Tap ⎋" : ""
            if extra > 0 {
                return "Hyper\(tapNote) · +\(extra) remap\(extra == 1 ? "" : "s")"
            }
            return "Hyper Key\(tapNote) · \(configuration.keyboardScope.shortLabel)"
        }
        return "\(count) remap\(count == 1 ? "" : "s") · \(configuration.keyboardScope.shortLabel)"
    }

    public var menuBarTitle: String? {
        guard configuration.isEnabled else { return nil }
        let count = compiledMappings.count
        guard count > 0 else { return nil }
        if configuration.capsLockPreset == .hyperKey && isHyperTapRunning {
            let extra = max(0, count - 1)
            return extra == 0 ? "Hyper" : "Hyper+\(extra)"
        }
        return "\(count)"
    }

    // MARK: - Lifecycle

    public init(
        permissionManager: AccessibilityPermissionManager,
        defaults: UserDefaults = .standard
    ) {
        self.permissionManager = permissionManager
        let configurationStore = CodableDefaultsStore<KeyRemapsConfiguration>(
            key: Self.configStorageKey,
            defaults: defaults,
            category: "KeyRemaps"
        )
        self.configurationStore = configurationStore
        let loaded = configurationStore.load(default: KeyRemapsConfiguration())
        self.configuration = loaded
        self.driver = HIDKeyRemapDriver(defaults: defaults)
        self.activeBackend = driver.preferredBackend
        self.hyperEventTap = HyperKeyEventTap(
            tapForEscapeEnabled: loaded.hyperTapForEscape,
            tapThresholdMs: loaded.hyperTapThresholdMs
        )

        self.hyperEventTap.onTapRunningChanged = { [weak self] running in
            guard let self else { return }
            let changed = self.isHyperTapRunning != running
            self.isHyperTapRunning = running
            if changed && self.isStarted && !self.isReconcilingRuntime
                && self.configuration.isEnabled && self.configuration.capsLockPreset == .hyperKey {
                // Strip CapsLock → F18 as soon as the Hyper event tap dies mid-session so Caps Lock
                // never emits a dead F18, and put it back when the tap recovers.
                self.applyHardwareMappings(includeHyperHardwareMapping: running)
            }
            self.onStateChange?()
        }

        self.keyboardHotplugMonitor.onKeyboardsChanged = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isStarted, self.configuration.isEnabled else { return }
                self.reconcileRuntime()
                self.onStateChange?()
            }
        }

        self.hotkeyManager.onHotKeyPressed = { [weak self] in
            guard let self else { return }
            self.isEnabled.toggle()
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

    deinit {
        keyboardHotplugMonitor.stop()
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers {
            workspaceCenter.removeObserver(observer)
        }
        if let lockStateObserver {
            NotificationCenter.default.removeObserver(lockStateObserver)
        }
    }

    public func start() {
        guard !isStarted else { return }
        isStarted = true
        installWorkspaceObservers()
        installLockStateObserver()
        reconcileHotkey()
        reconcileHotplugMonitor()
        reconcileRuntime()
        if configuration.requiresEventTap && !permissionManager.isTrusted {
            permissionManager.startPollingIfNeeded()
        }
        onStateChange?()
    }

    public func stop() {
        isStarted = false
        removeWorkspaceObservers()
        removeLockStateObserver()
        keyboardHotplugMonitor.stop()
        hotkeyManager.unregister()
        hyperEventTap.stop()
        isHyperTapRunning = false
        let result = restoreHardwareForStop()
        activeBackend = result.backend
        detectedKeyboards = result.detectedKeyboards
        compiledMappings = []
        lastApplyError = nil
        onStateChange?()
    }

    public func refreshPermissions() {
        _ = permissionManager.refresh()
        if isStarted {
            reconcileRuntime()
        } else {
            refreshDetectedKeyboardsAsync()
        }
        onStateChange?()
    }

    public func requestAccessibilityPermission() {
        permissionManager.requestPermissionPrompt()
    }

    public func resetAndRequestAccessibilityPermission() {
        permissionManager.resetAndRequestPermission()
    }

    public func restartHyperTap() {
        hyperEventTap.stop()
        _ = permissionManager.refresh()
        reconcileRuntime()
        onStateChange?()
    }

    public func refreshKeyboardsAndReapply() {
        if isStarted {
            reconcileRuntime()
        } else {
            refreshDetectedKeyboardsAsync()
        }
        onStateChange?()
    }

    // MARK: - Preset & Mapping Actions

    public func togglePreset(_ preset: KeyRemapQuickPreset) {
        var updated = configuration
        updated.togglePreset(preset)
        configuration = updated
    }

    public func setCapsLockPreset(_ preset: CapsLockPreset) {
        var updated = configuration
        updated.capsLockPreset = preset
        configuration = updated
    }

    public func setKeyboardScope(_ scope: KeyboardTargetScope) {
        var updated = configuration
        updated.keyboardScope = scope
        configuration = updated
    }

    @discardableResult
    public func addCustomMapping(
        source: HIDKeyCode,
        destination: HIDKeyCode,
        isEnabled: Bool = true
    ) -> Result<CustomKeyMapping, CustomKeyMappingValidationError> {
        var updated = configuration
        let result = updated.addCustomMapping(
            source: source,
            destination: destination,
            isEnabled: isEnabled
        )
        if case .success = result {
            configuration = updated
        }
        return result
    }

    @discardableResult
    public func updateCustomMapping(
        id: UUID,
        source: HIDKeyCode,
        destination: HIDKeyCode,
        isEnabled: Bool
    ) -> Result<CustomKeyMapping, CustomKeyMappingValidationError> {
        var updated = configuration
        let result = updated.updateCustomMapping(
            id: id,
            source: source,
            destination: destination,
            isEnabled: isEnabled
        )
        if case .success = result {
            configuration = updated
        }
        return result
    }

    public func setCustomMappingEnabled(id: UUID, isEnabled: Bool) {
        var updated = configuration
        updated.setCustomMappingEnabled(id: id, isEnabled: isEnabled)
        configuration = updated
    }

    public func removeCustomMapping(id: UUID) {
        var updated = configuration
        updated.removeCustomMapping(id: id)
        configuration = updated
    }

    public func resetPresets() {
        var updated = configuration
        updated.resetPresets()
        configuration = updated
    }

    public func resetAllRemapsAndRestore() {
        var updated = configuration
        updated.resetAllRemaps()
        configuration = updated
    }

    // MARK: - Views

    public func makePopoverView(openSettings: @escaping () -> Void) -> AnyView {
        AnyView(
            KeyRemapsPopoverView(utility: self, openSettings: openSettings)
        )
    }

    public func makeSettingsView() -> AnyView {
        AnyView(
            KeyRemapsSettingsView(utility: self)
        )
    }

    // MARK: - Private Runtime Reconciliation

    private func handleConfigurationChange(
        from oldValue: KeyRemapsConfiguration,
        to newValue: KeyRemapsConfiguration
    ) {
        if newValue.toggleShortcut != oldValue.toggleShortcut {
            reconcileHotkey()
        }

        if newValue.requiresEventTap && !permissionManager.isTrusted {
            permissionManager.startPollingIfNeeded()
        }

        if newValue.isEnabled != oldValue.isEnabled {
            reconcileHotplugMonitor()
        }

        if isStarted {
            reconcileRuntime()
        } else {
            compiledMappings = HIDKeyMappingCompiler.compile(
                configuration: newValue,
                includeHyperHardwareMapping: false
            )
        }

        onStateChange?()
    }

    private func reconcileRuntime() {
        guard isStarted else { return }
        isReconcilingRuntime = true
        defer { isReconcilingRuntime = false }

        guard configuration.isEnabled else {
            hyperEventTap.stop()
            isHyperTapRunning = false
            compiledMappings = []
            submitHardwareOperation(
                mappings: [],
                scope: configuration.keyboardScope,
                resetsMatchedCount: true
            )
            return
        }

        // 1. Reconcile dual-role Hyper Key CGEventTap first so Caps Lock is only remapped to F18
        // in hardware when the event tap is actively running and enabled to intercept it.
        if configuration.requiresEventTap {
            hyperEventTap.updateSettings(
                isActive: permissionManager.isTrusted,
                tapForEscapeEnabled: configuration.hyperTapForEscape,
                tapThresholdMs: configuration.hyperTapThresholdMs
            )
            if permissionManager.isTrusted {
                isHyperTapRunning = hyperEventTap.start()
            } else {
                hyperEventTap.stop()
                isHyperTapRunning = false
            }
        } else {
            hyperEventTap.stop()
            isHyperTapRunning = false
        }

        // 2. Compile hardware HID mappings and apply (or restore if empty).
        applyHardwareMappings(includeHyperHardwareMapping: isHyperTapRunning)
    }

    private func applyHardwareMappings(includeHyperHardwareMapping: Bool) {
        let mappings = HIDKeyMappingCompiler.compile(
            configuration: configuration,
            includeHyperHardwareMapping: includeHyperHardwareMapping
        )
        compiledMappings = mappings
        submitHardwareOperation(
            mappings: mappings,
            scope: configuration.keyboardScope,
            resetsMatchedCount: false
        )
    }

    // MARK: - Off-Main Hardware Worker

    /// Queues an apply (or restore, when `mappings` is empty) on the serial driver queue.
    /// The result is published on the main actor only if no newer request superseded it.
    private func submitHardwareOperation(
        mappings: [HIDKeyMappingPair],
        scope: KeyboardTargetScope,
        resetsMatchedCount: Bool
    ) {
        // Each request describes the full desired state, so a not-yet-started older one is obsolete.
        pendingHardwareWorkItem?.cancel()
        hardwareOpGeneration &+= 1
        let generation = hardwareOpGeneration
        let driver = self.driver

        let item = DispatchWorkItem { [weak self] in
            let result: HIDKeyRemapApplyResult
            if mappings.isEmpty {
                result = driver.restoreAll()
            } else {
                result = driver.apply(mappings: mappings, scope: scope)
            }
            Task { @MainActor [weak self] in
                guard let self, self.hardwareOpGeneration == generation else { return }
                self.pendingHardwareWorkItem = nil
                self.activeBackend = result.backend
                self.detectedKeyboards = result.detectedKeyboards
                self.matchedKeyboardCount = resetsMatchedCount ? 0 : result.matchedKeyboardCount
                self.lastApplyError = result.errorMessage
                self.onStateChange?()
            }
        }
        pendingHardwareWorkItem = item
        driverQueue.async(execute: item)
    }

    private func refreshDetectedKeyboardsAsync() {
        let generation = hardwareOpGeneration
        let driver = self.driver
        driverQueue.async { [weak self] in
            let keyboards = driver.detectKeyboards()
            Task { @MainActor [weak self] in
                guard let self, self.hardwareOpGeneration == generation else { return }
                self.detectedKeyboards = keyboards
                self.onStateChange?()
            }
        }
    }

    /// Restores original mappings during `stop()` (often app termination), so it must finish before
    /// returning. Runs on the driver queue (behind any in-flight work) with a bounded wait: IOKit
    /// restores are in-process and quick, `hidutil` ones get a short cap so quit can't hang.
    private func restoreHardwareForStop() -> HIDKeyRemapApplyResult {
        pendingHardwareWorkItem?.cancel()
        pendingHardwareWorkItem = nil
        hardwareOpGeneration &+= 1

        let driver = self.driver
        let backend = driver.preferredBackend
        let box = HardwareResultBox()
        let finished = DispatchSemaphore(value: 0)
        driverQueue.async {
            box.set(driver.restoreAll())
            finished.signal()
        }

        let timeout: TimeInterval = (backend == .iokit) ? 5.0 : 2.0
        if finished.wait(timeout: .now() + timeout) == .success, let result = box.get() {
            return result
        }
        return HIDKeyRemapApplyResult(
            backend: backend,
            matchedKeyboardCount: 0,
            appliedKeyboardCount: 0,
            detectedKeyboards: [],
            errorMessage: nil
        )
    }

    private func reconcileHotplugMonitor() {
        if isStarted && configuration.isEnabled {
            keyboardHotplugMonitor.start()
        } else {
            keyboardHotplugMonitor.stop()
        }
    }

    private func reconcileHotkey() {
        guard isStarted else {
            hotkeyManager.unregister()
            hotkeyRegistrationFailed = false
            return
        }
        let succeeded = hotkeyManager.register(configuration.toggleShortcut)
        hotkeyRegistrationFailed = !succeeded && configuration.toggleShortcut != nil
    }

    private func installWorkspaceObservers() {
        guard workspaceObservers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter

        let wakeObserver = center.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isStarted, self.configuration.isEnabled else { return }
                self.reconcileRuntime()
                self.onStateChange?()
            }
        }

        let sessionObserver = center.addObserver(
            forName: NSWorkspace.sessionDidBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isStarted, self.configuration.isEnabled else { return }
                self.reconcileRuntime()
                self.onStateChange?()
            }
        }

        workspaceObservers = [wakeObserver, sessionObserver]
    }

    private func removeWorkspaceObservers() {
        let center = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers {
            center.removeObserver(observer)
        }
        workspaceObservers.removeAll()
    }

    private func installLockStateObserver() {
        guard lockStateObserver == nil else { return }
        lockStateObserver = NotificationCenter.default.addObserver(
            forName: KeyboardLockUtility.lockStateDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.hyperEventTap.resetState()
            }
        }
    }

    private func removeLockStateObserver() {
        if let lockStateObserver {
            NotificationCenter.default.removeObserver(lockStateObserver)
            self.lockStateObserver = nil
        }
    }

    private func persistConfiguration() {
        configurationStore.save(configuration)
    }
}

/// Thread-safe single-value hand-off from the driver queue to a bounded waiter.
private final class HardwareResultBox: @unchecked Sendable {
    private let lock = NSLock()
    private var result: HIDKeyRemapApplyResult?

    func set(_ newResult: HIDKeyRemapApplyResult) {
        lock.lock()
        result = newResult
        lock.unlock()
    }

    func get() -> HIDKeyRemapApplyResult? {
        lock.lock()
        defer { lock.unlock() }
        return result
    }
}

/// Zero-permission, event-driven IORegistry watcher for HID keyboard attach/detach events so
/// newly connected USB and Bluetooth keyboards receive hardware remaps automatically.
private final class HIDKeyboardHotplugMonitor {
    var onKeyboardsChanged: (() -> Void)?

    private var notificationPort: IONotificationPortRef?
    private var runLoopSource: CFRunLoopSource?
    private var matchedIterator: io_iterator_t = 0
    private var terminatedIterator: io_iterator_t = 0
    private var debounceWorkItem: DispatchWorkItem?

    deinit {
        stop()
    }

    func start() {
        assert(Thread.isMainThread, "HIDKeyboardHotplugMonitor.start() must be called on the main thread.")
        guard notificationPort == nil else { return }

        guard let port = IONotificationPortCreate(kIOMainPortDefault) else {
            return
        }
        notificationPort = port
        let source = IONotificationPortGetRunLoopSource(port).takeUnretainedValue()
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)

        let context = Unmanaged.passUnretained(self).toOpaque()

        if let matchDict = Self.keyboardMatchingDictionary() {
            var iter: io_iterator_t = 0
            let status = IOServiceAddMatchingNotification(
                port,
                kIOMatchedNotification,
                matchDict,
                Self.deviceNotificationCallback,
                context,
                &iter
            )
            if status == KERN_SUCCESS {
                matchedIterator = iter
                Self.drainIterator(iter)
            }
        }

        if let termDict = Self.keyboardMatchingDictionary() {
            var iter: io_iterator_t = 0
            let status = IOServiceAddMatchingNotification(
                port,
                kIOTerminatedNotification,
                termDict,
                Self.deviceNotificationCallback,
                context,
                &iter
            )
            if status == KERN_SUCCESS {
                terminatedIterator = iter
                Self.drainIterator(iter)
            }
        }
    }

    func stop() {
        debounceWorkItem?.cancel()
        debounceWorkItem = nil

        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
        if matchedIterator != 0 {
            IOObjectRelease(matchedIterator)
            matchedIterator = 0
        }
        if terminatedIterator != 0 {
            IOObjectRelease(terminatedIterator)
            terminatedIterator = 0
        }
        if let port = notificationPort {
            IONotificationPortDestroy(port)
            notificationPort = nil
        }
    }

    private func scheduleDebouncedNotification() {
        debounceWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.debounceWorkItem = nil
            self.onKeyboardsChanged?()
        }
        debounceWorkItem = work
        // Wait briefly for IOHIDEventSystemClient to finish publishing the newly attached keyboard.
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(250), execute: work)
    }

    private static func keyboardMatchingDictionary() -> CFMutableDictionary? {
        guard let raw = IOServiceMatching("IOHIDDevice") else {
            return nil
        }
        let dict = raw as NSMutableDictionary
        dict["IOPropertyMatch"] = [
            HIDKeyMappingCompiler.hidPrimaryUsagePageKey: HIDKeyMappingCompiler.keyboardUsagePage,
            HIDKeyMappingCompiler.hidPrimaryUsageKey: HIDKeyMappingCompiler.keyboardUsage
        ]
        return dict as CFMutableDictionary
    }

    private static func drainIterator(_ iterator: io_iterator_t) {
        while true {
            let service = IOIteratorNext(iterator)
            guard service != 0 else { break }
            IOObjectRelease(service)
        }
    }

    private static let deviceNotificationCallback: IOServiceMatchingCallback = { refCon, iterator in
        HIDKeyboardHotplugMonitor.drainIterator(iterator)
        guard let refCon else { return }
        let monitor = Unmanaged<HIDKeyboardHotplugMonitor>.fromOpaque(refCon).takeUnretainedValue()
        DispatchQueue.main.async { [weak monitor] in
            monitor?.scheduleDebouncedNotification()
        }
    }
}

// MARK: - Shortcuts

public extension KeyRemapsUtility {
    var settingsShortcuts: [UtilityShortcut] {
        [
            UtilityShortcut(
                id: hotkeyManager.bindingID,
                title: "Toggle Key Remaps",
                shortcut: Binding(
                    get: { self.configuration.toggleShortcut },
                    set: { self.configuration.toggleShortcut = $0 }
                ),
                registrationFailed: hotkeyRegistrationFailed
            )
        ]
    }
}
