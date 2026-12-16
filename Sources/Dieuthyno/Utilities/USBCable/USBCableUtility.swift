import AppKit
import Foundation
import IOKit
import Observation
import DieuthynoCore
import SwiftUI

@MainActor
@Observable
public final class USBCableUtility: DieuthynoUtility {
    private static let configStorageKey = "dieuthyno.usbCable.configuration"
    private nonisolated static let powerSubscriberID = "usb-cable"

    public let descriptor = UtilityDescriptor(
        id: "usb-cable",
        name: "USB-C Cables",
        shortName: "Cables",
        subtitle: "Live USB-C cable power, speed, and e-marker diagnostics",
        symbolName: "cable.connector"
    )

    public let requiresAccessibilityPermission = false
    public var onStateChange: (() -> Void)?

    @ObservationIgnored
    public var onHUDEvent: ((DieuthynoBridgeHUDEvent) -> Void)?

    public var configuration: USBCableConfiguration {
        didSet {
            guard configuration != oldValue else { return }
            persistConfiguration()
            handleConfigurationChange(from: oldValue, to: configuration)
        }
    }

    public private(set) var latestSnapshot: USBCableSnapshot?
    public private(set) var powerHistory: TelemetryRingBuffer<Double>
    public private(set) var isPopoverVisible: Bool = false
    public private(set) var isMenuBarPinned: Bool = false
    public private(set) var isSystemAsleep: Bool = false
    public private(set) var isPollingActive: Bool = false
    public private(set) var isRefreshing: Bool = false
    public private(set) var lastCopyFeedback: String?
    /// Apps (and a bright display) draining the battery, like the native battery menu.
    public private(set) var significantEnergyEntries: [SignificantEnergyEntry] = []

    private struct ExternalState: Equatable {
        let menuBarTitle: String?
        let menuBarSymbolName: String
        let menuBarImageKey: String?
        let healthState: UtilityHealthState
        let statusLine: String
    }

    @ObservationIgnored
    private let configurationStore: CodableDefaultsStore<USBCableConfiguration>
    @ObservationIgnored
    private let reader: USBCableHardwareReader
    @ObservationIgnored
    private nonisolated(unsafe) var pollTimer: Timer?
    @ObservationIgnored
    private var activeTimerInterval: Double?
    @ObservationIgnored
    private nonisolated(unsafe) var willSleepObserver: NSObjectProtocol?
    @ObservationIgnored
    private nonisolated(unsafe) var didWakeObserver: NSObjectProtocol?
    @ObservationIgnored
    private nonisolated(unsafe) var isPowerSourceSubscribed: Bool = false
    @ObservationIgnored
    private nonisolated(unsafe) var ioNotifyPort: IONotificationPortRef?
    @ObservationIgnored
    private nonisolated(unsafe) var ioNotificationIterators: [io_iterator_t] = []
    @ObservationIgnored
    private nonisolated(unsafe) var sampleTask: Task<Void, Never>?
    @ObservationIgnored
    private nonisolated(unsafe) var debounceRefreshTask: Task<Void, Never>?
    @ObservationIgnored
    private nonisolated(unsafe) var copyFeedbackTask: Task<Void, Never>?
    @ObservationIgnored
    private var sampleGeneration: Int = 0
    @ObservationIgnored
    private var lastNotifiedExternalState: ExternalState?
    @ObservationIgnored
    private var observedOvercurrentCounts: [String: Int] = [:]
    @ObservationIgnored
    private var observedLiquidPorts: Set<String> = []
    @ObservationIgnored
    private var isStarted: Bool = false
    @ObservationIgnored
    private var cachedBatteryImage: (key: String, image: NSImage)?
    @ObservationIgnored
    private let energyMonitor = SignificantEnergyMonitor()

    public var isEnabled: Bool {
        get { configuration.isEnabled }
        set { configuration.isEnabled = newValue }
    }

    public var healthState: UtilityHealthState {
        guard configuration.isEnabled else { return .disabled }
        if let snapshot = latestSnapshot {
            if snapshot.ports.contains(where: { $0.isConnected && ($0.isLiquidDetected || $0.overcurrentCount > 0) }) {
                return .error("Port fault")
            }
        }
        return .active
    }

    public var menuBarSymbolName: String {
        guard configuration.isEnabled else { return descriptor.symbolName }
        if let snapshot = latestSnapshot {
            if snapshot.ports.contains(where: { $0.isConnected && ($0.isLiquidDetected || $0.overcurrentCount > 0) }) {
                return "exclamationmark.triangle.fill"
            }
            if snapshot.activeChargingPort != nil || (snapshot.primaryLivePowerWatts ?? 0) >= 0.5 {
                return "bolt.fill"
            }
        }
        return descriptor.symbolName
    }

    /// Battery state shown by the `.batteryPercent` readout, or `nil` when the glyph shouldn't be drawn
    /// (other readout, utility off, no battery, or a port fault that should show the warning symbol).
    private var batteryGlyphState: (percent: Int, isCharging: Bool, isPluggedIn: Bool)? {
        guard configuration.isEnabled,
              configuration.menuBarStyle == .batteryPercent,
              let snapshot = latestSnapshot,
              snapshot.systemPower.hasBattery,
              let percent = snapshot.systemPower.chargePercent,
              !snapshot.ports.contains(where: { $0.isConnected && ($0.isLiquidDetected || $0.overcurrentCount > 0) })
        else { return nil }
        return (percent, snapshot.systemPower.isCharging, snapshot.systemPower.isPluggedIn)
    }

    public var menuBarImageKey: String? {
        guard let state = batteryGlyphState else { return nil }
        return "usbcable.battery.\(state.percent).\(state.isCharging).\(state.isPluggedIn)"
    }

    public var menuBarImage: NSImage? {
        guard let state = batteryGlyphState, let key = menuBarImageKey else { return nil }
        if let cached = cachedBatteryImage, cached.key == key {
            return cached.image
        }
        let image = USBCableBatteryIconRenderer.menuBarTemplateImage(
            percent: state.percent,
            isCharging: state.isCharging,
            isPluggedIn: state.isPluggedIn
        )
        cachedBatteryImage = (key, image)
        return image
    }

    public var menuBarTitle: String? {
        guard configuration.isEnabled else { return nil }
        return USBCableDiagnostics.menuBarTitle(
            snapshot: latestSnapshot,
            style: configuration.menuBarStyle
        )
    }

    public var statusLine: String {
        guard configuration.isEnabled else {
            return "Cable monitor off"
        }
        return USBCableDiagnostics.statusLine(for: latestSnapshot)
    }

    public var isBusy: Bool {
        isRefreshing
    }

    public var directActionLabel: String? {
        isEnabled ? "Refresh" : nil
    }

    public init(
        defaults: UserDefaults = .standard,
        reader: USBCableHardwareReader? = nil
    ) {
        let configurationStore = CodableDefaultsStore<USBCableConfiguration>(
            key: Self.configStorageKey,
            defaults: defaults,
            category: "USBCable"
        )
        self.configurationStore = configurationStore
        self.reader = reader ?? USBCableHardwareReader()
        self.configuration = configurationStore.load(default: USBCableConfiguration())
        self.powerHistory = TelemetryRingBuffer<Double>(capacity: USBCableConfiguration.defaultHistoryCapacity)
    }

    deinit {
        pollTimer?.invalidate()
        sampleTask?.cancel()
        debounceRefreshTask?.cancel()
        copyFeedbackTask?.cancel()

        let center = NSWorkspace.shared.notificationCenter
        if let willSleepObserver {
            center.removeObserver(willSleepObserver)
        }
        if let didWakeObserver {
            center.removeObserver(didWakeObserver)
        }
        if isPowerSourceSubscribed {
            Task { @MainActor in
                PowerHardwareMonitor.shared.unsubscribe(id: Self.powerSubscriberID)
            }
        }
        for iterator in ioNotificationIterators where iterator != 0 {
            IOObjectRelease(iterator)
        }
        if let ioNotifyPort {
            IONotificationPortDestroy(ioNotifyPort)
        }
    }

    // MARK: - DieuthynoUtility

    public func start() {
        guard !isStarted else { return }
        isStarted = true
        installSleepWakeObservers()

        if configuration.isEnabled {
            installHardwareObservers()
            reconcilePolling(takeImmediateSampleIfActivating: true)
            if !shouldPoll {
                sampleNow()
            }
        } else {
            stopPollingTimer()
            notifyStateChangeIfNeeded()
        }
    }

    public func stop() {
        isStarted = false
        stopPollingTimer()
        removeHardwareObservers()
        removeSleepWakeObservers()
        sampleTask?.cancel()
        sampleTask = nil
        isRefreshing = false
        let reader = self.reader
        Task {
            await reader.closeConnections()
        }
    }

    public func refreshPermissions() {}

    public func performDirectAction() {
        refreshNow()
    }

    public func makePopoverView(openSettings: @escaping () -> Void) -> AnyView {
        AnyView(
            USBCablePopoverView(utility: self, openSettings: openSettings)
        )
    }

    public func makeSettingsView() -> AnyView {
        AnyView(
            USBCableSettingsView(utility: self)
        )
    }

    // MARK: - Visibility, Pinning & User Actions

    public func setPopoverVisible(_ visible: Bool) {
        guard visible != isPopoverVisible else { return }
        isPopoverVisible = visible
        reconcilePolling(takeImmediateSampleIfActivating: visible)
    }

    public func setMenuBarPinned(_ pinned: Bool) {
        guard pinned != isMenuBarPinned else { return }
        isMenuBarPinned = pinned
        reconcilePolling(takeImmediateSampleIfActivating: pinned)
    }

    public func refreshNow() {
        guard configuration.isEnabled else { return }
        sampleNow()
    }

    public func copyDiagnosticsReport() {
        guard let snapshot = latestSnapshot else { return }
        let report = USBCableDiagnostics.plainTextReport(for: snapshot)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(report, forType: .string)

        lastCopyFeedback = "Copied diagnostics report"
        copyFeedbackTask?.cancel()
        copyFeedbackTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2.2))
            guard !Task.isCancelled else { return }
            self?.lastCopyFeedback = nil
        }
    }

    // MARK: - Polling Lifecycle

    private var needsPinnedPolling: Bool {
        isMenuBarPinned && configuration.menuBarStyle != .iconOnly
    }

    private var shouldPoll: Bool {
        isStarted && configuration.isEnabled && !isSystemAsleep && (isPopoverVisible || needsPinnedPolling)
    }

    private var currentExternalState: ExternalState {
        ExternalState(
            menuBarTitle: menuBarTitle,
            menuBarSymbolName: menuBarSymbolName,
            menuBarImageKey: menuBarImageKey,
            healthState: healthState,
            statusLine: statusLine
        )
    }

    private func notifyStateChangeIfNeeded() {
        let current = currentExternalState
        guard current != lastNotifiedExternalState else { return }
        lastNotifiedExternalState = current
        onStateChange?()
    }

    private func handleConfigurationChange(
        from oldValue: USBCableConfiguration,
        to newValue: USBCableConfiguration
    ) {
        if !newValue.isEnabled {
            stopPollingTimer()
            removeHardwareObservers()
            sampleTask?.cancel()
            sampleTask = nil
            isRefreshing = false
            notifyStateChangeIfNeeded()
            return
        }

        if !oldValue.isEnabled && newValue.isEnabled {
            if isStarted {
                installHardwareObservers()
            }
            sampleNow()
        }

        reconcilePolling(takeImmediateSampleIfActivating: true)
        notifyStateChangeIfNeeded()
    }

    private func reconcilePolling(takeImmediateSampleIfActivating: Bool) {
        guard shouldPoll else {
            stopPollingTimer()
            notifyStateChangeIfNeeded()
            return
        }

        let wasPolling = isPollingActive
        let desiredInterval = configuration.refreshIntervalSeconds

        if !wasPolling && takeImmediateSampleIfActivating {
            sampleNow()
        }

        if !wasPolling || activeTimerInterval != desiredInterval {
            startPollingTimer(interval: desiredInterval)
        }
        notifyStateChangeIfNeeded()
    }

    private func startPollingTimer(interval: Double) {
        stopPollingTimer()

        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.sampleNow()
            }
        }
        timer.tolerance = min(0.4, interval * 0.15)
        RunLoop.main.add(timer, forMode: .common)

        pollTimer = timer
        activeTimerInterval = interval
        isPollingActive = true
    }

    private func stopPollingTimer() {
        pollTimer?.invalidate()
        pollTimer = nil
        activeTimerInterval = nil
        isPollingActive = false
    }

    private func scheduleDebouncedHardwareRefresh(delayMilliseconds: Int = 350) {
        guard isStarted, configuration.isEnabled, !isSystemAsleep else { return }
        debounceRefreshTask?.cancel()
        debounceRefreshTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(delayMilliseconds))
            guard !Task.isCancelled, let self else { return }
            self.debounceRefreshTask = nil
            self.sampleNow()
        }
    }

    private func sampleNow() {
        guard configuration.isEnabled, !isSystemAsleep else { return }

        sampleTask?.cancel()
        sampleGeneration &+= 1
        let generation = sampleGeneration
        isRefreshing = true
        let reader = self.reader

        sampleTask = Task { @MainActor [weak self] in
            let snapshot = await reader.sample(now: Date())
            guard !Task.isCancelled,
                  let self,
                  generation == self.sampleGeneration,
                  self.configuration.isEnabled,
                  !self.isSystemAsleep
            else {
                return
            }
            self.sampleTask = nil
            self.isRefreshing = false
            self.applySnapshot(snapshot)
        }
    }

    private func applySnapshot(_ snapshot: USBCableSnapshot) {
        let hadPriorSnapshot = latestSnapshot != nil
        latestSnapshot = snapshot

        let energyEntries = snapshot.systemPower.hasBattery
            ? energyMonitor.sample(now: Date(), isOnBattery: !snapshot.systemPower.isPluggedIn)
            : []
        if energyEntries != significantEnergyEntries {
            significantEnergyEntries = energyEntries
        }

        // The sparkline tracks incoming charger power only: while unplugged keep it empty
        // instead of filling it with flat zeroes.
        if !snapshot.systemPower.isPluggedIn {
            if !powerHistory.isEmpty {
                powerHistory.removeAll()
            }
        } else if let watts = snapshot.primaryLivePowerWatts, watts.isFinite {
            powerHistory.append(max(0.0, watts))
        }

        // Detect newly incremented overcurrent counts or new liquid detection alerts mid-session.
        for port in snapshot.ports {
            let previousOvercurrent = observedOvercurrentCounts[port.id]
            observedOvercurrentCounts[port.id] = port.overcurrentCount
            if hadPriorSnapshot,
               configuration.notifyOnFaults,
               let prev = previousOvercurrent,
               port.overcurrentCount > prev {
                emitFaultHUD(portName: port.displayName, detail: "Overcurrent fault detected on \(port.displayName).")
            }

            if port.isConnected && port.isLiquidDetected {
                if hadPriorSnapshot && configuration.notifyOnFaults && !observedLiquidPorts.contains(port.id) {
                    emitFaultHUD(portName: port.displayName, detail: "Liquid detected in \(port.displayName).")
                }
                observedLiquidPorts.insert(port.id)
            } else {
                observedLiquidPorts.remove(port.id)
            }
        }

        notifyStateChangeIfNeeded()
    }

    // MARK: - Event-Driven Hardware & Power Observers

    private func installHardwareObservers() {
        installPowerSourceObserver()
        installIOKitPortObservers()
    }

    private func removeHardwareObservers() {
        debounceRefreshTask?.cancel()
        debounceRefreshTask = nil

        removePowerSourceObserver()

        for iterator in ioNotificationIterators where iterator != 0 {
            IOObjectRelease(iterator)
        }
        ioNotificationIterators.removeAll()

        if let port = ioNotifyPort {
            IONotificationPortDestroy(port)
            ioNotifyPort = nil
        }
    }

    /// Subscribes to the shared `PowerHardwareMonitor` IOPS notification so AC / charger changes
    /// trigger a debounced USB-C port refresh without a utility-owned run-loop source.
    private func installPowerSourceObserver() {
        guard !isPowerSourceSubscribed else { return }
        isPowerSourceSubscribed = true
        PowerHardwareMonitor.shared.subscribe(id: Self.powerSubscriberID, deliverInitial: false) { [weak self] _ in
            self?.scheduleDebouncedHardwareRefresh(delayMilliseconds: 250)
        }
    }

    private func removePowerSourceObserver() {
        guard isPowerSourceSubscribed else { return }
        isPowerSourceSubscribed = false
        PowerHardwareMonitor.shared.unsubscribe(id: Self.powerSubscriberID)
    }

    private func installIOKitPortObservers() {
        guard ioNotifyPort == nil else { return }
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        IONotificationPortSetDispatchQueue(port, DispatchQueue.main)
        ioNotifyPort = port

        let context = Unmanaged.passUnretained(self).toOpaque()
        let callback: IOServiceMatchingCallback = { rawContext, iterator in
            // Always drain the notification iterator to keep it armed.
            var service = IOIteratorNext(iterator)
            while service != IO_OBJECT_NULL {
                IOObjectRelease(service)
                service = IOIteratorNext(iterator)
            }
            guard let rawContext else { return }
            let utility = Unmanaged<USBCableUtility>.fromOpaque(rawContext).takeUnretainedValue()
            Task { @MainActor [weak utility] in
                utility?.scheduleDebouncedHardwareRefresh(delayMilliseconds: 450)
            }
        }

        let watchedClasses = [
            "IOPortFeaturePowerSource",
            "IOPortTransportComponentCCUSBPDSOPp",
            "IOPortTransportStateUSB3",
            "IOPortTransportStateCIO",
            "IOPortTransportStateDisplayPort"
        ]

        for className in watchedClasses {
            for notificationType in [kIOMatchedNotification, kIOTerminatedNotification] {
                guard let matching = IOServiceMatching(className) else { continue }
                var iterator: io_iterator_t = 0
                let status = IOServiceAddMatchingNotification(
                    port,
                    notificationType,
                    matching,
                    callback,
                    context,
                    &iterator
                )
                if status == KERN_SUCCESS {
                    // Drain initial matches immediately so notifications are armed.
                    var service = IOIteratorNext(iterator)
                    while service != IO_OBJECT_NULL {
                        IOObjectRelease(service)
                        service = IOIteratorNext(iterator)
                    }
                    ioNotificationIterators.append(iterator)
                }
            }
        }
    }

    // MARK: - Sleep / Wake Handling

    private func installSleepWakeObservers() {
        guard willSleepObserver == nil, didWakeObserver == nil else { return }
        let center = NSWorkspace.shared.notificationCenter

        willSleepObserver = center.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleWillSleep()
            }
        }

        didWakeObserver = center.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleDidWake()
            }
        }
    }

    private func removeSleepWakeObservers() {
        let center = NSWorkspace.shared.notificationCenter
        if let willSleepObserver {
            center.removeObserver(willSleepObserver)
            self.willSleepObserver = nil
        }
        if let didWakeObserver {
            center.removeObserver(didWakeObserver)
            self.didWakeObserver = nil
        }
    }

    private func handleWillSleep() {
        isSystemAsleep = true
        stopPollingTimer()
        sampleTask?.cancel()
        sampleTask = nil
        isRefreshing = false
        debounceRefreshTask?.cancel()
        debounceRefreshTask = nil
    }

    private func handleDidWake() {
        isSystemAsleep = false
        reconcilePolling(takeImmediateSampleIfActivating: true)
        if !shouldPoll && configuration.isEnabled {
            sampleNow()
        }
    }

    // MARK: - Persistence

    private func persistConfiguration() {
        configurationStore.save(configuration)
    }

    private func emitFaultHUD(portName: String, detail: String) {
        onHUDEvent?(
            DieuthynoBridgeHUDEvent(
                utilityID: id,
                title: "\(portName) Fault",
                subtitle: detail,
                symbolName: "exclamationmark.triangle.fill",
                accent: .orange,
                duration: 3.0
            )
        )
    }
}
