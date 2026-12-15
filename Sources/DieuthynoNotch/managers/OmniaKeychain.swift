//
//  OmniaKeychain.swift
//  boringNotch
//
//  Stores the omnia session (homeserver, user, device and access token) and
//  lightweight sync cache in 0600 files under ~/Library/Application Support/dieuthyno/
//  so ad-hoc CI builds never trigger Login Keychain password prompts on update.
//

import Foundation
import DieuthynoCore

/// One-time, lossless copy of private files from the legacy `Application Support/boringNotch`
/// folder into `Application Support/dieuthyno`. The legacy file is left in place (so a downgrade
/// still finds its data); callers that delete a file must also call `removeLegacyFile(named:)`
/// so a deleted session/key is never resurrected by a later migration.
enum LegacyStorageMigration {
    nonisolated static var legacyDirectoryURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("boringNotch", isDirectory: true)
    }

    /// Copies `<legacy dir>/<destURL.lastPathComponent>` to `destURL` when the destination
    /// doesn't exist yet. The copy is atomic (temp file + move) and the file ends up `0600`.
    nonisolated static func migrateFileIfNeeded(to destURL: URL) {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: destURL.path),
              let legacyURL = legacyDirectoryURL?
                .appendingPathComponent(destURL.lastPathComponent, isDirectory: false),
              fm.fileExists(atPath: legacyURL.path),
              let data = try? Data(contentsOf: legacyURL) else { return }

        let dir = destURL.deletingLastPathComponent()
        do {
            try fm.createDirectory(
                at: dir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: NSNumber(value: 0o700)]
            )
            try? fm.setAttributes([.posixPermissions: NSNumber(value: 0o700)], ofItemAtPath: dir.path)

            let tempURL = dir.appendingPathComponent(
                ".\(destURL.lastPathComponent).\(UUID().uuidString).migrate.tmp",
                isDirectory: false
            )
            guard fm.createFile(
                atPath: tempURL.path,
                contents: data,
                attributes: [.posixPermissions: NSNumber(value: 0o600)]
            ) else {
                DieuthynoLog.persistence.error("Legacy migration failed to stage \(destURL.lastPathComponent, privacy: .public)")
                return
            }
            do {
                try fm.moveItem(at: tempURL, to: destURL)
            } catch {
                try? fm.removeItem(at: tempURL)
                // Another writer created the destination first: nothing to migrate.
                if !fm.fileExists(atPath: destURL.path) { throw error }
                return
            }
            try? fm.setAttributes([.posixPermissions: NSNumber(value: 0o600)], ofItemAtPath: destURL.path)
            var excluded = URLResourceValues()
            excluded.isExcludedFromBackup = true
            var dirURL = dir
            try? dirURL.setResourceValues(excluded)
            var fileURL = destURL
            try? fileURL.setResourceValues(excluded)
            DieuthynoLog.persistence.info("Migrated legacy \(destURL.lastPathComponent, privacy: .public) to Application Support/dieuthyno")
        } catch {
            DieuthynoLog.persistence.error("Legacy migration of \(destURL.lastPathComponent, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Removes the legacy copy of `name`, so deleting a file can't be undone by a later migration.
    nonisolated static func removeLegacyFile(named name: String) {
        guard let url = legacyDirectoryURL?.appendingPathComponent(name, isDirectory: false) else { return }
        try? FileManager.default.removeItem(at: url)
    }
}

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
            .appendingPathComponent("dieuthyno", isDirectory: true)
    }

    private nonisolated static let sessionFileName = "omnia-session.json"
    private nonisolated static let syncCacheFileName = "omnia-sync-cache.json"

    private nonisolated static var sessionFileURL: URL? {
        directoryURL?.appendingPathComponent(sessionFileName, isDirectory: false)
    }

    private nonisolated static var syncCacheFileURL: URL? {
        directoryURL?.appendingPathComponent(syncCacheFileName, isDirectory: false)
    }

    /// The saved session, or `nil` when there is none (or it can't be read).
    nonisolated static func load() -> OmniaCredentials? {
        guard let url = sessionFileURL else { return nil }
        LegacyStorageMigration.migrateFileIfNeeded(to: url)
        guard let data = try? Data(contentsOf: url) else { return nil }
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
        LegacyStorageMigration.removeLegacyFile(named: sessionFileName)
    }

    // MARK: - Sync Cache Storage

    nonisolated static func loadSyncCacheData() -> Data? {
        guard let url = syncCacheFileURL else { return nil }
        LegacyStorageMigration.migrateFileIfNeeded(to: url)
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
        LegacyStorageMigration.removeLegacyFile(named: syncCacheFileName)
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
