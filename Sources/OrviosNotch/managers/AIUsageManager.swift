//
//  AIUsageManager.swift
//  boringNotch
//

import AppKit
import Combine
import Defaults
import Foundation
import SwiftUI

// MARK: - Closed-Notch Snapshot

/// Minimal snapshot for the closed-notch readout. `ContentView` can observe this instead of the
/// whole `AIUsageManager`, so tab-only changes (loading spinners, CLIProxy status text, …) never
/// invalidate the notch view. Values are only re-published when they actually change.
@MainActor
final class AIUsageClosedNotchState: ObservableObject {
    /// Non-hidden accounts that have a usable quota window (what the closed notch may display).
    @Published private(set) var visibleProviders: [AIProviderUsage] = []
    /// True when the closed notch has something to show (respects pinned provider + min-percent setting).
    @Published private(set) var hasClosedNotchContent: Bool = false
    @Published private(set) var isStale: Bool = false
    @Published private(set) var hasError: Bool = false
    /// True when any visible account is at/above its alert threshold.
    @Published private(set) var alertExceeded: Bool = false

    fileprivate func apply(
        visibleProviders: [AIProviderUsage],
        hasClosedNotchContent: Bool,
        isStale: Bool,
        hasError: Bool,
        alertExceeded: Bool
    ) {
        if self.visibleProviders != visibleProviders { self.visibleProviders = visibleProviders }
        if self.hasClosedNotchContent != hasClosedNotchContent { self.hasClosedNotchContent = hasClosedNotchContent }
        if self.isStale != isStale { self.isStale = isStale }
        if self.hasError != hasError { self.hasError = hasError }
        if self.alertExceeded != alertExceeded { self.alertExceeded = alertExceeded }
    }
}

// MARK: - codexbar Path Cache

/// Caches the resolved `codexbar` path so refreshes don't re-scan the filesystem. Keyed by the
/// custom path setting (changing it invalidates the cache); negative results expire quickly so a
/// fresh install is picked up.
private final class CodexBarPathCache: @unchecked Sendable {
    private let lock = NSLock()
    private var cachedCustomPath: String?
    private var cachedResult: String?
    private var expires = Date.distantPast

    func resolve(customPath: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        if cachedCustomPath == customPath, expires > Date() {
            if let path = cachedResult {
                if FileManager.default.isExecutableFile(atPath: path) { return path }
            } else {
                return nil
            }
        }
        let resolved = AIUsageManager.resolveCLIPath(customPath: customPath)
        cachedCustomPath = customPath
        cachedResult = resolved
        expires = Date().addingTimeInterval(resolved == nil ? 30 : 300)
        return resolved
    }
}

// MARK: - codexbar Process Runner

/// Runs `codexbar` with: task-cancellation support, SIGTERM→SIGKILL escalation, a timeout, and
/// stdout/stderr drained via readability handlers. If a grandchild keeps a pipe open after the
/// child exits we stop waiting after a short grace period instead of hanging forever.
private final class CodexBarProcessRunner: @unchecked Sendable {
    struct Output {
        var stdout = Data()
        var stderr = Data()
        var status: Int32 = 0
        var uncaughtSignal = false
        var timedOut = false
        var cancelled = false
    }

    enum Outcome {
        case launchFailed(String)
        case finished(Output)
    }

    private static let maxCaptureBytes = 8 * 1024 * 1024
    private static let killGrace: TimeInterval = 1.5
    private static let drainGrace: TimeInterval = 0.5

    private let executablePath: String
    private let arguments: [String]
    private let environment: [String: String]
    private let timeout: TimeInterval

    private let process = Process()
    private let stdoutPipe = Pipe()
    private let stderrPipe = Pipe()
    private let queue = DispatchQueue(label: "com.orvoss.orvios.codexbar.runner", qos: .utility)

    private let lock = NSLock()
    private var continuation: CheckedContinuation<Outcome, Never>?
    private var stdoutData = Data()
    private var stderrData = Data()
    private var stdoutClosed = false
    private var stderrClosed = false
    private var processExited = false
    private var exitStatus: Int32 = 0
    private var exitedBySignal = false
    private var launched = false
    private var cancelRequested = false
    private var timedOut = false
    private var completed = false

    init(executablePath: String, arguments: [String], environment: [String: String], timeout: TimeInterval) {
        self.executablePath = executablePath
        self.arguments = arguments
        self.environment = environment
        self.timeout = timeout
    }

    func run() async -> Outcome {
        await withCheckedContinuation { (cont: CheckedContinuation<Outcome, Never>) in
            lock.lock()
            if cancelRequested {
                completed = true
                lock.unlock()
                var output = Output()
                output.cancelled = true
                cont.resume(returning: .finished(output))
                return
            }
            continuation = cont
            lock.unlock()
            launch()
        }
    }

    /// Safe to call from any thread, before, during or after `run()`.
    func cancel() {
        lock.lock()
        cancelRequested = true
        let shouldTerminate = launched && !completed
        lock.unlock()
        if shouldTerminate {
            terminateEscalating()
        }
    }

    // MARK: Private

    private func launch() {
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        stdoutPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            self?.handleReadable(handle, isStdout: true)
        }
        stderrPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            self?.handleReadable(handle, isStdout: false)
        }
        process.terminationHandler = { [weak self] proc in
            self?.handleTermination(proc)
        }

        do {
            try process.run()
        } catch {
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            process.terminationHandler = nil
            lock.lock()
            completed = true
            let cont = continuation
            continuation = nil
            lock.unlock()
            cont?.resume(returning: .launchFailed(error.localizedDescription))
            return
        }

        // Drop our copies of the write ends so EOF is delivered once the child (and any
        // grandchildren) close theirs.
        try? stdoutPipe.fileHandleForWriting.close()
        try? stderrPipe.fileHandleForWriting.close()

        lock.lock()
        launched = true
        let cancelNow = cancelRequested
        lock.unlock()

        queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
            self?.handleTimeout()
        }
        if cancelNow {
            terminateEscalating()
        }
    }

    private func handleReadable(_ handle: FileHandle, isStdout: Bool) {
        let data = handle.availableData
        if data.isEmpty {
            handle.readabilityHandler = nil
            lock.lock()
            if isStdout { stdoutClosed = true } else { stderrClosed = true }
            lock.unlock()
            tryComplete(force: false)
            return
        }
        lock.lock()
        if isStdout {
            if stdoutData.count < Self.maxCaptureBytes { stdoutData.append(data) }
        } else {
            if stderrData.count < Self.maxCaptureBytes { stderrData.append(data) }
        }
        lock.unlock()
    }

    private func handleTermination(_ proc: Process) {
        lock.lock()
        processExited = true
        exitStatus = proc.terminationStatus
        exitedBySignal = proc.terminationReason == .uncaughtSignal
        lock.unlock()

        // Normally EOF on both pipes arrives right away. If a grandchild inherited them it never
        // will, so stop waiting after a short grace period.
        queue.asyncAfter(deadline: .now() + Self.drainGrace) { [weak self] in
            self?.tryComplete(force: true)
        }
        tryComplete(force: false)
    }

    private func handleTimeout() {
        lock.lock()
        let alreadyDone = completed
        if !alreadyDone { timedOut = true }
        lock.unlock()
        guard !alreadyDone else { return }
        terminateEscalating()
    }

    /// SIGTERM now, SIGKILL after a grace period if it is still alive.
    private func terminateEscalating() {
        guard process.isRunning else { return }
        let pid = process.processIdentifier
        process.terminate()
        queue.asyncAfter(deadline: .now() + Self.killGrace) { [weak self] in
            guard let self, self.process.isRunning else { return }
            kill(pid, SIGKILL)
        }
    }

    private func tryComplete(force: Bool) {
        lock.lock()
        guard !completed, processExited, force || (stdoutClosed && stderrClosed) else {
            lock.unlock()
            return
        }
        completed = true
        var output = Output()
        output.stdout = stdoutData
        output.stderr = stderrData
        output.status = exitStatus
        output.uncaughtSignal = exitedBySignal
        output.timedOut = timedOut
        output.cancelled = cancelRequested
        let cont = continuation
        continuation = nil
        lock.unlock()

        // Detach handlers; the Pipe (and its read handles) are released with the runner.
        stdoutPipe.fileHandleForReading.readabilityHandler = nil
        stderrPipe.fileHandleForReading.readabilityHandler = nil
        process.terminationHandler = nil
        cont?.resume(returning: .finished(output))
    }
}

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
    @Published private(set) var isStale: Bool = false
    /// Expanded view: also list accounts the user has hidden.
    @Published var showHidden: Bool = false
    @Published var isCodexBarAppInstalled: Bool = false

    /// Lightweight snapshot for the closed notch (see `AIUsageClosedNotchState`).
    let closedNotchState = AIUsageClosedNotchState()

    private var refreshTimerTask: Task<Void, Never>?
    private var fetchTask: Task<Void, Never>?
    private var defaultsCancellables = Set<AnyCancellable>()
    private var isSystemAsleep = false
    private var isScreenLocked = false

    // Last good per-source results, re-shown (marked stale) when that source fails.
    private var lastProxyItems: [AIProviderUsage] = []
    private var lastCodexItems: [AIProviderUsage] = []

    private nonisolated static let pathCache = CodexBarPathCache()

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

    /// All valid accounts for the closed-notch bar, or none if nothing passes the min-percent gate.
    nonisolated static func closedNotchBarProviders(
        valid: [AIProviderUsage],
        pinned: String,
        minPercent: Double
    ) -> [AIProviderUsage] {
        closedNotchProvider(valid: valid, pinned: pinned, minPercent: minPercent) != nil ? valid : []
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

    private nonisolated static func detectCodexBarAppInstalled() -> Bool {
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

    // MARK: Refresh

    private func updateDetectedSources() async {
        let sources = await Self.detectSources(customPath: Defaults[.aiUsageCustomCLIPath])
        guard !Task.isCancelled else { return }
        if detectedCLIPath != sources.path { detectedCLIPath = sources.path }
        if isCodexBarAppInstalled != sources.appInstalled { isCodexBarAppInstalled = sources.appInstalled }
    }

    private nonisolated static func detectSources(customPath: String) async -> (path: String?, appInstalled: Bool) {
        await Task.detached(priority: .utility) { () -> (path: String?, appInstalled: Bool) in
            (AIUsageManager.pathCache.resolve(customPath: customPath), AIUsageManager.detectCodexBarAppInstalled())
        }.value
    }

    func refresh() {
        let customPath = Defaults[.aiUsageCustomCLIPath]
        let localCodexBarEnabled = Defaults[.enableLocalCodexBar]

        let cliProxyEnabled = Defaults[.enableCLIProxy]
        let cliProxyURL = Defaults[.cliProxyBaseURL].trimmingCharacters(in: .whitespacesAndNewlines)
        let cliProxyKey = CLIProxyKeyStore.load()
        let shouldFetchCLIProxy = cliProxyEnabled && !cliProxyURL.isEmpty && !cliProxyKey.isEmpty

        if !shouldFetchCLIProxy {
            cliProxyStatus = cliProxyEnabled ? "Not configured" : "Disabled"
            cliProxyError = nil
            lastProxyItems = []
        }

        isLoading = true

        fetchTask?.cancel()
        fetchTask = Task { [weak self] in
            // Filesystem scanning happens off the main actor (and is cached).
            let sources = await Self.detectSources(customPath: customPath)
            guard let self, !Task.isCancelled else { return }

            if self.detectedCLIPath != sources.path { self.detectedCLIPath = sources.path }
            if self.isCodexBarAppInstalled != sources.appInstalled { self.isCodexBarAppInstalled = sources.appInstalled }

            let codexBarPath = localCodexBarEnabled ? sources.path : nil
            if codexBarPath == nil { self.lastCodexItems = [] }

            guard shouldFetchCLIProxy || codexBarPath != nil else {
                self.providers = []
                self.isStale = false
                self.errorMessage = localCodexBarEnabled
                    ? "Configure CLIProxy or install codexbar"
                    : "Configure CLIProxy or enable local codexbar"
                self.isLoading = false
                self.updateClosedNotchState()
                return
            }

            self.errorMessage = nil

            async let cliProxyResult = Self.fetchCLIProxyIfNeeded(
                enabled: shouldFetchCLIProxy,
                baseURL: cliProxyURL,
                key: cliProxyKey
            )
            async let codexBarResult = Self.fetchCodexBarIfNeeded(at: codexBarPath)

            let (proxyRes, codexRes) = await (cliProxyResult, codexBarResult)
            guard !Task.isCancelled else { return }

            self.isLoading = false

            var proxyItems: [AIProviderUsage] = []
            var codexItems: [AIProviderUsage] = []
            var errors: [String] = []
            var anySuccess = false
            var anyStale = false

            if let proxyRes {
                switch proxyRes {
                case .success(let items):
                    let kept = Self.preservingLastGood(new: items, previous: self.lastProxyItems)
                    proxyItems = kept.items
                    anyStale = anyStale || kept.usedStale
                    anySuccess = true
                    self.lastProxyItems = kept.items
                    self.cliProxyError = nil
                    self.cliProxyStatus = items.isEmpty
                        ? "Connected · 0 active accounts"
                        : "Connected · \(items.count) account\(items.count == 1 ? "" : "s")"
                case .failure(let error):
                    let msg = error.localizedDescription
                    self.cliProxyError = msg
                    self.cliProxyStatus = msg
                    errors.append("CLIProxy: \(msg)")
                    // Keep showing the last good CLIProxy accounts rather than wiping them.
                    if !self.lastProxyItems.isEmpty {
                        proxyItems = self.lastProxyItems.map { $0.markingStale() }
                        anyStale = true
                    }
                }
            }

            if let codexRes {
                switch codexRes {
                case .success(let items):
                    let kept = Self.preservingLastGood(new: items, previous: self.lastCodexItems)
                    codexItems = kept.items
                    anyStale = anyStale || kept.usedStale
                    anySuccess = true
                    self.lastCodexItems = kept.items
                case .failure(let error):
                    if case .cancelled = error { return }
                    errors.append(error.localizedDescription)
                    if !self.lastCodexItems.isEmpty {
                        codexItems = self.lastCodexItems.map { $0.markingStale() }
                        anyStale = true
                    }
                }
            }

            let merged = Self.mergeProviders(cliProxy: proxyItems, codexBar: codexItems)
            let ordered = Self.applyOrder(to: merged, order: Defaults[.aiUsageProviderOrder])

            if anySuccess || !merged.isEmpty {
                if self.providers != ordered { self.providers = ordered }
            }
            if anySuccess {
                self.lastUpdated = Date()
            }
            // With no usable result at all we keep whatever is already on screen, flagged stale.
            self.isStale = anySuccess ? anyStale : (anyStale || !self.providers.isEmpty)
            self.errorMessage = errors.isEmpty ? nil : errors.joined(separator: " · ")
            self.updateClosedNotchState()
        }
    }

    private func updateClosedNotchState() {
        let valid = validProviders
        let thresholds = Defaults[.aiUsageAlertThresholds]
        let hasContent = Self.closedNotchProvider(
            valid: valid,
            pinned: Defaults[.aiUsagePinnedProvider],
            minPercent: Defaults[.aiUsageClosedNotchMinPercent]
        ) != nil
        closedNotchState.apply(
            visibleProviders: valid,
            hasClosedNotchContent: hasContent,
            isStale: isStale,
            hasError: errorMessage != nil,
            alertExceeded: valid.contains { Self.isAlertExceeded($0, thresholds: thresholds) }
        )
    }

    private nonisolated static func fetchCLIProxyIfNeeded(
        enabled: Bool,
        baseURL: String,
        key: String
    ) async -> Result<[AIProviderUsage], CLIProxyError>? {
        guard enabled else { return nil }
        return await CLIProxyUsageService.fetchUsage(baseURL: baseURL, managementKey: key)
    }

    private nonisolated static func fetchCodexBarIfNeeded(
        at path: String?
    ) async -> Result<[AIProviderUsage], FetchError>? {
        guard let path else { return nil }
        return await runCodexBarCLI(at: path)
    }

    // MARK: Merge / Order

    /// A single account that failed this refresh keeps its last good values (marked stale).
    private nonisolated static func preservingLastGood(
        new: [AIProviderUsage],
        previous: [AIProviderUsage]
    ) -> (items: [AIProviderUsage], usedStale: Bool) {
        guard !previous.isEmpty else { return (new, new.contains { $0.isStale }) }
        let previousByID = Dictionary(previous.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var usedStale = false
        let items = new.map { item -> AIProviderUsage in
            if item.errorMessage != nil,
               !item.hasUsageData,
               let old = previousByID[item.id],
               old.hasUsageData {
                usedStale = true
                return old.markingStale()
            }
            return item
        }
        return (items, usedStale)
    }

    private nonisolated static func mergeProviders(
        cliProxy: [AIProviderUsage],
        codexBar: [AIProviderUsage]
    ) -> [AIProviderUsage] {
        guard !cliProxy.isEmpty else { return uniquifyIDs(codexBar) }
        guard !codexBar.isEmpty else { return uniquifyIDs(cliProxy) }

        func normalizedEmail(_ item: AIProviderUsage) -> String {
            item.accountEmail?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        }

        // Only CLIProxy accounts that actually produced data may suppress CodexBar entries;
        // a failed / status-only CLIProxy item must never hide a working CodexBar item.
        let workingProxy = cliProxy.filter { $0.hasUsageData }
        let proxyKinds = Set(workingProxy.map(\.kind))
        let proxyEmailsByKind: [AIProviderKind: Set<String>] = workingProxy.reduce(into: [:]) { acc, item in
            let email = normalizedEmail(item)
            if !email.isEmpty { acc[item.kind, default: []].insert(email) }
        }

        let filteredCodex = codexBar.filter { item in
            guard proxyKinds.contains(item.kind) else { return true }
            let email = normalizedEmail(item)
            if email.isEmpty {
                // CLIProxy already covers this provider; skip duplicate nameless CodexBar entry
                return false
            }
            if let proxyEmails = proxyEmailsByKind[item.kind], proxyEmails.contains(email) {
                return false
            }
            return true
        }

        // Drop CLIProxy rows that failed when a working CodexBar row covers the same account.
        let workingCodex = filteredCodex.filter { $0.hasUsageData }
        let keptProxy = cliProxy.filter { proxyItem in
            if proxyItem.hasUsageData { return true }
            let email = normalizedEmail(proxyItem)
            return !workingCodex.contains { codexItem in
                guard codexItem.kind == proxyItem.kind else { return false }
                let codexEmail = normalizedEmail(codexItem)
                return email.isEmpty || codexEmail.isEmpty || email == codexEmail
            }
        }

        let sorted = (keptProxy + filteredCodex).sorted { lhs, rhs in
            if lhs.kind.sortOrder != rhs.kind.sortOrder {
                return lhs.kind.sortOrder < rhs.kind.sortOrder
            }
            let lKey = (lhs.accountEmail ?? lhs.id).lowercased()
            let rKey = (rhs.accountEmail ?? rhs.id).lowercased()
            if lKey != rKey {
                return lKey < rKey
            }
            return lhs.id < rhs.id
        }
        return uniquifyIDs(sorted)
    }

    /// Guarantees globally unique ids (safety net for `ForEach`), keeping first occurrences untouched.
    private nonisolated static func uniquifyIDs(_ items: [AIProviderUsage]) -> [AIProviderUsage] {
        var seen = Set<String>()
        return items.map { item in
            var id = item.id
            if seen.contains(id) {
                var n = 2
                while seen.contains("\(item.id)-\(n)") { n += 1 }
                id = "\(item.id)-\(n)"
            }
            seen.insert(id)
            return id == item.id ? item : item.withID(id)
        }
    }

    /// Stable reorder: accounts in the custom order first (in that order), the rest keep their position after.
    private nonisolated static func applyOrder(to items: [AIProviderUsage], order: [String]) -> [AIProviderUsage] {
        guard !order.isEmpty else { return items }
        var rank: [String: Int] = [:]
        for (index, id) in order.enumerated() where rank[id] == nil {
            rank[id] = index
        }
        return items.enumerated()
            .sorted { lhs, rhs in
                let l = rank[lhs.element.id] ?? Int.max
                let r = rank[rhs.element.id] ?? Int.max
                if l != r { return l < r }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    // MARK: codexbar CLI

    nonisolated static func resolveCLIPath(customPath: String) -> String? {
        let fm = FileManager.default
        let trimmedCustom = customPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedCustom.isEmpty {
            let expanded = NSString(string: trimmedCustom).expandingTildeInPath
            if fm.isExecutableFile(atPath: expanded) {
                return expanded
            }
        }

        let candidates = [
            "/opt/homebrew/bin/codexbar",
            "/usr/local/bin/codexbar",
            "/Applications/CodexBar.app/Contents/Helpers/CodexBarCLI",
            NSString(string: "~/Applications/CodexBar.app/Contents/Helpers/CodexBarCLI").expandingTildeInPath,
            NSString(string: "~/.local/bin/codexbar").expandingTildeInPath
        ]

        for path in candidates where fm.isExecutableFile(atPath: path) {
            return path
        }

        return nil
    }

    private enum FetchError: LocalizedError {
        case nonZeroExit(Int32, String)
        case emptyOutput
        case invalidJSON(String)
        case launchFailed(String)
        case timedOut
        case cancelled

        var errorDescription: String? {
            switch self {
            case .nonZeroExit(let code, let detail):
                return detail.isEmpty ? "codexbar exited with code \(code)" : detail
            case .emptyOutput:
                return "codexbar returned empty output"
            case .invalidJSON(let detail):
                return "Invalid JSON from codexbar: \(detail)"
            case .launchFailed(let detail):
                return detail
            case .timedOut:
                return "codexbar timed out"
            case .cancelled:
                return "codexbar cancelled"
            }
        }
    }

    private nonisolated static func runCodexBarCLI(at executablePath: String) async -> Result<[AIProviderUsage], FetchError> {
        var env = ProcessInfo.processInfo.environment
        let extraPaths = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        if let existing = env["PATH"], !existing.isEmpty {
            env["PATH"] = "\(extraPaths):\(existing)"
        } else {
            env["PATH"] = extraPaths
        }

        let runner = CodexBarProcessRunner(
            executablePath: executablePath,
            arguments: ["usage", "--format", "json", "--json-only"],
            environment: env,
            timeout: 20
        )

        // Cancelling the surrounding Task terminates the child (SIGTERM, then SIGKILL).
        let outcome = await withTaskCancellationHandler {
            await runner.run()
        } onCancel: {
            runner.cancel()
        }

        switch outcome {
        case .launchFailed(let detail):
            return .failure(.launchFailed(detail))
        case .finished(let output):
            if output.cancelled || Task.isCancelled {
                return .failure(.cancelled)
            }
            if output.stdout.isEmpty {
                if output.timedOut {
                    return .failure(.timedOut)
                }
                let errStr = String(data: output.stderr.prefix(2000), encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if output.uncaughtSignal {
                    return .failure(.nonZeroExit(output.status, "codexbar terminated by signal \(output.status)"))
                }
                if output.status != 0 {
                    return .failure(.nonZeroExit(output.status, String(errStr.prefix(200))))
                }
                return .failure(.emptyOutput)
            }
            return parseCodexBarOutput(output.stdout)
        }
    }

    private nonisolated static func parseCodexBarOutput(_ stdoutData: Data) -> Result<[AIProviderUsage], FetchError> {
        let decoder = JSONDecoder()
        let trimmedData = Data(
            (String(data: stdoutData, encoding: .utf8) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines).utf8
        )

        func decodePayloads(_ data: Data) throws -> [CodexBarProviderPayload] {
            if let array = try? decoder.decode([CodexBarProviderPayload].self, from: data) {
                return array
            }
            return [try decoder.decode(CodexBarProviderPayload.self, from: data)]
        }

        do {
            let payloads: [CodexBarProviderPayload]
            if let direct = try? decodePayloads(trimmedData) {
                payloads = direct
            } else {
                payloads = try decodePayloads(extractJSONData(from: stdoutData))
            }

            var counts: [String: Int] = [:]
            for payload in payloads {
                counts[payload.provider.lowercased(), default: 0] += 1
            }
            var seenIDs = Set<String>()

            let mapped: [AIProviderUsage] = payloads
                .enumerated()
                .map { idx, payload in
                    let kind = AIProviderKind(rawID: payload.provider)
                    let identity = payload.usage?.identity ?? payload.identity
                    let baseID = payload.provider.lowercased()
                    var id = baseID
                    if (counts[baseID] ?? 0) > 1 {
                        if let email = identity?.accountEmail, !email.isEmpty {
                            id = "\(baseID)-\(email.lowercased())"
                        } else {
                            id = "\(baseID)-\(idx)"
                        }
                    }
                    if seenIDs.contains(id) {
                        id = "\(id)-\(idx)"
                    }
                    seenIDs.insert(id)
                    return AIProviderUsage(
                        id: id,
                        kind: kind,
                        primary: payload.usage?.primary?.toDomain(),
                        secondary: payload.usage?.secondary?.toDomain(),
                        tertiary: payload.usage?.tertiary?.toDomain(),
                        cost: payload.usage?.providerCost?.toDomain(),
                        planLabel: identity?.loginMethod,
                        accountEmail: identity?.accountEmail,
                        errorMessage: payload.error?.message,
                        source: "codexbar"
                    )
                }
                .filter { $0.primary != nil || $0.secondary != nil || $0.tertiary != nil || $0.cost != nil || $0.errorMessage != nil }
                .sorted { lhs, rhs in
                    if lhs.kind.sortOrder != rhs.kind.sortOrder {
                        return lhs.kind.sortOrder < rhs.kind.sortOrder
                    }
                    return lhs.id < rhs.id
                }

            return .success(mapped)
        } catch {
            return .failure(.invalidJSON(error.localizedDescription))
        }
    }

    private nonisolated static func extractJSONData(from data: Data) -> Data {
        guard let str = String(data: data, encoding: .utf8) else { return data }
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        let firstArray = trimmed.firstIndex(of: "[")
        let firstObj = trimmed.firstIndex(of: "{")
        let start: String.Index?
        let closer: Character
        switch (firstArray, firstObj) {
        case let (a?, o?):
            if a < o { start = a; closer = "]" } else { start = o; closer = "}" }
        case let (a?, nil):
            start = a; closer = "]"
        case let (nil, o?):
            start = o; closer = "}"
        default:
            return data
        }
        if let start, let end = trimmed.lastIndex(of: closer), start < end {
            return Data(String(trimmed[start...end]).utf8)
        }
        return data
    }
}
