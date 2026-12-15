import Foundation

/// Live battery and power adapter telemetry sampled from IOKit `AppleSmartBattery` and `IOPowerSources`.
public struct BatteryTelemetry: Equatable, Sendable {
    public let hasBattery: Bool
    public let chargePercent: Int?
    public let isPluggedIn: Bool
    public let isCharging: Bool
    /// Signed power flow in watts: positive when charging, negative when discharging, `0.0` when idle.
    public let wattage: Double?
    public let voltageMillivolts: Int?
    /// Signed battery current in milliamps (positive when charging, negative when discharging).
    public let amperageMilliamps: Int?
    public let adapterWatts: Int?
    public let temperatureCelsius: Double?
    public let cycleCount: Int?
    /// Battery health percentage (`0...100`), computed as `maxCapacity / designCapacity * 100`.
    public let healthPercent: Double?
    public let designCapacityMah: Int?
    public let maxCapacityMah: Int?
    public let timeRemainingMinutes: Int?

    public init(
        hasBattery: Bool,
        chargePercent: Int? = nil,
        isPluggedIn: Bool = false,
        isCharging: Bool = false,
        wattage: Double? = nil,
        voltageMillivolts: Int? = nil,
        amperageMilliamps: Int? = nil,
        adapterWatts: Int? = nil,
        temperatureCelsius: Double? = nil,
        cycleCount: Int? = nil,
        healthPercent: Double? = nil,
        designCapacityMah: Int? = nil,
        maxCapacityMah: Int? = nil,
        timeRemainingMinutes: Int? = nil
    ) {
        self.hasBattery = hasBattery
        self.chargePercent = chargePercent.map { min(max($0, 0), 100) }
        self.isPluggedIn = isPluggedIn
        self.isCharging = isCharging
        self.wattage = wattage
        self.voltageMillivolts = voltageMillivolts
        self.amperageMilliamps = amperageMilliamps
        self.adapterWatts = adapterWatts
        self.temperatureCelsius = temperatureCelsius
        self.cycleCount = cycleCount
        self.healthPercent = healthPercent.map { min(max($0, 0.0), 100.0) }
        self.designCapacityMah = designCapacityMah
        self.maxCapacityMah = maxCapacityMah
        self.timeRemainingMinutes = timeRemainingMinutes
    }

    public static let noBattery = BatteryTelemetry(hasBattery: false, isPluggedIn: true)
}

/// Cumulative CPU tick counters from `host_statistics64(HOST_CPU_LOAD_INFO)`.
public struct CPUTicks: Equatable, Sendable {
    public let user: UInt64
    public let system: UInt64
    public let idle: UInt64
    public let nice: UInt64

    public init(user: UInt64, system: UInt64, idle: UInt64, nice: UInt64 = 0) {
        self.user = user
        self.system = system
        self.idle = idle
        self.nice = nice
    }

    public var total: UInt64 {
        user &+ system &+ idle &+ nice
    }
}

/// Instantaneous CPU load percentages computed over a sampling interval.
public struct CPUTelemetry: Equatable, Sendable {
    public let userPercent: Double
    public let systemPercent: Double
    public let idlePercent: Double
    public let totalPercent: Double

    public init(
        userPercent: Double,
        systemPercent: Double,
        idlePercent: Double,
        totalPercent: Double
    ) {
        self.userPercent = userPercent
        self.systemPercent = systemPercent
        self.idlePercent = idlePercent
        self.totalPercent = totalPercent
    }

    public static let zero = CPUTelemetry(
        userPercent: 0.0,
        systemPercent: 0.0,
        idlePercent: 100.0,
        totalPercent: 0.0
    )
}

/// macOS VM memory pressure classification from `kern.memorystatus_vm_pressure_level`.
public enum MemoryPressureLevel: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case normal
    case warning
    case critical

    public var displayName: String {
        switch self {
        case .normal:
            return "Normal"
        case .warning:
            return "Warning"
        case .critical:
            return "Critical"
        }
    }

    /// Maps Darwin `kern.memorystatus_vm_pressure_level` (`1 = normal`, `2 = warning`, `4 = critical`).
    public init(vmPressureLevel: Int32) {
        switch vmPressureLevel {
        case ...1:
            self = .normal
        case 2:
            self = .warning
        default:
            self = .critical
        }
    }
}

/// Instantaneous system memory breakdown and pressure state.
public struct MemoryTelemetry: Equatable, Sendable {
    public let totalBytes: UInt64
    public let usedBytes: UInt64
    public let appBytes: UInt64
    public let wiredBytes: UInt64
    public let activeBytes: UInt64
    public let compressedBytes: UInt64
    public let freeBytes: UInt64
    public let usagePercent: Double
    public let pressureLevel: MemoryPressureLevel

    public init(
        totalBytes: UInt64,
        usedBytes: UInt64,
        appBytes: UInt64,
        wiredBytes: UInt64,
        activeBytes: UInt64,
        compressedBytes: UInt64,
        freeBytes: UInt64,
        usagePercent: Double,
        pressureLevel: MemoryPressureLevel
    ) {
        self.totalBytes = totalBytes
        self.usedBytes = usedBytes
        self.appBytes = appBytes
        self.wiredBytes = wiredBytes
        self.activeBytes = activeBytes
        self.compressedBytes = compressedBytes
        self.freeBytes = freeBytes
        self.usagePercent = usagePercent
        self.pressureLevel = pressureLevel
    }

    public var usedGigabytes: Double {
        Double(usedBytes) / 1_073_741_824.0
    }

    public var totalGigabytes: Double {
        Double(totalBytes) / 1_073_741_824.0
    }

    public static let zero = MemoryTelemetry(
        totalBytes: 0,
        usedBytes: 0,
        appBytes: 0,
        wiredBytes: 0,
        activeBytes: 0,
        compressedBytes: 0,
        freeBytes: 0,
        usagePercent: 0.0,
        pressureLevel: .normal
    )
}

/// Cumulative byte counters for a network interface (or aggregate) at a monotonic timestamp.
public struct NetworkByteCounters: Equatable, Sendable {
    public let receivedBytes: UInt64
    public let sentBytes: UInt64
    public let timestamp: TimeInterval

    public init(receivedBytes: UInt64, sentBytes: UInt64, timestamp: TimeInterval = 0) {
        self.receivedBytes = receivedBytes
        self.sentBytes = sentBytes
        self.timestamp = timestamp
    }
}

/// Instantaneous network throughput computed over a sampling interval.
public struct NetworkTelemetry: Equatable, Sendable {
    public let downloadBytesPerSecond: Double
    public let uploadBytesPerSecond: Double
    public let activeInterfaceCount: Int

    public init(
        downloadBytesPerSecond: Double,
        uploadBytesPerSecond: Double,
        activeInterfaceCount: Int = 0
    ) {
        self.downloadBytesPerSecond = max(0.0, downloadBytesPerSecond.isFinite ? downloadBytesPerSecond : 0.0)
        self.uploadBytesPerSecond = max(0.0, uploadBytesPerSecond.isFinite ? uploadBytesPerSecond : 0.0)
        self.activeInterfaceCount = max(0, activeInterfaceCount)
    }

    public static let zero = NetworkTelemetry(
        downloadBytesPerSecond: 0.0,
        uploadBytesPerSecond: 0.0,
        activeInterfaceCount: 0
    )
}

/// Complete point-in-time power and system telemetry sample.
public struct SystemTelemetrySnapshot: Equatable, Sendable {
    public let timestamp: Date
    public let battery: BatteryTelemetry
    public let cpu: CPUTelemetry
    public let memory: MemoryTelemetry
    public let network: NetworkTelemetry

    public init(
        timestamp: Date = Date(),
        battery: BatteryTelemetry,
        cpu: CPUTelemetry,
        memory: MemoryTelemetry,
        network: NetworkTelemetry
    ) {
        self.timestamp = timestamp
        self.battery = battery
        self.cpu = cpu
        self.memory = memory
        self.network = network
    }
}
