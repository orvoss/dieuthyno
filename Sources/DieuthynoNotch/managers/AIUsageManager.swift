//
//  AIUsageManager.swift
//  boringNotch
//

import AppKit
import Combine
import Defaults
import Foundation
import SwiftUI

// MARK: - Manager

@MainActor
final class AIUsageManager: ObservableObject {
    static let shared = AIUsageManager()

    /// Alert threshold (percent used) applied to accounts without an explicit one. 0 turns alerts off.
    nonisolated static let defaultAlertThreshold: Double = 80

    /// All accounts (including hidden ones), in the user's custom order.
    @Published var providers: [AIProviderUsage] = []
    @Published var isLoading: Bool = false
    @Published var lastUpdated: Date?
    @Published var detectedCLIPath: String?
    @Published var errorMessage: String?
    @Published var cliProxyStatus: String?
    @Published var cliProxyError: String?
    /// True while the shown data is last-known-good because a refresh failed (fully or partially).
    @Published var isStale: Bool = false
    /// Expanded view: also list accounts the user has hidden.
    @Published var showHidden: Bool = false
    @Published var isCodexBarAppInstalled: Bool = false

    /// Lightweight snapshot for the closed notch (see `AIUsageClosedNotchState`).
    let closedNotchState = AIUsageClosedNotchState()

    private var refreshTimerTask: Task<Void, Never>?
    var fetchTask: Task<Void, Never>?
    private var defaultsCancellables = Set<AnyCancellable>()
    private var isSystemAsleep = false
    private var isScreenLocked = false

    // Last good per-source results, re-shown (marked stale) when that source fails.
    var lastProxyItems: [AIProviderUsage] = []
    var lastCodexItems: [AIProviderUsage] = []

    nonisolated static let pathCache = CodexBarPathCache()

    /// Alias of `errorMessage`: the most recent refresh error (nil when the last refresh was clean).
    var lastError: String? { errorMessage }

    var isCLIProxyConfigured: Bool {
        Defaults[.enableCLIProxy]
            && !Defaults[.cliProxyBaseURL].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !CLIProxyKeyStore.load().isEmpty
    }

    var isLocalCodexBarActive: Bool {
        Defaults[.enableLocalCodexBar] && detectedCLIPath != nil
    }

    var hasAnyConfiguredSource: Bool {
        isCLIProxyConfigured || isLocalCodexBarActive
    }

    // MARK: Visibility, Order, Thresholds

    var hiddenProviderIDs: Set<String> {
        Set(Defaults[.aiUsageHiddenProviderIDs])
    }

    var hiddenProviderCount: Int {
        let hidden = hiddenProviderIDs
        return providers.filter { hidden.contains($0.id) }.count
    }

    /// Accounts that are not hidden.
    var visibleProviders: [AIProviderUsage] {
        let hidden = hiddenProviderIDs
        return providers.filter { !hidden.contains($0.id) }
    }

    /// What the expanded tab lists: visible accounts, or everything when `showHidden` is on.
    var displayedProviders: [AIProviderUsage] {
        showHidden ? providers : visibleProviders
    }

    /// Visible accounts with a usable quota window and no error.
    var validProviders: [AIProviderUsage] {
        visibleProviders.filter { $0.criticalWindow != nil && $0.errorMessage == nil }
    }

    func isHidden(id: String) -> Bool {
        hiddenProviderIDs.contains(id)
    }

    func setHidden(_ hidden: Bool, id: String) {
        var ids = Defaults[.aiUsageHiddenProviderIDs]
        if hidden {
            if !ids.contains(id) { ids.append(id) }
        } else {
            ids.removeAll { $0 == id }
        }
        Defaults[.aiUsageHiddenProviderIDs] = ids
        if hiddenProviderCount == 0 { showHidden = false }
        objectWillChange.send()
        updateClosedNotchState()
    }

    func toggleHidden(id: String) {
        setHidden(!isHidden(id: id), id: id)
    }

    func isPinned(id: String) -> Bool {
        let pinned = Defaults[.aiUsagePinnedProvider].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return !pinned.isEmpty && pinned == id.lowercased()
    }

    /// Pins/unpins an account as the closed-notch highlighted provider.
    func togglePinned(id: String) {
        Defaults[.aiUsagePinnedProvider] = isPinned(id: id) ? "" : id
        objectWillChange.send()
        updateClosedNotchState()
    }

    func canMoveProvider(id: String, by offset: Int) -> Bool {
        let ids = displayedProviders.map(\.id)
        guard let idx = ids.firstIndex(of: id) else { return false }
        let target = idx + offset
        return target >= 0 && target < ids.count
    }

    /// Moves an account `offset` positions (negative = up) within the currently displayed list.
    func moveProvider(id: String, by offset: Int) {
        let displayed = displayedProviders.map(\.id)
        guard offset != 0, let idx = displayed.firstIndex(of: id) else { return }
        let target = idx + offset
        guard target >= 0, target < displayed.count else { return }

        var all = providers.map(\.id)
        let targetID = displayed[target]
        all.removeAll { $0 == id }
        guard let targetIdx = all.firstIndex(of: targetID) else { return }
        all.insert(id, at: offset < 0 ? targetIdx : targetIdx + 1)
        commitOrder(all)
    }

    /// `List.onMove` style reorder over the displayed accounts.
    func moveProviders(fromOffsets source: IndexSet, toOffset destination: Int) {
        var displayed = displayedProviders.map(\.id)
        displayed.move(fromOffsets: source, toOffset: destination)
        let displayedSet = Set(displayed)
        // Keep hidden accounts where they were relative to the rest.
        var all = providers.map(\.id)
        var iterator = displayed.makeIterator()
        for i in all.indices where displayedSet.contains(all[i]) {
            if let next = iterator.next() { all[i] = next }
        }
        commitOrder(all)
    }

    func resetProviderOrder() {
        Defaults[.aiUsageProviderOrder] = []
        reapplyOrder()
    }

    private func commitOrder(_ ids: [String]) {
        Defaults[.aiUsageProviderOrder] = ids
        reapplyOrder()
    }

    private func reapplyOrder() {
        let ordered = Self.applyOrder(to: providers, order: Defaults[.aiUsageProviderOrder])
        if ordered != providers { providers = ordered }
        updateClosedNotchState()
    }

    func alertThreshold(for id: String) -> Double {
        Self.alertThreshold(for: id, in: Defaults[.aiUsageAlertThresholds])
    }

    /// Sets the alert threshold (percent used). `0` (or less) turns alerts off for the account.
    func setAlertThreshold(_ value: Double, for id: String) {
        var thresholds = Defaults[.aiUsageAlertThresholds]
        thresholds[id] = min(max(value, 0), 100)
        Defaults[.aiUsageAlertThresholds] = thresholds
        objectWillChange.send()
        updateClosedNotchState()
    }

    /// Removes an explicit threshold so the account falls back to the default (80%).
    func resetAlertThreshold(for id: String) {
        var thresholds = Defaults[.aiUsageAlertThresholds]
        thresholds[id] = nil
        Defaults[.aiUsageAlertThresholds] = thresholds
        objectWillChange.send()
        updateClosedNotchState()
    }

    func isAlertExceeded(_ provider: AIProviderUsage) -> Bool {
        Self.isAlertExceeded(provider, thresholds: Defaults[.aiUsageAlertThresholds])
    }

    nonisolated static func alertThreshold(for id: String, in thresholds: [String: Double]) -> Double {
        thresholds[id] ?? defaultAlertThreshold
    }

    nonisolated static func isAlertExceeded(_ provider: AIProviderUsage, thresholds: [String: Double]) -> Bool {
        let threshold = alertThreshold(for: provider.id, in: thresholds)
        guard threshold > 0, provider.errorMessage == nil else { return false }
        return provider.maxUsedPercent >= threshold
    }

    // MARK: Closed Notch Selection

    var highlightedProvider: AIProviderUsage? {
        Self.highlightedProvider(valid: validProviders, pinned: Defaults[.aiUsagePinnedProvider])
    }

    var closedNotchProvider: AIProviderUsage? {
        Self.closedNotchProvider(
            valid: validProviders,
            pinned: Defaults[.aiUsagePinnedProvider],
            minPercent: Defaults[.aiUsageClosedNotchMinPercent]
        )
    }

    var closedNotchProviders: [AIProviderUsage] {
        Self.closedNotchBarProviders(
            valid: validProviders,
            pinned: Defaults[.aiUsagePinnedProvider],
            minPercent: Defaults[.aiUsageClosedNotchMinPercent]
        )
    }

    /// Up to two distinct provider kinds for the closed-notch wings (e.g. Claude on left, Antigravity on right).
    var closedNotchWingProviders: [AIProviderUsage] {
        Self.closedNotchWingProviders(
            valid: validProviders,
            pinned: Defaults[.aiUsagePinnedProvider],
            minPercent: Defaults[.aiUsageClosedNotchMinPercent]
        )
    }

    private nonisolated static func normalizedPin(_ pinned: String) -> String {
        pinned.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    nonisolated static func highlightedProvider(valid: [AIProviderUsage], pinned rawPinned: String) -> AIProviderUsage? {
        let pinned = normalizedPin(rawPinned)
        if !pinned.isEmpty,
           let match = valid.first(where: { $0.id.lowercased() == pinned || $0.kind.canonicalID == pinned }) {
            return match
        }
        return valid.max(by: { $0.criticalUsedPercent < $1.criticalUsedPercent })
    }

    nonisolated static func closedNotchProvider(
        valid: [AIProviderUsage],
        pinned: String,
        minPercent: Double
    ) -> AIProviderUsage? {
        guard let provider = highlightedProvider(valid: valid, pinned: pinned) else { return nil }
        if provider.criticalUsedPercent >= minPercent {
            return provider
        }
        return valid
            .filter { $0.criticalUsedPercent >= minPercent }
            .max(by: { $0.criticalUsedPercent < $1.criticalUsedPercent })
    }

    /// Accounts the closed-notch bar shows before collapsing the rest into "+N".
    nonisolated static let closedNotchBarLimit = 4

    /// All valid accounts for the closed-notch bar, or none if nothing passes the min-percent gate.
    /// A pinned account that would overflow takes the last visible place.
    nonisolated static func closedNotchBarProviders(
        valid: [AIProviderUsage],
        pinned rawPinned: String,
        minPercent: Double
    ) -> [AIProviderUsage] {
        guard closedNotchProvider(valid: valid, pinned: rawPinned, minPercent: minPercent) != nil else { return [] }
        let pinned = normalizedPin(rawPinned)
        var ordered = valid
        if let index = ordered.firstIndex(where: { $0.id.lowercased() == pinned || $0.kind.canonicalID == pinned }),
           index >= closedNotchBarLimit {
            let provider = ordered.remove(at: index)
            ordered.insert(provider, at: closedNotchBarLimit - 1)
        }
        return ordered
    }

    nonisolated static func closedNotchWingProviders(
        valid: [AIProviderUsage],
        pinned rawPinned: String,
        minPercent: Double
    ) -> [AIProviderUsage] {
        guard !valid.isEmpty else { return [] }
        guard valid.contains(where: { $0.criticalUsedPercent >= minPercent }) else { return [] }

        let pinned = normalizedPin(rawPinned)

        // Pick one representative per provider kind: prefer the specifically pinned account if it matches,
        // otherwise the highest-usage account of that kind.
        var byKind: [AIProviderKind: AIProviderUsage] = [:]
        for item in valid {
            let isPinnedMatch = !pinned.isEmpty
                && (item.id.lowercased() == pinned || item.kind.canonicalID == pinned)
            if let existing = byKind[item.kind] {
                let existingPinned = !pinned.isEmpty
                    && (existing.id.lowercased() == pinned || existing.kind.canonicalID == pinned)
                if isPinnedMatch && !existingPinned {
                    byKind[item.kind] = item
                } else if isPinnedMatch == existingPinned && item.criticalUsedPercent > existing.criticalUsedPercent {
                    byKind[item.kind] = item
                }
            } else {
                byKind[item.kind] = item
            }
        }

        let candidates = Array(byKind.values)
        guard candidates.count > 2 else {
            return candidates.sorted { $0.kind.sortOrder < $1.kind.sortOrder }
        }

        // If 3+ distinct provider kinds exist, keep pinned (if any) + highest usage, then order by kind.sortOrder
        // so left/right sides stay visually consistent.
        var chosen: [AIProviderUsage] = []
        if !pinned.isEmpty,
           let pinnedRep = candidates.first(where: { $0.id.lowercased() == pinned || $0.kind.canonicalID == pinned }) {
            chosen.append(pinnedRep)
        }
        let remaining = candidates
            .filter { cand in !chosen.contains(where: { $0.kind == cand.kind }) }
            .sorted { lhs, rhs in
                if lhs.criticalUsedPercent != rhs.criticalUsedPercent {
                    return lhs.criticalUsedPercent > rhs.criticalUsedPercent
                }
                return lhs.kind.sortOrder < rhs.kind.sortOrder
            }
        chosen.append(contentsOf: remaining.prefix(max(0, 2 - chosen.count)))
        return chosen.sorted { $0.kind.sortOrder < $1.kind.sortOrder }
    }

    nonisolated static func detectCodexBarAppInstalled() -> Bool {
        FileManager.default.fileExists(atPath: "/Applications/CodexBar.app")
            || FileManager.default.fileExists(atPath: NSString(string: "~/Applications/CodexBar.app").expandingTildeInPath)
    }

    // MARK: Init & Observation

    /// Subscribes to a Defaults/notification publisher; the action always runs on the main actor.
    private func bind<P: Publisher>(
        _ publisher: P,
        debounceMilliseconds: Int? = nil,
        _ action: @escaping @MainActor (AIUsageManager) -> Void
    ) where P.Failure == Never {
        let voided = publisher.map { _ in () }.eraseToAnyPublisher()
        let timed: AnyPublisher<Void, Never>
        if let ms = debounceMilliseconds {
            timed = voided
                .debounce(for: .milliseconds(ms), scheduler: DispatchQueue.main)
                .eraseToAnyPublisher()
        } else {
            timed = voided
        }
        timed
            .sink { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    action(self)
                }
            }
            .store(in: &defaultsCancellables)
    }

    private init() {
        // Move a legacy plaintext key out of UserDefaults before any UI reads it.
        CLIProxyKeyStore.migrateFromDefaultsIfNeeded()

        // NOTE: every `Defaults.publisher` replays its current value on subscribe, so each one below
        // uses `.dropFirst()`; startup does a single explicit refresh at the end of `init`.
        bind(Defaults.publisher(.enableAIUsage).dropFirst()) { manager in
            if Defaults[.enableAIUsage] {
                manager.startAutoRefresh()
                manager.refresh()
            } else {
                manager.stopAutoRefresh()
                manager.fetchTask?.cancel()
                manager.isLoading = false
                if BoringViewCoordinator.shared.currentView == .aiUsage {
                    BoringViewCoordinator.shared.currentView = .home
                }
            }
        }

        bind(Defaults.publisher(.aiUsageRefreshInterval).dropFirst()) { manager in
            if Defaults[.enableAIUsage] {
                manager.startAutoRefresh()
            }
        }

        bind(Defaults.publisher(.aiUsageCustomCLIPath).dropFirst(), debounceMilliseconds: 600) { manager in
            if Defaults[.enableAIUsage] {
                manager.refresh()
            } else {
                Task { await manager.updateDetectedSources() }
            }
        }

        bind(Defaults.publisher(.enableLocalCodexBar).dropFirst()) { manager in
            manager.objectWillChange.send()
            if Defaults[.enableAIUsage] { manager.refresh() }
        }

        bind(Defaults.publisher(.aiUsageAntigravityAllModels).dropFirst()) { manager in
            CLIProxyUsageService.invalidateCaches()
            if Defaults[.enableAIUsage] { manager.refresh() }
        }

        bind(Defaults.publisher(.showAIUsageOnClosedNotch).dropFirst()) { manager in
            if manager.isClosedNotchDisplayActive {
                manager.refreshIfStale()
            }
        }

        bind(Defaults.publisher(.closedNotchDefaultView).dropFirst()) { manager in
            if manager.isClosedNotchDisplayActive {
                manager.refreshIfStale()
            }
        }

        bind(Defaults.publisher(.aiUsagePinnedProvider).dropFirst()) { manager in
            manager.objectWillChange.send()
            manager.updateClosedNotchState()
        }

        bind(Defaults.publisher(.aiUsageClosedNotchMinPercent).dropFirst()) { manager in
            manager.objectWillChange.send()
            manager.updateClosedNotchState()
        }

        bind(Defaults.publisher(.aiUsageClosedNotchStyle).dropFirst()) { manager in
            manager.objectWillChange.send()
        }

        bind(Defaults.publisher(.aiUsageHiddenProviderIDs).dropFirst()) { manager in
            manager.objectWillChange.send()
            manager.updateClosedNotchState()
        }

        bind(Defaults.publisher(.aiUsageProviderOrder).dropFirst()) { manager in
            manager.reapplyOrder()
        }

        bind(Defaults.publisher(.aiUsageAlertThresholds).dropFirst()) { manager in
            manager.objectWillChange.send()
            manager.updateClosedNotchState()
        }

        bind(Defaults.publisher(.enableCLIProxy).dropFirst()) { manager in
            if Defaults[.enableAIUsage] { manager.refresh() }
        }

        bind(Defaults.publisher(.cliProxyBaseURL).dropFirst(), debounceMilliseconds: 600) { manager in
            if Defaults[.enableAIUsage] { manager.refresh() }
        }

        // Legacy path: an older Settings field still writes the key to UserDefaults. Move it into the
        // 0600 file (which also clears the default) and refresh. Empty values (the clear) are ignored.
        bind(
            Defaults.publisher(.cliProxyManagementKey).dropFirst().filter { !$0.newValue.isEmpty },
            debounceMilliseconds: 600
        ) { manager in
            CLIProxyKeyStore.migrateFromDefaultsIfNeeded()
            manager.objectWillChange.send()
            if Defaults[.enableAIUsage] { manager.refresh() }
        }

        // Refresh when the AI Usage tab opens.
        bind(BoringViewCoordinator.shared.$currentView.removeDuplicates().filter { $0 == .aiUsage }) { manager in
            manager.refreshIfStale(tabOpening: true)
        }

        // Pause polling while asleep / locked; resume + refresh-if-stale afterwards.
        bind(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { manager in
            manager.isSystemAsleep = true
            manager.pauseInFlightWork()
        }

        bind(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { manager in
            manager.isSystemAsleep = false
            guard Defaults[.enableAIUsage] else { return }
            Task { @MainActor in
                // Give the network a moment to come back.
                try? await Task.sleep(for: .seconds(2))
                manager.refreshIfStale()
            }
        }

        bind(DistributedNotificationCenter.default().publisher(for: Notification.Name("com.apple.screenIsLocked"))) { manager in
            manager.isScreenLocked = true
            manager.pauseInFlightWork()
        }

        bind(DistributedNotificationCenter.default().publisher(for: Notification.Name("com.apple.screenIsUnlocked"))) { manager in
            manager.isScreenLocked = false
            manager.refreshIfStale()
        }

        if Defaults[.enableAIUsage] {
            startAutoRefresh()
            refresh()
        } else {
            Task { await updateDetectedSources() }
        }
    }

    // MARK: Polling

    private var isClosedNotchDisplayActive: Bool {
        switch Defaults[.closedNotchDefaultView] {
        case .automatic:
            return Defaults[.showAIUsageOnClosedNotch]
        case .aiUsage:
            return true
        case .music, .omnia, .face, .cat, .none:
            return false
        }
    }

    /// Background polling only runs while enabled, awake, unlocked, and something can actually show
    /// the data (closed-notch readout active, or the AI Usage tab open).
    private var isPollingAllowed: Bool {
        Defaults[.enableAIUsage]
            && !isSystemAsleep
            && !isScreenLocked
            && (isClosedNotchDisplayActive || BoringViewCoordinator.shared.currentView == .aiUsage)
    }

    private func pauseInFlightWork() {
        fetchTask?.cancel()
        fetchTask = nil
        isLoading = false
    }

    func startAutoRefresh() {
        refreshTimerTask?.cancel()
        let interval = max(30, Defaults[.aiUsageRefreshInterval])
        refreshTimerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(interval))
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    self?.backgroundTick()
                }
            }
        }
    }

    func stopAutoRefresh() {
        refreshTimerTask?.cancel()
        refreshTimerTask = nil
    }

    private func backgroundTick() {
        guard isPollingAllowed else { return }
        refresh()
    }

    /// Refreshes only if data is older than half the refresh interval (min 30s) and polling is allowed.
    /// Used on tab open, wake, unlock and when the closed-notch readout is switched on.
    func refreshIfStale(tabOpening: Bool = false) {
        guard Defaults[.enableAIUsage], !isSystemAsleep, !isScreenLocked, !isLoading else { return }
        guard tabOpening || isPollingAllowed else { return }
        if let lastUpdated {
            let staleAfter = max(30, Defaults[.aiUsageRefreshInterval] / 2)
            guard Date().timeIntervalSince(lastUpdated) >= staleAfter else { return }
        }
        refresh()
    }

    /// Call after the management key was saved/cleared through `CLIProxyKeyStore`.
    func cliProxyCredentialsChanged() {
        objectWillChange.send()
        if Defaults[.enableAIUsage] { refresh() }
    }
}
