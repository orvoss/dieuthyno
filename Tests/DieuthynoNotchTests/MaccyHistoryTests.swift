import AppKit
import SQLite3
import XCTest
@testable import DieuthynoNotch

final class MaccyHistoryTests: XCTestCase {
    private func makeItem(contents: [MaccyContent]) -> MaccyClipboardItem {
        MaccyClipboardItem(
            id: 1,
            title: "",
            applicationBundleID: nil,
            firstCopiedAt: Date(),
            lastCopiedAt: Date(),
            pin: nil,
            numberOfCopies: 1,
            contents: contents
        )
    }

    func testRecopyingSeveralFilesKeepsEveryFile() {
        let items = MaccyManager.pasteboardItems(for: [
            MaccyContent(type: "public.file-url", value: Data("file:///tmp/a.txt".utf8)),
            MaccyContent(type: "public.utf8-plain-text", value: Data("a.txt".utf8)),
            MaccyContent(type: "public.file-url", value: Data("file:///tmp/b.txt".utf8)),
        ])

        let fileURL = NSPasteboard.PasteboardType("public.file-url")
        XCTAssertEqual(items.map { $0.string(forType: fileURL) }, ["file:///tmp/a.txt", "file:///tmp/b.txt"])
        XCTAssertEqual(items.first?.string(forType: .string), "a.txt")
    }

    func testImageWithoutTextIsNotCopiedAsPlainText() {
        let image = makeItem(contents: [MaccyContent(type: "public.png", value: Data([1]))])
        let text = makeItem(contents: [MaccyContent(type: "public.utf8-plain-text", value: Data("hi".utf8))])

        XCTAssertFalse(MaccyManager.copiesAsPlainText(image, requested: true))
        XCTAssertTrue(MaccyManager.copiesAsPlainText(text, requested: true))
    }

    func testPinnedItemOlderThanTheLimitIsLoaded() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("MaccyHistoryTests-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }

        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        let sql = """
        CREATE TABLE ZHISTORYITEM (Z_PK INTEGER PRIMARY KEY, ZTITLE VARCHAR, ZLASTCOPIEDAT TIMESTAMP, ZPIN VARCHAR);
        INSERT INTO ZHISTORYITEM VALUES (1, 'pinned', 1, 'b');
        INSERT INTO ZHISTORYITEM VALUES (2, 'old', 2, NULL);
        INSERT INTO ZHISTORYITEM VALUES (3, 'newer', 3, '');
        INSERT INTO ZHISTORYITEM VALUES (4, 'newest', 4, 'c');
        """
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)

        let items = try MaccySQLiteReader.loadItems(from: url, limit: 2)

        XCTAssertEqual(items.map(\.id), [4, 3, 1])
    }
}
