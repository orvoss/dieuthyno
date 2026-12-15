import Foundation

/// Compact metric displayed next to the telemetry icon when pinned to the macOS menu bar.
public enum MenuBarTelemetryMetric: String, Codable, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case powerWatts
    case cpuPercent
    case memoryPercent
    case networkSpeed
    case powerAndCPU
    case iconOnly

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .powerWatts:
            return "Power Wattage"
        case .cpuPercent:
            return "CPU Load"
        case .memoryPercent:
            return "Memory Usage"
        case .networkSpeed:
            return "Network Speed"
        case .powerAndCPU:
            return "Power & CPU"
        case .iconOnly:
            return "Icon Only"
        }
    }

    public var shortLabel: String {
        switch self {
        case .powerWatts:
            return "Watts"
        case .cpuPercent:
            return "CPU"
        case .memoryPercent:
            return "RAM"
        case .networkSpeed:
            return "Net"
        case .powerAndCPU:
            return "W + CPU"
        case .iconOnly:
            return "Icon"
        }
    }
}

/// Temperature display unit for battery thermal telemetry.
public enum TelemetryTemperatureUnit: String, Codable, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case celsius
    case fahrenheit

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .celsius:
            return "Celsius (°C)"
        case .fahrenheit:
            return "Fahrenheit (°F)"
        }
    }

    public var symbol: String {
        switch self {
        case .celsius:
            return "°C"
        case .fahrenheit:
            return "°F"
        }
    }
}

/// Persisted user configuration for the Power & System Telemetry utility.
public struct SystemTelemetryConfiguration: Codable, Equatable, Sendable {
    public static let supportedRefreshIntervals: [Double] = [2.0, 3.0, 5.0, 10.0]
    public static let minRefreshIntervalSeconds: Double = 2.0
    public static let maxRefreshIntervalSeconds: Double = 10.0
    public static let defaultRefreshIntervalSeconds: Double = 3.0

    public static let minHistoryCapacity: Int = 10
    public static let maxHistoryCapacity: Int = 120
    public static let defaultHistoryCapacity: Int = 40

    public var isEnabled: Bool

    public var refreshIntervalSeconds: Double {
        didSet {
            let clamped = Self.clampRefreshInterval(refreshIntervalSeconds)
            if refreshIntervalSeconds != clamped {
                refreshIntervalSeconds = clamped
            }
        }
    }

    public var menuBarMetric: MenuBarTelemetryMetric
    public var temperatureUnit: TelemetryTemperatureUnit
    public var showSparklines: Bool

    public var historyCapacity: Int {
        didSet {
            let clamped = Self.clampHistoryCapacity(historyCapacity)
            if historyCapacity != clamped {
                historyCapacity = clamped
            }
        }
    }

    public init(
        isEnabled: Bool = true,
        refreshIntervalSeconds: Double = defaultRefreshIntervalSeconds,
        menuBarMetric: MenuBarTelemetryMetric = .powerWatts,
        temperatureUnit: TelemetryTemperatureUnit = .celsius,
        showSparklines: Bool = true,
        historyCapacity: Int = defaultHistoryCapacity
    ) {
        self.isEnabled = isEnabled
        self.refreshIntervalSeconds = Self.clampRefreshInterval(refreshIntervalSeconds)
        self.menuBarMetric = menuBarMetric
        self.temperatureUnit = temperatureUnit
        self.showSparklines = showSparklines
        self.historyCapacity = Self.clampHistoryCapacity(historyCapacity)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        let rawInterval = try container.decodeIfPresent(Double.self, forKey: .refreshIntervalSeconds)
            ?? Self.defaultRefreshIntervalSeconds
        self.refreshIntervalSeconds = Self.clampRefreshInterval(rawInterval)
        self.menuBarMetric = try container.decodeIfPresent(MenuBarTelemetryMetric.self, forKey: .menuBarMetric)
            ?? .powerWatts
        self.temperatureUnit = try container.decodeIfPresent(TelemetryTemperatureUnit.self, forKey: .temperatureUnit)
            ?? .celsius
        self.showSparklines = try container.decodeIfPresent(Bool.self, forKey: .showSparklines) ?? true
        let rawCapacity = try container.decodeIfPresent(Int.self, forKey: .historyCapacity)
            ?? Self.defaultHistoryCapacity
        self.historyCapacity = Self.clampHistoryCapacity(rawCapacity)
    }

    public static func clampRefreshInterval(_ seconds: Double) -> Double {
        guard seconds.isFinite else {
            return defaultRefreshIntervalSeconds
        }
        return min(max(seconds, minRefreshIntervalSeconds), maxRefreshIntervalSeconds)
    }

    public static func clampHistoryCapacity(_ capacity: Int) -> Int {
        min(max(capacity, minHistoryCapacity), maxHistoryCapacity)
    }
}
