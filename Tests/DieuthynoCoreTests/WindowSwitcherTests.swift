import XCTest
@testable import DieuthynoCore

final class WindowSwitcherTests: XCTestCase {
    // MARK: - Helpers

    private func makeWindow(
        id: String,
        windowID: UInt32? = nil,
        pid: Int32 = 100,
        bundleID: String? = "com.example.app",
        appName: String = "Example",
        title: String = "Document",
        isMinimized: Bool = false,
        isHidden: Bool = false,
        isOnCurrentSpace: Bool = true,
        displayID: UInt32? = 1,
        zOrderIndex: Int = 0,
        lastActivatedAt: Double = 0
    ) -> SwitcherWindowItem {
        SwitcherWindowItem(
            id: id,
            windowID: windowID,
            pid: pid,
            bundleID: bundleID,
            appName: appName,
            title: title,
            isMinimized: isMinimized,
            isHidden: isHidden,
            isOnCurrentSpace: isOnCurrentSpace,
            displayID: displayID,
            zOrderIndex: zOrderIndex,
            lastActivatedAt: lastActivatedAt
        )
    }

    // MARK: - Configuration & Codable

    func testConfigurationDefaultsAndCodableRoundTrip() throws {
        let defaults = WindowSwitcherConfiguration()
        XCTAssertFalse(defaults.isEnabled)
        XCTAssertEqual(defaults.triggerShortcut, GlobalHotkey(keyCode: 48, modifiers: .command))
        XCTAssertEqual(defaults.triggerShortcut.displayString, "⌘⇥")
        XCTAssertEqual(defaults.filterScope, .allSpaces)
        XCTAssertTrue(defaults.includeMinimizedWindows)
        XCTAssertTrue(defaults.includeHiddenApps)
        XCTAssertFalse(defaults.showWindowThumbnails)
        XCTAssertTrue(defaults.excludedBundleIdentifiers.isEmpty)
        XCTAssertEqual(defaults.holdModifiers, .command)

        var custom = WindowSwitcherConfiguration(
            isEnabled: true,
            triggerShortcut: GlobalHotkey(keyCode: 50, modifiers: [.control, .option]),
            filterScope: .activeDisplay,
            includeMinimizedWindows: false,
            includeHiddenApps: false,
            showWindowThumbnails: true,
            excludedBundleIdentifiers: ["  COM.Apple.Finder ", "com.apple.finder", "", "com.spotify.client"]
        )
        XCTAssertEqual(custom.excludedBundleIdentifiers, ["com.apple.finder", "com.spotify.client"])
        XCTAssertTrue(custom.isExcluded(bundleIdentifier: "COM.SPOTIFY.CLIENT"))
        XCTAssertFalse(custom.isExcluded(bundleIdentifier: "com.apple.Safari"))
        XCTAssertFalse(custom.isExcluded(bundleIdentifier: nil))

        custom.addExcludedApp("  com.apple.Safari  ")
        custom.addExcludedApp("COM.APPLE.SAFARI")
        XCTAssertEqual(custom.excludedBundleIdentifiers, ["com.apple.finder", "com.spotify.client", "com.apple.safari"])

        custom.removeExcludedApp("COM.APPLE.FINDER")
        XCTAssertEqual(custom.excludedBundleIdentifiers, ["com.spotify.client", "com.apple.safari"])

        let data = try JSONEncoder().encode(custom)
        let decoded = try JSONDecoder().decode(WindowSwitcherConfiguration.self, from: data)
        XCTAssertEqual(decoded, custom)
    }

    func testConfigurationResilientDecodingWithMissingKeys() throws {
        let minimalJSON = Data("{}".utf8)
        let decoded = try JSONDecoder().decode(WindowSwitcherConfiguration.self, from: minimalJSON)
        XCTAssertEqual(decoded, WindowSwitcherConfiguration())
    }

    func testLegacyDefaultShortcutMigratesToCommandTabOnce() throws {
        let optionTab = GlobalHotkey(keyCode: 48, modifiers: .option)
        let custom = GlobalHotkey(keyCode: 50, modifiers: [.control, .option])

        func decodeAsLegacy(_ shortcut: GlobalHotkey) throws -> WindowSwitcherConfiguration {
            let data = try JSONEncoder().encode(WindowSwitcherConfiguration(isEnabled: true, triggerShortcut: shortcut))
            var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertNotNil(json.removeValue(forKey: "triggerDefaultVersion"))
            let legacy = try JSONSerialization.data(withJSONObject: json)
            return try JSONDecoder().decode(WindowSwitcherConfiguration.self, from: legacy)
        }

        let migrated = try decodeAsLegacy(optionTab)
        XCTAssertTrue(migrated.isEnabled)
        XCTAssertEqual(migrated.triggerShortcut, WindowSwitcherConfiguration.defaultTriggerShortcut)
        XCTAssertEqual(try decodeAsLegacy(custom).triggerShortcut, custom)

        // Option+Tab chosen after the default changed is kept.
        let chosen = WindowSwitcherConfiguration(triggerShortcut: optionTab)
        let decoded = try JSONDecoder().decode(
            WindowSwitcherConfiguration.self,
            from: JSONEncoder().encode(chosen)
        )
        XCTAssertEqual(decoded.triggerShortcut, optionTab)
    }

    // MARK: - Trigger Matching & Hold Modifiers

    func testTriggerMatchingForwardReverseAndHoldRelease() {
        let optionTab = GlobalHotkey(keyCode: 48, modifiers: .option)

        let forward = WindowSwitcherEngine.matchTrigger(keyCode: 48, modifiers: .option, trigger: optionTab)
        XCTAssertTrue(forward.matched)
        XCTAssertFalse(forward.reverse)

        let reverse = WindowSwitcherEngine.matchTrigger(keyCode: 48, modifiers: [.option, .shift], trigger: optionTab)
        XCTAssertTrue(reverse.matched)
        XCTAssertTrue(reverse.reverse)

        let wrongMod = WindowSwitcherEngine.matchTrigger(keyCode: 48, modifiers: .command, trigger: optionTab)
        XCTAssertFalse(wrongMod.matched)

        let extraMod = WindowSwitcherEngine.matchTrigger(keyCode: 48, modifiers: [.option, .control], trigger: optionTab)
        XCTAssertFalse(extraMod.matched)

        let wrongKey = WindowSwitcherEngine.matchTrigger(keyCode: 49, modifiers: .option, trigger: optionTab)
        XCTAssertFalse(wrongKey.matched)

        // Hold modifier release checks
        XCTAssertFalse(WindowSwitcherEngine.areHoldModifiersReleased(currentModifiers: .option, trigger: optionTab))
        XCTAssertFalse(WindowSwitcherEngine.areHoldModifiersReleased(currentModifiers: [.option, .shift], trigger: optionTab))
        XCTAssertTrue(WindowSwitcherEngine.areHoldModifiersReleased(currentModifiers: [], trigger: optionTab))
        XCTAssertTrue(WindowSwitcherEngine.areHoldModifiersReleased(currentModifiers: .shift, trigger: optionTab))

        // Trigger that already includes Shift only matches exact chord (not reverse)
        let shiftTrigger = GlobalHotkey(keyCode: 48, modifiers: [.control, .shift])
        let shiftMatch = WindowSwitcherEngine.matchTrigger(keyCode: 48, modifiers: [.control, .shift], trigger: shiftTrigger)
        XCTAssertTrue(shiftMatch.matched)
        XCTAssertFalse(shiftMatch.reverse)

        // Shift-only trigger falls back to Shift as hold modifier so HUD never sticks open.
        let shiftOnlyTrigger = GlobalHotkey(keyCode: 48, modifiers: .shift)
        let shiftOnlyConfig = WindowSwitcherConfiguration(triggerShortcut: shiftOnlyTrigger)
        XCTAssertEqual(shiftOnlyConfig.holdModifiers, .shift)
        XCTAssertFalse(WindowSwitcherEngine.areHoldModifiersReleased(currentModifiers: .shift, trigger: shiftOnlyTrigger))
        XCTAssertTrue(WindowSwitcherEngine.areHoldModifiersReleased(currentModifiers: [], trigger: shiftOnlyTrigger))
        XCTAssertTrue(WindowSwitcherEngine.areHoldModifiersReleased(currentModifiers: .option, trigger: shiftOnlyTrigger))
    }

    // MARK: - MRU Ranking

    func testMRUTrackerRanksByRecencyWithZOrderFallback() {
        var tracker = WindowMRUTracker()
        let w1 = makeWindow(id: "w1", pid: 10, appName: "Safari", title: "Docs", zOrderIndex: 0)
        let w2 = makeWindow(id: "w2", pid: 20, appName: "Terminal", title: "zsh", zOrderIndex: 1)
        let w3 = makeWindow(id: "w3", pid: 30, appName: "Notes", title: "Todo", zOrderIndex: 2)
        let w4 = makeWindow(id: "w4", pid: 40, appName: "Mail", title: "Inbox", zOrderIndex: 3)

        // Without activation history, falls back strictly to z-order.
        XCTAssertEqual(tracker.rank([w4, w2, w3, w1]).map(\.id), ["w1", "w2", "w3", "w4"])

        // Record activations: w3 most recent, then w2. w1 and w4 remain z-order ranked after.
        tracker.recordWindowActivation(itemID: "w2", pid: 20, at: 100)
        tracker.recordWindowActivation(itemID: "w3", pid: 30, at: 200)
        XCTAssertEqual(tracker.rank([w1, w2, w3, w4]).map(\.id), ["w3", "w2", "w1", "w4"])

        // Removing a window clears its recorded timestamp.
        tracker.removeWindow(itemID: "w3")
        tracker.removeApp(pid: 30)
        XCTAssertEqual(tracker.rank([w1, w2, w3, w4]).map(\.id), ["w2", "w1", "w3", "w4"])
    }

    func testMRUTrackerAppActivationOnlyPromotesFrontmostWindowOfApp() {
        var tracker = WindowMRUTracker()
        let chromeFront = makeWindow(id: "chrome-1", pid: 10, appName: "Chrome", title: "Tab 1", zOrderIndex: 0)
        let chromeBack = makeWindow(id: "chrome-2", pid: 10, appName: "Chrome", title: "Tab 2", zOrderIndex: 2)
        let terminal = makeWindow(id: "term-1", pid: 20, appName: "Terminal", title: "shell", zOrderIndex: 1)

        // User was in Terminal at t=50, then clicked Chrome (app activation at t=100).
        tracker.recordWindowActivation(itemID: "term-1", pid: 20, at: 50)
        tracker.recordAppActivation(pid: 10, at: 100)

        // Quick Command+Tab should swap to Terminal (index 1), not Chrome's older background window.
        let ranked = tracker.rank([chromeBack, terminal, chromeFront])
        XCTAssertEqual(ranked.map(\.id), ["chrome-1", "term-1", "chrome-2"])
    }

    // MARK: - Filtering

    func testFilteringByScopeVisibilityAndExclusions() {
        let ownHUD = makeWindow(id: "dieuthyno", pid: 1, bundleID: "com.orvoss.dieuthyno", appName: "dieuthyno", title: "HUD", zOrderIndex: 0)
        let activeOnDisplay1 = makeWindow(id: "safari", pid: 10, bundleID: "com.apple.Safari", appName: "Safari", title: "Web", isOnCurrentSpace: true, displayID: 1, zOrderIndex: 1)
        let otherSpace = makeWindow(id: "xcode", pid: 20, bundleID: "com.apple.dt.Xcode", appName: "Xcode", title: "Project", isOnCurrentSpace: false, displayID: 1, zOrderIndex: 2)
        let display2 = makeWindow(id: "slack", pid: 30, bundleID: "com.tinyspeck.slackmacgap", appName: "Slack", title: "General", isOnCurrentSpace: true, displayID: 2, zOrderIndex: 3)
        let minimized = makeWindow(id: "notes", pid: 40, bundleID: "com.apple.Notes", appName: "Notes", title: "Draft", isMinimized: true, isOnCurrentSpace: true, displayID: 1, zOrderIndex: 4)
        let hidden = makeWindow(id: "mail", pid: 50, bundleID: "com.apple.mail", appName: "Mail", title: "Inbox", isHidden: true, isOnCurrentSpace: true, displayID: 1, zOrderIndex: 5)
        let excluded = makeWindow(id: "finder", pid: 60, bundleID: "com.apple.finder", appName: "Finder", title: "Desktop", isOnCurrentSpace: true, displayID: 1, zOrderIndex: 6)

        let all = [ownHUD, activeOnDisplay1, otherSpace, display2, minimized, hidden, excluded]

        // All spaces with excluded Finder: excludes dieuthyno automatically + Finder.
        var config = WindowSwitcherConfiguration(
            isEnabled: true,
            filterScope: .allSpaces,
            includeMinimizedWindows: true,
            includeHiddenApps: true,
            excludedBundleIdentifiers: ["COM.APPLE.FINDER"]
        )
        let allSpaces = WindowSwitcherEngine.filter(all, configuration: config, activeDisplayID: 1)
        XCTAssertEqual(allSpaces.map(\.id), ["safari", "xcode", "slack", "notes", "mail"])

        // Current space filters out otherSpace.
        config.filterScope = .currentSpace
        let currentSpace = WindowSwitcherEngine.filter(all, configuration: config, activeDisplayID: 1)
        XCTAssertEqual(currentSpace.map(\.id), ["safari", "slack", "notes", "mail"])

        // Active display filters to display 2.
        config.filterScope = .activeDisplay
        let onDisplay2 = WindowSwitcherEngine.filter(all, configuration: config, activeDisplayID: 2)
        XCTAssertEqual(onDisplay2.map(\.id), ["slack"])

        // Active display with nil activeDisplayID gracefully falls back to all non-excluded items.
        let onNilDisplay = WindowSwitcherEngine.filter(all, configuration: config, activeDisplayID: nil)
        XCTAssertEqual(onNilDisplay.map(\.id), ["safari", "xcode", "slack", "notes", "mail"])

        // Excluding minimized & hidden windows.
        config.filterScope = .allSpaces
        config.includeMinimizedWindows = false
        config.includeHiddenApps = false
        let visibleOnly = WindowSwitcherEngine.filter(all, configuration: config, activeDisplayID: 1)
        XCTAssertEqual(visibleOnly.map(\.id), ["safari", "xcode", "slack"])
    }

    // MARK: - WindowSwitcherSession State Machine

    func testSessionOpenAutoSelectsSecondWindowAndHandlesSingleOrEmpty() {
        let w1 = makeWindow(id: "w1", pid: 10, title: "First")
        let w2 = makeWindow(id: "w2", pid: 20, title: "Second")
        let w3 = makeWindow(id: "w3", pid: 30, title: "Third")

        var session = WindowSwitcherSession()
        XCTAssertFalse(session.isOpen)
        XCTAssertNil(session.selectedItem)

        // Empty list keeps session closed.
        session.open(with: [], selectNext: true)
        XCTAssertFalse(session.isOpen)
        XCTAssertNil(session.selectedItem)

        // Single window selects index 0.
        session.open(with: [w1], selectNext: true)
        XCTAssertTrue(session.isOpen)
        XCTAssertEqual(session.selectedIndex, 0)
        XCTAssertEqual(session.selectedItem, w1)

        // Multiple windows with selectNext auto-selects index 1 (previous window for quick Command+Tab swap).
        session.open(with: [w1, w2, w3], selectNext: true)
        XCTAssertTrue(session.isOpen)
        XCTAssertEqual(session.selectedIndex, 1)
        XCTAssertEqual(session.selectedItem, w2)

        // Multiple windows with selectNext = false selects index 0.
        session.open(with: [w1, w2, w3], selectNext: false)
        XCTAssertEqual(session.selectedIndex, 0)
        XCTAssertEqual(session.selectedItem, w1)

        // Multiple windows opened in reverse selects the last item.
        session.open(with: [w1, w2, w3], selectNext: true, reverse: true)
        XCTAssertEqual(session.selectedIndex, 2)
        XCTAssertEqual(session.selectedItem, w3)
    }

    func testSessionWrapAroundNavigationAndDirectSelection() {
        let items = [
            makeWindow(id: "a", pid: 1),
            makeWindow(id: "b", pid: 2),
            makeWindow(id: "c", pid: 3)
        ]

        var session = WindowSwitcherSession()
        session.open(with: items, selectNext: true)
        XCTAssertEqual(session.selectedIndex, 1) // b

        session.selectNext()
        XCTAssertEqual(session.selectedIndex, 2) // c

        session.selectNext()
        XCTAssertEqual(session.selectedIndex, 0) // wraps to a

        session.selectPrevious()
        XCTAssertEqual(session.selectedIndex, 2) // wraps back to c

        session.select(index: 1)
        XCTAssertEqual(session.selectedIndex, 1)

        // Out-of-bounds index is ignored safely.
        session.select(index: 99)
        session.select(index: -1)
        XCTAssertEqual(session.selectedIndex, 1)

        session.close()
        XCTAssertFalse(session.isOpen)
        XCTAssertNil(session.selectedItem)
    }

    func testSessionSelectionStabilityAfterRemovingItems() {
        let a = makeWindow(id: "a", pid: 10)
        let b = makeWindow(id: "b", pid: 20)
        let c = makeWindow(id: "c", pid: 20)
        let d = makeWindow(id: "d", pid: 30)

        var session = WindowSwitcherSession()
        session.open(with: [a, b, c, d], selectNext: false)
        session.select(index: 2) // c
        XCTAssertEqual(session.selectedItem?.id, "c")

        // Removing an item BEFORE selection shifts index left to keep "c" selected.
        session.removeItem(id: "a")
        XCTAssertEqual(session.items.map(\.id), ["b", "c", "d"])
        XCTAssertEqual(session.selectedIndex, 1)
        XCTAssertEqual(session.selectedItem?.id, "c")

        // Removing the selected item at the end clamps cleanly.
        session.select(index: 2) // d
        session.removeItem(id: "d")
        XCTAssertEqual(session.items.map(\.id), ["b", "c"])
        XCTAssertEqual(session.selectedIndex, 1)
        XCTAssertEqual(session.selectedItem?.id, "c")

        // Removing all items for pid 20 closes the session because none remain.
        session.removeItems(pid: 20)
        XCTAssertFalse(session.isOpen)
        XCTAssertTrue(session.items.isEmpty)
        XCTAssertNil(session.selectedItem)
    }

    func testSessionRemoveItemsByPIDPreservesOtherSelectedApp() {
        let a = makeWindow(id: "a", pid: 10)
        let b = makeWindow(id: "b", pid: 10)
        let c = makeWindow(id: "c", pid: 20)

        var session = WindowSwitcherSession()
        session.open(with: [a, b, c], selectNext: false)
        session.select(index: 2) // c (pid 20)

        session.removeItems(pid: 10)
        XCTAssertTrue(session.isOpen)
        XCTAssertEqual(session.items.map(\.id), ["c"])
        XCTAssertEqual(session.selectedIndex, 0)
        XCTAssertEqual(session.selectedItem?.id, "c")
    }

    func testDisplayTitleFallbackAndItemUpdating() {
        let untitled = makeWindow(id: "u", pid: 1, appName: "Terminal", title: "   ")
        XCTAssertEqual(untitled.displayTitle, "Terminal")

        let titled = makeWindow(id: "t", pid: 1, appName: "Terminal", title: "dieuthyno — zsh")
        XCTAssertEqual(titled.displayTitle, "dieuthyno — zsh")

        let updated = titled.updating(isMinimized: true, isHidden: true)
        XCTAssertTrue(updated.isMinimized)
        XCTAssertTrue(updated.isHidden)
        XCTAssertEqual(updated.id, titled.id)
    }

    // MARK: - Window Enumeration Reconciliation & Deduplication

    func testReconcilerDoesNotResurrectRejectedAXWindowOnInactiveSpaceOnly() {
        let frame = WindowRect(x: 0, y: 25, width: 1200, height: 800)
        let app = RunningAppSnapshot(
            pid: 800,
            bundleID: "com.apple.Safari",
            appName: "Safari",
            axQuerySucceeded: true,
            axWindows: [
                // Fails the subrole filter
                RawAXWindowInfo(axIndex: 0, directWindowID: 401, role: "AXWindow", subrole: "AXUnknown", title: "", frame: frame),
                // Fails the size filter
                RawAXWindowInfo(axIndex: 1, directWindowID: 402, title: "", frame: WindowRect(x: 0, y: 0, width: 20, height: 20))
            ]
        )

        // Without the claim, both would pass the CoreGraphics fallback: large and only on Space 2.
        let reconciled = WindowEnumerationReconciler.reconcile(
            apps: [app],
            cgWindows: [
                RawCGWindowInfo(windowID: 401, pid: 800, title: "Panel", bounds: frame, isOnScreen: false, zOrderIndex: 0),
                RawCGWindowInfo(windowID: 402, pid: 800, title: "Helper", bounds: WindowRect(x: 40, y: 60, width: 600, height: 400), isOnScreen: false, zOrderIndex: 1)
            ],
            spaceTopology: WindowSpaceTopology(activeSpaceIDs: [1], inactiveUserSpaceIDs: [2]),
            spacesForWindow: { _ in [2] }
        )

        XCTAssertTrue(reconciled.isEmpty)
    }

    func testReconcilerDoesNotResurrectRejectedAXWindowsOrHiddenCGDuplicates() {
        let browserFrame = WindowRect(x: 0, y: 25, width: 1440, height: 875)
        let toolbarFrame = WindowRect(x: 0, y: 0, width: 1440, height: 64)
        let topology = WindowSpaceTopology(activeSpaceIDs: [1])

        let app = RunningAppSnapshot(
            pid: 500,
            bundleID: "com.google.Chrome",
            appName: "Google Chrome",
            axQuerySucceeded: true,
            axWindows: [
                // Real browser window
                RawAXWindowInfo(
                    axIndex: 0,
                    directWindowID: 100,
                    role: "AXWindow",
                    subrole: "AXStandardWindow",
                    title: "GitHub - dieuthyno",
                    frame: browserFrame
                ),
                // Duplicate AX entry referencing the exact same CGWindowID
                RawAXWindowInfo(
                    axIndex: 1,
                    directWindowID: 100,
                    role: "AXWindow",
                    subrole: "AXStandardWindow",
                    title: "GitHub - dieuthyno",
                    frame: browserFrame
                ),
                // Non-standard subrole AX helper window (e.g. popup/toolbar)
                RawAXWindowInfo(
                    axIndex: 2,
                    directWindowID: 101,
                    role: "AXWindow",
                    subrole: "AXUnknown",
                    title: "GitHub - dieuthyno",
                    frame: toolbarFrame
                ),
                // Tiny AX helper whose CGWindow bounds are >= 50x50
                RawAXWindowInfo(
                    axIndex: 3,
                    directWindowID: 102,
                    role: "AXWindow",
                    subrole: "AXDialog",
                    title: "",
                    frame: WindowRect(x: 10, y: 10, width: 20, height: 20)
                )
            ]
        )

        let cgWindows: [RawCGWindowInfo] = [
            // Real browser window
            RawCGWindowInfo(windowID: 100, pid: 500, title: "GitHub - dieuthyno", bounds: browserFrame, isOnScreen: true, zOrderIndex: 0),
            // Backing CGWindow of rejected AXUnknown window (must NOT be re-added)
            RawCGWindowInfo(windowID: 101, pid: 500, title: "GitHub - dieuthyno", bounds: toolbarFrame, isOnScreen: true, zOrderIndex: 1),
            // Backing CGWindow of tiny rejected AX window (must NOT be re-added)
            RawCGWindowInfo(windowID: 102, pid: 500, title: "", bounds: WindowRect(x: 10, y: 10, width: 200, height: 120), isOnScreen: true, zOrderIndex: 2),
            // Ordered-out / hidden BrowserWindow / inactive native tab (not on any Space)
            RawCGWindowInfo(windowID: 103, pid: 500, title: "GitHub - dieuthyno", bounds: browserFrame, isOnScreen: false, zOrderIndex: 3),
            // Active-Space overlay / compositor window not exposed in AX
            RawCGWindowInfo(windowID: 104, pid: 500, title: "", bounds: browserFrame, isOnScreen: true, zOrderIndex: 4)
        ]

        let spacesByWID: [UInt32: Set<UInt64>] = [
            100: [1],
            101: [1],
            102: [1],
            103: [],   // ordered-out / unmapped
            104: [1]   // active Space overlay
        ]

        let reconciled = WindowEnumerationReconciler.reconcile(
            apps: [app],
            cgWindows: cgWindows,
            spaceTopology: topology,
            spacesForWindow: { spacesByWID[$0] }
        )

        XCTAssertEqual(reconciled.count, 1)
        XCTAssertEqual(reconciled.first?.item.windowID, 100)
        XCTAssertEqual(reconciled.first?.item.title, "GitHub - dieuthyno")
        XCTAssertEqual(reconciled.first?.axIndex, 0)
    }

    func testReconcilerExcludesInvisibleOffLayerAndUnmappedGhostAXWindows() {
        let frame = WindowRect(x: 0, y: 25, width: 1200, height: 800)
        let topology = WindowSpaceTopology(activeSpaceIDs: [1], inactiveUserSpaceIDs: [2])

        let app = RunningAppSnapshot(
            pid: 600,
            bundleID: "com.apple.Safari",
            appName: "Safari",
            axQuerySucceeded: true,
            axWindows: [
                // Transparent AX window (alpha == 0) must be dropped without stealing wid 200
                RawAXWindowInfo(axIndex: 0, directWindowID: 201, title: "Docs", frame: frame),
                // Floating-layer AX window (layer == 3) must be dropped
                RawAXWindowInfo(axIndex: 1, directWindowID: 202, title: "Docs", frame: frame),
                // Unmapped / ordered-out AX ghost (not minimized, not hidden, offscreen, no Spaces)
                RawAXWindowInfo(axIndex: 2, directWindowID: 203, title: "Old Tab", frame: frame),
                // Real visible window
                RawAXWindowInfo(axIndex: 3, directWindowID: 200, title: "Docs", frame: frame),
                // Minimized window must still be kept even when offscreen and not on a Space
                RawAXWindowInfo(axIndex: 4, directWindowID: 204, title: "Minimized Docs", frame: frame, isMinimized: true)
            ]
        )

        let cgWindows: [RawCGWindowInfo] = [
            RawCGWindowInfo(windowID: 200, pid: 600, title: "Docs", bounds: frame, layer: 0, alpha: 1.0, isOnScreen: true, zOrderIndex: 0),
            RawCGWindowInfo(windowID: 201, pid: 600, title: "Docs", bounds: frame, layer: 0, alpha: 0.0, isOnScreen: true, zOrderIndex: 1),
            RawCGWindowInfo(windowID: 202, pid: 600, title: "Docs", bounds: frame, layer: 3, alpha: 1.0, isOnScreen: true, zOrderIndex: 2),
            RawCGWindowInfo(windowID: 203, pid: 600, title: "Old Tab", bounds: frame, layer: 0, alpha: 1.0, isOnScreen: false, zOrderIndex: 3),
            RawCGWindowInfo(windowID: 204, pid: 600, title: "Minimized Docs", bounds: frame, layer: 0, alpha: 1.0, isOnScreen: false, zOrderIndex: 4)
        ]

        let spacesByWID: [UInt32: Set<UInt64>] = [
            200: [1],
            201: [1],
            202: [1],
            203: [],
            204: []
        ]

        let reconciled = WindowEnumerationReconciler.reconcile(
            apps: [app],
            cgWindows: cgWindows,
            spaceTopology: topology,
            spacesForWindow: { spacesByWID[$0] }
        )

        XCTAssertEqual(reconciled.map(\.item.windowID), [200, 204])
        XCTAssertEqual(reconciled.map(\.item.isMinimized), [false, true])
    }

    func testReconcilerIncludesOtherSpaceWindowsWhileDroppingFullscreenChromeAndOverlays() {
        let fullFrame = WindowRect(x: 0, y: 0, width: 1512, height: 982)
        let toolbarFrame = WindowRect(x: 0, y: 0, width: 1512, height: 68)
        let splitLeft = WindowRect(x: 0, y: 0, width: 750, height: 982)
        let splitRight = WindowRect(x: 762, y: 0, width: 750, height: 982)
        let desktop2Frame = WindowRect(x: 100, y: 80, width: 1100, height: 740)

        let topology = WindowSpaceTopology(
            activeSpaceIDs: [1],
            inactiveUserSpaceIDs: [2],
            inactiveFullscreenSpaceIDs: [3, 4]
        )

        let app = RunningAppSnapshot(
            pid: 700,
            bundleID: "com.apple.Safari",
            appName: "Safari",
            axQuerySucceeded: true,
            axWindows: [
                // Rejected sticky AX element assigned to both active Space 1 and inactive Space 2
                RawAXWindowInfo(axIndex: 0, directWindowID: 305, role: "AXWindow", subrole: "AXFloatingWindow", title: "", frame: desktop2Frame)
            ]
        )

        let cgWindows: [RawCGWindowInfo] = [
            // NSToolbarFullScreenWindow on Fullscreen Space 3 (frontmost z-order, smaller area)
            RawCGWindowInfo(windowID: 301, pid: 700, title: "Item-0", bounds: toolbarFrame, isOnScreen: false, zOrderIndex: 0),
            // Real fullscreen Safari window on Fullscreen Space 3
            RawCGWindowInfo(windowID: 302, pid: 700, title: "YouTube", bounds: fullFrame, isOnScreen: false, zOrderIndex: 1),
            // Desktop Space 2 window + untitled duplicate overlay sharing the exact frame
            RawCGWindowInfo(windowID: 303, pid: 700, title: "Documentation", bounds: desktop2Frame, isOnScreen: false, zOrderIndex: 2),
            RawCGWindowInfo(windowID: 304, pid: 700, title: "", bounds: desktop2Frame, isOnScreen: false, zOrderIndex: 3),
            // Sticky window on Spaces [1, 2] (already handled/rejected by AX)
            RawCGWindowInfo(windowID: 305, pid: 700, title: "", bounds: desktop2Frame, isOnScreen: false, zOrderIndex: 4),
            // Split View on Fullscreen Space 4: two non-overlapping side-by-side windows (both kept)
            RawCGWindowInfo(windowID: 306, pid: 700, title: "Left Page", bounds: splitLeft, isOnScreen: false, zOrderIndex: 5),
            RawCGWindowInfo(windowID: 307, pid: 700, title: "Right Page", bounds: splitRight, isOnScreen: false, zOrderIndex: 6)
        ]

        let spacesByWID: [UInt32: Set<UInt64>] = [
            301: [3],
            302: [3],
            303: [2],
            304: [2],
            305: [1, 2],
            306: [4],
            307: [4]
        ]

        let reconciled = WindowEnumerationReconciler.reconcile(
            apps: [app],
            cgWindows: cgWindows,
            spaceTopology: topology,
            spacesForWindow: { spacesByWID[$0] }
        )

        XCTAssertEqual(reconciled.map(\.item.windowID), [302, 303, 306, 307])
        XCTAssertTrue(reconciled.allSatisfy { !$0.item.isOnCurrentSpace })
    }

    func testReconcilerFallbackWithoutSpaceTopologyOnlyUsesOnScreenCGWhenAXFails() {
        let frame = WindowRect(x: 0, y: 25, width: 1000, height: 700)

        let healthyApp = RunningAppSnapshot(
            pid: 800,
            bundleID: "com.example.healthy",
            appName: "Healthy",
            axQuerySucceeded: true,
            axWindows: [
                RawAXWindowInfo(axIndex: 0, directWindowID: 400, title: "Main", frame: frame)
            ]
        )
        let hungApp = RunningAppSnapshot(
            pid: 801,
            bundleID: "com.example.hung",
            appName: "Hung",
            axQuerySucceeded: false,
            axWindows: []
        )

        let cgWindows: [RawCGWindowInfo] = [
            RawCGWindowInfo(windowID: 400, pid: 800, title: "Main", bounds: frame, isOnScreen: true, zOrderIndex: 0),
            // Hidden helper window for healthy app must NOT be added when Space topology is unavailable
            RawCGWindowInfo(windowID: 401, pid: 800, title: "", bounds: frame, isOnScreen: false, zOrderIndex: 1),
            // On-screen window of hung app MUST still be shown
            RawCGWindowInfo(windowID: 402, pid: 801, title: "Hung Window", bounds: frame, isOnScreen: true, zOrderIndex: 2),
            // Off-screen window of hung app is ignored without Space topology
            RawCGWindowInfo(windowID: 403, pid: 801, title: "Closed", bounds: frame, isOnScreen: false, zOrderIndex: 3)
        ]

        let reconciled = WindowEnumerationReconciler.reconcile(
            apps: [healthyApp, hungApp],
            cgWindows: cgWindows,
            spaceTopology: nil
        )

        XCTAssertEqual(reconciled.map(\.item.windowID), [400, 402])
    }

    func testFilterDeduplicatesRepeatedIDsAndWindowIDs() {
        let first = makeWindow(id: "wid:10", windowID: 10, pid: 1, title: "Primary")
        let sameID = makeWindow(id: "wid:10", windowID: 10, pid: 1, title: "Duplicate ID")
        let sameWID = makeWindow(id: "ax:1:1:Primary", windowID: 10, pid: 1, title: "Duplicate WID")
        let distinct = makeWindow(id: "wid:11", windowID: 11, pid: 2, title: "Second")

        let config = WindowSwitcherConfiguration(isEnabled: true)
        let filtered = WindowSwitcherEngine.filter([first, sameID, sameWID, distinct], configuration: config)

        XCTAssertEqual(filtered.map(\.id), ["wid:10", "wid:11"])
        XCTAssertEqual(filtered.map(\.title), ["Primary", "Second"])
    }
}
