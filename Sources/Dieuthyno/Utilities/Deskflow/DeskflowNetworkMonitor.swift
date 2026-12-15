import AppKit
import CoreLocation
import CoreWLAN
import Foundation
import Network
import DieuthynoCore

/// macOS Location Services authorization state required by macOS 14+ to read Wi-Fi SSIDs.
public enum DeskflowLocationAuthorization: Equatable, Sendable {
    case notDetermined
    case authorized
    case denied
    case restricted

    public var isAuthorized: Bool {
        self == .authorized
    }

    public var displayName: String {
        switch self {
        case .notDetermined:
            return "Not Requested"
        case .authorized:
            return "Allowed"
        case .denied:
            return "Denied"
        case .restricted:
            return "Restricted"
        }
    }
}

/// Event-driven, zero-polling Wi-Fi SSID monitor built on CoreWLAN (`CWEventDelegate`),
/// `NWPathMonitor`, `NSWorkspace.didWakeNotification`, and CoreLocation authorization.
/// Never starts GPS or continuous location updates.
@MainActor
public final class DeskflowNetworkMonitor: NSObject, CWEventDelegate, CLLocationManagerDelegate {
    public private(set) var locationAuthorization: DeskflowLocationAuthorization = .notDetermined
    public private(set) var currentObservation: DeskflowWiFiObservation = .permissionRequired
    public private(set) var isMonitoring: Bool = false

    /// Called on the main actor whenever the Wi-Fi SSID or Location authorization changes.
    public var onObservationChanged: ((DeskflowWiFiObservation, DeskflowLocationAuthorization) -> Void)?
    /// Called on the main actor when macOS wakes from sleep so callers can defer auto-quit
    /// deadlines until Wi-Fi finishes re-associating.
    public var onDidWake: (() -> Void)?

    private nonisolated(unsafe) var locationManager: CLLocationManager?
    private nonisolated(unsafe) var pathMonitor: NWPathMonitor?
    private nonisolated(unsafe) var wakeObserver: NSObjectProtocol?
    private nonisolated(unsafe) var debounceTask: Task<Void, Never>?
    private nonisolated(unsafe) var probeTask: Task<Void, Never>?
    private nonisolated(unsafe) var isCoreWLANRegistered: Bool = false

    private let pathQueue = DispatchQueue(
        label: "com.orvoss.dieuthyno.deskflow.network-monitor",
        qos: .utility
    )

    public override init() {
        super.init()
    }

    deinit {
        debounceTask?.cancel()
        probeTask?.cancel()
        pathMonitor?.cancel()
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
        if isCoreWLANRegistered {
            let client = CWWiFiClient.shared()
            try? client.stopMonitoringEvent(with: .ssidDidChange)
            try? client.stopMonitoringEvent(with: .linkDidChange)
            try? client.stopMonitoringEvent(with: .powerDidChange)
            if (client.delegate as AnyObject?) === self {
                client.delegate = nil
            }
        }
        locationManager?.delegate = nil
    }

    // MARK: - Lifecycle

    /// Begins event-driven monitoring of Wi-Fi SSID/link/power changes, network path changes,
    /// and system wake notifications. Zero periodic timers are started.
    public func startMonitoring() {
        ensureLocationManager()
        updateLocationAuthorizationFromManager()

        guard !isMonitoring else {
            refreshNow()
            return
        }
        isMonitoring = true

        installCoreWLANEvents()
        installPathMonitor()
        installWakeObserver()
        runProbe(notifyEvenIfUnchanged: true)
    }

    /// Stops all Wi-Fi, network path, and wake observers so monitoring uses zero resources.
    public func stopMonitoring() {
        isMonitoring = false
        debounceTask?.cancel()
        debounceTask = nil
        probeTask?.cancel()
        probeTask = nil

        removeCoreWLANEvents()
        removePathMonitor()
        removeWakeObserver()
    }

    /// Performs a one-shot, non-blocking refresh of Location authorization and current Wi-Fi SSID
    /// (used when Settings opens or the user clicks Refresh, even if monitoring is stopped).
    public func refreshNow() {
        ensureLocationManager()
        updateLocationAuthorizationFromManager()
        runProbe(notifyEvenIfUnchanged: false)
    }

    /// Asynchronously probes the live Wi-Fi SSID off the main thread and updates cached state.
    /// Used right at the auto-quit deadline to guarantee ground-truth Wi-Fi state before quitting.
    public func probeCurrentObservation() async -> DeskflowWiFiObservation {
        ensureLocationManager()
        updateLocationAuthorizationFromManager()

        let auth = locationAuthorization
        guard auth.isAuthorized else {
            currentObservation = .permissionRequired
            return .permissionRequired
        }

        let ssid = await Task.detached(priority: .utility) {
            Self.readCurrentWiFiSSIDSync()
        }.value

        let latestAuth = locationAuthorization
        let observation: DeskflowWiFiObservation
        if !latestAuth.isAuthorized {
            observation = .permissionRequired
        } else if let ssid, !ssid.isEmpty {
            observation = .connected(ssid: ssid)
        } else {
            observation = .disconnected
        }

        currentObservation = observation
        return observation
    }

    /// Requests macOS Location Services authorization so CoreWLAN can read Wi-Fi SSIDs.
    /// Never calls `startUpdatingLocation()`; if already denied, opens System Settings directly.
    public func requestLocationPermission() {
        let manager = ensureLocationManager()
        updateLocationAuthorizationFromManager()

        switch locationAuthorization {
        case .notDetermined:
            NSApp.activate(ignoringOtherApps: true)
            manager.requestAlwaysAuthorization()
        case .denied, .restricted:
            openLocationSettings()
        case .authorized:
            runProbe(notifyEvenIfUnchanged: true)
        }
    }

    /// Opens macOS System Settings directly to Privacy & Security → Location Services.
    public func openLocationSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices") else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    // MARK: - CWEventDelegate (invoked on CoreWLAN background queue)

    public nonisolated func ssidDidChangeForWiFiInterface(withName interfaceName: String) {
        Task { @MainActor [weak self] in
            self?.scheduleDebouncedRefresh(delay: .milliseconds(500))
        }
    }

    public nonisolated func linkDidChangeForWiFiInterface(withName interfaceName: String) {
        Task { @MainActor [weak self] in
            self?.scheduleDebouncedRefresh(delay: .milliseconds(700))
        }
    }

    public nonisolated func powerStateDidChangeForWiFiInterface(withName interfaceName: String) {
        Task { @MainActor [weak self] in
            self?.scheduleDebouncedRefresh(delay: .milliseconds(500))
        }
    }

    // MARK: - CLLocationManagerDelegate

    public nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.updateLocationAuthorizationFromManager()
            self.runProbe(notifyEvenIfUnchanged: true)
        }
    }

    // MARK: - Private Setup & Probing

    @discardableResult
    private func ensureLocationManager() -> CLLocationManager {
        if let existing = locationManager {
            return existing
        }
        let manager = CLLocationManager()
        manager.delegate = self
        locationManager = manager
        return manager
    }

    private func updateLocationAuthorizationFromManager() {
        guard let manager = locationManager else {
            locationAuthorization = .notDetermined
            return
        }
        locationAuthorization = Self.mapAuthorization(manager.authorizationStatus)
    }

    private func installCoreWLANEvents() {
        guard !isCoreWLANRegistered else { return }
        let client = CWWiFiClient.shared()
        client.delegate = self
        try? client.startMonitoringEvent(with: .ssidDidChange)
        try? client.startMonitoringEvent(with: .linkDidChange)
        try? client.startMonitoringEvent(with: .powerDidChange)
        isCoreWLANRegistered = true
    }

    private func removeCoreWLANEvents() {
        guard isCoreWLANRegistered else { return }
        isCoreWLANRegistered = false
        let client = CWWiFiClient.shared()
        try? client.stopMonitoringEvent(with: .ssidDidChange)
        try? client.stopMonitoringEvent(with: .linkDidChange)
        try? client.stopMonitoringEvent(with: .powerDidChange)
        if (client.delegate as AnyObject?) === self {
            client.delegate = nil
        }
    }

    private func installPathMonitor() {
        guard pathMonitor == nil else { return }
        let monitor = NWPathMonitor(requiredInterfaceType: .wifi)
        monitor.pathUpdateHandler = { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.scheduleDebouncedRefresh(delay: .milliseconds(800))
            }
        }
        monitor.start(queue: pathQueue)
        pathMonitor = monitor
    }

    private func removePathMonitor() {
        pathMonitor?.cancel()
        pathMonitor = nil
    }

    private func installWakeObserver() {
        guard wakeObserver == nil else { return }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.onDidWake?()
                // Allow a brief window after wake for Wi-Fi to re-associate before evaluating.
                self?.scheduleDebouncedRefresh(delay: .milliseconds(2500))
            }
        }
    }

    private func removeWakeObserver() {
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
    }

    private func scheduleDebouncedRefresh(delay: Duration) {
        debounceTask?.cancel()
        debounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.debounceTask = nil
            self.runProbe(notifyEvenIfUnchanged: true)
        }
    }

    private func runProbe(notifyEvenIfUnchanged: Bool) {
        let auth = locationAuthorization
        probeTask?.cancel()

        guard auth.isAuthorized else {
            let previousObs = currentObservation
            currentObservation = .permissionRequired
            if notifyEvenIfUnchanged || previousObs != .permissionRequired {
                onObservationChanged?(.permissionRequired, auth)
            }
            return
        }

        probeTask = Task { @MainActor [weak self] in
            let ssid = await Task.detached(priority: .utility) {
                Self.readCurrentWiFiSSIDSync()
            }.value
            guard !Task.isCancelled, let self else { return }
            self.probeTask = nil

            let latestAuth = self.locationAuthorization
            let newObservation: DeskflowWiFiObservation
            if !latestAuth.isAuthorized {
                newObservation = .permissionRequired
            } else if let ssid, !ssid.isEmpty {
                newObservation = .connected(ssid: ssid)
            } else {
                newObservation = .disconnected
            }

            let changed = newObservation != self.currentObservation
            self.currentObservation = newObservation
            if notifyEvenIfUnchanged || changed {
                self.onObservationChanged?(newObservation, latestAuth)
            }
        }
    }

    private nonisolated static func readCurrentWiFiSSIDSync() -> String? {
        let client = CWWiFiClient.shared()
        if let primarySSID = client.interface()?.ssid()?.trimmingCharacters(in: .whitespacesAndNewlines),
           !primarySSID.isEmpty {
            return primarySSID
        }
        if let interfaces = client.interfaces() {
            for iface in interfaces {
                if let ssid = iface.ssid()?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !ssid.isEmpty {
                    return ssid
                }
            }
        }
        return nil
    }

    private nonisolated static func mapAuthorization(_ status: CLAuthorizationStatus) -> DeskflowLocationAuthorization {
        switch status {
        case .authorizedAlways:
            return .authorized
        case .denied:
            return .denied
        case .restricted:
            return .restricted
        case .notDetermined:
            return .notDetermined
        @unknown default:
            return .denied
        }
    }
}
