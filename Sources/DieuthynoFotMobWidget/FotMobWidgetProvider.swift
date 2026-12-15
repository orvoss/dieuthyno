import Foundation
import DieuthynoCore
import WidgetKit

struct FotMobWidgetEntry: TimelineEntry, Sendable {
    let date: Date
    let state: FotMobWidgetState?
    let snapshot: FotMobTeamSnapshot?
    let crests: [Int: Data]
    let isPlaceholder: Bool
    let isCachedFallback: Bool

    var isEnabled: Bool {
        state?.isEnabled ?? true
    }

    var hasSelectedTeam: Bool {
        state?.hasSelectedTeam ?? false
    }

    var selectedTeamID: Int? {
        snapshot?.team.id ?? state?.selectedTeamID
    }

    var selectedTeamName: String {
        snapshot?.team.name
            ?? state?.configuration.selectedTeamName
            ?? "FotMob"
    }

    var selectedTeamPageURL: URL {
        snapshot?.team.pageURL
            ?? state?.selectedTeamID.flatMap(FotMobTeam.pageURL(forTeamID:))
            ?? FotMobWidgetConstants.settingsURL
    }

    var primaryActionURL: URL {
        state?.primaryActionURL ?? FotMobWidgetConstants.settingsURL
    }

    static func placeholder(now: Date = Date()) -> FotMobWidgetEntry {
        let liverpool = FotMobTeam(
            id: 8650,
            name: "Liverpool",
            shortName: "LIV",
            country: "ENG",
            primaryColorHex: "#c8102e"
        )
        let liveMatch = FotMobMatch(
            id: "preview-live",
            home: FotMobMatchSide(id: 8650, name: "Liverpool", shortName: "LIV", score: 2),
            away: FotMobMatchSide(id: 9825, name: "Arsenal", shortName: "ARS", score: 1),
            status: .live(clock: "67'"),
            kickoff: now.addingTimeInterval(-4_020),
            tournamentName: "Premier League"
        )
        let nextMatch = FotMobMatch(
            id: "preview-next",
            home: FotMobMatchSide(id: 8633, name: "Real Madrid", shortName: "RMA"),
            away: FotMobMatchSide(id: 8650, name: "Liverpool", shortName: "LIV"),
            status: .scheduled,
            kickoff: now.addingTimeInterval(3 * 86_400 + 4 * 3_600),
            tournamentName: "Champions League"
        )
        let snapshot = FotMobTeamSnapshot(
            team: liverpool,
            currentOrLastMatch: liveMatch,
            nextMatch: nextMatch,
            fetchedAt: now
        )
        let config = FotMobConfiguration(
            isEnabled: true,
            selectedTeamID: 8650,
            selectedTeamName: "Liverpool",
            selectedTeamShortName: "LIV"
        )
        let state = FotMobWidgetState(configuration: config, snapshot: snapshot, updatedAt: now)
        return FotMobWidgetEntry(
            date: now,
            state: state,
            snapshot: snapshot,
            crests: [:],
            isPlaceholder: true,
            isCachedFallback: false
        )
    }
}

struct FotMobWidgetTimelineProvider: TimelineProvider {
    private let loader = FotMobWidgetDataLoader()

    func placeholder(in context: Context) -> FotMobWidgetEntry {
        FotMobWidgetEntry.placeholder()
    }

    func getSnapshot(in context: Context, completion: @escaping (FotMobWidgetEntry) -> Void) {
        let isPreview = context.isPreview
        Task {
            let now = Date()
            let payload = await loader.load(allowNetworkFetch: !isPreview, now: now)
            if isPreview && (payload.state == nil || payload.state?.hasSelectedTeam == false) {
                completion(FotMobWidgetEntry.placeholder(now: now))
                return
            }
            completion(
                FotMobWidgetEntry(
                    date: now,
                    state: payload.state,
                    snapshot: payload.snapshot,
                    crests: payload.crests,
                    isPlaceholder: false,
                    isCachedFallback: payload.isCachedFallback
                )
            )
        }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<FotMobWidgetEntry>) -> Void) {
        Task {
            let now = Date()
            let payload = await loader.load(allowNetworkFetch: true, now: now)

            let reloadDate = FotMobWidgetTimelinePolicy.nextReloadDate(
                state: payload.state,
                snapshot: payload.snapshot,
                fetchFailed: payload.fetchFailed,
                now: now
            )

            let entryDates = FotMobWidgetTimelinePolicy.entryDates(
                snapshot: payload.snapshot,
                now: now,
                reloadDate: reloadDate
            )

            let entries = entryDates.map { entryDate in
                FotMobWidgetEntry(
                    date: entryDate,
                    state: payload.state,
                    snapshot: payload.snapshot,
                    crests: payload.crests,
                    isPlaceholder: false,
                    isCachedFallback: payload.isCachedFallback
                )
            }

            let policy: TimelineReloadPolicy = reloadDate.map { .after($0) } ?? .never
            completion(Timeline(entries: entries, policy: policy))
        }
    }
}
