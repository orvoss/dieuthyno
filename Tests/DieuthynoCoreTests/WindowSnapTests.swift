import XCTest
@testable import DieuthynoCore

final class WindowSnapTests: XCTestCase {
    private let primaryDisplay = DisplaySpace(
        id: 1,
        name: "Built-in",
        frame: WindowRect(x: 0, y: 0, width: 1440, height: 900),
        visibleFrame: WindowRect(x: 0, y: 25, width: 1440, height: 875),
        isPrimary: true
    )

    private let externalDisplay = DisplaySpace(
        id: 2,
        name: "External 4K",
        frame: WindowRect(x: 1440, y: 0, width: 2560, height: 1440),
        visibleFrame: WindowRect(x: 1440, y: 25, width: 2560, height: 1415),
        isPrimary: false
    )

    // MARK: - Halves, Thirds, Quarters, Sizing

    func testHalvesAndQuartersWithGaps() {
        let window = WindowRect(x: 100, y: 100, width: 800, height: 600)
        let left = WindowSnapLayoutEngine.targetFrame(
            for: .leftHalf,
            currentFrame: window,
            display: primaryDisplay,
            allDisplays: [primaryDisplay],
            windowGap: 10,
            screenEdgeGap: 8
        )
        let right = WindowSnapLayoutEngine.targetFrame(
            for: .rightHalf,
            currentFrame: window,
            display: primaryDisplay,
            allDisplays: [primaryDisplay],
            windowGap: 10,
            screenEdgeGap: 8
        )

        XCTAssertNotNil(left)
        XCTAssertNotNil(right)
        guard let left, let right else { return }

        XCTAssertEqual(left.minX, 8)
        XCTAssertEqual(left.minY, 33)
        XCTAssertEqual(right.maxX, 1432)
        XCTAssertEqual(right.minX - left.maxX, 10, accuracy: 1.0)
        XCTAssertEqual(left.width, right.width)
        XCTAssertEqual(left.height, 875 - 16)

        let topLeft = WindowSnapLayoutEngine.targetFrame(
            for: .topLeftQuarter,
            currentFrame: window,
            display: primaryDisplay,
            allDisplays: [primaryDisplay],
            windowGap: 12,
            screenEdgeGap: 0
        )
        let bottomRight = WindowSnapLayoutEngine.targetFrame(
            for: .bottomRightQuarter,
            currentFrame: window,
            display: primaryDisplay,
            allDisplays: [primaryDisplay],
            windowGap: 12,
            screenEdgeGap: 0
        )

        guard let topLeft, let bottomRight else {
            return XCTFail("Expected quarter frames")
        }
        XCTAssertEqual(topLeft.minX, 0)
        XCTAssertEqual(topLeft.minY, 25)
        XCTAssertEqual(bottomRight.maxX, 1440)
        XCTAssertEqual(bottomRight.maxY, 900)
        XCTAssertGreaterThanOrEqual(bottomRight.minX - topLeft.maxX, 12)
        XCTAssertGreaterThanOrEqual(bottomRight.minY - topLeft.maxY, 12)
    }

    func testThirdsAndTwoThirds() {
        let window = WindowRect(x: 100, y: 100, width: 600, height: 500)
        let first = WindowSnapLayoutEngine.targetFrame(for: .firstThird, currentFrame: window, display: primaryDisplay, allDisplays: [primaryDisplay], windowGap: 12)
        let center = WindowSnapLayoutEngine.targetFrame(for: .centerThird, currentFrame: window, display: primaryDisplay, allDisplays: [primaryDisplay], windowGap: 12)
        let last = WindowSnapLayoutEngine.targetFrame(for: .lastThird, currentFrame: window, display: primaryDisplay, allDisplays: [primaryDisplay], windowGap: 12)
        let firstTwo = WindowSnapLayoutEngine.targetFrame(for: .firstTwoThirds, currentFrame: window, display: primaryDisplay, allDisplays: [primaryDisplay], windowGap: 12)
        let lastTwo = WindowSnapLayoutEngine.targetFrame(for: .lastTwoThirds, currentFrame: window, display: primaryDisplay, allDisplays: [primaryDisplay], windowGap: 12)

        guard let first, let center, let last, let firstTwo, let lastTwo else {
            return XCTFail("Expected third frames")
        }

        XCTAssertEqual(center.minX - first.maxX, 12)
        XCTAssertEqual(last.minX - center.maxX, 12, accuracy: 2.0)
        XCTAssertEqual(firstTwo.width, first.width * 2 + 12)
        XCTAssertEqual(lastTwo.maxX, primaryDisplay.visibleFrame.maxX)
        XCTAssertEqual(lastTwo.width, firstTwo.width)
    }

    func testCenterAlmostMaximizeAndMaximize() {
        let smallWindow = WindowRect(x: 20, y: 40, width: 600, height: 400)
        let centered = WindowSnapLayoutEngine.targetFrame(for: .center, currentFrame: smallWindow, display: primaryDisplay, allDisplays: [primaryDisplay])
        XCTAssertEqual(centered?.width, 600)
        XCTAssertEqual(centered?.height, 400)
        XCTAssertEqual(centered?.midX ?? 0, primaryDisplay.visibleFrame.midX, accuracy: 1.0)
        XCTAssertEqual(centered?.midY ?? 0, primaryDisplay.visibleFrame.midY, accuracy: 1.0)

        let oversized = WindowRect(x: 0, y: 0, width: 3000, height: 2000)
        let clampedCenter = WindowSnapLayoutEngine.targetFrame(for: .center, currentFrame: oversized, display: primaryDisplay, allDisplays: [primaryDisplay])
        XCTAssertEqual(clampedCenter?.width, primaryDisplay.visibleFrame.width)
        XCTAssertEqual(clampedCenter?.height, primaryDisplay.visibleFrame.height)

        let almost = WindowSnapLayoutEngine.targetFrame(for: .almostMaximize, currentFrame: smallWindow, display: primaryDisplay, allDisplays: [primaryDisplay])
        XCTAssertEqual(almost?.width ?? 0, floor(1440 * 0.9))
        XCTAssertEqual(almost?.height ?? 0, floor(875 * 0.9))

        let maximized = WindowSnapLayoutEngine.targetFrame(for: .maximize, currentFrame: smallWindow, display: primaryDisplay, allDisplays: [primaryDisplay], screenEdgeGap: 10)
        XCTAssertEqual(maximized, primaryDisplay.visibleFrame.insetBy(dx: 10, dy: 10))
    }

    // MARK: - Multi-Display Movement

    func testMoveAcrossDisplaysWrapsAndClamps() {
        let displays = [externalDisplay, primaryDisplay] // intentionally unsorted
        let window = WindowRect(x: 100, y: 100, width: 800, height: 600)

        let movedNext = WindowSnapLayoutEngine.targetFrame(
            for: .nextDisplay,
            currentFrame: window,
            display: primaryDisplay,
            allDisplays: displays
        )
        guard let movedNext else {
            return XCTFail("Expected move to external display")
        }
        XCTAssertGreaterThanOrEqual(movedNext.minX, externalDisplay.visibleFrame.minX)
        XCTAssertLessThanOrEqual(movedNext.maxX, externalDisplay.visibleFrame.maxX)
        XCTAssertEqual(movedNext.width, 800)

        // Moving big window from 4K to smaller laptop screen clamps size to fit.
        let huge4KWindow = WindowRect(x: 1500, y: 50, width: 2200, height: 1200)
        let movedBack = WindowSnapLayoutEngine.targetFrame(
            for: .previousDisplay,
            currentFrame: huge4KWindow,
            display: externalDisplay,
            allDisplays: displays
        )
        guard let movedBack else {
            return XCTFail("Expected move back to primary display")
        }
        XCTAssertEqual(movedBack.width, primaryDisplay.visibleFrame.width)
        XCTAssertEqual(movedBack.height, primaryDisplay.visibleFrame.height)
        XCTAssertEqual(movedBack.minX, primaryDisplay.visibleFrame.minX)

        // Single display returns nil.
        XCTAssertNil(WindowSnapLayoutEngine.targetFrame(for: .nextDisplay, currentFrame: window, display: primaryDisplay, allDisplays: [primaryDisplay]))
    }

    // MARK: - Drag-to-Edge Zones

    func testEdgeSnapZonesForCornersAndEdges() {
        XCTAssertEqual(WindowSnapLayoutEngine.edgeSnapZone(cursor: WindowPoint(x: 4, y: 30), in: primaryDisplay), .topLeftQuarter)
        XCTAssertEqual(WindowSnapLayoutEngine.edgeSnapZone(cursor: WindowPoint(x: 1435, y: 30), in: primaryDisplay), .topRightQuarter)
        XCTAssertEqual(WindowSnapLayoutEngine.edgeSnapZone(cursor: WindowPoint(x: 4, y: 890), in: primaryDisplay), .bottomLeftQuarter)
        XCTAssertEqual(WindowSnapLayoutEngine.edgeSnapZone(cursor: WindowPoint(x: 1435, y: 890), in: primaryDisplay), .bottomRightQuarter)
        XCTAssertEqual(WindowSnapLayoutEngine.edgeSnapZone(cursor: WindowPoint(x: 720, y: 28), in: primaryDisplay), .maximize)
        XCTAssertEqual(WindowSnapLayoutEngine.edgeSnapZone(cursor: WindowPoint(x: 5, y: 450), in: primaryDisplay), .leftHalf)
        XCTAssertEqual(WindowSnapLayoutEngine.edgeSnapZone(cursor: WindowPoint(x: 1434, y: 450), in: primaryDisplay), .rightHalf)
        XCTAssertNil(WindowSnapLayoutEngine.edgeSnapZone(cursor: WindowPoint(x: 720, y: 450), in: primaryDisplay))
    }

    // MARK: - Modifier Resize & Coordinates

    func testResizeAnchorAndMinSizeClamping() {
        let frame = WindowRect(x: 200, y: 200, width: 400, height: 300)

        XCTAssertEqual(WindowSnapLayoutEngine.resizeAnchor(pointer: WindowPoint(x: 250, y: 250), windowFrame: frame), .topLeft)
        XCTAssertEqual(WindowSnapLayoutEngine.resizeAnchor(pointer: WindowPoint(x: 550, y: 250), windowFrame: frame), .topRight)
        XCTAssertEqual(WindowSnapLayoutEngine.resizeAnchor(pointer: WindowPoint(x: 250, y: 450), windowFrame: frame), .bottomLeft)
        XCTAssertEqual(WindowSnapLayoutEngine.resizeAnchor(pointer: WindowPoint(x: 550, y: 450), windowFrame: frame), .bottomRight)

        // Shrinking from top-left past minimum keeps bottom-right corner pinned.
        let shrunkTL = WindowSnapLayoutEngine.resizedFrame(initialFrame: frame, anchor: .topLeft, deltaX: 350, deltaY: 280)
        XCTAssertEqual(shrunkTL.width, 180)
        XCTAssertEqual(shrunkTL.height, 120)
        XCTAssertEqual(shrunkTL.maxX, frame.maxX)
        XCTAssertEqual(shrunkTL.maxY, frame.maxY)

        // Expanding from bottom-right keeps top-left corner pinned.
        let grownBR = WindowSnapLayoutEngine.resizedFrame(initialFrame: frame, anchor: .bottomRight, deltaX: 120, deltaY: 80)
        XCTAssertEqual(grownBR.x, frame.x)
        XCTAssertEqual(grownBR.y, frame.y)
        XCTAssertEqual(grownBR.width, 520)
        XCTAssertEqual(grownBR.height, 380)
    }

    func testCocoaQuartzRectConversionRoundTrip() {
        let primaryHeight = 900.0
        let quartz = WindowRect.fromCocoaRect(x: 100, y: 200, width: 500, height: 300, primaryScreenHeight: primaryHeight)
        XCTAssertEqual(quartz, WindowRect(x: 100, y: 400, width: 500, height: 300))

        let cocoa = quartz.toCocoaRect(primaryScreenHeight: primaryHeight)
        XCTAssertEqual(cocoa.x, 100)
        XCTAssertEqual(cocoa.y, 200)
        XCTAssertEqual(cocoa.width, 500)
        XCTAssertEqual(cocoa.height, 300)
    }

    // MARK: - Restore Store & Configuration

    func testRestoreStorePreservesOriginalAcrossChainedSnapsAndBoundsCapacity() {
        var store = WindowRestoreStore(maxEntries: 2)
        let original = WindowRect(x: 120, y: 120, width: 700, height: 500)
        let leftHalf = WindowRect(x: 0, y: 25, width: 720, height: 875)
        let rightHalf = WindowRect(x: 720, y: 25, width: 720, height: 875)

        store.recordSnap(windowKey: "win-1", currentFrame: original, targetFrame: leftHalf)
        store.recordSnap(windowKey: "win-1", currentFrame: leftHalf, targetFrame: rightHalf)

        XCTAssertEqual(store.popOriginalFrame(for: "win-1"), original)
        XCTAssertNil(store.popOriginalFrame(for: "win-1"))

        store.recordSnap(windowKey: "a", currentFrame: original, targetFrame: leftHalf)
        store.recordSnap(windowKey: "b", currentFrame: original, targetFrame: leftHalf)
        store.recordSnap(windowKey: "c", currentFrame: original, targetFrame: leftHalf)
        XCTAssertEqual(store.count, 2)
        XCTAssertFalse(store.hasRestoreFrame(for: "a"))
        XCTAssertTrue(store.hasRestoreFrame(for: "c"))
    }

    func testConfigurationCodableAndDuplicateShortcutReplacement() throws {
        var config = WindowSnapConfiguration(isEnabled: true, windowGap: 99, screenEdgeGap: -5, edgeSnapThreshold: 100)
        XCTAssertEqual(config.windowGap, WindowSnapConfiguration.maxGap)
        XCTAssertEqual(config.screenEdgeGap, WindowSnapConfiguration.minGap)
        XCTAssertEqual(config.edgeSnapThreshold, WindowSnapConfiguration.maxEdgeThreshold)

        let customShortcut = GlobalHotkey(keyCode: 123, modifiers: [.control, .option]) // same as default leftHalf
        config.setShortcut(customShortcut, for: .almostMaximize)
        XCTAssertEqual(config.shortcuts[.almostMaximize], customShortcut)
        XCTAssertNil(config.shortcuts[.leftHalf])

        config.addExcludedApp("com.apple.Terminal")
        XCTAssertTrue(config.isExcluded(bundleIdentifier: "COM.APPLE.TERMINAL"))

        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(WindowSnapConfiguration.self, from: data)
        XCTAssertEqual(decoded, config)
    }
}

final class WindowRestoreActualFrameTests: XCTestCase {
    func testRestoreKeepsOriginalWhenAppTakesADifferentSize() {
        var store = WindowRestoreStore()
        let original = WindowRect(x: 200, y: 150, width: 900, height: 600)
        let requested = WindowRect(x: 0, y: 0, width: 640, height: 800)
        let actual = WindowRect(x: 0, y: 0, width: 800, height: 800)

        store.recordSnap(windowKey: "w", currentFrame: original, targetFrame: requested)
        store.recordActualFrame(actual, for: "w")
        store.recordSnap(windowKey: "w", currentFrame: actual, targetFrame: requested)

        XCTAssertEqual(store.popOriginalFrame(for: "w"), original)
    }
}
