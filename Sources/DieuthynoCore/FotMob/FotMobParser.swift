import Foundation
#if canImport(CoreFoundation)
import CoreFoundation
#endif

/// Pure-Swift parser, matcher, and formatter for FotMob API payloads and team inputs.
public enum FotMobParser {
    /// Grace window after scheduled kickoff during which an unstarted fixture is still treated as the next match.
    private static let postKickoffGraceSeconds: TimeInterval = 130 * 60

    // MARK: - Team ID & URL Parsing

    /// Extracts a positive FotMob numeric team ID from either a bare ID (`"8650"`)
    /// or a FotMob team URL (e.g. `"https://www.fotmob.com/teams/8650/overview/liverpool"`).
    public static func parseTeamID(from input: String) -> Int? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Bare numeric ID
        if trimmed.allSatisfy({ $0.isNumber }), let id = Int(trimmed), id > 0 {
            return id
        }

        // URL parsing (also tolerate schemeless "www.fotmob.com/..." or "fotmob.com/...")
        let urlString: String
        if trimmed.lowercased().hasPrefix("http://") || trimmed.lowercased().hasPrefix("https://") {
            urlString = trimmed
        } else if trimmed.lowercased().hasPrefix("fotmob.com/")
            || trimmed.lowercased().hasPrefix("www.fotmob.com/")
            || trimmed.lowercased().hasPrefix("m.fotmob.com/") {
            urlString = "https://\(trimmed)"
        } else {
            return nil
        }

        guard let components = URLComponents(string: urlString),
              let host = components.host?.lowercased(),
              host == "fotmob.com" || host.hasSuffix(".fotmob.com")
        else {
            return nil
        }

        let pathSegments = components.path
            .split(separator: "/")
            .map(String.init)

        // Match "/teams/<id>" or "/<locale>/teams/<id>/..."
        if let teamsIndex = pathSegments.firstIndex(where: { $0.lowercased() == "teams" }) {
            let nextIndex = teamsIndex + 1
            if nextIndex < pathSegments.count,
               let id = Int(pathSegments[nextIndex]),
               id > 0 {
                return id
            }
        }

        // Match "/api/teams?id=<id>"
        if pathSegments.last?.lowercased() == "teams",
           let idQuery = components.queryItems?.first(where: { $0.name.lowercased() == "id" })?.value,
           let id = Int(idQuery),
           id > 0 {
            return id
        }

        return nil
    }

    // MARK: - Team Payload Parsing

    /// Parses either a direct FotMob team JSON payload or a FotMob team HTML page
    /// containing Next.js `__NEXT_DATA__` into a `FotMobTeamSnapshot`.
    public static func parseTeamSnapshot(
        from data: Data,
        expectedTeamID: Int? = nil,
        now: Date = Date()
    ) throws -> FotMobTeamSnapshot {
        let dict = try decodeTeamPayloadDictionary(from: data, expectedTeamID: expectedTeamID)

        let team = try parseTeamDetails(from: dict)
        let dateParser = DateParser()

        var rawFixtures: [[String: JSONValue]] = []

        if let fixturesObj = dict["fixtures"]?.objectValue {
            if let allFixturesObj = fixturesObj["allFixtures"]?.objectValue {
                if let list = allFixturesObj["fixtures"]?.arrayValue {
                    rawFixtures.append(contentsOf: list.compactMap(\.objectValue))
                }
                if let lastMatch = allFixturesObj["lastMatch"]?.objectValue {
                    rawFixtures.append(lastMatch)
                }
                if let nextMatch = allFixturesObj["nextMatch"]?.objectValue {
                    rawFixtures.append(nextMatch)
                }
            }
            if let directList = fixturesObj["fixtures"]?.arrayValue {
                rawFixtures.append(contentsOf: directList.compactMap(\.objectValue))
            }
        }

        if let overviewObj = dict["overview"]?.objectValue {
            if let lastMatch = overviewObj["lastMatch"]?.objectValue {
                rawFixtures.append(lastMatch)
            }
            if let nextMatch = overviewObj["nextMatch"]?.objectValue {
                rawFixtures.append(nextMatch)
            }
        }

        var mergedByID: [String: FotMobMatch] = [:]
        var orderedIDs: [String] = []

        for raw in rawFixtures {
            guard let parsed = parseMatch(from: raw, dateParser: dateParser) else { continue }
            if let existing = mergedByID[parsed.id] {
                mergedByID[parsed.id] = mergeMatches(existing, parsed)
            } else {
                mergedByID[parsed.id] = parsed
                orderedIDs.append(parsed.id)
            }
        }

        let matches = orderedIDs.compactMap { mergedByID[$0] }
        let currentOrLast = selectCurrentOrLastMatch(from: matches, now: now)
        let next = selectNextMatch(from: matches, now: now)

        return FotMobTeamSnapshot(
            team: team,
            currentOrLastMatch: currentOrLast,
            nextMatch: next,
            fetchedAt: now
        )
    }

    // MARK: - Search Suggestions Parsing

    /// Parses a FotMob `/api/search/suggest?term=...` JSON payload into team search results.
    public static func parseSearchResults(from data: Data) throws -> [FotMobTeamSearchResult] {
        let root = try decodeJSONValue(from: data)
        var results: [FotMobTeamSearchResult] = []
        var seenIDs: Set<Int> = []

        func appendResult(_ candidate: FotMobTeamSearchResult?) {
            guard let candidate, candidate.id > 0, !seenIDs.contains(candidate.id) else { return }
            seenIDs.insert(candidate.id)
            results.append(candidate)
        }

        switch root {
        case .array(let groups):
            for group in groups {
                guard let groupDict = group.objectValue else { continue }
                let groupTitleKey = groupDict["title"]?.objectValue?["key"]?.stringValue?.lowercased()
                let isTeamGroup = groupTitleKey == "teams" || groupTitleKey == "team"

                if let suggestions = groupDict["suggestions"]?.arrayValue {
                    for item in suggestions {
                        guard let itemDict = item.objectValue else { continue }
                        let itemType = itemDict["type"]?.stringValue?.lowercased()
                        guard itemType == "team" || (itemType == nil && isTeamGroup) else { continue }
                        appendResult(parseSearchTeamItem(itemDict))
                    }
                } else if groupDict["type"]?.stringValue?.lowercased() == "team" {
                    appendResult(parseSearchTeamItem(groupDict))
                }
            }

        case .object(let dict):
            // Format A: { "teams": [ ... ] }
            if let teamsArray = dict["teams"]?.arrayValue {
                for item in teamsArray {
                    if let itemDict = item.objectValue {
                        appendResult(parseSearchTeamItem(itemDict))
                    }
                }
            }

            // Format B: { "suggestions": [ ... ] }
            if let suggestions = dict["suggestions"]?.arrayValue {
                for item in suggestions {
                    guard let itemDict = item.objectValue else { continue }
                    let itemType = itemDict["type"]?.stringValue?.lowercased()
                    guard itemType == nil || itemType == "team" else { continue }
                    appendResult(parseSearchTeamItem(itemDict))
                }
            }

            // Format C: Legacy { "teamSuggest": [ { "options": [ { "text": ..., "payload": { ... } } ] } ] }
            if let teamSuggest = dict["teamSuggest"]?.arrayValue {
                for block in teamSuggest {
                    guard let options = block.objectValue?["options"]?.arrayValue else { continue }
                    for option in options {
                        guard let optionDict = option.objectValue else { continue }
                        let payload = optionDict["payload"]?.objectValue ?? optionDict
                        if let parsed = parseSearchTeamItem(payload) {
                            appendResult(parsed)
                        } else if let id = payload["id"]?.intValue,
                                  let text = optionDict["text"]?.stringValue {
                            let cleanName = text.components(separatedBy: "|").first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? text
                            if !cleanName.isEmpty {
                                appendResult(FotMobTeamSearchResult(
                                    id: id,
                                    name: cleanName,
                                    country: payload["countryCode"]?.stringValue,
                                    leagueName: payload["leagueName"]?.stringValue
                                ))
                            }
                        }
                    }
                }
            }

        default:
            throw FotMobError.decodingError("Unexpected search response structure.")
        }

        return results
    }

    // MARK: - Match Selection

    /// Selects the currently live match if one is in progress, otherwise the most recent completed match.
    /// Postponed and cancelled matches are excluded.
    public static func selectCurrentOrLastMatch(from matches: [FotMobMatch], now: Date = Date()) -> FotMobMatch? {
        let liveMatches = matches.filter { $0.status.isLive }
        if !liveMatches.isEmpty {
            return liveMatches.min { lhs, rhs in
                let lhsDistance = abs((lhs.kickoff ?? now).timeIntervalSince(now))
                let rhsDistance = abs((rhs.kickoff ?? now).timeIntervalSince(now))
                return lhsDistance < rhsDistance
            }
        }

        let finishedMatches = matches.filter { $0.status.isFinished }
        guard !finishedMatches.isEmpty else { return nil }

        return finishedMatches.max { lhs, rhs in
            let lhsDate = lhs.kickoff ?? .distantPast
            let rhsDate = rhs.kickoff ?? .distantPast
            return lhsDate < rhsDate
        }
    }

    /// Selects the earliest upcoming scheduled fixture (excluding live, finished, postponed, and cancelled matches).
    public static func selectNextMatch(from matches: [FotMobMatch], now: Date = Date()) -> FotMobMatch? {
        let cutoff = now.addingTimeInterval(-postKickoffGraceSeconds)
        let scheduled = matches.filter { match in
            guard match.status.isScheduled else { return false }
            if let kickoff = match.kickoff {
                return kickoff >= cutoff
            }
            return true
        }
        guard !scheduled.isEmpty else { return nil }

        return scheduled.min { lhs, rhs in
            let lhsDate = lhs.kickoff ?? .distantFuture
            let rhsDate = rhs.kickoff ?? .distantFuture
            return lhsDate < rhsDate
        }
    }

    // MARK: - Countdown & Menu Bar Formatting

    /// Formats a human-readable relative countdown until kickoff (e.g. `"in 2d 4h"`, `"in 45m"`, `"in <1m"`).
    public static func formatCountdown(until kickoff: Date, from now: Date) -> String {
        let interval = kickoff.timeIntervalSince(now)
        if interval <= 0 {
            return interval > -60 ? "Starting now" : "Kickoff passed"
        }
        if interval < 60 {
            return "in <1m"
        }

        let totalMinutes = Int(interval / 60)
        if totalMinutes < 60 {
            return "in \(totalMinutes)m"
        }

        let totalHours = totalMinutes / 60
        let remainingMinutes = totalMinutes % 60
        if totalHours < 24 {
            if remainingMinutes == 0 {
                return "in \(totalHours)h"
            }
            return "in \(totalHours)h \(remainingMinutes)m"
        }

        let days = totalHours / 24
        let remainingHours = totalHours % 24
        if remainingHours == 0 {
            return "in \(days)d"
        }
        return "in \(days)d \(remainingHours)h"
    }

    /// Formats a compact countdown token for tight menu bar space (e.g. `"2d"`, `"4h"`, `"45m"`).
    public static func formatCompactCountdown(until kickoff: Date, from now: Date) -> String {
        let interval = kickoff.timeIntervalSince(now)
        if interval <= 0 {
            return "soon"
        }
        if interval < 60 {
            return "<1m"
        }

        let totalMinutes = Int(interval / 60)
        if totalMinutes < 60 {
            return "\(totalMinutes)m"
        }

        let totalHours = totalMinutes / 60
        if totalHours < 24 {
            return "\(totalHours)h"
        }

        let days = totalHours / 24
        return "\(days)d"
    }

    /// Formats compact text for the pinned menu bar item according to `FotMobMenuBarStyle`.
    public static func formatMenuBarTitle(
        snapshot: FotMobTeamSnapshot?,
        style: FotMobMenuBarStyle,
        now: Date = Date()
    ) -> String? {
        guard style != .iconOnly, let snapshot else {
            return nil
        }

        let teamID = snapshot.team.id

        if let live = snapshot.liveMatch {
            return formatLiveMenuBarText(match: live)
        }

        switch style {
        case .iconOnly, .liveOnly:
            return nil

        case .liveOrNext:
            if let next = snapshot.nextMatch {
                return formatNextMenuBarText(match: next, teamID: teamID, now: now)
            }
            if let last = snapshot.lastCompletedMatch {
                return formatLastMenuBarText(match: last, teamID: teamID)
            }
            return nil

        case .lastAndNext:
            let lastText = snapshot.lastCompletedMatch.flatMap { formatLastMenuBarText(match: $0, teamID: teamID) }
            let nextText = snapshot.nextMatch.map { formatNextMenuBarText(match: $0, teamID: teamID, now: now) }
            let parts = [lastText, nextText].compactMap { $0 }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        }
    }

    /// Parses a score string such as `"2 - 1"`, `"2-1"`, or `"1 - 1 (4 - 3)"` into `(home, away)`.
    public static func parseScoreString(_ scoreStr: String?) -> (home: Int, away: Int)? {
        guard let raw = scoreStr?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        // Drop any parenthetical penalty/aggregate detail.
        let mainPart = raw.split(separator: "(", maxSplits: 1).first.map(String.init) ?? raw
        let normalized = mainPart
            .replacingOccurrences(of: "–", with: "-")
            .replacingOccurrences(of: "—", with: "-")
        let parts = normalized.split(separator: "-", maxSplits: 1).map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard parts.count == 2,
              let home = Int(parts[0]),
              let away = Int(parts[1]),
              home >= 0,
              away >= 0
        else {
            return nil
        }
        return (home, away)
    }

    // MARK: - Private Formatting Helpers

    private static func formatLiveMenuBarText(match: FotMobMatch) -> String {
        let score = match.compactScoreDisplay ?? "0-0"
        let clock = match.status.liveClockDisplay ?? "LIVE"
        return "\(match.home.abbreviation) \(score) \(match.away.abbreviation) \(clock)"
    }

    private static func formatNextMenuBarText(match: FotMobMatch, teamID: Int, now: Date) -> String {
        let opponent = match.opponent(forTeamID: teamID).abbreviation
        let prefix = match.isHome(teamID: teamID) ? "vs" : "@"
        if let kickoff = match.kickoff {
            let token = formatCompactCountdown(until: kickoff, from: now)
            return "\(prefix) \(opponent) \(token)"
        }
        return "\(prefix) \(opponent)"
    }

    private static func formatLastMenuBarText(match: FotMobMatch, teamID: Int) -> String? {
        let opponent = match.opponent(forTeamID: teamID).abbreviation
        guard let scores = match.scoreForTeam(teamID: teamID) else {
            return match.compactScoreDisplay.map { "\($0) \(opponent)" }
        }
        if let outcome = match.outcome(forTeamID: teamID) {
            return "\(outcome.badgeText) \(scores.team)-\(scores.opponent) \(opponent)"
        }
        return "\(scores.team)-\(scores.opponent) \(opponent)"
    }

    // MARK: - Private Team & Match Decoders

    private static func parseTeamDetails(from root: [String: JSONValue]) throws -> FotMobTeam {
        let details = root["details"]?.objectValue ?? root
        guard let id = details["id"]?.intValue, id > 0 else {
            throw FotMobError.decodingError("Missing team ID in FotMob response.")
        }
        guard let name = details["name"]?.stringValue else {
            throw FotMobError.decodingError("Missing team name in FotMob response.")
        }

        let shortName = details["shortName"]?.stringValue
        let country = details["country"]?.stringValue ?? details["countryCode"]?.stringValue
        let detailColors = details["teamColors"]?.objectValue
        let overviewColors = root["overview"]?.objectValue?["teamColors"]?.objectValue
        let directColorHex = details["primaryColor"]?.stringValue ?? details["teamColor"]?.stringValue
        let detailColorHex = detailColors?["darkMode"]?.stringValue ?? detailColors?["lightMode"]?.stringValue
        let overviewColorHex = overviewColors?["darkMode"]?.stringValue ?? overviewColors?["lightMode"]?.stringValue
        let primaryColorHex = directColorHex ?? detailColorHex ?? overviewColorHex

        return FotMobTeam(
            id: id,
            name: name,
            shortName: shortName,
            country: country,
            primaryColorHex: primaryColorHex
        )
    }

    private static func parseMatch(from dict: [String: JSONValue], dateParser: DateParser) -> FotMobMatch? {
        guard let id = dict["id"]?.stringOrIntValue else {
            return nil
        }

        guard let homeDict = dict["home"]?.objectValue,
              let awayDict = dict["away"]?.objectValue,
              let homeID = homeDict["id"]?.intValue,
              let awayID = awayDict["id"]?.intValue,
              let homeName = homeDict["name"]?.stringValue ?? homeDict["longName"]?.stringValue,
              let awayName = awayDict["name"]?.stringValue ?? awayDict["longName"]?.stringValue
        else {
            return nil
        }

        let statusDict = dict["status"]?.objectValue
        let (status, reasonShort) = parseMatchStatus(
            statusDict: statusDict,
            notStartedFlag: dict["notStarted"]?.boolValue
        )

        let includeScores = status.isLive || status.isFinished
        let scoreFromString = includeScores ? parseScoreString(statusDict?["scoreStr"]?.stringValue) : nil

        let homeScore = includeScores ? (homeDict["score"]?.intValue ?? scoreFromString?.home) : nil
        let awayScore = includeScores ? (awayDict["score"]?.intValue ?? scoreFromString?.away) : nil

        let home = FotMobMatchSide(
            id: homeID,
            name: homeName,
            shortName: homeDict["shortName"]?.stringValue,
            score: homeScore
        )
        let away = FotMobMatchSide(
            id: awayID,
            name: awayName,
            shortName: awayDict["shortName"]?.stringValue,
            score: awayScore
        )

        let utcTimeString = statusDict?["utcTime"]?.stringValue ?? dict["utcTime"]?.stringValue
        let kickoff = utcTimeString.flatMap { dateParser.parse($0) }

        let tournamentName = dict["tournament"]?.objectValue?["name"]?.stringValue
            ?? dict["leagueName"]?.stringValue
            ?? dict["lname"]?.stringValue

        let pagePath = dict["pageUrl"]?.stringValue

        return FotMobMatch(
            id: id,
            home: home,
            away: away,
            status: status,
            kickoff: kickoff,
            tournamentName: tournamentName,
            pagePath: pagePath,
            reasonShort: reasonShort
        )
    }

    private static func parseMatchStatus(
        statusDict: [String: JSONValue]?,
        notStartedFlag: Bool?
    ) -> (FotMobMatchStatus, String?) {
        guard let statusDict else {
            return (.scheduled, nil)
        }

        let started = statusDict["started"]?.boolValue ?? false
        let finished = statusDict["finished"]?.boolValue ?? false
        let cancelled = statusDict["cancelled"]?.boolValue ?? false
        let ongoing = statusDict["ongoing"]?.boolValue ?? false

        let reasonObj = statusDict["reason"]?.objectValue
        let reasonShort = reasonObj?["short"]?.stringValue
        let reasonShortKey = reasonObj?["shortKey"]?.stringValue?.lowercased() ?? ""
        let reasonLong = reasonObj?["long"]?.stringValue?.lowercased() ?? ""
        let reasonShortLower = reasonShort?.lowercased() ?? ""

        let isPostponedReason = reasonShortLower == "ppd"
            || reasonShortLower == "pst"
            || reasonShortLower.contains("postp")
            || reasonShortKey.contains("postp")
            || reasonLong.contains("postp")

        let isCancelledReason = reasonShortLower.contains("canc")
            || reasonShortLower.contains("aband")
            || reasonShortKey.contains("canc")
            || reasonShortKey.contains("aband")
            || reasonLong.contains("canc")
            || reasonLong.contains("aband")

        if isPostponedReason {
            return (.postponed, reasonShort)
        }
        if cancelled || isCancelledReason {
            return (.cancelled, reasonShort)
        }
        if ongoing || (started && !finished) {
            let liveTimeObj = statusDict["liveTime"]?.objectValue
            let clock = liveTimeObj?["short"]?.stringValue
                ?? liveTimeObj?["long"]?.stringValue
                ?? reasonShort
            return (.live(clock: clock), reasonShort)
        }
        if finished {
            return (.finished, reasonShort)
        }
        if notStartedFlag == true {
            return (.scheduled, reasonShort)
        }
        return (.scheduled, reasonShort)
    }

    private static func mergeMatches(_ existing: FotMobMatch, _ incoming: FotMobMatch) -> FotMobMatch {
        let existingPriority = statusPriority(existing.status)
        let incomingPriority = statusPriority(incoming.status)

        let preferredStatus: FotMobMatchStatus
        let primaryScoreSource: FotMobMatch
        let secondaryScoreSource: FotMobMatch

        if incomingPriority > existingPriority {
            preferredStatus = incoming.status
            primaryScoreSource = incoming
            secondaryScoreSource = existing
        } else if existingPriority > incomingPriority {
            preferredStatus = existing.status
            primaryScoreSource = existing
            secondaryScoreSource = incoming
        } else if case .live(let existingClock) = existing.status,
                  case .live(let incomingClock) = incoming.status {
            let clock = (incomingClock?.isEmpty == false ? incomingClock : nil)
                ?? (existingClock?.isEmpty == false ? existingClock : nil)
            preferredStatus = .live(clock: clock)
            primaryScoreSource = incoming
            secondaryScoreSource = existing
        } else {
            preferredStatus = existing.status
            primaryScoreSource = incoming
            secondaryScoreSource = existing
        }

        let mergedHome = FotMobMatchSide(
            id: existing.home.id,
            name: existing.home.name.isEmpty ? incoming.home.name : existing.home.name,
            shortName: existing.home.shortName ?? incoming.home.shortName,
            score: primaryScoreSource.home.score ?? secondaryScoreSource.home.score
        )
        let mergedAway = FotMobMatchSide(
            id: existing.away.id,
            name: existing.away.name.isEmpty ? incoming.away.name : existing.away.name,
            shortName: existing.away.shortName ?? incoming.away.shortName,
            score: primaryScoreSource.away.score ?? secondaryScoreSource.away.score
        )

        return FotMobMatch(
            id: existing.id,
            home: mergedHome,
            away: mergedAway,
            status: preferredStatus,
            kickoff: existing.kickoff ?? incoming.kickoff,
            tournamentName: existing.tournamentName ?? incoming.tournamentName,
            pagePath: existing.pagePath ?? incoming.pagePath,
            reasonShort: existing.reasonShort ?? incoming.reasonShort
        )
    }

    private static func statusPriority(_ status: FotMobMatchStatus) -> Int {
        switch status {
        case .scheduled: return 0
        case .postponed, .cancelled: return 1
        case .live: return 2
        case .finished: return 3
        }
    }

    private static func parseSearchTeamItem(_ dict: [String: JSONValue]) -> FotMobTeamSearchResult? {
        guard let id = dict["id"]?.intValue, id > 0,
              let name = dict["name"]?.stringValue
        else {
            return nil
        }
        return FotMobTeamSearchResult(
            id: id,
            name: name,
            shortName: dict["shortName"]?.stringValue,
            country: dict["countryCode"]?.stringValue ?? dict["country"]?.stringValue,
            leagueName: dict["leagueName"]?.stringValue
        )
    }

    private static func decodeTeamPayloadDictionary(
        from data: Data,
        expectedTeamID: Int?
    ) throws -> [String: JSONValue] {
        let jsonData: Data
        if startsLikeJSON(data) {
            jsonData = data
        } else if let extracted = extractNextDataJSON(from: data) {
            jsonData = extracted
        } else if looksLikeHTML(data) {
            throw FotMobError.decodingError("FotMob page did not contain embedded __NEXT_DATA__ team data.")
        } else {
            jsonData = data
        }

        let rawObject: Any
        do {
            rawObject = try JSONSerialization.jsonObject(with: jsonData, options: [.fragmentsAllowed])
        } catch {
            throw FotMobError.decodingError("Invalid JSON from FotMob.")
        }

        guard let rootDict = rawObject as? [String: Any] else {
            throw FotMobError.decodingError("Expected a JSON object for team response.")
        }

        let teamDict: [String: Any]
        if let props = rootDict["props"] as? [String: Any] {
            let page = rootDict["page"] as? String
            guard let pageProps = props["pageProps"] as? [String: Any],
                  let fallback = pageProps["fallback"] as? [String: Any]
            else {
                if page == "/404" {
                    throw FotMobError.teamNotFound
                }
                throw FotMobError.decodingError("Missing team data in FotMob page response.")
            }

            teamDict = try resolveFallbackTeamDictionary(
                from: fallback,
                expectedTeamID: expectedTeamID,
                page: page
            )
        } else {
            teamDict = rootDict
        }

        return extractRelevantTeamFields(from: teamDict)
    }

    private static func resolveFallbackTeamDictionary(
        from fallback: [String: Any],
        expectedTeamID: Int?,
        page: String?
    ) throws -> [String: Any] {
        if let expectedTeamID, expectedTeamID > 0 {
            let exactKey = "team-\(expectedTeamID)"
            if let exactValue = fallback[exactKey] {
                if exactValue is NSNull {
                    throw FotMobError.teamNotFound
                }
                if let resolved = exactValue as? [String: Any],
                   extractDetailsID(from: resolved) == expectedTeamID {
                    return resolved
                }
            }

            for key in fallback.keys.sorted() where key.hasPrefix("team-") {
                if let candidate = fallback[key] as? [String: Any],
                   extractDetailsID(from: candidate) == expectedTeamID {
                    return candidate
                }
            }
        }

        if let teamKey = fallback.keys.sorted().first(where: { $0.hasPrefix("team-") }) {
            guard let teamValue = fallback[teamKey] else {
                throw FotMobError.teamNotFound
            }
            if teamValue is NSNull {
                throw FotMobError.teamNotFound
            }
            guard let resolved = teamValue as? [String: Any] else {
                throw FotMobError.decodingError("Unexpected team payload in FotMob page data.")
            }
            // Never show another club's data under the requested team.
            if let expectedTeamID, expectedTeamID > 0,
               let foundID = extractDetailsID(from: resolved), foundID != expectedTeamID {
                throw FotMobError.teamNotFound
            }
            return resolved
        }

        if page == "/404" {
            throw FotMobError.teamNotFound
        }
        throw FotMobError.decodingError("Missing team data in FotMob page response.")
    }

    private static func extractDetailsID(from teamDict: [String: Any]) -> Int? {
        let details = (teamDict["details"] as? [String: Any]) ?? teamDict
        guard let rawID = details["id"] else { return nil }
        return JSONValue.from(rawID).intValue
    }

    private static func extractRelevantTeamFields(from teamDict: [String: Any]) -> [String: JSONValue] {
        var result: [String: JSONValue] = [:]

        if let details = teamDict["details"] as? [String: Any] {
            var filteredDetails: [String: JSONValue] = [:]
            let skippedDetailKeys: Set<String> = ["faqJSONLD", "sportsTeamJSONLD", "breadcrumbJSONLD"]
            for (key, value) in details where !skippedDetailKeys.contains(key) {
                filteredDetails[key] = JSONValue.from(value)
            }
            result["details"] = .object(filteredDetails)
        }

        if let fixtures = teamDict["fixtures"] {
            result["fixtures"] = JSONValue.from(fixtures)
        }

        if let overview = teamDict["overview"] as? [String: Any] {
            var filteredOverview: [String: JSONValue] = [:]
            for key in ["lastMatch", "nextMatch", "teamColors"] {
                if let value = overview[key] {
                    filteredOverview[key] = JSONValue.from(value)
                }
            }
            result["overview"] = .object(filteredOverview)
        }

        for topLevelKey in ["id", "name", "shortName", "country", "countryCode", "primaryColor", "teamColor", "teamColors"] {
            if let value = teamDict[topLevelKey] {
                result[topLevelKey] = JSONValue.from(value)
            }
        }

        return result
    }

    private static func startsLikeJSON(_ data: Data) -> Bool {
        for byte in data {
            switch byte {
            case 0x20, 0x09, 0x0A, 0x0D: // space, tab, LF, CR
                continue
            case UInt8(ascii: "{"), UInt8(ascii: "["):
                return true
            default:
                return false
            }
        }
        return false
    }

    private static func looksLikeHTML(_ data: Data) -> Bool {
        for byte in data {
            switch byte {
            case 0x20, 0x09, 0x0A, 0x0D: // space, tab, LF, CR
                continue
            case UInt8(ascii: "<"):
                return true
            default:
                return false
            }
        }
        return false
    }

    private static func extractNextDataJSON(from data: Data) -> Data? {
        let markers = [
            Data("id=\"__NEXT_DATA__\"".utf8),
            Data("id='__NEXT_DATA__'".utf8)
        ]

        var markerRange: Range<Data.Index>?
        for marker in markers {
            if let found = data.range(of: marker) {
                markerRange = found
                break
            }
        }
        guard let markerRange else { return nil }

        guard let tagStart = data[..<markerRange.lowerBound].lastIndex(of: UInt8(ascii: "<")) else {
            return nil
        }
        let tagPrefix = String(decoding: data[tagStart..<markerRange.lowerBound], as: UTF8.self).lowercased()
        guard tagPrefix.hasPrefix("<script") else {
            return nil
        }

        guard let tagCloseIndex = data[markerRange.upperBound...].firstIndex(of: UInt8(ascii: ">")) else {
            return nil
        }
        let contentStart = data.index(after: tagCloseIndex)
        guard contentStart < data.endIndex else { return nil }

        let closingRange = data.range(of: Data("</script>".utf8), in: contentStart..<data.endIndex)
            ?? data.range(of: Data("</SCRIPT>".utf8), in: contentStart..<data.endIndex)
        guard let closingRange else { return nil }

        return Data(data[contentStart..<closingRange.lowerBound])
    }

    private static func decodeJSONValue(from data: Data) throws -> JSONValue {
        do {
            let raw = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
            return JSONValue.from(raw)
        } catch {
            throw FotMobError.decodingError("Invalid JSON from FotMob.")
        }
    }
}

// MARK: - Private ISO-8601 Date Parser

private final class DateParser {
    private let fractionalFormatter: ISO8601DateFormatter
    private let standardFormatter: ISO8601DateFormatter
    private let fallbackFormatter: DateFormatter

    init() {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        self.fractionalFormatter = fractional

        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        self.standardFormatter = standard

        let fallback = DateFormatter()
        fallback.locale = Locale(identifier: "en_US_POSIX")
        fallback.timeZone = TimeZone(secondsFromGMT: 0)
        fallback.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        self.fallbackFormatter = fallback
    }

    func parse(_ string: String) -> Date? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let date = fractionalFormatter.date(from: trimmed) {
            return date
        }
        if let date = standardFormatter.date(from: trimmed) {
            return date
        }
        return fallbackFormatter.date(from: trimmed)
    }
}

// MARK: - Private JSONValue

private enum JSONValue {
    case object([String: JSONValue])
    case array([JSONValue])
    case string(String)
    case int(Int)
    case double(Double)
    case bool(Bool)
    case null

    static func from(_ value: Any) -> JSONValue {
        if value is NSNull {
            return .null
        }
        if let dict = value as? [String: Any] {
            var mapped: [String: JSONValue] = [:]
            mapped.reserveCapacity(dict.count)
            for (k, v) in dict {
                mapped[k] = from(v)
            }
            return .object(mapped)
        }
        if let array = value as? [Any] {
            return .array(array.map(from))
        }
        if let string = value as? String {
            return .string(string)
        }
        if let number = value as? NSNumber {
            #if canImport(CoreFoundation)
            let typeID = CFGetTypeID(number)
            if typeID == CFBooleanGetTypeID() {
                return .bool(number.boolValue)
            }
            if typeID == CFNumberGetTypeID() {
                if CFNumberIsFloatType(number as CFNumber) {
                    return .double(number.doubleValue)
                }
                return .int(number.intValue)
            }
            #else
            if type(of: number) == type(of: NSNumber(value: true)) {
                return .bool(number.boolValue)
            }
            #endif
            let doubleVal = number.doubleValue
            if doubleVal.isFinite, doubleVal.rounded() == doubleVal,
               doubleVal >= Double(Int.min), doubleVal < Double(Int.max) {
                return .int(number.intValue)
            }
            return .double(doubleVal)
        }
        if let bool = value as? Bool {
            return .bool(bool)
        }
        if let int = value as? Int {
            return .int(int)
        }
        if let double = value as? Double {
            return .double(double)
        }
        return .null
    }

    var objectValue: [String: JSONValue]? {
        if case .object(let value) = self { return value }
        return nil
    }

    var arrayValue: [JSONValue]? {
        if case .array(let value) = self { return value }
        return nil
    }

    var stringValue: String? {
        if case .string(let value) = self {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        return nil
    }

    var stringOrIntValue: String? {
        switch self {
        case .string(let value):
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        case .int(let value):
            return String(value)
        default:
            return nil
        }
    }

    var intValue: Int? {
        switch self {
        case .int(let value):
            return value
        case .double(let value):
            guard value.isFinite, value.rounded() == value else { return nil }
            return Int(value)
        case .string(let value):
            return Int(value.trimmingCharacters(in: .whitespacesAndNewlines))
        default:
            return nil
        }
    }

    var boolValue: Bool? {
        switch self {
        case .bool(let value):
            return value
        case .string(let value):
            switch value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "true": return true
            case "false": return false
            default: return nil
            }
        default:
            return nil
        }
    }
}
