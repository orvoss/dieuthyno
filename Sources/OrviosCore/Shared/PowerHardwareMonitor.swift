import Foundation
import IOKit
import IOKit.ps
import Observation

/// Unified snapshot of macOS battery & power adapter hardware state read from IOKit.
public struct PowerHardwareSnapshot: Equatable, Sendable {
    public let hasBattery: Bool
    public let percentage: Int
    public let isCharging: Bool
    public let isPluggedIn: Bool
    public let isCharged: Bool
    public let timeToEmptyMinutes: Int?
    public let timeToFullMinutes: Int?
    public let adapterWatts: Int?
    public let batteryWatts: Double?
    public let voltageVolts: Double?
    public let amperageMilliamps: Int?
    public let temperatureCelsius: Double?
    public let cycleCount: Int?
    public let healthPercentage: Int?
    public let isOptimizedBatteryCharging: Bool
    public let timestamp: Date

    public static let empty = PowerHardwareSnapshot(
        hasBattery: false,
        percentage: 0,
        isCharging: false,
        isPluggedIn: false,
        isCharged: false,
        timeToEmptyMinutes: nil,
        timeToFullMinutes: nil,
        adapterWatts: nil,
        batteryWatts: nil,
        voltageVolts: nil,
        amperageMilliamps: nil,
        temperatureCelsius: nil,
        cycleCount: nil,
        healthPercentage: nil,
        isOptimizedBatteryCharging: false,
        timestamp: .distantPast
    )

    public init(
        hasBattery: Bool,
        percentage: Int,
        isCharging: Bool,
        isPluggedIn: Bool,
        isCharged: Bool,
        timeToEmptyMinutes: Int?,
        timeToFullMinutes: Int?,
        adapterWatts: Int?,
        batteryWatts: Double?,
        voltageVolts: Double?,
        amperageMilliamps: Int?,
        temperatureCelsius: Double?,
        cycleCount: Int?,
        healthPercentage: Int?,
        isOptimizedBatteryCharging: Bool,
        timestamp: Date
    ) {
        self.hasBattery = hasBattery
        self.percentage = percentage
        self.isCharging = isCharging
        self.isPluggedIn = isPluggedIn
        self.isCharged = isCharged
        self.timeToEmptyMinutes = timeToEmptyMinutes
        self.timeToFullMinutes = timeToFullMinutes
        self.adapterWatts = adapterWatts
        self.batteryWatts = batteryWatts
        self.voltageVolts = voltageVolts
        self.amperageMilliamps = amperageMilliamps
        self.temperatureCelsius = temperatureCelsius
        self.cycleCount = cycleCount
        self.healthPercentage = healthPercentage
        self.isOptimizedBatteryCharging = isOptimizedBatteryCharging
        self.timestamp = timestamp
    }
}

/// Shared IOKit power-source & `AppleSmartBattery` monitor unifying battery/power notifications
/// across `BatteryLimit`, `SystemTelemetry`, `USBCable`, and `Notch > Battery` into a single
/// `IOPSNotificationCreateRunLoopSource` observer.
@MainActor
@Observable
public final class PowerHardwareMonitor {
    public static let shared = PowerHardwareMonitor()

    public private(set) var snapshot: PowerHardwareSnapshot = .empty

    @ObservationIgnored
    private nonisolated(unsafe) var powerSourceRunLoopSource: CFRunLoopSource?
    @ObservationIgnored
    private var subscribers: [String: @MainActor (PowerHardwareSnapshot) -> Void] = [:]

    private init() {
        self.snapshot = Self.sampleCurrentHardware()
    }

    /// Subscribes to power hardware updates. Starts the single shared IOPS run-loop notification
    /// source when the first subscriber joins and tears it down when the last subscriber leaves.
    public func subscribe(
        id: String,
        deliverInitial: Bool = true,
        onUpdate: @escaping @MainActor (PowerHardwareSnapshot) -> Void
    ) {
        subscribers[id] = onUpdate
        startRunLoopSourceIfNeeded()
        if deliverInitial {
            let latest = refresh()
            onUpdate(latest)
        }
    }

    public func unsubscribe(id: String) {
        subscribers.removeValue(forKey: id)
        if subscribers.isEmpty {
            stopRunLoopSource()
        }
    }

    @discardableResult
    public func refresh() -> PowerHardwareSnapshot {
        let latest = Self.sampleCurrentHardware()
        snapshot = latest
        for handler in subscribers.values {
            handler(latest)
        }
        return latest
    }

    private func startRunLoopSourceIfNeeded() {
        guard powerSourceRunLoopSource == nil else { return }
        let context = Unmanaged.passUnretained(self).toOpaque()
        guard let source = IOPSNotificationCreateRunLoopSource(
            { rawContext in
                guard let rawContext else { return }
                let monitor = Unmanaged<PowerHardwareMonitor>.fromOpaque(rawContext).takeUnretainedValue()
                Task { @MainActor in
                    _ = monitor.refresh()
                }
            },
            context
        )?.takeRetainedValue() else {
            OrviosLog.power.warning("Could not create shared IOPS power source run-loop notification")
            return
        }
        powerSourceRunLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    }

    private func stopRunLoopSource() {
        if let source = powerSourceRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            powerSourceRunLoopSource = nil
        }
    }

    /// Reads combined `IOPSCopyPowerSourcesInfo` + `AppleSmartBattery` IORegistry metrics off-actor safe.
    public nonisolated static func sampleCurrentHardware() -> PowerHardwareSnapshot {
        var hasBattery = false
        var percentage = 0
        var isCharging = false
        var isPluggedIn = false
        var isCharged = false
        var timeToEmpty: Int?
        var timeToFull: Int?
        var adapterWatts: Int?
        var isOptimized = false

        if let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] {
            for source in sources {
                guard let desc = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any] else {
                    continue
                }
                let type = desc[kIOPSTypeKey as String] as? String
                guard type == kIOPSInternalBatteryType as String else { continue }
                hasBattery = true

                let currentCap = desc[kIOPSCurrentCapacityKey as String] as? Int ?? 0
                let maxCap = desc[kIOPSMaxCapacityKey as String] as? Int ?? 100
                percentage = maxCap > 0 ? Int((Double(currentCap) / Double(maxCap) * 100.0).rounded()) : currentCap

                let powerState = desc[kIOPSPowerSourceStateKey as String] as? String
                isPluggedIn = (powerState == kIOPSACPowerValue as String)
                isCharging = (desc[kIOPSIsChargingKey as String] as? NSNumber)?.boolValue ?? false
                isCharged = (desc["Is Charged"] as? NSNumber)?.boolValue ?? false

                if let tte = desc[kIOPSTimeToEmptyKey as String] as? Int, tte > 0 {
                    timeToEmpty = tte
                }
                if let ttf = desc[kIOPSTimeToFullChargeKey as String] as? Int, ttf > 0 {
                    timeToFull = ttf
                }
                if let opt = desc["Optimized Battery Charging Engaged"] as? Bool {
                    isOptimized = opt
                }
            }
        }

        if let adapter = IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any],
           let watts = (adapter["Watts"] as? NSNumber)?.intValue, watts > 0 {
            adapterWatts = watts
        }

        var batteryWatts: Double?
        var voltageVolts: Double?
        var amperageMilliamps: Int?
        var temperatureCelsius: Double?
        var cycleCount: Int?
        var healthPercentage: Int?

        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        if service != IO_OBJECT_NULL {
            defer { IOObjectRelease(service) }
            var unmanagedProps: Unmanaged<CFMutableDictionary>?
            if IORegistryEntryCreateCFProperties(service, &unmanagedProps, kCFAllocatorDefault, 0) == KERN_SUCCESS,
               let props = unmanagedProps?.takeRetainedValue() as? [String: Any] {
                hasBattery = true
                let voltageMV = (props["Voltage"] as? NSNumber)?.doubleValue
                let instantAmpsMA = (props["InstantAmperage"] as? NSNumber)?.intValue
                    ?? (props["Amperage"] as? NSNumber)?.intValue
                if let voltageMV, voltageMV > 0 {
                    voltageVolts = voltageMV / 1000.0
                    if let instantAmpsMA {
                        amperageMilliamps = instantAmpsMA
                        batteryWatts = (voltageMV * Double(instantAmpsMA)) / 1_000_000.0
                    }
                }
                if let tempRaw = (props["Temperature"] as? NSNumber)?.doubleValue, tempRaw > 0 {
                    // AppleSmartBattery reports temperature in centi-degrees Kelvin or Celsius * 100
                    temperatureCelsius = tempRaw > 1000 ? (tempRaw / 100.0) : (tempRaw / 10.0)
                }
                cycleCount = (props["CycleCount"] as? NSNumber)?.intValue
                if let rawMax = (props["AppleRawMaxCapacity"] as? NSNumber)?.doubleValue
                    ?? (props["MaxCapacity"] as? NSNumber)?.doubleValue,
                   let designMax = (props["DesignCapacity"] as? NSNumber)?.doubleValue,
                   designMax > 0 {
                    healthPercentage = min(100, max(0, Int(((rawMax / designMax) * 100.0).rounded())))
                }
                if adapterWatts == nil,
                   let adapterDetails = props["AdapterDetails"] as? [String: Any],
                   let watts = (adapterDetails["Watts"] as? NSNumber)?.intValue, watts > 0 {
                    adapterWatts = watts
                }
            }
        }

        return PowerHardwareSnapshot(
            hasBattery: hasBattery,
            percentage: min(100, max(0, percentage)),
            isCharging: isCharging,
            isPluggedIn: isPluggedIn,
            isCharged: isCharged,
            timeToEmptyMinutes: timeToEmpty,
            timeToFullMinutes: timeToFull,
            adapterWatts: adapterWatts,
            batteryWatts: batteryWatts,
            voltageVolts: voltageVolts,
            amperageMilliamps: amperageMilliamps,
            temperatureCelsius: temperatureCelsius,
            cycleCount: cycleCount,
            healthPercentage: healthPercentage,
            isOptimizedBatteryCharging: isOptimized,
            timestamp: Date()
        )
    }
}
