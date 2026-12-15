import Foundation

/// Presentation style for the FotMob utility when pinned to the menu bar.
public enum FotMobMenuBarStyle: String, Codable, CaseIterable, Identifiable, Equatable, Sendable {
    /// Shows the live score during a match, otherwise the next upcoming kickoff (or last result if none scheduled).
    case liveOrNext
    /// Shows compact text only while a match is actively live; icon-only otherwise.
    case liveOnly
    /// Shows the live score during a match, otherwise the last completed result and next fixture.
    case lastAndNext
    /// Always shows only the utility icon with no accompanying text.
    case iconOnly

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .liveOrNext:
            return "Live or Next"
        case .liveOnly:
            return "Live Only"
        case .lastAndNext:
            return "Last & Next"
        case .iconOnly:
            return "Icon Only"
        }
    }

    public var summaryText: String {
        switch self {
        case .liveOrNext:
            return "Shows live score during matches and compact next kickoff otherwise."
        case .liveOnly:
            return "Shows text only while your team is playing live."
        case .lastAndNext:
            return "Shows live score during matches, or last result alongside next fixture."
        case .iconOnly:
            return "Shows only the icon in the menu bar."
        }
    }
}

/// Persistent user configuration for the FotMob utility.
public struct FotMobConfiguration: Codable, Equatable, Sendable {
    public static let minLiveRefreshSeconds = 30
    public static let maxLiveRefreshSeconds = 60
    public static let defaultLiveRefreshSeconds = 45

    public static let minIdleRefreshMinutes = 15
    public static let maxIdleRefreshMinutes = 240
    public static let defaultIdleRefreshMinutes = 60
    public static let presetIdleRefreshMinutes = [15, 30, 60, 120]

    /// Whether the utility is enabled.
    public var isEnabled: Bool

    /// Selected FotMob team numeric identifier.
    public var selectedTeamID: Int?

    /// Cached display name for the selected team (refreshed whenever team data loads).
    public var selectedTeamName: String?

    /// Cached short name for the selected team.
    public var selectedTeamShortName: String?

    /// Display mode when pinned to the menu bar.
    public var menuBarStyle: FotMobMenuBarStyle

    /// Polling interval in seconds while a match is live (`30...60`, default `45`).
    public var liveRefreshSeconds: Int {
        didSet {
            liveRefreshSeconds = Self.clampLiveRefreshSeconds(liveRefreshSeconds)
        }
    }

    /// Polling interval in minutes between matches (`15...240`, default `60`).
    public var idleRefreshMinutes: Int {
        didSet {
            idleRefreshMinutes = Self.clampIdleRefreshMinutes(idleRefreshMinutes)
        }
    }

    public init(
        isEnabled: Bool = true,
        selectedTeamID: Int? = nil,
        selectedTeamName: String? = nil,
        selectedTeamShortName: String? = nil,
        menuBarStyle: FotMobMenuBarStyle = .iconOnly,
        liveRefreshSeconds: Int = FotMobConfiguration.defaultLiveRefreshSeconds,
        idleRefreshMinutes: Int = FotMobConfiguration.defaultIdleRefreshMinutes
    ) {
        self.isEnabled = isEnabled
        self.selectedTeamID = selectedTeamID
        self.selectedTeamName = selectedTeamName
        self.selectedTeamShortName = selectedTeamShortName
        self.menuBarStyle = menuBarStyle
        self.liveRefreshSeconds = Self.clampLiveRefreshSeconds(liveRefreshSeconds)
        self.idleRefreshMinutes = Self.clampIdleRefreshMinutes(idleRefreshMinutes)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        self.selectedTeamID = try container.decodeIfPresent(Int.self, forKey: .selectedTeamID)
        self.selectedTeamName = try container.decodeIfPresent(String.self, forKey: .selectedTeamName)
        self.selectedTeamShortName = try container.decodeIfPresent(String.self, forKey: .selectedTeamShortName)
        self.menuBarStyle = (try? container.decodeIfPresent(FotMobMenuBarStyle.self, forKey: .menuBarStyle))
            ?? .iconOnly
        let decodedLive = try container.decodeIfPresent(Int.self, forKey: .liveRefreshSeconds)
            ?? Self.defaultLiveRefreshSeconds
        self.liveRefreshSeconds = Self.clampLiveRefreshSeconds(decodedLive)
        let decodedIdle = try container.decodeIfPresent(Int.self, forKey: .idleRefreshMinutes)
            ?? Self.defaultIdleRefreshMinutes
        self.idleRefreshMinutes = Self.clampIdleRefreshMinutes(decodedIdle)
    }

    public var hasSelectedTeam: Bool {
        if let id = selectedTeamID, id > 0 {
            return true
        }
        return false
    }

    public static func clampLiveRefreshSeconds(_ value: Int) -> Int {
        min(max(value, minLiveRefreshSeconds), maxLiveRefreshSeconds)
    }

    public static func clampIdleRefreshMinutes(_ value: Int) -> Int {
        min(max(value, minIdleRefreshMinutes), maxIdleRefreshMinutes)
    }
}
