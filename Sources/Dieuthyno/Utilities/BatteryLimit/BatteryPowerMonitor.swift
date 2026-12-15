import AppKit
import Foundation
import DieuthynoCore

/// Event-driven internal battery monitor backed by the shared `PowerHardwareMonitor` IOPS observer.
/// Zero polling timers: macOS wakes this monitor only when battery percentage or AC adapter state changes.
/// Must be created, started, and stopped on the main thread.
@MainActor
public final class BatteryPowerMonitor {
    public var onSnapshotChanged: ((BatterySnapshot) -> Void)?
    public var onDidWake: (() -> Void)?

    /// Unique per instance so several monitors (Charge Limit, Keep Awake) never clobber each other's
    /// subscription on the shared `PowerHardwareMonitor`.
    private let subscriberID = "battery-limit." + UUID().uuidString
    private nonisolated(unsafe) var isStarted = false
    private nonisolated(unsafe) var wakeObserver: NSObjectProtocol?
    private var lastSnapshot: BatterySnapshot?

    public init() {}

    deinit {
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
        if isStarted {
            let id = subscriberID
            Task { @MainActor in
                PowerHardwareMonitor.shared.unsubscribe(id: id)
            }
        }
    }

    public func start() {
        assert(Thread.isMainThread, "BatteryPowerMonitor.start() must be called on the main thread.")
        guard !isStarted else { return }
        isStarted = true

        PowerHardwareMonitor.shared.subscribe(id: subscriberID, deliverInitial: false) { [weak self] hardware in
            self?.handle(hardware, forceNotify: false)
        }

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.refresh(forceNotify: true)
                self.onDidWake?()
            }
        }

        refresh(forceNotify: true)
    }

    public func stop() {
        if isStarted {
            PowerHardwareMonitor.shared.unsubscribe(id: subscriberID)
            isStarted = false
        }
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
        lastSnapshot = nil
    }

    @discardableResult
    public func refresh(forceNotify: Bool = false) -> BatterySnapshot {
        let snapshot = Self.readCurrentSnapshot()
        publish(snapshot, forceNotify: forceNotify)
        return snapshot
    }

    public nonisolated static func readCurrentSnapshot() -> BatterySnapshot {
        batterySnapshot(from: PowerHardwareMonitor.sampleCurrentHardware())
    }

    private nonisolated static func batterySnapshot(from hardware: PowerHardwareSnapshot) -> BatterySnapshot {
        guard hardware.hasBattery else { return .noBattery }
        return BatterySnapshot(
            hasBattery: true,
            levelPercent: hardware.percentage,
            isPluggedIn: hardware.isPluggedIn,
            isCharging: hardware.isCharging
        )
    }

    private func handle(_ hardware: PowerHardwareSnapshot, forceNotify: Bool) {
        publish(Self.batterySnapshot(from: hardware), forceNotify: forceNotify)
    }

    private func publish(_ snapshot: BatterySnapshot, forceNotify: Bool) {
        if forceNotify || snapshot != lastSnapshot {
            lastSnapshot = snapshot
            onSnapshotChanged?(snapshot)
        }
    }
}
