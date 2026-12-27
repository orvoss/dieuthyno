import AppKit
import Foundation
import Observation
import DieuthynoCore
import SwiftUI
import WidgetKit

@MainActor
@Observable
public final class FotMobUtility: DieuthynoUtility {
    private static let configStorageKey = "dieuthyno.utility.fotmob.configuration"
    private static let snapshotStorageKey = "dieuthyno.utility.fotmob.cachedSnapshot"

    public let descriptor = UtilityDescriptor(
        id: "fotmob",
        name: "FotMob",
        shortName: "FotMob",
        subtitle: "Live scores, last result, and next fixture",
        symbolName: "soccerball"
    )

    public let requiresAccessibilityPermission = false
    public var onStateChange: (() -> Void)?

    public var configuration: FotMobConfiguration {
        didSet {
            guard !suppressConfigDidSet, configuration != oldValue else { return }
            persistConfiguration()
            handleConfigurationChange(from: oldValue, to: configuration)
        }
    }

    public private(set) var snapshot: FotMobTeamSnapshot?
    public private(set) var isLoading: Bool = false
    public private(set) var lastErrorMessage: String?
    public private(set) var consecutiveFailures: Int = 0
    public private(set) var isUsingCachedData: Bool = false
    public private(set) var nextPollDate: Date?
    public private(set) var displayTick: Int = 0
    public private(set) var isPopoverVisible: Bool = false
    public private(set) var isMenuBarPinned: Bool = false

    public private(set) var isSearching: Bool = false
    public private(set) var searchResults: [FotMobTeamSearchResult] = []
    public private(set) var searchErrorMessage: String?

    @ObservationIgnored
    private let configurationStore: CodableDefaultsStore<FotMobConfiguration>
    @ObservationIgnored
    private let snapshotStore: CodableDefaultsStore<FotMobTeamSnapshot?>
    @ObservationIgnored
    private let dataSource: any FotMobDataSource
    @ObservationIgnored
    private let widgetStore: FotMobWidgetStore
    @ObservationIgnored
    private var isStarted: Bool = false
    @ObservationIgnored
    private var isSystemAsleep: Bool = false
    @ObservationIgnored
    private var suppressConfigDidSet: Bool = false
    @ObservationIgnored
    private var fetchGeneration: Int = 0
    @ObservationIgnored
    private var searchGeneration: Int = 0
    @ObservationIgnored
    private nonisolated(unsafe) var workspaceObservers: [NSObjectProtocol] = []
    @ObservationIgnored
    private nonisolated(unsafe) var pollingTask: Task<Void, Never>?
    @ObservationIgnored
    private nonisolated(unsafe) var wakeRefreshTask: Task<Void, Never>?
    @ObservationIgnored
    private nonisolated(unsafe) var searchTask: Task<Void, Never>?
    @ObservationIgnored
    private nonisolated(unsafe) var displayTickTask: Task<Void, Never>?
    @ObservationIgnored
    private nonisolated(unsafe) var crestTemplateTask: Task<Void, Never>?
    @ObservationIgnored
    private nonisolated(unsafe) var widgetCrestSyncTask: Task<Void, Never>?
    @ObservationIgnored
    private nonisolated(unsafe) var widgetRegistrationTask: Task<Void, Never>?
    @ObservationIgnored
    private var menuBarCrestImage: NSImage?
    @ObservationIgnored
    private var menuBarCrestTeamID: Int?

    public var isEnabled: Bool {
        get { configuration.isEnabled }
        set { configuration.isEnabled = newValue }
    }

    public var healthState: UtilityHealthState {
        guard configuration.isEnabled else {
            return .disabled
        }
        if let error = lastErrorMessage {
            // Keep inline error message without turning the global hub icon orange on transient
            // single/double offline failures when a cached snapshot is available.
            if snapshot == nil || consecutiveFailures >= 3 {
                return .error(error)
            }
        }
        return .active
    }

    public var menuBarTitle: String? {
        nil
    }

    /// The menu bar shows only the crest; the notch keeps the live/next-match badge.
    public var bridgeBadgeText: String? {
        isEnabled ? FotMobParser.formatMenuBarTitle(snapshot: snapshot, style: .liveOrNext) : nil
    }

    public var isBusy: Bool {
        isLoading
    }

    public var directActionLabel: String? {
        (isEnabled && configuration.selectedTeamID != nil) ? "Refresh" : nil
    }

    public func performBridgeDirectAction() {
        refreshNow()
    }

    public var menuBarImage: NSImage? {
        guard configuration.isEnabled,
              let activeTeamID = snapshot?.team.id ?? configuration.selectedTeamID,
              menuBarCrestTeamID == activeTeamID
        else { return nil }
        return menuBarCrestImage
    }

    public var menuBarImageKey: String? {
        guard configuration.isEnabled,
              let activeTeamID = snapshot?.team.id ?? configuration.selectedTeamID,
              menuBarCrestTeamID == activeTeamID,
              menuBarCrestImage != nil
        else { return nil }
        return "fotmob.crest.\(activeTeamID)"
    }

    public var statusLine: String {
        _ = displayTick
        guard configuration.isEnabled else {
            return "FotMob off"
        }
        guard configuration.hasSelectedTeam else {
            return "Select a team in Settings"
        }
        if isLoading && snapshot == nil {
            let teamLabel = configuration.selectedTeamName ?? "team"
            return "Loading \(teamLabel)…"
        }
        if let snapshot {
            if let live = snapshot.liveMatch {
                let score = live.compactScoreDisplay ?? "0-0"
                let clock = live.status.liveClockDisplay ?? "LIVE"
                return "\(live.home.abbreviation) \(score) \(live.away.abbreviation) · \(clock)"
            }
            if let next = snapshot.nextMatch {
                let opponent = next.opponent(forTeamID: snapshot.team.id).name
                let prefix = next.isHome(teamID: snapshot.team.id) ? "vs" : "@"
                if let kickoff = next.kickoff {
                    let countdown = FotMobParser.formatCountdown(until: kickoff, from: Date())
                    return "\(snapshot.team.name) · \(prefix) \(opponent) \(countdown)"
                }
                return "\(snapshot.team.name) · \(prefix) \(opponent)"
            }
            if let last = snapshot.lastCompletedMatch {
                let opponent = last.opponent(forTeamID: snapshot.team.id).name
                if let scores = last.scoreForTeam(teamID: snapshot.team.id) {
                    let badge = last.outcome(forTeamID: snapshot.team.id)?.badgeText
                    let prefix = badge.map { "\($0) " } ?? ""
                    return "\(snapshot.team.name) · \(prefix)\(scores.team)-\(scores.opponent) vs \(opponent)"
                }
                return "\(snapshot.team.name) · vs \(opponent)"
            }
            return snapshot.team.name
        }
        if let error = lastErrorMessage {
            return error
        }
        return configuration.selectedTeamName ?? "No team selected"
    }

    public var selectedTeamDisplayName: String? {
        snapshot?.team.name ?? configuration.selectedTeamName
    }

    public var selectedTeamCrestURL: URL? {
        if let team = snapshot?.team {
            return team.crestURL
        }
        if let id = configuration.selectedTeamID {
            return FotMobTeam.crestURL(forTeamID: id)
        }
        return nil
    }

    public init(
        defaults: UserDefaults = .standard,
        dataSource: any FotMobDataSource = URLSessionFotMobDataSource(),
        widgetStore: FotMobWidgetStore = FotMobWidgetStore()
    ) {
        let configurationStore = CodableDefaultsStore<FotMobConfiguration>(
            key: Self.configStorageKey,
            defaults: defaults,
            category: "FotMob"
        )
        let snapshotStore = CodableDefaultsStore<FotMobTeamSnapshot?>(
            key: Self.snapshotStorageKey,
            defaults: defaults,
            category: "FotMob"
        )
        self.configurationStore = configurationStore
        self.snapshotStore = snapshotStore
        self.dataSource = dataSource
        self.widgetStore = widgetStore
        let loadedConfig = configurationStore.load(default: FotMobConfiguration())
        self.configuration = loadedConfig

        if let cached = snapshotStore.load(default: nil),
           cached.team.id == loadedConfig.selectedTeamID {
            self.snapshot = cached
            self.isUsingCachedData = true
        }
    }

    deinit {
        pollingTask?.cancel()
        wakeRefreshTask?.cancel()
        searchTask?.cancel()
        displayTickTask?.cancel()
        crestTemplateTask?.cancel()
        widgetCrestSyncTask?.cancel()
        widgetRegistrationTask?.cancel()
        if !workspaceObservers.isEmpty {
            let center = NSWorkspace.shared.notificationCenter
            for observer in workspaceObservers {
                center.removeObserver(observer)
            }
        }
    }

    // MARK: - DieuthynoUtility

    public func start() {
        guard !isStarted else { return }
        isStarted = true
        installWorkspaceObserversIfNeeded()
        reconcileMenuBarCrestIcon()
        registerWidgetExtensionIfBundled()
        syncWidgetState(reloadTimeline: true)
        reconcileLifecycle(triggerImmediateIfStale: true)
        onStateChange?()
    }

    public func stop() {
        isStarted = false
        stopPolling()
        stopDisplayTick()
        cancelSearch()
        crestTemplateTask?.cancel()
        crestTemplateTask = nil
        widgetCrestSyncTask?.cancel()
        widgetCrestSyncTask = nil
        widgetRegistrationTask?.cancel()
        widgetRegistrationTask = nil
        removeWorkspaceObservers()
    }

    public func refreshPermissions() {}

    public func makePopoverView(openSettings: @escaping () -> Void) -> AnyView {
        AnyView(
            FotMobPopoverView(utility: self, openSettings: openSettings)
        )
    }

    public func makeSettingsView() -> AnyView {
        AnyView(
            FotMobSettingsView(utility: self)
        )
    }

    // MARK: - Low-Energy Visibility & Pinning Controls

    /// Notifies the utility when its popover is shown or dismissed so background scraping runs only
    /// while scores are actively viewed or pinned to the menu bar.
    public func setPopoverVisible(_ visible: Bool) {
        guard visible != isPopoverVisible else { return }
        isPopoverVisible = visible
        reconcileLifecycle(triggerImmediateIfStale: visible)
    }

    /// Notifies the utility when it is pinned to or unpinned from the macOS menu bar.
    public func setMenuBarPinned(_ pinned: Bool) {
        guard pinned != isMenuBarPinned else { return }
        isMenuBarPinned = pinned
        reconcileMenuBarCrestIcon()
        reconcileLifecycle(triggerImmediateIfStale: pinned)
    }

    // MARK: - Public Actions

    public func refreshNow() {
        guard configuration.isEnabled, configuration.hasSelectedTeam else { return }
        isSystemAsleep = false
        reconcileDisplayTick()
        restartPolling(immediate: true)
    }

    /// One-off fetch for a surface that shows `statusLine` while nothing is polling.
    public func refreshIfStale() {
        guard isStarted, pollingTask == nil, !isSystemAsleep, isSnapshotStale() else { return }
        refreshNow()
    }

    public func selectTeam(id: Int, name: String? = nil, shortName: String? = nil) {
        guard id > 0 else { return }
        var updated = configuration
        updated.selectedTeamID = id
        updated.selectedTeamName = name ?? (id == configuration.selectedTeamID ? configuration.selectedTeamName : nil)
        updated.selectedTeamShortName = shortName ?? (id == configuration.selectedTeamID ? configuration.selectedTeamShortName : nil)
        configuration = updated
    }

    public func selectTeam(_ result: FotMobTeamSearchResult) {
        selectTeam(id: result.id, name: result.name, shortName: result.shortName)
    }

    @discardableResult
    public func selectTeam(fromInput input: String) -> Bool {
        guard let teamID = FotMobParser.parseTeamID(from: input) else {
            return false
        }
        let knownTeam = FotMobTeamSearchResult.popularTeams.first { $0.id == teamID }
        selectTeam(id: teamID, name: knownTeam?.name, shortName: knownTeam?.shortName)
        return true
    }

    public func clearSelectedTeam() {
        var updated = configuration
        updated.selectedTeamID = nil
        updated.selectedTeamName = nil
        updated.selectedTeamShortName = nil
        configuration = updated
    }

    public func searchTeams(query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            clearSearch()
            return
        }

        searchTask?.cancel()
        searchGeneration += 1
        let generation = searchGeneration
        isSearching = true
        searchErrorMessage = nil

        searchTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let data = try await self.dataSource.searchTeams(query: trimmed)
                try Task.checkCancellation()
                let results = try await Task.detached(priority: .utility) {
                    try FotMobParser.parseSearchResults(from: data)
                }.value
                guard !Task.isCancelled, generation == self.searchGeneration else { return }
                self.searchResults = results
                self.searchErrorMessage = results.isEmpty ? "No matching teams found." : nil
                self.isSearching = false
            } catch is CancellationError {
                if generation == self.searchGeneration {
                    self.isSearching = false
                }
            } catch {
                guard !Task.isCancelled, generation == self.searchGeneration else { return }
                self.searchResults = []
                self.searchErrorMessage = error.localizedDescription
                self.isSearching = false
            }
        }
    }

    public func clearSearch() {
        cancelSearch()
        searchResults = []
        searchErrorMessage = nil
    }

    public func openTeamPage() {
        let url = snapshot?.team.pageURL
            ?? configuration.selectedTeamID.flatMap(FotMobTeam.pageURL(forTeamID:))
        guard let url else { return }
        NSWorkspace.shared.open(url)
    }

    public func openMatch(_ match: FotMobMatch) {
        guard let url = match.matchURL else { return }
        NSWorkspace.shared.open(url)
    }

    public var isWidgetExtensionBundled: Bool {
        bundledWidgetExtensionURL != nil
    }

    /// Re-registers the embedded Notification Centre widget extension (when bundled),
    /// writes the latest FotMob state to the shared store, and asks WidgetKit to reload.
    public func reloadNotificationCenterWidget() {
        registerWidgetExtensionIfBundled()
        syncWidgetState(reloadTimeline: true)
    }

    // MARK: - Configuration & Polling Lifecycle

    private var shouldPollInBackground: Bool {
        isStarted
            && configuration.isEnabled
            && configuration.hasSelectedTeam
            && !isSystemAsleep
            && isPopoverVisible
    }

    private func isSnapshotStale(now: Date = Date()) -> Bool {
        guard let snapshot else { return true }
        if lastErrorMessage != nil { return true }
        let decision = FotMobPollingPolicy.nextPollDecision(
            snapshot: snapshot,
            configuration: configuration,
            consecutiveFailures: consecutiveFailures,
            now: now
        )
        let age = now.timeIntervalSince(snapshot.fetchedAt)
        return age >= max(decision.interval, 15)
    }

    private func reconcileLifecycle(triggerImmediateIfStale: Bool) {
        reconcileDisplayTick()
        reconcileMenuBarCrestIcon()

        guard shouldPollInBackground else {
            stopPolling()
            return
        }

        if pollingTask == nil {
            let shouldFetchNow = triggerImmediateIfStale && isSnapshotStale()
            restartPolling(immediate: shouldFetchNow)
        } else if triggerImmediateIfStale && !isLoading && isSnapshotStale() {
            restartPolling(immediate: true)
        }
    }

    private func handleConfigurationChange(
        from oldValue: FotMobConfiguration,
        to newValue: FotMobConfiguration
    ) {
        if !newValue.isEnabled {
            stopPolling()
            stopDisplayTick()
            if newValue.selectedTeamID != oldValue.selectedTeamID {
                discardTeamData(keepingTeamID: newValue.selectedTeamID)
            }
            syncWidgetState(reloadTimeline: true)
            onStateChange?()
            return
        }

        let teamChanged = newValue.selectedTeamID != oldValue.selectedTeamID
        let justEnabled = !oldValue.isEnabled && newValue.isEnabled
        let scheduleChanged = newValue.liveRefreshSeconds != oldValue.liveRefreshSeconds
            || newValue.idleRefreshMinutes != oldValue.idleRefreshMinutes
        let styleChanged = newValue.menuBarStyle != oldValue.menuBarStyle

        if teamChanged {
            stopPolling()
            lastErrorMessage = nil
            consecutiveFailures = 0
            discardTeamData(keepingTeamID: newValue.selectedTeamID)

            if let newID = newValue.selectedTeamID, newID > 0 {
                reconcileDisplayTick()
                reconcileMenuBarCrestIcon()
                // Fetch once immediately so Settings/popover populate the newly selected team,
                // then continue background polling only if visible or pinned with text.
                restartPolling(immediate: true)
            } else {
                stopDisplayTick()
            }
            syncWidgetState(reloadTimeline: true)
            onStateChange?()
            return
        }

        if justEnabled && newValue.hasSelectedTeam {
            reconcileLifecycle(triggerImmediateIfStale: true)
        } else if styleChanged {
            reconcileLifecycle(triggerImmediateIfStale: true)
        } else if scheduleChanged && shouldPollInBackground {
            restartPolling(immediate: false)
        } else {
            reconcileDisplayTick()
        }

        syncWidgetState(reloadTimeline: true)
        onStateChange?()
    }

    /// Drops the crest and, unless it belongs to `teamID`, the cached snapshot.
    private func discardTeamData(keepingTeamID teamID: Int?) {
        menuBarCrestImage = nil
        menuBarCrestTeamID = nil
        crestTemplateTask?.cancel()
        crestTemplateTask = nil
        if teamID == nil || snapshot?.team.id != teamID {
            snapshot = nil
            isUsingCachedData = false
            clearPersistedSnapshot()
        }
    }

    private func restartPolling(immediate: Bool) {
        stopPolling(notify: false)

        guard configuration.isEnabled,
              let teamID = configuration.selectedTeamID,
              teamID > 0,
              !isSystemAsleep
        else {
            return
        }

        pollingTask = Task { @MainActor [weak self] in
            if immediate {
                await self?.performFetch(teamID: teamID)
            }

            while !Task.isCancelled {
                let delaySeconds: TimeInterval? = {
                    guard let self,
                          self.shouldPollInBackground,
                          self.configuration.selectedTeamID == teamID
                    else {
                        self?.nextPollDate = nil
                        self?.pollingTask = nil
                        return nil
                    }

                    let now = Date()
                    let decision = FotMobPollingPolicy.nextPollDecision(
                        snapshot: self.snapshot,
                        configuration: self.configuration,
                        consecutiveFailures: self.consecutiveFailures,
                        now: now
                    )
                    let baseInterval = max(decision.interval, 15)
                    let delay: TimeInterval
                    if !immediate,
                       let fetchedAt = self.snapshot?.fetchedAt,
                       self.consecutiveFailures == 0 {
                        let elapsed = max(0, now.timeIntervalSince(fetchedAt))
                        delay = max(15, baseInterval - elapsed)
                    } else {
                        delay = baseInterval
                    }
                    self.nextPollDate = now.addingTimeInterval(delay)
                    return delay
                }()

                guard let delaySeconds else { return }

                do {
                    try await Task.sleep(for: .seconds(delaySeconds))
                } catch {
                    return
                }

                guard !Task.isCancelled,
                      let strongSelf = self,
                      strongSelf.shouldPollInBackground,
                      strongSelf.configuration.selectedTeamID == teamID
                else {
                    self?.nextPollDate = nil
                    return
                }

                await strongSelf.performFetch(teamID: teamID)
            }
        }
    }

    private func stopPolling(notify: Bool = true) {
        pollingTask?.cancel()
        pollingTask = nil
        wakeRefreshTask?.cancel()
        wakeRefreshTask = nil
        nextPollDate = nil
        if isLoading {
            isLoading = false
            if notify {
                onStateChange?()
            }
        }
    }

    private func performFetch(teamID: Int) async {
        fetchGeneration += 1
        let generation = fetchGeneration
        isLoading = true
        onStateChange?()

        defer {
            if generation == fetchGeneration {
                let wasLoading = isLoading
                isLoading = false
                if wasLoading {
                    onStateChange?()
                }
            }
        }

        do {
            let data = try await dataSource.fetchTeamData(teamID: teamID)
            try Task.checkCancellation()
            let fetchDate = Date()
            let parsed = try await Task.detached(priority: .utility) {
                try FotMobParser.parseTeamSnapshot(
                    from: data,
                    expectedTeamID: teamID,
                    now: fetchDate
                )
            }.value

            guard !Task.isCancelled,
                  generation == fetchGeneration,
                  configuration.selectedTeamID == teamID
            else {
                return
            }

            snapshot = parsed
            isUsingCachedData = false
            lastErrorMessage = nil
            consecutiveFailures = 0
            isLoading = false
            persistSnapshot(parsed)

            if configuration.selectedTeamName != parsed.team.name
                || configuration.selectedTeamShortName != parsed.team.shortName {
                suppressConfigDidSet = true
                configuration.selectedTeamName = parsed.team.name
                configuration.selectedTeamShortName = parsed.team.shortName
                suppressConfigDidSet = false
                persistConfiguration()
            }

            reconcileDisplayTick()
            syncWidgetState(reloadTimeline: true)
            onStateChange?()
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled,
                  generation == fetchGeneration,
                  configuration.selectedTeamID == teamID
            else {
                return
            }

            consecutiveFailures += 1
            lastErrorMessage = error.localizedDescription
            if snapshot != nil {
                isUsingCachedData = true
            }
            isLoading = false
            onStateChange?()
        }
    }

    private func cancelSearch() {
        searchTask?.cancel()
        searchTask = nil
        isSearching = false
    }

    // MARK: - Display Tick & Sleep/Wake

    private var hasVisiblePinnedCountdown: Bool {
        false
    }

    private var needsDisplayTick: Bool {
        guard isStarted, configuration.isEnabled, configuration.hasSelectedTeam, !isSystemAsleep else {
            return false
        }
        guard let snapshot, !snapshot.isLive, snapshot.nextMatch?.kickoff != nil else {
            return false
        }
        return isPopoverVisible || hasVisiblePinnedCountdown
    }

    private func nextDisplayTickDelaySeconds(now: Date = Date()) -> TimeInterval? {
        guard needsDisplayTick, let kickoff = snapshot?.nextMatch?.kickoff else {
            return nil
        }
        let interval = kickoff.timeIntervalSince(now)
        if isPopoverVisible {
            if interval >= 86_400 {
                let boundary = floor(interval / 3_600) * 3_600
                return max(1.0, (interval - boundary) + 0.25)
            }
            if interval >= 60 {
                let boundary = floor(interval / 60) * 60
                return max(1.0, (interval - boundary) + 0.25)
            }
            if interval > 0 {
                return max(0.5, interval + 0.25)
            }
            if interval > -60 {
                return max(0.5, (interval + 60) + 0.25)
            }
            return nil
        } else {
            if interval >= 86_400 {
                let boundary = floor(interval / 86_400) * 86_400
                return max(1.0, (interval - boundary) + 0.25)
            }
            if interval >= 3_600 {
                let boundary = floor(interval / 3_600) * 3_600
                return max(1.0, (interval - boundary) + 0.25)
            }
            if interval >= 60 {
                let boundary = floor(interval / 60) * 60
                return max(1.0, (interval - boundary) + 0.25)
            }
            if interval > 0 {
                return max(0.5, interval + 0.25)
            }
            return nil
        }
    }

    private func reconcileDisplayTick() {
        stopDisplayTick()
        guard needsDisplayTick, nextDisplayTickDelaySeconds() != nil else {
            return
        }
        displayTickTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let delaySeconds = self?.nextDisplayTickDelaySeconds() else {
                    self?.displayTickTask = nil
                    return
                }
                do {
                    try await Task.sleep(for: .seconds(delaySeconds))
                } catch {
                    return
                }
                guard !Task.isCancelled, let self else { return }
                self.displayTick &+= 1
                self.onStateChange?()
            }
        }
    }

    private func stopDisplayTick() {
        displayTickTask?.cancel()
        displayTickTask = nil
    }

    private func installWorkspaceObserversIfNeeded() {
        guard workspaceObservers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter

        let sleepObserver = center.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isSystemAsleep = true
                self.stopPolling()
                self.stopDisplayTick()
            }
        }

        let wakeObserver = center.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isSystemAsleep = false
                self.wakeRefreshTask?.cancel()
                self.wakeRefreshTask = nil
                guard self.isStarted, self.configuration.isEnabled, self.configuration.hasSelectedTeam else {
                    return
                }
                self.reconcileDisplayTick()
                guard self.shouldPollInBackground else {
                    return
                }
                // Wait 3.5s after wake so Wi-Fi can re-associate before fetching.
                self.wakeRefreshTask = Task { @MainActor [weak self] in
                    do {
                        try await Task.sleep(for: .milliseconds(3500))
                    } catch {
                        return
                    }
                    guard !Task.isCancelled,
                          let self,
                          self.shouldPollInBackground
                    else {
                        return
                    }
                    self.wakeRefreshTask = nil
                    self.restartPolling(immediate: true)
                }
            }
        }

        workspaceObservers = [sleepObserver, wakeObserver]
    }

    private func removeWorkspaceObservers() {
        guard !workspaceObservers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers {
            center.removeObserver(observer)
        }
        workspaceObservers.removeAll()
    }

    // MARK: - Menu Bar Team Crest Template

    private func reconcileMenuBarCrestIcon() {
        guard configuration.isEnabled,
              isMenuBarPinned,
              let teamID = snapshot?.team.id ?? configuration.selectedTeamID,
              teamID > 0,
              let crestURL = selectedTeamCrestURL
        else {
            if configuration.selectedTeamID == nil || !configuration.isEnabled {
                crestTemplateTask?.cancel()
                crestTemplateTask = nil
                if menuBarCrestImage != nil || menuBarCrestTeamID != nil {
                    menuBarCrestImage = nil
                    menuBarCrestTeamID = nil
                }
            }
            return
        }

        if menuBarCrestTeamID == teamID && menuBarCrestImage != nil {
            return
        }

        crestTemplateTask?.cancel()
        crestTemplateTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let rawImage = await FotMobCrestImageLoader.shared.loadImage(for: crestURL)
            guard !Task.isCancelled,
                  let rawImage,
                  let cgImage = rawImage.cgImage(forProposedRect: nil, context: nil, hints: nil)
            else { return }

            let pointSize = FotMobCrestTemplateRenderer.defaultPointSize
            let pixelDim = Int((pointSize * 2).rounded())
            let templateCG: CGImage? = await Task.detached(priority: .utility) {
                FotMobCrestTemplateRenderer.makeTemplateCGImage(
                    from: cgImage,
                    pixelDimension: pixelDim
                )
            }.value

            guard !Task.isCancelled,
                  let templateCG,
                  self.configuration.isEnabled,
                  (self.snapshot?.team.id ?? self.configuration.selectedTeamID) == teamID
            else { return }

            let rendered = NSImage(
                cgImage: templateCG,
                size: NSSize(width: pointSize, height: pointSize)
            )
            rendered.isTemplate = true
            self.menuBarCrestImage = rendered
            self.menuBarCrestTeamID = teamID
            self.crestTemplateTask = nil
            self.onStateChange?()
        }
    }

    // MARK: - Notification Centre Widget Sync

    private var bundledWidgetExtensionURL: URL? {
        guard let plugInsURL = Bundle.main.builtInPlugInsURL else { return nil }
        let candidate = plugInsURL.appendingPathComponent("DieuthynoFotMobWidget.appex", isDirectory: true)
        return FileManager.default.fileExists(atPath: candidate.path) ? candidate : nil
    }

    private func registerWidgetExtensionIfBundled() {
        guard let extensionURL = bundledWidgetExtensionURL else { return }
        let appBundlePath = Bundle.main.bundlePath
        let extensionPath = extensionURL.path
        widgetRegistrationTask?.cancel()
        widgetRegistrationTask = Task.detached(priority: .utility) {
            Self.runRegistrationHelper(
                executablePath: "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister",
                arguments: ["-f", appBundlePath]
            )
            Self.runRegistrationHelper(
                executablePath: "/usr/bin/pluginkit",
                arguments: ["-a", extensionPath]
            )
            Self.runRegistrationHelper(
                executablePath: "/usr/bin/pluginkit",
                arguments: ["-e", "use", "-i", FotMobWidgetConstants.widgetBundleIdentifier]
            )
            if !Task.isCancelled {
                WidgetCenter.shared.reloadTimelines(ofKind: FotMobWidgetConstants.widgetKind)
            }
        }
    }

    private nonisolated static func runRegistrationHelper(executablePath: String, arguments: [String]) {
        guard FileManager.default.isExecutableFile(atPath: executablePath) else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments
        // Null devices: unread pipes could fill up and block the helper or leak descriptors.
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            return
        }
    }

    private func syncWidgetState(reloadTimeline: Bool) {
        let state = FotMobWidgetState(
            configuration: configuration,
            snapshot: snapshot,
            updatedAt: Date()
        )
        try? widgetStore.saveState(state)
        precacheWidgetCrests(for: state)
        if reloadTimeline {
            WidgetCenter.shared.reloadTimelines(ofKind: FotMobWidgetConstants.widgetKind)
        }
    }

    private func precacheWidgetCrests(for state: FotMobWidgetState) {
        let missingTeamIDs = state.referencedTeamIDs.filter {
            widgetStore.loadCrestData(forTeamID: $0) == nil
        }
        guard !missingTeamIDs.isEmpty else { return }

        let store = widgetStore
        widgetCrestSyncTask?.cancel()
        widgetCrestSyncTask = Task.detached(priority: .utility) {
            var cachedAny = false
            for teamID in missingTeamIDs {
                if Task.isCancelled { return }
                guard let url = FotMobTeam.crestURL(forTeamID: teamID) else { continue }
                var request = URLRequest(
                    url: url,
                    cachePolicy: .returnCacheDataElseLoad,
                    timeoutInterval: 10
                )
                request.httpMethod = "GET"
                guard let (data, response) = try? await URLSession.shared.data(for: request) else {
                    continue
                }
                if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    continue
                }
                guard !data.isEmpty else { continue }
                if (try? store.saveCrestData(data, forTeamID: teamID)) != nil {
                    cachedAny = true
                }
            }
            if cachedAny && !Task.isCancelled {
                WidgetCenter.shared.reloadTimelines(ofKind: FotMobWidgetConstants.widgetKind)
            }
        }
    }

    // MARK: - Persistence

    private func persistConfiguration() {
        configurationStore.save(configuration)
    }

    private func persistSnapshot(_ snapshot: FotMobTeamSnapshot) {
        snapshotStore.save(snapshot)
    }

    private func clearPersistedSnapshot() {
        snapshotStore.remove()
    }
}
