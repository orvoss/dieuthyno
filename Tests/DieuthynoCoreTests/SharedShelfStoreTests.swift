import XCTest
@testable import DieuthynoCore

@MainActor
final class SharedShelfStoreTests: XCTestCase {
    // MARK: - Helpers

    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dieuthyno-shelf-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @discardableResult
    private func makeFile(_ name: String, in dir: URL, contents: String = "hello") throws -> URL {
        let url = dir.appendingPathComponent(name, isDirectory: false)
        try Data(contents.utf8).write(to: url)
        return url
    }

    private func storageURL(in dir: URL) -> URL {
        dir.appendingPathComponent("store", isDirectory: true)
            .appendingPathComponent("Shelf", isDirectory: true)
            .appendingPathComponent("items.json", isDirectory: false)
    }

    /// Canonical path that is stable across `/var` ⇄ `/private/var` symlink differences on macOS.
    private func canonicalPath(_ url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }

    private func canonicalPaths(_ urls: [URL]) -> [String] {
        urls.map(canonicalPath)
    }

    // MARK: - Persistence

    func testNewStoreWithoutFileIsEmpty() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = SharedShelfStore(storageURL: storageURL(in: dir))

        XCTAssertTrue(store.entries.isEmpty)
        XCTAssertTrue(store.resolveFileURLs().isEmpty)
        XCTAssertTrue(store.fileEntryPaths.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.storageURL.path), "An empty store must not write until it changes")
    }

    func testEntriesPersistAcrossInstances() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileA = try makeFile("a.txt", in: dir)
        let fileB = try makeFile("b.txt", in: dir)
        let storage = storageURL(in: dir)

        let first = SharedShelfStore(storageURL: storage)
        let added = first.addFileURLs([fileA, fileB], sourceID: SharedShelfSourceID.floatingShelf)
        XCTAssertEqual(added.count, 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: storage.path))

        let second = SharedShelfStore(storageURL: storage)
        XCTAssertEqual(second.entries.map(\.id), first.entries.map(\.id))
        XCTAssertEqual(second.entries.map(\.displayName), ["a.txt", "b.txt"])
        XCTAssertEqual(second.entries.map(\.kind), [.file, .file])
        XCTAssertEqual(second.entries.map(\.source), [.floatingShelf, .floatingShelf])
        XCTAssertEqual(canonicalPaths(second.resolveFileURLs()), canonicalPaths([fileA, fileB]))
        XCTAssertEqual(second.storageURL, storage)
    }

    func testStorageDirectoryIsCreatedOnDemand() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = try makeFile("a.txt", in: dir)
        let storage = storageURL(in: dir)
        XCTAssertFalse(FileManager.default.fileExists(atPath: storage.deletingLastPathComponent().path))

        let store = SharedShelfStore(storageURL: storage)
        store.addFileURLs([file], sourceID: SharedShelfSourceID.notchShelf)

        XCTAssertTrue(FileManager.default.fileExists(atPath: storage.path))
    }

    func testAddedEntryFields() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = try makeFile("report.pdf", in: dir)

        let store = SharedShelfStore(storageURL: storageURL(in: dir))
        let added = store.addFileURLs([file], sourceID: SharedShelfSourceID.notchShelf)

        let entry = try XCTUnwrap(added.first)
        XCTAssertEqual(entry.kind, .file)
        XCTAssertEqual(entry.displayName, "report.pdf")
        XCTAssertEqual(entry.source, .notchShelf)
        XCTAssertNotNil(entry.bookmarkData)
        XCTAssertNil(entry.textContent)
        XCTAssertNil(entry.webLinkURL)
        XCTAssertEqual(entry.normalizedFilePath, entry.fileURL?.standardizedFileURL.path)
        XCTAssertEqual(store.entries.first?.id, entry.id)
    }

    // MARK: - addFileURLs

    func testAddFileURLsDeduplicatesAgainstExistingEntriesAndWithinBatch() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = try makeFile("a.txt", in: dir)
        let other = try makeFile("b.txt", in: dir)

        let store = SharedShelfStore(storageURL: storageURL(in: dir))
        XCTAssertEqual(store.addFileURLs([file, file], sourceID: SharedShelfSourceID.floatingShelf).count, 1)
        XCTAssertEqual(store.addFileURLs([file], sourceID: SharedShelfSourceID.notchShelf).count, 0)
        XCTAssertEqual(store.addFileURLs([file, other], sourceID: SharedShelfSourceID.notchShelf).count, 1)

        XCTAssertEqual(store.entries.count, 2)
        XCTAssertEqual(store.entries.map(\.displayName), ["a.txt", "b.txt"])
    }

    func testAddFileURLsDeduplicatesNonStandardizedPaths() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = try makeFile("a.txt", in: dir)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("sub"), withIntermediateDirectories: true)
        let roundabout = URL(fileURLWithPath: dir.path + "/sub/../a.txt")
        let dotted = URL(fileURLWithPath: dir.path + "/./a.txt")

        let store = SharedShelfStore(storageURL: storageURL(in: dir))
        XCTAssertEqual(store.addFileURLs([file], sourceID: SharedShelfSourceID.floatingShelf).count, 1)
        XCTAssertEqual(store.addFileURLs([roundabout, dotted], sourceID: SharedShelfSourceID.notchShelf).count, 0)

        XCTAssertEqual(store.entries.count, 1)
        // The stored URL is standardized.
        XCTAssertEqual(store.entries.first?.fileURL, store.entries.first?.fileURL?.standardizedFileURL)
    }

    func testAddFileURLsStoresStandardizedURLForNonStandardizedInput() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = try makeFile("a.txt", in: dir)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("sub"), withIntermediateDirectories: true)
        let roundabout = URL(fileURLWithPath: dir.path + "/sub/../a.txt")

        let store = SharedShelfStore(storageURL: storageURL(in: dir))
        let added = store.addFileURLs([roundabout], sourceID: SharedShelfSourceID.floatingShelf)

        XCTAssertEqual(added.count, 1)
        XCTAssertFalse(try XCTUnwrap(added.first?.fileURL?.path).contains(".."))
        XCTAssertEqual(canonicalPaths(store.resolveFileURLs()), [canonicalPath(file)])
    }

    func testAddFileURLsIgnoresNonFileURLs() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SharedShelfStore(storageURL: storageURL(in: dir))

        let web = try XCTUnwrap(URL(string: "https://example.com/file.txt"))
        let mail = try XCTUnwrap(URL(string: "mailto:someone@example.com"))
        let added = store.addFileURLs([web, mail], sourceID: SharedShelfSourceID.floatingShelf)

        XCTAssertTrue(added.isEmpty)
        XCTAssertTrue(store.entries.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.storageURL.path), "Nothing added, nothing persisted")
    }

    func testAddFileURLsWithEmptyInputDoesNothing() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SharedShelfStore(storageURL: storageURL(in: dir))

        XCTAssertTrue(store.addFileURLs([], sourceID: SharedShelfSourceID.floatingShelf).isEmpty)
        XCTAssertTrue(store.entries.isEmpty)
    }

    func testAddFileURLsMapsSourceIDToSource() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let floating = try makeFile("f.txt", in: dir)
        let notch = try makeFile("n.txt", in: dir)
        let migrated = try makeFile("m.txt", in: dir)
        let custom = try makeFile("c.txt", in: dir)

        let store = SharedShelfStore(storageURL: storageURL(in: dir))
        store.addFileURLs([floating], sourceID: SharedShelfSourceID.floatingShelf)
        store.addFileURLs([notch], sourceID: SharedShelfSourceID.notchShelf)
        store.addFileURLs([migrated], sourceID: SharedShelfSourceID.migration)
        store.addFileURLs([custom], sourceID: "something-else")

        XCTAssertEqual(store.entries.map(\.source), [.floatingShelf, .notchShelf, .migrated, .migrated])
    }

    func testSourceInitFromSourceID() {
        XCTAssertEqual(SharedShelfEntry.Source(sourceID: SharedShelfSourceID.floatingShelf), .floatingShelf)
        XCTAssertEqual(SharedShelfEntry.Source(sourceID: SharedShelfSourceID.notchShelf), .notchShelf)
        XCTAssertEqual(SharedShelfEntry.Source(sourceID: SharedShelfSourceID.migration), .migrated)
        XCTAssertEqual(SharedShelfEntry.Source(sourceID: "unknown"), .migrated)
    }

    func testFileEntryPathsIncludeStandardizedPaths() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileA = try makeFile("a.txt", in: dir)
        let fileB = try makeFile("b.txt", in: dir)

        let store = SharedShelfStore(storageURL: storageURL(in: dir))
        store.addFileURLs([fileA, fileB], sourceID: SharedShelfSourceID.floatingShelf)

        XCTAssertEqual(store.fileEntryPaths, [fileA.standardizedFileURL.path, fileB.standardizedFileURL.path])
    }

    func testNormalizedFilePathIsNilForNonFileEntries() {
        let url = URL(fileURLWithPath: "/tmp/whatever.txt")
        let text = SharedShelfEntry(kind: .text, fileURL: url, displayName: "note", textContent: "hi", source: .notchShelf)
        let link = SharedShelfEntry(kind: .link, displayName: "site", webLinkURL: URL(string: "https://example.com"), source: .notchShelf)
        let file = SharedShelfEntry(kind: .file, fileURL: url, displayName: "whatever.txt", source: .floatingShelf)

        XCTAssertNil(text.normalizedFilePath)
        XCTAssertNil(link.normalizedFilePath)
        XCTAssertEqual(file.normalizedFilePath, url.standardizedFileURL.path)
        XCTAssertNil(SharedShelfEntry(kind: .file, displayName: "no url", source: .floatingShelf).normalizedFilePath)
    }

    // MARK: - removeFileURLs / remove(id:) / clearAll

    func testRemoveFileURLs() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileA = try makeFile("a.txt", in: dir)
        let fileB = try makeFile("b.txt", in: dir)
        let fileC = try makeFile("c.txt", in: dir)
        let storage = storageURL(in: dir)

        let store = SharedShelfStore(storageURL: storage)
        store.addFileURLs([fileA, fileB, fileC], sourceID: SharedShelfSourceID.floatingShelf)

        let removed = store.removeFileURLs([fileA, fileC], sourceID: SharedShelfSourceID.notchShelf)

        XCTAssertEqual(removed, 2)
        XCTAssertEqual(store.entries.map(\.displayName), ["b.txt"])
        XCTAssertEqual(SharedShelfStore(storageURL: storage).entries.map(\.displayName), ["b.txt"], "Removal must be persisted")
    }

    func testRemoveFileURLsMatchesNonStandardizedPathsAndIgnoresUnknownAndNonFileURLs() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = try makeFile("a.txt", in: dir)
        let unknown = try makeFile("unknown.txt", in: dir)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("sub"), withIntermediateDirectories: true)
        let roundabout = URL(fileURLWithPath: dir.path + "/sub/../a.txt")

        let store = SharedShelfStore(storageURL: storageURL(in: dir))
        store.addFileURLs([file], sourceID: SharedShelfSourceID.floatingShelf)

        XCTAssertEqual(store.removeFileURLs([unknown], sourceID: SharedShelfSourceID.floatingShelf), 0)
        XCTAssertEqual(store.removeFileURLs([], sourceID: SharedShelfSourceID.floatingShelf), 0)
        let web = try XCTUnwrap(URL(string: "https://example.com/a.txt"))
        XCTAssertEqual(store.removeFileURLs([web], sourceID: SharedShelfSourceID.floatingShelf), 0)
        XCTAssertEqual(store.entries.count, 1)

        XCTAssertEqual(store.removeFileURLs([roundabout], sourceID: SharedShelfSourceID.floatingShelf), 1)
        XCTAssertTrue(store.entries.isEmpty)
    }

    func testEntryFollowsFileMovedWhileNotRunning() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let original = try makeFile("before.txt", in: dir)
        let moved = dir.appendingPathComponent("after.txt")
        let storage = storageURL(in: dir)
        SharedShelfStore(storageURL: storage).addFileURLs([original], sourceID: SharedShelfSourceID.notchShelf)
        try FileManager.default.moveItem(at: original, to: moved)

        let store = SharedShelfStore(storageURL: storage)
        XCTAssertEqual(store.entries.map(\.displayName), ["after.txt"])
        XCTAssertEqual(store.entries.first?.source, .notchShelf)
        let current = try XCTUnwrap(store.resolveFileURLs().first)
        XCTAssertTrue(store.addFileURLs([current], sourceID: SharedShelfSourceID.notchShelf).isEmpty)

        store.removeFileURLs([current], sourceID: SharedShelfSourceID.notchShelf)
        XCTAssertTrue(SharedShelfStore(storageURL: storage).entries.isEmpty)
    }

    func testRemoveFileURLsMatchesFileMovedWhileRunning() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let original = try makeFile("before.txt", in: dir)
        let store = SharedShelfStore(storageURL: storageURL(in: dir))
        store.addFileURLs([original], sourceID: SharedShelfSourceID.notchShelf)
        try FileManager.default.moveItem(at: original, to: dir.appendingPathComponent("after.txt"))

        let current = try XCTUnwrap(store.resolveFileURLs().first)
        XCTAssertEqual(store.removeFileURLs([current], sourceID: SharedShelfSourceID.notchShelf), 1)
        XCTAssertTrue(store.entries.isEmpty)
    }

    func testRemoveByID() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileA = try makeFile("a.txt", in: dir)
        let fileB = try makeFile("b.txt", in: dir)
        let storage = storageURL(in: dir)

        let store = SharedShelfStore(storageURL: storage)
        let added = store.addFileURLs([fileA, fileB], sourceID: SharedShelfSourceID.floatingShelf)
        let first = try XCTUnwrap(added.first)

        XCTAssertTrue(store.remove(id: first.id, sourceID: SharedShelfSourceID.notchShelf))
        XCTAssertFalse(store.remove(id: first.id, sourceID: SharedShelfSourceID.notchShelf), "Already removed")
        XCTAssertFalse(store.remove(id: UUID(), sourceID: SharedShelfSourceID.notchShelf))

        XCTAssertEqual(store.entries.map(\.displayName), ["b.txt"])
        XCTAssertEqual(SharedShelfStore(storageURL: storage).entries.map(\.displayName), ["b.txt"])
    }

    func testClearAll() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileA = try makeFile("a.txt", in: dir)
        let fileB = try makeFile("b.txt", in: dir)
        let storage = storageURL(in: dir)

        let store = SharedShelfStore(storageURL: storage)
        store.addFileURLs([fileA, fileB], sourceID: SharedShelfSourceID.floatingShelf)
        XCTAssertEqual(store.entries.count, 2)

        store.clearAll(sourceID: SharedShelfSourceID.notchShelf)

        XCTAssertTrue(store.entries.isEmpty)
        XCTAssertTrue(store.fileEntryPaths.isEmpty)
        XCTAssertTrue(SharedShelfStore(storageURL: storage).entries.isEmpty)

        // clearAll on an already-empty store is harmless.
        store.clearAll(sourceID: SharedShelfSourceID.notchShelf)
        XCTAssertTrue(store.entries.isEmpty)
    }

    func testRemovedFileCanBeAddedAgain() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = try makeFile("a.txt", in: dir)

        let store = SharedShelfStore(storageURL: storageURL(in: dir))
        store.addFileURLs([file], sourceID: SharedShelfSourceID.floatingShelf)
        store.removeFileURLs([file], sourceID: SharedShelfSourceID.floatingShelf)

        XCTAssertEqual(store.addFileURLs([file], sourceID: SharedShelfSourceID.floatingShelf).count, 1)
    }

    // MARK: - resolveFileURLs

    func testResolveFileURLsSkipsMissingFiles() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let keep = try makeFile("keep.txt", in: dir)
        let gone = try makeFile("gone.txt", in: dir)

        let store = SharedShelfStore(storageURL: storageURL(in: dir))
        store.addFileURLs([keep, gone], sourceID: SharedShelfSourceID.floatingShelf)
        XCTAssertEqual(store.resolveFileURLs().count, 2)

        try FileManager.default.removeItem(at: gone)

        XCTAssertEqual(canonicalPaths(store.resolveFileURLs()), [canonicalPath(keep)])
        // Missing files stay in the entries until the user removes them.
        XCTAssertEqual(store.entries.count, 2)
        XCTAssertTrue(store.fileEntryPaths.contains(gone.standardizedFileURL.path))
    }

    func testResolveFileURLsPreservesEntryOrderAndSkipsNonFileEntries() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileB = try makeFile("b.txt", in: dir)
        let fileA = try makeFile("a.txt", in: dir)
        let storage = storageURL(in: dir)

        // Seed storage with a text entry sandwiched between two file entries.
        let seeded = [
            SharedShelfEntry(kind: .file, fileURL: fileB, displayName: "b.txt", source: .floatingShelf),
            SharedShelfEntry(kind: .text, displayName: "note", textContent: "hi", source: .notchShelf),
            SharedShelfEntry(kind: .file, fileURL: fileA, displayName: "a.txt", source: .floatingShelf),
        ]
        try FileManager.default.createDirectory(at: storage.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(seeded).write(to: storage)

        let store = SharedShelfStore(storageURL: storage)

        XCTAssertEqual(store.entries.count, 3)
        XCTAssertEqual(canonicalPaths(store.resolveFileURLs()), canonicalPaths([fileB, fileA]))
        XCTAssertEqual(store.fileEntryPaths.count, 2)
    }

    func testDuplicatePathsAreMergedOnLoad() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = try makeFile("a.txt", in: dir)
        let storage = storageURL(in: dir)

        let seeded = [
            SharedShelfEntry(kind: .file, fileURL: file, displayName: "a.txt", source: .floatingShelf),
            SharedShelfEntry(kind: .file, fileURL: file, displayName: "a.txt", source: .notchShelf),
        ]
        try FileManager.default.createDirectory(at: storage.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(seeded).write(to: storage)

        let store = SharedShelfStore(storageURL: storage)

        XCTAssertEqual(store.entries.map(\.id), [seeded[0].id])
        XCTAssertEqual(store.resolveFileURLs().count, 1)
    }

    func testResolveFileURLsDropsDuplicatePaths() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let original = try makeFile("before.txt", in: dir)
        let store = SharedShelfStore(storageURL: storageURL(in: dir))
        store.addFileURLs([original], sourceID: SharedShelfSourceID.floatingShelf)

        // Moving the file while the store is loaded leaves the first entry at the old path.
        try FileManager.default.moveItem(at: original, to: dir.appendingPathComponent("after.txt"))
        let current = try XCTUnwrap(store.resolveFileURLs().first)
        store.addFileURLs([current], sourceID: SharedShelfSourceID.notchShelf)

        XCTAssertEqual(store.entries.count, 2)
        XCTAssertEqual(store.resolveFileURLs().count, 1)
    }

    // MARK: - observeChanges

    func testObserveChangesIgnoresOwnEchoAndDeliversOtherSources() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileA = try makeFile("a.txt", in: dir)
        let fileB = try makeFile("b.txt", in: dir)

        let store = SharedShelfStore(storageURL: storageURL(in: dir))
        var calls = 0
        let delivered = expectation(description: "change from the other surface delivered")
        delivered.assertForOverFulfill = true

        let token = store.observeChanges(excluding: SharedShelfSourceID.floatingShelf) {
            calls += 1
            delivered.fulfill()
        }
        defer { NotificationCenter.default.removeObserver(token) }

        // Echo: same sourceID as the observer, must be ignored.
        store.addFileURLs([fileA], sourceID: SharedShelfSourceID.floatingShelf)
        // Different surface: must be delivered.
        store.addFileURLs([fileB], sourceID: SharedShelfSourceID.notchShelf)

        await fulfillment(of: [delivered], timeout: 5)
        // Give any (incorrectly) queued echo delivery a chance to run.
        try await Task.sleep(nanoseconds: 100_000_000)

        XCTAssertEqual(calls, 1, "Only the notch-shelf change may be delivered; the floating-shelf echo must be filtered")
        XCTAssertEqual(store.entries.count, 2)
    }

    func testObserveChangesIsTriggeredByRemoveAndClear() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileA = try makeFile("a.txt", in: dir)
        let fileB = try makeFile("b.txt", in: dir)

        let store = SharedShelfStore(storageURL: storageURL(in: dir))
        store.addFileURLs([fileA, fileB], sourceID: SharedShelfSourceID.floatingShelf)

        var calls = 0
        let delivered = expectation(description: "two changes delivered")
        delivered.expectedFulfillmentCount = 2
        delivered.assertForOverFulfill = true

        let token = store.observeChanges(excluding: SharedShelfSourceID.floatingShelf) {
            calls += 1
            delivered.fulfill()
        }
        defer { NotificationCenter.default.removeObserver(token) }

        XCTAssertTrue(store.remove(id: store.entries[0].id, sourceID: SharedShelfSourceID.notchShelf))
        store.clearAll(sourceID: SharedShelfSourceID.notchShelf)
        // A no-op removal must not post a notification.
        XCTAssertEqual(store.removeFileURLs([fileA], sourceID: SharedShelfSourceID.notchShelf), 0)

        await fulfillment(of: [delivered], timeout: 5)
        try await Task.sleep(nanoseconds: 100_000_000)

        XCTAssertEqual(calls, 2)
        XCTAssertTrue(store.entries.isEmpty)
    }

    func testObserveChangesIsScopedToItsStore() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileA = try makeFile("a.txt", in: dir)
        let fileB = try makeFile("b.txt", in: dir)

        let observed = SharedShelfStore(storageURL: storageURL(in: dir))
        let unrelated = SharedShelfStore(storageURL: dir.appendingPathComponent("other.json"))
        var calls = 0
        let delivered = expectation(description: "only the observed store notifies")
        delivered.assertForOverFulfill = true

        let token = observed.observeChanges(excluding: SharedShelfSourceID.floatingShelf) {
            calls += 1
            delivered.fulfill()
        }
        defer { NotificationCenter.default.removeObserver(token) }

        unrelated.addFileURLs([fileA], sourceID: SharedShelfSourceID.notchShelf)
        observed.addFileURLs([fileB], sourceID: SharedShelfSourceID.notchShelf)

        await fulfillment(of: [delivered], timeout: 5)
        try await Task.sleep(nanoseconds: 100_000_000)

        XCTAssertEqual(calls, 1)
    }

    // MARK: - Corrupt storage

    func testCorruptItemsFileIsBackedUpAndStoreRecovers() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = try makeFile("a.txt", in: dir)
        let storage = storageURL(in: dir)
        try FileManager.default.createDirectory(at: storage.deletingLastPathComponent(), withIntermediateDirectories: true)
        let garbage = Data("this is { definitely not json".utf8)
        try garbage.write(to: storage)

        let store = SharedShelfStore(storageURL: storage)

        XCTAssertTrue(store.entries.isEmpty)
        let backup = storage.appendingPathExtension("corrupt")
        XCTAssertEqual(backup.lastPathComponent, "items.json.corrupt")
        XCTAssertTrue(FileManager.default.fileExists(atPath: backup.path))
        XCTAssertEqual(try Data(contentsOf: backup), garbage, "The unreadable file must be preserved byte-for-byte")
        XCTAssertFalse(FileManager.default.fileExists(atPath: storage.path), "The corrupt file must be moved away, not left in place")

        // The store is fully usable afterwards and persists cleanly.
        XCTAssertEqual(store.addFileURLs([file], sourceID: SharedShelfSourceID.floatingShelf).count, 1)
        let reloaded = SharedShelfStore(storageURL: storage)
        XCTAssertEqual(reloaded.entries.map(\.displayName), ["a.txt"])
        XCTAssertEqual(try Data(contentsOf: backup), garbage, "Backup is untouched by later saves")
    }

    func testSecondCorruptionReplacesPreviousBackup() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let storage = storageURL(in: dir)
        try FileManager.default.createDirectory(at: storage.deletingLastPathComponent(), withIntermediateDirectories: true)
        let backup = storage.appendingPathExtension("corrupt")

        try Data("first".utf8).write(to: storage)
        _ = SharedShelfStore(storageURL: storage)
        XCTAssertEqual(try String(contentsOf: backup, encoding: .utf8), "first")

        try Data("second".utf8).write(to: storage)
        let store = SharedShelfStore(storageURL: storage)

        XCTAssertTrue(store.entries.isEmpty)
        XCTAssertEqual(try String(contentsOf: backup, encoding: .utf8), "second")
    }

    func testValidJSONOfWrongShapeIsTreatedAsCorrupt() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let storage = storageURL(in: dir)
        try FileManager.default.createDirectory(at: storage.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"not":"an array"}"#.utf8).write(to: storage)

        let store = SharedShelfStore(storageURL: storage)

        XCTAssertTrue(store.entries.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: storage.appendingPathExtension("corrupt").path))
    }

    // MARK: - Legacy migration

    private struct LegacyFixture {
        let legacyURL: URL
        let legacyData: Data
        let validFile: URL
    }

    /// Encodes a legacy notch `items.json` containing a valid file item, a duplicate of it, a text item,
    /// a file item with an unresolvable bookmark, a file item with a non-data value, and a garbage element.
    private func makeLegacyFixture(in dir: URL) throws -> LegacyFixture {
        let validFile = try makeFile("legacy-target.txt", in: dir, contents: "legacy")
        let bookmark = try validFile.bookmarkData(options: [])
        let legacyDir = dir.appendingPathComponent("boringNotch", isDirectory: true)
            .appendingPathComponent("Shelf", isDirectory: true)
        try FileManager.default.createDirectory(at: legacyDir, withIntermediateDirectories: true)
        let legacyURL = legacyDir.appendingPathComponent("items.json")

        let items: [Any] = [
            [
                "id": UUID().uuidString,
                "kind": ["type": "file", "value": bookmark.base64EncodedString()],
                "isTemporary": false,
            ] as [String: Any],
            [
                "id": UUID().uuidString,
                "kind": ["type": "text", "value": "just some text"],
                "isTemporary": false,
            ] as [String: Any],
            [
                "id": UUID().uuidString,
                "kind": ["type": "file", "value": Data("not-a-real-bookmark".utf8).base64EncodedString()],
                "isTemporary": false,
            ] as [String: Any],
            [
                "id": UUID().uuidString,
                "kind": ["type": "file", "value": 12345] as [String: Any],
                "isTemporary": false,
            ] as [String: Any],
            "garbage-element",
            [
                "id": UUID().uuidString,
                "kind": ["type": "file", "value": bookmark.base64EncodedString()],
                "isTemporary": true,
            ] as [String: Any],
        ]
        let data = try JSONSerialization.data(withJSONObject: items, options: [.sortedKeys])
        try data.write(to: legacyURL)
        return LegacyFixture(legacyURL: legacyURL, legacyData: data, validFile: validFile)
    }

    func testLegacyMigrationImportsOnlyValidFileItemsOnce() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fixture = try makeLegacyFixture(in: dir)
        let storage = storageURL(in: dir)
        XCTAssertFalse(FileManager.default.fileExists(atPath: storage.path))

        let store = SharedShelfStore(storageURL: storage, legacyStorageURL: fixture.legacyURL)

        // Only the resolvable file item is migrated; the duplicate, text, bad-bookmark, bad-value and garbage entries are dropped.
        XCTAssertEqual(store.entries.count, 1)
        let entry = try XCTUnwrap(store.entries.first)
        XCTAssertEqual(entry.kind, .file)
        XCTAssertEqual(entry.source, .migrated)
        XCTAssertEqual(entry.displayName, "legacy-target.txt")
        XCTAssertNotNil(entry.bookmarkData)
        XCTAssertEqual(canonicalPath(try XCTUnwrap(entry.fileURL)), canonicalPath(fixture.validFile))
        XCTAssertEqual(canonicalPaths(store.resolveFileURLs()), [canonicalPath(fixture.validFile)])

        // The migrated result is written to the new location.
        XCTAssertTrue(FileManager.default.fileExists(atPath: storage.path))
        // The legacy file is never modified or removed.
        XCTAssertEqual(try Data(contentsOf: fixture.legacyURL), fixture.legacyData)

        // Re-opening loads from the new file; the migration does not run a second time.
        let reopened = SharedShelfStore(storageURL: storage, legacyStorageURL: fixture.legacyURL)
        XCTAssertEqual(reopened.entries.map(\.id), store.entries.map(\.id))
    }

    func testLegacyMigrationDoesNotRerunAfterEntriesAreRemoved() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fixture = try makeLegacyFixture(in: dir)
        let storage = storageURL(in: dir)

        let store = SharedShelfStore(storageURL: storage, legacyStorageURL: fixture.legacyURL)
        XCTAssertEqual(store.entries.count, 1)
        store.clearAll(sourceID: SharedShelfSourceID.floatingShelf)

        let reopened = SharedShelfStore(storageURL: storage, legacyStorageURL: fixture.legacyURL)
        XCTAssertTrue(reopened.entries.isEmpty, "The user's removal must not be undone by re-importing the legacy shelf")
        XCTAssertEqual(try Data(contentsOf: fixture.legacyURL), fixture.legacyData)
    }

    func testLegacyMigrationIsSkippedWhenStorageAlreadyExists() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fixture = try makeLegacyFixture(in: dir)
        let storage = storageURL(in: dir)
        try FileManager.default.createDirectory(at: storage.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("[]".utf8).write(to: storage)

        let store = SharedShelfStore(storageURL: storage, legacyStorageURL: fixture.legacyURL)

        XCTAssertTrue(store.entries.isEmpty)
    }

    func testMissingLegacyFileMeansNoMigration() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let storage = storageURL(in: dir)
        let missingLegacy = dir.appendingPathComponent("does-not-exist/items.json")

        let store = SharedShelfStore(storageURL: storage, legacyStorageURL: missingLegacy)

        XCTAssertTrue(store.entries.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: storage.path))
    }

    func testCorruptLegacyFileMigratesNothingButDoesNotCrash() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let legacyURL = dir.appendingPathComponent("legacy-items.json")
        let garbage = Data("}{ not json".utf8)
        try garbage.write(to: legacyURL)

        let store = SharedShelfStore(storageURL: storageURL(in: dir), legacyStorageURL: legacyURL)

        XCTAssertTrue(store.entries.isEmpty)
        XCTAssertEqual(try Data(contentsOf: legacyURL), garbage)
    }

    func testEntriesFromLegacyNotchShelfHandlesInvalidTopLevelJSON() {
        XCTAssertTrue(SharedShelfStore.entriesFromLegacyNotchShelf(Data()).isEmpty)
        XCTAssertTrue(SharedShelfStore.entriesFromLegacyNotchShelf(Data("not json".utf8)).isEmpty)
        XCTAssertTrue(SharedShelfStore.entriesFromLegacyNotchShelf(Data(#"{"a":1}"#.utf8)).isEmpty)
        XCTAssertTrue(SharedShelfStore.entriesFromLegacyNotchShelf(Data("[]".utf8)).isEmpty)
    }

    // MARK: - Default locations

    func testDefaultStorageLocations() {
        let storage = SharedShelfStore.defaultStorageURL()
        XCTAssertEqual(Array(storage.pathComponents.suffix(3)), ["dieuthyno", "Shelf", "items.json"])

        let legacy = SharedShelfStore.defaultLegacyStorageURL()
        XCTAssertEqual(Array(legacy.pathComponents.suffix(3)), ["boringNotch", "Shelf", "items.json"])

        XCTAssertEqual(
            storage.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent(),
            legacy.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        )
    }
}
