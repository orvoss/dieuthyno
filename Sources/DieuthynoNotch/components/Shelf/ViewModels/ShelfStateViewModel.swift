//
//  ShelfStateViewModel.swift
//  boringNotch
//
//  Created by Alexander on 2025-10-09.

import Foundation
import AppKit
import DieuthynoCore

@MainActor
final class ShelfStateViewModel: ObservableObject {
    static let shared = ShelfStateViewModel()

    @Published private(set) var items: [ShelfItem] = [] {
        didSet {
            scheduleSave()
            mirrorFilesToSharedStore()
        }
    }

    @Published var isLoading: Bool = false

    var isEmpty: Bool { items.isEmpty }

    // Queue for deferred bookmark updates to avoid publishing during view updates
    private var pendingBookmarkUpdates: [ShelfItem.ID: Data] = [:]
    private var updateTask: Task<Void, Never>?

    // Persistence is debounced and encoded/written on a background serial queue.
    private var saveTask: Task<Void, Never>?
    private let saveDebounce: Duration = .milliseconds(300)
    private let persistenceQueue = DispatchQueue(label: "com.orvoss.dieuthyno.shelf.persistence", qos: .utility)
    private var hasPendingSave = false

    // Sync with the floating cursor shelf (see `SharedShelfStore`).
    private let sharedShelf = SharedShelfStore.shared
    private let sharedSourceID = SharedShelfSourceID.notchShelf
    /// Set while applying changes that came *from* the shared store, so they are never mirrored back.
    private var isSyncingFromSharedStore = false
    /// Last known standardized path for every mirrored file item. Lets removals be pushed to the shared store
    /// even after the file (or its bookmark) is gone.
    private var mirroredPathByItemID: [ShelfItem.ID: String] = [:]
    private var sharedStoreObserver: NSObjectProtocol?

    private init() {
        items = ShelfPersistenceService.shared.load()

        // `didSet` does not run inside init: push the persisted files, then pull whatever the floating shelf has.
        mirrorFilesToSharedStore()
        reconcileFromSharedStore()
        sharedStoreObserver = sharedShelf.observeChanges(excluding: sharedSourceID) { [weak self] in
            self?.reconcileFromSharedStore()
        }

        // Don't lose a change that is still inside the debounce window when quitting.
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.flushPendingSave()
            }
        }
    }

    private func scheduleSave() {
        hasPendingSave = true
        saveTask?.cancel()
        saveTask = Task { @MainActor [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: self.saveDebounce)
            guard !Task.isCancelled else { return }
            self.saveNow(synchronously: false)
        }
    }

    /// Writes the latest items right away (used when the app is terminating).
    func flushPendingSave() {
        guard hasPendingSave else { return }
        saveTask?.cancel()
        saveNow(synchronously: true)
    }

    private func saveNow(synchronously: Bool) {
        hasPendingSave = false
        let snapshot = items
        if synchronously {
            persistenceQueue.sync { ShelfPersistenceService.shared.save(snapshot) }
        } else {
            persistenceQueue.async { ShelfPersistenceService.shared.save(snapshot) }
        }
    }


    func add(_ newItems: [ShelfItem]) {
        guard !newItems.isEmpty else { return }
        var merged = items
        // Deduplicate by identityKey while preserving order (existing first)
        var seen: Set<String> = Set(merged.map { $0.identityKey })
        for it in newItems {
            let key = it.identityKey
            if !seen.contains(key) {
                merged.append(it)
                seen.insert(key)
            }
        }
        items = merged
    }

    func remove(_ item: ShelfItem) {
        item.cleanupStoredData()
        if case .file(let bookmark) = item.kind {
            ShelfBookmarkResolutionCache.shared.invalidate(bookmark: bookmark)
        }
        items.removeAll { $0.id == item.id }
    }

    func updateBookmark(for item: ShelfItem, bookmark: Data) {
        guard let idx = items.firstIndex(where: { $0.id == item.id }) else { return }
        if case .file(let oldBookmark) = items[idx].kind {
            ShelfBookmarkResolutionCache.shared.invalidate(bookmark: oldBookmark)
            items[idx].kind = .file(bookmark: bookmark)
        }
    }

    private func scheduleDeferredBookmarkUpdate(for item: ShelfItem, bookmark: Data) {
        pendingBookmarkUpdates[item.id] = bookmark
        
        // Cancel existing task and schedule a new one
        updateTask?.cancel()
        updateTask = Task { @MainActor [weak self] in
            await Task.yield()
            
            guard let self = self else { return }
            
            // Apply all pending updates to a copy and assign once, so `items`
            // publishes (and persists) a single time instead of once per item.
            var updatedItems = self.items
            var didChange = false
            for (itemID, bookmarkData) in self.pendingBookmarkUpdates {
                if let idx = updatedItems.firstIndex(where: { $0.id == itemID }),
                   case .file(let oldBookmark) = updatedItems[idx].kind {
                    ShelfBookmarkResolutionCache.shared.invalidate(bookmark: oldBookmark)
                    updatedItems[idx].kind = .file(bookmark: bookmarkData)
                    didChange = true
                }
            }
            
            self.pendingBookmarkUpdates.removeAll()
            if didChange {
                self.items = updatedItems
            }
        }
    }


    func load(_ providers: [NSItemProvider]) {
        guard !providers.isEmpty else { return }
        isLoading = true
        Task { [weak self] in
            let dropped = await ShelfDropService.items(from: providers)
            await MainActor.run {
                self?.add(dropped)
                self?.isLoading = false
            }
        }
    }

    func cleanupInvalidItems() {
        Task { [weak self] in
            guard let self else { return }
            var invalid: [ShelfItem] = []
            for item in self.items {
                if case .file(let data) = item.kind, await !Bookmark(data: data).validate() {
                    invalid.append(item)
                }
            }
            // `items` may have changed while validating, so remove from the current list. An item whose bookmark
            // was updated in the meantime no longer matches and is kept.
            let removed = self.items.filter { invalid.contains($0) }
            guard !removed.isEmpty else { return }
            removed.forEach { $0.cleanupStoredData() }
            self.items.removeAll { removed.contains($0) }
        }
    }


    func resolveFileURL(for item: ShelfItem) -> URL? {
        guard case .file(let bookmarkData) = item.kind else { return nil }
        // Cached: this is called from view bodies, so avoid re-resolving the bookmark on every render.
        let result = ShelfBookmarkResolutionCache.shared.resolve(bookmarkData)
        if let refreshed = result.refreshedData, refreshed != bookmarkData {
            if pendingBookmarkUpdates[item.id] == nil {
                NSLog("Bookmark for \(item) stale; refreshing")
            }
            scheduleDeferredBookmarkUpdate(for: item, bookmark: refreshed)
        }
        return result.url
    }

    func resolveAndUpdateBookmark(for item: ShelfItem) -> URL? {
        guard case .file(let bookmarkData) = item.kind else { return nil }
        let bookmark = Bookmark(data: bookmarkData)
        let result = bookmark.resolve()
        if let refreshed = result.refreshedData, refreshed != bookmarkData {
            NSLog("Bookmark for \(item) stale; refreshing")
            updateBookmark(for: item, bookmark: refreshed)
        }
        return result.url
    }

    func resolveFileURLs(for items: [ShelfItem]) -> [URL] {
        var urls: [URL] = []
        for it in items {
            if let u = resolveFileURL(for: it) { urls.append(u) }
        }
        return urls
    }

    // MARK: - Shared shelf sync

    /// Only permanent file references are shared. `.text`/`.link` items and notch-owned temporary files
    /// (`isTemporary`, deleted by the notch on removal) stay notch-only.
    private func isSharableFile(_ item: ShelfItem) -> Bool {
        if case .file = item.kind { return !item.isTemporary }
        return false
    }

    /// Pushes file additions/removals made in the notch shelf into `SharedShelfStore`.
    /// Also keeps `mirroredPathByItemID` current when called during a sync from the store (without pushing).
    private func mirrorFilesToSharedStore() {
        var current: [ShelfItem.ID: String] = [:]
        var urlsByPath: [String: URL] = [:]
        for item in items where isSharableFile(item) {
            guard case .file(let bookmark) = item.kind else { continue }
            if let url = ShelfBookmarkResolutionCache.shared.resolve(bookmark).url?.standardizedFileURL {
                current[item.id] = url.path
                urlsByPath[url.path] = url
            } else if let previous = mirroredPathByItemID[item.id] {
                // Unresolvable right now (moved/deleted): keep its last known path rather than treating it as removed.
                current[item.id] = previous
            }
        }

        let oldPaths = Set(mirroredPathByItemID.values)
        let newPaths = Set(current.values)
        mirroredPathByItemID = current

        guard !isSyncingFromSharedStore else { return }
        let removed = oldPaths.subtracting(newPaths).map { URL(fileURLWithPath: $0) }
        let added = newPaths.subtracting(oldPaths).compactMap { urlsByPath[$0] }
        if !removed.isEmpty {
            sharedShelf.removeFileURLs(removed, sourceID: sharedSourceID)
        }
        if !added.isEmpty {
            sharedShelf.addFileURLs(added, sourceID: sharedSourceID)
        }
    }

    /// Applies the floating shelf's file additions/removals to `items` without touching `.text`/`.link` items
    /// or file items that were never shared, and without duplicating files that are already on the notch shelf.
    private func reconcileFromSharedStore() {
        guard !isSyncingFromSharedStore else { return }
        isSyncingFromSharedStore = true
        defer { isSyncingFromSharedStore = false }

        let storePaths = sharedShelf.fileEntryPaths
        var updated = items
        var changed = false

        // Removals: mirrored file items whose path is no longer in the shared store.
        let staleIDs = Set(items.compactMap { item -> ShelfItem.ID? in
            guard isSharableFile(item),
                  let path = mirroredPathByItemID[item.id],
                  !storePaths.contains(path)
            else { return nil }
            return item.id
        })
        if !staleIDs.isEmpty {
            for item in items where staleIDs.contains(item.id) {
                if case .file(let bookmark) = item.kind {
                    ShelfBookmarkResolutionCache.shared.invalidate(bookmark: bookmark)
                }
            }
            updated.removeAll { staleIDs.contains($0.id) }
            changed = true
        }

        // Additions: existing files in the store that the notch shelf doesn't have yet.
        var seen = Set(updated.map { $0.identityKey })
        for url in sharedShelf.resolveFileURLs() {
            // Same key format as `ShelfItem.identityKey`, checked before paying for a new bookmark.
            guard seen.insert("file://" + url.standardizedFileURL.path).inserted,
                  let bookmark = try? Bookmark(url: url)
            else { continue }
            updated.append(ShelfItem(kind: .file(bookmark: bookmark.data), isTemporary: false))
            changed = true
        }

        if changed {
            items = updated
        }
    }
}
