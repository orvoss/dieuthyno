import XCTest
@testable import DieuthynoCore

final class FileShelfTests: XCTestCase {
    // MARK: - Configuration

    func testDefaultConfigurationMatchesSpec() {
        let config = FileShelfConfiguration()

        XCTAssertTrue(config.isEnabled)
        XCTAssertEqual(config.toggleShortcut, GlobalHotkey(keyCode: 3, modifiers: [.option, .command]))
        XCTAssertEqual(config.toggleShortcut?.displayString, "⌥⌘F")
        XCTAssertTrue(FileShelfConfiguration.defaultToggleShortcut.isValidGlobalShortcut)
        XCTAssertFalse(config.revealOnEdgeHoverDuringDrag)
        XCTAssertTrue(config.revealOnShakeDuringDrag)
        XCTAssertFalse(config.revealOnModifierDuringDrag)
        XCTAssertEqual(config.dragRevealModifier, .option)
        XCTAssertEqual(config.edgeHoverThresholdPoints, 12.0)
        XCTAssertEqual(config.preferredEdge, .nearCursor)
        XCTAssertEqual(config.sizePreset, .standard)
        XCTAssertEqual(config.displayFollowMode, .followCursor)
        XCTAssertTrue(config.removeAfterDragOut)
        XCTAssertTrue(config.autoHideWhenEmpty)
        XCTAssertEqual(config.autoExpireMinutes, 0)
        XCTAssertTrue(config.persistAcrossRestarts)
        XCTAssertTrue(config.groupMultiFileDrops)
        XCTAssertFalse(config.openShelfOnTileClick)
        XCTAssertTrue(config.hasAnyDragTriggerEnabled)
    }

    func testConfigurationClampsOutOfRangeValues() {
        var config = FileShelfConfiguration(
            edgeHoverThresholdPoints: 1.0,
            autoExpireMinutes: -30
        )
        XCTAssertEqual(config.edgeHoverThresholdPoints, FileShelfConfiguration.minEdgeHoverThresholdPoints)
        XCTAssertEqual(config.autoExpireMinutes, 0)

        config.edgeHoverThresholdPoints = 999
        XCTAssertEqual(config.edgeHoverThresholdPoints, FileShelfConfiguration.maxEdgeHoverThresholdPoints)
        config.edgeHoverThresholdPoints = .nan
        XCTAssertEqual(config.edgeHoverThresholdPoints, FileShelfConfiguration.defaultEdgeHoverThresholdPoints)

        config.autoExpireMinutes = 999_999
        XCTAssertEqual(config.autoExpireMinutes, FileShelfConfiguration.maxAutoExpireMinutes)
    }

    func testConfigurationCodableRoundTripPreservesEveryField() throws {
        let original = FileShelfConfiguration(
            isEnabled: false,
            toggleShortcut: GlobalHotkey(keyCode: 1, modifiers: [.control, .option]),
            revealOnEdgeHoverDuringDrag: false,
            revealOnShakeDuringDrag: false,
            revealOnModifierDuringDrag: true,
            dragRevealModifier: .command,
            edgeHoverThresholdPoints: 24,
            preferredEdge: .bottom,
            sizePreset: .large,
            displayFollowMode: .primaryDisplay,
            removeAfterDragOut: false,
            autoHideWhenEmpty: false,
            autoExpireMinutes: 60,
            persistAcrossRestarts: false,
            groupMultiFileDrops: false,
            openShelfOnTileClick: true
        )

        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(FileShelfConfiguration.self, from: data)
        XCTAssertEqual(decoded, original)
    }

    func testClearedShortcutSurvivesCodableRoundTrip() throws {
        var config = FileShelfConfiguration()
        config.toggleShortcut = nil

        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(FileShelfConfiguration.self, from: data)
        XCTAssertNil(decoded.toggleShortcut)
    }

    func testMissingKeysAndUnknownEnumsFallBackToDefaults() throws {
        let emptyDecoded = try JSONDecoder().decode(FileShelfConfiguration.self, from: Data("{}".utf8))
        XCTAssertEqual(emptyDecoded, FileShelfConfiguration())

        let bogusJSON = """
        {
            "preferredEdge": "diagonal",
            "sizePreset": "gigantic",
            "dragRevealModifier": "hyper",
            "displayFollowMode": "mirrored",
            "edgeHoverThresholdPoints": 999,
            "autoExpireMinutes": -10
        }
        """
        let decoded = try JSONDecoder().decode(FileShelfConfiguration.self, from: Data(bogusJSON.utf8))
        XCTAssertEqual(decoded.preferredEdge, .nearCursor)
        XCTAssertEqual(decoded.sizePreset, .standard)
        XCTAssertEqual(decoded.dragRevealModifier, .option)
        XCTAssertEqual(decoded.displayFollowMode, .followCursor)
        XCTAssertEqual(decoded.edgeHoverThresholdPoints, FileShelfConfiguration.maxEdgeHoverThresholdPoints)
        XCTAssertEqual(decoded.autoExpireMinutes, 0)
    }

    func testLegacyV1RightEdgeDefaultMigratesToNearCursorWhileExplicitV2RightPreservesChoice() throws {
        let legacyV1JSON = """
        {
            "preferredEdge": "right",
            "revealOnEdgeHoverDuringDrag": true,
            "revealOnShakeDuringDrag": true
        }
        """
        let migrated = try JSONDecoder().decode(FileShelfConfiguration.self, from: Data(legacyV1JSON.utf8))
        XCTAssertEqual(migrated.preferredEdge, .nearCursor)
        XCTAssertFalse(migrated.revealOnEdgeHoverDuringDrag)

        let explicitV2JSON = """
        {
            "configVersion": 2,
            "preferredEdge": "right",
            "revealOnEdgeHoverDuringDrag": true,
            "revealOnShakeDuringDrag": true
        }
        """
        let preserved = try JSONDecoder().decode(FileShelfConfiguration.self, from: Data(explicitV2JSON.utf8))
        XCTAssertEqual(preserved.preferredEdge, .right)
        XCTAssertTrue(preserved.revealOnEdgeHoverDuringDrag)
    }

    func testSizePresetAdaptsToHorizontalAndVerticalEdges() {
        for preset in ShelfSizePreset.allCases {
            XCTAssertGreaterThan(preset.panelHeight(for: .right), preset.panelWidth(for: .right))
            XCTAssertGreaterThan(preset.panelWidth(for: .bottom), preset.panelHeight(for: .bottom))
            XCTAssertGreaterThan(preset.expandedPanelWidth(for: .nearCursor), preset.panelWidth(for: .nearCursor))
            XCTAssertGreaterThan(preset.expandedPanelHeight(for: .nearCursor), preset.panelHeight(for: .nearCursor))
        }
        XCTAssertLessThan(
            ShelfSizePreset.compact.panelWidth(for: .left),
            ShelfSizePreset.large.panelWidth(for: .left)
        )
        XCTAssertEqual(FileShelfConfiguration.expireDisplayLabel(for: 0), "Never")
        XCTAssertEqual(FileShelfConfiguration.expireDisplayLabel(for: 30), "30 minutes")
        XCTAssertEqual(FileShelfConfiguration.expireDisplayLabel(for: 60), "1 hour")
        XCTAssertEqual(FileShelfConfiguration.expireDisplayLabel(for: 240), "4 hours")
    }

    // MARK: - Store: Staging, Deduplication & Grouping

    func testAddItemDeduplicatesByStandardizedPath() {
        var store = FileShelfStore()
        let urlA = URL(fileURLWithPath: "/Users/test/Documents/report.pdf")
        let urlADup = URL(fileURLWithPath: "/Users/test/Documents/../Documents/report.pdf")

        XCTAssertTrue(store.addItem(ShelfItem(fileURL: urlA)))
        XCTAssertFalse(store.addItem(ShelfItem(fileURL: urlADup)))
        XCTAssertEqual(store.count, 1)
    }

    func testAddItemsDeduplicatesWithinIncomingBatchAndGroupsMultiFileDrops() {
        var store = FileShelfStore()
        let f1 = ShelfItem(fileURL: URL(fileURLWithPath: "/Users/test/a.png"), kind: .image, byteSize: 1_200)
        let f2 = ShelfItem(fileURL: URL(fileURLWithPath: "/Users/test/b.png"), kind: .image, byteSize: 2_300)
        let f1Dup = ShelfItem(fileURL: URL(fileURLWithPath: "/Users/test/a.png"), kind: .image, byteSize: 1_200)

        let added = store.addItems([f1, f2, f1Dup], groupAsStack: true)

        XCTAssertEqual(added.count, 2)
        XCTAssertEqual(store.count, 2)
        XCTAssertEqual(store.stacks.count, 1)
        XCTAssertEqual(store.displayEntries.count, 1)
        guard case .stack(let stack) = store.displayEntries[0] else {
            return XCTFail("Expected a grouped stack entry")
        }
        XCTAssertEqual(stack.count, 2)
        XCTAssertEqual(stack.totalByteSize, 3_500)
        XCTAssertEqual(stack.title, "a.png +1")
    }

    func testSingleItemDropDoesNotCreateStackEvenWhenGroupingEnabled() {
        var store = FileShelfStore()
        let item = ShelfItem(fileURL: URL(fileURLWithPath: "/Users/test/solo.txt"))

        let added = store.addItems([item], groupAsStack: true)
        XCTAssertEqual(added.count, 1)
        XCTAssertNil(store.items[0].groupID)
        XCTAssertTrue(store.stacks.isEmpty)
        XCTAssertEqual(store.displayEntries.count, 1)
        XCTAssertFalse(store.displayEntries[0].isStack)
    }

    func testManualGroupAndUngroupStacks() {
        var store = FileShelfStore()
        let a = ShelfItem(fileURL: URL(fileURLWithPath: "/Users/test/1.txt"))
        let b = ShelfItem(fileURL: URL(fileURLWithPath: "/Users/test/2.txt"))
        let c = ShelfItem(fileURL: URL(fileURLWithPath: "/Users/test/3.txt"))
        store.addItems([a, b, c], groupAsStack: false)

        // Grouping a single item fails.
        XCTAssertNil(store.groupItems(ids: [a.id]))

        // Group two items.
        let groupID = store.groupItems(ids: [a.id, b.id])
        XCTAssertNotNil(groupID)
        XCTAssertEqual(store.stacks.count, 1)
        XCTAssertEqual(store.displayEntries.count, 2) // 1 stack + 1 single

        // Removing one member from a 2-item stack normalizes the lone survivor back to ungrouped.
        _ = store.removeItem(id: a.id)
        XCTAssertTrue(store.stacks.isEmpty)
        XCTAssertNil(store.items.first(where: { $0.id == b.id })?.groupID)

        // Group all remaining and ungroup.
        let allGroup = store.groupAllItems()
        XCTAssertNotNil(allGroup)
        XCTAssertEqual(store.stacks.count, 1)
        XCTAssertEqual(store.ungroupStack(groupID: allGroup!), 2)
        XCTAssertTrue(store.stacks.isEmpty)
    }

    // MARK: - Store: Strict Managed-Temp-Only Cleanup Guarantees

    func testClearAllNeverMarksUserFilesForDeletion() {
        let userFileURL = URL(fileURLWithPath: "/Users/alice/Documents/tax-return.pdf")
        let userFolderURL = URL(fileURLWithPath: "/Users/alice/Projects/app")
        let managedImageURL = URL(fileURLWithPath: "/tmp/dieuthyno-file-shelf/screenshot-abc123.png")
        let managedSnippetURL = URL(fileURLWithPath: "/tmp/dieuthyno-file-shelf/note-def456.txt")

        var store = FileShelfStore()
        store.addItems([
            ShelfItem(fileURL: userFileURL, kind: .file, isManagedTemporaryFile: false),
            ShelfItem(fileURL: userFolderURL, kind: .folder, isManagedTemporaryFile: false),
            ShelfItem(fileURL: managedImageURL, kind: .image, isManagedTemporaryFile: true),
            ShelfItem(fileURL: managedSnippetURL, kind: .textSnippet, isManagedTemporaryFile: true)
        ])

        let plan = store.clearAll()

        XCTAssertTrue(store.isEmpty)
        XCTAssertEqual(plan.removedItems.count, 4)
        XCTAssertEqual(Set(plan.managedTemporaryURLsToDelete), Set([managedImageURL, managedSnippetURL]))
        XCTAssertFalse(plan.managedTemporaryURLsToDelete.contains(userFileURL))
        XCTAssertFalse(plan.managedTemporaryURLsToDelete.contains(userFolderURL))
    }

    func testRemoveSingleItemAndDragOutRespectManagedFlagAndRemoveAfterDragOutSetting() {
        let userURL = URL(fileURLWithPath: "/Users/alice/photo.jpg")
        let tempURL = URL(fileURLWithPath: "/tmp/dieuthyno-file-shelf/link-123.webloc")

        let userItem = ShelfItem(fileURL: userURL, kind: .image, isManagedTemporaryFile: false)
        let tempItem = ShelfItem(fileURL: tempURL, kind: .url, isManagedTemporaryFile: true)

        var store = FileShelfStore()
        store.addItems([userItem, tempItem])

        // Drag out with removeAfterDragOut == false keeps everything.
        let keepPlan = store.recordDragOutCompleted(itemIDs: [userItem.id, tempItem.id], removeAfterDragOut: false)
        XCTAssertTrue(keepPlan.isEmpty)
        XCTAssertEqual(store.count, 2)

        // Drag out user item with removeAfterDragOut == true removes from shelf but NEVER deletes file.
        let userDragPlan = store.recordDragOutCompleted(itemIDs: [userItem.id], removeAfterDragOut: true)
        XCTAssertEqual(userDragPlan.removedItems.count, 1)
        XCTAssertTrue(userDragPlan.managedTemporaryURLsToDelete.isEmpty)
        XCTAssertEqual(store.count, 1)

        // Removing managed temp item DOES schedule its temp URL for deletion.
        let tempRemovePlan = store.removeItem(id: tempItem.id)
        XCTAssertEqual(tempRemovePlan.removedItems.count, 1)
        XCTAssertEqual(tempRemovePlan.managedTemporaryURLsToDelete, [tempURL])
        XCTAssertTrue(store.isEmpty)
    }

    func testDefaultStagingDirectoryIsInApplicationSupportAndExcludedFromBackup() throws {
        let stagingURL = FileShelfStore.defaultStagingDirectoryURL()
        let tempPath = FileManager.default.temporaryDirectory.standardizedFileURL.path

        XCTAssertEqual(stagingURL.lastPathComponent, "file-shelf-staging")
        XCTAssertEqual(stagingURL.deletingLastPathComponent().lastPathComponent, "dieuthyno")
        XCTAssertFalse(stagingURL.standardizedFileURL.path.hasPrefix(tempPath))

        let testStagingDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("FileShelfStagingTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: testStagingDir) }

        try FileShelfStore.createStagingDirectoryIfNeeded(at: testStagingDir)
        XCTAssertTrue(FileManager.default.fileExists(atPath: testStagingDir.path))
        let values = try testStagingDir.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(values.isExcludedFromBackup, true)
    }

    func testIsURLInsideManagedStagingDirectorySafetyGuard() {
        let root = URL(fileURLWithPath: "/tmp/dieuthyno-file-shelf", isDirectory: true)

        XCTAssertTrue(
            FileShelfStore.isURLInsideManagedStagingDirectory(
                URL(fileURLWithPath: "/tmp/dieuthyno-file-shelf/snippet.txt"),
                stagingDirectory: root
            )
        )
        XCTAssertTrue(
            FileShelfStore.isURLInsideManagedStagingDirectory(
                URL(fileURLWithPath: "/tmp/dieuthyno-file-shelf/promise-1234/image.png"),
                stagingDirectory: root
            )
        )
        // Root itself must never be deleted as a staged item.
        XCTAssertFalse(
            FileShelfStore.isURLInsideManagedStagingDirectory(root, stagingDirectory: root)
        )
        // Sibling directory sharing a string prefix must be rejected!
        XCTAssertFalse(
            FileShelfStore.isURLInsideManagedStagingDirectory(
                URL(fileURLWithPath: "/tmp/dieuthyno-file-shelf-other/file.txt"),
                stagingDirectory: root
            )
        )
        // Parent traversal must be rejected!
        XCTAssertFalse(
            FileShelfStore.isURLInsideManagedStagingDirectory(
                URL(fileURLWithPath: "/tmp/dieuthyno-file-shelf/../secret.txt"),
                stagingDirectory: root
            )
        )
        // User home files must always be rejected!
        XCTAssertFalse(
            FileShelfStore.isURLInsideManagedStagingDirectory(
                URL(fileURLWithPath: "/Users/alice/Desktop/important.docx"),
                stagingDirectory: root
            )
        )
    }

    // MARK: - Store: Expiration, Missing-File Pruning & Persistence

    func testPruneExpiredRemovesOnlyExpiredItemsAndOnlyDeletesManagedTemps() {
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
        let expiredUser = ShelfItem(
            fileURL: URL(fileURLWithPath: "/Users/alice/old.pdf"),
            isManagedTemporaryFile: false,
            addedAt: baseDate,
            expiresAt: baseDate.addingTimeInterval(15 * 60)
        )
        let expiredTemp = ShelfItem(
            fileURL: URL(fileURLWithPath: "/tmp/dieuthyno-file-shelf/old-temp.txt"),
            kind: .textSnippet,
            isManagedTemporaryFile: true,
            addedAt: baseDate,
            expiresAt: baseDate.addingTimeInterval(15 * 60)
        )
        let freshTemp = ShelfItem(
            fileURL: URL(fileURLWithPath: "/tmp/dieuthyno-file-shelf/fresh-temp.txt"),
            kind: .textSnippet,
            isManagedTemporaryFile: true,
            addedAt: baseDate,
            expiresAt: baseDate.addingTimeInterval(60 * 60)
        )
        let neverExpires = ShelfItem(
            fileURL: URL(fileURLWithPath: "/Users/alice/permanent.pdf"),
            isManagedTemporaryFile: false,
            addedAt: baseDate,
            expiresAt: nil
        )

        var store = FileShelfStore()
        store.addItems([expiredUser, expiredTemp, freshTemp, neverExpires])

        let checkTime = baseDate.addingTimeInterval(20 * 60)
        let plan = store.pruneExpired(now: checkTime)

        XCTAssertEqual(plan.removedItems.count, 2)
        XCTAssertEqual(plan.managedTemporaryURLsToDelete, [expiredTemp.fileURL])
        XCTAssertEqual(store.items.map(\.id), [freshTemp.id, neverExpires.id])
    }

    func testPruneMissingFilesUsesInjectedPredicateAndNormalizesStacks() {
        let existingA = ShelfItem(fileURL: URL(fileURLWithPath: "/Users/alice/exists.txt"))
        let missingB = ShelfItem(fileURL: URL(fileURLWithPath: "/Users/alice/deleted.txt"))
        let missingTemp = ShelfItem(
            fileURL: URL(fileURLWithPath: "/tmp/dieuthyno-file-shelf/gone.png"),
            kind: .image,
            isManagedTemporaryFile: true
        )

        var store = FileShelfStore()
        store.addItems([existingA, missingB], groupAsStack: true)
        store.addItem(missingTemp)

        let existingPaths: Set<String> = [existingA.fileURL.path]
        let plan = store.pruneMissingFiles { url in
            existingPaths.contains(url.path)
        }

        XCTAssertEqual(plan.removedItems.count, 2)
        XCTAssertEqual(plan.managedTemporaryURLsToDelete, [missingTemp.fileURL])
        XCTAssertEqual(store.items.count, 1)
        XCTAssertEqual(store.items[0].id, existingA.id)
        XCTAssertNil(store.items[0].groupID, "Lone surviving item should be ungrouped")
    }

    func testStoreJSONPersistenceRoundTrip() throws {
        let fixedDate = Date(timeIntervalSince1970: 1_730_000_000)
        let groupID = UUID()
        let item1 = ShelfItem(
            fileURL: URL(fileURLWithPath: "/Users/alice/slide1.png"),
            displayName: "Slide 1",
            kind: .image,
            isManagedTemporaryFile: false,
            addedAt: fixedDate,
            expiresAt: fixedDate.addingTimeInterval(1800),
            groupID: groupID,
            byteSize: 42_000
        )
        let item2 = ShelfItem(
            fileURL: URL(fileURLWithPath: "/tmp/dieuthyno-file-shelf/link.webloc"),
            displayName: "Example",
            kind: .url,
            isManagedTemporaryFile: true,
            addedAt: fixedDate,
            expiresAt: fixedDate.addingTimeInterval(1800),
            groupID: groupID,
            byteSize: 256,
            sourceDescription: "https://example.com"
        )

        var store = FileShelfStore()
        store.addItems([item1, item2], groupAsStack: false)

        let jsonData = try store.encodeJSON()
        let restored = try FileShelfStore.decodeJSON(jsonData)

        XCTAssertEqual(restored, store)
        XCTAssertEqual(restored.stacks.count, 1)
        XCTAssertEqual(restored.items[1].sourceDescription, "https://example.com")
    }

    func testApplyExpirationPolicyUpdatesAllStagedItems() {
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
        var store = FileShelfStore(items: [
            ShelfItem(fileURL: URL(fileURLWithPath: "/Users/alice/a.txt"), addedAt: baseDate, expiresAt: nil)
        ])

        store.applyExpirationPolicy(autoExpireMinutes: 30)
        XCTAssertEqual(store.items[0].expiresAt, baseDate.addingTimeInterval(30 * 60))

        store.applyExpirationPolicy(autoExpireMinutes: 0)
        XCTAssertNil(store.items[0].expiresAt)
    }

    func testApplyExpirationPolicyLeavesNotchFilesWithoutExpiry() {
        var store = FileShelfStore(items: [
            ShelfItem(fileURL: URL(fileURLWithPath: "/Users/alice/own.txt")),
            ShelfItem(fileURL: URL(fileURLWithPath: "/Users/alice/notch.txt"))
        ])

        store.applyExpirationPolicy(autoExpireMinutes: 30, neverExpiringPaths: ["/Users/alice/notch.txt"])

        XCTAssertNotNil(store.items[0].expiresAt)
        XCTAssertNil(store.items[1].expiresAt)
    }

    func testDecodeReadableItemsKeepsItemsNextToAnInvalidOne() throws {
        let good = ShelfItem(fileURL: URL(fileURLWithPath: "/Users/alice/a.txt"))
        let bad = ShelfItem(fileURL: URL(fileURLWithPath: "/Users/alice/b.txt"), kind: .textSnippet)
        let json = String(decoding: try FileShelfStore(items: [good, bad]).encodeJSON(), as: UTF8.self)
        let data = Data(json.replacingOccurrences(of: "textSnippet", with: "fromTheFuture").utf8)

        XCTAssertThrowsError(try FileShelfStore.decodeJSON(data))
        XCTAssertEqual(FileShelfStore.decodeReadableItems(data).items.map(\.id), [good.id])
        XCTAssertTrue(FileShelfStore.decodeReadableItems(Data("junk".utf8)).isEmpty)
    }

    func testFormatByteCountRollsOverInsteadOfShowingAThousand() {
        XCTAssertEqual(ShelfItem.formatByteCount(999), "999 B")
        XCTAssertEqual(ShelfItem.formatByteCount(999_400), "999 KB")
        XCTAssertEqual(ShelfItem.formatByteCount(999_700), "1.0 MB")
    }

    // MARK: - DragShakeDetector

    func testHorizontalShakeTriggersOnThirdReversal() {
        var detector = DragShakeDetector(
            windowSeconds: 0.7,
            minimumSegmentDistance: 30,
            requiredReversals: 3,
            cooldownSeconds: 1.0
        )

        XCTAssertFalse(detector.record(x: 100, y: 200, timestamp: 0.00))
        // Initial right stroke (confirmed +X)
        XCTAssertFalse(detector.record(x: 150, y: 200, timestamp: 0.08))
        // Reversal 1: left
        XCTAssertFalse(detector.record(x: 100, y: 200, timestamp: 0.16))
        // Reversal 2: right
        XCTAssertFalse(detector.record(x: 160, y: 200, timestamp: 0.24))
        // Reversal 3: left -> triggers!
        XCTAssertTrue(detector.record(x: 100, y: 200, timestamp: 0.32))
    }

    func testVerticalShakeTriggersOnThirdReversal() {
        var detector = DragShakeDetector(
            windowSeconds: 0.7,
            minimumSegmentDistance: 25,
            requiredReversals: 3,
            cooldownSeconds: 1.0
        )

        XCTAssertFalse(detector.record(x: 300, y: 100, timestamp: 1.00))
        XCTAssertFalse(detector.record(x: 300, y: 145, timestamp: 1.08))
        XCTAssertFalse(detector.record(x: 300, y: 100, timestamp: 1.16))
        XCTAssertFalse(detector.record(x: 300, y: 150, timestamp: 1.24))
        XCTAssertTrue(detector.record(x: 300, y: 100, timestamp: 1.32))
    }

    func testSteadyDragAndMicroJitterDoNotTriggerShake() {
        var detector = DragShakeDetector(
            windowSeconds: 0.7,
            minimumSegmentDistance: 28,
            requiredReversals: 3,
            cooldownSeconds: 1.0
        )

        // Steady horizontal drag across the screen
        for step in 0..<20 {
            XCTAssertFalse(detector.record(x: Double(step * 40), y: 200, timestamp: Double(step) * 0.03))
        }

        // Tiny back-and-forth jitter (< 28 pt)
        detector.reset()
        XCTAssertFalse(detector.record(x: 100, y: 100, timestamp: 2.00))
        for step in 1...10 {
            let x = step.isMultiple(of: 2) ? 100.0 : 112.0
            XCTAssertFalse(detector.record(x: x, y: 100, timestamp: 2.00 + Double(step) * 0.04))
        }
    }

    func testSlowReversalsOutsideWindowDoNotTriggerShake() {
        var detector = DragShakeDetector(
            windowSeconds: 0.4,
            minimumSegmentDistance: 25,
            requiredReversals: 3,
            cooldownSeconds: 1.0,
            maxIdleGapSeconds: 0.5
        )

        XCTAssertFalse(detector.record(x: 100, y: 100, timestamp: 0.0))
        XCTAssertFalse(detector.record(x: 150, y: 100, timestamp: 0.25))
        XCTAssertFalse(detector.record(x: 100, y: 100, timestamp: 0.50)) // rev 1 at 0.50
        XCTAssertFalse(detector.record(x: 150, y: 100, timestamp: 0.75)) // rev 2 at 0.75
        XCTAssertFalse(detector.record(x: 100, y: 100, timestamp: 1.00)) // rev 1 expired (> 0.4s ago)
    }

    func testShakeCooldownSuppressesImmediateRetrigger() {
        var detector = DragShakeDetector(
            windowSeconds: 0.7,
            minimumSegmentDistance: 25,
            requiredReversals: 3,
            cooldownSeconds: 1.0
        )

        // Trigger at t = 0.32
        _ = detector.record(x: 100, y: 100, timestamp: 0.00)
        _ = detector.record(x: 150, y: 100, timestamp: 0.08)
        _ = detector.record(x: 100, y: 100, timestamp: 0.16)
        _ = detector.record(x: 150, y: 100, timestamp: 0.24)
        XCTAssertTrue(detector.record(x: 100, y: 100, timestamp: 0.32))

        // Immediate second shake inside 1.0s cooldown must NOT trigger
        XCTAssertFalse(detector.record(x: 150, y: 100, timestamp: 0.40))
        XCTAssertFalse(detector.record(x: 100, y: 100, timestamp: 0.48))
        XCTAssertFalse(detector.record(x: 150, y: 100, timestamp: 0.56))
        XCTAssertFalse(detector.record(x: 100, y: 100, timestamp: 0.64))

        // After cooldown elapses (t >= 1.32), another shake triggers
        XCTAssertFalse(detector.record(x: 100, y: 100, timestamp: 1.40))
        XCTAssertFalse(detector.record(x: 150, y: 100, timestamp: 1.48))
        XCTAssertFalse(detector.record(x: 100, y: 100, timestamp: 1.56))
        XCTAssertFalse(detector.record(x: 150, y: 100, timestamp: 1.64))
        XCTAssertTrue(detector.record(x: 100, y: 100, timestamp: 1.72))
    }

    func testHighPollingRateOnePointStepsTriggerShakeWithoutDroppingDeltas() {
        var detector = DragShakeDetector(
            windowSeconds: 0.7,
            minimumSegmentDistance: 28,
            requiredReversals: 3,
            cooldownSeconds: 1.0
        )

        var x = 200.0
        var t = 0.0
        let dt = 0.002 // 500 Hz polling rate
        XCTAssertFalse(detector.record(x: x, y: 200, timestamp: t))

        let directions: [Double] = [1, -1, 1, -1]
        var triggered = false
        for dir in directions {
            for _ in 0..<32 {
                x += dir * 1.0
                t += dt
                if detector.record(x: x, y: 200, timestamp: t) {
                    triggered = true
                    break
                }
            }
            if triggered { break }
        }
        XCTAssertTrue(triggered, "1.0pt high-Hz steps must accumulate and trigger shake detection")

        // Sub-1.5pt oscillating micro-jitter must still not trigger.
        detector.reset()
        XCTAssertFalse(detector.record(x: 200, y: 200, timestamp: 2.0))
        for step in 1...60 {
            let jitterX = step.isMultiple(of: 2) ? 200.0 : 200.8
            XCTAssertFalse(detector.record(x: jitterX, y: 200, timestamp: 2.0 + Double(step) * dt))
        }
    }

    func testShakeDetectorIgnoresNonFiniteCoordinates() {
        var detector = DragShakeDetector()
        XCTAssertFalse(detector.record(x: .nan, y: 100, timestamp: 0.1))
        XCTAssertFalse(detector.record(x: 100, y: .infinity, timestamp: 0.2))
        XCTAssertFalse(detector.record(x: 100, y: 100, timestamp: .nan))
    }

    // MARK: - ShelfPlacementCalculator

    private let mainBounds = ShelfRect(x: 0, y: 0, width: 1440, height: 900)

    func testEdgePlacementsDockAtExpectedEdges() {
        let cursor = ShelfPoint(x: 700, y: 450)

        let left = ShelfPlacementCalculator.frame(
            edge: .left, width: 296, height: 400, visibleBounds: mainBounds, cursor: cursor, edgeInset: 12
        )
        XCTAssertEqual(left, ShelfRect(x: 12, y: 250, width: 296, height: 400))

        let right = ShelfPlacementCalculator.frame(
            edge: .right, width: 296, height: 400, visibleBounds: mainBounds, cursor: cursor, edgeInset: 12
        )
        XCTAssertEqual(right, ShelfRect(x: 1132, y: 250, width: 296, height: 400))

        let top = ShelfPlacementCalculator.frame(
            edge: .top, width: 540, height: 220, visibleBounds: mainBounds, cursor: cursor, edgeInset: 12
        )
        XCTAssertEqual(top, ShelfRect(x: 430, y: 668, width: 540, height: 220))

        let bottom = ShelfPlacementCalculator.frame(
            edge: .bottom, width: 540, height: 220, visibleBounds: mainBounds, cursor: cursor, edgeInset: 12
        )
        XCTAssertEqual(bottom, ShelfRect(x: 430, y: 12, width: 540, height: 220))
    }

    func testNearCursorPlacesRightAndFlipsLeftNearRightEdge() {
        let mid = ShelfPlacementCalculator.frame(
            edge: .nearCursor, width: 200, height: 214, visibleBounds: mainBounds, cursor: ShelfPoint(x: 500, y: 450)
        )
        XCTAssertEqual(mid.minX, 516)
        XCTAssertEqual(mid.midY, 450)

        let nearRight = ShelfPlacementCalculator.frame(
            edge: .nearCursor, width: 200, height: 214, visibleBounds: mainBounds, cursor: ShelfPoint(x: 1380, y: 450)
        )
        XCTAssertEqual(nearRight.maxX, 1364)

        let noCursor = ShelfPlacementCalculator.frame(
            edge: .nearCursor, width: 200, height: 214, visibleBounds: mainBounds, cursor: nil
        )
        XCTAssertEqual(noCursor, ShelfRect(x: 620, y: 343, width: 200, height: 214))
    }

    func testResizedInPlacePreservesTopCenterAnchorAndClampsToVisibleBounds() {
        let compactFrame = ShelfRect(x: 500, y: 400, width: 200, height: 214)
        let expanded = ShelfPlacementCalculator.resizedInPlace(
            from: compactFrame,
            newWidth: 276,
            newHeight: 356,
            visibleBounds: mainBounds
        )
        XCTAssertEqual(expanded.midX, compactFrame.midX)
        XCTAssertEqual(expanded.maxY, compactFrame.maxY)
        XCTAssertEqual(expanded.width, 276)
        XCTAssertEqual(expanded.height, 356)

        // Near bottom-right corner, expansion must remain strictly inside visible bounds.
        let cornerFrame = ShelfRect(x: 1220, y: 30, width: 200, height: 214)
        let clamped = ShelfPlacementCalculator.resizedInPlace(
            from: cornerFrame,
            newWidth: 276,
            newHeight: 356,
            visibleBounds: mainBounds
        )
        XCTAssertGreaterThanOrEqual(clamped.minX, mainBounds.minX)
        XCTAssertGreaterThanOrEqual(clamped.minY, mainBounds.minY)
        XCTAssertLessThanOrEqual(clamped.maxX, mainBounds.maxX)
        XCTAssertLessThanOrEqual(clamped.maxY, mainBounds.maxY)
    }

    func testAllEdgesClampStrictlyInsideVisibleBoundsIncludingOversizedPanels() {
        let extremeCursors: [ShelfPoint?] = [
            nil,
            ShelfPoint(x: -500, y: -500),
            ShelfPoint(x: 0, y: 0),
            ShelfPoint(x: 1440, y: 900),
            ShelfPoint(x: 9999, y: 9999)
        ]

        for edge in ShelfEdge.allCases {
            for cursor in extremeCursors {
                let frame = ShelfPlacementCalculator.frame(
                    edge: edge,
                    width: 400,
                    height: 450,
                    visibleBounds: mainBounds,
                    cursor: cursor
                )
                XCTAssertGreaterThanOrEqual(frame.minX, mainBounds.minX)
                XCTAssertGreaterThanOrEqual(frame.minY, mainBounds.minY)
                XCTAssertLessThanOrEqual(frame.maxX, mainBounds.maxX)
                XCTAssertLessThanOrEqual(frame.maxY, mainBounds.maxY)
            }
        }

        let tinyBounds = ShelfRect(x: 100, y: 50, width: 200, height: 150)
        let oversized = ShelfPlacementCalculator.frame(
            edge: .right,
            width: 600,
            height: 500,
            visibleBounds: tinyBounds,
            cursor: ShelfPoint(x: 150, y: 100)
        )
        XCTAssertEqual(oversized, tinyBounds)
    }

    func testMultiDisplayScreenIndexAndEdgeHoverDetection() {
        let screens = [
            ShelfRect(x: 0, y: 0, width: 1440, height: 900),
            ShelfRect(x: 1440, y: 0, width: 1920, height: 1080),
            ShelfRect(x: -1280, y: 0, width: 1280, height: 1024)
        ]

        XCTAssertEqual(ShelfPlacementCalculator.screenIndex(for: ShelfPoint(x: 500, y: 500), in: screens), 0)
        XCTAssertEqual(ShelfPlacementCalculator.screenIndex(for: ShelfPoint(x: 2000, y: 500), in: screens), 1)
        XCTAssertEqual(ShelfPlacementCalculator.screenIndex(for: ShelfPoint(x: -50, y: 500), in: screens), 2)
        XCTAssertEqual(ShelfPlacementCalculator.screenIndex(for: ShelfPoint(x: 9000, y: 500), in: screens), 1)
        XCTAssertNil(ShelfPlacementCalculator.screenIndex(for: ShelfPoint(x: 0, y: 0), in: []))

        let screen = screens[0]
        XCTAssertTrue(ShelfPlacementCalculator.isPointNearEdge(ShelfPoint(x: 5, y: 400), edge: .left, in: screen, threshold: 12))
        XCTAssertFalse(ShelfPlacementCalculator.isPointNearEdge(ShelfPoint(x: 50, y: 400), edge: .left, in: screen, threshold: 12))

        XCTAssertTrue(ShelfPlacementCalculator.isPointNearEdge(ShelfPoint(x: 1435, y: 400), edge: .right, in: screen, threshold: 12))
        XCTAssertTrue(ShelfPlacementCalculator.isPointNearEdge(ShelfPoint(x: 500, y: 892), edge: .top, in: screen, threshold: 12))
        XCTAssertTrue(ShelfPlacementCalculator.isPointNearEdge(ShelfPoint(x: 500, y: 6), edge: .bottom, in: screen, threshold: 12))
        XCTAssertTrue(ShelfPlacementCalculator.isPointNearEdge(ShelfPoint(x: 4, y: 400), edge: .nearCursor, in: screen, threshold: 12))
        XCTAssertTrue(ShelfPlacementCalculator.isPointNearEdge(ShelfPoint(x: 1438, y: 400), edge: .nearCursor, in: screen, threshold: 12))
        XCTAssertFalse(ShelfPlacementCalculator.isPointNearEdge(ShelfPoint(x: -5, y: 400), edge: .left, in: screen, threshold: 12))
    }

    // MARK: - Quick Send Actions & Dock Placement

    func testQuickSendActionDefaultsSanitizationAndCodableRoundTrip() throws {
        let config = FileShelfConfiguration()
        XCTAssertTrue(config.showQuickSendDock)
        XCTAssertEqual(config.quickSendActions, ShelfQuickAction.defaultActions)
        XCTAssertEqual(config.quickSendActions.count, 4)

        let slack = ShelfQuickAction.application(
            bundleIdentifier: "com.tinyspeck.slackmacgap",
            appPath: "/Applications/Slack.app",
            displayName: "Slack"
        )
        let duplicateSlack = ShelfQuickAction.application(
            bundleIdentifier: "COM.TINYSPECK.SLACKMACGAP",
            appPath: "/Applications/Slack.app",
            displayName: "Slack Duplicate"
        )
        let invalidApp = ShelfQuickAction.application(bundleIdentifier: " ", appPath: nil, displayName: "Broken")

        let sanitized = ShelfQuickAction.sanitized([
            .airDrop,
            .airDrop,
            slack,
            duplicateSlack,
            invalidApp,
            .messages,
            .mail,
            .shareSheet,
            .copyToClipboard,
            ShelfQuickAction.application(bundleIdentifier: "com.app.1", displayName: "App 1"),
            ShelfQuickAction.application(bundleIdentifier: "com.app.2", displayName: "App 2"),
            ShelfQuickAction.application(bundleIdentifier: "com.app.3", displayName: "App 3"),
            ShelfQuickAction.application(bundleIdentifier: "com.app.4", displayName: "App 4")
        ])

        XCTAssertEqual(sanitized.count, ShelfQuickAction.maxActions)
        XCTAssertEqual(sanitized.filter { $0.id == slack.id }.count, 1)
        XCTAssertFalse(sanitized.contains(where: { $0.displayName == "Broken" }))

        var customConfig = FileShelfConfiguration(
            showQuickSendDock: false,
            quickSendActions: [.airDrop, slack, .mail]
        )
        let data = try JSONEncoder().encode(customConfig)
        let decoded = try JSONDecoder().decode(FileShelfConfiguration.self, from: data)
        XCTAssertEqual(decoded, customConfig)

        // Unknown future action kind in JSON should be skipped without losing valid entries.
        let mixedJSON = """
        {
            "configVersion": 2,
            "showQuickSendDock": true,
            "quickSendActions": [
                { "kind": { "type": "airDrop" } },
                { "kind": { "type": "futureQuantumBeam" } },
                { "kind": { "type": "mail" } }
            ]
        }
        """
        let lossyDecoded = try JSONDecoder().decode(FileShelfConfiguration.self, from: Data(mixedJSON.utf8))
        XCTAssertEqual(lossyDecoded.quickSendActions, [.airDrop, .mail])

        customConfig.quickSendActions = [.mail, .mail]
        XCTAssertEqual(customConfig.quickSendActions, [.mail])
    }

    func testQuickDockPlacementCentersBelowAndFlipsAboveNearBottomEdge() {
        let visible = ShelfRect(x: 0, y: 0, width: 1440, height: 900)
        let midShelf = ShelfRect(x: 620, y: 340, width: 200, height: 214)

        let below = ShelfPlacementCalculator.quickDockFrame(
            forShelfFrame: midShelf,
            dockWidth: 276,
            dockHeight: 92,
            gap: 8,
            visibleBounds: visible,
            edgeInset: 12
        )
        XCTAssertFalse(below.isAboveShelf)
        XCTAssertEqual(below.frame.midX, midShelf.midX, accuracy: 0.01)
        XCTAssertEqual(below.frame.maxY, midShelf.minY - 8, accuracy: 0.01)

        // Shelf resting near bottom edge must flip the dock cleanly above the shelf.
        let bottomShelf = ShelfRect(x: 620, y: 16, width: 200, height: 214)
        let flipped = ShelfPlacementCalculator.quickDockFrame(
            forShelfFrame: bottomShelf,
            dockWidth: 276,
            dockHeight: 92,
            gap: 8,
            visibleBounds: visible,
            edgeInset: 12
        )
        XCTAssertTrue(flipped.isAboveShelf)
        XCTAssertEqual(flipped.frame.minY, bottomShelf.maxY + 8, accuracy: 0.01)

        // Shelf hugging right edge must clamp expanded dock inside screen bounds.
        let rightShelf = ShelfRect(x: 1228, y: 340, width: 200, height: 214)
        let clamped = ShelfPlacementCalculator.quickDockFrame(
            forShelfFrame: rightShelf,
            dockWidth: 320,
            dockHeight: 92,
            gap: 8,
            visibleBounds: visible,
            edgeInset: 12
        )
        XCTAssertLessThanOrEqual(clamped.frame.maxX, visible.maxX - 12 + 0.01)
        XCTAssertGreaterThanOrEqual(clamped.frame.minX, visible.minX + 12 - 0.01)
    }
}
