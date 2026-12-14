//
//  OmniaKeychain.swift
//  boringNotch
//
//  Stores the omnia session (homeserver, user, device and access token) and
//  lightweight sync cache in 0600 files under ~/Library/Application Support/boringNotch/
//  so ad-hoc CI builds never trigger Login Keychain password prompts on update.
//

import Foundation

enum OmniaKeychain {
    enum StorageError: LocalizedError {
        case unavailableDirectory
        case writeFailed

        var errorDescription: String? {
            switch self {
            case .unavailableDirectory:
                return "Unable to locate Application Support directory"
            case .writeFailed:
                return "Unable to save omnia session file"
            }
        }
    }

    private nonisolated static var directoryURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("boringNotch", isDirectory: true)
    }

    private nonisolated static var sessionFileURL: URL? {
        directoryURL?.appendingPathComponent("omnia-session.json", isDirectory: false)
    }

    private nonisolated static var syncCacheFileURL: URL? {
        directoryURL?.appendingPathComponent("omnia-sync-cache.json", isDirectory: false)
    }

    /// The saved session, or `nil` when there is none (or it can't be read).
    nonisolated static func load() -> OmniaCredentials? {
        guard let url = sessionFileURL,
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(OmniaCredentials.self, from: data)
    }

    /// Saves the session atomically with `0600` permissions, replacing any earlier one.
    nonisolated static func save(_ credentials: OmniaCredentials) throws {
        guard let destURL = sessionFileURL else {
            throw StorageError.unavailableDirectory
        }
        let data = try JSONEncoder().encode(credentials)
        try writePrivateFile(data, to: destURL)
    }

    /// Removes the saved session.
    nonisolated static func delete() {
        if let url = sessionFileURL {
            try? FileManager.default.removeItem(at: url)
        }
    }

    // MARK: - Sync Cache Storage

    nonisolated static func loadSyncCacheData() -> Data? {
        guard let url = syncCacheFileURL else { return nil }
        return try? Data(contentsOf: url)
    }

    nonisolated static func saveSyncCacheData(_ data: Data) {
        guard let destURL = syncCacheFileURL else { return }
        try? writePrivateFile(data, to: destURL)
    }

    nonisolated static func deleteSyncCache() {
        if let url = syncCacheFileURL {
            try? FileManager.default.removeItem(at: url)
        }
    }

    // MARK: - Private Atomic 0600 Write

    private nonisolated static func writePrivateFile(_ data: Data, to destURL: URL) throws {
        let dir = destURL.deletingLastPathComponent()
        let fm = FileManager.default
        try fm.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: NSNumber(value: 0o700)]
        )
        try? fm.setAttributes([.posixPermissions: NSNumber(value: 0o700)], ofItemAtPath: dir.path)
        excludeFromBackup(dir)

        let tempURL = dir.appendingPathComponent(".\(destURL.lastPathComponent).\(UUID().uuidString).tmp", isDirectory: false)
        guard fm.createFile(
            atPath: tempURL.path,
            contents: data,
            attributes: [.posixPermissions: NSNumber(value: 0o600)]
        ) else {
            throw StorageError.writeFailed
        }

        do {
            if fm.fileExists(atPath: destURL.path) {
                _ = try fm.replaceItemAt(destURL, withItemAt: tempURL)
            } else {
                try fm.moveItem(at: tempURL, to: destURL)
            }
            try? fm.setAttributes([.posixPermissions: NSNumber(value: 0o600)], ofItemAtPath: destURL.path)
            // Replacing an item can drop its resource values, so set the flag again on the final file.
            excludeFromBackup(destURL)
        } catch {
            try? fm.removeItem(at: tempURL)
            throw error
        }
    }

    /// Keeps the session and sync cache out of Time Machine and other backups (best effort).
    private nonisolated static func excludeFromBackup(_ url: URL) {
        var target = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? target.setResourceValues(values)
    }
}
