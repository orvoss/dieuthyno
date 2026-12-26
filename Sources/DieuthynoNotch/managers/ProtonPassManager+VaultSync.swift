//
//  ProtonPassManager+VaultSync.swift
//  boringNotch
//
//  Offline cache, vault refresh, authentication flows and selection / detail hydration.
//

import AppKit
import Combine
import Defaults
import Foundation
import DieuthynoCore
import SwiftUI

extension ProtonPassManager {
    nonisolated static func loadOfflineSnapshotIfEnabled(_ enabled: Bool) async -> ProtonPassOfflineCacheSnapshot? {
        guard enabled else { return nil }
        return await ProtonPassOfflineCacheStore.loadAsync()
    }

    // MARK: - Offline Cache

    func applyOfflineSnapshot(_ snapshot: ProtonPassOfflineCacheSnapshot) {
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

    func hydrateOfflineCacheIfAvailable(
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

    func persistOfflineCacheIfEnabled(savedAt: Date) {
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

    // MARK: - Refresh & Auth

    /// Handles session-level CLI errors consistently across vault refreshes, detail loads and mutations.
    /// Returns `true` when the error transitioned `authState` and invalidated cached session data.
    func handleAuthError(_ cliError: ProtonPassCLIError) -> Bool {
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

    /// Signs out of pass-cli. If that fails the session is still valid, so nothing is cleared and
    /// `signOutError` is set. `force` removes the local session even when Proton can't be reached.
    func logout(force: Bool = false) {
        guard let cliPath = detectedCLIPath else { return }
        signOutError = nil
        logoutTask?.cancel()
        logoutTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.cli.logout(cliPath: cliPath, force: force)
            } catch is CancellationError {
                return
            } catch ProtonPassCLIError.notAuthenticated(_) {
                // Already signed out.
            } catch {
                self.signOutError = error.localizedDescription
                return
            }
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

    func syncSelectionWithFilteredItems() {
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
    func scheduleDetailPrefetch() {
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

    func fetchFallbackTOTP(for item: ProtonPassItem) {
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
}
