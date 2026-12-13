import Foundation

/// Compact readout displayed next to the USB-C Cables icon when pinned to the macOS menu bar.
public enum USBCableMenuBarStyle: String, Codable, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case batteryPercent
    case powerWatts
    case powerAndSpeed
    case connectedCount
    case iconOnly

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .batteryPercent:
            return "Battery Percentage"
        case .powerWatts:
            return "Live Power (Watts)"
        case .powerAndSpeed:
            return "Power & Cable Speed"
        case .connectedCount:
            return "Connected Port Count"
        case .iconOnly:
            return "Icon Only"
        }
    }

    public var shortLabel: String {
        switch self {
        case .batteryPercent:
            return "Battery"
        case .powerWatts:
            return "Watts"
        case .powerAndSpeed:
            return "W + Speed"
        case .connectedCount:
            return "Ports"
        case .iconOnly:
            return "Icon"
        }
    }
}

/// Persisted user configuration for the USB-C Cables utility.
public struct USBCableConfiguration: Codable, Equatable, Sendable {
    public static let supportedRefreshIntervals: [Double] = [1.0, 2.0, 5.0]
    public static let minRefreshIntervalSeconds: Double = 1.0
    public static let maxRefreshIntervalSeconds: Double = 10.0
    public static let defaultRefreshIntervalSeconds: Double = 2.0
    public static let defaultHistoryCapacity: Int = 40

    public var isEnabled: Bool
    public var hideEmptyPorts: Bool
    public var showTechnicalDetails: Bool
    public var showPowerSparkline: Bool
    public var notifyOnFaults: Bool
    public var menuBarStyle: USBCableMenuBarStyle

    public var refreshIntervalSeconds: Double {
        didSet {
            let clamped = Self.clampRefreshInterval(refreshIntervalSeconds)
            if refreshIntervalSeconds != clamped {
                refreshIntervalSeconds = clamped
            }
        }
    }

    public init(
        isEnabled: Bool = true,
        hideEmptyPorts: Bool = false,
        showTechnicalDetails: Bool = false,
        showPowerSparkline: Bool = true,
        notifyOnFaults: Bool = true,
        menuBarStyle: USBCableMenuBarStyle = .batteryPercent,
        refreshIntervalSeconds: Double = defaultRefreshIntervalSeconds
    ) {
        self.isEnabled = isEnabled
        self.hideEmptyPorts = hideEmptyPorts
        self.showTechnicalDetails = showTechnicalDetails
        self.showPowerSparkline = showPowerSparkline
        self.notifyOnFaults = notifyOnFaults
        self.menuBarStyle = menuBarStyle
        self.refreshIntervalSeconds = Self.clampRefreshInterval(refreshIntervalSeconds)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        self.hideEmptyPorts = try container.decodeIfPresent(Bool.self, forKey: .hideEmptyPorts) ?? false
        self.showTechnicalDetails = try container.decodeIfPresent(Bool.self, forKey: .showTechnicalDetails) ?? false
        self.showPowerSparkline = try container.decodeIfPresent(Bool.self, forKey: .showPowerSparkline) ?? true
        self.notifyOnFaults = try container.decodeIfPresent(Bool.self, forKey: .notifyOnFaults) ?? true
        self.menuBarStyle = try container.decodeIfPresent(USBCableMenuBarStyle.self, forKey: .menuBarStyle)
            ?? .batteryPercent
        let rawInterval = try container.decodeIfPresent(Double.self, forKey: .refreshIntervalSeconds)
            ?? Self.defaultRefreshIntervalSeconds
        self.refreshIntervalSeconds = Self.clampRefreshInterval(rawInterval)
    }

    public static func clampRefreshInterval(_ seconds: Double) -> Double {
        guard seconds.isFinite else {
            return defaultRefreshIntervalSeconds
        }
        return min(max(seconds, minRefreshIntervalSeconds), maxRefreshIntervalSeconds)
    }
}
