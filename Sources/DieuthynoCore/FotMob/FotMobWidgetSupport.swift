import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Shared identifiers, paths, and deep-link URLs for the FotMob Notification Centre widget.
public enum FotMobWidgetConstants {
    public static let widgetKind = "com.orvoss.dieuthyno.fotmob.widget"
    public static let hostBundleIdentifier = "com.orvoss.dieuthyno"
    public static let widgetBundleIdentifier = "com.orvoss.dieuthyno.fotmob-widget"
    public static let urlScheme = "dieuthyno"

    public static let configDefaultsKey = "dieuthyno.utility.fotmob.configuration"
    public static let snapshotDefaultsKey = "dieuthyno.utility.fotmob.cachedSnapshot"

    public static let sharedDirectoryRelativePath = "Library/Application Support/dieuthyno"
    public static let stateFilename = "fotmob-widget.json"
    public static let crestsDirectoryName = "fotmob-crests"

    public static let settingsURL = URL(string: "dieuthyno://fotmob/settings")!
    public static let openURL = URL(string: "dieuthyno://fotmob/open")!
    public static let refreshURL = URL(string: "dieuthyno://fotmob/refresh")!
}

/// Deep-link actions triggered by tapping the FotMob widget.
public enum FotMobDeepLink: Equatable, Sendable {
    case settings
    case open
    case refresh

    /// True for the FotMob web links the widget uses for matches and team pages. WidgetKit can
    /// hand these to the host app, which then has to open them in the browser.
    public static func isFotMobWebURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else {
            return false
        }
        return host == "fotmob.com" || host.hasSuffix(".fotmob.com")
    }

    /// Parses a `dieuthyno://fotmob/...` URL into a strongly typed FotMob deep link.
    public static func parse(_ url: URL) -> FotMobDeepLink? {
        guard let scheme = url.scheme?.lowercased(),
              scheme == FotMobWidgetConstants.urlScheme,
              let host = url.host?.lowercased(),
              host == "fotmob"
        else {
            return nil
        }

        let action = url.pathComponents
            .first(where: { $0 != "/" && !$0.isEmpty })?
            .lowercased()

        switch action {
        case "settings":
            return .settings
        case "refresh":
            return .refresh
        case nil, "open":
            return .open
        default:
            return nil
        }
    }
}

/// Shared state persisted by the host app and read by the FotMob WidgetKit extension.
public struct FotMobWidgetState: Codable, Equatable, Sendable {
    public let configuration: FotMobConfiguration
    public let snapshot: FotMobTeamSnapshot?
    public let updatedAt: Date

    public init(
        configuration: FotMobConfiguration,
        snapshot: FotMobTeamSnapshot?,
        updatedAt: Date = Date()
    ) {
        self.configuration = configuration
        self.snapshot = snapshot
        self.updatedAt = updatedAt
    }

    public var isEnabled: Bool {
        configuration.isEnabled
    }

    public var selectedTeamID: Int? {
        configuration.selectedTeamID
    }

    public var hasSelectedTeam: Bool {
        configuration.hasSelectedTeam
    }

    /// Returns the cached snapshot only when it belongs to the currently selected team.
    public var matchingSnapshot: FotMobTeamSnapshot? {
        guard let selectedID = configuration.selectedTeamID,
              let snapshot,
              snapshot.team.id == selectedID
        else {
            return nil
        }
        return snapshot
    }

    /// Default URL opened when the user clicks the widget surface (e.g. Small widget).
    public var primaryActionURL: URL {
        guard isEnabled, hasSelectedTeam else {
            return FotMobWidgetConstants.settingsURL
        }
        if let liveURL = matchingSnapshot?.liveMatch?.matchURL {
            return liveURL
        }
        if let teamURL = matchingSnapshot?.team.pageURL
            ?? configuration.selectedTeamID.flatMap(FotMobTeam.pageURL(forTeamID:)) {
            return teamURL
        }
        return FotMobWidgetConstants.settingsURL
    }

    /// Deduplicated positive FotMob team IDs whose crests may be displayed by the widget.
    public var referencedTeamIDs: [Int] {
        var seen: Set<Int> = []
        var ids: [Int] = []

        func appendIfValid(_ id: Int?) {
            guard let id, id > 0, seen.insert(id).inserted else { return }
            ids.append(id)
        }

        appendIfValid(configuration.selectedTeamID)
        if let snap = matchingSnapshot {
            appendIfValid(snap.team.id)
            appendIfValid(snap.currentOrLastMatch?.home.id)
            appendIfValid(snap.currentOrLastMatch?.away.id)
            appendIfValid(snap.nextMatch?.home.id)
            appendIfValid(snap.nextMatch?.away.id)
        }
        return ids
    }
}

/// File-backed and defaults-fallback store connecting the unsandboxed `dieuthyno` host app
/// with the sandboxed `DieuthynoFotMobWidget` extension.
public struct FotMobWidgetStore: Sendable {
    public let baseDirectoryURL: URL

    public init(baseDirectoryURL: URL? = nil) {
        self.baseDirectoryURL = baseDirectoryURL ?? Self.defaultSharedDirectoryURL()
    }

    public var stateFileURL: URL {
        baseDirectoryURL.appendingPathComponent(FotMobWidgetConstants.stateFilename, isDirectory: false)
    }

    public var crestsDirectoryURL: URL {
        baseDirectoryURL.appendingPathComponent(FotMobWidgetConstants.crestsDirectoryName, isDirectory: true)
    }

    /// Resolves `~/Library/Application Support/dieuthyno` using the real user home directory
    /// from `getpwuid` so sandboxed extensions resolve the same path as the host app.
    public static func defaultSharedDirectoryURL() -> URL {
        realUserHomeDirectoryURL()
            .appendingPathComponent(FotMobWidgetConstants.sharedDirectoryRelativePath, isDirectory: true)
    }

    public static func realUserHomeDirectoryURL() -> URL {
        if let pw = getpwuid(getuid()), let homeDir = pw.pointee.pw_dir {
            return URL(fileURLWithFileSystemRepresentation: homeDir, isDirectory: true, relativeTo: nil)
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }

    public func saveState(_ state: FotMobWidgetState) throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: baseDirectoryURL.path) {
            try fm.createDirectory(at: baseDirectoryURL, withIntermediateDirectories: true)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(state)
        try data.write(to: stateFileURL, options: .atomic)
    }

    public func loadState() -> FotMobWidgetState? {
        guard let data = try? Data(contentsOf: stateFileURL) else {
            return nil
        }
        return try? JSONDecoder().decode(FotMobWidgetState.self, from: data)
    }

    public func loadStateFromHostDefaults(
        suiteName: String = FotMobWidgetConstants.hostBundleIdentifier
    ) -> FotMobWidgetState? {
        guard let defaults = UserDefaults(suiteName: suiteName),
              let configData = defaults.data(forKey: FotMobWidgetConstants.configDefaultsKey),
              let config = try? JSONDecoder().decode(FotMobConfiguration.self, from: configData)
        else {
            return nil
        }

        let snapshot: FotMobTeamSnapshot?
        if let snapshotData = defaults.data(forKey: FotMobWidgetConstants.snapshotDefaultsKey),
           let decoded = try? JSONDecoder().decode(FotMobTeamSnapshot.self, from: snapshotData),
           decoded.team.id == config.selectedTeamID {
            snapshot = decoded
        } else {
            snapshot = nil
        }

        return FotMobWidgetState(
            configuration: config,
            snapshot: snapshot,
            updatedAt: snapshot?.fetchedAt ?? Date.distantPast
        )
    }

    /// Loads the shared widget state from the JSON file, falling back to host UserDefaults
    /// when the file has not yet been written.
    public func loadBestAvailableState(
        hostDefaultsSuiteName: String? = FotMobWidgetConstants.hostBundleIdentifier
    ) -> FotMobWidgetState? {
        let fileState = loadState()
        let defaultsState = hostDefaultsSuiteName.flatMap { loadStateFromHostDefaults(suiteName: $0) }

        switch (fileState, defaultsState) {
        case (let file?, nil):
            return file
        case (nil, let fallback?):
            return fallback
        case (nil, nil):
            return nil
        case (let file?, let fallback?):
            // File state is written explicitly on every config/snapshot change with an accurate updatedAt.
            // Only merge a newer snapshot from defaults if both agree on the same team.
            if file.configuration.selectedTeamID == fallback.configuration.selectedTeamID,
               let teamID = file.configuration.selectedTeamID {
                let freshest = Self.selectFresherSnapshot(
                    primary: file.matchingSnapshot,
                    secondary: fallback.matchingSnapshot,
                    expectedTeamID: teamID
                )
                return FotMobWidgetState(
                    configuration: file.configuration,
                    snapshot: freshest,
                    updatedAt: file.updatedAt
                )
            }
            return file
        }
    }

    public func crestFileURL(forTeamID teamID: Int) -> URL? {
        guard teamID > 0 else { return nil }
        return crestsDirectoryURL.appendingPathComponent("\(teamID).png", isDirectory: false)
    }

    public func saveCrestData(_ data: Data, forTeamID teamID: Int) throws {
        guard let url = crestFileURL(forTeamID: teamID), !data.isEmpty else { return }
        let fm = FileManager.default
        if !fm.fileExists(atPath: crestsDirectoryURL.path) {
            try fm.createDirectory(at: crestsDirectoryURL, withIntermediateDirectories: true)
        }
        try data.write(to: url, options: .atomic)
    }

    public func loadCrestData(forTeamID teamID: Int) -> Data? {
        guard let url = crestFileURL(forTeamID: teamID),
              let data = try? Data(contentsOf: url),
              !data.isEmpty
        else {
            return nil
        }
        return data
    }

    /// Picks the fresher snapshot belonging to `expectedTeamID` from two candidates.
    public static func selectFresherSnapshot(
        primary: FotMobTeamSnapshot?,
        secondary: FotMobTeamSnapshot?,
        expectedTeamID: Int
    ) -> FotMobTeamSnapshot? {
        let validPrimary = primary?.team.id == expectedTeamID ? primary : nil
        let validSecondary = secondary?.team.id == expectedTeamID ? secondary : nil

        switch (validPrimary, validSecondary) {
        case (let a?, let b?):
            return a.fetchedAt >= b.fetchedAt ? a : b
        case (let a?, nil):
            return a
        case (nil, let b?):
            return b
        case (nil, nil):
            return nil
        }
    }
}

/// Pure-Swift WidgetKit timeline refresh & staleness policy for the FotMob widget.
public enum FotMobWidgetTimelinePolicy {
    /// Minimum timeline reload interval while a match is live (2 minutes, budget-friendly for WidgetKit).
    public static let minLiveReloadSeconds: TimeInterval = 120
    /// Reload interval during the kickoff-imminent window (3 minutes).
    public static let kickoffImminentReloadSeconds: TimeInterval = 180
    /// Reload interval on match day before the imminent window (15 minutes).
    public static let matchDayReloadSeconds: TimeInterval = 900
    /// Minimum reload interval when idle between matches (30 minutes).
    public static let minIdleReloadSeconds: TimeInterval = 1800
    /// Retry interval after a failed network refresh (5 minutes).
    public static let errorRetrySeconds: TimeInterval = 300
    /// Safety floor so WidgetKit reload dates are never scheduled in the past or too tightly.
    public static let minScheduledDelaySeconds: TimeInterval = 60

    /// Returns `true` when the widget should fetch fresh FotMob data instead of reusing `snapshot`.
    public static func shouldFetchFreshData(
        snapshot: FotMobTeamSnapshot?,
        configuration: FotMobConfiguration,
        now: Date = Date()
    ) -> Bool {
        guard configuration.isEnabled,
              let teamID = configuration.selectedTeamID,
              teamID > 0
        else {
            return false
        }
        guard let snapshot, snapshot.team.id == teamID else {
            return true
        }

        let age = now.timeIntervalSince(snapshot.fetchedAt)
        if age < 0 {
            return false
        }

        if snapshot.isLive {
            let liveThreshold = max(45, TimeInterval(FotMobConfiguration.clampLiveRefreshSeconds(configuration.liveRefreshSeconds)))
            return age >= liveThreshold
        }

        if let kickoff = snapshot.nextMatch?.kickoff {
            let secondsUntilKickoff = kickoff.timeIntervalSince(now)
            if secondsUntilKickoff <= FotMobPollingPolicy.imminentBeforeKickoffSeconds
                && secondsUntilKickoff >= -FotMobPollingPolicy.imminentAfterKickoffSeconds {
                return age >= FotMobPollingPolicy.imminentPollSeconds
            }
            if secondsUntilKickoff > FotMobPollingPolicy.imminentBeforeKickoffSeconds
                && secondsUntilKickoff <= FotMobPollingPolicy.matchDayWindowSeconds {
                return age >= 600
            }
        }

        let idleThreshold = max(900, TimeInterval(FotMobConfiguration.clampIdleRefreshMinutes(configuration.idleRefreshMinutes) * 60))
        return age >= idleThreshold
    }

    /// Computes the next WidgetKit timeline reload date, or `nil` when `.never` should be used.
    public static func nextReloadDate(
        state: FotMobWidgetState?,
        snapshot: FotMobTeamSnapshot?,
        fetchFailed: Bool = false,
        now: Date = Date()
    ) -> Date? {
        guard let state, state.isEnabled, state.hasSelectedTeam else {
            return nil
        }

        if fetchFailed {
            return now.addingTimeInterval(errorRetrySeconds)
        }

        if snapshot?.isLive == true {
            let liveSeconds = max(
                minLiveReloadSeconds,
                TimeInterval(FotMobConfiguration.clampLiveRefreshSeconds(state.configuration.liveRefreshSeconds))
            )
            return now.addingTimeInterval(liveSeconds)
        }

        let idleSeconds = max(
            minIdleReloadSeconds,
            TimeInterval(FotMobConfiguration.clampIdleRefreshMinutes(state.configuration.idleRefreshMinutes) * 60)
        )

        if let kickoff = snapshot?.nextMatch?.kickoff {
            let secondsUntilKickoff = kickoff.timeIntervalSince(now)

            if secondsUntilKickoff <= FotMobPollingPolicy.imminentBeforeKickoffSeconds
                && secondsUntilKickoff >= -FotMobPollingPolicy.imminentAfterKickoffSeconds {
                return now.addingTimeInterval(kickoffImminentReloadSeconds)
            }

            if secondsUntilKickoff > FotMobPollingPolicy.imminentBeforeKickoffSeconds
                && secondsUntilKickoff <= FotMobPollingPolicy.matchDayWindowSeconds {
                let imminentStart = kickoff.addingTimeInterval(-FotMobPollingPolicy.imminentBeforeKickoffSeconds)
                let candidate = min(now.addingTimeInterval(matchDayReloadSeconds), imminentStart)
                return max(candidate, now.addingTimeInterval(minScheduledDelaySeconds))
            }

            if secondsUntilKickoff > FotMobPollingPolicy.matchDayWindowSeconds {
                let matchDayStart = kickoff.addingTimeInterval(-FotMobPollingPolicy.matchDayWindowSeconds)
                let candidate = min(now.addingTimeInterval(idleSeconds), matchDayStart)
                return max(candidate, now.addingTimeInterval(minScheduledDelaySeconds))
            }
        }

        return now.addingTimeInterval(idleSeconds)
    }

    /// Generates forward-dated entry timestamps between `now` and `reloadDate` so countdown text
    /// stays accurate without triggering extra network reloads.
    public static func entryDates(
        snapshot: FotMobTeamSnapshot?,
        now: Date = Date(),
        reloadDate: Date?
    ) -> [Date] {
        var dates: [Date] = [now]
        guard let snapshot,
              !snapshot.isLive,
              let kickoff = snapshot.nextMatch?.kickoff,
              kickoff > now,
              let reloadDate,
              reloadDate > now
        else {
            return dates
        }

        let secondsUntilKickoff = kickoff.timeIntervalSince(now)
        let stepSeconds: TimeInterval
        if secondsUntilKickoff <= 2 * 3600 {
            stepSeconds = 60
        } else if secondsUntilKickoff <= 24 * 3600 {
            stepSeconds = 15 * 60
        } else {
            stepSeconds = 60 * 60
        }

        var cursor = now.addingTimeInterval(stepSeconds)
        let maxAdditionalEntries = 12
        var added = 0
        while cursor < reloadDate && added < maxAdditionalEntries {
            dates.append(cursor)
            added += 1
            cursor = cursor.addingTimeInterval(stepSeconds)
        }

        if kickoff > now && kickoff <= reloadDate && !dates.contains(kickoff) {
            dates.append(kickoff)
            dates.sort()
        }

        return dates
    }
}
