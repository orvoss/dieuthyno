import Foundation
import DieuthynoCore

/// Result produced by `FotMobWidgetDataLoader` for a single WidgetKit refresh cycle.
struct FotMobWidgetLoadedPayload: Sendable {
    let state: FotMobWidgetState?
    let snapshot: FotMobTeamSnapshot?
    let crests: [Int: Data]
    let fetchFailed: Bool
    let isCachedFallback: Bool
}

/// Reads shared FotMob state from `dieuthyno`, optionally refreshes live/upcoming fixtures
/// directly from FotMob, and resolves crest image bytes synchronously for WidgetKit rendering.
struct FotMobWidgetDataLoader: Sendable {
    private let sharedStore: FotMobWidgetStore
    private let localCacheDirectoryURL: URL

    init(
        sharedStore: FotMobWidgetStore = FotMobWidgetStore(),
        localCacheDirectoryURL: URL? = nil
    ) {
        self.sharedStore = sharedStore
        if let localCacheDirectoryURL {
            self.localCacheDirectoryURL = localCacheDirectoryURL
        } else {
            let cachesBase = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.localCacheDirectoryURL = cachesBase.appendingPathComponent("FotMobWidgetCache", isDirectory: true)
        }
    }

    func load(allowNetworkFetch: Bool, now: Date = Date()) async -> FotMobWidgetLoadedPayload {
        let state = sharedStore.loadBestAvailableState()

        guard let state else {
            return FotMobWidgetLoadedPayload(
                state: nil,
                snapshot: nil,
                crests: [:],
                fetchFailed: false,
                isCachedFallback: false
            )
        }

        guard state.isEnabled, let teamID = state.selectedTeamID, teamID > 0 else {
            let crests = await loadCrests(for: state.referencedTeamIDs, allowNetworkFetch: false)
            return FotMobWidgetLoadedPayload(
                state: state,
                snapshot: state.matchingSnapshot,
                crests: crests,
                fetchFailed: false,
                isCachedFallback: false
            )
        }

        let localSnapshot = loadLocalCachedSnapshot()
        var activeSnapshot = FotMobWidgetStore.selectFresherSnapshot(
            primary: state.matchingSnapshot,
            secondary: localSnapshot,
            expectedTeamID: teamID
        )

        var fetchFailed = false
        var isCachedFallback = false

        if allowNetworkFetch,
           FotMobWidgetTimelinePolicy.shouldFetchFreshData(
               snapshot: activeSnapshot,
               configuration: state.configuration,
               now: now
           ) {
            if let fresh = await fetchFreshSnapshot(teamID: teamID, now: now) {
                activeSnapshot = fresh
                saveLocalCachedSnapshot(fresh)
            } else {
                fetchFailed = true
                isCachedFallback = activeSnapshot != nil
            }
        }

        let effectiveState = FotMobWidgetState(
            configuration: state.configuration,
            snapshot: activeSnapshot,
            updatedAt: state.updatedAt
        )

        let crests = await loadCrests(
            for: effectiveState.referencedTeamIDs,
            allowNetworkFetch: allowNetworkFetch
        )

        return FotMobWidgetLoadedPayload(
            state: effectiveState,
            snapshot: activeSnapshot,
            crests: crests,
            fetchFailed: fetchFailed,
            isCachedFallback: isCachedFallback
        )
    }

    // MARK: - Network Fetching

    private func fetchFreshSnapshot(teamID: Int, now: Date) async -> FotMobTeamSnapshot? {
        guard let url = FotMobEndpoints.teamDataURL(teamID: teamID) else {
            return nil
        }

        var request = URLRequest(
            url: url,
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: 10
        )
        request.httpMethod = "GET"
        request.setValue(
            "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
            forHTTPHeaderField: "Accept"
        )
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        request.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15",
            forHTTPHeaderField: "User-Agent"
        )

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                return nil
            }
            return try FotMobParser.parseTeamSnapshot(
                from: data,
                expectedTeamID: teamID,
                now: now
            )
        } catch {
            return nil
        }
    }

    // MARK: - Crest Loading (Shared Cache -> Local Container Cache -> Network)

    private func loadCrests(for teamIDs: [Int], allowNetworkFetch: Bool) async -> [Int: Data] {
        guard !teamIDs.isEmpty else { return [:] }

        return await withTaskGroup(of: (Int, Data?).self, returning: [Int: Data].self) { group in
            for teamID in teamIDs {
                group.addTask {
                    if let sharedData = sharedStore.loadCrestData(forTeamID: teamID) {
                        return (teamID, sharedData)
                    }
                    if let cachedData = loadLocalCrestData(forTeamID: teamID) {
                        return (teamID, cachedData)
                    }
                    guard allowNetworkFetch,
                          let url = FotMobTeam.crestURL(forTeamID: teamID)
                    else {
                        return (teamID, nil)
                    }

                    var request = URLRequest(
                        url: url,
                        cachePolicy: .returnCacheDataElseLoad,
                        timeoutInterval: 8
                    )
                    request.httpMethod = "GET"

                    do {
                        let (data, response) = try await URLSession.shared.data(for: request)
                        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                            return (teamID, nil)
                        }
                        guard !data.isEmpty else { return (teamID, nil) }
                        saveLocalCrestData(data, forTeamID: teamID)
                        return (teamID, data)
                    } catch {
                        return (teamID, nil)
                    }
                }
            }

            var resolved: [Int: Data] = [:]
            for await (teamID, data) in group {
                if let data {
                    resolved[teamID] = data
                }
            }
            return resolved
        }
    }

    // MARK: - Local Widget Container Cache

    private var localSnapshotURL: URL {
        localCacheDirectoryURL.appendingPathComponent("snapshot.json", isDirectory: false)
    }

    private var localCrestsDirectoryURL: URL {
        localCacheDirectoryURL.appendingPathComponent("crests", isDirectory: true)
    }

    private func loadLocalCachedSnapshot() -> FotMobTeamSnapshot? {
        guard let data = try? Data(contentsOf: localSnapshotURL) else { return nil }
        return try? JSONDecoder().decode(FotMobTeamSnapshot.self, from: data)
    }

    private func saveLocalCachedSnapshot(_ snapshot: FotMobTeamSnapshot) {
        let fm = FileManager.default
        try? fm.createDirectory(at: localCacheDirectoryURL, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        try? data.write(to: localSnapshotURL, options: .atomic)
    }

    private func loadLocalCrestData(forTeamID teamID: Int) -> Data? {
        let url = localCrestsDirectoryURL.appendingPathComponent("\(teamID).png", isDirectory: false)
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
        return data
    }

    private func saveLocalCrestData(_ data: Data, forTeamID teamID: Int) {
        let fm = FileManager.default
        try? fm.createDirectory(at: localCrestsDirectoryURL, withIntermediateDirectories: true)
        let url = localCrestsDirectoryURL.appendingPathComponent("\(teamID).png", isDirectory: false)
        try? data.write(to: url, options: .atomic)
    }
}
