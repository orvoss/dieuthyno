import Foundation

public enum OrviosBridgeConstants {
    public static let schemaVersion = 1
    public static let orviosBundleIdentifier = "com.orvoss.orvios"
    public static let boringNotchBundleIdentifier = "theboringteam.boringnotch"

    public static let stateUpdatedNotification = "com.orvoss.orvios.bridge.stateUpdated"
    public static let hudEventNotification = "com.orvoss.orvios.bridge.hudEvent"
    public static let commandNotification = "com.orvoss.orvios.bridge.command"

    public static let applicationSupportFolderName = "orvios"
    public static let snapshotFilename = "boring-notch-bridge.json"

    public static let batteryPresetLimits: [Int] = [60, 70, 80, 90, 100]
    public static let minBatteryLimitPercent = 50
    public static let maxBatteryLimitPercent = 100

    public static func defaultSnapshotURL(fileManager: FileManager = .default) -> URL {
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent(applicationSupportFolderName, isDirectory: true)
            .appendingPathComponent(snapshotFilename, isDirectory: false)
    }
}

public enum OrviosBridgeHealth: String, Codable, Equatable, Sendable {
    case active
    case disabled
    case needsPermission
    case error

    public var needsAttention: Bool {
        self == .needsPermission || self == .error
    }
}

public enum OrviosBridgeBatteryPhase: String, Codable, Equatable, Sendable {
    case unavailable
    case disabled
    case topUpOverride
    case holdingAtLimit
    case chargingToLimit
    case onBattery
}

public enum OrviosBridgeHUDAccent: String, Codable, Equatable, Sendable {
    case accent
    case green
    case blue
    case orange
    case gray
}

public struct OrviosBridgeUtilitySummary: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var shortName: String
    public var symbolName: String
    public var isEnabled: Bool
    public var health: OrviosBridgeHealth
    public var healthLabel: String
    public var statusText: String?
    public var badgeText: String?
    public var directActionLabel: String?
    public var canToggle: Bool
    public var isBusy: Bool

    public init(
        id: String,
        name: String,
        shortName: String,
        symbolName: String,
        isEnabled: Bool,
        health: OrviosBridgeHealth,
        healthLabel: String,
        statusText: String? = nil,
        badgeText: String? = nil,
        directActionLabel: String? = nil,
        canToggle: Bool = true,
        isBusy: Bool = false
    ) {
        self.id = id
        self.name = name
        self.shortName = shortName
        self.symbolName = symbolName
        self.isEnabled = isEnabled
        self.health = health
        self.healthLabel = healthLabel
        self.statusText = statusText
        self.badgeText = badgeText
        self.directActionLabel = directActionLabel
        self.canToggle = canToggle
        self.isBusy = isBusy
    }
}

public struct OrviosBridgeBatteryState: Codable, Equatable, Sendable {
    public var hasBattery: Bool
    public var isEnabled: Bool
    public var levelPercent: Int
    public var limitPercent: Int
    public var resumeThresholdPercent: Int
    public var isPluggedIn: Bool
    public var isCharging: Bool
    public var isTopUpActive: Bool
    public var isHelperInstalled: Bool
    public var helperNeedsUpdate: Bool
    public var isBusyWithHelper: Bool
    public var isFirmwareBlocked: Bool
    public var enforcesHardwareTarget: Bool
    public var backendDisplayName: String?
    public var phase: OrviosBridgeBatteryPhase
    public var statusLine: String
    public var lastErrorMessage: String?

    public init(
        hasBattery: Bool,
        isEnabled: Bool,
        levelPercent: Int,
        limitPercent: Int,
        resumeThresholdPercent: Int,
        isPluggedIn: Bool,
        isCharging: Bool,
        isTopUpActive: Bool,
        isHelperInstalled: Bool,
        helperNeedsUpdate: Bool,
        isBusyWithHelper: Bool = false,
        isFirmwareBlocked: Bool,
        enforcesHardwareTarget: Bool,
        backendDisplayName: String? = nil,
        phase: OrviosBridgeBatteryPhase,
        statusLine: String,
        lastErrorMessage: String? = nil
    ) {
        self.hasBattery = hasBattery
        self.isEnabled = isEnabled
        self.levelPercent = min(max(levelPercent, 0), 100)
        self.limitPercent = BatteryLimitConfiguration.clampLimit(limitPercent)
        self.resumeThresholdPercent = min(max(resumeThresholdPercent, 0), 100)
        self.isPluggedIn = isPluggedIn
        self.isCharging = isCharging
        self.isTopUpActive = isTopUpActive
        self.isHelperInstalled = isHelperInstalled
        self.helperNeedsUpdate = helperNeedsUpdate
        self.isBusyWithHelper = isBusyWithHelper
        self.isFirmwareBlocked = isFirmwareBlocked
        self.enforcesHardwareTarget = enforcesHardwareTarget
        self.backendDisplayName = backendDisplayName
        self.phase = phase
        self.statusLine = statusLine
        self.lastErrorMessage = lastErrorMessage
    }

    public var isReadyToControl: Bool {
        hasBattery && isHelperInstalled && !helperNeedsUpdate && !isFirmwareBlocked
    }

    public var shortStatusBadge: String {
        guard hasBattery else { return "Unavailable" }
        guard isEnabled else { return "Off" }
        if isFirmwareBlocked { return "Blocked" }
        if !isHelperInstalled { return "Setup needed" }
        if helperNeedsUpdate { return "Update helper" }
        switch phase {
        case .holdingAtLimit:
            return "Holding \(limitPercent)%"
        case .topUpOverride:
            return "Top up 100%"
        case .chargingToLimit:
            return "Limit \(limitPercent)%"
        case .onBattery:
            return "Limit \(limitPercent)%"
        case .disabled:
            return "Off"
        case .unavailable:
            return "Unavailable"
        }
    }

    /// Optional closed-notch battery alert status text override when orvios is actively managing charge limits.
    public func closedNotchBatteryStatusOverride(isPluggedIn: Bool, isCharging: Bool) -> String? {
        guard hasBattery, isEnabled, isPluggedIn, !isFirmwareBlocked, isHelperInstalled else {
            return nil
        }
        switch phase {
        case .holdingAtLimit:
            return "Holding at \(limitPercent)%"
        case .topUpOverride:
            return "Topping up to 100%"
        case .chargingToLimit:
            return isCharging ? "Charging to \(limitPercent)%" : "Holding at \(limitPercent)%"
        case .onBattery, .disabled, .unavailable:
            return nil
        }
    }
}

public struct OrviosBridgeSpeedtestState: Codable, Equatable, Sendable {
    public var isEnabled: Bool
    public var isRunning: Bool
    public var progress: Double?
    public var currentSpeedText: String?
    public var lastSpeedText: String?
    public var lastLatencyMs: Double?
    public var statusLine: String

    public init(
        isEnabled: Bool,
        isRunning: Bool,
        progress: Double? = nil,
        currentSpeedText: String? = nil,
        lastSpeedText: String? = nil,
        lastLatencyMs: Double? = nil,
        statusLine: String
    ) {
        self.isEnabled = isEnabled
        self.isRunning = isRunning
        self.progress = progress
        self.currentSpeedText = currentSpeedText
        self.lastSpeedText = lastSpeedText
        self.lastLatencyMs = lastLatencyMs
        self.statusLine = statusLine
    }
}

public struct OrviosBridgeSnapshot: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var pid: Int32
    public var isRunning: Bool
    public var updatedAt: Date
    public var appVersion: String
    public var needsAttention: Bool
    public var activeUtilitiesCount: Int
    public var hasUpdate: Bool
    public var updateShortSha: String?
    public var utilities: [OrviosBridgeUtilitySummary]
    public var batteryLimit: OrviosBridgeBatteryState?
    public var speedtest: OrviosBridgeSpeedtestState?

    public init(
        schemaVersion: Int = OrviosBridgeConstants.schemaVersion,
        pid: Int32,
        isRunning: Bool,
        updatedAt: Date = Date(),
        appVersion: String,
        needsAttention: Bool,
        activeUtilitiesCount: Int,
        hasUpdate: Bool = false,
        updateShortSha: String? = nil,
        utilities: [OrviosBridgeUtilitySummary] = [],
        batteryLimit: OrviosBridgeBatteryState? = nil,
        speedtest: OrviosBridgeSpeedtestState? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.pid = pid
        self.isRunning = isRunning
        self.updatedAt = updatedAt
        self.appVersion = appVersion
        self.needsAttention = needsAttention
        self.activeUtilitiesCount = activeUtilitiesCount
        self.hasUpdate = hasUpdate
        self.updateShortSha = updateShortSha
        self.utilities = utilities
        self.batteryLimit = batteryLimit
        self.speedtest = speedtest
    }

    /// Compares meaningful content while ignoring the `updatedAt` timestamp.
    public func hasSameContent(as other: OrviosBridgeSnapshot) -> Bool {
        schemaVersion == other.schemaVersion
            && pid == other.pid
            && isRunning == other.isRunning
            && appVersion == other.appVersion
            && needsAttention == other.needsAttention
            && activeUtilitiesCount == other.activeUtilitiesCount
            && hasUpdate == other.hasUpdate
            && updateShortSha == other.updateShortSha
            && utilities == other.utilities
            && batteryLimit == other.batteryLimit
            && speedtest == other.speedtest
    }
}

public struct OrviosBridgeCommand: Codable, Equatable, Sendable {
    public enum Action: String, Codable, Equatable, Sendable {
        case requestSync
        case toggleUtility
        case setUtilityEnabled
        case performDirectAction
        case batterySetLimit
        case batteryToggleTopUp
        case batteryInstallHelper
        case openUtilityBar
        case openSettings
        case installUpdate
    }

    public var schemaVersion: Int
    public var action: Action
    public var utilityID: String?
    public var enabled: Bool?
    public var limitPercent: Int?

    public init(
        schemaVersion: Int = OrviosBridgeConstants.schemaVersion,
        action: Action,
        utilityID: String? = nil,
        enabled: Bool? = nil,
        limitPercent: Int? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.action = action
        self.utilityID = utilityID
        self.enabled = enabled
        self.limitPercent = limitPercent
    }
}

public struct OrviosBridgeHUDEvent: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var utilityID: String
    public var title: String
    public var subtitle: String
    public var symbolName: String
    public var accent: OrviosBridgeHUDAccent
    public var duration: TimeInterval

    public init(
        id: String = UUID().uuidString,
        utilityID: String,
        title: String,
        subtitle: String,
        symbolName: String,
        accent: OrviosBridgeHUDAccent = .accent,
        duration: TimeInterval = 2.2
    ) {
        self.id = id
        self.utilityID = utilityID
        self.title = title
        self.subtitle = subtitle
        self.symbolName = symbolName
        self.accent = accent
        self.duration = duration
    }
}

public enum OrviosBridgeCodec {
    public static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    public static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }

    public static func encodeToData<T: Encodable>(_ value: T) throws -> Data {
        try makeEncoder().encode(value)
    }

    public static func encodeToString<T: Encodable>(_ value: T) throws -> String {
        let data = try encodeToData(value)
        return String(decoding: data, as: UTF8.self)
    }

    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try makeDecoder().decode(type, from: data)
    }

    public static func decode<T: Decodable>(_ type: T.Type, from string: String) throws -> T {
        guard let data = string.data(using: .utf8) else {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(codingPath: [], debugDescription: "Invalid UTF-8 string")
            )
        }
        return try decode(type, from: data)
    }
}

public enum OrviosBridgePolicy {
    public static func shouldHideMenuBarIcon(
        hideWhenBoringNotchRunning: Bool,
        isBoringNotchRunning: Bool
    ) -> Bool {
        hideWhenBoringNotchRunning && isBoringNotchRunning
    }

    public static func hudEventForUtilityToggle(
        utilityID: String,
        name: String,
        symbolName: String,
        isEnabled: Bool
    ) -> OrviosBridgeHUDEvent {
        OrviosBridgeHUDEvent(
            utilityID: utilityID,
            title: name,
            subtitle: isEnabled ? "On" : "Off",
            symbolName: symbolName,
            accent: isEnabled ? .green : .gray,
            duration: 2.0
        )
    }

    public static func hudEventForTopUpChange(
        isTopUpActive: Bool,
        limitPercent: Int
    ) -> OrviosBridgeHUDEvent {
        OrviosBridgeHUDEvent(
            utilityID: "battery-charge-limit",
            title: "Charge Limit",
            subtitle: isTopUpActive ? "Topping up to 100%" : "Limit \(BatteryLimitConfiguration.clampLimit(limitPercent))%",
            symbolName: isTopUpActive ? "bolt.fill" : "battery.75percent",
            accent: isTopUpActive ? .blue : .green,
            duration: 2.4
        )
    }

    public static func hudEventForSpeedtestComplete(
        speedText: String,
        latencyMs: Double?
    ) -> OrviosBridgeHUDEvent {
        let subtitle: String
        if let latencyMs {
            subtitle = "\(speedText) · \(Int(latencyMs.rounded())) ms"
        } else {
            subtitle = speedText
        }
        return OrviosBridgeHUDEvent(
            utilityID: "speedtest",
            title: "Speedtest",
            subtitle: subtitle,
            symbolName: "speedometer",
            accent: .green,
            duration: 3.0
        )
    }

    public static func hudEventForSpeedtestState(isRunning: Bool) -> OrviosBridgeHUDEvent {
        OrviosBridgeHUDEvent(
            utilityID: "speedtest",
            title: "Speedtest",
            subtitle: isRunning ? "Running…" : "Cancelled",
            symbolName: "speedometer",
            accent: isRunning ? .blue : .gray,
            duration: 1.8
        )
    }
}
