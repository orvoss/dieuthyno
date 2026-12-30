import XCTest
@testable import DieuthynoCore

final class MenuBarHiderTests: XCTestCase {
    // MARK: - Configuration & Separator Styles

    func testDefaultConfigurationIsOptIn() {
        let config = MenuBarHiderConfiguration()
        XCTAssertFalse(config.isEnabled)
        XCTAssertFalse(config.useAlwaysHiddenSection)
        XCTAssertFalse(config.expandOnHover)
        XCTAssertTrue(config.autoRehideEnabled)
        XCTAssertEqual(config.autoRehideDelaySeconds, 8.0)
        XCTAssertTrue(config.rehideOnClickOutside)
        XCTAssertEqual(config.separatorStyle, .chevron)
        XCTAssertFalse(config.useFloatingBarForNotch)
        XCTAssertNil(config.toggleShortcut)
    }

    func testConfigurationClampingAndCodableRoundTrip() throws {
        var config = MenuBarHiderConfiguration(
            isEnabled: true,
            useAlwaysHiddenSection: true,
            expandOnHover: true,
            autoRehideEnabled: true,
            autoRehideDelaySeconds: 120.0,
            rehideOnClickOutside: false,
            separatorStyle: .slash,
            useFloatingBarForNotch: true,
            toggleShortcut: GlobalHotkey(keyCode: 4, modifiers: [.command, .option])
        )

        XCTAssertEqual(config.autoRehideDelaySeconds, MenuBarHiderConfiguration.maxAutoRehideDelaySeconds)

        config.autoRehideDelaySeconds = 0.5
        XCTAssertEqual(config.autoRehideDelaySeconds, MenuBarHiderConfiguration.minAutoRehideDelaySeconds)

        config.autoRehideDelaySeconds = .nan
        XCTAssertEqual(config.autoRehideDelaySeconds, MenuBarHiderConfiguration.defaultAutoRehideDelaySeconds)

        config.autoRehideDelaySeconds = .infinity
        XCTAssertEqual(config.autoRehideDelaySeconds, MenuBarHiderConfiguration.defaultAutoRehideDelaySeconds)

        config.autoRehideDelaySeconds = 15.0
        XCTAssertEqual(config.autoRehideDelaySeconds, 15.0)

        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(MenuBarHiderConfiguration.self, from: data)
        XCTAssertEqual(decoded, config)
    }

    func testConfigurationDecodesDefaultsAndClampsOutOfRangeJSON() throws {
        let emptyJSON = Data("{}".utf8)
        let defaultDecoded = try JSONDecoder().decode(MenuBarHiderConfiguration.self, from: emptyJSON)
        XCTAssertEqual(defaultDecoded, MenuBarHiderConfiguration())

        let outOfRangeJSON = Data(#"{"autoRehideDelaySeconds": 0.1, "isEnabled": true}"#.utf8)
        let clampedDecoded = try JSONDecoder().decode(MenuBarHiderConfiguration.self, from: outOfRangeJSON)
        XCTAssertTrue(clampedDecoded.isEnabled)
        XCTAssertEqual(
            clampedDecoded.autoRehideDelaySeconds,
            MenuBarHiderConfiguration.minAutoRehideDelaySeconds
        )
    }

    func testSeparatorStyleSymbolsAndMetadata() {
        let allStyles = MenuBarSeparatorStyle.allCases
        XCTAssertEqual(allStyles, [.chevron, .dot, .verticalBar, .slash])

        for style in allStyles {
            XCTAssertFalse(style.displayName.isEmpty)
            XCTAssertFalse(style.collapsedSymbolName.isEmpty)
            XCTAssertFalse(style.expandedSymbolName.isEmpty)
            XCTAssertNotEqual(style.collapsedSymbolName, style.expandedSymbolName)
            XCTAssertEqual(style.symbolName(isExpanded: false), style.collapsedSymbolName)
            XCTAssertEqual(style.symbolName(isExpanded: true), style.expandedSymbolName)
        }
    }

    // MARK: - State Machine: 2-Section Mode

    func testTwoSectionTransitionsAndDividerLengths() {
        var sm = MenuBarHiderStateMachine()

        XCTAssertEqual(sm.state, .collapsed)
        XCTAssertFalse(sm.state.isExpanded)
        XCTAssertEqual(
            sm.dividerLengths(useAlwaysHiddenSection: false),
            MenuBarDividerLengths(hidden: 10_000.0, alwaysHidden: nil)
        )

        // Expand hidden section
        XCTAssertEqual(sm.toggleHidden(), .expandedHidden)
        XCTAssertTrue(sm.state.isExpanded)
        XCTAssertFalse(sm.state.showsAlwaysHidden)
        XCTAssertEqual(
            sm.dividerLengths(useAlwaysHiddenSection: false),
            MenuBarDividerLengths(hidden: 16.0, alwaysHidden: nil)
        )

        // Collapse back
        XCTAssertEqual(sm.toggleHidden(), .collapsed)
        XCTAssertEqual(
            sm.dividerLengths(useAlwaysHiddenSection: false),
            MenuBarDividerLengths(hidden: 10_000.0, alwaysHidden: nil)
        )

        // toggleAll with useAlwaysHiddenSection == false falls back to toggleHidden
        XCTAssertEqual(sm.toggleAll(useAlwaysHiddenSection: false), .expandedHidden)
        XCTAssertEqual(sm.toggleAll(useAlwaysHiddenSection: false), .collapsed)
    }

    // MARK: - State Machine: 3-Section (Always-Hidden) Mode

    func testThreeSectionTransitionsAndDividerLengths() {
        var sm = MenuBarHiderStateMachine()

        // Collapsed: both dividers are full spacers
        XCTAssertEqual(
            sm.dividerLengths(useAlwaysHiddenSection: true),
            MenuBarDividerLengths(hidden: 10_000.0, alwaysHidden: 10_000.0)
        )

        // Expand primary hidden only: always-hidden remains a spacer
        XCTAssertEqual(sm.toggleHidden(), .expandedHidden)
        XCTAssertEqual(
            sm.dividerLengths(useAlwaysHiddenSection: true),
            MenuBarDividerLengths(hidden: 16.0, alwaysHidden: 10_000.0)
        )

        // Expand all: both dividers shrink to compact 16pt
        XCTAssertEqual(sm.toggleAll(useAlwaysHiddenSection: true), .expandedAll)
        XCTAssertTrue(sm.state.isExpanded)
        XCTAssertTrue(sm.state.showsAlwaysHidden)
        XCTAssertEqual(
            sm.dividerLengths(useAlwaysHiddenSection: true),
            MenuBarDividerLengths(hidden: 16.0, alwaysHidden: 16.0)
        )

        // Toggle all while already expandedAll collapses everything
        XCTAssertEqual(sm.toggleAll(useAlwaysHiddenSection: true), .collapsed)
        XCTAssertEqual(
            sm.dividerLengths(useAlwaysHiddenSection: true),
            MenuBarDividerLengths(hidden: 10_000.0, alwaysHidden: 10_000.0)
        )

        // Toggle all directly from collapsed enters expandedAll
        XCTAssertEqual(sm.toggleAll(useAlwaysHiddenSection: true), .expandedAll)

        // Toggle hidden from expandedAll collapses everything
        XCTAssertEqual(sm.toggleHidden(), .collapsed)
    }

    func testReconcileDowngradesExpandedAllWhenAlwaysHiddenDisabled() {
        var sm = MenuBarHiderStateMachine()
        sm.toggleAll(useAlwaysHiddenSection: true)
        XCTAssertEqual(sm.state, .expandedAll)

        XCTAssertEqual(sm.reconcile(useAlwaysHiddenSection: false), .expandedHidden)
        XCTAssertEqual(sm.state, .expandedHidden)
    }

    // MARK: - Hover Expansion & Collapse

    func testExpandFromHoverAndCollapse() {
        var sm = MenuBarHiderStateMachine()

        // Hover from collapsed expands hidden section
        XCTAssertEqual(sm.expandFromHover(), .expandedHidden)

        // Hover while already expandedHidden keeps expandedHidden
        XCTAssertEqual(sm.expandFromHover(), .expandedHidden)

        // Hover while expandedAll preserves expandedAll without downgrading
        sm.toggleAll(useAlwaysHiddenSection: true)
        XCTAssertEqual(sm.state, .expandedAll)
        XCTAssertEqual(sm.expandFromHover(), .expandedAll)

        // Collapse resets state and clears any scheduled deadline
        let config = MenuBarHiderConfiguration(isEnabled: true, autoRehideEnabled: true, autoRehideDelaySeconds: 10)
        _ = sm.scheduleAutoRehide(now: Date(timeIntervalSince1970: 1_000), config: config)
        XCTAssertNotNil(sm.scheduledAutoRehideDeadline)

        XCTAssertEqual(sm.collapse(), .collapsed)
        XCTAssertNil(sm.scheduledAutoRehideDeadline)
    }

    // MARK: - Auto-Rehide Scheduling & Deadline Evaluation

    func testAutoRehideSchedulingAndEvaluation() {
        var sm = MenuBarHiderStateMachine()
        let config = MenuBarHiderConfiguration(
            isEnabled: true,
            autoRehideEnabled: true,
            autoRehideDelaySeconds: 12.0
        )
        let disabledRehideConfig = MenuBarHiderConfiguration(
            isEnabled: true,
            autoRehideEnabled: false,
            autoRehideDelaySeconds: 12.0
        )
        let t0 = Date(timeIntervalSince1970: 5_000)

        // Collapsed state should not schedule auto-rehide
        XCTAssertFalse(sm.shouldScheduleAutoRehide(config: config))
        XCTAssertNil(sm.autoRehideDeadline(now: t0, config: config))

        // Expanded with autoRehideEnabled == false should not schedule
        sm.toggleHidden()
        XCTAssertFalse(sm.shouldScheduleAutoRehide(config: disabledRehideConfig))
        XCTAssertNil(sm.autoRehideDeadline(now: t0, config: disabledRehideConfig))

        // Expanded with autoRehideEnabled == true schedules deadline at t0 + 12s
        XCTAssertTrue(sm.shouldScheduleAutoRehide(config: config))
        let expectedDeadline = t0.addingTimeInterval(12.0)
        XCTAssertEqual(sm.autoRehideDeadline(now: t0, config: config), expectedDeadline)
        XCTAssertEqual(sm.scheduleAutoRehide(now: t0, config: config), expectedDeadline)
        XCTAssertEqual(sm.scheduledAutoRehideDeadline, expectedDeadline)

        // Before deadline: does not collapse
        XCTAssertFalse(sm.evaluateAutoRehide(now: t0.addingTimeInterval(11.9)))
        XCTAssertEqual(sm.state, .expandedHidden)
        XCTAssertEqual(sm.scheduledAutoRehideDeadline, expectedDeadline)

        // At deadline: collapses and clears deadline
        XCTAssertTrue(sm.evaluateAutoRehide(now: expectedDeadline))
        XCTAssertEqual(sm.state, .collapsed)
        XCTAssertNil(sm.scheduledAutoRehideDeadline)

        // Subsequent evaluation returns false
        XCTAssertFalse(sm.evaluateAutoRehide(now: t0.addingTimeInterval(20.0)))
    }

    // MARK: - Divider X-Order Validation & First-Enable Setup

    func testDividerOrderValidationAndSafeSpacerLengths() {
        // Valid left-to-right order: alwaysHidden (800) < hidden (900) < toggle (1000)
        XCTAssertEqual(
            MenuBarHiderStateMachine.validateDividerOrder(
                toggleMinX: 1000,
                hiddenDividerMinX: 900,
                alwaysHiddenDividerMinX: 800,
                useAlwaysHiddenSection: true
            ),
            .valid
        )

        // Hidden divider dragged to the right of toggle (1050 >= 1000): must refuse 10,000pt expansion.
        let hiddenSwapped = MenuBarHiderStateMachine.validateDividerOrder(
            toggleMinX: 1000,
            hiddenDividerMinX: 1050,
            alwaysHiddenDividerMinX: 800,
            useAlwaysHiddenSection: true
        )
        XCTAssertEqual(hiddenSwapped, .hiddenDividerRightOfToggle)
        XCTAssertEqual(
            MenuBarHiderStateMachine.safeDividerLengths(
                for: .collapsed,
                useAlwaysHiddenSection: true,
                orderStatus: hiddenSwapped
            ),
            MenuBarDividerLengths(
                hidden: MenuBarHiderStateMachine.compactDividerLength,
                alwaysHidden: MenuBarHiderStateMachine.compactDividerLength
            )
        )

        // Always-hidden divider dragged to the right of hidden divider (950 >= 900).
        let alwaysSwapped = MenuBarHiderStateMachine.validateDividerOrder(
            toggleMinX: 1000,
            hiddenDividerMinX: 900,
            alwaysHiddenDividerMinX: 950,
            useAlwaysHiddenSection: true
        )
        XCTAssertEqual(alwaysSwapped, .alwaysHiddenDividerRightOfHidden)
        XCTAssertEqual(
            MenuBarHiderStateMachine.safeDividerLengths(
                for: .collapsed,
                useAlwaysHiddenSection: true,
                orderStatus: alwaysSwapped
            ),
            MenuBarDividerLengths(
                hidden: MenuBarHiderStateMachine.collapsedSpacerLength,
                alwaysHidden: MenuBarHiderStateMachine.compactDividerLength
            )
        )

        // When always-hidden section is disabled, alwaysHiddenDividerMinX is ignored.
        XCTAssertEqual(
            MenuBarHiderStateMachine.validateDividerOrder(
                toggleMinX: 1000,
                hiddenDividerMinX: 900,
                alwaysHiddenDividerMinX: 1200,
                useAlwaysHiddenSection: false
            ),
            .valid
        )

        // Unknown positions (e.g. before initial AppKit layout) default to valid.
        XCTAssertEqual(
            MenuBarHiderStateMachine.validateDividerOrder(
                toggleMinX: nil,
                hiddenDividerMinX: nil,
                alwaysHiddenDividerMinX: nil,
                useAlwaysHiddenSection: false
            ),
            .valid
        )
    }

    func testExpandForSetupRevealsDividersWithoutAutoRehideDeadline() {
        var sm = MenuBarHiderStateMachine()
        let config = MenuBarHiderConfiguration(isEnabled: true, autoRehideEnabled: true, autoRehideDelaySeconds: 8)
        _ = sm.toggleHidden()
        _ = sm.scheduleAutoRehide(now: Date(timeIntervalSince1970: 1_000), config: config)
        XCTAssertNotNil(sm.scheduledAutoRehideDeadline)

        XCTAssertEqual(sm.expandForSetup(useAlwaysHiddenSection: false), .expandedHidden)
        XCTAssertNil(sm.scheduledAutoRehideDeadline)

        XCTAssertEqual(sm.expandForSetup(useAlwaysHiddenSection: true), .expandedAll)
        XCTAssertNil(sm.scheduledAutoRehideDeadline)
    }

    // MARK: - macOS 27 Item Width Limit

    func testCollapsedSpacerStaysUnderHalfScreenWhenItemWidthIsLimited() {
        XCTAssertEqual(MenuBarHiderStateMachine.collapsedSpacerLength(screenWidth: 1352, limitsItemWidth: true), 600)
        for width in [1024.0, 1280, 1352, 1512, 1728, 2560, 3440] {
            let length = MenuBarHiderStateMachine.collapsedSpacerLength(screenWidth: width, limitsItemWidth: true)
            XCTAssertLessThan(length + 16, width / 2)
            XCTAssertGreaterThan(length, 370)
        }
        for invalid in [nil, 0, -5, Double.nan] as [Double?] {
            XCTAssertEqual(MenuBarHiderStateMachine.collapsedSpacerLength(screenWidth: invalid, limitsItemWidth: true), 564)
        }
        XCTAssertEqual(
            MenuBarHiderStateMachine.collapsedSpacerLength(screenWidth: 1352, limitsItemWidth: false),
            MenuBarHiderStateMachine.collapsedSpacerLength
        )
    }

    func testCollapsedLengthAppliesToBothDividersButNeverWhenOutOfOrder() {
        XCTAssertEqual(
            MenuBarHiderStateMachine.safeDividerLengths(
                for: .collapsed, useAlwaysHiddenSection: true, orderStatus: .valid, collapsedLength: 600
            ),
            MenuBarDividerLengths(hidden: 600, alwaysHidden: 600)
        )
        XCTAssertEqual(
            MenuBarHiderStateMachine.safeDividerLengths(
                for: .collapsed,
                useAlwaysHiddenSection: false,
                orderStatus: .hiddenDividerRightOfToggle,
                collapsedLength: 600
            ),
            MenuBarDividerLengths(hidden: MenuBarHiderStateMachine.compactDividerLength, alwaysHidden: nil)
        )
    }
}
