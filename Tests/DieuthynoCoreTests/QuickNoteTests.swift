import XCTest
@testable import DieuthynoCore

final class QuickNoteTests: XCTestCase {
    private var tempDirectory: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("QuickNoteTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDirectory {
            try? FileManager.default.removeItem(at: tempDirectory)
        }
        tempDirectory = nil
        try super.tearDownWithError()
    }

    // MARK: - Configuration

    func testDefaultConfigurationMatchesSpec() {
        let config = QuickNoteConfiguration()

        XCTAssertTrue(config.isEnabled)
        XCTAssertEqual(config.toggleShortcut, GlobalHotkey(keyCode: 45, modifiers: [.option, .command]))
        XCTAssertEqual(config.toggleShortcut?.displayString, "⌥⌘N")
        XCTAssertEqual(config.fontSize, 14)
        XCTAssertFalse(config.useMonospaceFont)
        XCTAssertTrue(config.dismissOnBlur)
        XCTAssertTrue(config.dismissOnEscape)
        XCTAssertFalse(config.openNoteOnTileClick)
        XCTAssertEqual(config.panelWidth, 420)
        XCTAssertEqual(config.panelHeight, 280)
        XCTAssertEqual(config.placement, .centerOfActiveScreen)
        XCTAssertNil(config.lastOriginX)
        XCTAssertNil(config.lastOriginY)
        XCTAssertNil(config.lastOrigin)
        XCTAssertEqual(config.customFilePath, "")
    }

    func testDefaultShortcutIsValidGlobalShortcut() {
        XCTAssertTrue(QuickNoteConfiguration.defaultToggleShortcut.isValidGlobalShortcut)
    }

    func testInitClampsOutOfRangeValues() {
        let config = QuickNoteConfiguration(fontSize: 1, panelWidth: 99_999, panelHeight: 0)

        XCTAssertEqual(config.fontSize, 11)
        XCTAssertEqual(config.panelWidth, 900)
        XCTAssertEqual(config.panelHeight, 180)
    }

    func testMutationClampsThroughDidSet() {
        var config = QuickNoteConfiguration()

        config.fontSize = 100
        XCTAssertEqual(config.fontSize, 24)
        config.fontSize = -5
        XCTAssertEqual(config.fontSize, 11)
        config.fontSize = 17
        XCTAssertEqual(config.fontSize, 17)

        config.panelWidth = 10
        XCTAssertEqual(config.panelWidth, 280)
        config.panelWidth = 5_000
        XCTAssertEqual(config.panelWidth, 900)

        config.panelHeight = 5_000
        XCTAssertEqual(config.panelHeight, 700)
        config.panelHeight = 1
        XCTAssertEqual(config.panelHeight, 180)
    }

    func testClampHelpersHandleNonFiniteValues() {
        XCTAssertEqual(QuickNoteConfiguration.clampFontSize(.nan), QuickNoteConfiguration.defaultFontSize)
        XCTAssertEqual(QuickNoteConfiguration.clampPanelWidth(.nan), QuickNoteConfiguration.defaultPanelWidth)
        XCTAssertEqual(QuickNoteConfiguration.clampPanelHeight(.nan), QuickNoteConfiguration.defaultPanelHeight)
    }

    func testCodableRoundTripPreservesEveryField() throws {
        let original = QuickNoteConfiguration(
            isEnabled: false,
            toggleShortcut: GlobalHotkey(keyCode: 11, modifiers: [.control, .shift]),
            fontSize: 18,
            useMonospaceFont: true,
            dismissOnBlur: false,
            dismissOnEscape: false,
            openNoteOnTileClick: true,
            panelWidth: 640,
            panelHeight: 360,
            placement: .rememberLastPosition,
            lastOriginX: 123.5,
            lastOriginY: -42,
            customFilePath: "~/Notes/scratch.md"
        )

        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(QuickNoteConfiguration.self, from: data)

        XCTAssertEqual(decoded, original)
        XCTAssertEqual(decoded.lastOrigin, QuickNotePoint(x: 123.5, y: -42))
    }

    func testClearedShortcutSurvivesRoundTrip() throws {
        var config = QuickNoteConfiguration()
        config.toggleShortcut = nil

        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(QuickNoteConfiguration.self, from: data)

        XCTAssertNil(decoded.toggleShortcut, "A cleared shortcut must not revert to the default after reload")
    }

    func testMissingKeysFallBackToDefaults() throws {
        let decoded = try JSONDecoder().decode(QuickNoteConfiguration.self, from: Data("{}".utf8))

        XCTAssertEqual(decoded, QuickNoteConfiguration())
        XCTAssertEqual(decoded.toggleShortcut, QuickNoteConfiguration.defaultToggleShortcut)
    }

    func testDecodingClampsOutOfRangeValues() throws {
        let json = #"{"fontSize": 99, "panelWidth": 10, "panelHeight": 99999}"#
        let decoded = try JSONDecoder().decode(QuickNoteConfiguration.self, from: Data(json.utf8))

        XCTAssertEqual(decoded.fontSize, 24)
        XCTAssertEqual(decoded.panelWidth, 280)
        XCTAssertEqual(decoded.panelHeight, 700)
    }

    func testDecodingUnknownPlacementFallsBackToCenter() throws {
        let unknown = try JSONDecoder().decode(
            QuickNoteConfiguration.self,
            from: Data(#"{"placement": "bogus"}"#.utf8)
        )
        XCTAssertEqual(unknown.placement, .centerOfActiveScreen)

        let known = try JSONDecoder().decode(
            QuickNoteConfiguration.self,
            from: Data(#"{"placement": "nearCursor"}"#.utf8)
        )
        XCTAssertEqual(known.placement, .nearCursor)
    }

    func testLastOriginRequiresBothFiniteCoordinates() {
        var config = QuickNoteConfiguration()
        config.lastOriginX = 10
        XCTAssertNil(config.lastOrigin)

        config.lastOriginY = 20
        XCTAssertEqual(config.lastOrigin, QuickNotePoint(x: 10, y: 20))

        config.lastOriginY = .infinity
        XCTAssertNil(config.lastOrigin)
    }

    func testPlacementDisplayNames() {
        XCTAssertEqual(QuickNotePlacement.centerOfActiveScreen.displayName, "Center of Active Screen")
        XCTAssertEqual(QuickNotePlacement.rememberLastPosition.displayName, "Remember Last Position")
        XCTAssertEqual(QuickNotePlacement.nearCursor.displayName, "Near Cursor")
        XCTAssertEqual(QuickNotePlacement.allCases.count, 3)
    }

    // MARK: - Store

    func testSaveThenLoadRoundTrips() throws {
        let store = QuickNoteStore(fileURL: tempDirectory.appendingPathComponent("note.md"))

        try store.save("Buy milk\nCall Sam")

        XCTAssertTrue(store.fileExists)
        XCTAssertEqual(store.load(), "Buy milk\nCall Sam")
    }

    func testLoadMissingFileReturnsEmptyString() throws {
        let store = QuickNoteStore(fileURL: tempDirectory.appendingPathComponent("missing.md"))

        XCTAssertFalse(store.fileExists)
        XCTAssertEqual(store.load(), "")
        XCTAssertEqual(try store.loadOrThrow(), "")
        XCTAssertNil(store.modificationDate())
    }

    func testLoadOrThrowReturnsContentAndRethrowsNonMissingReadErrors() throws {
        let noteURL = tempDirectory.appendingPathComponent("existing.md")
        let noteStore = QuickNoteStore(fileURL: noteURL)
        try noteStore.save("Important note")
        XCTAssertEqual(try noteStore.loadOrThrow(), "Important note")

        // Reading a directory as a file produces a non-ENOENT read error and must not be swallowed.
        let directoryURL = tempDirectory.appendingPathComponent("not-a-file", isDirectory: true)
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let unreadableStore = QuickNoteStore(fileURL: directoryURL)
        XCTAssertThrowsError(try unreadableStore.loadOrThrow())
    }

    func testSaveOverwritesExistingContent() throws {
        let store = QuickNoteStore(fileURL: tempDirectory.appendingPathComponent("note.md"))

        try store.save("first version that is quite a bit longer")
        try store.save("second")

        XCTAssertEqual(store.load(), "second")
    }

    func testSaveLeavesNoTemporaryFilesBehind() throws {
        let folder = tempDirectory.appendingPathComponent("atomic", isDirectory: true)
        let store = QuickNoteStore(fileURL: folder.appendingPathComponent("note.md"))

        try store.save("one")
        try store.save("two")
        try store.save("three")

        let contents = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        XCTAssertEqual(contents, ["note.md"])
    }

    func testEmptyTextRoundTrips() throws {
        let store = QuickNoteStore(fileURL: tempDirectory.appendingPathComponent("note.md"))

        try store.save("something")
        try store.save("")

        XCTAssertTrue(store.fileExists)
        XCTAssertEqual(store.load(), "")
    }

    func testUnicodeRoundTrips() throws {
        let store = QuickNoteStore(fileURL: tempDirectory.appendingPathComponent("note.md"))
        let text = "héllo 👋🏽 wörld\n日本語のメモ\n\u{202E}rtl\n\ttabbed"

        try store.save(text)

        XCTAssertEqual(store.load(), text)
    }

    func testSaveCreatesMissingParentDirectories() throws {
        let url = tempDirectory.appendingPathComponent("a/b/c/note.md")
        let store = QuickNoteStore(fileURL: url)

        try store.save("deep")

        XCTAssertEqual(store.load(), "deep")
    }

    func testSaveThrowsWhenParentIsAFile() throws {
        let blocker = tempDirectory.appendingPathComponent("blocker")
        try Data("x".utf8).write(to: blocker)
        let store = QuickNoteStore(fileURL: blocker.appendingPathComponent("note.md"))

        XCTAssertThrowsError(try store.save("nope"))
    }

    func testLoadToleratesInvalidUTF8() throws {
        let url = tempDirectory.appendingPathComponent("binary.md")
        try Data([0xFF, 0xFE, 0x41]).write(to: url)
        let store = QuickNoteStore(fileURL: url)

        let loaded = store.load()

        XCTAssertTrue(loaded.hasSuffix("A"))
    }

    func testLoadOrThrowRejectsTextThatWouldBeDamagedBySaving() throws {
        let url = tempDirectory.appendingPathComponent("latin1.txt")
        try Data([0x63, 0x61, 0x66, 0xE9]).write(to: url) // "café" in Latin-1

        XCTAssertThrowsError(try QuickNoteStore(fileURL: url).loadOrThrow()) { error in
            XCTAssertEqual(error as? QuickNoteStoreError, .notUTF8)
        }
    }

    func testLoadOrThrowKeepsByteOrderMark() throws {
        let url = tempDirectory.appendingPathComponent("bom.txt")
        let original = Data([0xEF, 0xBB, 0xBF, 0x68, 0x69])
        try original.write(to: url)
        let store = QuickNoteStore(fileURL: url)

        try store.save(try store.loadOrThrow())

        XCTAssertEqual(try Data(contentsOf: url), original)
    }

    func testModificationDateIsRecentAfterSave() throws {
        let store = QuickNoteStore(fileURL: tempDirectory.appendingPathComponent("note.md"))

        try store.save("hello")

        let date = try XCTUnwrap(store.modificationDate())
        XCTAssertLessThan(abs(date.timeIntervalSinceNow), 60)
    }

    func testDefaultDirectoryIsDieuthynoFolderInApplicationSupport() {
        let directory = QuickNoteStore.defaultDirectory()

        XCTAssertEqual(directory.lastPathComponent, "dieuthyno")
        XCTAssertEqual(QuickNoteStore.defaultFileName, "quick-note.md")
    }

    func testResolveFileURLUsesDefaultForEmptyOrBlankPath() {
        let defaultDirectory = tempDirectory.appendingPathComponent("default", isDirectory: true)
        let expected = defaultDirectory.appendingPathComponent("quick-note.md").path

        XCTAssertEqual(QuickNoteStore.resolveFileURL(customPath: "", defaultDirectory: defaultDirectory).path, expected)
        XCTAssertEqual(QuickNoteStore.resolveFileURL(customPath: "   \n", defaultDirectory: defaultDirectory).path, expected)
    }

    func testResolveFileURLKeepsAbsoluteFilePath() {
        let defaultDirectory = tempDirectory.appendingPathComponent("default", isDirectory: true)
        let target = tempDirectory.appendingPathComponent("elsewhere/todo.md").path

        let resolved = QuickNoteStore.resolveFileURL(customPath: target, defaultDirectory: defaultDirectory)

        XCTAssertEqual(resolved.path, target)
    }

    func testResolveFileURLExpandsTilde() {
        let defaultDirectory = tempDirectory.appendingPathComponent("default", isDirectory: true)

        let resolved = QuickNoteStore.resolveFileURL(
            customPath: "~/QuickNoteTests-nonexistent/n.md",
            defaultDirectory: defaultDirectory
        )

        let expected = ("~/QuickNoteTests-nonexistent/n.md" as NSString).expandingTildeInPath
        XCTAssertEqual(resolved.path, expected)
        XCTAssertTrue(resolved.path.hasPrefix("/"))
        XCTAssertFalse(resolved.path.contains("~"))
    }

    func testResolveFileURLResolvesRelativePathAgainstDefaultDirectory() {
        let defaultDirectory = tempDirectory.appendingPathComponent("default", isDirectory: true)

        let resolved = QuickNoteStore.resolveFileURL(customPath: "sub/n.md", defaultDirectory: defaultDirectory)

        XCTAssertEqual(resolved.path, defaultDirectory.appendingPathComponent("sub/n.md").path)
    }

    func testResolveFileURLAppendsFileNameForTrailingSlash() {
        let defaultDirectory = tempDirectory.appendingPathComponent("default", isDirectory: true)
        let folder = tempDirectory.appendingPathComponent("notes").path + "/"

        let resolved = QuickNoteStore.resolveFileURL(customPath: folder, defaultDirectory: defaultDirectory)

        XCTAssertEqual(
            resolved.path,
            tempDirectory.appendingPathComponent("notes/quick-note.md").path
        )
    }

    func testResolveFileURLAppendsFileNameForExistingDirectory() throws {
        let defaultDirectory = tempDirectory.appendingPathComponent("default", isDirectory: true)
        let folder = tempDirectory.appendingPathComponent("existing", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let resolved = QuickNoteStore.resolveFileURL(customPath: folder.path, defaultDirectory: defaultDirectory)

        XCTAssertEqual(resolved.path, folder.appendingPathComponent("quick-note.md").path)
    }

    // MARK: - Stats

    func testStatsForEmptyText() {
        let stats = QuickNoteStats(text: "")

        XCTAssertTrue(stats.isEmpty)
        XCTAssertEqual(stats.characterCount, 0)
        XCTAssertEqual(stats.wordCount, 0)
        XCTAssertEqual(stats.lineCount, 0)
        XCTAssertEqual(stats.preview, "")
        XCTAssertEqual(stats, .empty)
    }

    func testStatsCountsCharactersWordsAndLines() {
        let stats = QuickNoteStats(text: "Hello world\nSecond line\n\nThird")

        XCTAssertFalse(stats.isEmpty)
        XCTAssertEqual(stats.characterCount, 30)
        XCTAssertEqual(stats.wordCount, 5)
        XCTAssertEqual(stats.lineCount, 4)
    }

    func testTrailingNewlineDoesNotAddALine() {
        XCTAssertEqual(QuickNoteStats.countLines(in: "a"), 1)
        XCTAssertEqual(QuickNoteStats.countLines(in: "a\n"), 1)
        XCTAssertEqual(QuickNoteStats.countLines(in: "a\nb\n"), 2)
        XCTAssertEqual(QuickNoteStats.countLines(in: "a\n\nb"), 3)
        XCTAssertEqual(QuickNoteStats.countLines(in: "a\r\nb"), 2)
        XCTAssertEqual(QuickNoteStats.countLines(in: ""), 0)
    }

    func testStatsHandleUnicodeGraphemesAndWords() {
        let stats = QuickNoteStats(text: "héllo 👋🏽 wörld")

        XCTAssertEqual(stats.characterCount, 13)
        XCTAssertEqual(stats.wordCount, 3)
    }

    func testWhitespaceOnlyTextHasNoWords() {
        let stats = QuickNoteStats(text: "  \n\t \n ")

        XCTAssertEqual(stats.wordCount, 0)
        XCTAssertEqual(stats.preview, "")
        XCTAssertFalse(stats.isEmpty)
    }

    func testCountLabelsPluralize() {
        XCTAssertEqual(QuickNoteStats(text: "").wordCountLabel, "0 words")
        XCTAssertEqual(QuickNoteStats(text: "one").wordCountLabel, "1 word")
        XCTAssertEqual(QuickNoteStats(text: "one two").wordCountLabel, "2 words")
        XCTAssertEqual(QuickNoteStats(text: "a").characterCountLabel, "1 character")
        XCTAssertEqual(QuickNoteStats(text: "ab").characterCountLabel, "2 characters")
    }

    func testPreviewKeepsFirstThreeNonBlankLines() {
        let text = "one\n\n  two  \nthree\nfour"

        XCTAssertEqual(QuickNoteStats(text: text).preview, "one\ntwo\nthree")
    }

    func testPreviewRespectsCustomLineLimit() {
        let text = "one\ntwo\nthree"

        XCTAssertEqual(QuickNoteStats.makePreview(of: text, maxLines: 1), "one")
        XCTAssertEqual(QuickNoteStats.makePreview(of: text, maxLines: 0), "")
    }

    func testPreviewTruncatesLongTextWithEllipsis() {
        let long = String(repeating: "a", count: 300)

        XCTAssertEqual(QuickNoteStats.makePreview(of: long, maxLines: 3, maxCharacters: 10), "aaaaaaaaaa…")
        XCTAssertEqual(QuickNoteStats(text: long).preview.count, 201)
    }

    func testPreviewLeavesShortTextUntouched() {
        XCTAssertEqual(QuickNoteStats.makePreview(of: "short", maxLines: 3, maxCharacters: 10), "short")
    }

    func testPreviewBoundaryTruncationMatchesExactCharacterLimit() {
        XCTAssertEqual(QuickNoteStats.makePreview(of: "1234567890", maxLines: 3, maxCharacters: 10), "1234567890")
        XCTAssertEqual(QuickNoteStats.makePreview(of: "1234567890\n\n   ", maxLines: 3, maxCharacters: 10), "1234567890")
        XCTAssertEqual(QuickNoteStats.makePreview(of: "1234567890\nx", maxLines: 3, maxCharacters: 10), "1234567890…")
        XCTAssertEqual(QuickNoteStats.makePreview(of: "123456789\nx", maxLines: 3, maxCharacters: 10), "123456789…")
        XCTAssertEqual(QuickNoteStats.makePreview(of: "1234567890\nx", maxLines: 1, maxCharacters: 10), "1234567890")
    }

    // MARK: - Frame geometry

    private let mainScreen = QuickNoteRect(x: 0, y: 0, width: 1440, height: 900)

    func testRectEdgesAndDistance() {
        let rect = QuickNoteRect(x: 0, y: 0, width: 10, height: 10)

        XCTAssertEqual(rect.maxX, 10)
        XCTAssertEqual(rect.midY, 5)
        XCTAssertEqual(rect.distance(to: QuickNotePoint(x: 5, y: 5)), 0)
        XCTAssertEqual(rect.distance(to: QuickNotePoint(x: 10, y: 10)), 0)
        XCTAssertEqual(rect.distance(to: QuickNotePoint(x: 13, y: 14)), 5, accuracy: 0.0001)
    }

    func testCenteredPlacementOnOriginScreen() {
        let frame = QuickNoteFrameGeometry.frame(
            placement: .centerOfActiveScreen,
            width: 420,
            height: 280,
            bounds: mainScreen,
            cursor: QuickNotePoint(x: 10, y: 10),
            lastOrigin: nil
        )

        XCTAssertEqual(frame, QuickNoteRect(x: 510, y: 310, width: 420, height: 280))
    }

    func testCenteredPlacementOnOffsetSecondaryScreen() {
        let secondary = QuickNoteRect(x: 1440, y: 100, width: 1920, height: 1080)

        let frame = QuickNoteFrameGeometry.centered(width: 420, height: 280, in: secondary)

        XCTAssertEqual(frame, QuickNoteRect(x: 2190, y: 500, width: 420, height: 280))
    }

    func testCenteredPlacementOnScreenWithNegativeOrigin() {
        let left = QuickNoteRect(x: -1280, y: 0, width: 1280, height: 1024)

        let frame = QuickNoteFrameGeometry.centered(width: 400, height: 300, in: left)

        XCTAssertEqual(frame, QuickNoteRect(x: -840, y: 362, width: 400, height: 300))
    }

    func testClampMovesRectFullyOnScreen() {
        let belowLeft = QuickNoteRect(x: -50, y: -20, width: 420, height: 280)
        XCTAssertEqual(
            QuickNoteFrameGeometry.clamp(belowLeft, into: mainScreen),
            QuickNoteRect(x: 0, y: 0, width: 420, height: 280)
        )

        let aboveRight = QuickNoteRect(x: 1300, y: 800, width: 420, height: 280)
        XCTAssertEqual(
            QuickNoteFrameGeometry.clamp(aboveRight, into: mainScreen),
            QuickNoteRect(x: 1020, y: 620, width: 420, height: 280)
        )

        let inside = QuickNoteRect(x: 100, y: 100, width: 420, height: 280)
        XCTAssertEqual(QuickNoteFrameGeometry.clamp(inside, into: mainScreen), inside)
    }

    func testClampShrinksOversizedRectToScreen() {
        let huge = QuickNoteRect(x: 300, y: 300, width: 2000, height: 1200)

        let clamped = QuickNoteFrameGeometry.clamp(huge, into: mainScreen)

        XCTAssertEqual(clamped, QuickNoteRect(x: 0, y: 0, width: 1440, height: 900))
    }

    func testFramePlacementShrinksPanelLargerThanScreen() {
        let small = QuickNoteRect(x: 0, y: 0, width: 600, height: 400)

        let frame = QuickNoteFrameGeometry.frame(
            placement: .centerOfActiveScreen,
            width: 900,
            height: 700,
            bounds: small,
            cursor: nil,
            lastOrigin: nil
        )

        XCTAssertEqual(frame, QuickNoteRect(x: 0, y: 0, width: 600, height: 400))
    }

    func testRememberLastPositionUsesSavedOrigin() {
        let frame = QuickNoteFrameGeometry.frame(
            placement: .rememberLastPosition,
            width: 420,
            height: 280,
            bounds: mainScreen,
            cursor: nil,
            lastOrigin: QuickNotePoint(x: 100, y: 200)
        )

        XCTAssertEqual(frame, QuickNoteRect(x: 100, y: 200, width: 420, height: 280))
    }

    func testRememberLastPositionWithoutSavedOriginCenters() {
        let frame = QuickNoteFrameGeometry.frame(
            placement: .rememberLastPosition,
            width: 420,
            height: 280,
            bounds: mainScreen,
            cursor: nil,
            lastOrigin: nil
        )

        XCTAssertEqual(frame, QuickNoteRect(x: 510, y: 310, width: 420, height: 280))
    }

    func testRememberLastPositionClampsOffscreenOrigin() {
        let frame = QuickNoteFrameGeometry.frame(
            placement: .rememberLastPosition,
            width: 420,
            height: 280,
            bounds: mainScreen,
            cursor: nil,
            lastOrigin: QuickNotePoint(x: 5000, y: 5000)
        )

        XCTAssertEqual(frame, QuickNoteRect(x: 1020, y: 620, width: 420, height: 280))
    }

    func testNearCursorPlacesPanelBelowAndRightOfCursor() {
        let frame = QuickNoteFrameGeometry.frame(
            placement: .nearCursor,
            width: 420,
            height: 280,
            bounds: mainScreen,
            cursor: QuickNotePoint(x: 500, y: 500),
            lastOrigin: nil
        )

        XCTAssertEqual(frame, QuickNoteRect(x: 514, y: 206, width: 420, height: 280))
    }

    func testNearCursorFlipsLeftAtRightEdge() {
        let frame = QuickNoteFrameGeometry.nearCursor(
            width: 420,
            height: 280,
            cursor: QuickNotePoint(x: 1400, y: 500),
            in: mainScreen
        )

        XCTAssertEqual(frame, QuickNoteRect(x: 966, y: 206, width: 420, height: 280))
    }

    func testNearCursorFlipsAboveAtBottomEdge() {
        let frame = QuickNoteFrameGeometry.nearCursor(
            width: 420,
            height: 280,
            cursor: QuickNotePoint(x: 500, y: 100),
            in: mainScreen
        )

        XCTAssertEqual(frame, QuickNoteRect(x: 514, y: 114, width: 420, height: 280))
    }

    func testNearCursorFlipsInTopRightCorner() {
        let frame = QuickNoteFrameGeometry.nearCursor(
            width: 420,
            height: 280,
            cursor: QuickNotePoint(x: 1430, y: 890),
            in: mainScreen
        )

        XCTAssertEqual(frame, QuickNoteRect(x: 996, y: 596, width: 420, height: 280))
    }

    func testNearCursorWithoutCursorCenters() {
        let frame = QuickNoteFrameGeometry.frame(
            placement: .nearCursor,
            width: 420,
            height: 280,
            bounds: mainScreen,
            cursor: nil,
            lastOrigin: nil
        )

        XCTAssertEqual(frame, QuickNoteRect(x: 510, y: 310, width: 420, height: 280))
    }

    func testEveryPlacementStaysInsideBounds() {
        let cursors = [
            QuickNotePoint(x: -100, y: -100),
            QuickNotePoint(x: 0, y: 0),
            QuickNotePoint(x: 720, y: 450),
            QuickNotePoint(x: 1440, y: 900),
            QuickNotePoint(x: 9999, y: 9999)
        ]

        for placement in QuickNotePlacement.allCases {
            for cursor in cursors {
                let frame = QuickNoteFrameGeometry.frame(
                    placement: placement,
                    width: 900,
                    height: 700,
                    bounds: mainScreen,
                    cursor: cursor,
                    lastOrigin: cursor
                )
                XCTAssertGreaterThanOrEqual(frame.minX, mainScreen.minX, "\(placement) at \(cursor)")
                XCTAssertGreaterThanOrEqual(frame.minY, mainScreen.minY, "\(placement) at \(cursor)")
                XCTAssertLessThanOrEqual(frame.maxX, mainScreen.maxX, "\(placement) at \(cursor)")
                XCTAssertLessThanOrEqual(frame.maxY, mainScreen.maxY, "\(placement) at \(cursor)")
            }
        }
    }

    func testScreenIndexPicksScreenContainingPoint() {
        let screens = [
            QuickNoteRect(x: 0, y: 0, width: 1440, height: 900),
            QuickNoteRect(x: 1440, y: 0, width: 1920, height: 1080),
            QuickNoteRect(x: -1280, y: 0, width: 1280, height: 1024)
        ]

        XCTAssertEqual(QuickNoteFrameGeometry.screenIndex(for: QuickNotePoint(x: 700, y: 400), in: screens), 0)
        XCTAssertEqual(QuickNoteFrameGeometry.screenIndex(for: QuickNotePoint(x: 1500, y: 500), in: screens), 1)
        XCTAssertEqual(QuickNoteFrameGeometry.screenIndex(for: QuickNotePoint(x: -10, y: 10), in: screens), 2)
    }

    func testScreenIndexFallsBackToNearestScreen() {
        let screens = [
            QuickNoteRect(x: 0, y: 0, width: 1440, height: 900),
            QuickNoteRect(x: 1440, y: 0, width: 1920, height: 1080)
        ]

        XCTAssertEqual(QuickNoteFrameGeometry.screenIndex(for: QuickNotePoint(x: 3000, y: 2000), in: screens), 1)
        XCTAssertEqual(QuickNoteFrameGeometry.screenIndex(for: QuickNotePoint(x: -500, y: 400), in: screens), 0)
    }

    func testScreenIndexOnSharedEdgePrefersFirstScreen() {
        let screens = [
            QuickNoteRect(x: 0, y: 0, width: 1440, height: 900),
            QuickNoteRect(x: 1440, y: 0, width: 1920, height: 1080)
        ]

        XCTAssertEqual(QuickNoteFrameGeometry.screenIndex(for: QuickNotePoint(x: 1440, y: 400), in: screens), 0)
    }

    func testScreenIndexWithNoScreensIsNil() {
        XCTAssertNil(QuickNoteFrameGeometry.screenIndex(for: QuickNotePoint(x: 0, y: 0), in: []))
    }
}
