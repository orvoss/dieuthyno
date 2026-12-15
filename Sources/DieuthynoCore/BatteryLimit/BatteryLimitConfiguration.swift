import Foundation

/// Persistent user configuration for the Charge Limit utility.
public struct BatteryLimitConfiguration: Codable, Equatable, Sendable {
    public static let minLimitPercent = 50
    public static let maxLimitPercent = 100
    public static let defaultLimitPercent = 80
    public static let minResumeDeltaPercent = 1
    public static let maxResumeDeltaPercent = 10
    public static let defaultResumeDeltaPercent = 2
    public static let presetLimits = [60, 70, 80, 90]

    /// Whether charge limiting is enabled.
    public var isEnabled: Bool

    /// Target maximum battery charge percentage (`50...100`), defaulting to `80`.
    public var limitPercent: Int {
        didSet {
            limitPercent = Self.clampLimit(limitPercent)
        }
    }

    /// Hysteresis drop below `limitPercent` before charging resumes (`1...10`), defaulting to `2`.
    /// Prevents rapid charger toggling around the threshold (e.g., stop at 80%, resume at 78%).
    public var resumeDeltaPercent: Int {
        didSet {
            resumeDeltaPercent = Self.clampResumeDelta(resumeDeltaPercent)
        }
    }

    /// When true, restores normal charging when dieuthyno quits so the Mac is never left unable to charge.
    public var restoreChargingOnQuit: Bool

    /// Optional global keyboard shortcut to toggle charge limiting on or off.
    public var toggleShortcut: GlobalHotkey?

    public init(
        isEnabled: Bool = true,
        limitPercent: Int = BatteryLimitConfiguration.defaultLimitPercent,
        resumeDeltaPercent: Int = BatteryLimitConfiguration.defaultResumeDeltaPercent,
        restoreChargingOnQuit: Bool = true,
        toggleShortcut: GlobalHotkey? = nil
    ) {
        self.isEnabled = isEnabled
        self.limitPercent = Self.clampLimit(limitPercent)
        self.resumeDeltaPercent = Self.clampResumeDelta(resumeDeltaPercent)
        self.restoreChargingOnQuit = restoreChargingOnQuit
        self.toggleShortcut = toggleShortcut
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        let decodedLimit = try container.decodeIfPresent(Int.self, forKey: .limitPercent)
            ?? Self.defaultLimitPercent
        self.limitPercent = Self.clampLimit(decodedLimit)
        let decodedDelta = try container.decodeIfPresent(Int.self, forKey: .resumeDeltaPercent)
            ?? Self.defaultResumeDeltaPercent
        self.resumeDeltaPercent = Self.clampResumeDelta(decodedDelta)
        self.restoreChargingOnQuit = try container.decodeIfPresent(Bool.self, forKey: .restoreChargingOnQuit) ?? true
        self.toggleShortcut = try container.decodeIfPresent(GlobalHotkey.self, forKey: .toggleShortcut)
    }

    /// Percentage at or below which charging resumes after having been held at `limitPercent`.
    public var resumeThresholdPercent: Int {
        max(0, limitPercent - resumeDeltaPercent)
    }

    public static func clampLimit(_ value: Int) -> Int {
        min(max(value, minLimitPercent), maxLimitPercent)
    }

    public static func clampResumeDelta(_ value: Int) -> Int {
        min(max(value, minResumeDeltaPercent), maxResumeDeltaPercent)
    }
}
