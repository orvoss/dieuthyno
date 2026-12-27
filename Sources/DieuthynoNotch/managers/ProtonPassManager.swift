//
//  ProtonPassManager.swift
//  boringNotch
//

import AppKit
import Combine
import Defaults
import Foundation
import LocalAuthentication
import DieuthynoCore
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
    @Published var isShowingCachedData: Bool = false
    /// Timestamp of the last snapshot written to (or loaded from) the offline cache on disk.
    @Published var offlineCacheSavedAt: Date? = nil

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
    @Published var availableCategories: [ProtonPassFilterCategory] = [.all]
    @Published var filteredItems: [ProtonPassItem] = []
    @Published var frontmostAppName: String? = nil
    /// Host (e.g. `github.com`) of the frontmost browser's active tab, when it could be read.
    @Published var activeBrowserHost: String? = nil

    // Selection & Detail
    @Published var selectedItemId: String?
    @Published var detailsCache: [String: ProtonPassItemDetail] = [:] {
        didSet { updateSecretEviction() }
    }
    @Published var fallbackTOTPCodes: [String: CachedFallbackTOTP] = [:]
    @Published var revealedFieldIDs: Set<String> = [] {
        didSet { refreshNotchState() }
    }
    @Published var copiedFieldId: String?
    @Published var detailErrorMessage: String?

    /// Why the last sign-out failed. The session is still valid while this is set.
    @Published var signOutError: String?

    // Write actions (create / edit / pin / trash ...)
    @Published var actionStatus: ProtonPassActionStatus?

    // Stay-Open Pin After Copy (deadline-based; no per-second publishing)
    @Published var keepOpenDeadline: Date? = nil {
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
    @Published var isAppLocked: Bool = false

    // MARK: - Private Tasks & State

    let cli = ProtonPassCLIService.shared
    var fetchTask: Task<Void, Never>?
    var detailTask: Task<Void, Never>?
    var loginTask: Task<Void, Never>?
    var unlockTask: Task<Void, Never>?
    var logoutTask: Task<Void, Never>?
    var lockTask: Task<Void, Never>?
    /// Every write action that hasn't finished, by generation. They run one after another.
    var mutationTasks: [UInt64: Task<Void, Never>] = [:]
    var tabOpenTask: Task<Void, Never>?
    var cacheLoadTask: Task<Void, Never>?
    var totpCopyTask: Task<Void, Never>?
    var fallbackTOTPTask: Task<Void, Never>?
    var browserHostTask: Task<Void, Never>?
    var copiedFeedbackTask: Task<Void, Never>?
    var actionStatusClearTask: Task<Void, Never>?
    var clipboardClearTask: Task<Void, Never>?
    var keepOpenTask: Task<Void, Never>?
    var closedSelectionRetentionTask: Task<Void, Never>?
    var prefetchTask: Task<Void, Never>?
    var secretEvictionTask: Task<Void, Never>?

    // Generation counters: a cancelled task must never clear state that a newer replacement owns.
    var refreshGeneration: UInt64 = 0
    var detailGeneration: UInt64 = 0
    var fallbackGeneration: UInt64 = 0
    var totpCopyGeneration: UInt64 = 0
    var mutationGeneration: UInt64 = 0
    var browserHostToken = UUID()
    /// Bumped whenever the session is locked, signed out or wiped; in-flight tasks from an older epoch
    /// drop their results instead of touching state or the clipboard.
    var sessionEpoch: UInt64 = 0

    var detailLoadingItemID: String?
    var fallbackTaskItemID: String?

    var lastCopiedChangeCount: Int?
    var lastBiometricSuccess: Date?
    var defaultsCancellables = Set<AnyCancellable>()
    var workspaceObservers: [NSObjectProtocol] = []
    var recentItemIDs: [String] = []
    var suppressDerivedRecompute: Bool = false

    /// True while the Proton Pass tab is on screen.
    var isTabActive: Bool = false
    /// True once the tab was opened since the last notch close (so unrelated notch closes do nothing).
    var wasProtonPassActiveSinceLastClose: Bool = false
    /// True while the selection was chosen automatically (top result) rather than by the user.
    var selectionIsAutomatic: Bool = true
    /// Set by the view while a generated password is displayed.
    var isGeneratedSecretVisible: Bool = false

    /// Refresh vaults automatically if older than 5 minutes when tab opens.
    let cacheTTL: TimeInterval = 300

    /// How long decrypted details stay in memory once the tab is no longer on screen.
    var secretRetention: Duration = .seconds(120)

    /// Window during which a successful biometric check is reused.
    let biometricGraceSeconds: TimeInterval = 60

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

    // MARK: - CLI Path

    /// Resolves (with a short cache, off the main actor) and publishes `detectedCLIPath`.
    @discardableResult
    func resolveCLIPath(force: Bool = false) async -> String? {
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

    func refreshNotchState() {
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

    func recomputeDerivedLists(itemsChanged: Bool = false) {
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

    func recomputeAndSyncSelection(itemsChanged: Bool = false) {
        guard !suppressDerivedRecompute else { return }
        recomputeDerivedLists(itemsChanged: itemsChanged)
        syncSelectionWithFilteredItems()
    }

    // MARK: - Computed Selection

    var currentSelectionID: String? {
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

    // MARK: - Lifecycle Hooks

    func handleTabOpened() {
        isTabActive = true
        wasProtonPassActiveSinceLastClose = true
        updateSecretEviction()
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
        updateSecretEviction()
        refreshNotchState()
    }

    /// Drops decrypted details once the tab has been off screen for `secretRetention`. Also runs whenever
    /// `detailsCache` changes, so secrets loaded by a background refresh are covered too.
    func updateSecretEviction() {
        guard !isTabActive, !detailsCache.isEmpty else {
            secretEvictionTask?.cancel()
            secretEvictionTask = nil
            return
        }
        guard secretEvictionTask == nil else { return }
        secretEvictionTask = Task { [weak self, secretRetention] in
            try? await Task.sleep(for: secretRetention)
            guard let self, !Task.isCancelled else { return }
            self.secretEvictionTask = nil
            self.fallbackTOTPCodes = [:]
            self.detailsCache = [:]
        }
    }

    /// Called on every notch close. Hides any revealed secrets immediately and resets the search filter
    /// after a short grace period. Decrypted item details are dropped after `secretRetention`, and wiped at
    /// once on screen sleep, explicit lock or sign-out.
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
        updateSecretEviction()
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
    func cancelItemScopedTasks() {
        fallbackTOTPTask?.cancel()
        fallbackTOTPTask = nil
        fallbackTaskItemID = nil
        fallbackGeneration &+= 1

        totpCopyTask?.cancel()
        totpCopyTask = nil
        totpCopyGeneration &+= 1
    }

    /// Invalidates every in-flight task so none can write results (or touch the clipboard) afterwards.
    func invalidateSession() {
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
        mutationTasks.values.forEach { $0.cancel() }
        mutationTasks = [:]
        mutationGeneration &+= 1
        browserHostTask?.cancel()
        browserHostTask = nil
        browserHostToken = UUID()
        cancelItemScopedTasks()
    }

    /// Wipes every cached item, detail, code and pending timer (used by screen lock, lock and sign-out).
    func wipeAllCachedData() {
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
    func authenticateWithBiometrics(reason: String) async -> Bool {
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
    func gateSecretAccess(reason: String, _ action: @escaping @MainActor () -> Void) {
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

}
