import Foundation

/// How the pinned Deskflow menu bar item displays text alongside its icon.
public enum DeskflowMenuBarLabelStyle: String, Codable, CaseIterable, Equatable, Sendable {
    /// Shows compact role/state text (`Server`, `Client`, `Off`) next to the icon.
    case compactStatus
    /// Icon-only menu bar presentation.
    case iconOnly

    public var displayName: String {
        switch self {
        case .compactStatus:
            return "Compact Status"
        case .iconOnly:
            return "Icon Only"
        }
    }
}

/// Persisted user settings for the Deskflow integration utility.
public struct DeskflowConfiguration: Codable, Equatable, Sendable {
    public static let defaultDisconnectGracePeriodMinutes = 5
    public static let minDisconnectGracePeriodMinutes = 1
    public static let maxDisconnectGracePeriodMinutes = 60

    public var isEnabled: Bool
    public var launchMode: DeskflowLaunchMode
    public var menuBarLabelStyle: DeskflowMenuBarLabelStyle
    public var toggleShortcut: GlobalHotkey?

    /// Optional overrides used primarily when running headless `deskflow-core` or when
    /// Deskflow's local preferences are blocked or unconfigured.
    public var preferredRoleOverride: DeskflowRole?
    public var customScreenName: String?
    public var customServerAddress: String?
    public var customServerConfigPath: String?

    /// Network-triggered auto-start / auto-quit settings.
    /// When enabled, Deskflow starts automatically on any trusted Wi-Fi SSID and quits
    /// after remaining off all trusted networks for `disconnectGracePeriodMinutes`.
    public var autoConnectEnabled: Bool
    public var trustedWiFiSSIDs: [String]
    public var disconnectGracePeriodMinutes: Int

    public init(
        isEnabled: Bool = true,
        launchMode: DeskflowLaunchMode = .app,
        menuBarLabelStyle: DeskflowMenuBarLabelStyle = .compactStatus,
        toggleShortcut: GlobalHotkey? = nil,
        preferredRoleOverride: DeskflowRole? = nil,
        customScreenName: String? = nil,
        customServerAddress: String? = nil,
        customServerConfigPath: String? = nil,
        autoConnectEnabled: Bool = false,
        trustedWiFiSSIDs: [String] = [],
        disconnectGracePeriodMinutes: Int = DeskflowConfiguration.defaultDisconnectGracePeriodMinutes
    ) {
        self.isEnabled = isEnabled
        self.launchMode = launchMode
        self.menuBarLabelStyle = menuBarLabelStyle
        self.toggleShortcut = toggleShortcut
        self.preferredRoleOverride = preferredRoleOverride
        self.customScreenName = customScreenName
        self.customServerAddress = customServerAddress
        self.customServerConfigPath = customServerConfigPath
        self.autoConnectEnabled = autoConnectEnabled
        self.trustedWiFiSSIDs = Self.normalizeSSIDList(trustedWiFiSSIDs)
        self.disconnectGracePeriodMinutes = Self.clampDisconnectGracePeriodMinutes(disconnectGracePeriodMinutes)
    }

    private enum CodingKeys: String, CodingKey {
        case isEnabled
        case launchMode
        case menuBarLabelStyle
        case toggleShortcut
        case preferredRoleOverride
        case customScreenName
        case customServerAddress
        case customServerConfigPath
        case autoConnectEnabled
        case trustedWiFiSSIDs
        case disconnectGracePeriodMinutes
    }

    /// Tolerant decoding so missing or newly added keys fall back cleanly to defaults.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        self.launchMode = try container.decodeIfPresent(DeskflowLaunchMode.self, forKey: .launchMode) ?? .app
        self.menuBarLabelStyle = try container.decodeIfPresent(DeskflowMenuBarLabelStyle.self, forKey: .menuBarLabelStyle) ?? .compactStatus
        self.toggleShortcut = try container.decodeIfPresent(GlobalHotkey.self, forKey: .toggleShortcut)
        self.preferredRoleOverride = try container.decodeIfPresent(DeskflowRole.self, forKey: .preferredRoleOverride)
        self.customScreenName = try container.decodeIfPresent(String.self, forKey: .customScreenName)
        self.customServerAddress = try container.decodeIfPresent(String.self, forKey: .customServerAddress)
        self.customServerConfigPath = try container.decodeIfPresent(String.self, forKey: .customServerConfigPath)
        self.autoConnectEnabled = try container.decodeIfPresent(Bool.self, forKey: .autoConnectEnabled) ?? false
        let rawSSIDs = try container.decodeIfPresent([String].self, forKey: .trustedWiFiSSIDs) ?? []
        self.trustedWiFiSSIDs = Self.normalizeSSIDList(rawSSIDs)
        let rawMinutes = try container.decodeIfPresent(Int.self, forKey: .disconnectGracePeriodMinutes)
            ?? Self.defaultDisconnectGracePeriodMinutes
        self.disconnectGracePeriodMinutes = Self.clampDisconnectGracePeriodMinutes(rawMinutes)
    }

    public var disconnectGracePeriodSeconds: TimeInterval {
        TimeInterval(Self.clampDisconnectGracePeriodMinutes(disconnectGracePeriodMinutes) * 60)
    }

    public var normalizedTrustedWiFiSSIDs: [String] {
        Self.normalizeSSIDList(trustedWiFiSSIDs)
    }

    public func matchesTrustedWiFiSSID(_ ssid: String?) -> Bool {
        guard let candidate = Self.trimmedNonEmpty(ssid) else { return false }
        let lowered = candidate.lowercased()
        return normalizedTrustedWiFiSSIDs.contains { $0.lowercased() == lowered }
    }

    public mutating func addTrustedWiFiSSID(_ ssid: String) {
        guard let cleaned = Self.trimmedNonEmpty(ssid) else { return }
        let lowered = cleaned.lowercased()
        if trustedWiFiSSIDs.contains(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == lowered }) {
            return
        }
        trustedWiFiSSIDs.append(cleaned)
    }

    public mutating func removeTrustedWiFiSSID(_ ssid: String) {
        let lowered = ssid.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        trustedWiFiSSIDs.removeAll { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == lowered }
    }

    public static func clampDisconnectGracePeriodMinutes(_ minutes: Int) -> Int {
        min(max(minutes, minDisconnectGracePeriodMinutes), maxDisconnectGracePeriodMinutes)
    }

    public static func normalizeSSIDList(_ ssids: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for raw in ssids {
            guard let cleaned = trimmedNonEmpty(raw) else { continue }
            let key = cleaned.lowercased()
            if seen.insert(key).inserted {
                result.append(cleaned)
            }
        }
        return result
    }

    /// Resolves the active role taking any non-unconfigured override into account.
    public func effectiveRole(detected: DeskflowRole) -> DeskflowRole {
        if let override = preferredRoleOverride, override != .unconfigured {
            return override
        }
        return detected
    }

    public func effectiveServerAddress(detected: String?) -> String? {
        if let custom = Self.trimmedNonEmpty(customServerAddress) {
            return custom
        }
        return Self.trimmedNonEmpty(detected)
    }

    public func effectiveScreenName(detected: String?, fallback: String? = nil) -> String? {
        if let custom = Self.trimmedNonEmpty(customScreenName) {
            return custom
        }
        if let detected = Self.trimmedNonEmpty(detected) {
            return detected
        }
        return Self.trimmedNonEmpty(fallback)
    }

    private static func trimmedNonEmpty(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return nil
        }
        return value
    }
}
