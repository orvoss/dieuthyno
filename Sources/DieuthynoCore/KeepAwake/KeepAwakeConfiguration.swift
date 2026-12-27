import Foundation

/// Which level of macOS sleep prevention `Keep Awake` enforces via IOKit power assertions.
public enum KeepAwakeSleepMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case preventDisplaySleep
    case preventSystemSleep

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .preventDisplaySleep:
            return "Display & System"
        case .preventSystemSleep:
            return "System Only"
        }
    }

    public var description: String {
        switch self {
        case .preventDisplaySleep:
            return "Keeps both the display lit and the Mac awake."
        case .preventSystemSleep:
            return "Allows the display to dim or sleep while background tasks stay awake."
        }
    }
}

/// Duration preset for a manual Keep Awake session.
public enum KeepAwakeDurationPreset: Equatable, Hashable, Codable, Sendable {
    case indefinite
    case minutes(Int)

    public static let quickPresets: [KeepAwakeDurationPreset] = [
        .indefinite,
        .minutes(15),
        .minutes(30),
        .minutes(60),
        .minutes(180)
    ]

    public var durationSeconds: TimeInterval? {
        switch self {
        case .indefinite:
            return nil
        case .minutes(let minutes):
            return TimeInterval(max(1, minutes) * 60)
        }
    }

    public var shortLabel: String {
        switch self {
        case .indefinite:
            return "∞"
        case .minutes(let minutes):
            let clamped = max(1, minutes)
            if clamped % 60 == 0 {
                return "\(clamped / 60)h"
            }
            if clamped > 60 {
                return "\(clamped / 60)h \(clamped % 60)m"
            }
            return "\(clamped)m"
        }
    }

    public var displayLabel: String {
        switch self {
        case .indefinite:
            return "Indefinite"
        case .minutes(let minutes):
            let clamped = max(1, minutes)
            if clamped == 60 {
                return "1 Hour"
            }
            if clamped % 60 == 0 {
                return "\(clamped / 60) Hours"
            }
            if clamped > 60 {
                return "\(clamped / 60)h \(clamped % 60)m"
            }
            return "\(clamped) Minutes"
        }
    }
}

/// Persisted user preferences for the Keep Awake utility.
public struct KeepAwakeConfiguration: Equatable, Codable, Sendable {
    public static let minCustomMinutes = 1
    public static let maxCustomMinutes = 1_440
    public static let minBatteryThreshold = 5
    public static let maxBatteryThreshold = 80

    public var sleepMode: KeepAwakeSleepMode
    public var defaultDuration: KeepAwakeDurationPreset
    /// Whether `defaultDuration` is the custom preset and should move with it. `nil` in settings
    /// saved before this was recorded.
    public var defaultFollowsCustomDuration: Bool?
    public var customDurationMinutes: Int {
        didSet {
            let clamped = Self.clampCustomMinutes(customDurationMinutes)
            if customDurationMinutes != clamped {
                customDurationMinutes = clamped
            }
        }
    }
    public var disableOnLowBattery: Bool
    public var lowBatteryThresholdPercent: Int {
        didSet {
            let clamped = Self.clampBatteryThreshold(lowBatteryThresholdPercent)
            if lowBatteryThresholdPercent != clamped {
                lowBatteryThresholdPercent = clamped
            }
        }
    }
    public var autoActivateForApps: Bool
    public var triggerAppBundleIdentifiers: [String]
    /// Starts a session automatically while the MacBook is connected to power.
    public var autoActivateOnPowerAdapter: Bool
    /// Starts a session with the default duration whenever dieuthyno launches.
    public var startSessionAtLaunch: Bool
    /// Keeps the Mac running with its lid closed during a session (needs administrator approval once).
    public var keepAwakeWithLidClosed: Bool
    /// Limits closed-lid mode to when the power adapter is connected.
    public var lidClosedOnlyOnPowerAdapter: Bool
    /// Restores normal lid sleep while macOS reports serious or critical thermal pressure.
    public var lidClosedPauseWhenHot: Bool
    public var showStatusInMenuBarWhenPinned: Bool
    public var toggleShortcut: GlobalHotkey?

    public init(
        sleepMode: KeepAwakeSleepMode = .preventDisplaySleep,
        defaultDuration: KeepAwakeDurationPreset = .indefinite,
        customDurationMinutes: Int = 45,
        disableOnLowBattery: Bool = true,
        lowBatteryThresholdPercent: Int = 20,
        autoActivateForApps: Bool = false,
        triggerAppBundleIdentifiers: [String] = [],
        autoActivateOnPowerAdapter: Bool = false,
        startSessionAtLaunch: Bool = false,
        keepAwakeWithLidClosed: Bool = false,
        lidClosedOnlyOnPowerAdapter: Bool = false,
        lidClosedPauseWhenHot: Bool = true,
        showStatusInMenuBarWhenPinned: Bool = true,
        toggleShortcut: GlobalHotkey? = nil
    ) {
        self.sleepMode = sleepMode
        self.defaultDuration = defaultDuration
        self.customDurationMinutes = Self.clampCustomMinutes(customDurationMinutes)
        self.disableOnLowBattery = disableOnLowBattery
        self.lowBatteryThresholdPercent = Self.clampBatteryThreshold(lowBatteryThresholdPercent)
        self.autoActivateForApps = autoActivateForApps
        self.triggerAppBundleIdentifiers = Self.normalizeBundleIdentifiers(triggerAppBundleIdentifiers)
        self.autoActivateOnPowerAdapter = autoActivateOnPowerAdapter
        self.startSessionAtLaunch = startSessionAtLaunch
        self.keepAwakeWithLidClosed = keepAwakeWithLidClosed
        self.lidClosedOnlyOnPowerAdapter = lidClosedOnlyOnPowerAdapter
        self.lidClosedPauseWhenHot = lidClosedPauseWhenHot
        self.showStatusInMenuBarWhenPinned = showStatusInMenuBarWhenPinned
        self.toggleShortcut = toggleShortcut
    }

    public static func clampCustomMinutes(_ minutes: Int) -> Int {
        min(max(minutes, minCustomMinutes), maxCustomMinutes)
    }

    public static func clampBatteryThreshold(_ percent: Int) -> Int {
        min(max(percent, minBatteryThreshold), maxBatteryThreshold)
    }

    public static func normalizeBundleIdentifiers(_ identifiers: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for raw in identifiers {
            let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !normalized.isEmpty, !seen.contains(normalized) else { continue }
            seen.insert(normalized)
            result.append(normalized)
        }
        return result
    }

    public mutating func addTriggerApp(_ bundleIdentifier: String) {
        let normalized = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return }
        if !triggerAppBundleIdentifiers.contains(where: { $0.lowercased() == normalized }) {
            triggerAppBundleIdentifiers.append(normalized)
        }
    }

    public mutating func removeTriggerApp(_ bundleIdentifier: String) {
        let normalized = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        triggerAppBundleIdentifiers.removeAll { $0.lowercased() == normalized }
    }

    public var customDurationPreset: KeepAwakeDurationPreset {
        .minutes(Self.clampCustomMinutes(customDurationMinutes))
    }

    /// Records a default picked by the user. A quick preset stays put when the custom duration
    /// later happens to pass through the same value.
    public mutating func selectDefaultDuration(_ preset: KeepAwakeDurationPreset) {
        defaultDuration = preset
        defaultFollowsCustomDuration = !KeepAwakeDurationPreset.quickPresets.contains(preset)
    }

    /// Changes the custom duration, moving the default with it when the default is the custom preset.
    public mutating func updateCustomDurationMinutes(_ minutes: Int) {
        let previous = customDurationPreset
        let follows = defaultDuration == previous
            && (defaultFollowsCustomDuration ?? !KeepAwakeDurationPreset.quickPresets.contains(previous))
        customDurationMinutes = minutes
        if follows {
            defaultDuration = customDurationPreset
            defaultFollowsCustomDuration = true
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.sleepMode = try container.decodeIfPresent(KeepAwakeSleepMode.self, forKey: .sleepMode) ?? .preventDisplaySleep
        self.defaultDuration = try container.decodeIfPresent(KeepAwakeDurationPreset.self, forKey: .defaultDuration) ?? .indefinite
        self.defaultFollowsCustomDuration = try container.decodeIfPresent(Bool.self, forKey: .defaultFollowsCustomDuration)
        let rawMinutes = try container.decodeIfPresent(Int.self, forKey: .customDurationMinutes) ?? 45
        self.customDurationMinutes = Self.clampCustomMinutes(rawMinutes)
        self.disableOnLowBattery = try container.decodeIfPresent(Bool.self, forKey: .disableOnLowBattery) ?? true
        let rawThreshold = try container.decodeIfPresent(Int.self, forKey: .lowBatteryThresholdPercent) ?? 20
        self.lowBatteryThresholdPercent = Self.clampBatteryThreshold(rawThreshold)
        self.autoActivateForApps = try container.decodeIfPresent(Bool.self, forKey: .autoActivateForApps) ?? false
        let rawApps = try container.decodeIfPresent([String].self, forKey: .triggerAppBundleIdentifiers) ?? []
        self.triggerAppBundleIdentifiers = Self.normalizeBundleIdentifiers(rawApps)
        self.autoActivateOnPowerAdapter = try container.decodeIfPresent(Bool.self, forKey: .autoActivateOnPowerAdapter) ?? false
        self.startSessionAtLaunch = try container.decodeIfPresent(Bool.self, forKey: .startSessionAtLaunch) ?? false
        self.keepAwakeWithLidClosed = try container.decodeIfPresent(Bool.self, forKey: .keepAwakeWithLidClosed) ?? false
        self.lidClosedOnlyOnPowerAdapter = try container.decodeIfPresent(Bool.self, forKey: .lidClosedOnlyOnPowerAdapter) ?? false
        self.lidClosedPauseWhenHot = try container.decodeIfPresent(Bool.self, forKey: .lidClosedPauseWhenHot) ?? true
        self.showStatusInMenuBarWhenPinned = try container.decodeIfPresent(Bool.self, forKey: .showStatusInMenuBarWhenPinned) ?? true
        self.toggleShortcut = try container.decodeIfPresent(GlobalHotkey.self, forKey: .toggleShortcut)
    }
}
