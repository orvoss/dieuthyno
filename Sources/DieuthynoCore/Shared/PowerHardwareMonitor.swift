import Foundation
import IOKit
import IOKit.ps
import Observation

/// Unified snapshot of macOS battery & power adapter hardware state read from IOKit.
public struct PowerHardwareSnapshot: Equatable, Sendable {
    public let hasBattery: Bool
    /// Charge level `0...100` (IOPS `CurrentCapacity / MaxCapacity`).
    public let percentage: Int
    public let isCharging: Bool
    public let isPluggedIn: Bool
    public let isCharged: Bool
    /// Minutes until empty (`AvgTimeToEmpty`, IOPS fallback), or `nil` when unknown (`>= 65535` / negative).
    public let timeToEmptyMinutes: Int?
    /// Minutes until full (`AvgTimeToFull`, IOPS fallback), or `nil` when unknown (`>= 65535` / negative).
    public let timeToFullMinutes: Int?
    public let adapterWatts: Int?
    /// Signed battery power in watts: positive when charging, negative when discharging.
    public let batteryWatts: Double?
    public let voltageVolts: Double?
    /// Signed battery current in milliamps (positive when charging, negative when discharging).
    public let amperageMilliamps: Int?
    public let temperatureCelsius: Double?
    public let cycleCount: Int?
    public let healthPercentage: Int?
    public let isOptimizedBatteryCharging: Bool
    public let timestamp: Date

    /// Battery voltage in millivolts (`AppleSmartBattery` `Voltage`).
    public let voltageMillivolts: Int?
    /// Factory design capacity in mAh (`DesignCapacity`).
    public let designCapacityMah: Int?
    /// Effective full-charge capacity in mAh (`AppleRawMaxCapacity` / `NominalChargeCapacity`).
    public let maxCapacityMah: Int?
    /// Raw IOPS `CurrentCapacity` (a percentage on Apple Silicon).
    public let currentCapacity: Int?
    /// Raw IOPS `MaxCapacity` (`100` on Apple Silicon).
    public let maxCapacity: Int?
    /// Whether macOS Low Power Mode is enabled (`ProcessInfo.isLowPowerModeEnabled`).
    public let isInLowPowerMode: Bool

    /// Minutes remaining in the current direction: time to full while charging, time to empty on battery,
    /// `nil` while idle on AC.
    public var timeRemainingMinutes: Int? {
        if isCharging { return timeToFullMinutes }
        if !isPluggedIn { return timeToEmptyMinutes }
        return nil
    }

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
        timestamp: Date,
        voltageMillivolts: Int? = nil,
        designCapacityMah: Int? = nil,
        maxCapacityMah: Int? = nil,
        currentCapacity: Int? = nil,
        maxCapacity: Int? = nil,
        isInLowPowerMode: Bool = false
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
        self.voltageMillivolts = voltageMillivolts
        self.designCapacityMah = designCapacityMah
        self.maxCapacityMah = maxCapacityMah
        self.currentCapacity = currentCapacity
        self.maxCapacity = maxCapacity
        self.isInLowPowerMode = isInLowPowerMode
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
    /// Re-subscribing with an existing `id` replaces that subscriber's handler.
    /// When `deliverInitial` is `true`, only the new subscriber receives a fresh reading immediately.
    public func subscribe(
        id: String,
        deliverInitial: Bool = true,
        onUpdate: @escaping @MainActor (PowerHardwareSnapshot) -> Void
    ) {
        subscribers[id] = onUpdate
        startRunLoopSourceIfNeeded()
        if deliverInitial {
            let latest = Self.sampleCurrentHardware()
            snapshot = latest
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
            DieuthynoLog.power.warning("Could not create shared IOPS power source run-loop notification")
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

    // MARK: - Sampling

    private struct IOPSReading {
        var hasBattery = false
        var percentage: Int?
        var isPluggedIn = false
        var isCharging = false
        var isCharged = false
        var timeToEmpty: Int?
        var timeToFull: Int?
        var isOptimized = false
        var currentCapacity: Int?
        var maxCapacity: Int?
    }

    /// Reads combined `IOPSCopyPowerSourcesInfo` + `AppleSmartBattery` IORegistry metrics off-actor safe.
    ///
    /// `AppleSmartBattery` is authoritative for plug / charge state, current, voltage, temperature,
    /// capacities and time estimates; IOPS supplies the user-visible charge percentage and fills any gaps.
    public nonisolated static func sampleCurrentHardware() -> PowerHardwareSnapshot {
        let iops = readIOPowerSources()
        let props = readAppleSmartBatteryProperties()

        let installed = boolValue(props?["BatteryInstalled"])
        if installed == false || (props == nil && !iops.hasBattery) {
            return PowerHardwareSnapshot(
                hasBattery: false,
                percentage: 0,
                isCharging: false,
                isPluggedIn: true,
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
                timestamp: Date(),
                isInLowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled
            )
        }

        let isPluggedIn = boolValue(props?["ExternalConnected"]) ?? iops.isPluggedIn
        let isCharging = boolValue(props?["IsCharging"]) ?? iops.isCharging
        let isCharged = iops.isCharged || (boolValue(props?["FullyCharged"]) ?? false)

        let percentage = iops.percentage ?? props.flatMap(chargePercent(from:)) ?? 0

        // Time estimates: `AvgTime*` first, `TimeRemaining` only in its matching direction, then IOPS.
        let timeToFull = validMinutes(intValue(props?["AvgTimeToFull"]))
            ?? (isCharging ? validMinutes(intValue(props?["TimeRemaining"])) : nil)
            ?? validMinutes(iops.timeToFull)
        let timeToEmpty = validMinutes(intValue(props?["AvgTimeToEmpty"]))
            ?? (!isCharging && !isPluggedIn ? validMinutes(intValue(props?["TimeRemaining"])) : nil)
            ?? validMinutes(iops.timeToEmpty)

        var batteryWatts: Double?
        var voltageMillivolts: Int?
        var voltageVolts: Double?
        var amperageMilliamps: Int?
        var temperatureCelsius: Double?
        var cycleCount: Int?
        var healthPercentage: Int?
        var designCapacity: Int?
        var effectiveMaxCapacity: Int?
        var adapterWatts: Int?

        if let props {
            if let voltage = intValue(props["Voltage"]), voltage > 0 {
                voltageMillivolts = voltage
                voltageVolts = Double(voltage) / 1000.0
            }

            // Negative discharge current is stored as a 64-bit two's-complement unsigned value.
            if let rawAmperage = (props["InstantAmperage"] as? NSNumber) ?? (props["Amperage"] as? NSNumber) {
                let signed = TelemetryCalculator.signedMilliamps(fromRawUnsigned: rawAmperage.uint64Value)
                amperageMilliamps = signed
                if let voltageMillivolts {
                    batteryWatts = TelemetryCalculator.batteryWattage(
                        voltageMillivolts: voltageMillivolts,
                        amperageMilliamps: signed
                    )
                }
            }

            // `Temperature` is reported in hundredths of a degree Celsius (e.g. 3145 -> 31.45 °C).
            temperatureCelsius = intValue(props["Temperature"]).flatMap {
                TelemetryCalculator.batteryTemperatureCelsius(rawCentiDegrees: $0)
            }

            cycleCount = intValue(props["CycleCount"])
            designCapacity = intValue(props["DesignCapacity"])

            // Apple Silicon normalizes `MaxCapacity` to 100 (percent); `AppleRawMaxCapacity` holds real mAh.
            let rawMax = intValue(props["AppleRawMaxCapacity"]) ?? intValue(props["NominalChargeCapacity"])
            let legacyMax = intValue(props["MaxCapacity"])
            if let rawMax, rawMax > 0 {
                effectiveMaxCapacity = rawMax
            } else if let legacyMax, legacyMax > 0,
                      let design = designCapacity,
                      !(design > 200 && legacyMax <= 100) {
                effectiveMaxCapacity = legacyMax
            }
            if let maxCap = effectiveMaxCapacity, let design = designCapacity,
               let health = TelemetryCalculator.batteryHealthPercent(maxCapacity: maxCap, designCapacity: design) {
                healthPercentage = Int(health.rounded())
            }

            if isPluggedIn,
               let adapterDetails = props["AdapterDetails"] as? [String: Any],
               let watts = intValue(adapterDetails["Watts"]), watts > 0 {
                adapterWatts = watts
            }
        }

        if isPluggedIn, adapterWatts == nil,
           let adapter = IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any],
           let watts = intValue(adapter["Watts"]), watts > 0 {
            adapterWatts = watts
        }

        return PowerHardwareSnapshot(
            hasBattery: true,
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
            isOptimizedBatteryCharging: iops.isOptimized,
            timestamp: Date(),
            voltageMillivolts: voltageMillivolts,
            designCapacityMah: designCapacity,
            maxCapacityMah: effectiveMaxCapacity,
            currentCapacity: iops.currentCapacity,
            maxCapacity: iops.maxCapacity,
            isInLowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled
        )
    }

    private nonisolated static func readIOPowerSources() -> IOPSReading {
        var reading = IOPSReading()
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else {
            return reading
        }

        for source in sources {
            guard let desc = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  (desc[kIOPSTypeKey as String] as? String) == kIOPSInternalBatteryType as String
            else {
                continue
            }
            reading.hasBattery = true

            let current = (desc[kIOPSCurrentCapacityKey as String] as? NSNumber)?.doubleValue
            let maximum = (desc[kIOPSMaxCapacityKey as String] as? NSNumber)?.doubleValue
            reading.currentCapacity = current.map { Int($0.rounded()) }
            reading.maxCapacity = maximum.map { Int($0.rounded()) }
            if let current, let maximum, maximum > 0 {
                reading.percentage = Int(((current / maximum) * 100.0).rounded())
            } else if let current {
                reading.percentage = Int(current.rounded())
            }

            let powerState = desc[kIOPSPowerSourceStateKey as String] as? String
            reading.isPluggedIn = (powerState == kIOPSACPowerValue as String)
            reading.isCharging = boolValue(desc[kIOPSIsChargingKey as String]) ?? false
            reading.isCharged = boolValue(desc["Is Charged"]) ?? false
            reading.timeToEmpty = intValue(desc[kIOPSTimeToEmptyKey as String])
            reading.timeToFull = intValue(desc[kIOPSTimeToFullChargeKey as String])
            reading.isOptimized = boolValue(desc["Optimized Battery Charging Engaged"]) ?? false
            break
        }
        return reading
    }

    private nonisolated static func readAppleSmartBatteryProperties() -> [String: Any]? {
        guard let matching = IOServiceMatching("AppleSmartBattery") else { return nil }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(service) }

        var unmanagedProps: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &unmanagedProps, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let props = unmanagedProps?.takeRetainedValue() as? [String: Any]
        else {
            return nil
        }
        return props
    }

    private nonisolated static func chargePercent(from props: [String: Any]) -> Int? {
        if let current = intValue(props["CurrentCapacity"]),
           let maxCap = intValue(props["MaxCapacity"]),
           maxCap > 0 {
            return Int(((Double(current) / Double(maxCap)) * 100.0).rounded())
        }
        if let current = intValue(props["AppleRawCurrentCapacity"]),
           let maxCap = intValue(props["AppleRawMaxCapacity"]),
           maxCap > 0 {
            return Int(((Double(current) / Double(maxCap)) * 100.0).rounded())
        }
        return nil
    }

    private nonisolated static func intValue(_ value: Any?) -> Int? {
        (value as? NSNumber)?.intValue
    }

    private nonisolated static func boolValue(_ value: Any?) -> Bool? {
        if let flag = value as? Bool { return flag }
        return (value as? NSNumber)?.boolValue
    }

    private nonisolated static func validMinutes(_ value: Int?) -> Int? {
        guard let value, value >= 0, value < 65_535 else { return nil }
        return value
    }
}
