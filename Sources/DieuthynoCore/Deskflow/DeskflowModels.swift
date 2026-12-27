import Foundation

/// Active Deskflow operating role detected from local configuration or overridden by the user.
public enum DeskflowRole: String, Codable, CaseIterable, Equatable, Sendable {
    case server
    case client
    case unconfigured

    public var displayName: String {
        switch self {
        case .server:
            return "Server"
        case .client:
            return "Client"
        case .unconfigured:
            return "Unconfigured"
        }
    }

    public var compactMenuBarLabel: String {
        switch self {
        case .server:
            return "Server"
        case .client:
            return "Client"
        case .unconfigured:
            return "On"
        }
    }
}

/// How dieuthyno starts and stops Deskflow sharing.
public enum DeskflowLaunchMode: String, Codable, CaseIterable, Equatable, Sendable {
    /// Launches and quits `Deskflow.app`.
    case app
    /// Spawns `<Deskflow.app>/Contents/MacOS/deskflow-core` directly without a GUI or extra menu bar icon.
    case headlessCore

    public var displayName: String {
        switch self {
        case .app:
            return "Deskflow App"
        case .headlessCore:
            return "Headless Core (deskflow-core)"
        }
    }

    public var subtitle: String {
        switch self {
        case .app:
            return "Starts and quits the full Deskflow desktop app."
        case .headlessCore:
            return "Runs deskflow-core in the background with no extra menu bar icon."
        }
    }
}

/// Live execution state of Deskflow on this Mac.
public enum DeskflowRunState: Equatable, Sendable {
    case stopped
    case runningApp
    case runningHeadlessCore(managedByDieuthyno: Bool)

    public static func resolve(
        isAppRunning: Bool,
        isCoreDaemonRunning: Bool,
        isManagedCoreRunning: Bool
    ) -> DeskflowRunState {
        if isManagedCoreRunning {
            return .runningHeadlessCore(managedByDieuthyno: true)
        }
        if isAppRunning {
            return .runningApp
        }
        if isCoreDaemonRunning {
            return .runningHeadlessCore(managedByDieuthyno: false)
        }
        return .stopped
    }

    public var isRunning: Bool {
        self != .stopped
    }

    public var isAppRunning: Bool {
        if case .runningApp = self { return true }
        return false
    }

    public var isHeadlessCoreRunning: Bool {
        if case .runningHeadlessCore = self { return true }
        return false
    }

    public var displayName: String {
        switch self {
        case .stopped:
            return "Stopped"
        case .runningApp:
            return "Deskflow App"
        case .runningHeadlessCore(let managed):
            return managed ? "Headless Core (dieuthyno)" : "Headless Core"
        }
    }
}

/// Result of attempting to read Deskflow's local preference/config files from disk.
public enum DeskflowPreferencesAccess: Equatable, Sendable {
    /// At least one local Deskflow settings file was read successfully.
    case readable
    /// macOS App Data privacy blocked reading Deskflow's plist or config file.
    case permissionDenied
    /// No local Deskflow settings file was found on disk.
    case unavailable
}

/// Directional edge between two screens in a Synergy/Deskflow server layout.
public enum DeskflowLinkDirection: String, Codable, CaseIterable, Equatable, Sendable {
    case left
    case right
    case up
    case down

    public var displayName: String {
        switch self {
        case .left: return "Left"
        case .right: return "Right"
        case .up: return "Up"
        case .down: return "Down"
        }
    }

    public var symbolName: String {
        switch self {
        case .left: return "arrow.left"
        case .right: return "arrow.right"
        case .up: return "arrow.up"
        case .down: return "arrow.down"
        }
    }
}

/// A directional neighbor link declared inside `section: links`.
public struct DeskflowScreenLink: Equatable, Hashable, Sendable {
    public var sourceScreen: String
    public var direction: DeskflowLinkDirection
    public var targetScreen: String
    /// Optional edge percentage range such as `"(0,50)"`.
    public var rangeDescription: String?

    public init(
        sourceScreen: String,
        direction: DeskflowLinkDirection,
        targetScreen: String,
        rangeDescription: String? = nil
    ) {
        self.sourceScreen = sourceScreen
        self.direction = direction
        self.targetScreen = targetScreen
        self.rangeDescription = rangeDescription
    }

    public var summary: String {
        let edge = rangeDescription.map { "\(direction.rawValue)\($0)" } ?? direction.rawValue
        return "\(sourceScreen) → \(targetScreen) (\(edge))"
    }
}

/// Parsed Synergy/Deskflow server screen topology from `section: screens`, `links`, `aliases`, and `options`.
public struct DeskflowScreenLayout: Equatable, Sendable {
    public var screens: [String]
    public var links: [DeskflowScreenLink]
    public var aliases: [String: [String]]
    public var options: [String: String]

    public init(
        screens: [String] = [],
        links: [DeskflowScreenLink] = [],
        aliases: [String: [String]] = [:],
        options: [String: String] = [:]
    ) {
        self.screens = screens
        self.links = links
        self.aliases = aliases
        self.options = options
    }

    public var isEmpty: Bool {
        screens.isEmpty && links.isEmpty && aliases.isEmpty && options.isEmpty
    }
}

/// Consolidated settings read from `org.deskflow.deskflow.plist` and `Deskflow.conf`.
public struct DeskflowParsedSettings: Equatable, Sendable {
    public var role: DeskflowRole
    public var screenName: String?
    public var serverAddress: String?
    public var bindInterface: String?
    public var configuredPort: Int?
    public var tlsEnabled: Bool?
    public var useExternalConfig: Bool
    /// The flag as written in the settings source, `nil` when the source does not mention it.
    public var explicitUseExternalConfig: Bool?
    public var externalConfigPath: String?
    public var layout: DeskflowScreenLayout

    public init(
        role: DeskflowRole = .unconfigured,
        screenName: String? = nil,
        serverAddress: String? = nil,
        bindInterface: String? = nil,
        configuredPort: Int? = nil,
        tlsEnabled: Bool? = nil,
        useExternalConfig: Bool = false,
        externalConfigPath: String? = nil,
        layout: DeskflowScreenLayout = DeskflowScreenLayout()
    ) {
        self.role = role
        self.screenName = screenName
        self.serverAddress = serverAddress
        self.bindInterface = bindInterface
        self.configuredPort = configuredPort
        self.tlsEnabled = tlsEnabled
        self.useExternalConfig = useExternalConfig
        self.externalConfigPath = externalConfigPath
        self.layout = layout
    }

    public var port: Int {
        configuredPort ?? DeskflowConfigParser.defaultPort
    }

    public var tlsStatusLabel: String {
        switch tlsEnabled {
        case .some(true):
            return "TLS On"
        case .some(false):
            return "TLS Off"
        case .none:
            return "TLS Default"
        }
    }
}

/// Local Mac hostname and primary LAN IPv4 address for easy Deskflow pairing.
public struct DeskflowNetworkInfo: Equatable, Sendable {
    public var hostName: String
    public var primaryIPv4: String?

    public init(hostName: String = "", primaryIPv4: String? = nil) {
        self.hostName = hostName
        self.primaryIPv4 = primaryIPv4
    }

    /// Best value to copy and paste into a remote Deskflow client's Server Address field.
    public var preferredPairingTarget: String? {
        if let ip = primaryIPv4?.trimmingCharacters(in: .whitespacesAndNewlines), !ip.isEmpty {
            return ip
        }
        let host = hostName.trimmingCharacters(in: .whitespacesAndNewlines)
        return host.isEmpty ? nil : host
    }

    public var pairingSummary: String {
        let host = hostName.trimmingCharacters(in: .whitespacesAndNewlines)
        if let ip = primaryIPv4?.trimmingCharacters(in: .whitespacesAndNewlines), !ip.isEmpty {
            return host.isEmpty ? ip : "\(ip) · \(host)"
        }
        return host.isEmpty ? "Unavailable" : host
    }
}

/// Complete point-in-time snapshot of Deskflow's installation, runtime, settings, and local pairing info.
public struct DeskflowStatusSnapshot: Equatable, Sendable {
    public var isInstalled: Bool
    public var applicationPath: String?
    public var coreBinaryPath: String?
    public var runState: DeskflowRunState
    public var isCoreDaemonActive: Bool
    public var settings: DeskflowParsedSettings
    public var preferencesAccess: DeskflowPreferencesAccess
    public var settingsSourcePaths: [String]
    public var detectedServerConfigPath: String?
    public var networkInfo: DeskflowNetworkInfo

    public init(
        isInstalled: Bool = false,
        applicationPath: String? = nil,
        coreBinaryPath: String? = nil,
        runState: DeskflowRunState = .stopped,
        isCoreDaemonActive: Bool = false,
        settings: DeskflowParsedSettings = DeskflowParsedSettings(),
        preferencesAccess: DeskflowPreferencesAccess = .unavailable,
        settingsSourcePaths: [String] = [],
        detectedServerConfigPath: String? = nil,
        networkInfo: DeskflowNetworkInfo = DeskflowNetworkInfo()
    ) {
        self.isInstalled = isInstalled
        self.applicationPath = applicationPath
        self.coreBinaryPath = coreBinaryPath
        self.runState = runState
        self.isCoreDaemonActive = isCoreDaemonActive
        self.settings = settings
        self.preferencesAccess = preferencesAccess
        self.settingsSourcePaths = settingsSourcePaths
        self.detectedServerConfigPath = detectedServerConfigPath
        self.networkInfo = networkInfo
    }

    public var hasCoreBinary: Bool {
        coreBinaryPath != nil
    }

    public var isSharingActive: Bool {
        runState.isRunning
    }

    public static let notDetected = DeskflowStatusSnapshot()
}
