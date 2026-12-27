import Foundation
import Observation

public extension Notification.Name {
    /// Posted by `SharedShelfStore` after any change. `userInfo[SharedShelfSourceID.userInfoKey]` carries the
    /// `sourceID` of the surface that made the change so that surface can ignore its own echo.
    static let dieuthynoSharedShelfDidChange = Notification.Name("dieuthyno.sharedShelf.didChange")
}

/// Well-known `sourceID` values for the surfaces that share the shelf.
/// Kept in a plain (non-actor) namespace so notification closures can read them from any context.
public enum SharedShelfSourceID {
    public static let floatingShelf = "floating-shelf"
    public static let notchShelf = "notch-shelf"
    public static let migration = "migration"
    public static let userInfoKey = "sourceID"
}

/// A shelf item that is synced between the floating cursor shelf and the notch shelf.
public struct SharedShelfEntry: Codable, Identifiable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case file
        case text
        case link
    }

    /// Which surface (or migration) first added the entry.
    public enum Source: String, Codable, Sendable {
        case floatingShelf
        case notchShelf
        case migrated

        public init(sourceID: String) {
            switch sourceID {
            case SharedShelfSourceID.floatingShelf: self = .floatingShelf
            case SharedShelfSourceID.notchShelf: self = .notchShelf
            default: self = .migrated
            }
        }
    }

    public let id: UUID
    public var kind: Kind
    public var fileURL: URL?
    public var bookmarkData: Data?
    public var displayName: String
    public var textContent: String?
    public var webLinkURL: URL?
    public var addedAt: Date
    public var source: Source

    public init(
        id: UUID = UUID(),
        kind: Kind = .file,
        fileURL: URL? = nil,
        bookmarkData: Data? = nil,
        displayName: String,
        textContent: String? = nil,
        webLinkURL: URL? = nil,
        addedAt: Date = Date(),
        source: Source
    ) {
        self.id = id
        self.kind = kind
        self.fileURL = fileURL
        self.bookmarkData = bookmarkData
        self.displayName = displayName
        self.textContent = textContent
        self.webLinkURL = webLinkURL
        self.addedAt = addedAt
        self.source = source
    }

    /// Standardized file path used for deduplication; `nil` for non-file entries.
    public var normalizedFilePath: String? {
        guard kind == .file else { return nil }
        return fileURL?.standardizedFileURL.path
    }
}

/// Decodes to `nil` instead of throwing, so one corrupt array element does not discard the rest.
struct LossyDecodable<T: Decodable>: Decodable {
    let value: T?

    init(from decoder: Decoder) throws {
        value = try? T(from: decoder)
    }
}

/// A `file` item from the legacy notch `items.json`: `{ "id": …, "kind": { "type": "file", "value": <bookmark> } }`.
private struct LegacyNotchFileItem: Decodable {
    let bookmark: Data

    private enum CodingKeys: String, CodingKey { case kind }
    private enum KindKeys: String, CodingKey { case type, value }

    init(from decoder: Decoder) throws {
        let root = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try root.nestedContainer(keyedBy: KindKeys.self, forKey: .kind)
        guard try kind.decode(String.self, forKey: .type) == "file" else {
            throw DecodingError.dataCorruptedError(
                forKey: .type, in: kind, debugDescription: "Not a file item"
            )
        }
        bookmark = try kind.decode(Data.self, forKey: .value)
    }
}

/// Single source of truth for files shared between the floating cursor shelf and the notch shelf.
///
/// Each surface mirrors its own changes in with a `sourceID`, and listens for
/// `.dieuthynoSharedShelfDidChange` notifications from the *other* surface (see `observeChanges`).
/// Persists to `Application Support/dieuthyno/Shelf/items.json`.
@MainActor
@Observable
public final class SharedShelfStore {
    public static let shared = SharedShelfStore(
        storageURL: SharedShelfStore.defaultStorageURL(),
        legacyStorageURL: SharedShelfStore.defaultLegacyStorageURL()
    )

    public private(set) var entries: [SharedShelfEntry] = []

    @ObservationIgnored
    public let storageURL: URL
    @ObservationIgnored
    private let fileManager: FileManager

    /// - Parameters:
    ///   - storageURL: JSON file to persist to (tests pass a temp-directory URL).
    ///   - legacyStorageURL: Legacy notch `items.json`. When `storageURL` does not exist yet and this file does,
    ///     its file items are migrated once. The legacy file is never modified or removed.
    public init(
        storageURL: URL,
        legacyStorageURL: URL? = nil,
        fileManager: FileManager = .default
    ) {
        self.storageURL = storageURL
        self.fileManager = fileManager
        migrateLegacyIfNeeded(from: legacyStorageURL)
        entries = loadEntries()
        followMovedFiles()
    }

    // MARK: - Default Locations

    nonisolated public static func defaultStorageURL(fileManager: FileManager = .default) -> URL {
        applicationSupportURL(fileManager: fileManager)
            .appendingPathComponent("dieuthyno", isDirectory: true)
            .appendingPathComponent("Shelf", isDirectory: true)
            .appendingPathComponent("items.json", isDirectory: false)
    }

    nonisolated public static func defaultLegacyStorageURL(fileManager: FileManager = .default) -> URL {
        applicationSupportURL(fileManager: fileManager)
            .appendingPathComponent("boringNotch", isDirectory: true)
            .appendingPathComponent("Shelf", isDirectory: true)
            .appendingPathComponent("items.json", isDirectory: false)
    }

    nonisolated private static func applicationSupportURL(fileManager: FileManager) -> URL {
        fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser
                .appendingPathComponent("Library", isDirectory: true)
                .appendingPathComponent("Application Support", isDirectory: true)
    }

    // MARK: - Queries

    /// Standardized paths of every file entry (including files that are currently missing on disk).
    public var fileEntryPaths: Set<String> {
        Set(entries.compactMap(\.normalizedFilePath))
    }

    /// File URLs of all file entries that still exist on disk. Falls back to the stored bookmark when the
    /// recorded path is gone (e.g. the file was moved). Order follows `entries`; duplicates are dropped.
    public func resolveFileURLs() -> [URL] {
        var seen = Set<String>()
        var result: [URL] = []
        for entry in entries where entry.kind == .file {
            guard let url = resolvedURL(for: entry), seen.insert(url.path).inserted else { continue }
            result.append(url)
        }
        return result
    }

    // MARK: - Mutations

    /// Adds file URLs, deduplicating by standardized path. Returns the entries that were actually added.
    @discardableResult
    public func addFileURLs(_ urls: [URL], sourceID: String) -> [SharedShelfEntry] {
        var knownPaths = fileEntryPaths
        let source = SharedShelfEntry.Source(sourceID: sourceID)
        let now = Date()
        var added: [SharedShelfEntry] = []

        for url in urls where url.isFileURL {
            let standardized = url.standardizedFileURL
            guard knownPaths.insert(standardized.path).inserted else { continue }
            added.append(
                SharedShelfEntry(
                    kind: .file,
                    fileURL: standardized,
                    bookmarkData: try? standardized.bookmarkData(options: []),
                    displayName: standardized.lastPathComponent,
                    addedAt: now,
                    source: source
                )
            )
        }

        guard !added.isEmpty else { return [] }
        entries.append(contentsOf: added)
        commit(sourceID: sourceID)
        return added
    }

    /// Removes the file entries matching the given URLs, by recorded path or, for files that have moved since,
    /// by current path. Returns how many were removed.
    @discardableResult
    public func removeFileURLs(_ urls: [URL], sourceID: String) -> Int {
        let paths = Set(urls.filter(\.isFileURL).map { $0.standardizedFileURL.path })
        guard !paths.isEmpty else { return 0 }
        return removeEntries(sourceID: sourceID) { entry in
            guard let recordedPath = entry.normalizedFilePath else { return false }
            if paths.contains(recordedPath) { return true }
            return resolvedURL(for: entry).map { paths.contains($0.path) } ?? false
        }
    }

    @discardableResult
    public func remove(id: UUID, sourceID: String) -> Bool {
        removeEntries(sourceID: sourceID) { $0.id == id } > 0
    }

    public func clearAll(sourceID: String) {
        removeEntries(sourceID: sourceID) { _ in true }
    }

    // MARK: - Observation

    /// Calls `handler` on the main actor whenever another surface changes the store.
    /// Notifications whose `sourceID` equals `sourceID` are ignored, so a surface never reacts to its own writes.
    /// Remove the returned token with `NotificationCenter.default.removeObserver(_:)`.
    public func observeChanges(
        excluding sourceID: String,
        handler: @escaping @MainActor () -> Void
    ) -> NSObjectProtocol {
        NotificationCenter.default.addObserver(
            forName: .dieuthynoSharedShelfDidChange,
            object: self,
            queue: .main
        ) { notification in
            let origin = notification.userInfo?[SharedShelfSourceID.userInfoKey] as? String
            guard origin != sourceID else { return }
            MainActor.assumeIsolated { handler() }
        }
    }

    // MARK: - Private

    @discardableResult
    private func removeEntries(sourceID: String, where shouldRemove: (SharedShelfEntry) -> Bool) -> Int {
        let before = entries.count
        entries.removeAll(where: shouldRemove)
        let removed = before - entries.count
        if removed > 0 {
            commit(sourceID: sourceID)
        }
        return removed
    }

    private func commit(sourceID: String) {
        persist()
        NotificationCenter.default.post(
            name: .dieuthynoSharedShelfDidChange,
            object: self,
            userInfo: [SharedShelfSourceID.userInfoKey: sourceID]
        )
    }

    /// Updates entries whose file was moved while the app wasn't running, so every surface matches them by the
    /// same path. Entries that end up at the same path are merged.
    private func followMovedFiles() {
        var seen = Set<String>()
        let updated = entries.compactMap { entry -> SharedShelfEntry? in
            guard let recordedPath = entry.normalizedFilePath else { return entry }
            var entry = entry
            if let url = resolvedURL(for: entry), url.path != recordedPath {
                entry.fileURL = url
                entry.displayName = url.lastPathComponent
                entry.bookmarkData = (try? url.bookmarkData(options: [])) ?? entry.bookmarkData
            }
            return seen.insert(entry.normalizedFilePath ?? recordedPath).inserted ? entry : nil
        }
        guard updated != entries else { return }
        entries = updated
        persist()
    }

    private func resolvedURL(for entry: SharedShelfEntry) -> URL? {
        if let url = entry.fileURL?.standardizedFileURL, fileManager.fileExists(atPath: url.path) {
            return url
        }
        if let data = entry.bookmarkData,
           let url = Self.resolveBookmark(data)?.standardizedFileURL,
           fileManager.fileExists(atPath: url.path)
        {
            return url
        }
        return nil
    }

    nonisolated private static func resolveBookmark(_ data: Data) -> URL? {
        // Legacy notch bookmarks were created with security scope; ours are plain. Accept either.
        for options: URL.BookmarkResolutionOptions in [[.withSecurityScope], []] {
            var isStale = false
            if let url = try? URL(
                resolvingBookmarkData: data,
                options: options,
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) {
                return url
            }
        }
        return nil
    }

    // MARK: - Persistence

    nonisolated private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    nonisolated private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    private func write(_ entries: [SharedShelfEntry]) throws {
        try fileManager.createDirectory(
            at: storageURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Self.makeEncoder().encode(entries).write(to: storageURL, options: .atomic)
    }

    private func persist() {
        do {
            try write(entries)
        } catch {
            DieuthynoLog.shelf.error("Failed to save shared shelf: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func loadEntries() -> [SharedShelfEntry] {
        guard let data = try? Data(contentsOf: storageURL) else { return [] }
        do {
            return try Self.makeDecoder().decode([SharedShelfEntry].self, from: data)
        } catch {
            DieuthynoLog.shelf.error("Shared shelf file is unreadable, starting empty: \(error.localizedDescription, privacy: .public)")
            // Keep the unreadable file around instead of silently overwriting it on the next save.
            let backupURL = storageURL.appendingPathExtension("corrupt")
            try? fileManager.removeItem(at: backupURL)
            try? fileManager.moveItem(at: storageURL, to: backupURL)
            return []
        }
    }

    // MARK: - Legacy Migration

    private func migrateLegacyIfNeeded(from legacyURL: URL?) {
        guard let legacyURL,
              !fileManager.fileExists(atPath: storageURL.path),
              fileManager.fileExists(atPath: legacyURL.path)
        else { return }

        do {
            let data = try Data(contentsOf: legacyURL)
            let migrated = Self.entriesFromLegacyNotchShelf(data)
            try write(migrated)
            DieuthynoLog.shelf.info("Migrated \(migrated.count) file(s) from legacy notch shelf to shared shelf")
        } catch {
            // Nothing was written, so the migration is retried on the next launch.
            DieuthynoLog.shelf.error("Shared shelf migration failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Converts the legacy notch `items.json` (`[{id, kind: {type, value}, isTemporary}]`) into shared entries.
    /// Only file items are carried over; text/link items stay in the notch-only file, and corrupt or
    /// unresolvable items are skipped.
    nonisolated static func entriesFromLegacyNotchShelf(_ data: Data) -> [SharedShelfEntry] {
        guard let legacy = try? JSONDecoder().decode([LossyDecodable<LegacyNotchFileItem>].self, from: data) else {
            return []
        }

        let now = Date()
        var seen = Set<String>()
        var entries: [SharedShelfEntry] = []
        for file in legacy.compactMap(\.value) {
            guard let url = resolveBookmark(file.bookmark)?.standardizedFileURL,
                  seen.insert(url.path).inserted
            else { continue }
            entries.append(
                SharedShelfEntry(
                    kind: .file,
                    fileURL: url,
                    bookmarkData: file.bookmark,
                    displayName: url.lastPathComponent,
                    addedAt: now,
                    source: .migrated
                )
            )
        }
        return entries
    }
}
