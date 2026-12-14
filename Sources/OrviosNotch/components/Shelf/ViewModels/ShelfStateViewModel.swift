//
//  ShelfStateViewModel.swift
//  boringNotch
//
//  Created by Alexander on 2025-10-09.

import Foundation
import AppKit

@MainActor
final class ShelfStateViewModel: ObservableObject {
    static let shared = ShelfStateViewModel()

    @Published private(set) var items: [ShelfItem] = [] {
        didSet { scheduleSave() }
    }

    @Published var isLoading: Bool = false

    var isEmpty: Bool { items.isEmpty }

    // Queue for deferred bookmark updates to avoid publishing during view updates
    private var pendingBookmarkUpdates: [ShelfItem.ID: Data] = [:]
    private var updateTask: Task<Void, Never>?

    // Persistence is debounced and encoded/written on a background serial queue.
    private var saveTask: Task<Void, Never>?
    private let saveDebounce: Duration = .milliseconds(300)
    private let persistenceQueue = DispatchQueue(label: "boringNotch.shelf.persistence", qos: .utility)
    private var hasPendingSave = false

    private init() {
        items = ShelfPersistenceService.shared.load()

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
            var keep: [ShelfItem] = []
            for item in self.items {
                switch item.kind {
                case .file(let data):
                    let bookmark = Bookmark(data: data)
                    if await bookmark.validate() {
                        keep.append(item)
                    } else {
                        item.cleanupStoredData()
                    }
                default:
                    keep.append(item)
                }
            }
            await MainActor.run { self.items = keep }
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
}
