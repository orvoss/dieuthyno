import AppKit
import DieuthynoCore
import SwiftUI
import WidgetKit

struct FotMobWidgetEntryView: View {
    @Environment(\.widgetFamily) private var family

    let entry: FotMobWidgetEntry

    var body: some View {
        Group {
            switch family {
            case .systemSmall:
                smallView
            case .systemMedium:
                mediumView
            case .systemLarge:
                largeView
            default:
                mediumView
            }
        }
        .widgetURL(entry.primaryActionURL)
        .containerBackground(for: .widget) {
            ZStack {
                Rectangle()
                    .fill(.fill.tertiary)
                if entry.snapshot?.isLive == true && entry.isEnabled {
                    LinearGradient(
                        colors: [Color.green.opacity(0.14), Color.clear],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                }
            }
        }
    }

    // MARK: - Small Family

    private var smallView: some View {
        VStack(alignment: .leading, spacing: 8) {
            smallHeader

            if !entry.isEnabled {
                Spacer(minLength: 0)
                compactMessageState(
                    symbol: "soccerball",
                    title: "FotMob is off",
                    subtitle: "Click to enable in dieuthyno"
                )
                Spacer(minLength: 0)
            } else if !entry.hasSelectedTeam {
                Spacer(minLength: 0)
                compactMessageState(
                    symbol: "soccerball",
                    title: "Pick your club",
                    subtitle: "Open dieuthyno Settings"
                )
                Spacer(minLength: 0)
            } else if let snapshot = entry.snapshot {
                if let live = snapshot.liveMatch {
                    smallLiveBody(match: live, teamID: snapshot.team.id)
                } else if let next = snapshot.nextMatch {
                    smallNextMatchBody(
                        next: next,
                        last: snapshot.lastCompletedMatch,
                        teamID: snapshot.team.id
                    )
                } else if let last = snapshot.lastCompletedMatch {
                    smallLastResultBody(match: last, teamID: snapshot.team.id)
                } else {
                    Spacer(minLength: 0)
                    compactMessageState(
                        symbol: "calendar",
                        title: "No fixtures",
                        subtitle: "Click to open FotMob"
                    )
                    Spacer(minLength: 0)
                }
            } else {
                Spacer(minLength: 0)
                compactMessageState(
                    symbol: "arrow.clockwise",
                    title: "Waiting for data",
                    subtitle: "Open dieuthyno to refresh"
                )
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var smallHeader: some View {
        HStack(spacing: 6) {
            WidgetCrestImage(
                teamID: entry.selectedTeamID,
                crests: entry.crests,
                size: 18,
                fallbackTint: headerTint
            )

            Text(entry.selectedTeamName)
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)

            Spacer(minLength: 2)

            if entry.snapshot?.isLive == true && entry.isEnabled {
                liveBadge(clock: entry.snapshot?.liveMatch?.status.liveClockDisplay, compact: true)
            }
        }
    }

    private func smallLiveBody(match: FotMobMatch, teamID: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Spacer(minLength: 0)

            HStack(spacing: 6) {
                VStack(spacing: 3) {
                    WidgetCrestImage(teamID: match.home.id, crests: entry.crests, size: 22, fallbackTint: .secondary)
                    Text(match.home.abbreviation)
                        .font(.system(size: 10.5, weight: match.home.id == teamID ? .bold : .medium))
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)

                Text(match.scoreDisplay ?? "0 - 0")
                    .font(.system(size: 18, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .widgetAccentable()
                    .fixedSize()

                VStack(spacing: 3) {
                    WidgetCrestImage(teamID: match.away.id, crests: entry.crests, size: 22, fallbackTint: .secondary)
                    Text(match.away.abbreviation)
                        .font(.system(size: 10.5, weight: match.away.id == teamID ? .bold : .medium))
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
            }

            Spacer(minLength: 0)

            HStack(spacing: 4) {
                if let tournament = match.tournamentName {
                    Text(tournament)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 2)
                venuePill(badge: match.venueBadge(forTeamID: teamID))
            }
        }
    }

    private func smallNextMatchBody(
        next: FotMobMatch,
        last: FotMobMatch?,
        teamID: Int
    ) -> some View {
        let opponent = next.opponent(forTeamID: teamID)

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Text("NEXT")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 2)
                venuePill(badge: next.venueBadge(forTeamID: teamID))
            }

            HStack(spacing: 7) {
                WidgetCrestImage(teamID: opponent.id, crests: entry.crests, size: 22, fallbackTint: .secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(opponent.name)
                        .font(.system(size: 12.5, weight: .semibold))
                        .lineLimit(1)
                    if let kickoff = next.kickoff {
                        Text(kickoff.formatted(date: .abbreviated, time: .shortened))
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else {
                        Text("Kickoff TBD")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if let kickoff = next.kickoff {
                countdownPill(kickoff: kickoff, now: entry.date)
            }

            Spacer(minLength: 0)

            if let last {
                smallLastResultStrip(match: last, teamID: teamID)
            }
        }
    }

    private func smallLastResultStrip(match: FotMobMatch, teamID: Int) -> some View {
        let opponent = match.opponent(forTeamID: teamID)
        let outcome = match.outcome(forTeamID: teamID)
        let scoreText: String = {
            if let scores = match.scoreForTeam(teamID: teamID) {
                return "\(scores.team)-\(scores.opponent)"
            }
            return match.compactScoreDisplay ?? "FT"
        }()

        return HStack(spacing: 5) {
            if let outcome {
                outcomeBadge(outcome)
            }
            Text("\(scoreText) vs \(opponent.abbreviation)")
                .font(.system(size: 10.5, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.top, 2)
    }

    private func smallLastResultBody(match: FotMobMatch, teamID: Int) -> some View {
        let opponent = match.opponent(forTeamID: teamID)
        let outcome = match.outcome(forTeamID: teamID)

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Text("LAST RESULT")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 2)
                if let outcome {
                    outcomeBadge(outcome)
                }
            }

            Spacer(minLength: 0)

            HStack(spacing: 7) {
                WidgetCrestImage(teamID: opponent.id, crests: entry.crests, size: 22, fallbackTint: .secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(opponent.name)
                        .font(.system(size: 12.5, weight: .semibold))
                        .lineLimit(1)
                    Text(match.scoreDisplay ?? "FT")
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                        .monospacedDigit()
                }
            }

            Spacer(minLength: 0)

            if let kickoff = match.kickoff {
                Text(kickoff.formatted(date: .abbreviated, time: .shortened))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    // MARK: - Medium Family

    private var mediumView: some View {
        VStack(alignment: .leading, spacing: 10) {
            mediumHeader

            if !entry.isEnabled {
                Spacer(minLength: 0)
                mediumActionBanner(
                    symbol: "soccerball",
                    title: "FotMob is turned off",
                    subtitle: "Enable FotMob in dieuthyno Settings to show live scores and fixtures.",
                    actionTitle: "Open Settings"
                )
                Spacer(minLength: 0)
            } else if !entry.hasSelectedTeam {
                Spacer(minLength: 0)
                mediumActionBanner(
                    symbol: "soccerball",
                    title: "Pick your club in dieuthyno",
                    subtitle: "Search for your team in FotMob Settings to track live scores and upcoming fixtures here.",
                    actionTitle: "Select Team"
                )
                Spacer(minLength: 0)
            } else if let snapshot = entry.snapshot {
                mediumMatchesRow(snapshot: snapshot)
            } else {
                Spacer(minLength: 0)
                mediumActionBanner(
                    symbol: "arrow.clockwise",
                    title: "Waiting for fixtures",
                    subtitle: "Open dieuthyno to refresh \(entry.selectedTeamName) from FotMob.",
                    actionTitle: "Refresh",
                    destination: FotMobWidgetConstants.refreshURL
                )
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var mediumHeader: some View {
        HStack(spacing: 8) {
            Link(destination: entry.selectedTeamPageURL) {
                HStack(spacing: 7) {
                    WidgetCrestImage(
                        teamID: entry.selectedTeamID,
                        crests: entry.crests,
                        size: 20,
                        fallbackTint: headerTint
                    )

                    Text(entry.selectedTeamName)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)

                    if let country = entry.snapshot?.team.country, !country.isEmpty, entry.snapshot?.isLive != true {
                        Text("· \(country)")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .foregroundStyle(.primary)
            }

            Spacer(minLength: 4)

            if entry.snapshot?.isLive == true && entry.isEnabled {
                liveBadge(clock: entry.snapshot?.liveMatch?.status.liveClockDisplay, compact: false)
            } else if let fetchedAt = entry.snapshot?.fetchedAt {
                Text(updatedShortText(fetchedAt: fetchedAt, now: entry.date))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private func mediumMatchesRow(snapshot: FotMobTeamSnapshot) -> some View {
        HStack(spacing: 10) {
            if let currentOrLast = snapshot.currentOrLastMatch {
                mediumMatchCard(
                    match: currentOrLast,
                    teamID: snapshot.team.id,
                    isNextCard: false
                )
            }

            if let next = snapshot.nextMatch {
                mediumMatchCard(
                    match: next,
                    teamID: snapshot.team.id,
                    isNextCard: true
                )
            }

            if snapshot.currentOrLastMatch == nil && snapshot.nextMatch == nil {
                mediumActionBanner(
                    symbol: "calendar",
                    title: "No fixtures available",
                    subtitle: "No recent or upcoming fixtures found for \(snapshot.team.name).",
                    actionTitle: "Open FotMob",
                    destination: entry.selectedTeamPageURL
                )
            }
        }
        .frame(maxHeight: .infinity)
    }

    private func mediumMatchCard(
        match: FotMobMatch,
        teamID: Int,
        isNextCard: Bool
    ) -> some View {
        let isLive = !isNextCard && match.status.isLive
        let outcome = isNextCard ? nil : match.outcome(forTeamID: teamID)
        let destination = match.matchURL ?? entry.selectedTeamPageURL

        return Link(destination: destination) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 4) {
                    if isLive {
                        Text("LIVE")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.green)
                            .widgetAccentable()
                    } else {
                        Text(isNextCard ? "NEXT MATCH" : "LAST RESULT")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 2)

                    venuePill(badge: match.venueBadge(forTeamID: teamID))

                    if let outcome {
                        outcomeBadge(outcome)
                    }
                }

                Spacer(minLength: 0)

                if isNextCard {
                    let opponent = match.opponent(forTeamID: teamID)
                    HStack(spacing: 6) {
                        WidgetCrestImage(teamID: opponent.id, crests: entry.crests, size: 22, fallbackTint: .secondary)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(opponent.name)
                                .font(.system(size: 12.5, weight: .semibold))
                                .lineLimit(1)
                            if let tournament = match.tournamentName {
                                Text(tournament)
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                } else {
                    HStack(spacing: 5) {
                        HStack(spacing: 4) {
                            WidgetCrestImage(teamID: match.home.id, crests: entry.crests, size: 17, fallbackTint: .secondary)
                            Text(match.home.abbreviation)
                                .font(.system(size: 11.5, weight: match.home.id == teamID ? .bold : .medium))
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        Text(match.scoreDisplay ?? "vs")
                            .font(.system(size: 15, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .widgetAccentable()
                            .fixedSize()

                        HStack(spacing: 4) {
                            Text(match.away.abbreviation)
                                .font(.system(size: 11.5, weight: match.away.id == teamID ? .bold : .medium))
                                .lineLimit(1)
                            WidgetCrestImage(teamID: match.away.id, crests: entry.crests, size: 17, fallbackTint: .secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }

                Spacer(minLength: 0)

                if isNextCard {
                    HStack(spacing: 4) {
                        if let kickoff = match.kickoff {
                            Text(kickoff.formatted(date: .abbreviated, time: .shortened))
                                .font(.system(size: 9.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Spacer(minLength: 2)
                            countdownPill(kickoff: kickoff, now: entry.date)
                        } else {
                            Text("Kickoff TBD")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        }
                    }
                } else {
                    HStack(spacing: 4) {
                        if let tournament = match.tournamentName {
                            Text(tournament)
                                .font(.system(size: 9.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        } else if let kickoff = match.kickoff {
                            Text(kickoff.formatted(date: .abbreviated, time: .shortened))
                                .font(.system(size: 9.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 2)
                        if isLive, let clock = match.status.liveClockDisplay, clock != "LIVE" {
                            Text(clock)
                                .font(.system(size: 10, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(.green)
                                .widgetAccentable()
                        } else if let kickoff = match.kickoff, match.tournamentName != nil {
                            Text(kickoff.formatted(.dateTime.month(.abbreviated).day()))
                                .font(.system(size: 9.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
            }
            .padding(9)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isLive ? Color.green.opacity(0.12) : Color.primary.opacity(0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(isLive ? Color.green.opacity(0.35) : Color.clear, lineWidth: 1)
            )
            .foregroundStyle(.primary)
        }
    }

    // MARK: - Large Family

    private var largeView: some View {
        VStack(alignment: .leading, spacing: 12) {
            largeHeader

            Divider()
                .opacity(0.45)

            if !entry.isEnabled {
                Spacer(minLength: 0)
                mediumActionBanner(
                    symbol: "soccerball",
                    title: "FotMob is turned off",
                    subtitle: "Enable FotMob in dieuthyno Settings to show live scores, last results, and upcoming fixtures.",
                    actionTitle: "Open Settings"
                )
                Spacer(minLength: 0)
            } else if !entry.hasSelectedTeam {
                Spacer(minLength: 0)
                mediumActionBanner(
                    symbol: "soccerball",
                    title: "Pick your club in dieuthyno",
                    subtitle: "Select your favourite football club in FotMob Settings to populate this Notification Centre widget.",
                    actionTitle: "Select Team"
                )
                Spacer(minLength: 0)
            } else if let snapshot = entry.snapshot {
                VStack(alignment: .leading, spacing: 10) {
                    if let currentOrLast = snapshot.currentOrLastMatch {
                        largeMatchCard(
                            match: currentOrLast,
                            teamID: snapshot.team.id,
                            isNextCard: false
                        )
                    }

                    if let next = snapshot.nextMatch {
                        largeMatchCard(
                            match: next,
                            teamID: snapshot.team.id,
                            isNextCard: true
                        )
                    }

                    if snapshot.currentOrLastMatch == nil && snapshot.nextMatch == nil {
                        mediumActionBanner(
                            symbol: "calendar",
                            title: "No fixtures available",
                            subtitle: "No recent or upcoming fixtures found for \(snapshot.team.name).",
                            actionTitle: "Open FotMob",
                            destination: entry.selectedTeamPageURL
                        )
                    }
                }
                Spacer(minLength: 0)
            } else {
                Spacer(minLength: 0)
                mediumActionBanner(
                    symbol: "arrow.clockwise",
                    title: "Waiting for fixtures",
                    subtitle: "Open dieuthyno to refresh \(entry.selectedTeamName) from FotMob.",
                    actionTitle: "Refresh",
                    destination: FotMobWidgetConstants.refreshURL
                )
                Spacer(minLength: 0)
            }

            Divider()
                .opacity(0.45)

            largeFooter
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var largeHeader: some View {
        HStack(spacing: 10) {
            Link(destination: entry.selectedTeamPageURL) {
                HStack(spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(headerTint.opacity(0.14))
                            .frame(width: 32, height: 32)
                        WidgetCrestImage(
                            teamID: entry.selectedTeamID,
                            crests: entry.crests,
                            size: 22,
                            fallbackTint: headerTint
                        )
                    }

                    VStack(alignment: .leading, spacing: 1) {
                        Text(entry.selectedTeamName)
                            .font(.system(size: 14, weight: .semibold))
                            .lineLimit(1)
                        Text(largeHeaderSubtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .foregroundStyle(.primary)
            }

            Spacer(minLength: 4)

            if entry.snapshot?.isLive == true && entry.isEnabled {
                liveBadge(clock: entry.snapshot?.liveMatch?.status.liveClockDisplay, compact: false)
            }
        }
    }

    private var largeHeaderSubtitle: String {
        guard entry.isEnabled else { return "FotMob off" }
        guard entry.hasSelectedTeam else { return "No team selected" }
        if entry.snapshot?.isLive == true {
            return "Live match in progress"
        }
        if let country = entry.snapshot?.team.country, !country.isEmpty {
            return "FotMob · \(country)"
        }
        return "FotMob"
    }

    private func largeMatchCard(
        match: FotMobMatch,
        teamID: Int,
        isNextCard: Bool
    ) -> some View {
        let isLive = !isNextCard && match.status.isLive
        let outcome = isNextCard ? nil : match.outcome(forTeamID: teamID)
        let destination = match.matchURL ?? entry.selectedTeamPageURL

        return Link(destination: destination) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    if isLive {
                        liveBadge(clock: match.status.liveClockDisplay, compact: false)
                    } else {
                        Text(isNextCard ? "NEXT MATCH" : "LAST RESULT")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }

                    if let tournament = match.tournamentName {
                        Text("· \(tournament)")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    venuePill(badge: match.venueBadge(forTeamID: teamID))

                    if let outcome {
                        outcomeBadge(outcome)
                    }
                }

                HStack(spacing: 8) {
                    HStack(spacing: 6) {
                        WidgetCrestImage(teamID: match.home.id, crests: entry.crests, size: 20, fallbackTint: .secondary)
                        Text(match.home.name)
                            .font(.system(size: 12.5, weight: match.home.id == teamID ? .semibold : .regular))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    if !isNextCard, let score = match.scoreDisplay {
                        Text(score)
                            .font(.system(size: 16, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .widgetAccentable()
                            .fixedSize()
                            .padding(.horizontal, 4)
                    } else {
                        Text("vs")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .fixedSize()
                            .padding(.horizontal, 4)
                    }

                    HStack(spacing: 6) {
                        Text(match.away.name)
                            .font(.system(size: 12.5, weight: match.away.id == teamID ? .semibold : .regular))
                            .lineLimit(1)
                            .multilineTextAlignment(.trailing)
                        WidgetCrestImage(teamID: match.away.id, crests: entry.crests, size: 20, fallbackTint: .secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }

                HStack(spacing: 6) {
                    if isNextCard {
                        if let kickoff = match.kickoff {
                            Text(kickoff.formatted(date: .abbreviated, time: .shortened))
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            countdownPill(kickoff: kickoff, now: entry.date)
                        } else {
                            Text("Kickoff TBD")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                            Spacer()
                        }
                    } else if isLive {
                        Text("\(match.venueLabel(forTeamID: teamID)) · Click to open in FotMob")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                        Spacer()
                    } else if let kickoff = match.kickoff {
                        Text(kickoff.formatted(date: .abbreviated, time: .shortened))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                }
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isLive ? Color.green.opacity(0.11) : Color.primary.opacity(0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(isLive ? Color.green.opacity(0.35) : Color.clear, lineWidth: 1)
            )
            .foregroundStyle(.primary)
        }
    }

    private var largeFooter: some View {
        HStack {
            if let fetchedAt = entry.snapshot?.fetchedAt {
                Text(updatedShortText(fetchedAt: fetchedAt, now: entry.date))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            } else {
                Text("dieuthyno · FotMob")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Link(destination: FotMobWidgetConstants.settingsURL) {
                Text("Settings…")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.accentColor)
            }
        }
    }

    // MARK: - Shared Components

    private func compactMessageState(symbol: String, title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color.accentColor)
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
            Text(subtitle)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
    }

    private func mediumActionBanner(
        symbol: String,
        title: String,
        subtitle: String,
        actionTitle: String,
        destination: URL = FotMobWidgetConstants.settingsURL
    ) -> some View {
        Link(destination: destination) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Color.accentColor)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 12.5, weight: .semibold))
                    Text(subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                Spacer(minLength: 4)

                Text(actionTitle)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(
                        Capsule()
                            .fill(Color.accentColor.opacity(0.14))
                    )
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(0.055))
            )
            .foregroundStyle(.primary)
        }
    }

    private func liveBadge(clock: String?, compact: Bool) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(Color.green)
                .frame(width: 5.5, height: 5.5)
            Text(compact ? (clock ?? "LIVE") : "LIVE")
                .font(.system(size: 9.5, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(.green)

            if !compact, let clock, clock != "LIVE" {
                Text(clock)
                    .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.green)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(
            Capsule()
                .fill(Color.green.opacity(0.16))
        )
        .widgetAccentable()
    }

    private func venuePill(badge: String) -> some View {
        Text(badge)
            .font(.system(size: 9, weight: .semibold, design: .rounded))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4.5)
            .padding(.vertical, 1.5)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Color.primary.opacity(0.08))
            )
    }

    private func outcomeBadge(_ outcome: FotMobMatchOutcome) -> some View {
        let color: Color
        switch outcome {
        case .win: color = .green
        case .draw: color = .orange
        case .loss: color = .red
        }

        return Text(outcome.badgeText)
            .font(.system(size: 9.5, weight: .bold, design: .rounded))
            .foregroundStyle(color)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(color.opacity(0.16))
            )
            .widgetAccentable()
    }

    private func countdownPill(kickoff: Date, now: Date) -> some View {
        Text(FotMobParser.formatCountdown(until: kickoff, from: now))
            .font(.system(size: 9.5, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(Color.accentColor)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                Capsule()
                    .fill(Color.accentColor.opacity(0.13))
            )
            .widgetAccentable()
            .fixedSize()
    }

    private func updatedShortText(fetchedAt: Date, now: Date) -> String {
        let elapsed = now.timeIntervalSince(fetchedAt)
        let prefix = entry.isCachedFallback ? "Cached" : "Updated"
        if elapsed < 45 {
            return "\(prefix) just now"
        }
        // Relative to the entry's date: WidgetKit renders entries ahead of when they are shown.
        let formatter = RelativeDateTimeFormatter()
        formatter.dateTimeStyle = .named
        formatter.unitsStyle = .abbreviated
        let relative = formatter.localizedString(for: fetchedAt, relativeTo: now)
        return "\(prefix) \(relative)"
    }

    private var headerTint: Color {
        guard entry.isEnabled else { return .secondary }
        return entry.snapshot?.isLive == true ? .green : .accentColor
    }
}

/// Synchronously renders preloaded crest bytes from the WidgetKit timeline entry.
private struct WidgetCrestImage: View {
    let teamID: Int?
    let crests: [Int: Data]
    let size: CGFloat
    let fallbackTint: Color

    var body: some View {
        if let teamID,
           let data = crests[teamID],
           let image = NSImage(data: data) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: size, height: size)
        } else {
            Image(systemName: "soccerball")
                .resizable()
                .scaledToFit()
                .padding(size * 0.12)
                .foregroundStyle(fallbackTint)
                .frame(width: size, height: size)
        }
    }
}
