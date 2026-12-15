//
//  ShelfPersistenceService.swift
//  boringNotch
//
//  Created by Alexander on 2025-09-24.
//

import Foundation

// Access model types
@_exported import struct Foundation.URL
import OSLog
import DieuthynoCore


final class ShelfPersistenceService {
    static let shared = ShelfPersistenceService()

    private let fileURL: URL
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    private convenience init() {
        let fm = FileManager.default
        let support = (try? fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? fm.temporaryDirectory
        self.init(
            fileURL: support
                .appendingPathComponent("dieuthyno", isDirectory: true)
                .appendingPathComponent("Shelf", isDirectory: true)
                .appendingPathComponent("notch-items.json", isDirectory: false),
            legacyFileURL: support
                .appendingPathComponent("boringNotch", isDirectory: true)
                .appendingPathComponent("Shelf", isDirectory: true)
                .appendingPathComponent("items.json", isDirectory: false)
        )
    }

    /// - Parameters:
    ///   - fileURL: Where the notch shelf is persisted (`dieuthyno/Shelf/notch-items.json` by default).
    ///   - legacyFileURL: Pre-rename `boringNotch/Shelf/items.json`. If `fileURL` does not exist yet, this file is
    ///     copied byte-for-byte to `fileURL` once, so rich items (`.text`, `.link`, `.file` bookmarks) survive
    ///     unchanged. The legacy file is left in place as a backup.
    init(fileURL: URL, legacyFileURL: URL? = nil) {
        self.fileURL = fileURL
        encoder.outputFormatting = [.prettyPrinted]
        decoder.dateDecodingStrategy = .iso8601
        encoder.dateEncodingStrategy = .iso8601

        let fm = FileManager.default
        try? fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        migrateLegacyFileIfNeeded(from: legacyFileURL, fileManager: fm)
    }

    private func migrateLegacyFileIfNeeded(from legacyFileURL: URL?, fileManager fm: FileManager) {
        guard let legacyFileURL,
              !fm.fileExists(atPath: fileURL.path),
              fm.fileExists(atPath: legacyFileURL.path)
        else { return }
        do {
            try fm.copyItem(at: legacyFileURL, to: fileURL)
            DieuthynoLog.shelf.info("Migrated notch shelf from \(legacyFileURL.path, privacy: .public) to \(self.fileURL.path, privacy: .public)")
        } catch {
            DieuthynoLog.shelf.error("Failed to migrate legacy notch shelf: \(error.localizedDescription, privacy: .public)")
        }
    }

    func load() -> [ShelfItem] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        
        // Try to decode as array first (normal case)
        if let items = try? decoder.decode([ShelfItem].self, from: data) {
            return items
        }
        
        // If array decoding fails, try to decode individual items
        do {
            // Parse as JSON array to get individual item data
            guard let jsonArray = try JSONSerialization.jsonObject(with: data) as? [Any] else {
                DieuthynoLog.notch.warning("Shelf persistence file is not a valid JSON array")
                return []
            }
            
            var validItems: [ShelfItem] = []
            var failedCount = 0
            
            for (index, jsonItem) in jsonArray.enumerated() {
                do {
                    let itemData = try JSONSerialization.data(withJSONObject: jsonItem)
                    let item = try decoder.decode(ShelfItem.self, from: itemData)
                    validItems.append(item)
                } catch {
                    failedCount += 1
                    DieuthynoLog.notch.error("Failed to decode shelf item at index \(index): \(error.localizedDescription, privacy: .public)")
                }
            }
            
            if failedCount > 0 {
                DieuthynoLog.notch.info("Successfully loaded \(validItems.count) shelf items, discarded \(failedCount) corrupted items")
            }
            
            return validItems
        } catch {
            DieuthynoLog.notch.error("Failed to parse shelf persistence file: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    func save(_ items: [ShelfItem]) {
        do {
            let data = try encoder.encode(items)
            try data.write(to: fileURL, options: Data.WritingOptions.atomic)
        } catch {
            DieuthynoLog.notch.error("Failed to save shelf items: \(error.localizedDescription, privacy: .public)")
        }
    }
}
