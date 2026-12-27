import Foundation

/// Pure-Swift state manager for staged File Shelf items, stacks, lifecycle pruning,
/// persistence serialization, and safe temporary-file cleanup planning.
public struct FileShelfStore: Equatable, Sendable {
    public static let persistenceFileName = "file-shelf-items.json"
    public static let stagingDirectoryName = "file-shelf-staging"

    public private(set) var items: [ShelfItem]

    public init(items: [ShelfItem] = []) {
        self.items = []
        _ = addItems(items, groupAsStack: false)
    }

    public var isEmpty: Bool {
        items.isEmpty
    }

    public var count: Int {
        items.count
    }

    /// Ordered shelf entries folding groups of 2+ items into `.stack` entries and leaving
    /// ungrouped (or single-member) items as `.single`.
    public var displayEntries: [ShelfDisplayEntry] {
        var groupCounts: [UUID: Int] = [:]
        for item in items {
            if let groupID = item.groupID {
                groupCounts[groupID, default: 0] += 1
            }
        }

        var emittedGroups: Set<UUID> = []
        var entries: [ShelfDisplayEntry] = []

        for item in items {
            if let groupID = item.groupID, (groupCounts[groupID] ?? 0) >= 2 {
                guard !emittedGroups.contains(groupID) else { continue }
                emittedGroups.insert(groupID)
                let members = items.filter { $0.groupID == groupID }
                entries.append(.stack(ShelfStack(id: groupID, items: members)))
            } else {
                entries.append(.single(item))
            }
        }

        return entries
    }

    /// All active grouped stacks (each guaranteed to contain at least 2 items).
    public var stacks: [ShelfStack] {
        displayEntries.compactMap { entry in
            if case .stack(let stack) = entry {
                return stack
            }
            return nil
        }
    }

    // MARK: - Staging & Deduplication

    /// Adds a single item if no item with the same standardized file path is already staged.
    @discardableResult
    public mutating func addItem(_ item: ShelfItem) -> Bool {
        !addItems([item], groupAsStack: false).isEmpty
    }

    /// Adds one or more items, deduplicating both within the incoming batch and against already-staged items.
    ///
    /// When `groupAsStack` is `true` and at least two new items are added, they are assigned a shared `groupID`.
    /// Returns the items that were actually added.
    @discardableResult
    public mutating func addItems(
        _ incoming: [ShelfItem],
        groupAsStack: Bool = false,
        groupID: UUID? = nil
    ) -> [ShelfItem] {
        guard !incoming.isEmpty else { return [] }

        var existingPaths = Set(items.map(\.normalizedFilePath))
        var uniqueNew: [ShelfItem] = []

        for candidate in incoming {
            let path = candidate.normalizedFilePath
            guard !existingPaths.contains(path) else { continue }
            existingPaths.insert(path)
            uniqueNew.append(candidate)
        }

        guard !uniqueNew.isEmpty else { return [] }

        if groupAsStack && uniqueNew.count >= 2 {
            let assignedGroup = groupID ?? UUID()
            uniqueNew = uniqueNew.map { item in
                var copy = item
                copy.groupID = assignedGroup
                return copy
            }
        }

        items.append(contentsOf: uniqueNew)
        normalizeOrphanGroups()
        return uniqueNew
    }

    // MARK: - Stack Grouping / Ungrouping

    /// Groups the specified existing items into a single stack.
    /// Requires at least 2 matching items; returns the assigned `groupID` or `nil`.
    @discardableResult
    public mutating func groupItems(ids: Set<UUID>, groupID: UUID = UUID()) -> UUID? {
        let matchingIndices = items.indices.filter { ids.contains(items[$0].id) }
        guard matchingIndices.count >= 2 else { return nil }

        for index in matchingIndices {
            items[index].groupID = groupID
        }
        normalizeOrphanGroups()
        return groupID
    }

    /// Groups all currently staged items into one stack (requires at least 2 items).
    @discardableResult
    public mutating func groupAllItems(groupID: UUID = UUID()) -> UUID? {
        groupItems(ids: Set(items.map(\.id)), groupID: groupID)
    }

    /// Ungroups all items belonging to `groupID`. Returns the number of items ungrouped.
    @discardableResult
    public mutating func ungroupStack(groupID: UUID) -> Int {
        var ungroupedCount = 0
        for index in items.indices where items[index].groupID == groupID {
            items[index].groupID = nil
            ungroupedCount += 1
        }
        return ungroupedCount
    }

    /// Ungroups every stack so all items appear individually.
    @discardableResult
    public mutating func ungroupAllStacks() -> Int {
        var ungroupedCount = 0
        for index in items.indices where items[index].groupID != nil {
            items[index].groupID = nil
            ungroupedCount += 1
        }
        return ungroupedCount
    }

    // MARK: - Removal & Cleanup Planning

    /// Removes a single item by ID and returns a cleanup plan for any managed temp file.
    @discardableResult
    public mutating func removeItem(id: UUID) -> ShelfCleanupPlan {
        removeItems(ids: [id])
    }

    /// Removes all items whose IDs are in `ids` and returns a cleanup plan containing ONLY managed temp URLs.
    @discardableResult
    public mutating func removeItems(ids: Set<UUID>) -> ShelfCleanupPlan {
        guard !ids.isEmpty else { return .empty }
        var removed: [ShelfItem] = []
        var kept: [ShelfItem] = []
        kept.reserveCapacity(items.count)

        for item in items {
            if ids.contains(item.id) {
                removed.append(item)
            } else {
                kept.append(item)
            }
        }

        items = kept
        normalizeOrphanGroups()
        return ShelfCleanupPlan(removedItems: removed)
    }

    /// Removes all items belonging to the given stack `groupID`.
    @discardableResult
    public mutating func removeStack(groupID: UUID) -> ShelfCleanupPlan {
        let stackIDs = Set(items.filter { $0.groupID == groupID }.map(\.id))
        return removeItems(ids: stackIDs)
    }

    /// Handles completion of a successful drag-out session.
    /// Removes the dragged items only when `removeAfterDragOut` is `true`.
    @discardableResult
    public mutating func recordDragOutCompleted(
        itemIDs: Set<UUID>,
        removeAfterDragOut: Bool
    ) -> ShelfCleanupPlan {
        guard removeAfterDragOut else { return .empty }
        return removeItems(ids: itemIDs)
    }

    /// Clears every item on the shelf and returns a cleanup plan listing ONLY managed temporary files.
    @discardableResult
    public mutating func clearAll() -> ShelfCleanupPlan {
        let removed = items
        items.removeAll()
        return ShelfCleanupPlan(removedItems: removed)
    }

    // MARK: - Lifecycle Pruning

    /// Removes items whose `expiresAt` has passed at `now`.
    @discardableResult
    public mutating func pruneExpired(now: Date = Date()) -> ShelfCleanupPlan {
        let expiredIDs = Set(items.filter { $0.isExpired(at: now) }.map(\.id))
        return removeItems(ids: expiredIDs)
    }

    /// Removes items whose underlying files no longer exist on disk.
    @discardableResult
    public mutating func pruneMissingFiles(fileExists: (URL) -> Bool) -> ShelfCleanupPlan {
        let missingIDs = Set(items.filter { !fileExists($0.fileURL) }.map(\.id))
        return removeItems(ids: missingIDs)
    }

    /// Updates `expiresAt` on staged items when the user changes `autoExpireMinutes`.
    /// Items at `neverExpiringPaths` (files that came from the notch shelf) are left without an expiry.
    public mutating func applyExpirationPolicy(
        autoExpireMinutes: Int,
        neverExpiringPaths: Set<String> = []
    ) {
        for index in items.indices {
            items[index].expiresAt = neverExpiringPaths.contains(items[index].normalizedFilePath)
                ? nil
                : ShelfItem.expirationDate(
                    addedAt: items[index].addedAt,
                    autoExpireMinutes: autoExpireMinutes
                )
        }
    }

    // MARK: - Persistence & Safety Helpers

    private struct PersistedPayload: Codable {
        let version: Int
        let items: [ShelfItem]
    }

    public func encodeJSON() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(PersistedPayload(version: 1, items: items))
    }

    public static func decodeJSON(_ data: Data) throws -> FileShelfStore {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let payload = try decoder.decode(PersistedPayload.self, from: data)
        return FileShelfStore(items: payload.items)
    }

    /// Decodes whichever items are still readable from a file that `decodeJSON` rejects.
    public static func decodeReadableItems(_ data: Data) -> FileShelfStore {
        struct LossyPayload: Decodable {
            let items: [LossyDecodable<ShelfItem>]
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let payload = try? decoder.decode(LossyPayload.self, from: data)
        return FileShelfStore(items: payload?.items.compactMap(\.value) ?? [])
    }

    private static func applicationSupportDirectoryURL(fileManager: FileManager) -> URL {
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser
                .appendingPathComponent("Library", isDirectory: true)
                .appendingPathComponent("Application Support", isDirectory: true)
        return appSupport.appendingPathComponent("dieuthyno", isDirectory: true)
    }

    public static func defaultPersistenceURL(fileManager: FileManager = .default) -> URL {
        applicationSupportDirectoryURL(fileManager: fileManager)
            .appendingPathComponent(persistenceFileName, isDirectory: false)
    }

    public static func defaultStagingDirectoryURL(fileManager: FileManager = .default) -> URL {
        applicationSupportDirectoryURL(fileManager: fileManager)
            .appendingPathComponent(stagingDirectoryName, isDirectory: true)
    }

    /// Creates the managed staging directory if needed and excludes it from Time Machine backups.
    public static func createStagingDirectoryIfNeeded(
        at directoryURL: URL = defaultStagingDirectoryURL(),
        fileManager: FileManager = .default
    ) throws {
        var url = directoryURL
        try fileManager.createDirectory(at: url, withIntermediateDirectories: true)
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        try? url.setResourceValues(resourceValues)
    }

    /// Defense-in-depth check ensuring a file URL physically resides inside the managed staging folder.
    /// Never returns `true` for the staging directory itself or any path outside it.
    public static func isURLInsideManagedStagingDirectory(
        _ url: URL,
        stagingDirectory: URL = defaultStagingDirectoryURL()
    ) -> Bool {
        guard url.isFileURL else { return false }
        let resolvedRoot = stagingDirectory.resolvingSymlinksInPath().standardizedFileURL.path
        let resolvedCandidate = url.resolvingSymlinksInPath().standardizedFileURL.path
        let prefix = resolvedRoot.hasSuffix("/") ? resolvedRoot : resolvedRoot + "/"
        return resolvedCandidate.hasPrefix(prefix) && resolvedCandidate.count > prefix.count
    }

    // MARK: - Private

    /// Clears `groupID` on any item that is the sole remaining member of its group.
    private mutating func normalizeOrphanGroups() {
        var counts: [UUID: Int] = [:]
        for item in items {
            if let groupID = item.groupID {
                counts[groupID, default: 0] += 1
            }
        }
        for index in items.indices {
            if let groupID = items[index].groupID, (counts[groupID] ?? 0) < 2 {
                items[index].groupID = nil
            }
        }
    }
}
