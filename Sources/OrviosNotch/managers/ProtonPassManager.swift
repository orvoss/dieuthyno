//
//  ProtonPassManager.swift
//  boringNotch
//

import AppKit
import Combine
import Defaults
import Foundation
import LocalAuthentication
import SwiftUI

extension Notification.Name {
    /// Posted after a field is copied. `userInfo["viaShortcut"]` (Bool) says whether a ⌘1–⌘4 shortcut triggered it.
    static let protonPassDidCopy = Notification.Name("ProtonPassDidCopy")
    static let protonPassRequestClose = Notification.Name("ProtonPassRequestClose")
    static let protonPassFocusSearch = Notification.Name("ProtonPassFocusSearch")
}

extension Defaults.Keys {
    /// Require Touch ID / the device password to reveal or copy secrets and to leave the lock screen.
    static let protonPassRequireBiometrics = Key<Bool>("protonPassRequireBiometrics", default: false)
    /// Rank logins matching the host of the frontmost browser's active tab first (uses Automation permission).
    static let protonPassMatchBrowserTab = Key<Bool>("protonPassMatchBrowserTab", default: true)
    /// Save non-secret vault metadata on disk so the tab opens immediately and updates in the background.
    static let protonPassOfflineCache = Key<Bool>("protonPassOfflineCache", default: true)
}

// MARK: - Lightweight Notch State Slice

/// Small observable slice for views that must react to Proton Pass state without observing the whole
/// manager (`ContentView` keep-open logic, `BoringNotchSkyLightWindow` screen-recording privacy).
@MainActor
final class ProtonPassNotchState: ObservableObject {
    /// True while the post-copy "stay open" countdown is running.
    @Published var isKeepingNotchOpen: Bool = false
    /// True while the Proton Pass tab is open with unlocked items, a secret is revealed or a generated
    /// password is on screen. Windows should hide themselves from screen capture (`sharingType = .none`).
    @Published var isSensitiveContentVisible: Bool = false
}

// MARK: - Action Status

struct ProtonPassActionStatus: Equatable {
    enum Kind: Equatable {
        case progress
        case success
        case failure
    }

    let kind: Kind
    let message: String
}

// MARK: - Active Browser Tab Resolver

/// Reads the host of the frontmost browser's active tab via AppleScript. Runs on its own serial queue
/// (never the main thread), keeps only the *host* (never the full URL), and fails silently when the user
/// has not granted Automation permission.
enum ProtonPassBrowserTabResolver {
    private static let queue = DispatchQueue(label: "com.orvoss.orvios.protonpass.browser-tab", qos: .userInitiated)

    /// Bundle identifier -> AppleScript property naming the active tab.
    private static let tabProperty: [String: String] = [
        "com.apple.Safari": "current tab",
        "com.apple.SafariTechnologyPreview": "current tab",
        "com.kagi.kagimacOS": "current tab",          // Orion
        "com.google.Chrome": "active tab",
        "com.brave.Browser": "active tab",
        "com.microsoft.edgemac": "active tab",
        "com.vivaldi.Vivaldi": "active tab",
        "company.thebrowser.Browser": "active tab",    // Arc
    ]

    private final class DenialCache: @unchecked Sendable {
        private let lock = NSLock()
        private var deniedAt: [String: Date] = [:]
        /// Re-ask after a while in case the user granted permission in System Settings.
        private let retryAfter: TimeInterval = 300

        func isDenied(_ bundleID: String) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard let date = deniedAt[bundleID] else { return false }
            return Date().timeIntervalSince(date) < retryAfter
        }

        func markDenied(_ bundleID: String) {
            lock.lock()
            deniedAt[bundleID] = Date()
            lock.unlock()
        }
    }

    private static let denials = DenialCache()

    static func isSupported(bundleID: String) -> Bool {
        tabProperty[bundleID] != nil
    }

    private static func scriptSource(for bundleID: String) -> String? {
        guard let property = tabProperty[bundleID] else { return nil }
        return """
        with timeout of 2 seconds
            tell application id "\(bundleID)"
                if (count of windows) is 0 then return ""
                return URL of \(property) of front window
            end tell
        end timeout
        """
    }

    /// Returns the lowercased host of the active tab, or `nil` (no permission, no window, non-web page, error).
    static func activeTabHost(bundleID: String) async -> String? {
        guard let source = scriptSource(for: bundleID), !denials.isDenied(bundleID) else { return nil }

        return await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
            queue.async {
                guard let script = NSAppleScript(source: source) else {
                    continuation.resume(returning: nil)
                    return
                }
                var errorInfo: NSDictionary?
                let result = script.executeAndReturnError(&errorInfo)
                if let errorInfo {
                    let code = (errorInfo["NSAppleScriptErrorNumber"] as? Int) ?? 0
                    if code == -1743 {
                        // errAEEventNotPermitted: Automation permission was not granted.
                        denials.markDenied(bundleID)
                    }
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: host(fromTabURL: result.stringValue))
            }
        }
    }

    static func host(fromTabURL raw: String?) -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        let lower = raw.lowercased()
        guard lower.hasPrefix("http://") || lower.hasPrefix("https://") else { return nil }
        return ProtonPassSearchEngine.normalizedBrowserHost(ProtonPassItem.extractHost(from: raw))
    }
}

// MARK: - Manager

@MainActor
final class ProtonPassManager: ObservableObject {
    static let shared = ProtonPassManager()

    /// Lightweight slice for `ContentView` / the notch window (see `ProtonPassNotchState`).
    let notchState = ProtonPassNotchState()

    // MARK: - Published State

    @Published var authState: ProtonPassAuthState = .idle {
        didSet { refreshNotchState() }
    }
    @Published var detectedCLIPath: String?
    @Published var accountEmail: String?
    @Published var vaults: [ProtonPassVault] = []
    @Published var items: [ProtonPassItem] = [] {
        didSet {
            recomputeAndSyncSelection(itemsChanged: true)
            refreshNotchState()
        }
    }
    @Published var isLoading: Bool = false
    @Published var isLoadingDetail: Bool = false
    @Published var errorMessage: String?
    @Published var lastUpdated: Date?
    /// True when the visible vault list came from the offline cache and has not yet been updated live.
    @Published private(set) var isShowingCachedData: Bool = false
    /// Timestamp of the last snapshot written to (or loaded from) the offline cache on disk.
    @Published private(set) var offlineCacheSavedAt: Date? = nil

    // Search & Filtering
    @Published var searchQuery: String = "" {
        didSet {
            guard searchQuery != oldValue else { return }
            recomputeAndSyncSelection()
        }
    }
    @Published var selectedCategory: ProtonPassFilterCategory = .all {
        didSet {
            guard selectedCategory != oldValue else { return }
            recomputeAndSyncSelection()
        }
    }
    @Published var selectedVaultShareId: String? = nil {
        didSet {
            guard selectedVaultShareId != oldValue else { return }
            recomputeAndSyncSelection()
        }
    }

    // Cached derived lists (categories only recompute when items change; the list when any input changes)
    @Published private(set) var availableCategories: [ProtonPassFilterCategory] = [.all]
    @Published private(set) var filteredItems: [ProtonPassItem] = []
    @Published private(set) var frontmostAppName: String? = nil
    /// Host (e.g. `github.com`) of the frontmost browser's active tab, when it could be read.
    @Published private(set) var activeBrowserHost: String? = nil

    // Selection & Detail
    @Published var selectedItemId: String?
    @Published private(set) var detailsCache: [String: ProtonPassItemDetail] = [:]
    @Published private(set) var fallbackTOTPCodes: [String: CachedFallbackTOTP] = [:]
    @Published var revealedFieldIDs: Set<String> = [] {
        didSet { refreshNotchState() }
    }
    @Published var copiedFieldId: String?
    @Published var detailErrorMessage: String?

    // Write actions (create / edit / pin / trash ...)
    @Published private(set) var actionStatus: ProtonPassActionStatus?

    // Stay-Open Pin After Copy (deadline-based; no per-second publishing)
    @Published private(set) var keepOpenDeadline: Date? = nil {
        didSet {
            let isKeeping = keepOpenDeadline != nil
            if notchState.isKeepingNotchOpen != isKeeping {
                notchState.isKeepingNotchOpen = isKeeping
            }
        }
    }

    var isKeepingNotchOpen: Bool {
        keepOpenDeadline != nil
    }

    /// True after the user locked the session (or the screen locked with biometrics required): nothing is
    /// fetched until they unlock again.
    @Published private(set) var isAppLocked: Bool = false

    // MARK: - Private Tasks & State

    private let cli = ProtonPassCLIService.shared
    private var fetchTask: Task<Void, Never>?
    private var detailTask: Task<Void, Never>?
    private var loginTask: Task<Void, Never>?
    private var unlockTask: Task<Void, Never>?
    private var logoutTask: Task<Void, Never>?
    private var lockTask: Task<Void, Never>?
    private var mutationTask: Task<Void, Never>?
    private var tabOpenTask: Task<Void, Never>?
    private var cacheLoadTask: Task<Void, Never>?
    private var totpCopyTask: Task<Void, Never>?
    private var fallbackTOTPTask: Task<Void, Never>?
    private var browserHostTask: Task<Void, Never>?
    private var copiedFeedbackTask: Task<Void, Never>?
    private var actionStatusClearTask: Task<Void, Never>?
    private var clipboardClearTask: Task<Void, Never>?
    private var keepOpenTask: Task<Void, Never>?
    private var closedSelectionRetentionTask: Task<Void, Never>?
    private var prefetchTask: Task<Void, Never>?

    // Generation counters: a cancelled task must never clear state that a newer replacement owns.
    private var refreshGeneration: UInt64 = 0
    private var detailGeneration: UInt64 = 0
    private var fallbackGeneration: UInt64 = 0
    private var totpCopyGeneration: UInt64 = 0
    private var mutationGeneration: UInt64 = 0
    private var browserHostToken = UUID()
    /// Bumped whenever the session is locked, signed out or wiped; in-flight tasks from an older epoch
    /// drop their results instead of touching state or the clipboard.
    private var sessionEpoch: UInt64 = 0

    private var detailLoadingItemID: String?
    private var fallbackTaskItemID: String?

    private var lastCopiedChangeCount: Int?
    private var lastBiometricSuccess: Date?
    private var defaultsCancellables = Set<AnyCancellable>()
    private var workspaceObservers: [NSObjectProtocol] = []
    private var recentItemIDs: [String] = []
    private var suppressDerivedRecompute: Bool = false

    /// True while the Proton Pass tab is on screen.
    private var isTabActive: Bool = false
    /// True once the tab was opened since the last notch close (so unrelated notch closes do nothing).
    private var wasProtonPassActiveSinceLastClose: Bool = false
    /// True while the selection was chosen automatically (top result) rather than by the user.
    private var selectionIsAutomatic: Bool = true
    /// Set by the view while a generated password is displayed.
    private var isGeneratedSecretVisible: Bool = false

    /// Refresh vaults automatically if older than 5 minutes when tab opens.
    private let cacheTTL: TimeInterval = 300

    /// Window during which a successful biometric check is reused.
    private let biometricGraceSeconds: TimeInterval = 60

    private init() {
        recentItemIDs = Defaults[.protonPassRecentItemIDs]

        let workspaceCenter = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification] {
            let token = workspaceCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    self?.handleScreenLocked()
                }
            }
            workspaceObservers.append(token)
        }

        Defaults.publisher(.protonPassCustomCLIPath)
            .dropFirst()
            .sink { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    let path = await self.resolveCLIPath(force: true)
                    if path == nil {
                        self.authState = .notInstalled
                    } else if self.authState == .notInstalled {
                        self.authState = .idle
                    }
                }
            }
            .store(in: &defaultsCancellables)

        Defaults.publisher(.enableProtonPass)
            .dropFirst()
            .sink { [weak self] change in
                Task { @MainActor in
                    guard let self else { return }
                    if !change.newValue {
                        self.cancelKeepOpen()
                        if BoringViewCoordinator.shared.currentView == .protonPass {
                            BoringViewCoordinator.shared.currentView = .home
                        }
                    }
                }
            }
            .store(in: &defaultsCancellables)

        Defaults.publisher(.protonPassOfflineCache)
            .dropFirst()
            .sink { [weak self] change in
                Task { @MainActor in
                    guard let self else { return }
                    if change.newValue {
                        if self.authState == .authenticated,
                           !self.items.isEmpty,
                           let savedAt = self.lastUpdated {
                            self.persistOfflineCacheIfEnabled(savedAt: savedAt)
                        }
                    } else {
                        self.clearOfflineCache()
                    }
                }
            }
            .store(in: &defaultsCancellables)

        // Probe the CLI binary and pre-warm the offline vault index off the main actor.
        let startupEpoch = sessionEpoch
        cacheLoadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            async let pathTask = self.resolveCLIPath()
            let shouldLoadCache = Defaults[.protonPassOfflineCache]
            async let snapshotTask = Self.loadOfflineSnapshotIfEnabled(shouldLoadCache)

            let path = await pathTask
            let snapshot = await snapshotTask
            guard !Task.isCancelled, startupEpoch == self.sessionEpoch else { return }

            self.offlineCacheSavedAt = snapshot?.savedAt
            if path != nil,
               Defaults[.enableProtonPass],
               Defaults[.protonPassOfflineCache],
               !self.isAppLocked,
               self.items.isEmpty,
               self.authState == .idle,
               let snapshot,
               !snapshot.items.isEmpty {
                self.applyOfflineSnapshot(snapshot)
                // Pre-warm live vaults & decrypted details in the background so opening the tab is instant.
                if !self.isLoading {
                    self.refresh(force: false)
                }
            }
        }
    }

    private nonisolated static func loadOfflineSnapshotIfEnabled(_ enabled: Bool) async -> ProtonPassOfflineCacheSnapshot? {
        guard enabled else { return nil }
        return await ProtonPassOfflineCacheStore.loadAsync()
    }

    // MARK: - CLI Path

    /// Resolves (with a short cache, off the main actor) and publishes `detectedCLIPath`.
    @discardableResult
    private func resolveCLIPath(force: Bool = false) async -> String? {
        let path = await ProtonPassCLIService.resolveCLIPathCached(
            customPath: Defaults[.protonPassCustomCLIPath],
            forceRefresh: force
        )
        if detectedCLIPath != path {
            detectedCLIPath = path
        }
        return path
    }

    // MARK: - Notch State

    private func refreshNotchState() {
        let hasUnlockedItems = authState == .authenticated && !items.isEmpty
        let visible = isTabActive && (hasUnlockedItems || !revealedFieldIDs.isEmpty || isGeneratedSecretVisible)
        if notchState.isSensitiveContentVisible != visible {
            notchState.isSensitiveContentVisible = visible
        }
    }

    /// Called by the view while a generated password / passphrase is on screen.
    func setGeneratedSecretVisible(_ visible: Bool) {
        guard isGeneratedSecretVisible != visible else { return }
        isGeneratedSecretVisible = visible
        refreshNotchState()
    }

    // MARK: - Derived Lists

    private func recomputeDerivedLists(itemsChanged: Bool = false) {
        if itemsChanged {
            let categories = ProtonPassSearchEngine.availableCategories(for: items)
            if categories != availableCategories {
                availableCategories = categories
            }
        }
        filteredItems = ProtonPassSearchEngine.filterAndRank(
            items: items,
            query: searchQuery,
            category: selectedCategory,
            vaultShareId: selectedVaultShareId,
            recentIDs: recentItemIDs,
            frontmostAppName: frontmostAppName,
            activeBrowserHost: activeBrowserHost
        )
    }

    private func recomputeAndSyncSelection(itemsChanged: Bool = false) {
        guard !suppressDerivedRecompute else { return }
        recomputeDerivedLists(itemsChanged: itemsChanged)
        syncSelectionWithFilteredItems()
    }

    /// Records the app that was frontmost when the notch was invoked and, for browsers, resolves the
    /// active tab's host once for this activation.
    func captureFrontmostApp(_ appName: String?) {
        let appChanged = appName != frontmostAppName
        if appChanged {
            frontmostAppName = appName
            activeBrowserHost = nil
        }
        resolveBrowserHost(forAppNamed: appName)
        if appChanged {
            recomputeAndSyncSelection()
        }
    }

    private func browserBundleIdentifier(forAppNamed name: String) -> String? {
        let workspace = NSWorkspace.shared
        if let front = workspace.frontmostApplication,
           front.localizedName == name,
           let id = front.bundleIdentifier {
            return id
        }
        return workspace.runningApplications.first {
            $0.localizedName == name && $0.activationPolicy == .regular && $0.bundleIdentifier != nil
        }?.bundleIdentifier
    }

    private func resolveBrowserHost(forAppNamed appName: String?) {
        browserHostTask?.cancel()
        browserHostTask = nil

        guard Defaults[.protonPassMatchBrowserTab],
              let appName,
              ProtonPassSearchEngine.isBrowserAppName(appName),
              let bundleID = browserBundleIdentifier(forAppNamed: appName),
              ProtonPassBrowserTabResolver.isSupported(bundleID: bundleID) else {
            if activeBrowserHost != nil {
                activeBrowserHost = nil
                recomputeAndSyncSelection()
            }
            return
        }

        let token = UUID()
        browserHostToken = token
        browserHostTask = Task { [weak self] in
            let host = await ProtonPassBrowserTabResolver.activeTabHost(bundleID: bundleID)
            guard let self, !Task.isCancelled, self.browserHostToken == token else { return }
            guard self.activeBrowserHost != host else { return }
            self.activeBrowserHost = host
            // Re-rank; if the user has not picked anything yet, jump to the best match for this site.
            if self.selectionIsAutomatic {
                self.selectedItemId = nil
            }
            self.recomputeAndSyncSelection()
        }
    }

    // MARK: - Computed Selection

    private var currentSelectionID: String? {
        selectedItemId ?? filteredItems.first?.id
    }

    var selectedItem: ProtonPassItem? {
        guard let selectedItemId else { return filteredItems.first }
        return filteredItems.first(where: { $0.id == selectedItemId })
            ?? items.first(where: { $0.id == selectedItemId })
    }

    var selectedDetail: ProtonPassItemDetail? {
        guard let item = selectedItem else { return nil }
        return detailsCache[item.id]
    }

    // MARK: - Offline Cache

    private func applyOfflineSnapshot(_ snapshot: ProtonPassOfflineCacheSnapshot) {
        suppressDerivedRecompute = true
        vaults = snapshot.toVaults()
        items = snapshot.toItems()
        if let email = snapshot.accountEmail, !email.isEmpty, accountEmail == nil {
            accountEmail = email
        }
        lastUpdated = snapshot.savedAt
        isShowingCachedData = true
        authState = .authenticated
        suppressDerivedRecompute = false
        recomputeDerivedLists(itemsChanged: true)
        refreshNotchState()
    }

    private func hydrateOfflineCacheIfAvailable(
        expectedEpoch: UInt64,
        ignoreAuthState: Bool = false
    ) async {
        guard items.isEmpty,
              Defaults[.protonPassOfflineCache],
              !isAppLocked else {
            return
        }
        if !ignoreAuthState {
            guard authState != .notAuthenticated, authState != .sessionLocked else {
                return
            }
        }
        guard let snapshot = await ProtonPassOfflineCacheStore.loadAsync() else {
            return
        }
        guard !Task.isCancelled,
              expectedEpoch == sessionEpoch,
              items.isEmpty,
              Defaults[.protonPassOfflineCache],
              !isAppLocked,
              !snapshot.items.isEmpty else {
            return
        }
        offlineCacheSavedAt = snapshot.savedAt
        applyOfflineSnapshot(snapshot)
    }

    private func persistOfflineCacheIfEnabled(savedAt: Date) {
        guard Defaults[.protonPassOfflineCache] else { return }
        let snapshot = ProtonPassOfflineCacheSnapshot(
            savedAt: savedAt,
            accountEmail: accountEmail,
            vaults: vaults,
            items: items
        )
        offlineCacheSavedAt = savedAt
        ProtonPassOfflineCacheStore.enqueueSave(snapshot)
    }

    /// Removes the saved offline vault index from disk.
    func clearOfflineCache() {
        offlineCacheSavedAt = nil
        ProtonPassOfflineCacheStore.enqueueDelete()
    }

    // MARK: - Lifecycle Hooks

    func handleTabOpened() {
        isTabActive = true
        wasProtonPassActiveSinceLastClose = true
        refreshNotchState()

        closedSelectionRetentionTask?.cancel()
        closedSelectionRetentionTask = nil

        if frontmostAppName == nil,
           let app = NSWorkspace.shared.frontmostApplication,
           app.bundleIdentifier != Bundle.main.bundleIdentifier {
            captureFrontmostApp(app.localizedName)
        }

        if isAppLocked {
            // Stay on the lock screen until the user unlocks.
            return
        }

        let epoch = sessionEpoch
        tabOpenTask?.cancel()
        tabOpenTask = Task { [weak self] in
            guard let self else { return }
            let path = await self.resolveCLIPath()
            guard !Task.isCancelled, epoch == self.sessionEpoch else { return }

            guard path != nil else {
                self.authState = .notInstalled
                return
            }

            if case .loggingIn = self.authState {
                return
            }

            // If memory is empty (e.g. after app launch or wake from sleep), show the saved
            // offline vault index right away and update it in the background.
            if self.items.isEmpty {
                await self.hydrateOfflineCacheIfAvailable(expectedEpoch: epoch)
                guard !Task.isCancelled, epoch == self.sessionEpoch else { return }
            }

            // Sync selection and begin decrypting the selected item immediately whenever items are
            // available, even while a background vault refresh is about to run.
            if !self.items.isEmpty {
                self.syncSelectionWithFilteredItems()
                if let item = self.selectedItem {
                    self.ensureDetailLoaded(for: item)
                }
            }

            let needsFetch: Bool
            if self.items.isEmpty || self.isShowingCachedData || self.errorMessage != nil {
                needsFetch = true
            } else if let lastUpdated = self.lastUpdated, Date().timeIntervalSince(lastUpdated) > self.cacheTTL {
                needsFetch = true
            } else {
                needsFetch = false
            }

            if needsFetch && !self.isLoading {
                self.refresh(force: false)
            }
        }
    }

    /// Called by the view when the Proton Pass tab leaves the screen while the notch may stay open.
    func handleTabHidden() {
        isTabActive = false
        isGeneratedSecretVisible = false
        prefetchTask?.cancel()
        prefetchTask = nil
        if !revealedFieldIDs.isEmpty {
            revealedFieldIDs.removeAll()
        }
        refreshNotchState()
    }

    /// Called on every notch close. Hides any revealed secrets immediately and resets the search filter
    /// after a short grace period; decrypted item details stay in memory while unlocked and are wiped on
    /// screen sleep, explicit lock or sign-out.
    func handleNotchClosed() {
        let wasActive = wasProtonPassActiveSinceLastClose
        wasProtonPassActiveSinceLastClose = false
        isTabActive = false
        isGeneratedSecretVisible = false
        prefetchTask?.cancel()
        prefetchTask = nil
        if !revealedFieldIDs.isEmpty {
            revealedFieldIDs.removeAll()
        }
        refreshNotchState()

        if wasActive {
            cancelKeepOpen()

            closedSelectionRetentionTask?.cancel()
            closedSelectionRetentionTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(60))
                guard let self, !Task.isCancelled else { return }
                self.suppressDerivedRecompute = true
                self.searchQuery = ""
                self.selectedCategory = .all
                self.selectedVaultShareId = nil
                self.frontmostAppName = nil
                self.activeBrowserHost = nil
                self.selectedItemId = nil
                self.selectionIsAutomatic = true
                self.suppressDerivedRecompute = false
                self.recomputeDerivedLists()
            }
        }
    }

    /// Cancels work tied to the currently selected item (fallback TOTP fetches, pending TOTP copies).
    private func cancelItemScopedTasks() {
        fallbackTOTPTask?.cancel()
        fallbackTOTPTask = nil
        fallbackTaskItemID = nil
        fallbackGeneration &+= 1

        totpCopyTask?.cancel()
        totpCopyTask = nil
        totpCopyGeneration &+= 1
    }

    /// Invalidates every in-flight task so none can write results (or touch the clipboard) afterwards.
    private func invalidateSession() {
        sessionEpoch &+= 1

        fetchTask?.cancel()
        fetchTask = nil
        refreshGeneration &+= 1
        isLoading = false

        tabOpenTask?.cancel()
        tabOpenTask = nil

        cacheLoadTask?.cancel()
        cacheLoadTask = nil

        detailTask?.cancel()
        detailTask = nil
        detailGeneration &+= 1
        detailLoadingItemID = nil
        isLoadingDetail = false

        prefetchTask?.cancel()
        prefetchTask = nil

        unlockTask?.cancel()
        unlockTask = nil
        mutationTask?.cancel()
        mutationTask = nil
        mutationGeneration &+= 1
        browserHostTask?.cancel()
        browserHostTask = nil
        browserHostToken = UUID()
        cancelItemScopedTasks()
    }

    /// Wipes every cached item, detail, code and pending timer (used by screen lock, lock and sign-out).
    private func wipeAllCachedData() {
        keepOpenTask?.cancel()
        closedSelectionRetentionTask?.cancel()
        invalidateSession()

        suppressDerivedRecompute = true
        keepOpenDeadline = nil
        items = []
        vaults = []
        detailsCache = [:]
        fallbackTOTPCodes = [:]
        revealedFieldIDs.removeAll()
        selectedItemId = nil
        selectionIsAutomatic = true
        searchQuery = ""
        selectedCategory = .all
        selectedVaultShareId = nil
        frontmostAppName = nil
        activeBrowserHost = nil
        copiedFieldId = nil
        detailErrorMessage = nil
        actionStatus = nil
        lastUpdated = nil
        isShowingCachedData = false
        lastBiometricSuccess = nil
        isGeneratedSecretVisible = false
        suppressDerivedRecompute = false
        recomputeDerivedLists(itemsChanged: true)
        refreshNotchState()

        // Immediately wipe a concealed secret from the clipboard if we put it there.
        if let expectedChangeCount = lastCopiedChangeCount,
           NSPasteboard.general.changeCount == expectedChangeCount {
            NSPasteboard.general.clearContents()
        }
        lastCopiedChangeCount = nil
        clipboardClearTask?.cancel()
    }

    func handleScreenLocked() {
        let wasAuthenticated = authState == .authenticated
        wipeAllCachedData()
        if Defaults[.protonPassRequireBiometrics], detectedCLIPath != nil, wasAuthenticated {
            isAppLocked = true
            authState = .sessionLocked
        } else if wasAuthenticated {
            authState = .idle
        }
    }

    // MARK: - Lock / Biometrics

    /// Locks Proton Pass now: asks pass-cli to lock its session (best effort; ignored on older builds),
    /// wipes every cached secret and shows the lock screen.
    func lockSession() {
        let cliPath = detectedCLIPath
        wipeAllCachedData()
        isAppLocked = true
        errorMessage = nil
        authState = .sessionLocked

        lockTask?.cancel()
        if let cliPath {
            lockTask = Task { [weak self] in
                _ = try? await self?.cli.lockSession(cliPath: cliPath)
            }
        }
    }

    var isBiometricUnlockAvailable: Bool {
        var error: NSError?
        return LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: &error)
    }

    /// Prompts for Touch ID (falling back to the device password). A device with no passcode set cannot
    /// authenticate at all; the gate then does not apply.
    private func authenticateWithBiometrics(reason: String) async -> Bool {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            return (error as? LAError)?.code == .passcodeNotSet
        }
        do {
            return try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
        } catch {
            return false
        }
    }

    /// Runs `action` immediately when no gate applies (or one passed within the grace window), otherwise
    /// after a successful biometric check.
    private func gateSecretAccess(reason: String, _ action: @escaping @MainActor () -> Void) {
        guard Defaults[.protonPassRequireBiometrics] else {
            action()
            return
        }
        if let last = lastBiometricSuccess, Date().timeIntervalSince(last) < biometricGraceSeconds {
            action()
            return
        }
        let epoch = sessionEpoch
        Task { [weak self] in
            guard let self else { return }
            let ok = await self.authenticateWithBiometrics(reason: reason)
            guard epoch == self.sessionEpoch else { return }
            if ok {
                self.lastBiometricSuccess = Date()
                action()
            } else {
                self.errorMessage = "Authentication failed."
            }
        }
    }

    /// Leaves the app-level lock screen (Touch ID first when required), then reloads the vaults. If the
    /// pass-cli session itself is locked the passphrase prompt stays.
    func unlockWithBiometrics() {
        guard isAppLocked else {
            refresh(force: true)
            return
        }
        guard Defaults[.protonPassRequireBiometrics] else {
            isAppLocked = false
            refresh(force: true)
            return
        }
        let epoch = sessionEpoch
        Task { [weak self] in
            guard let self else { return }
            let ok = await self.authenticateWithBiometrics(reason: "Unlock Proton Pass")
            guard epoch == self.sessionEpoch else { return }
            if ok {
                self.lastBiometricSuccess = Date()
                self.isAppLocked = false
                self.errorMessage = nil
                await self.hydrateOfflineCacheIfAvailable(expectedEpoch: epoch, ignoreAuthState: true)
                guard epoch == self.sessionEpoch else { return }
                if !self.items.isEmpty {
                    self.syncSelectionWithFilteredItems()
                    if let current = self.selectedItem {
                        self.ensureDetailLoaded(for: current)
                    }
                }
                self.refresh(force: true)
            } else {
                self.errorMessage = "Authentication failed."
            }
        }
    }

    // MARK: - Refresh & Auth

    /// Handles session-level CLI errors consistently across vault refreshes, detail loads and mutations.
    /// Returns `true` when the error transitioned `authState` and invalidated cached session data.
    private func handleAuthError(_ cliError: ProtonPassCLIError) -> Bool {
        switch cliError {
        case .notInstalled:
            wipeAllCachedData()
            authState = .notInstalled
            return true
        case .notAuthenticated:
            if case .loggingIn = authState {
                return true
            }
            wipeAllCachedData()
            clearOfflineCache()
            accountEmail = nil
            authState = .notAuthenticated
            return true
        case .sessionLocked:
            wipeAllCachedData()
            authState = .sessionLocked
            return true
        default:
            return false
        }
    }

    func refresh(force: Bool = true) {
        if cli.isLoginInProgress || isAppLocked {
            return
        }

        fetchTask?.cancel()
        refreshGeneration &+= 1
        let generation = refreshGeneration
        let epoch = sessionEpoch
        isLoading = true
        errorMessage = nil
        if items.isEmpty && authState != .authenticated {
            authState = .checking
        }

        fetchTask = Task { [weak self] in
            guard let self else { return }

            guard let cliPath = await self.resolveCLIPath(force: force) else {
                guard generation == self.refreshGeneration, epoch == self.sessionEpoch else { return }
                self.wipeAllCachedData()
                self.authState = .notInstalled
                return
            }

            do {
                let result = try await self.cli.fetchAllVaultsAndItems(
                    cliPath: cliPath,
                    includeAccountEmail: self.accountEmail == nil
                )
                guard !Task.isCancelled, generation == self.refreshGeneration, epoch == self.sessionEpoch else { return }

                // Keep details only for items that still exist and have not been modified elsewhere;
                // then overlay any freshly hydrated details.
                let freshByID = Dictionary(result.items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                var mergedDetails = self.detailsCache.filter { entry in
                    guard let fresh = freshByID[entry.key] else { return false }
                    if let freshMod = fresh.modifiedAt, let cachedMod = entry.value.item.modifiedAt {
                        return freshMod == cachedMod
                    }
                    return true
                }
                for (key, detail) in result.details {
                    mergedDetails[key] = detail
                }
                self.detailsCache = mergedDetails
                if let loadingID = self.detailLoadingItemID, mergedDetails[loadingID] != nil {
                    self.detailTask?.cancel()
                    self.detailTask = nil
                    self.detailGeneration &+= 1
                    self.detailLoadingItemID = nil
                    self.isLoadingDetail = false
                }

                self.vaults = result.vaults
                if let shareId = self.selectedVaultShareId,
                   !result.vaults.contains(where: { $0.shareId == shareId }) {
                    self.selectedVaultShareId = nil
                }
                self.items = result.items
                self.authState = .authenticated
                let now = Date()
                self.lastUpdated = now
                self.isShowingCachedData = false
                if let email = result.accountEmail, !email.isEmpty {
                    self.accountEmail = email
                }
                if result.partialErrors.isEmpty {
                    self.errorMessage = nil
                } else if result.partialErrors.count == 1 {
                    self.errorMessage = result.partialErrors[0]
                } else {
                    let preview = result.partialErrors.prefix(2).joined(separator: " • ")
                    let remaining = result.partialErrors.count - 2
                    self.errorMessage = remaining > 0
                        ? "\(preview) (+\(remaining) more)"
                        : preview
                }
                self.isLoading = false

                // Persist the updated non-secret vault index, avoiding overwriting a complete cache with a partial failure.
                if result.partialErrors.isEmpty || self.offlineCacheSavedAt == nil {
                    self.persistOfflineCacheIfEnabled(savedAt: now)
                }

                self.syncSelectionWithFilteredItems()
                if let current = self.selectedItem {
                    self.ensureDetailLoaded(for: current)
                }
            } catch is CancellationError {
                if generation == self.refreshGeneration {
                    self.isLoading = false
                }
            } catch let cliError as ProtonPassCLIError {
                guard !Task.isCancelled, generation == self.refreshGeneration, epoch == self.sessionEpoch else { return }
                self.isLoading = false
                if self.handleAuthError(cliError) {
                    return
                }
                if self.items.isEmpty {
                    self.authState = .error(cliError.localizedDescription)
                } else {
                    self.errorMessage = cliError.localizedDescription
                }
            } catch {
                guard !Task.isCancelled, generation == self.refreshGeneration, epoch == self.sessionEpoch else { return }
                self.isLoading = false
                if self.items.isEmpty {
                    self.authState = .error(error.localizedDescription)
                } else {
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    func startBrowserLogin() {
        fetchTask?.cancel()
        fetchTask = nil
        refreshGeneration &+= 1
        isLoading = false
        loginTask?.cancel()
        errorMessage = nil
        isAppLocked = false
        authState = .loggingIn(url: nil, isFinishing: false)

        loginTask = Task { [weak self] in
            guard let self else { return }
            guard let cliPath = await self.resolveCLIPath(force: true) else {
                guard !Task.isCancelled else { return }
                self.authState = .notInstalled
                return
            }
            do {
                try await self.cli.startBrowserLogin(
                    cliPath: cliPath,
                    onLoginURL: { [weak self] urlString in
                        Task { @MainActor in
                            guard let self else { return }
                            // pass-cli already opens the default browser; the UI offers a manual "open link" button.
                            if case .loggingIn = self.authState {
                                self.authState = .loggingIn(url: urlString, isFinishing: false)
                            }
                        }
                    },
                    onFinishing: { [weak self] in
                        Task { @MainActor in
                            guard let self else { return }
                            if case .loggingIn(let url, _) = self.authState {
                                self.authState = .loggingIn(url: url, isFinishing: true)
                            }
                        }
                    }
                )
                guard !Task.isCancelled else { return }
                self.authState = .checking
                self.refresh(force: true)
            } catch is CancellationError {
                if case .loggingIn = self.authState {
                    self.authState = .notAuthenticated
                }
            } catch {
                guard !Task.isCancelled else { return }
                self.errorMessage = error.localizedDescription
                self.authState = .notAuthenticated
            }
        }
    }

    func cancelBrowserLogin() {
        loginTask?.cancel()
        loginTask = nil
        cli.cancelBrowserLogin()
        authState = .notAuthenticated
    }

    /// Unlocks the pass-cli session. The code is passed through verbatim: passphrases may deliberately
    /// start or end with spaces, so nothing is trimmed.
    func unlockSession(code: String) {
        guard !code.isEmpty else { return }

        unlockTask?.cancel()
        let epoch = sessionEpoch
        isLoading = true
        errorMessage = nil
        unlockTask = Task { [weak self] in
            guard let self else { return }
            guard let cliPath = await self.resolveCLIPath() else {
                guard !Task.isCancelled, epoch == self.sessionEpoch else { return }
                self.isLoading = false
                self.authState = .notInstalled
                return
            }
            do {
                try await self.cli.unlockSession(cliPath: cliPath, code: code)
                guard !Task.isCancelled, epoch == self.sessionEpoch else { return }
                self.isLoading = false
                self.isAppLocked = false
                await self.hydrateOfflineCacheIfAvailable(expectedEpoch: epoch, ignoreAuthState: true)
                guard !Task.isCancelled, epoch == self.sessionEpoch else { return }
                if !self.items.isEmpty {
                    self.syncSelectionWithFilteredItems()
                    if let current = self.selectedItem {
                        self.ensureDetailLoaded(for: current)
                    }
                }
                self.refresh(force: true)
            } catch is CancellationError {
                if epoch == self.sessionEpoch {
                    self.isLoading = false
                }
            } catch {
                guard !Task.isCancelled, epoch == self.sessionEpoch else { return }
                self.isLoading = false
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func logout() {
        guard let cliPath = detectedCLIPath else { return }
        logoutTask?.cancel()
        logoutTask = Task { [weak self] in
            guard let self else { return }
            _ = try? await self.cli.logout(cliPath: cliPath, force: false)
            self.wipeAllCachedData()
            self.clearOfflineCache()
            self.isAppLocked = false
            self.accountEmail = nil
            self.authState = .notAuthenticated
        }
    }

    // MARK: - Selection & Detail Hydration

    func selectItem(_ item: ProtonPassItem) {
        selectionIsAutomatic = false
        guard selectedItemId != item.id else {
            ensureDetailLoaded(for: item)
            return
        }
        cancelItemScopedTasks()
        selectedItemId = item.id
        revealedFieldIDs.removeAll()
        detailErrorMessage = nil
        ensureDetailLoaded(for: item)
    }

    func selectNextItem() {
        let list = filteredItems
        guard !list.isEmpty else { return }
        if let currentId = selectedItemId,
           let idx = list.firstIndex(where: { $0.id == currentId }) {
            let nextIdx = min(idx + 1, list.count - 1)
            selectItem(list[nextIdx])
        } else {
            selectItem(list[0])
        }
    }

    func selectPreviousItem() {
        let list = filteredItems
        guard !list.isEmpty else { return }
        if let currentId = selectedItemId,
           let idx = list.firstIndex(where: { $0.id == currentId }) {
            let prevIdx = max(idx - 1, 0)
            selectItem(list[prevIdx])
        } else {
            selectItem(list[0])
        }
    }

    private func syncSelectionWithFilteredItems() {
        let list = filteredItems
        if let currentId = selectedItemId, list.contains(where: { $0.id == currentId }) {
            return
        }
        if let first = list.first {
            cancelItemScopedTasks()
            selectedItemId = first.id
            selectionIsAutomatic = true
            revealedFieldIDs.removeAll()
            detailErrorMessage = nil
            ensureDetailLoaded(for: first)
        } else {
            selectedItemId = nil
        }
    }

    /// Ensures the full (decrypted) item is in `detailsCache`. Bulk vault refreshes normally hydrate
    /// every item via `--show-secrets`; this falls back to `pass-cli item view` when an item was not
    /// hydrated yet (e.g. cold start from the offline cache or a policy-restricted vault).
    func ensureDetailLoaded(for item: ProtonPassItem) {
        if let cached = detailsCache[item.id] {
            // Cancel any in-flight detail fetch (whether for this item or a previous one) now that
            // the detail is already available in memory.
            if detailTask != nil || isLoadingDetail {
                detailTask?.cancel()
                detailTask = nil
                detailGeneration &+= 1
                detailLoadingItemID = nil
                isLoadingDetail = false
            }
            // If any TOTP field can't be generated locally, fetch fallback codes from the CLI
            if detailNeedsFallbackTOTP(cached, item: item) {
                fetchFallbackTOTP(for: item)
            }
            scheduleDetailPrefetch()
            return
        }

        guard let cliPath = detectedCLIPath else { return }
        if detailLoadingItemID == item.id, detailTask != nil { return }

        // Pause speculative prefetching so the user's selected item has full priority.
        prefetchTask?.cancel()
        prefetchTask = nil

        detailTask?.cancel()
        detailGeneration &+= 1
        let generation = detailGeneration
        let epoch = sessionEpoch
        detailLoadingItemID = item.id
        isLoadingDetail = true
        detailErrorMessage = nil

        let targetId = item.id
        detailTask = Task { [weak self] in
            guard let self else { return }
            do {
                let detail = try await self.cli.fetchItemDetail(
                    cliPath: cliPath,
                    shareId: item.shareId,
                    itemId: item.itemId,
                    vaultName: item.vaultName
                )
                guard !Task.isCancelled, generation == self.detailGeneration, epoch == self.sessionEpoch else { return }
                self.detailsCache[targetId] = detail
                self.isLoadingDetail = false
                self.detailLoadingItemID = nil
                self.detailTask = nil
                if self.detailNeedsFallbackTOTP(detail, item: item) {
                    self.fetchFallbackTOTP(for: item)
                }
                self.scheduleDetailPrefetch()
            } catch is CancellationError {
                if generation == self.detailGeneration {
                    self.isLoadingDetail = false
                    self.detailLoadingItemID = nil
                }
            } catch {
                guard !Task.isCancelled, generation == self.detailGeneration, epoch == self.sessionEpoch else { return }
                self.isLoadingDetail = false
                self.detailLoadingItemID = nil
                self.detailTask = nil
                if let cliError = error as? ProtonPassCLIError, self.handleAuthError(cliError) {
                    return
                }
                self.detailErrorMessage = error.localizedDescription
            }
        }
    }

    /// Quietly pre-decrypts the next few visible items when `detailsCache` is missing entries (e.g. for
    /// vaults where `--show-secrets` is restricted by policy or unsupported by the installed CLI).
    /// No-op when bulk hydration already populated `detailsCache`.
    private func scheduleDetailPrefetch() {
        guard isTabActive,
              !isAppLocked,
              !isLoading,
              !isLoadingDetail,
              let cliPath = detectedCLIPath else {
            return
        }

        let currentID = currentSelectionID
        let candidates = filteredItems
            .filter { $0.id != currentID && detailsCache[$0.id] == nil }
            .prefix(5)
        guard !candidates.isEmpty else { return }

        let targets = Array(candidates)
        let epoch = sessionEpoch
        prefetchTask?.cancel()
        prefetchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard let self else { return }
            for item in targets {
                guard !Task.isCancelled,
                      epoch == self.sessionEpoch,
                      self.isTabActive,
                      !self.isAppLocked else {
                    return
                }
                if self.detailsCache[item.id] != nil { continue }
                if let detail = try? await self.cli.fetchItemDetail(
                    cliPath: cliPath,
                    shareId: item.shareId,
                    itemId: item.itemId,
                    vaultName: item.vaultName
                ) {
                    guard !Task.isCancelled, epoch == self.sessionEpoch else { return }
                    self.detailsCache[item.id] = detail
                }
            }
            if epoch == self.sessionEpoch {
                self.prefetchTask = nil
            }
        }
    }

    private func fetchFallbackTOTP(for item: ProtonPassItem) {
        guard let cliPath = detectedCLIPath else { return }
        if fallbackTaskItemID == item.id, fallbackTOTPTask != nil { return }

        fallbackTOTPTask?.cancel()
        fallbackGeneration &+= 1
        let generation = fallbackGeneration
        let epoch = sessionEpoch
        fallbackTaskItemID = item.id

        fallbackTOTPTask = Task { [weak self] in
            guard let self else { return }
            let codes = try? await self.cli.fetchTOTPCodes(cliPath: cliPath, shareId: item.shareId, itemId: item.itemId)
            guard !Task.isCancelled, generation == self.fallbackGeneration, epoch == self.sessionEpoch else { return }
            self.fallbackTOTPTask = nil
            self.fallbackTaskItemID = nil
            if let codes {
                self.storeFallbackTOTPCodes(codes, item: item)
            }
        }
    }

    func toggleReveal(fieldId: String) {
        if revealedFieldIDs.contains(fieldId) {
            revealedFieldIDs.remove(fieldId)
        } else {
            gateSecretAccess(reason: "Reveal a secret from Proton Pass") { [weak self] in
                self?.revealedFieldIDs.insert(fieldId)
            }
        }
    }

    // MARK: - Copy, Concealed Clipboard & Keep-Open

    func copyField(_ field: ProtonPassCopyField, for item: ProtonPassItem, viaShortcut: Bool = false) {
        if field.isConcealed {
            gateSecretAccess(reason: "Copy a secret from Proton Pass") { [weak self] in
                self?.copyFieldUnchecked(field, for: item, viaShortcut: viaShortcut)
            }
        } else {
            copyFieldUnchecked(field, for: item, viaShortcut: viaShortcut)
        }
    }

    private func copyFieldUnchecked(_ field: ProtonPassCopyField, for item: ProtonPassItem, viaShortcut: Bool) {
        let valueToCopy: String
        switch field.kind {
        case .totp:
            if let params = field.totpParameters {
                valueToCopy = TOTPGenerator.generate(parameters: params).code
            } else if let generated = TOTPGenerator.generate(uriOrSecret: field.value) {
                valueToCopy = generated.code
            } else if let fallback = fallbackTOTP(for: item.id, fieldId: field.id) {
                valueToCopy = fallback.code
            } else {
                // Fetch the code from the CLI and copy once it arrives.
                copyTOTPViaCLI(field: field, item: item, viaShortcut: viaShortcut)
                return
            }
        case .cardNumber:
            valueToCopy = field.value.filter { !$0.isWhitespace }
        default:
            valueToCopy = field.value
        }

        performCopy(value: valueToCopy, fieldId: field.id, concealed: field.isConcealed, item: item, viaShortcut: viaShortcut)
    }

    func copyShortcutIndex(_ index: Int) {
        guard let item = selectedItem, let detail = selectedDetail else { return }
        if let field = detail.copyableFields.first(where: { $0.shortcutIndex == index }) {
            copyField(field, for: item, viaShortcut: true)
        }
    }

    func copyPrimaryAction() {
        guard let item = selectedItem, let detail = selectedDetail else { return }
        // Prefer password for logins, card number for cards, otherwise first copyable field
        if let preferred = detail.copyableFields.first(where: { $0.id == "password" || $0.id == "cardNumber" || $0.id == "aliasAddress" || $0.id == "wifiPassword" })
            ?? detail.copyableFields.first
        {
            copyField(preferred, for: item)
        }
    }

    /// Copies a freshly generated password / passphrase (concealed, this Mac only, auto-cleared).
    func copyGeneratedSecret(_ value: String) {
        guard !value.isEmpty else { return }
        let changeCount = writeToPasteboard(value, concealed: true)
        lastCopiedChangeCount = changeCount
        scheduleClipboardClear(changeCount: changeCount)
        if Defaults[.enableHaptics] {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
        }
    }

    private func copyTOTPViaCLI(field: ProtonPassCopyField, item: ProtonPassItem, viaShortcut: Bool) {
        guard let cliPath = detectedCLIPath else { return }

        totpCopyTask?.cancel()
        totpCopyGeneration &+= 1
        let generation = totpCopyGeneration
        let epoch = sessionEpoch

        totpCopyTask = Task { [weak self] in
            guard let self else { return }
            let codes = try? await self.cli.fetchTOTPCodes(cliPath: cliPath, shareId: item.shareId, itemId: item.itemId)
            // Only write to the clipboard if nothing changed while the CLI was working.
            guard let codes,
                  !Task.isCancelled,
                  generation == self.totpCopyGeneration,
                  epoch == self.sessionEpoch,
                  self.currentSelectionID == item.id else { return }
            self.totpCopyTask = nil
            self.storeFallbackTOTPCodes(codes, item: item, extraField: field)
            if let cached = self.fallbackTOTP(for: item.id, fieldId: field.id) {
                self.performCopy(value: cached.code, fieldId: field.id, concealed: true, item: item, viaShortcut: viaShortcut)
            }
        }
    }

    // MARK: - Fallback TOTP (CLI-generated)

    private func fallbackTOTPKey(itemId: String, fieldId: String) -> String {
        "\(itemId)::\(fieldId)"
    }

    func fallbackTOTP(for itemId: String, fieldId: String) -> CachedFallbackTOTP? {
        guard let cached = fallbackTOTPCodes[fallbackTOTPKey(itemId: itemId, fieldId: fieldId)],
              cached.isValid() else {
            return nil
        }
        return cached
    }

    /// Expiry of the current 30-second TOTP window.
    private static func fallbackTOTPExpiration(from now: Date = Date()) -> Date {
        let epoch = Int(now.timeIntervalSince1970)
        let remaining = max(1, 30 - (epoch % 30))
        return now.addingTimeInterval(TimeInterval(remaining))
    }

    private static func isTOTPField(_ field: ProtonPassCopyField) -> Bool {
        if case .totp = field.kind { return true }
        return false
    }

    /// Maps CLI-returned codes onto the item's TOTP fields and caches them with their window expiry.
    private func storeFallbackTOTPCodes(
        _ codes: [String: String],
        item: ProtonPassItem,
        extraField: ProtonPassCopyField? = nil
    ) {
        var totpFields = detailsCache[item.id]?.copyableFields.filter(Self.isTOTPField) ?? []
        if let extraField, Self.isTOTPField(extraField), !totpFields.contains(where: { $0.id == extraField.id }) {
            totpFields.append(extraField)
        }
        guard !totpFields.isEmpty else { return }

        let expiresAt = Self.fallbackTOTPExpiration()
        for field in totpFields {
            var code: String?
            if field.id == "totp" {
                code = codes["totp"]
            }
            if code == nil, let key = field.totpLookupKey {
                code = codes[key]
                    ?? codes.first(where: { $0.key.caseInsensitiveCompare(key) == .orderedSame })?.value
            }
            if code == nil, totpFields.count == 1 {
                code = codes["totp"] ?? codes.values.first
            }
            if let code {
                fallbackTOTPCodes[fallbackTOTPKey(itemId: item.id, fieldId: field.id)] =
                    CachedFallbackTOTP(code: code, expiresAt: expiresAt)
            }
        }
    }

    private func detailNeedsFallbackTOTP(_ detail: ProtonPassItemDetail, item: ProtonPassItem) -> Bool {
        detail.copyableFields.contains { field in
            Self.isTOTPField(field)
                && field.totpParameters == nil
                && fallbackTOTP(for: item.id, fieldId: field.id) == nil
        }
    }

    // MARK: - Pasteboard

    /// Writes `value` to the general pasteboard and returns the resulting change count. Concealed values are
    /// kept on this Mac (`.currentHostOnly`, so they never sync through Universal Clipboard / Handoff) and
    /// carry the community markers that make clipboard managers skip them.
    private func writeToPasteboard(_ value: String, concealed: Bool) -> Int {
        let pasteboard = NSPasteboard.general
        if concealed {
            _ = pasteboard.prepareForNewContents(with: .currentHostOnly)
        } else {
            pasteboard.clearContents()
        }

        let pbItem = NSPasteboardItem()
        pbItem.setString(value, forType: .string)
        if concealed {
            pbItem.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
            pbItem.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
            pbItem.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.AutoGeneratedType"))
        }
        pasteboard.writeObjects([pbItem])
        return pasteboard.changeCount
    }

    private func scheduleClipboardClear(changeCount: Int) {
        clipboardClearTask?.cancel()
        let clearSeconds = Defaults[.protonPassClipboardClearSeconds]
        guard clearSeconds > 0 else { return }
        clipboardClearTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(clearSeconds))
            guard let self, !Task.isCancelled else { return }
            if NSPasteboard.general.changeCount == changeCount {
                NSPasteboard.general.clearContents()
                if self.lastCopiedChangeCount == changeCount {
                    self.lastCopiedChangeCount = nil
                }
            }
        }
    }

    private func performCopy(value: String, fieldId: String, concealed: Bool, item: ProtonPassItem, viaShortcut: Bool) {
        let changeCount = writeToPasteboard(value, concealed: concealed)
        lastCopiedChangeCount = concealed ? changeCount : nil

        if Defaults[.enableHaptics] {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
        }

        // Track opaque recent item ID only (never secrets)
        recordRecentItem(id: item.id)

        // Visual feedback pill on the clicked box
        withAnimation(.spring(response: 0.25, dampingFraction: 0.78)) {
            copiedFieldId = fieldId
        }
        copiedFeedbackTask?.cancel()
        copiedFeedbackTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1400))
            guard let self, !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) {
                if self.copiedFieldId == fieldId {
                    self.copiedFieldId = nil
                }
            }
        }

        // Schedule concealed clipboard auto-clear
        if concealed {
            scheduleClipboardClear(changeCount: changeCount)
        } else {
            clipboardClearTask?.cancel()
        }

        // Keep notch open for configured duration (default 60s) so user can copy email -> password -> TOTP
        let keepOpenSeconds = Defaults[.protonPassKeepOpenSeconds]
        if keepOpenSeconds > 0 {
            startKeepOpenTimer(seconds: keepOpenSeconds)
        }

        // Tell the view a copy happened (it decides whether to keep or hand back keyboard focus).
        NotificationCenter.default.post(
            name: .protonPassDidCopy,
            object: nil,
            userInfo: ["viaShortcut": viaShortcut]
        )
    }

    func startKeepOpenTimer(seconds: Int) {
        keepOpenTask?.cancel()
        guard seconds > 0 else {
            keepOpenDeadline = nil
            return
        }

        keepOpenDeadline = Date().addingTimeInterval(TimeInterval(seconds))
        keepOpenTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard let self, !Task.isCancelled else { return }
            self.keepOpenDeadline = nil
        }
    }

    func cancelKeepOpen(andCloseNotch: Bool = false) {
        keepOpenTask?.cancel()
        keepOpenTask = nil
        keepOpenDeadline = nil
        if andCloseNotch {
            NotificationCenter.default.post(name: .protonPassRequestClose, object: nil)
        }
    }

    private func recordRecentItem(id: String) {
        var recents = recentItemIDs
        recents.removeAll(where: { $0 == id })
        recents.insert(id, at: 0)
        if recents.count > 15 {
            recents = Array(recents.prefix(15))
        }
        recentItemIDs = recents
        Defaults[.protonPassRecentItemIDs] = recents
        recomputeDerivedLists()
    }

    // MARK: - Write Actions (create / edit / pin / favorite / trash / delete / alias)

    /// Vaults an item can be created in (the "Shared with Me" pseudo vault is read-only).
    var writableVaults: [ProtonPassVault] {
        vaults.filter { $0.shareId != ProtonPassSearchEngine.sharedWithMeVaultID }
    }

    /// The vault new items go into by default: the filtered vault, else the first one.
    var defaultWriteShareId: String? {
        if let shareId = selectedVaultShareId, writableVaults.contains(where: { $0.shareId == shareId }) {
            return shareId
        }
        return writableVaults.first?.shareId
    }

    func dismissActionStatus() {
        actionStatusClearTask?.cancel()
        actionStatus = nil
    }

    private func setActionStatus(_ kind: ProtonPassActionStatus.Kind, _ message: String) {
        actionStatusClearTask?.cancel()
        actionStatus = ProtonPassActionStatus(kind: kind, message: message)
        guard kind != .progress else { return }
        actionStatusClearTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(kind == .failure ? 6 : 3))
            guard let self, !Task.isCancelled else { return }
            self.actionStatus = nil
        }
    }

    /// Runs one mutating CLI call, reports the outcome (unsupported subcommands get a friendly message),
    /// then refreshes the vault list. `operation` may return text (an alias address) shown in the toast.
    private func performMutation(
        progress: String,
        success: String,
        invalidateItemID: String? = nil,
        copyResultToClipboard: Bool = false,
        operation: @escaping @Sendable (ProtonPassCLIService, String) async throws -> String?
    ) {
        guard let cliPath = detectedCLIPath else {
            setActionStatus(.failure, "pass-cli was not found.")
            return
        }

        mutationTask?.cancel()
        mutationGeneration &+= 1
        let generation = mutationGeneration
        let epoch = sessionEpoch
        setActionStatus(.progress, progress)

        let service = cli
        mutationTask = Task { [weak self] in
            guard let self else { return }
            do {
                let detail = try await operation(service, cliPath)
                guard !Task.isCancelled, generation == self.mutationGeneration, epoch == self.sessionEpoch else { return }
                if let invalidateItemID {
                    self.detailsCache.removeValue(forKey: invalidateItemID)
                }
                if copyResultToClipboard, let detail {
                    _ = self.writeToPasteboard(detail, concealed: false)
                }
                self.setActionStatus(.success, detail.map { "\(success): \($0)" } ?? success)
                self.refresh(force: false)
            } catch is CancellationError {
                if generation == self.mutationGeneration, self.actionStatus?.kind == .progress {
                    self.actionStatus = nil
                }
            } catch {
                guard !Task.isCancelled, generation == self.mutationGeneration, epoch == self.sessionEpoch else { return }
                if let cliError = error as? ProtonPassCLIError, self.handleAuthError(cliError) {
                    return
                }
                self.setActionStatus(.failure, error.localizedDescription)
            }
        }
    }

    func createLogin(
        shareId: String,
        title: String,
        username: String,
        email: String,
        password: String,
        url: String
    ) {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else {
            setActionStatus(.failure, "Enter a title.")
            return
        }
        performMutation(progress: "Creating login...", success: "Login created") { service, cliPath in
            try await service.createLogin(
                cliPath: cliPath,
                shareId: shareId,
                title: cleanTitle,
                username: username.trimmingCharacters(in: .whitespacesAndNewlines),
                email: email.trimmingCharacters(in: .whitespacesAndNewlines),
                password: password,
                url: url.trimmingCharacters(in: .whitespacesAndNewlines)
            )
            return nil
        }
    }

    func createNote(shareId: String, title: String, note: String) {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else {
            setActionStatus(.failure, "Enter a title.")
            return
        }
        performMutation(progress: "Creating note...", success: "Note created") { service, cliPath in
            try await service.createNote(cliPath: cliPath, shareId: shareId, title: cleanTitle, note: note)
            return nil
        }
    }

    /// Creates a Hide-My-Email alias; the address is copied to the clipboard when pass-cli reports it.
    func createAlias(shareId: String, prefix: String, title: String) {
        let cleanPrefix = prefix.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789._-")
        guard !cleanPrefix.isEmpty, cleanPrefix.count <= 40,
              cleanPrefix.unicodeScalars.allSatisfy({ allowed.contains($0) }) else {
            setActionStatus(.failure, "Use letters, digits, dots, dashes or underscores (max 40).")
            return
        }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        performMutation(
            progress: "Creating alias...",
            success: "Alias created (copied)",
            copyResultToClipboard: true
        ) { service, cliPath in
            try await service.createAlias(
                cliPath: cliPath,
                shareId: shareId,
                prefix: cleanPrefix,
                title: cleanTitle.isEmpty ? nil : cleanTitle
            )
        }
    }

    /// Edits non-secret fields (title, and username / email for logins).
    func updateItem(_ item: ProtonPassItem, title: String, username: String, email: String) {
        var fields: [String: String] = [:]
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else {
            setActionStatus(.failure, "Enter a title.")
            return
        }
        if cleanTitle != item.title { fields["title"] = cleanTitle }
        if item.type == .login {
            let cleanUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
            if cleanUser != (item.username ?? "") { fields["username"] = cleanUser }
            if cleanEmail != (item.email ?? "") { fields["email"] = cleanEmail }
        }
        guard !fields.isEmpty else {
            setActionStatus(.success, "Nothing to change")
            return
        }
        let shareId = item.shareId
        let itemId = item.itemId
        let updates = fields
        performMutation(progress: "Saving...", success: "Saved", invalidateItemID: item.id) { service, cliPath in
            try await service.updateItemFields(cliPath: cliPath, shareId: shareId, itemId: itemId, fields: updates)
            return nil
        }
    }

    func setPinned(_ item: ProtonPassItem, pinned: Bool) {
        let shareId = item.shareId
        let itemId = item.itemId
        performMutation(
            progress: pinned ? "Pinning..." : "Unpinning...",
            success: pinned ? "Pinned" : "Unpinned"
        ) { service, cliPath in
            try await service.setPinned(cliPath: cliPath, shareId: shareId, itemId: itemId, pinned: pinned)
            return nil
        }
    }

    func setFavorite(_ item: ProtonPassItem, favorite: Bool) {
        let shareId = item.shareId
        let itemId = item.itemId
        performMutation(
            progress: favorite ? "Adding to favorites..." : "Removing from favorites...",
            success: favorite ? "Added to favorites" : "Removed from favorites"
        ) { service, cliPath in
            try await service.setFavorite(cliPath: cliPath, shareId: shareId, itemId: itemId, favorite: favorite)
            return nil
        }
    }

    func trashItem(_ item: ProtonPassItem) {
        let shareId = item.shareId
        let itemId = item.itemId
        performMutation(progress: "Moving to trash...", success: "Moved to trash", invalidateItemID: item.id) { service, cliPath in
            try await service.trashItem(cliPath: cliPath, shareId: shareId, itemId: itemId)
            return nil
        }
    }

    func deleteItem(_ item: ProtonPassItem) {
        let shareId = item.shareId
        let itemId = item.itemId
        performMutation(progress: "Deleting...", success: "Deleted", invalidateItemID: item.id) { service, cliPath in
            try await service.deleteItem(cliPath: cliPath, shareId: shareId, itemId: itemId)
            return nil
        }
    }
}
