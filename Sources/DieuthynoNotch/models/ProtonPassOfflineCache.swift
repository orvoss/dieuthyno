//
//  ProtonPassOfflineCache.swift
//  boringNotch
//
//  Non-secret offline vault index persisted at `Application Support/dieuthyno/proton-pass-cache.json`.
//

import Foundation

// MARK: - Offline Vault Index Cache (Non-Secret Metadata Only)

/// Serialized snapshot of vault and item metadata kept on disk so the Proton Pass tab opens immediately
/// and refreshes in the background. Only non-secret fields (titles, usernames, emails, URLs, flags) are
/// stored; passwords, TOTP seeds, note bodies, card numbers, CVVs and private keys are never persisted.
struct ProtonPassOfflineCacheSnapshot: Codable, Equatable, Sendable {
    static let currentVersion = 1

    struct CachedVault: Codable, Equatable, Sendable {
        let shareId: String
        let name: String
        let itemCount: Int?
        let lastUpdated: Date?

        init(_ vault: ProtonPassVault) {
            self.shareId = vault.shareId
            self.name = vault.name
            self.itemCount = vault.itemCount
            self.lastUpdated = vault.lastUpdated
        }

        func toVault() -> ProtonPassVault {
            ProtonPassVault(
                shareId: shareId,
                name: name,
                itemCount: itemCount,
                lastUpdated: lastUpdated
            )
        }
    }

    struct CachedItem: Codable, Equatable, Sendable {
        let shareId: String
        let itemId: String
        let title: String
        let type: ProtonPassItemType
        let vaultName: String
        let username: String?
        let email: String?
        let urls: [String]
        let hasTotp: Bool
        let hasPassword: Bool
        let hasNote: Bool
        let summary: String?
        let searchBlob: String
        let modifiedAt: Date?
        let pinned: Bool
        let sharedWithMe: Bool
        let isFavorite: Bool
        let hasPasskey: Bool
        let attachmentCount: Int

        init(_ item: ProtonPassItem) {
            self.shareId = item.shareId
            self.itemId = item.itemId
            self.title = item.title
            self.type = item.type
            self.vaultName = item.vaultName
            self.username = item.username
            self.email = item.email
            self.urls = item.urls
            self.hasTotp = item.hasTotp
            self.hasPassword = item.hasPassword
            self.hasNote = item.hasNote
            self.summary = item.summary
            self.searchBlob = item.searchBlob
            self.modifiedAt = item.modifiedAt
            self.pinned = item.pinned
            self.sharedWithMe = item.sharedWithMe
            self.isFavorite = item.isFavorite
            self.hasPasskey = item.hasPasskey
            self.attachmentCount = item.attachmentCount
        }

        func toItem() -> ProtonPassItem {
            ProtonPassItem(
                shareId: shareId,
                itemId: itemId,
                title: title,
                type: type,
                vaultName: vaultName,
                username: username,
                email: email,
                urls: urls,
                hasTotp: hasTotp,
                hasPassword: hasPassword,
                hasNote: hasNote,
                summary: summary,
                searchBlob: searchBlob,
                modifiedAt: modifiedAt,
                pinned: pinned,
                sharedWithMe: sharedWithMe,
                isFavorite: isFavorite,
                hasPasskey: hasPasskey,
                attachmentCount: attachmentCount
            )
        }
    }

    let version: Int
    let savedAt: Date
    let accountEmail: String?
    let vaults: [CachedVault]
    let items: [CachedItem]

    init(
        version: Int = ProtonPassOfflineCacheSnapshot.currentVersion,
        savedAt: Date,
        accountEmail: String?,
        vaults: [ProtonPassVault],
        items: [ProtonPassItem]
    ) {
        self.version = version
        self.savedAt = savedAt
        self.accountEmail = accountEmail
        self.vaults = vaults.map(CachedVault.init)
        self.items = items.map(CachedItem.init)
    }

    func toVaults() -> [ProtonPassVault] {
        vaults.map { $0.toVault() }
    }

    func toItems() -> [ProtonPassItem] {
        items.map { $0.toItem() }
    }
}

/// Persists `ProtonPassOfflineCacheSnapshot` in a `0600` file under
/// `~/Library/Application Support/dieuthyno/proton-pass-cache.json`, excluded from backups.
/// All async operations serialize through a single FIFO queue so a delete can never race an older save.
/// A cache left by an older build in `Application Support/boringNotch` is copied over once on first load.
enum ProtonPassOfflineCacheStore {
    private static let ioQueue = DispatchQueue(label: "com.orvoss.dieuthyno.protonpass.cache-io", qos: .utility)
    private static let fileName = "proton-pass-cache.json"

    static var defaultFileURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("dieuthyno", isDirectory: true)
            .appendingPathComponent(fileName, isDirectory: false)
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }

    static func load(from fileURL: URL? = nil) -> ProtonPassOfflineCacheSnapshot? {
        if fileURL == nil, let defaultURL = defaultFileURL {
            LegacyStorageMigration.migrateFileIfNeeded(to: defaultURL)
        }
        guard let url = fileURL ?? defaultFileURL,
              let data = try? Data(contentsOf: url),
              let snapshot = try? makeDecoder().decode(ProtonPassOfflineCacheSnapshot.self, from: data),
              snapshot.version == ProtonPassOfflineCacheSnapshot.currentVersion else {
            return nil
        }
        return snapshot
    }

    @discardableResult
    static func save(_ snapshot: ProtonPassOfflineCacheSnapshot, to fileURL: URL? = nil) -> Bool {
        guard let destURL = fileURL ?? defaultFileURL,
              let data = try? makeEncoder().encode(snapshot) else {
            return false
        }
        return writePrivateFile(data, to: destURL)
    }

    static func delete(at fileURL: URL? = nil) {
        guard let url = fileURL ?? defaultFileURL else { return }
        try? FileManager.default.removeItem(at: url)
        if fileURL == nil {
            LegacyStorageMigration.removeLegacyFile(named: fileName)
        }
    }

    static func loadAsync(from fileURL: URL? = nil) async -> ProtonPassOfflineCacheSnapshot? {
        await withCheckedContinuation { continuation in
            ioQueue.async {
                continuation.resume(returning: load(from: fileURL))
            }
        }
    }

    static func enqueueSave(_ snapshot: ProtonPassOfflineCacheSnapshot, to fileURL: URL? = nil) {
        ioQueue.async {
            _ = save(snapshot, to: fileURL)
        }
    }

    static func enqueueDelete(at fileURL: URL? = nil) {
        ioQueue.async {
            delete(at: fileURL)
        }
    }

    private static func writePrivateFile(_ data: Data, to destURL: URL) -> Bool {
        let dir = destURL.deletingLastPathComponent()
        let fm = FileManager.default
        do {
            try fm.createDirectory(
                at: dir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: NSNumber(value: 0o700)]
            )
        } catch {
            return false
        }
        try? fm.setAttributes([.posixPermissions: NSNumber(value: 0o700)], ofItemAtPath: dir.path)
        excludeFromBackup(dir)

        let tempURL = dir.appendingPathComponent(".\(destURL.lastPathComponent).\(UUID().uuidString).tmp", isDirectory: false)
        guard fm.createFile(
            atPath: tempURL.path,
            contents: data,
            attributes: [.posixPermissions: NSNumber(value: 0o600)]
        ) else {
            return false
        }

        do {
            if fm.fileExists(atPath: destURL.path) {
                _ = try fm.replaceItemAt(destURL, withItemAt: tempURL)
            } else {
                try fm.moveItem(at: tempURL, to: destURL)
            }
            try? fm.setAttributes([.posixPermissions: NSNumber(value: 0o600)], ofItemAtPath: destURL.path)
            excludeFromBackup(destURL)
            return true
        } catch {
            try? fm.removeItem(at: tempURL)
            return false
        }
    }

    private static func excludeFromBackup(_ url: URL) {
        var target = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? target.setResourceValues(values)
    }
}
