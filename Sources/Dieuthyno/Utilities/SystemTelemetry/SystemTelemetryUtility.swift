import AppKit
import Foundation
import Observation
import DieuthynoCore
import SwiftUI

@MainActor
@Observable
public final class SystemTelemetryUtility: DieuthynoUtility {
    private static let configStorageKey = "dieuthyno.systemTelemetry.configuration"
    private nonisolated static let powerSubscriberID = "system-telemetry"

    public let descriptor = UtilityDescriptor(
        id: "system-telemetry",
        name: "Power & Telemetry",
        shortName: "Telemetry",
        subtitle: "Live battery wattage, CPU, memory, and network",
        symbolName: "gauge.with.dots.needle.67percent"
    )

    public let requiresAccessibilityPermission = false
    public var onStateChange: (() -> Void)?

    public var configuration: SystemTelemetryConfiguration {
        didSet {
            guard configuration != oldValue else { return }
            persistConfiguration()
            handleConfigurationChange(from: oldValue, to: configuration)
        }
    }

    public private(set) var latestSnapshot: SystemTelemetrySnapshot?
    public private(set) var powerHistory: TelemetryRingBuffer<Double>
    public private(set) var cpuHistory: TelemetryRingBuffer<Double>
    public private(set) var memoryHistory: TelemetryRingBuffer<Double>
    public private(set) var networkDownloadHistory: TelemetryRingBuffer<Double>
    public private(set) var networkUploadHistory: TelemetryRingBuffer<Double>

    public private(set) var isPopoverVisible: Bool = false
    public private(set) var isMenuBarPinned: Bool = false
    public private(set) var isSystemAsleep: Bool = false
    public private(set) var isPollingActive: Bool = false

    private struct ExternalState: Equatable {
        let menuBarTitle: String?
        let menuBarSymbolName: String
        let menuBarImageKey: String?
        let healthState: UtilityHealthState
        let statusLine: String
    }

    @ObservationIgnored
    private let configurationStore: CodableDefaultsStore<SystemTelemetryConfiguration>
    @ObservationIgnored
    private let sampler: SystemTelemetrySampler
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
    private nonisolated(unsafe) var sampleTask: Task<Void, Never>?
    @ObservationIgnored
    private nonisolated(unsafe) var warmupTask: Task<Void, Never>?
    @ObservationIgnored
    private var sampleGeneration: Int = 0
    @ObservationIgnored
    private var pendingBaselineReset: Bool = false
    @ObservationIgnored
    private var lastNotifiedExternalState: ExternalState?
    @ObservationIgnored
    private var isStarted: Bool = false
    @ObservationIgnored
    private var cachedBatteryImage: (key: String, image: NSImage)?

    public var isEnabled: Bool {
        get { configuration.isEnabled }
        set { configuration.isEnabled = newValue }
    }

    public var healthState: UtilityHealthState {
        configuration.isEnabled ? .active : .disabled
    }

    /// Battery state shown by the menu bar icon, or `nil` when the glyph shouldn't be drawn
    /// (utility off, no snapshot yet, or Mac without an internal battery).
    private var batteryGlyphState: (percent: Int, isCharging: Bool, isPluggedIn: Bool)? {
        guard configuration.isEnabled,
              let battery = latestSnapshot?.battery,
              battery.hasBattery,
              let percent = battery.chargePercent
        else { return nil }
        return (percent, battery.isCharging, battery.isPluggedIn)
    }

    public var menuBarImageKey: String? {
        guard let state = batteryGlyphState else { return nil }
        return "systemtelemetry.battery.\(state.percent).\(state.isCharging).\(state.isPluggedIn)"
    }

    public var menuBarImage: NSImage? {
        guard let state = batteryGlyphState, let key = menuBarImageKey else { return nil }
        if let cached = cachedBatteryImage, cached.key == key {
            return cached.image
        }
        let image = BatteryMenuBarIconRenderer.menuBarTemplateImage(
            percent: state.percent,
            isCharging: state.isCharging,
            isPluggedIn: state.isPluggedIn
        )
        cachedBatteryImage = (key, image)
        return image
    }

    public var menuBarTitle: String? {
        guard configuration.isEnabled else { return nil }
        return TelemetryCalculator.menuBarTitle(
            for: latestSnapshot,
            metric: configuration.menuBarMetric
        )
    }

    public var statusLine: String {
        guard configuration.isEnabled else {
            return "Telemetry off"
        }
        guard let snapshot = latestSnapshot else {
            return isPollingActive ? "Sampling…" : "Paused until opened"
        }
        let cpuText = "CPU \(TelemetryCalculator.formatPercent(snapshot.cpu.totalPercent))"
        let ramText = "RAM \(TelemetryCalculator.formatPercent(snapshot.memory.usagePercent))"
        if snapshot.battery.hasBattery, let watts = snapshot.battery.wattage {
            let wattsText = TelemetryCalculator.formatWattage(watts)
            return "\(wattsText) · \(cpuText) · \(ramText)"
        }
        return "\(cpuText) · \(ramText)"
    }

    public init(
        defaults: UserDefaults = .standard,
        sampler: SystemTelemetrySampler? = nil
    ) {
        let configurationStore = CodableDefaultsStore<SystemTelemetryConfiguration>(
            key: Self.configStorageKey,
            defaults: defaults,
            category: "SystemTelemetry"
        )
        self.configurationStore = configurationStore
        self.sampler = sampler ?? SystemTelemetrySampler()
        let loaded = configurationStore.load(default: SystemTelemetryConfiguration())
        self.configuration = loaded
        self.powerHistory = TelemetryRingBuffer<Double>(capacity: loaded.historyCapacity)
        self.cpuHistory = TelemetryRingBuffer<Double>(capacity: loaded.historyCapacity)
        self.memoryHistory = TelemetryRingBuffer<Double>(capacity: loaded.historyCapacity)
        self.networkDownloadHistory = TelemetryRingBuffer<Double>(capacity: loaded.historyCapacity)
        self.networkUploadHistory = TelemetryRingBuffer<Double>(capacity: loaded.historyCapacity)
    }

    deinit {
        pollTimer?.invalidate()
        sampleTask?.cancel()
        warmupTask?.cancel()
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
    }

    // MARK: - DieuthynoUtility

    public func start() {
        guard !isStarted else { return }
        isStarted = true
        installSleepWakeObservers()

        if configuration.isEnabled {
            installPowerSourceObserver()
            if shouldPoll {
                reconcilePolling(takeImmediateSampleIfActivating: true)
            } else {
                // Capture one lightweight baseline snapshot without starting a background timer.
                sampleOnce(allowWarmup: true)
            }
        } else {
            stopPollingTimer(resetBaselines: true)
            notifyStateChangeIfNeeded()
        }
    }

    public func stop() {
        isStarted = false
        stopPollingTimer(resetBaselines: true)
        removePowerSourceObserver()
        removeSleepWakeObservers()
    }

    public func refreshPermissions() {}

    public func makePopoverView(openSettings: @escaping () -> Void) -> AnyView {
        AnyView(
            SystemTelemetryPopoverView(utility: self, openSettings: openSettings)
        )
    }

    public func makeSettingsView() -> AnyView {
        AnyView(
            SystemTelemetrySettingsView(utility: self)
        )
    }

    // MARK: - Low-Energy Visibility & Pinning Controls

    /// Notifies the utility when its popover is shown or dismissed so high-frequency polling
    /// runs only while metrics are actually being viewed (or pinned to the menu bar).
    public func setPopoverVisible(_ visible: Bool) {
        guard visible != isPopoverVisible else { return }
        isPopoverVisible = visible
        reconcilePolling(takeImmediateSampleIfActivating: visible)
    }

    /// Notifies the utility when it is pinned to or unpinned from the macOS menu bar.
    public func setMenuBarPinned(_ pinned: Bool) {
        guard pinned != isMenuBarPinned else { return }
        isMenuBarPinned = pinned
        reconcilePolling(takeImmediateSampleIfActivating: pinned)
    }

    /// Captures a fresh telemetry sample immediately.
    public func refreshNow() {
        guard configuration.isEnabled else { return }
        sampleOnce(allowWarmup: true)
    }

    /// Clears all rolling sparkline history buffers.
    public func clearHistory() {
        powerHistory.removeAll()
        cpuHistory.removeAll()
        memoryHistory.removeAll()
        networkDownloadHistory.removeAll()
        networkUploadHistory.removeAll()
    }

    // MARK: - Private Polling Lifecycle

    private var needsPinnedPolling: Bool {
        isMenuBarPinned
            && configuration.menuBarMetric != .iconOnly
            && !(configuration.menuBarMetric == .powerWatts && latestSnapshot?.battery.hasBattery == false)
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
        from oldValue: SystemTelemetryConfiguration,
        to newValue: SystemTelemetryConfiguration
    ) {
        if newValue.historyCapacity != oldValue.historyCapacity {
            resizeHistoryBuffers(capacity: newValue.historyCapacity)
        }

        if !newValue.isEnabled {
            stopPollingTimer(resetBaselines: true)
            removePowerSourceObserver()
            cachedBatteryImage = nil
            notifyStateChangeIfNeeded()
            return
        }

        let becameEnabled = !oldValue.isEnabled && newValue.isEnabled
        if becameEnabled {
            if isStarted {
                installPowerSourceObserver()
            }
            markBaselinesForReset()
            if !shouldPoll {
                sampleOnce(allowWarmup: true)
                notifyStateChangeIfNeeded()
                return
            }
        }

        reconcilePolling(takeImmediateSampleIfActivating: true)
        notifyStateChangeIfNeeded()
    }

    private func reconcilePolling(takeImmediateSampleIfActivating: Bool) {
        guard shouldPoll else {
            let hadActivePolling = isPollingActive
            stopPollingTimer(resetBaselines: hadActivePolling || !configuration.isEnabled || isSystemAsleep || !isStarted)
            notifyStateChangeIfNeeded()
            return
        }

        let wasPolling = isPollingActive
        let desiredInterval = configuration.refreshIntervalSeconds

        if !wasPolling && takeImmediateSampleIfActivating {
            sampleOnce(allowWarmup: true)
        }

        if !wasPolling || activeTimerInterval != desiredInterval {
            startPollingTimer(interval: desiredInterval)
        }
        notifyStateChangeIfNeeded()
    }

    private func startPollingTimer(interval: Double) {
        stopPollingTimer(resetBaselines: false)

        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.sampleOnce(allowWarmup: true)
            }
        }
        timer.tolerance = min(0.5, interval * 0.15)
        RunLoop.main.add(timer, forMode: .common)

        pollTimer = timer
        activeTimerInterval = interval
        isPollingActive = true
    }

    private func stopPollingTimer(resetBaselines: Bool) {
        pollTimer?.invalidate()
        pollTimer = nil
        activeTimerInterval = nil
        isPollingActive = false
        if resetBaselines {
            markBaselinesForReset()
        }
    }

    private func markBaselinesForReset() {
        pendingBaselineReset = true
        sampleGeneration &+= 1
        sampleTask?.cancel()
        sampleTask = nil
        warmupTask?.cancel()
        warmupTask = nil
    }

    private func sampleOnce(allowWarmup: Bool) {
        guard configuration.isEnabled, !isSystemAsleep else { return }

        warmupTask?.cancel()
        warmupTask = nil
        sampleTask?.cancel()
        sampleGeneration &+= 1
        let generation = sampleGeneration
        let shouldReset = pendingBaselineReset
        let maxBaselineGap = max(15.0, configuration.refreshIntervalSeconds * 3.0)
        let sampler = self.sampler

        sampleTask = Task { @MainActor [weak self] in
            let result = await sampler.sampleResult(
                now: Date(),
                maxBaselineGap: maxBaselineGap,
                resetBaseline: shouldReset
            )
            guard !Task.isCancelled,
                  let self,
                  generation == self.sampleGeneration,
                  self.configuration.isEnabled,
                  !self.isSystemAsleep
            else {
                return
            }

            self.sampleTask = nil
            self.pendingBaselineReset = false
            self.applySampleResult(result, allowWarmup: allowWarmup)
        }
    }

    func applySampleResult(
        _ result: SystemTelemetrySampler.SampleResult,
        allowWarmup: Bool
    ) {
        let snapshot = result.snapshot
        latestSnapshot = snapshot

        if snapshot.battery.hasBattery, let watts = snapshot.battery.wattage {
            powerHistory.append(watts)
        }
        memoryHistory.append(snapshot.memory.usagePercent)

        // Avoid appending synthetic cold-start 0 points before delta baselines are warm.
        if result.hasValidCPUDelta {
            cpuHistory.append(snapshot.cpu.totalPercent)
        }
        if result.hasValidNetworkDelta {
            networkDownloadHistory.append(snapshot.network.downloadBytesPerSecond)
            networkUploadHistory.append(snapshot.network.uploadBytesPerSecond)
        }

        // Stop pinned polling immediately if this Mac has no battery and powerWatts is selected.
        if isPollingActive && !shouldPoll {
            stopPollingTimer(resetBaselines: true)
        } else if allowWarmup && result.needsWarmupSample {
            scheduleWarmupSample()
        }

        notifyStateChangeIfNeeded()
    }

    private func scheduleWarmupSample() {
        warmupTask?.cancel()
        warmupTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(300))
            } catch {
                return
            }
            guard !Task.isCancelled,
                  let self,
                  self.configuration.isEnabled,
                  !self.isSystemAsleep
            else {
                return
            }
            self.warmupTask = nil
            self.sampleOnce(allowWarmup: false)
        }
    }

    private func resizeHistoryBuffers(capacity: Int) {
        powerHistory = powerHistory.resized(capacity: capacity)
        cpuHistory = cpuHistory.resized(capacity: capacity)
        memoryHistory = memoryHistory.resized(capacity: capacity)
        networkDownloadHistory = networkDownloadHistory.resized(capacity: capacity)
        networkUploadHistory = networkUploadHistory.resized(capacity: capacity)
    }

    // MARK: - Event-Driven Power Source Observer

    /// Subscribes to the shared `PowerHardwareMonitor` IOPS notification so battery percentage
    /// and charging/AC state in the menu bar icon stay live even when timer polling is paused.
    private func installPowerSourceObserver() {
        guard !isPowerSourceSubscribed else { return }
        isPowerSourceSubscribed = true
        PowerHardwareMonitor.shared.subscribe(id: Self.powerSubscriberID, deliverInitial: false) { [weak self] hardware in
            self?.handlePowerHardwareUpdate(hardware)
        }
    }

    private func removePowerSourceObserver() {
        guard isPowerSourceSubscribed else { return }
        isPowerSourceSubscribed = false
        PowerHardwareMonitor.shared.unsubscribe(id: Self.powerSubscriberID)
    }

    private func handlePowerHardwareUpdate(_ hardware: PowerHardwareSnapshot) {
        guard isStarted, configuration.isEnabled, !isSystemAsleep else { return }
        let battery = SystemTelemetrySampler.batteryTelemetry(from: hardware)
        if let existing = latestSnapshot {
            latestSnapshot = SystemTelemetrySnapshot(
                timestamp: hardware.timestamp,
                battery: battery,
                cpu: existing.cpu,
                memory: existing.memory,
                network: existing.network
            )
            if isPollingActive && !shouldPoll {
                stopPollingTimer(resetBaselines: true)
            }
            notifyStateChangeIfNeeded()
        } else if sampleTask == nil {
            sampleOnce(allowWarmup: true)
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
        stopPollingTimer(resetBaselines: true)
    }

    private func handleDidWake() {
        isSystemAsleep = false
        markBaselinesForReset()
        reconcilePolling(takeImmediateSampleIfActivating: true)
        if !shouldPoll && configuration.isEnabled {
            sampleOnce(allowWarmup: true)
        }
    }

    // MARK: - Persistence

    private func persistConfiguration() {
        configurationStore.save(configuration)
    }
}
