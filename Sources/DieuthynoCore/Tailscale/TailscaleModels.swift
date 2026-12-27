import Foundation

/// Connection state reported by `tailscale status --json` (`BackendState`).
public enum TailscaleBackendState: String, Codable, Equatable, Hashable, Sendable {
    case running = "Running"
    case stopped = "Stopped"
    case needsLogin = "NeedsLogin"
    case needsMachineAuth = "NeedsMachineAuth"
    case starting = "Starting"
    case noState = "NoState"
    case inUseOtherUser = "InUseOtherUser"
    case unknown = "Unknown"

    public init(rawBackendState: String?) {
        guard let raw = rawBackendState?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty
        else {
            self = .unknown
            return
        }
        self = TailscaleBackendState(rawValue: raw) ?? .unknown
    }

    public var isConnected: Bool {
        self == .running
    }

    public var displayLabel: String {
        switch self {
        case .running:
            return "Connected"
        case .stopped:
            return "Disconnected"
        case .needsLogin:
            return "Sign In Required"
        case .needsMachineAuth:
            return "Approval Required"
        case .starting:
            return "Connecting…"
        case .noState:
            return "Not Running"
        case .inUseOtherUser:
            return "In Use by Another User"
        case .unknown:
            return "Unknown"
        }
    }
}

/// Menu bar presentation style when Tailscale is pinned to the macOS menu bar.
public enum TailscaleMenuBarStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case iconOnly
    case exitNodeOnly
    case statusText
    case ipAddress

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .iconOnly:
            return "Icon Only"
        case .exitNodeOnly:
            return "Exit Node Name"
        case .statusText:
            return "Status & Online Count"
        case .ipAddress:
            return "Tailscale IP"
        }
    }
}

/// Persistent user configuration for the Tailscale utility.
public struct TailscaleConfiguration: Codable, Equatable, Sendable {
    public static let minPollIntervalSeconds = 10
    public static let maxPollIntervalSeconds = 300
    public static let defaultPollIntervalSeconds = 30
    public static let supportedPollIntervals: [Int] = [15, 30, 60, 120]

    public var isEnabled: Bool
    public var toggleShortcut: GlobalHotkey?
    public var menuBarStyle: TailscaleMenuBarStyle
    public var showOfflinePeers: Bool
    public var allowExitNodeLANAccess: Bool
    public var customCLIPath: String?
    public var openDirectActionTogglesConnection: Bool
    public var pollIntervalSeconds: Int {
        didSet { pollIntervalSeconds = Self.clampPollInterval(pollIntervalSeconds) }
    }

    public init(
        isEnabled: Bool = true,
        toggleShortcut: GlobalHotkey? = nil,
        menuBarStyle: TailscaleMenuBarStyle = .exitNodeOnly,
        showOfflinePeers: Bool = false,
        allowExitNodeLANAccess: Bool = true,
        customCLIPath: String? = nil,
        openDirectActionTogglesConnection: Bool = false,
        pollIntervalSeconds: Int = TailscaleConfiguration.defaultPollIntervalSeconds
    ) {
        self.isEnabled = isEnabled
        self.toggleShortcut = toggleShortcut
        self.menuBarStyle = menuBarStyle
        self.showOfflinePeers = showOfflinePeers
        self.allowExitNodeLANAccess = allowExitNodeLANAccess
        self.customCLIPath = Self.normalizedPath(customCLIPath)
        self.openDirectActionTogglesConnection = openDirectActionTogglesConnection
        self.pollIntervalSeconds = Self.clampPollInterval(pollIntervalSeconds)
    }

    private enum CodingKeys: String, CodingKey {
        case isEnabled
        case toggleShortcut
        case menuBarStyle
        case showOfflinePeers
        case allowExitNodeLANAccess
        case customCLIPath
        case openDirectActionTogglesConnection
        case pollIntervalSeconds
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        self.toggleShortcut = try container.decodeIfPresent(GlobalHotkey.self, forKey: .toggleShortcut)
        self.menuBarStyle = (try? container.decodeIfPresent(TailscaleMenuBarStyle.self, forKey: .menuBarStyle))
            ?? .exitNodeOnly
        self.showOfflinePeers = try container.decodeIfPresent(Bool.self, forKey: .showOfflinePeers) ?? false
        self.allowExitNodeLANAccess = try container.decodeIfPresent(Bool.self, forKey: .allowExitNodeLANAccess) ?? true
        self.customCLIPath = Self.normalizedPath(try container.decodeIfPresent(String.self, forKey: .customCLIPath))
        self.openDirectActionTogglesConnection = try container.decodeIfPresent(
            Bool.self,
            forKey: .openDirectActionTogglesConnection
        ) ?? false
        let decodedInterval = try container.decodeIfPresent(Int.self, forKey: .pollIntervalSeconds)
            ?? Self.defaultPollIntervalSeconds
        self.pollIntervalSeconds = Self.clampPollInterval(decodedInterval)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(isEnabled, forKey: .isEnabled)
        try container.encodeIfPresent(toggleShortcut, forKey: .toggleShortcut)
        try container.encode(menuBarStyle, forKey: .menuBarStyle)
        try container.encode(showOfflinePeers, forKey: .showOfflinePeers)
        try container.encode(allowExitNodeLANAccess, forKey: .allowExitNodeLANAccess)
        try container.encodeIfPresent(Self.normalizedPath(customCLIPath), forKey: .customCLIPath)
        try container.encode(openDirectActionTogglesConnection, forKey: .openDirectActionTogglesConnection)
        try container.encode(pollIntervalSeconds, forKey: .pollIntervalSeconds)
    }

    public static func clampPollInterval(_ seconds: Int) -> Int {
        Swift.min(Swift.max(seconds, minPollIntervalSeconds), maxPollIntervalSeconds)
    }

    public static func normalizedPath(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty
        else {
            return nil
        }
        return trimmed
    }
}

/// Information about the local machine on the Tailnet.
public struct TailscaleSelfNode: Codable, Equatable, Hashable, Sendable {
    public let id: String
    public let hostName: String
    public let dnsName: String
    public let tailscaleIPs: [String]
    public let os: String?
    public let isOnline: Bool

    public init(
        id: String,
        hostName: String,
        dnsName: String,
        tailscaleIPs: [String],
        os: String? = nil,
        isOnline: Bool = true
    ) {
        self.id = id
        self.hostName = hostName
        self.dnsName = TailscaleSelfNode.trimmedDNSName(dnsName)
        self.tailscaleIPs = tailscaleIPs
        self.os = os
        self.isOnline = isOnline
    }

    public var shortDNSName: String {
        guard !dnsName.isEmpty else { return hostName }
        return dnsName.split(separator: ".").first.map(String.init) ?? hostName
    }

    public var displayName: String {
        let candidate = shortDNSName.trimmingCharacters(in: .whitespacesAndNewlines)
        return candidate.isEmpty ? hostName : candidate
    }

    public var primaryIPv4: String? {
        tailscaleIPs.first(where: { $0.contains(".") }) ?? tailscaleIPs.first
    }

    public static func trimmedDNSName(_ raw: String) -> String {
        var result = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while result.hasSuffix(".") {
            result.removeLast()
        }
        return result
    }
}

/// Geographic location metadata reported by `tailscale status --json` (e.g. Mullvad exit nodes).
public struct TailscaleLocation: Codable, Equatable, Hashable, Sendable {
    public let country: String
    public let countryCode: String
    public let city: String
    public let cityCode: String
    public let priority: Int

    public init(
        country: String = "",
        countryCode: String = "",
        city: String = "",
        cityCode: String = "",
        priority: Int = 0
    ) {
        self.country = country.trimmingCharacters(in: .whitespacesAndNewlines)
        self.countryCode = countryCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        self.city = city.trimmingCharacters(in: .whitespacesAndNewlines)
        self.cityCode = cityCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        self.priority = priority
    }

    /// Regional indicator flag emoji derived from the 2-letter ISO 3166-1 alpha-2 `countryCode` (e.g. `"AU"` -> `"🇦🇺"`).
    public var flagEmoji: String? {
        Self.flagEmoji(forCountryCode: countryCode)
    }

    /// Compact location label matching Tailscale's style, e.g. `"🇦🇺 Sydney"`.
    public var shortDisplayName: String {
        let place: String
        if !city.isEmpty {
            place = city
        } else if !country.isEmpty {
            place = country
        } else if !cityCode.isEmpty {
            place = cityCode
        } else {
            place = countryCode
        }
        guard !place.isEmpty else { return "" }
        if let flag = flagEmoji {
            return "\(flag) \(place)"
        }
        return place
    }

    /// Country label with flag emoji, e.g. `"🇦🇺 Australia"`.
    public var countryDisplayName: String {
        let name = !country.isEmpty ? country : countryCode
        guard !name.isEmpty else { return shortDisplayName }
        if let flag = flagEmoji {
            return "\(flag) \(name)"
        }
        return name
    }

    /// Full location label with country and city, e.g. `"🇦🇺 Australia: Sydney"` (or `"🇸🇬 Singapore"` when identical).
    public var fullDisplayName: String {
        if !country.isEmpty && !city.isEmpty
            && country.localizedCaseInsensitiveCompare(city) != .orderedSame
        {
            if let flag = flagEmoji {
                return "\(flag) \(country): \(city)"
            }
            return "\(country): \(city)"
        }
        return shortDisplayName
    }

    public static func flagEmoji(forCountryCode code: String) -> String? {
        let upper = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let scalars = Array(upper.unicodeScalars)
        guard scalars.count == 2 else { return nil }
        let base: UInt32 = 0x1F1E6
        var flagScalars = String.UnicodeScalarView()
        for scalar in scalars {
            guard scalar.value >= 0x41 && scalar.value <= 0x5A,
                  let indicator = UnicodeScalar(base + (scalar.value - 0x41))
            else {
                return nil
            }
            flagScalars.append(indicator)
        }
        return String(flagScalars)
    }
}

/// A remote peer device on the user's Tailnet.
public struct TailscalePeer: Codable, Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let hostName: String
    public let dnsName: String
    public let tailscaleIPs: [String]
    public let os: String?
    public let isOnline: Bool
    public let isActive: Bool
    public let offersExitNode: Bool
    public let isActiveExitNode: Bool
    public let tags: [String]
    public let relay: String?
    public let lastSeen: Date?
    public let location: TailscaleLocation?

    public init(
        id: String,
        hostName: String,
        dnsName: String,
        tailscaleIPs: [String],
        os: String? = nil,
        isOnline: Bool = false,
        isActive: Bool = false,
        offersExitNode: Bool = false,
        isActiveExitNode: Bool = false,
        tags: [String] = [],
        relay: String? = nil,
        lastSeen: Date? = nil,
        location: TailscaleLocation? = nil
    ) {
        self.id = id
        self.hostName = hostName
        self.dnsName = TailscaleSelfNode.trimmedDNSName(dnsName)
        self.tailscaleIPs = tailscaleIPs
        self.os = os
        self.isOnline = isOnline
        self.isActive = isActive
        self.offersExitNode = offersExitNode
        self.isActiveExitNode = isActiveExitNode
        self.tags = tags
        self.relay = relay
        self.lastSeen = lastSeen
        self.location = location
    }

    public var shortDNSName: String {
        guard !dnsName.isEmpty else { return hostName }
        return dnsName.split(separator: ".").first.map(String.init) ?? hostName
    }

    /// Raw device name (short DNS label or hostname) without geographic location formatting.
    public var deviceName: String {
        let candidate = shortDNSName.trimmingCharacters(in: .whitespacesAndNewlines)
        return candidate.isEmpty ? hostName : candidate
    }

    public var displayName: String {
        if let locationLabel = location?.shortDisplayName, !locationLabel.isEmpty {
            return locationLabel
        }
        return deviceName
    }

    /// Whether this peer is a Tailscale-managed Mullvad VPN exit node.
    public var isMullvadNode: Bool {
        dnsName.lowercased().hasSuffix(".mullvad.ts.net")
    }

    /// Whether this peer offers exit node routing with geographic location metadata.
    public var isLocationBasedExitNode: Bool {
        offersExitNode && location != nil
    }

    public var primaryIPv4: String? {
        tailscaleIPs.first(where: { $0.contains(".") }) ?? tailscaleIPs.first
    }

    /// Target identifier suitable for `tailscale set --exit-node=...` or `tailscale file cp ... <target>:`.
    public var cliTarget: String {
        if let ip = primaryIPv4, !ip.isEmpty {
            return ip
        }
        if !dnsName.isEmpty {
            return dnsName
        }
        return hostName
    }

    public var osSymbolName: String {
        switch (os ?? "").lowercased() {
        case "macos", "darwin":
            return "laptopcomputer"
        case "ios":
            return "iphone"
        case "android":
            return "smartphone"
        case "windows":
            return "pc"
        case "linux", "freebsd", "openbsd":
            return "server.rack"
        case "tvos":
            return "appletv"
        default:
            return "network"
        }
    }
}

/// A city group of location-based exit nodes (e.g. Sydney with multiple Mullvad WireGuard servers).
public struct TailscaleExitNodeCityGroup: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let country: String
    public let countryCode: String
    public let city: String
    public let cityCode: String
    public let peers: [TailscalePeer]
    public let bestPeer: TailscalePeer

    /// Compact location label, e.g. `"🇦🇺 Sydney"`.
    public var displayName: String {
        bestPeer.displayName
    }

    /// Full country + city label for single-city entries, e.g. `"🇦🇱 Albania: Tirana"` or `"🇸🇬 Singapore"`.
    public var fullDisplayName: String {
        bestPeer.location?.fullDisplayName ?? displayName
    }

    /// City name shown inside a country submenu, e.g. `"Sydney"`.
    public var menuCityTitle: String {
        if !city.isEmpty { return city }
        if !cityCode.isEmpty { return cityCode }
        return bestPeer.deviceName
    }

    public var isOnline: Bool {
        peers.contains(where: \.isOnline)
    }

    public var isActive: Bool {
        peers.contains(where: \.isActiveExitNode)
    }
}

/// A country group of location-based exit nodes containing one or more cities.
public struct TailscaleExitNodeCountryGroup: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let country: String
    public let countryCode: String
    public let cities: [TailscaleExitNodeCityGroup]
    public let bestPeer: TailscalePeer

    /// Country label with flag emoji, e.g. `"🇦🇺 Australia"`.
    public var displayName: String {
        bestPeer.location?.countryDisplayName ?? country
    }

    public var isOnline: Bool {
        cities.contains(where: \.isOnline)
    }

    public var isActive: Bool {
        cities.contains(where: \.isActive)
    }
}

/// Point-in-time status snapshot for the local Tailscale installation and Tailnet.
public struct TailscaleStatusSnapshot: Codable, Equatable, Sendable {
    public let cliPath: String?
    public let appPath: String?
    public let backendState: TailscaleBackendState
    public let version: String?
    public let tailnetName: String?
    public let magicDNSSuffix: String?
    public let selfNode: TailscaleSelfNode?
    public let peers: [TailscalePeer]
    public let exitNodeID: String?
    public let exitNodeOnline: Bool
    public let healthWarnings: [String]
    public let authURL: String?
    public let daemonReachable: Bool
    public let lastError: String?
    public let refreshedAt: Date

    public init(
        cliPath: String? = nil,
        appPath: String? = nil,
        backendState: TailscaleBackendState = .unknown,
        version: String? = nil,
        tailnetName: String? = nil,
        magicDNSSuffix: String? = nil,
        selfNode: TailscaleSelfNode? = nil,
        peers: [TailscalePeer] = [],
        exitNodeID: String? = nil,
        exitNodeOnline: Bool = false,
        healthWarnings: [String] = [],
        authURL: String? = nil,
        daemonReachable: Bool = false,
        lastError: String? = nil,
        refreshedAt: Date = Date()
    ) {
        self.cliPath = cliPath
        self.appPath = appPath
        self.backendState = backendState
        self.version = version
        self.tailnetName = tailnetName
        self.magicDNSSuffix = magicDNSSuffix
        self.selfNode = selfNode
        self.peers = peers
        self.exitNodeID = exitNodeID
        self.exitNodeOnline = exitNodeOnline
        self.healthWarnings = healthWarnings
        self.authURL = authURL
        self.daemonReachable = daemonReachable
        self.lastError = lastError
        self.refreshedAt = refreshedAt
    }

    /// Ignores `refreshedAt`, which changes on every fetch and would make every poll look like a change.
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.cliPath == rhs.cliPath
            && lhs.appPath == rhs.appPath
            && lhs.backendState == rhs.backendState
            && lhs.version == rhs.version
            && lhs.tailnetName == rhs.tailnetName
            && lhs.magicDNSSuffix == rhs.magicDNSSuffix
            && lhs.selfNode == rhs.selfNode
            && lhs.peers == rhs.peers
            && lhs.exitNodeID == rhs.exitNodeID
            && lhs.exitNodeOnline == rhs.exitNodeOnline
            && lhs.healthWarnings == rhs.healthWarnings
            && lhs.authURL == rhs.authURL
            && lhs.daemonReachable == rhs.daemonReachable
            && lhs.lastError == rhs.lastError
    }

    public static let empty = TailscaleStatusSnapshot()

    public var isInstalled: Bool {
        cliPath != nil || appPath != nil
    }

    public var isConnected: Bool {
        daemonReachable && backendState == .running
    }

    public var primaryIPv4: String? {
        selfNode?.primaryIPv4
    }

    /// Tailnet device peers excluding Tailscale-managed Mullvad VPN exit nodes.
    public var devicePeers: [TailscalePeer] {
        peers.filter { !$0.isMullvadNode }
    }

    public var onlinePeerCount: Int {
        devicePeers.reduce(0) { $0 + ($1.isOnline ? 1 : 0) }
    }

    public var exitNodeOptions: [TailscalePeer] {
        peers.filter(\.offersExitNode)
    }

    /// Non-location (personal/tailnet) exit node peers.
    public var personalExitNodeOptions: [TailscalePeer] {
        exitNodeOptions.filter { !$0.isLocationBasedExitNode }
    }

    /// Location-based exit nodes grouped alphabetically by country and city, picking the highest-priority
    /// online server for each city and country.
    public var locationExitNodeCountries: [TailscaleExitNodeCountryGroup] {
        let locatedPeers = exitNodeOptions.filter(\.isLocationBasedExitNode)
        guard !locatedPeers.isEmpty else { return [] }

        var peersByCountry: [String: [TailscalePeer]] = [:]
        for peer in locatedPeers {
            guard let loc = peer.location else { continue }
            let countryKey = !loc.countryCode.isEmpty
                ? loc.countryCode
                : loc.country.lowercased()
            peersByCountry[countryKey, default: []].append(peer)
        }

        var countries: [TailscaleExitNodeCountryGroup] = []
        countries.reserveCapacity(peersByCountry.count)

        for (countryKey, countryPeers) in peersByCountry {
            var peersByCity: [String: [TailscalePeer]] = [:]
            for peer in countryPeers {
                guard let loc = peer.location else { continue }
                let cityKey = !loc.city.isEmpty
                    ? loc.city.lowercased()
                    : (!loc.cityCode.isEmpty ? loc.cityCode.lowercased() : peer.id)
                peersByCity[cityKey, default: []].append(peer)
            }

            var cityGroups: [TailscaleExitNodeCityGroup] = []
            cityGroups.reserveCapacity(peersByCity.count)

            for (cityKey, cityPeers) in peersByCity {
                let sortedCityPeers = cityPeers.sorted(by: Self.isHigherPriorityExitNode)
                guard let bestCityPeer = sortedCityPeers.first,
                      let loc = bestCityPeer.location
                else { continue }
                cityGroups.append(
                    TailscaleExitNodeCityGroup(
                        id: "\(countryKey):\(cityKey)",
                        country: loc.country,
                        countryCode: loc.countryCode,
                        city: loc.city,
                        cityCode: loc.cityCode,
                        peers: sortedCityPeers,
                        bestPeer: bestCityPeer
                    )
                )
            }

            cityGroups.sort { lhs, rhs in
                let order = lhs.menuCityTitle.localizedCaseInsensitiveCompare(rhs.menuCityTitle)
                if order != .orderedSame {
                    return order == .orderedAscending
                }
                return lhs.id < rhs.id
            }

            let sortedCountryPeers = countryPeers.sorted(by: Self.isHigherPriorityExitNode)
            guard let bestCountryPeer = sortedCountryPeers.first,
                  let loc = bestCountryPeer.location
            else { continue }

            countries.append(
                TailscaleExitNodeCountryGroup(
                    id: countryKey,
                    country: loc.country,
                    countryCode: loc.countryCode,
                    cities: cityGroups,
                    bestPeer: bestCountryPeer
                )
            )
        }

        countries.sort { lhs, rhs in
            let lhsName = !lhs.country.isEmpty ? lhs.country : lhs.countryCode
            let rhsName = !rhs.country.isEmpty ? rhs.country : rhs.countryCode
            let order = lhsName.localizedCaseInsensitiveCompare(rhsName)
            if order != .orderedSame {
                return order == .orderedAscending
            }
            return lhs.id < rhs.id
        }

        return countries
    }

    private static func isHigherPriorityExitNode(_ lhs: TailscalePeer, _ rhs: TailscalePeer) -> Bool {
        if lhs.isOnline != rhs.isOnline {
            return lhs.isOnline
        }
        let lhsPriority = lhs.location?.priority ?? 0
        let rhsPriority = rhs.location?.priority ?? 0
        if lhsPriority != rhsPriority {
            return lhsPriority > rhsPriority
        }
        let nameOrder = lhs.deviceName.localizedCaseInsensitiveCompare(rhs.deviceName)
        if nameOrder != .orderedSame {
            return nameOrder == .orderedAscending
        }
        return lhs.id < rhs.id
    }

    public var activeExitNode: TailscalePeer? {
        if let active = peers.first(where: { $0.isActiveExitNode }) {
            return active
        }
        if let exitNodeID, !exitNodeID.isEmpty {
            return peers.first(where: { $0.id == exitNodeID })
        }
        return nil
    }
}
