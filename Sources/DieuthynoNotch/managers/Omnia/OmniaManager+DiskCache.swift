//
//  OmniaManager+DiskCache.swift
//  boringNotch
//
//  Persistent sync cache, avatar/media thumbnail caches, full media downloads,
//  disk budgets, and the legacy cache folder migration.
//
//  Security: never log access tokens or message content.
//

import AppKit
import Combine
import Defaults
import Foundation
import ImageIO
import Network
import os
import DieuthynoCore
import SwiftUI

// MARK: - Persistent Sync Cache Types (nonisolated for background encoding/decoding)

struct OmniaMemberInfo: Codable, Sendable {
    var displayName: String?
    var avatarMXC: String?
    var membership: String
}

struct OmniaReactionRecord: Codable, Sendable {
    let sender: String
    let emoji: String
}

struct OmniaEditRecord: Codable, Sendable {
    let body: String
    let ts: Int64
    /// Who sent the `m.replace` event. An edit only applies when this is the original message's sender.
    let sender: String?
}

struct OmniaCachedRoomState: Codable, Sendable {
    let roomID: String
    let name: String?
    let avatarMXC: String?
    let isSpace: Bool
    let isEncrypted: Bool
    let bridgeProtocol: String?
    let bridgeBotID: String?
    let members: [String: OmniaMemberInfo]
    let heroes: [String]
    let joinedMemberCount: Int?
    let invitedMemberCount: Int?
    let eventsByID: [String: MatrixRawEvent]
    let timelineOrder: [String]
    let redactedEventIDs: Set<String>
    let reactionsByTarget: [String: [String: OmniaReactionRecord]]
    let reactionTargetByEventID: [String: String]
    let editsByTarget: [String: OmniaEditRecord]
    let notificationCount: Int
    let highlightCount: Int
    let isMarkedUnread: Bool
    let isMarkedUnreadLegacy: Bool?
    let isPinned: Bool
    let isLowPriority: Bool?
    let fullyReadEventID: String?
    let lastReadReceiptEventID: String?
    let lastReadReceiptTs: Int64?
    let lastActivityTs: Int64
    /// Optional so caches written by older versions still decode.
    let prevBatch: String?
}

struct OmniaSyncCacheSnapshot: Codable, Sendable {
    static let currentVersion = 2

    let version: Int
    let homeserverURL: String
    let userID: String
    let nextBatch: String
    let directRoomIDs: [String]
    let accountData: OmniaAccountDataState
    let rooms: [OmniaCachedRoomState]
    /// Optional so caches written by older versions still decode.
    let invites: [OmniaInvite]?
}

/// Least-recently-used bookkeeping for the in-memory image caches.
struct OmniaLRUTracker {
    private var counter: UInt64 = 0
    private var stamps: [String: UInt64] = [:]

    mutating func touch(_ key: String) {
        counter &+= 1
        stamps[key] = counter
    }

    mutating func remove(_ key: String) {
        stamps.removeValue(forKey: key)
    }

    mutating func removeAll() {
        stamps.removeAll()
        counter = 0
    }

    func leastRecentlyUsed() -> String? {
        stamps.min { $0.value < $1.value }?.key
    }
}

/// `NSImage` isn't `Sendable`; images decoded off the main actor are handed over exactly once.
struct OmniaDecodedImage: @unchecked Sendable {
    let image: NSImage
}

extension OmniaManager {
    // Disk cache budgets (oldest files are deleted first).
    private nonisolated static let avatarCacheFolder = "omnia-avatars"
    private nonisolated static let mediaCacheFolder = "omnia-media"
    private nonisolated static let filesCacheFolder = "omnia-files"
    private nonisolated static let diskCacheBudgets: [(folder: String, maxBytes: Int64)] = [
        ("omnia-avatars", 24 * 1024 * 1024),
        ("omnia-media", 96 * 1024 * 1024),
        ("omnia-files", 256 * 1024 * 1024)
    ]

    // MARK: Sync Cache Persistence

    func applySyncCacheSnapshot(_ snapshot: OmniaSyncCacheSnapshot) {
        nextBatch = snapshot.nextBatch
        directRoomIDs = Set(snapshot.directRoomIDs)
        accountData = snapshot.accountData

        var restoredRooms: [String: RoomState] = [:]
        restoredRooms.reserveCapacity(snapshot.rooms.count)
        for cached in snapshot.rooms {
            var room = RoomState(roomID: cached.roomID)
            room.name = cached.name
            room.avatarMXC = cached.avatarMXC
            room.isSpace = cached.isSpace
            room.isEncrypted = cached.isEncrypted
            room.bridgeProtocol = cached.bridgeProtocol
            room.bridgeBotID = cached.bridgeBotID
            room.members = cached.members
            room.heroes = cached.heroes
            room.joinedMemberCount = cached.joinedMemberCount
            room.invitedMemberCount = cached.invitedMemberCount
            room.eventsByID = cached.eventsByID
            room.timelineOrder = cached.timelineOrder
            room.redactedEventIDs = cached.redactedEventIDs
            room.reactionsByTarget = cached.reactionsByTarget
            room.reactionTargetByEventID = cached.reactionTargetByEventID
            room.editsByTarget = cached.editsByTarget
            room.notificationCount = cached.notificationCount
            room.highlightCount = cached.highlightCount
            room.isMarkedUnread = cached.isMarkedUnread
            room.isMarkedUnreadLegacy = cached.isMarkedUnreadLegacy ?? false
            room.isPinned = cached.isPinned
            room.isLowPriority = cached.isLowPriority ?? false
            room.fullyReadEventID = cached.fullyReadEventID
            room.lastReadReceiptEventID = cached.lastReadReceiptEventID
            room.lastReadReceiptTs = cached.lastReadReceiptTs
            room.lastActivityTs = cached.lastActivityTs
            room.prevBatch = cached.prevBatch
            restoredRooms[cached.roomID] = room
        }
        rooms = restoredRooms
        pendingInvites = snapshot.invites ?? []
        hasCompletedInitialSync = true
        rebuildChatsAndSelection()
        scheduleNextSnoozeWake()
    }

    private func makeSyncCacheSnapshot() -> OmniaSyncCacheSnapshot? {
        guard let creds = credentials,
              let nextBatch, !nextBatch.isEmpty,
              hasCompletedInitialSync else { return nil }

        let cachedRooms: [OmniaCachedRoomState] = rooms.values.map { room in
            let keptOrder = Array(room.timelineOrder.suffix(Self.maxPersistedEventsPerRoom))
            var keptIDs = Set(keptOrder)
            for id in keptOrder {
                if let replyID = room.eventsByID[id]?.content["m.relates_to"]?["m.in_reply_to"]?["event_id"]?.stringValue {
                    keptIDs.insert(replyID)
                }
            }
            var keptEvents: [String: MatrixRawEvent] = [:]
            keptEvents.reserveCapacity(keptIDs.count)
            for id in keptIDs {
                if let ev = room.eventsByID[id] {
                    keptEvents[id] = ev
                }
            }

            let keptReactions = room.reactionsByTarget.filter { keptIDs.contains($0.key) }
            let keptReactionTargets = room.reactionTargetByEventID.filter { keptIDs.contains($0.value) }
            let keptEdits = room.editsByTarget.filter { keptIDs.contains($0.key) }
            let keptRedactions = room.redactedEventIDs.intersection(keptIDs)

            return OmniaCachedRoomState(
                roomID: room.roomID,
                name: room.name,
                avatarMXC: room.avatarMXC,
                isSpace: room.isSpace,
                isEncrypted: room.isEncrypted,
                bridgeProtocol: room.bridgeProtocol,
                bridgeBotID: room.bridgeBotID,
                members: room.members,
                heroes: room.heroes,
                joinedMemberCount: room.joinedMemberCount,
                invitedMemberCount: room.invitedMemberCount,
                eventsByID: keptEvents,
                timelineOrder: keptOrder,
                redactedEventIDs: keptRedactions,
                reactionsByTarget: keptReactions,
                reactionTargetByEventID: keptReactionTargets,
                editsByTarget: keptEdits,
                notificationCount: room.notificationCount,
                highlightCount: room.highlightCount,
                isMarkedUnread: room.isMarkedUnread,
                isMarkedUnreadLegacy: room.isMarkedUnreadLegacy,
                isPinned: room.isPinned,
                isLowPriority: room.isLowPriority,
                fullyReadEventID: room.fullyReadEventID,
                lastReadReceiptEventID: room.lastReadReceiptEventID,
                lastReadReceiptTs: room.lastReadReceiptTs,
                lastActivityTs: room.lastActivityTs,
                // Not persisted: the cache keeps only the newest few events, so an older token would
                // make pagination skip the events in between. It is re-established from the next sync
                // chunk or the newest `/messages` page.
                prevBatch: nil
            )
        }

        return OmniaSyncCacheSnapshot(
            version: OmniaSyncCacheSnapshot.currentVersion,
            homeserverURL: creds.homeserverURL,
            userID: creds.userID,
            nextBatch: nextBatch,
            directRoomIDs: Array(directRoomIDs),
            accountData: accountData,
            rooms: cachedRooms,
            invites: pendingInvites
        )
    }

    func scheduleSaveSyncCache() {
        // Nearly every sync response asks for a save, and each one rewrites the whole cache. So one save is
        // scheduled at a time and picks up everything that changed while it waited.
        guard saveCacheTask == nil else { return }
        saveCacheTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            guard let self, !Task.isCancelled else { return }
            // Cleared before the snapshot, so a change made while it's being written schedules the next save.
            self.saveCacheTask = nil
            guard let snapshot = self.makeSyncCacheSnapshot() else { return }
            await Task.detached(priority: .utility) {
                if let data = try? JSONEncoder().encode(snapshot) {
                    OmniaKeychain.saveSyncCacheData(data)
                }
            }.value
        }
    }

    func saveSyncCacheNow() {
        saveCacheTask?.cancel()
        saveCacheTask = nil
        guard let snapshot = makeSyncCacheSnapshot(),
              let data = try? JSONEncoder().encode(snapshot) else { return }
        OmniaKeychain.saveSyncCacheData(data)
    }

    // MARK: Avatar & Media Thumbnail Cache (off-main-thread disk I/O and image decoding)

    /// Called when a chat row appears: loads its avatar (every chat, not just the first screenful).
    func loadAvatarIfNeeded(for chat: OmniaChat) {
        requestAvatar(for: chat.avatarMXC)
    }

    func loadAvatarIfNeeded(for invite: OmniaInvite) {
        requestAvatar(for: invite.avatarMXC)
    }

    private func isNegativelyCached(_ mxcURL: String) -> Bool {
        guard let until = failedMXCUntil[mxcURL] else { return false }
        if until > Date() { return true }
        failedMXCUntil.removeValue(forKey: mxcURL)
        return false
    }

    private func markLoadFailed(_ mxcURL: String) {
        if failedMXCUntil.count > 500 {
            let now = Date()
            failedMXCUntil = failedMXCUntil.filter { $0.value > now }
        }
        failedMXCUntil[mxcURL] = Date().addingTimeInterval(failedMXCTTL)
    }

    func requestAvatar(for mxcURL: String?) {
        guard let mxcURL, mxcURL.hasPrefix("mxc://"), let creds = credentials else { return }
        if avatarImages[mxcURL] != nil {
            avatarLRU.touch(mxcURL)
            return
        }
        guard !inFlightAvatars.contains(mxcURL), !isNegativelyCached(mxcURL) else { return }

        inFlightAvatars.insert(mxcURL)

        Task { [weak self] in
            guard let self else { return }
            defer { self.inFlightAvatars.remove(mxcURL) }

            // Disk read and image decode both happen off the main actor.
            let cached = await Task.detached(priority: .utility) { () -> OmniaDecodedImage? in
                guard let data = Self.loadCachedThumbnailDataFromDisk(
                    mxcURL: mxcURL,
                    subfolder: Self.avatarCacheFolder
                ) else { return nil }
                return Self.decodeImage(data, maxPixelSize: 128).map { OmniaDecodedImage(image: $0) }
            }.value

            guard self.isCurrentSession(creds) else { return }
            if let cached {
                self.storeAvatarInMemory(cached.image, for: mxcURL)
                return
            }

            guard let data = await OmniaMatrixService.fetchThumbnailData(
                credentials: creds,
                mxcURL: mxcURL,
                width: 64,
                height: 64,
                method: "crop"
            ) else {
                if self.isCurrentSession(creds) { self.markLoadFailed(mxcURL) }
                return
            }

            let decoded = await Task.detached(priority: .utility) { () -> OmniaDecodedImage? in
                Self.decodeImage(data, maxPixelSize: 128).map { OmniaDecodedImage(image: $0) }
            }.value

            guard self.isCurrentSession(creds) else { return }
            guard let decoded else {
                self.markLoadFailed(mxcURL)
                return
            }

            Task.detached(priority: .utility) {
                Self.saveThumbnailDataToDisk(data: data, mxcURL: mxcURL, subfolder: Self.avatarCacheFolder)
            }
            self.noteDiskWrite()
            self.storeAvatarInMemory(decoded.image, for: mxcURL)
        }
    }

    func requestMediaThumbnail(for mxcURL: String?) {
        guard let mxcURL, mxcURL.hasPrefix("mxc://"), let creds = credentials else { return }
        if mediaImages[mxcURL] != nil {
            mediaLRU.touch(mxcURL)
            return
        }
        guard !inFlightMedia.contains(mxcURL), !isNegativelyCached(mxcURL) else { return }

        inFlightMedia.insert(mxcURL)

        Task { [weak self] in
            guard let self else { return }
            defer { self.inFlightMedia.remove(mxcURL) }

            let cached = await Task.detached(priority: .utility) { () -> OmniaDecodedImage? in
                guard let data = Self.loadCachedThumbnailDataFromDisk(
                    mxcURL: mxcURL,
                    subfolder: Self.mediaCacheFolder
                ) else { return nil }
                return Self.decodeImage(data, maxPixelSize: 560).map { OmniaDecodedImage(image: $0) }
            }.value

            guard self.isCurrentSession(creds) else { return }
            if let cached {
                self.storeMediaInMemory(cached.image, for: mxcURL)
                return
            }

            guard let data = await OmniaMatrixService.fetchThumbnailData(
                credentials: creds,
                mxcURL: mxcURL,
                width: 260,
                height: 160,
                method: "scale"
            ) else {
                if self.isCurrentSession(creds) { self.markLoadFailed(mxcURL) }
                return
            }

            let decoded = await Task.detached(priority: .utility) { () -> OmniaDecodedImage? in
                Self.decodeImage(data, maxPixelSize: 560).map { OmniaDecodedImage(image: $0) }
            }.value

            guard self.isCurrentSession(creds) else { return }
            guard let decoded else {
                self.markLoadFailed(mxcURL)
                return
            }

            Task.detached(priority: .utility) {
                Self.saveThumbnailDataToDisk(data: data, mxcURL: mxcURL, subfolder: Self.mediaCacheFolder)
            }
            self.noteDiskWrite()
            self.storeMediaInMemory(decoded.image, for: mxcURL)
        }
    }

    /// Evicts the least recently used images once the cap is reached.
    private func storeAvatarInMemory(_ image: NSImage, for mxcURL: String) {
        while avatarImages.count >= maxCachedAvatars, let victim = avatarLRU.leastRecentlyUsed() {
            avatarImages.removeValue(forKey: victim)
            avatarLRU.remove(victim)
        }
        avatarLRU.touch(mxcURL)
        avatarImages[mxcURL] = image
    }

    private func storeMediaInMemory(_ image: NSImage, for mxcURL: String) {
        while mediaImages.count >= maxCachedMedia, let victim = mediaLRU.leastRecentlyUsed() {
            mediaImages.removeValue(forKey: victim)
            mediaLRU.remove(victim)
        }
        mediaLRU.touch(mxcURL)
        mediaImages[mxcURL] = image
    }

    // MARK: Full media (lightbox, playback, open)

    /// Downloads the full media file (once; later calls reuse the cached copy) and returns its local URL.
    func downloadMediaFile(mxc: String, fileName: String?) async -> URL? {
        guard mxc.hasPrefix("mxc://"), let creds = credentials,
              let destination = Self.mediaFileDiskURL(for: mxc, fileName: fileName) else { return nil }
        if let running = inFlightDownloads[mxc] {
            return await running.value
        }

        let task = Task<URL?, Never> { [weak self] in
            let exists = await Task.detached(priority: .utility) { () -> Bool in
                guard FileManager.default.fileExists(atPath: destination.path) else { return false }
                // Refresh the modification date so pruning evicts the least recently used files first.
                try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: destination.path)
                return true
            }.value
            if exists { return destination }

            let downloaded = await OmniaMatrixService.downloadMediaFile(
                credentials: creds,
                mxcURL: mxc,
                destination: destination
            )
            guard downloaded, let self, self.isCurrentSession(creds) else { return nil }
            self.noteDiskWrite()
            return destination
        }
        inFlightDownloads[mxc] = task
        let result = await task.value
        inFlightDownloads.removeValue(forKey: mxc)
        return result
    }

    /// The full-size image for the lightbox (downloaded, then decoded off the main actor).
    func loadFullImage(mxc: String, fileName: String?) async -> NSImage? {
        guard let url = await downloadMediaFile(mxc: mxc, fileName: fileName) else { return nil }
        let decoded = await Task.detached(priority: .userInitiated) { () -> OmniaDecodedImage? in
            guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
            return Self.decodeImage(data, maxPixelSize: 2400).map { OmniaDecodedImage(image: $0) }
        }.value
        return decoded?.image
    }

    /// Downloads a media file and opens it in the default app (video, audio, documents...).
    func openMediaExternally(mxc: String, fileName: String?) async {
        guard let url = await downloadMediaFile(mxc: mxc, fileName: fileName) else {
            showSendError("Couldn't download the file")
            return
        }
        NSWorkspace.shared.open(url)
    }

    // MARK: Disk cache helpers

    private func noteDiskWrite() {
        diskWritesSincePrune += 1
        guard diskWritesSincePrune >= 40 else { return }
        diskWritesSincePrune = 0
        Task.detached(priority: .background) {
            Self.pruneDiskCaches()
        }
    }

    /// Decodes (and downsamples) image data. Pixel decoding happens here, not lazily on the main thread at draw time.
    private nonisolated static func decodeImage(_ data: Data, maxPixelSize: Int) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }

    private nonisolated static func cacheRootURL() -> URL? {
        _ = legacyCacheMigration
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("com.orvoss.dieuthyno", isDirectory: true)
    }

    /// Moves a cache left by an older build (`Caches/com.theboredteam.boringNotch`) to the new
    /// location once per launch, only when the new folder doesn't exist yet. The cache is
    /// rebuildable, so a failed move is harmless.
    private nonisolated static let legacyCacheMigration: Void = {
        let fm = FileManager.default
        guard let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first else { return }
        let legacy = caches.appendingPathComponent("com.theboredteam.boringNotch", isDirectory: true)
        let current = caches.appendingPathComponent("com.orvoss.dieuthyno", isDirectory: true)
        guard fm.fileExists(atPath: legacy.path), !fm.fileExists(atPath: current.path) else { return }
        do {
            try fm.moveItem(at: legacy, to: current)
            DieuthynoLog.persistence.info("Migrated omnia cache to Caches/com.orvoss.dieuthyno")
        } catch {
            DieuthynoLog.persistence.error("omnia cache migration failed: \(error.localizedDescription, privacy: .public)")
        }
    }()

    private nonisolated static func stableHash(_ string: String) -> String {
        // Stable FNV-1a 64-bit filename hash
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in string.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return String(format: "%016llx", hash)
    }

    private nonisolated static func thumbnailDiskURL(for mxcURL: String, subfolder: String, createDir: Bool) -> URL? {
        guard let root = cacheRootURL() else { return nil }
        let dir = root.appendingPathComponent(subfolder, isDirectory: true)
        if createDir {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir.appendingPathComponent(stableHash(mxcURL) + ".img")
    }

    /// `omnia-files/<hash>.<ext>`: the extension (from the file name) lets the default app open it.
    private nonisolated static func mediaFileDiskURL(for mxcURL: String, fileName: String?) -> URL? {
        guard let root = cacheRootURL() else { return nil }
        let dir = root.appendingPathComponent(filesCacheFolder, isDirectory: true)
        var ext = "bin"
        if let fileName {
            let candidate = (fileName as NSString).pathExtension.lowercased()
            if !candidate.isEmpty, candidate.count <= 8, candidate.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) {
                ext = candidate
            }
        }
        return dir.appendingPathComponent(stableHash(mxcURL) + "." + ext)
    }

    private nonisolated static func loadCachedThumbnailDataFromDisk(mxcURL: String, subfolder: String) -> Data? {
        guard let url = thumbnailDiskURL(for: mxcURL, subfolder: subfolder, createDir: false) else { return nil }
        return try? Data(contentsOf: url)
    }

    private nonisolated static func saveThumbnailDataToDisk(data: Data, mxcURL: String, subfolder: String) {
        guard let url = thumbnailDiskURL(for: mxcURL, subfolder: subfolder, createDir: true) else { return }
        try? data.write(to: url, options: .atomic)
    }

    /// Deletes the oldest cached files until each cache folder is within its size budget.
    nonisolated static func pruneDiskCaches() {
        guard let root = cacheRootURL() else { return }
        for budget in diskCacheBudgets {
            pruneDirectory(root.appendingPathComponent(budget.folder, isDirectory: true), maxBytes: budget.maxBytes)
        }
    }

    private nonisolated static func pruneDirectory(_ directory: URL, maxBytes: Int64) {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        var entries: [(url: URL, date: Date, size: Int64)] = []
        var total: Int64 = 0
        for url in urls {
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            let size = Int64(values?.fileSize ?? 0)
            entries.append((url, values?.contentModificationDate ?? Date.distantPast, size))
            total += size
        }
        guard total > maxBytes else { return }

        entries.sort { $0.date < $1.date }
        for entry in entries {
            if total <= maxBytes { break }
            if (try? fm.removeItem(at: entry.url)) != nil {
                total -= entry.size
            }
        }
    }

    /// Removes every cached avatar, thumbnail, downloaded file and pasted-image temp file (sign-out).
    nonisolated static func purgeDiskCaches() {
        let fm = FileManager.default
        if let root = cacheRootURL() {
            for folder in [avatarCacheFolder, mediaCacheFolder, filesCacheFolder] {
                try? fm.removeItem(at: root.appendingPathComponent(folder, isDirectory: true))
            }
        }
        let tempDir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        if let files = try? fm.contentsOfDirectory(at: tempDir, includingPropertiesForKeys: nil) {
            for file in files where file.lastPathComponent.hasPrefix("omnia-paste-") {
                try? fm.removeItem(at: file)
            }
        }
    }
}
