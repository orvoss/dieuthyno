import AppKit
import DieuthynoCore
import SwiftUI

public struct FotMobPopoverView: View {
    @Bindable var utility: FotMobUtility
    let openSettings: () -> Void

    public init(utility: FotMobUtility, openSettings: @escaping () -> Void) {
        self.utility = utility
        self.openSettings = openSettings
    }

    public var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let now = context.date
            UtilityPopoverShell(
                title: utility.selectedTeamDisplayName ?? utility.descriptor.name,
                subtitle: headerSubtitle,
                symbolName: utility.descriptor.symbolName,
                tint: iconTint,
                isEnabled: $utility.isEnabled,
                width: DieuthynoMetrics.widePopoverWidth,
                openSettings: openSettings,
                headerAccessory: {
                    headerAccessory
                },
                content: {
                    popoverContent(now: now)
                },
                footerLeading: {
                    Text(footerTimestamp(now: now))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            )
        }
        .onAppear {
            utility.setPopoverVisible(true)
        }
        .onDisappear {
            utility.setPopoverVisible(false)
        }
    }

    @ViewBuilder
    private func popoverContent(now: Date) -> some View {
        if !utility.isEnabled {
            disabledBanner
        } else if !utility.configuration.hasSelectedTeam {
            noTeamEmptyState
        } else {
            if let errorMessage = utility.lastErrorMessage {
                errorBanner(errorMessage)
            }

            if utility.isLoading && utility.snapshot == nil {
                loadingCard
            } else if let snapshot = utility.snapshot {
                matchesSection(snapshot: snapshot, now: now)
            } else if utility.lastErrorMessage == nil {
                emptyMatchesCard
            }
        }
    }

    // MARK: - Header

    @ViewBuilder
    private var headerAccessory: some View {
        if utility.isEnabled && utility.configuration.hasSelectedTeam {
            Button {
                utility.openTeamPage()
            } label: {
                Image(systemName: "arrow.up.right.square")
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.borderless)
            .help("Open team page in FotMob")

            Button {
                utility.refreshNow()
            } label: {
                Group {
                    if utility.isLoading {
                        ProgressView()
                            .controlSize(.small)
                            .scaleEffect(0.75)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 12, weight: .medium))
                    }
                }
                .frame(width: 22, height: 22)
            }
            .buttonStyle(.borderless)
            .disabled(utility.isLoading)
            .help("Refresh matches now")
        }
    }

    private var headerSubtitle: String {
        guard utility.isEnabled else { return "FotMob off" }
        guard utility.configuration.hasSelectedTeam else { return "No team selected" }
        if utility.snapshot?.isLive == true {
            return "Live match in progress"
        }
        if utility.isLoading && utility.snapshot == nil {
            return "Loading schedule…"
        }
        if let country = utility.snapshot?.team.country, !country.isEmpty {
            return "FotMob · \(country)"
        }
        return "FotMob"
    }

    // MARK: - Matches Content

    private func matchesSection(snapshot: FotMobTeamSnapshot, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let currentOrLast = snapshot.currentOrLastMatch {
                currentOrLastMatchCard(
                    match: currentOrLast,
                    teamID: snapshot.team.id
                )
            }

            if let next = snapshot.nextMatch {
                nextMatchCard(
                    match: next,
                    teamID: snapshot.team.id,
                    now: now
                )
            }

            if snapshot.currentOrLastMatch == nil && snapshot.nextMatch == nil {
                emptyMatchesCard
            }
        }
    }

    private func currentOrLastMatchCard(match: FotMobMatch, teamID: Int) -> some View {
        let isLive = match.status.isLive
        let outcome = match.outcome(forTeamID: teamID)

        return Button {
            utility.openMatch(match)
        } label: {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 6) {
                    if isLive {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(Color.green)
                                .frame(width: 6, height: 6)
                            Text("LIVE")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.green)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            Capsule()
                                .fill(Color.green.opacity(0.16))
                        )

                        if let clock = match.status.liveClockDisplay, clock != "LIVE" {
                            Text(clock)
                                .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(.green)
                        }
                    } else {
                        Text("LAST RESULT")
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

                matchScoreboardRow(match: match, teamID: teamID, showScore: true)

                HStack {
                    if isLive {
                        Text("\(match.venueLabel(forTeamID: teamID)) · Click to open in FotMob")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    } else if let kickoff = match.kickoff {
                        Text(kickoff.formatted(date: .abbreviated, time: .shortened))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    } else {
                        Text(match.venueLabel(forTeamID: teamID))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Image(systemName: "arrow.up.right.square")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: DieuthynoMetrics.tileCornerRadius, style: .continuous)
                    .fill(isLive ? DieuthynoSurface.bannerFill(.green) : DieuthynoSurface.subtleFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(isLive ? Color.green.opacity(0.35) : Color.clear, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .help("Open match on FotMob")
    }

    private func nextMatchCard(match: FotMobMatch, teamID: Int, now: Date) -> some View {
        Button {
            utility.openMatch(match)
        } label: {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 6) {
                    Text("NEXT MATCH")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.secondary)

                    if let tournament = match.tournamentName {
                        Text("· \(tournament)")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    venuePill(badge: match.venueBadge(forTeamID: teamID))
                }

                matchScoreboardRow(match: match, teamID: teamID, showScore: false)

                HStack(spacing: 6) {
                    if let kickoff = match.kickoff {
                        Text(kickoff.formatted(date: .abbreviated, time: .shortened))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)

                        Spacer(minLength: 4)

                        Text(FotMobParser.formatCountdown(until: kickoff, from: now))
                            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(
                                Capsule()
                                    .fill(Color.accentColor.opacity(0.12))
                            )
                    } else {
                        Text("Kickoff TBD")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: DieuthynoMetrics.tileCornerRadius, style: .continuous)
                    .fill(DieuthynoSurface.subtleFill)
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .help("Open fixture on FotMob")
    }

    private func matchScoreboardRow(match: FotMobMatch, teamID: Int, showScore: Bool) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                FotMobCrestImage(url: match.home.crestURL, size: 18, fallbackTint: .secondary)
                Text(match.home.name)
                    .font(.system(size: 12, weight: match.home.id == teamID ? .semibold : .regular))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if showScore, let score = match.scoreDisplay {
                Text(score)
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .fixedSize()
                    .padding(.horizontal, 6)
            } else {
                Text("vs")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .padding(.horizontal, 4)
            }

            HStack(spacing: 6) {
                Text(match.away.name)
                    .font(.system(size: 12, weight: match.away.id == teamID ? .semibold : .regular))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .multilineTextAlignment(.trailing)
                FotMobCrestImage(url: match.away.crestURL, size: 18, fallbackTint: .secondary)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private func venuePill(badge: String) -> some View {
        Text(badge)
            .font(.system(size: 9.5, weight: .semibold, design: .rounded))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Color.primary.opacity(0.08))
            )
    }

    private func outcomeBadge(_ outcome: FotMobMatchOutcome) -> some View {
        let color: Color
        switch outcome {
        case .win:
            color = .green
        case .draw:
            color = .orange
        case .loss:
            color = .red
        }

        return Text(outcome.badgeText)
            .font(.system(size: 10, weight: .bold, design: .rounded))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(color.opacity(0.16))
            )
    }

    // MARK: - States & Banners

    private var noTeamEmptyState: some View {
        DieuthynoCard(horizontalPadding: 11, verticalPadding: 11, cornerRadius: DieuthynoMetrics.tileCornerRadius) {
          VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "soccerball")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Pick your club")
                        .font(.system(size: 12.5, weight: .semibold))
                    Text("Track live scores, last result, and upcoming fixtures from FotMob.")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Button {
                openSettings()
            } label: {
                Label("Select Team in Settings…", systemImage: "magnifyingglass")
                    .font(.system(size: 12, weight: .medium))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
          }
        }
    }

    private var loadingCard: some View {
        DieuthynoCard(horizontalPadding: 12, verticalPadding: 12, cornerRadius: DieuthynoMetrics.tileCornerRadius) {
          HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text("Fetching fixtures from FotMob…")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            Spacer()
          }
        }
    }

    private var emptyMatchesCard: some View {
        DieuthynoCard(horizontalPadding: 11, verticalPadding: 11, cornerRadius: DieuthynoMetrics.tileCornerRadius) {
          HStack(spacing: 8) {
            Image(systemName: "calendar")
                .foregroundStyle(.secondary)
            Text("No recent or upcoming fixtures available.")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            Spacer()
          }
        }
    }

    private func errorBanner(_ message: String) -> some View {
        DieuthynoBanner(tint: .orange, padding: 9) {
          HStack(alignment: .top, spacing: 7) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .font(.system(size: 12))
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 2) {
                Text(utility.snapshot != nil ? "Showing cached data" : "Couldn't refresh FotMob")
                    .font(.system(size: 11, weight: .semibold))
                Text(message)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 4)

            Button("Retry") {
                utility.refreshNow()
            }
            .controlSize(.small)
            .buttonStyle(.bordered)
            .disabled(utility.isLoading)
          }
        }
    }

    private var disabledBanner: some View {
        DieuthynoCard(horizontalPadding: 10, verticalPadding: 8) {
          HStack(spacing: 6) {
            Circle()
                .fill(Color.secondary.opacity(0.45))
                .frame(width: 7, height: 7)
            Text("FotMob is off")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            Spacer()
          }
        }
    }

    // MARK: - Footer

    private func footerTimestamp(now: Date) -> String {
        guard let fetchedAt = utility.snapshot?.fetchedAt else {
            return utility.configuration.hasSelectedTeam ? "Not updated yet" : "FotMob"
        }
        let elapsed = now.timeIntervalSince(fetchedAt)
        let relative = elapsed < 45
            ? "just now"
            : fetchedAt.formatted(.relative(presentation: .named, unitsStyle: .abbreviated))
        if utility.isUsingCachedData {
            return "Cached · \(relative)"
        }
        return "Updated \(relative)"
    }

    private var iconTint: Color {
        switch utility.healthState {
        case .active:
            return utility.snapshot?.isLive == true ? .green : .accentColor
        case .needsPermission, .error:
            return .orange
        case .disabled:
            return .secondary
        }
    }
}

/// Shared in-memory crest image cache and deduplicated network loader.
@MainActor
final class FotMobCrestImageLoader {
    static let shared = FotMobCrestImageLoader()

    private let cache: NSCache<NSURL, NSImage> = {
        let cache = NSCache<NSURL, NSImage>()
        cache.countLimit = 128
        return cache
    }()
    private var inFlightTasks: [URL: Task<Data?, Never>] = [:]

    func cachedImage(for url: URL) -> NSImage? {
        cache.object(forKey: url as NSURL)
    }

    func loadImage(for url: URL) async -> NSImage? {
        if let cached = cache.object(forKey: url as NSURL) {
            return cached
        }

        let task: Task<Data?, Never>
        if let existing = inFlightTasks[url] {
            task = existing
        } else {
            let newTask = Task.detached(priority: .utility) { () -> Data? in
                var request = URLRequest(
                    url: url,
                    cachePolicy: .returnCacheDataElseLoad,
                    timeoutInterval: 10
                )
                request.httpMethod = "GET"
                guard let (data, response) = try? await URLSession.shared.data(for: request) else {
                    return nil
                }
                if let http = response as? HTTPURLResponse,
                   !(200...299).contains(http.statusCode) {
                    return nil
                }
                return data
            }
            inFlightTasks[url] = newTask
            task = newTask
        }

        let data = await task.value
        if inFlightTasks[url] == task {
            inFlightTasks[url] = nil
        }

        if let cached = cache.object(forKey: url as NSURL) {
            return cached
        }
        guard let data, let image = NSImage(data: data) else {
            return nil
        }
        cache.setObject(image, forKey: url as NSURL)
        return image
    }
}

/// Reusable cached team crest image with a clean soccerball placeholder.
struct FotMobCrestImage: View {
    let url: URL?
    let size: CGFloat
    let fallbackTint: Color

    @State private var loadedImage: NSImage?
    @State private var loadedURL: URL?

    var body: some View {
        let displayImage: NSImage? = {
            guard let url else { return nil }
            if let cached = FotMobCrestImageLoader.shared.cachedImage(for: url) {
                return cached
            }
            return loadedURL == url ? loadedImage : nil
        }()

        Group {
            if let displayImage {
                Image(nsImage: displayImage)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
            } else {
                fallbackIcon
            }
        }
        .frame(width: size, height: size)
        .task(id: url) {
            guard let url else {
                loadedImage = nil
                loadedURL = nil
                return
            }
            if let cached = FotMobCrestImageLoader.shared.cachedImage(for: url) {
                loadedImage = cached
                loadedURL = url
                return
            }
            let fetched = await FotMobCrestImageLoader.shared.loadImage(for: url)
            guard !Task.isCancelled else { return }
            loadedImage = fetched
            loadedURL = url
        }
    }

    private var fallbackIcon: some View {
        Image(systemName: "soccerball")
            .resizable()
            .scaledToFit()
            .padding(size * 0.14)
            .foregroundStyle(fallbackTint)
    }
}
