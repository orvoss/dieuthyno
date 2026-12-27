//
//  MaccySQLiteReader.swift
//  boringNotch
//
//  Read-only SQLite reader for Maccy's SwiftData / CoreData Storage.sqlite database.
//

import Foundation
import SQLite3

struct MaccySQLiteReader: Sendable {
    /// Mac App Store sandboxed container path (Maccy 2.x)
    static func appStoreDatabaseURL(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        homeDirectory
            .appendingPathComponent("Library/Containers/org.p0deje.Maccy/Data/Library/Application Support/Maccy/Storage.sqlite")
    }

    /// Direct download / Homebrew non-sandboxed path (Maccy 2.x)
    static func directDatabaseURL(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        homeDirectory
            .appendingPathComponent("Library/Application Support/Maccy/Storage.sqlite")
    }

    /// Resolves the best available Maccy SQLite database path.
    /// Priority: explicit custom path -> most recently modified between Mac App Store and Direct installs.
    static func resolveDatabaseLocation(
        customPath: String? = nil,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> (url: URL, source: MaccyDatabaseSource)? {
        let fm = FileManager.default

        if let rawCustom = customPath?.trimmingCharacters(in: .whitespacesAndNewlines), !rawCustom.isEmpty {
            let expanded = (rawCustom as NSString).expandingTildeInPath
            let url = URL(fileURLWithPath: expanded)
            if fm.fileExists(atPath: url.path) {
                return (url, .custom)
            }
        }

        let candidates: [(URL, MaccyDatabaseSource)] = [
            (appStoreDatabaseURL(homeDirectory: homeDirectory), .appStore),
            (directDatabaseURL(homeDirectory: homeDirectory), .direct),
        ]

        let existing = candidates.filter { fm.fileExists(atPath: $0.0.path) }
        guard !existing.isEmpty else { return nil }
        if existing.count == 1 {
            return existing[0]
        }

        // If both App Store and Direct databases exist, prefer the one most recently written (including WAL).
        return existing.max { lhs, rhs in
            effectiveModificationDate(for: lhs.0) < effectiveModificationDate(for: rhs.0)
        }
    }

    /// Returns the newest modification date across `Storage.sqlite` and `Storage.sqlite-wal`.
    static func effectiveModificationDate(for dbURL: URL) -> Date {
        let fm = FileManager.default
        let walURL = URL(fileURLWithPath: dbURL.path + "-wal")
        let dbDate = (try? fm.attributesOfItem(atPath: dbURL.path)[.modificationDate] as? Date) ?? .distantPast
        let walDate = (try? fm.attributesOfItem(atPath: walURL.path)[.modificationDate] as? Date) ?? .distantPast
        return max(dbDate, walDate)
    }

    /// Maximum single content blob size loaded into memory (16 MB) to prevent memory spikes from huge raw images.
    private static let maxBlobBytes = 16 * 1024 * 1024

    /// Reads the most recent `limit` clipboard history items, plus all pinned ones, from a Maccy SQLite database in read-only mode.
    static func loadItems(from url: URL, limit: Int = 200) throws -> [MaccyClipboardItem] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else {
            throw MaccyDatabaseError.notFound
        }
        guard fm.isReadableFile(atPath: url.path) else {
            throw MaccyDatabaseError.permissionDenied(path: url.path)
        }

        var db: OpaquePointer?
        let openResult = sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil)
        guard openResult == SQLITE_OK, let db else {
            let msg = db.flatMap { sqlite3_errmsg($0) }.map { String(cString: $0) } ?? "Unknown error"
            if let db { sqlite3_close(db) }
            if openResult == SQLITE_PERM || openResult == SQLITE_CANTOPEN {
                throw MaccyDatabaseError.permissionDenied(path: url.path)
            }
            throw MaccyDatabaseError.openFailed(path: url.path, code: openResult, message: msg)
        }
        defer { sqlite3_close(db) }

        sqlite3_busy_timeout(db, 500)

        let itemColumns = tableColumns(in: db, table: "ZHISTORYITEM")
        guard !itemColumns.isEmpty else {
            throw MaccyDatabaseError.queryFailed(message: "ZHISTORYITEM table not found in database.")
        }

        let hasApplication = itemColumns.contains("ZAPPLICATION")
        let hasFirstCopied = itemColumns.contains("ZFIRSTCOPIEDAT")
        let hasLastCopied = itemColumns.contains("ZLASTCOPIEDAT")
        let hasTitle = itemColumns.contains("ZTITLE")
        let hasNumberOfCopies = itemColumns.contains("ZNUMBEROFCOPIES")
        let pinColumn: String? = itemColumns.contains("ZPIN")
            ? "ZPIN"
            : (itemColumns.contains("ZPINNED") ? "ZPINNED" : nil)

        let selectCols = [
            "Z_PK",
            hasTitle ? "ZTITLE" : "NULL",
            hasApplication ? "ZAPPLICATION" : "NULL",
            hasFirstCopied ? "ZFIRSTCOPIEDAT" : "0",
            hasLastCopied ? "ZLASTCOPIEDAT" : "0",
            pinColumn ?? "NULL",
            hasNumberOfCopies ? "ZNUMBEROFCOPIES" : "1",
        ].joined(separator: ", ")

        let orderCol = hasLastCopied ? "ZLASTCOPIEDAT" : "Z_PK"
        let clampedLimit = max(1, min(limit, 1000))
        // Pinned items are loaded however old they are.
        let pinnedClause = pinColumn.map { " OR (\($0) IS NOT NULL AND \($0) != 0 AND \($0) != '')" } ?? ""
        let recentSQL = "SELECT Z_PK FROM ZHISTORYITEM ORDER BY \(orderCol) DESC LIMIT \(clampedLimit)"
        let itemSQL = "SELECT \(selectCols) FROM ZHISTORYITEM WHERE Z_PK IN (\(recentSQL))\(pinnedClause) ORDER BY \(orderCol) DESC;"

        struct RawItem {
            let pk: Int64
            let title: String
            let app: String?
            let firstCopied: Date
            let lastCopied: Date
            let pin: String?
            let copies: Int
        }

        var rawItems: [RawItem] = []
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, itemSQL, -1, &stmt, nil) == SQLITE_OK, let itemStmt = stmt else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw MaccyDatabaseError.queryFailed(message: msg)
        }
        defer { sqlite3_finalize(itemStmt) }

        while sqlite3_step(itemStmt) == SQLITE_ROW {
            let pk = sqlite3_column_int64(itemStmt, 0)
            let title = columnString(itemStmt, index: 1) ?? ""
            let app = columnString(itemStmt, index: 2)
            let firstRef = sqlite3_column_double(itemStmt, 3)
            let lastRef = sqlite3_column_double(itemStmt, 4)

            let pin: String?
            switch sqlite3_column_type(itemStmt, 5) {
            case SQLITE_TEXT:
                pin = columnString(itemStmt, index: 5)
            case SQLITE_INTEGER:
                pin = sqlite3_column_int64(itemStmt, 5) != 0 ? "1" : nil
            default:
                pin = nil
            }

            let copies = Int(sqlite3_column_int64(itemStmt, 6))
            rawItems.append(
                RawItem(
                    pk: pk,
                    title: title,
                    app: app,
                    firstCopied: Date(timeIntervalSinceReferenceDate: firstRef),
                    lastCopied: Date(timeIntervalSinceReferenceDate: lastRef),
                    pin: pin,
                    copies: max(1, copies)
                )
            )
        }

        guard !rawItems.isEmpty else { return [] }

        let contentsByItem = loadContents(in: db, forItemPKs: rawItems.map(\.pk))

        return rawItems.map { raw in
            MaccyClipboardItem(
                id: raw.pk,
                title: raw.title,
                applicationBundleID: raw.app,
                firstCopiedAt: raw.firstCopied,
                lastCopiedAt: raw.lastCopied,
                pin: raw.pin,
                numberOfCopies: raw.copies,
                contents: contentsByItem[raw.pk] ?? []
            )
        }
    }

    private static func loadContents(in db: OpaquePointer, forItemPKs pks: [Int64]) -> [Int64: [MaccyContent]] {
        let contentColumns = tableColumns(in: db, table: "ZHISTORYITEMCONTENT")
        guard contentColumns.contains("ZITEM"),
              contentColumns.contains("ZTYPE"),
              contentColumns.contains("ZVALUE") else {
            return [:]
        }

        let idList = pks.map(String.init).joined(separator: ",")
        let sql = "SELECT ZITEM, ZTYPE, ZVALUE FROM ZHISTORYITEMCONTENT WHERE ZITEM IN (\(idList));"

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let contentStmt = stmt else {
            return [:]
        }
        defer { sqlite3_finalize(contentStmt) }

        var grouped: [Int64: [MaccyContent]] = [:]
        while sqlite3_step(contentStmt) == SQLITE_ROW {
            let itemID = sqlite3_column_int64(contentStmt, 0)
            guard let type = columnString(contentStmt, index: 1), !type.isEmpty else { continue }
            let byteCount = Int(sqlite3_column_bytes(contentStmt, 2))
            guard byteCount > 0, byteCount <= maxBlobBytes,
                  let bytes = sqlite3_column_blob(contentStmt, 2) else {
                continue
            }
            let data = Data(bytes: bytes, count: byteCount)
            grouped[itemID, default: []].append(MaccyContent(type: type, value: data))
        }
        return grouped
    }

    private static func tableColumns(in db: OpaquePointer, table: String) -> Set<String> {
        var stmt: OpaquePointer?
        let sql = "PRAGMA table_info(\(table));"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let pragmaStmt = stmt else {
            return []
        }
        defer { sqlite3_finalize(pragmaStmt) }

        var names = Set<String>()
        while sqlite3_step(pragmaStmt) == SQLITE_ROW {
            if let name = columnString(pragmaStmt, index: 1) {
                names.insert(name.uppercased())
            }
        }
        return names
    }

    private static func columnString(_ stmt: OpaquePointer, index: Int32) -> String? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL,
              let cStr = sqlite3_column_text(stmt, index) else {
            return nil
        }
        return String(cString: cStr)
    }
}
