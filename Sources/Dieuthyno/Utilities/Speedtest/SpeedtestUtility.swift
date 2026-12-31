import Foundation
import Observation
import DieuthynoCore
import SwiftUI

@MainActor
@Observable
public final class SpeedtestUtility: DieuthynoUtility {
    private static let configStorageKey = "dieuthyno.utility.speedtest.configuration"
    private static let historyStorageKey = "dieuthyno.utility.speedtest.history"

    /// Minimum gap between `onStateChange` calls while download progress streams in.
    private static let streamingNotifyIntervalSeconds = 0.2

    public let descriptor = UtilityDescriptor(
        id: "speedtest",
        name: "Speedtest",
        shortName: "Speed",
        subtitle: "Measure current download speed on demand",
        symbolName: "speedometer"
    )

    public let requiresAccessibilityPermission = false
    public var onStateChange: (() -> Void)?
    @ObservationIgnored
    public var onHUDEvent: ((DieuthynoBridgeHUDEvent) -> Void)?

    public var configuration: SpeedtestConfiguration {
        didSet {
            guard configuration != oldValue else { return }
            persistConfiguration()
            if configuration.isEnabled != oldValue.isEnabled || configuration.runShortcut != oldValue.runShortcut {
                reconcileHotkey()
            }
            if !configuration.isEnabled {
                cancelTest()
            }
            notifyStateChange()
        }
    }

    public private(set) var phase: SpeedtestPhase = .idle
    public private(set) var liveLatencyMilliseconds: Double?
    public private(set) var history: SpeedtestHistory
    public private(set) var hotkeyRegistrationFailed: Bool = false

    @ObservationIgnored
    private let configStore: CodableDefaultsStore<SpeedtestConfiguration>
    @ObservationIgnored
    private let historyStore: CodableDefaultsStore<SpeedtestHistory>
    @ObservationIgnored
    private let runner = SpeedtestRunner()
    @ObservationIgnored
    private let hotkeyManager = GlobalHotkeyManager()
    @ObservationIgnored
    private var lastNotifyUptime: Double = 0

    public var isEnabled: Bool {
        get { configuration.isEnabled }
        set { configuration.isEnabled = newValue }
    }

    public var isRunning: Bool {
        phase.isRunning
    }

    public var latestResult: SpeedtestResult? {
        history.latest
    }

    /// A failed test is shown inline in the popover rather than turning the whole utility orange,
    /// so an offline Mac doesn't flag the hub icon.
    public var healthState: UtilityHealthState {
        configuration.isEnabled ? .active : .disabled
    }

    public var menuBarTitle: String? {
        guard configuration.isEnabled, configuration.showSpeedInMenuBarWhenPinned else { return nil }
        switch phase {
        case .downloading(_, let bitsPerSecond):
            guard bitsPerSecond > 0 else { return "…" }
            return configuration.unit.compactReadout(bitsPerSecond: bitsPerSecond)
        case .measuringLatency:
            return "…"
        case .idle, .completed, .failed:
            guard let latestResult else { return nil }
            return configuration.unit.compactReadout(bitsPerSecond: latestResult.downloadBitsPerSecond)
        }
    }

    public var directActionLabel: String? {
        isEnabled ? (isRunning ? "Stop" : "Run") : nil
    }

    public var isBusy: Bool { isRunning }

    public var statusLine: String {
        guard configuration.isEnabled else {
            return "Speedtest off"
        }
        switch phase {
        case .measuringLatency:
            return "Measuring latency…"
        case .downloading(let progress, _):
            let percent = Int((min(max(progress, 0), 1) * 100).rounded())
            return "Downloading · \(percent)%"
        case .failed:
            return "Last test failed"
        case .idle, .completed:
            if let latestResult {
                let speed = configuration.unit.fullReadout(bitsPerSecond: latestResult.downloadBitsPerSecond)
                return "\(speed) · Last test"
            }
            return "Ready to test"
        }
    }

    public init(defaults: UserDefaults = .standard) {
        let configStore = CodableDefaultsStore<SpeedtestConfiguration>(
            key: Self.configStorageKey,
            defaults: defaults,
            category: "Speedtest"
        )
        let historyStore = CodableDefaultsStore<SpeedtestHistory>(
            key: Self.historyStorageKey,
            defaults: defaults,
            category: "Speedtest"
        )
        self.configStore = configStore
        self.historyStore = historyStore
        self.configuration = configStore.load(default: SpeedtestConfiguration())
        self.history = historyStore.load(default: SpeedtestHistory())

        self.hotkeyManager.onHotKeyPressed = { [weak self] in
            guard let self else { return }
            let wasRunning = self.isRunning
            self.performDirectAction()
            let isNowRunning = self.isRunning
            if isNowRunning != wasRunning {
                self.onHUDEvent?(DieuthynoBridgePolicy.hudEventForSpeedtestState(isRunning: isNowRunning))
            }
        }
    }

    public func start() {
        reconcileHotkey()
        notifyStateChange()
    }

    public func stop() {
        cancelTest()
        hotkeyManager.unregister()
    }

    public func refreshPermissions() {}

    /// Starts a test, or cancels the one in progress. Used by the global shortcut.
    public func performDirectAction() {
        toggleRun()
    }

    public func toggleRun() {
        if isRunning {
            cancelTest()
        } else {
            runTest()
        }
    }

    public func runTest() {
        guard configuration.isEnabled, !isRunning else { return }

        guard let downloadURL = configuration.downloadURL() else {
            phase = .failed("The custom test URL isn't a valid web address.")
            notifyStateChange()
            return
        }

        let request = SpeedtestRunner.Request(
            downloadURL: downloadURL,
            latencyURL: configuration.latencyURL(),
            latencyUsesHead: configuration.latencyProbeUsesHead,
            targetBytes: configuration.downloadBytes,
            measureLatency: configuration.measureLatency
        )

        // Show activity immediately, before the runner's first callback.
        liveLatencyMilliseconds = nil
        phase = configuration.measureLatency
            ? .measuringLatency
            : .downloading(progress: 0, currentBitsPerSecond: 0)
        notifyStateChange()

        runner.start(
            request: request,
            onLatencyMeasured: { [weak self] latency in
                self?.liveLatencyMilliseconds = latency
            },
            onPhase: { [weak self] newPhase in
                self?.handle(newPhase)
            }
        )
    }

    /// Stops the running test quietly: no error banner, and the previous result stays available.
    public func cancelTest() {
        runner.cancel()
        liveLatencyMilliseconds = nil
        guard phase.isRunning else { return }
        phase = .idle
        notifyStateChange()
    }

    public func clearHistory() {
        history.clear()
        persistHistory()
        if case .completed = phase {
            phase = .idle
        }
        notifyStateChange()
    }

    public func resetCustomEndpoint() {
        configuration.customEndpointURL = ""
    }

    public func makePopoverView(openSettings: @escaping () -> Void) -> AnyView {
        AnyView(
            SpeedtestPopoverView(utility: self, openSettings: openSettings)
        )
    }

    public func makeSettingsView() -> AnyView {
        AnyView(
            SpeedtestSettingsView(utility: self)
        )
    }

    // MARK: - Private

    private func handle(_ newPhase: SpeedtestPhase) {
        phase = newPhase
        switch newPhase {
        case .downloading:
            notifyStateChange(throttled: true)
        case .completed(let result):
            liveLatencyMilliseconds = nil
            history.add(result)
            persistHistory()
            let readout = configuration.unit.compactReadout(bitsPerSecond: result.downloadBitsPerSecond)
            onHUDEvent?(
                DieuthynoBridgePolicy.hudEventForSpeedtestComplete(
                    speedText: readout,
                    latencyMs: result.latencyMilliseconds
                )
            )
            notifyStateChange()
        case .idle, .failed:
            liveLatencyMilliseconds = nil
            notifyStateChange()
        case .measuringLatency:
            notifyStateChange()
        }
    }

    private func notifyStateChange(throttled: Bool = false) {
        let now = ProcessInfo.processInfo.systemUptime
        if throttled, now - lastNotifyUptime < Self.streamingNotifyIntervalSeconds {
            return
        }
        lastNotifyUptime = now
        onStateChange?()
    }

    private func reconcileHotkey() {
        let shortcut = configuration.isEnabled ? configuration.runShortcut : nil
        let succeeded = hotkeyManager.register(shortcut)
        hotkeyRegistrationFailed = !succeeded && shortcut != nil
    }

    private func persistConfiguration() {
        configStore.save(configuration)
    }

    private func persistHistory() {
        historyStore.save(history)
    }
}

// MARK: - Shortcuts

public extension SpeedtestUtility {
    var settingsShortcuts: [UtilityShortcut] {
        [
            UtilityShortcut(
                id: hotkeyManager.bindingID,
                title: "Run Speedtest",
                shortcut: Binding(
                    get: { self.configuration.runShortcut },
                    set: { self.configuration.runShortcut = $0 }
                ),
                registrationFailed: hotkeyRegistrationFailed
            )
        ]
    }
}
