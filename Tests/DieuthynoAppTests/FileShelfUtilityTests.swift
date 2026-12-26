import AppKit
import DieuthynoCore
import XCTest
@testable import DieuthynoApp

@MainActor
final class FileShelfUtilityTests: XCTestCase {
    private var folder: URL!
    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUp() async throws {
        _ = NSApplication.shared
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("FileShelfUtilityTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        suiteName = "FileShelfUtilityTests-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: folder)
    }

    private var persistenceURL: URL { folder.appendingPathComponent("items.json") }
    private var stagingURL: URL { folder.appendingPathComponent("staging", isDirectory: true) }

    private func makeSharedShelf() -> SharedShelfStore {
        SharedShelfStore(storageURL: folder.appendingPathComponent("shared.json"))
    }

    private func makeUtility(sharedShelf: SharedShelfStore) -> FileShelfUtility {
        FileShelfUtility(
            defaults: defaults,
            persistenceURL: persistenceURL,
            stagingDirectoryURL: stagingURL,
            sharedShelf: sharedShelf
        )
    }

    func testUnreadableItemListKeepsStagedFiles() throws {
        let promise = stagingURL.appendingPathComponent("promise-1234", isDirectory: true)
        try FileManager.default.createDirectory(at: promise, withIntermediateDirectories: true)
        let snippet = stagingURL.appendingPathComponent("snippet.txt")
        let promised = promise.appendingPathComponent("photo.txt")
        try Data("snippet".utf8).write(to: snippet)
        try Data("promised".utf8).write(to: promised)
        try Data("not json".utf8).write(to: persistenceURL)

        for launch in 1...2 {
            let utility = makeUtility(sharedShelf: makeSharedShelf())
            utility.isEnabled = false
            utility.start()
            defer { utility.stop() }

            XCTAssertEqual(
                Set(utility.items.map(\.fileURL.lastPathComponent)), ["snippet.txt", "photo.txt"], "launch \(launch)"
            )
            XCTAssertTrue(utility.items.allSatisfy(\.isManagedTemporaryFile))
        }

        XCTAssertTrue(FileManager.default.fileExists(atPath: snippet.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: promised.path))
        XCTAssertEqual(
            try String(contentsOf: persistenceURL.appendingPathExtension("corrupt"), encoding: .utf8), "not json"
        )
    }

    func testDisabledShelfDoesNotRestoreFilesRemovedFromNotchShelf() throws {
        let file = folder.appendingPathComponent("file.txt")
        try Data("x".utf8).write(to: file)
        try FileShelfStore(items: [ShelfItem(fileURL: file)]).encodeJSON().write(to: persistenceURL)
        let shared = makeSharedShelf()

        let utility = makeUtility(sharedShelf: shared)
        utility.isEnabled = false
        utility.start()
        defer { utility.stop() }

        XCTAssertEqual(utility.items.count, 1)
        XCTAssertTrue(shared.entries.isEmpty)
    }

    func testChangingAutoExpireOnlyAffectsFilesAddedOnThisShelf() throws {
        let own = folder.appendingPathComponent("own.txt")
        let notch = folder.appendingPathComponent("notch.txt")
        try Data("x".utf8).write(to: own)
        try Data("x".utf8).write(to: notch)
        try FileShelfStore(items: [ShelfItem(fileURL: own), ShelfItem(fileURL: notch)])
            .encodeJSON().write(to: persistenceURL)
        let shared = makeSharedShelf()
        shared.addFileURLs([own], sourceID: SharedShelfSourceID.floatingShelf)
        shared.addFileURLs([notch], sourceID: SharedShelfSourceID.notchShelf)

        let utility = makeUtility(sharedShelf: shared)
        utility.configuration.toggleShortcut = nil
        utility.start()
        defer { utility.stop() }
        utility.configuration.autoExpireMinutes = 60

        try FileShelfStore.decodeJSON(Data(contentsOf: persistenceURL)).items.forEach { item in
            if item.fileURL.lastPathComponent == "own.txt" {
                XCTAssertNotNil(item.expiresAt)
            } else {
                XCTAssertNil(item.expiresAt)
            }
        }
    }
}
