import Foundation

/// Represents a football club/team tracked in FotMob.
public struct FotMobTeam: Identifiable, Codable, Equatable, Sendable {
    public let id: Int
    public let name: String
    public let shortName: String?
    public let country: String?
    public let primaryColorHex: String?

    public init(
        id: Int,
        name: String,
        shortName: String? = nil,
        country: String? = nil,
        primaryColorHex: String? = nil
    ) {
        self.id = id
        self.name = name
        self.shortName = shortName
        self.country = country
        self.primaryColorHex = primaryColorHex
    }

    public var crestURL: URL? {
        Self.crestURL(forTeamID: id)
    }

    public var pageURL: URL? {
        Self.pageURL(forTeamID: id)
    }

    public var abbreviation: String {
        Self.abbreviation(name: name, shortName: shortName)
    }

    public static func crestURL(forTeamID teamID: Int) -> URL? {
        guard teamID > 0 else { return nil }
        return URL(string: "https://images.fotmob.com/image_resources/logo/teamlogo/\(teamID)_small.png")
    }

    public static func pageURL(forTeamID teamID: Int) -> URL? {
        guard teamID > 0 else { return nil }
        return URL(string: "https://www.fotmob.com/teams/\(teamID)/overview")
    }

    /// Produces a compact uppercase 3-letter code for menu bar badges and compact scorelines.
    public static func abbreviation(name: String, shortName: String?) -> String {
        if let short = shortName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !short.isEmpty,
           short.count <= 4,
           !short.contains(" ") {
            return short.uppercased()
        }

        let cleaned = name
            .folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US_POSIX"))
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let rawWords = cleaned
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }

        let ignoredPrefixes: Set<String> = ["fc", "cf", "ac", "sc", "afc", "fk", "sk", "cd", "ud", "sd", "as", "ss"]
        let meaningfulWords = rawWords.filter { !ignoredPrefixes.contains($0.lowercased()) }
        let words = meaningfulWords.isEmpty ? rawWords : meaningfulWords

        guard let first = words.first else {
            return "TBD"
        }

        if words.count == 1 {
            return String(first.prefix(3)).uppercased()
        }

        if words.count >= 3 {
            let initials = words.prefix(3).compactMap { $0.first }
            return String(initials).uppercased()
        }

        // Two words (e.g., "Manchester City" -> "MCI", "Real Madrid" -> "RMA", "Aston Villa" -> "AVI")
        let second = words[1]
        return "\(first.prefix(1))\(second.prefix(2))".uppercased()
    }
}

/// Team search suggestion returned from FotMob search or curated presets.
public struct FotMobTeamSearchResult: Identifiable, Codable, Equatable, Sendable {
    public let id: Int
    public let name: String
    public let shortName: String?
    public let country: String?
    public let leagueName: String?

    public init(
        id: Int,
        name: String,
        shortName: String? = nil,
        country: String? = nil,
        leagueName: String? = nil
    ) {
        self.id = id
        self.name = name
        self.shortName = shortName
        self.country = country
        self.leagueName = leagueName
    }

    public var crestURL: URL? {
        FotMobTeam.crestURL(forTeamID: id)
    }

    public var pageURL: URL? {
        FotMobTeam.pageURL(forTeamID: id)
    }

    public var subtitle: String? {
        let parts = [leagueName, country]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Curated fallback list of popular clubs with verified FotMob team IDs.
    public static let popularTeams: [FotMobTeamSearchResult] = [
        FotMobTeamSearchResult(id: 8650, name: "Liverpool", shortName: "LIV", country: "ENG", leagueName: "Premier League"),
        FotMobTeamSearchResult(id: 9825, name: "Arsenal", shortName: "ARS", country: "ENG", leagueName: "Premier League"),
        FotMobTeamSearchResult(id: 8456, name: "Manchester City", shortName: "MCI", country: "ENG", leagueName: "Premier League"),
        FotMobTeamSearchResult(id: 8455, name: "Chelsea", shortName: "CHE", country: "ENG", leagueName: "Premier League"),
        FotMobTeamSearchResult(id: 10260, name: "Manchester United", shortName: "MUN", country: "ENG", leagueName: "Premier League"),
        FotMobTeamSearchResult(id: 8586, name: "Tottenham Hotspur", shortName: "TOT", country: "ENG", leagueName: "Premier League"),
        FotMobTeamSearchResult(id: 8633, name: "Real Madrid", shortName: "RMA", country: "ESP", leagueName: "LaLiga"),
        FotMobTeamSearchResult(id: 8634, name: "Barcelona", shortName: "BAR", country: "ESP", leagueName: "LaLiga"),
        FotMobTeamSearchResult(id: 9906, name: "Atlético Madrid", shortName: "ATM", country: "ESP", leagueName: "LaLiga"),
        FotMobTeamSearchResult(id: 9823, name: "Bayern Munich", shortName: "BAY", country: "GER", leagueName: "Bundesliga"),
        FotMobTeamSearchResult(id: 9789, name: "Borussia Dortmund", shortName: "BVB", country: "GER", leagueName: "Bundesliga"),
        FotMobTeamSearchResult(id: 9847, name: "Paris Saint-Germain", shortName: "PSG", country: "FRA", leagueName: "Ligue 1"),
        FotMobTeamSearchResult(id: 8636, name: "Inter Milan", shortName: "INT", country: "ITA", leagueName: "Serie A"),
        FotMobTeamSearchResult(id: 8564, name: "AC Milan", shortName: "MIL", country: "ITA", leagueName: "Serie A"),
        FotMobTeamSearchResult(id: 9885, name: "Juventus", shortName: "JUV", country: "ITA", leagueName: "Serie A"),
        FotMobTeamSearchResult(id: 10261, name: "Newcastle United", shortName: "NEW", country: "ENG", leagueName: "Premier League")
    ]
}

/// Lifecycle status of a football match.
public enum FotMobMatchStatus: Codable, Equatable, Sendable {
    case scheduled
    case live(clock: String?)
    case finished
    case postponed
    case cancelled

    public var isLive: Bool {
        if case .live = self { return true }
        return false
    }

    public var isFinished: Bool {
        self == .finished
    }

    public var isScheduled: Bool {
        self == .scheduled
    }

    public var isDisrupted: Bool {
        self == .postponed || self == .cancelled
    }

    /// Formatted clock label for live matches (e.g. `"67'"`, `"HT"`, `"90+3'"`, or `"LIVE"`).
    public var liveClockDisplay: String? {
        guard case .live(let clock) = self else { return nil }
        if let trimmed = clock?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
            return trimmed
        }
        return "LIVE"
    }

    public var statusBadgeText: String {
        switch self {
        case .live:
            return liveClockDisplay ?? "LIVE"
        case .finished:
            return "FT"
        case .postponed:
            return "PPD"
        case .cancelled:
            return "CANC"
        case .scheduled:
            return "SCHED"
        }
    }
}

/// Match outcome from the selected team's perspective.
public enum FotMobMatchOutcome: String, Codable, Equatable, Sendable {
    case win
    case draw
    case loss

    public var badgeText: String {
        switch self {
        case .win: return "W"
        case .draw: return "D"
        case .loss: return "L"
        }
    }

    public var displayName: String {
        switch self {
        case .win: return "Win"
        case .draw: return "Draw"
        case .loss: return "Loss"
        }
    }
}

/// One side (home or away) participating in a match.
public struct FotMobMatchSide: Codable, Equatable, Sendable {
    public let id: Int
    public let name: String
    public let shortName: String?
    public let score: Int?

    public init(
        id: Int,
        name: String,
        shortName: String? = nil,
        score: Int? = nil
    ) {
        self.id = id
        self.name = name
        self.shortName = shortName
        self.score = score
    }

    public var crestURL: URL? {
        FotMobTeam.crestURL(forTeamID: id)
    }

    public var abbreviation: String {
        FotMobTeam.abbreviation(name: name, shortName: shortName)
    }
}

/// A parsed FotMob fixture or completed/live match.
public struct FotMobMatch: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let home: FotMobMatchSide
    public let away: FotMobMatchSide
    public let status: FotMobMatchStatus
    public let kickoff: Date?
    public let tournamentName: String?
    public let pagePath: String?
    public let reasonShort: String?

    public init(
        id: String,
        home: FotMobMatchSide,
        away: FotMobMatchSide,
        status: FotMobMatchStatus,
        kickoff: Date? = nil,
        tournamentName: String? = nil,
        pagePath: String? = nil,
        reasonShort: String? = nil
    ) {
        self.id = id
        self.home = home
        self.away = away
        self.status = status
        self.kickoff = kickoff
        self.tournamentName = tournamentName
        self.pagePath = pagePath
        self.reasonShort = reasonShort
    }

    /// Deep-link URL to open this match directly on FotMob.
    public var matchURL: URL? {
        if let rawPath = pagePath?.trimmingCharacters(in: .whitespacesAndNewlines), !rawPath.isEmpty {
            if rawPath.hasPrefix("https://") || rawPath.hasPrefix("http://") {
                return URL(string: rawPath)
            }
            let normalized = rawPath.hasPrefix("/") ? rawPath : "/\(rawPath)"
            return URL(string: "https://www.fotmob.com\(normalized)")
        }
        let trimmedID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty else { return nil }
        return URL(string: "https://www.fotmob.com/matches/\(trimmedID)")
    }

    /// Spaced scoreline such as `"2 - 1"` when scores are available.
    public var scoreDisplay: String? {
        guard let h = home.score, let a = away.score else { return nil }
        return "\(h) - \(a)"
    }

    /// Compact scoreline such as `"2-1"` when scores are available.
    public var compactScoreDisplay: String? {
        guard let h = home.score, let a = away.score else { return nil }
        return "\(h)-\(a)"
    }

    public func isHome(teamID: Int) -> Bool {
        home.id == teamID
    }

    public func teamSide(forTeamID teamID: Int) -> FotMobMatchSide {
        home.id == teamID ? home : away
    }

    public func opponent(forTeamID teamID: Int) -> FotMobMatchSide {
        home.id == teamID ? away : home
    }

    public func venueBadge(forTeamID teamID: Int) -> String {
        isHome(teamID: teamID) ? "H" : "A"
    }

    public func venueLabel(forTeamID teamID: Int) -> String {
        isHome(teamID: teamID) ? "Home" : "Away"
    }

    public func scoreForTeam(teamID: Int) -> (team: Int, opponent: Int)? {
        guard let homeScore = home.score, let awayScore = away.score else { return nil }
        if home.id == teamID {
            return (homeScore, awayScore)
        }
        if away.id == teamID {
            return (awayScore, homeScore)
        }
        return nil
    }

    /// Computes Win / Draw / Loss from the specified team's perspective for finished matches.
    public func outcome(forTeamID teamID: Int) -> FotMobMatchOutcome? {
        guard status.isFinished, let scores = scoreForTeam(teamID: teamID) else {
            return nil
        }
        if scores.team > scores.opponent {
            return .win
        } else if scores.team < scores.opponent {
            return .loss
        } else {
            return .draw
        }
    }
}

/// Cached snapshot of a tracked team's latest live/completed match and upcoming fixture.
public struct FotMobTeamSnapshot: Codable, Equatable, Sendable {
    public let team: FotMobTeam
    public let currentOrLastMatch: FotMobMatch?
    public let nextMatch: FotMobMatch?
    public let fetchedAt: Date

    public init(
        team: FotMobTeam,
        currentOrLastMatch: FotMobMatch?,
        nextMatch: FotMobMatch?,
        fetchedAt: Date
    ) {
        self.team = team
        self.currentOrLastMatch = currentOrLastMatch
        self.nextMatch = nextMatch
        self.fetchedAt = fetchedAt
    }

    public var isLive: Bool {
        currentOrLastMatch?.status.isLive == true
    }

    public var liveMatch: FotMobMatch? {
        isLive ? currentOrLastMatch : nil
    }

    public var lastCompletedMatch: FotMobMatch? {
        guard let match = currentOrLastMatch, match.status.isFinished else { return nil }
        return match
    }
}
