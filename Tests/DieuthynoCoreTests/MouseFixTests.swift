import XCTest
@testable import DieuthynoCore

final class MouseFixTests: XCTestCase {
    // MARK: - Configuration Tests

    func testDefaultConfigurationProvidesExpectedBindingsAndTapRequirements() {
        let config = MouseFixConfiguration()

        XCTAssertTrue(config.isEnabled)
        XCTAssertTrue(config.reverseScrollDirection)
        XCTAssertTrue(config.onlyAffectDiscreteMice)
        XCTAssertEqual(config.smoothnessPreset, .high)
        XCTAssertEqual(config.shiftScrollAction, .horizontalScroll)
        XCTAssertTrue(config.needsScrollTap)
        XCTAssertTrue(config.needsButtonTap)
        XCTAssertEqual(config.activeBindingCount, 8)

        // Middle button preserves single click (no single-click override) while supporting gestures.
        XCTAssertNil(config.binding(for: .middle, trigger: .click))
        XCTAssertEqual(config.binding(for: .middle, trigger: .dragUp)?.action, .missionControl)
        XCTAssertEqual(config.binding(for: .middle, trigger: .dragDown)?.action, .appExpose)
        XCTAssertEqual(config.binding(for: .middle, trigger: .dragLeft)?.action, .spaceRight)
        XCTAssertEqual(config.binding(for: .middle, trigger: .dragRight)?.action, .spaceLeft)
        XCTAssertEqual(config.binding(for: .middle, trigger: .doubleClick)?.action, .smartZoom)
        XCTAssertEqual(config.binding(for: .middle, trigger: .hold)?.action, .showDesktop)
        XCTAssertEqual(config.binding(for: .button4, trigger: .click)?.action, .navigateBack)
        XCTAssertEqual(config.binding(for: .button5, trigger: .click)?.action, .navigateForward)
    }

    func testConfigurationCodableRoundTripAndPartialDecodingDefaults() throws {
        var original = MouseFixConfiguration(
            isEnabled: true,
            reverseScrollDirection: false,
            smoothnessPreset: .custom,
            scrollSpeedMultiplier: 2.25,
            smoothnessDurationMs: 220,
            scrollAcceleration: 1.8,
            dragToScrollButton: .button6,
            pointerMode: .custom,
            pointerSensitivity: 1.75,
            disablePointerAcceleration: true,
            excludedBundleIdentifiers: ["com.figma.Desktop", " com.apple.Preview ", "com.figma.desktop"],
            toggleShortcut: GlobalHotkey(keyCode: 46, modifiers: [.control, .option])
        )
        original.addExcludedBundle("org.blenderfoundation.blender")

        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(MouseFixConfiguration.self, from: data)
        XCTAssertEqual(decoded, original)
        XCTAssertEqual(decoded.excludedBundleIdentifiers, [
            "com.apple.Preview",
            "com.figma.Desktop",
            "org.blenderfoundation.blender"
        ])

        // Partial legacy JSON should decode cleanly using defaults.
        let minimalJSON = Data(#"{"isEnabled":false,"reverseScrollDirection":false}"#.utf8)
        let minimalDecoded = try JSONDecoder().decode(MouseFixConfiguration.self, from: minimalJSON)
        XCTAssertFalse(minimalDecoded.isEnabled)
        XCTAssertFalse(minimalDecoded.reverseScrollDirection)
        XCTAssertEqual(minimalDecoded.smoothnessPreset, .high)
        XCTAssertEqual(minimalDecoded.buttonBindings.count, MouseFixConfiguration.defaultButtonBindings.count)
    }

    func testConfigurationTapGatingDisablesTapsWhenFeaturesAreOff() {
        let minimal = MouseFixConfiguration(
            isEnabled: true,
            reverseScrollDirection: false,
            reverseHorizontalScroll: false,
            smoothnessPreset: .off,
            scrollSpeedMultiplier: 1.0,
            shiftScrollAction: .none,
            optionScrollAction: .none,
            commandScrollAction: .none,
            controlScrollAction: .none,
            buttonRemappingEnabled: false
        )
        XCTAssertFalse(minimal.needsScrollTap)
        XCTAssertFalse(minimal.needsButtonTap)
        XCTAssertFalse(minimal.needsEventTap)
    }

    // MARK: - Smooth Scroll Engine Tests

    func testTrackpadContinuousEventsPassThroughWhenDiscreteOnlyEnabled() {
        var engine = SmoothScrollEngine()
        let config = MouseFixConfiguration(onlyAffectDiscreteMice: true)

        let trackpadInput = ScrollWheelInput(
            deltaY: -12,
            isContinuous: true,
            scrollPhase: 2,
            timestamp: 1.0
        )
        let decision = engine.ingest(
            trackpadInput,
            configuration: config,
            frontmostBundleIdentifier: "com.apple.Safari"
        )
        XCTAssertEqual(decision, .passThrough)
        XCTAssertFalse(engine.isAnimating)
    }

    func testReverseScrollWithSmoothingOffEmitsImmediateInvertedDelta() {
        var engine = SmoothScrollEngine()
        let config = MouseFixConfiguration(
            reverseScrollDirection: true,
            smoothnessPreset: .off,
            scrollSpeedMultiplier: 2.0
        )

        let decision = engine.ingest(
            ScrollWheelInput(deltaY: -3, timestamp: 1.0),
            configuration: config,
            frontmostBundleIdentifier: "com.apple.Safari"
        )
        XCTAssertEqual(decision, .emitImmediate(deltaY: 6, deltaX: 0, stripModifiers: []))
        XCTAssertFalse(engine.isAnimating)
    }

    func testShiftScrollConvertsVerticalToHorizontalAndStripsShift() {
        var engine = SmoothScrollEngine()
        let config = MouseFixConfiguration(
            reverseScrollDirection: true,
            smoothnessPreset: .off,
            shiftScrollAction: .horizontalScroll
        )

        let decision = engine.ingest(
            ScrollWheelInput(deltaY: -2, modifiers: [.shift], timestamp: 1.0),
            configuration: config,
            frontmostBundleIdentifier: "com.apple.Safari"
        )
        XCTAssertEqual(decision, .emitImmediate(deltaY: 0, deltaX: 2, stripModifiers: [.shift]))
    }

    func testReverseHorizontalScrollCombinesCleanlyWithShiftScroll() {
        let cases: [(revV: Bool, revH: Bool, expectedX: Int32)] = [
            (false, false, -2),
            (true,  false,  2),
            (false, true,   2),
            (true,  true,  -2)
        ]

        for testCase in cases {
            var engine = SmoothScrollEngine()
            let config = MouseFixConfiguration(
                reverseScrollDirection: testCase.revV,
                reverseHorizontalScroll: testCase.revH,
                smoothnessPreset: .off,
                shiftScrollAction: .horizontalScroll
            )

            let decision = engine.ingest(
                ScrollWheelInput(deltaY: -2, modifiers: [.shift], timestamp: 1.0),
                configuration: config,
                frontmostBundleIdentifier: "com.apple.Safari"
            )
            XCTAssertEqual(
                decision,
                .emitImmediate(deltaY: 0, deltaX: testCase.expectedX, stripModifiers: [.shift]),
                "Failed for revV=\(testCase.revV), revH=\(testCase.revH)"
            )
        }
    }

    func testActiveScrollModifiersAreStrippedOnImmediateAndSmoothFrames() {
        // Immediate mode: Option + Scroll (fast scroll) strips .option.
        var immediateEngine = SmoothScrollEngine()
        let immediateConfig = MouseFixConfiguration(
            reverseScrollDirection: false,
            smoothnessPreset: .off,
            optionScrollAction: .fastScroll,
            controlScrollAction: .precisionScroll
        )

        let optDecision = immediateEngine.ingest(
            ScrollWheelInput(deltaY: 2, modifiers: [.option], timestamp: 1.0),
            configuration: immediateConfig,
            frontmostBundleIdentifier: "com.apple.Safari"
        )
        XCTAssertEqual(optDecision, .emitImmediate(deltaY: 5, deltaX: 0, stripModifiers: [.option]))

        let ctrlDecision = immediateEngine.ingest(
            ScrollWheelInput(deltaY: 4, modifiers: [.control], timestamp: 1.1),
            configuration: immediateConfig,
            frontmostBundleIdentifier: "com.apple.Safari"
        )
        XCTAssertEqual(ctrlDecision, .emitImmediate(deltaY: 1, deltaX: 0, stripModifiers: [.control]))

        // Smooth mode: emitted frames carry stripModifiers = [.option] until settled.
        var smoothEngine = SmoothScrollEngine()
        let smoothConfig = MouseFixConfiguration(
            reverseScrollDirection: false,
            smoothnessPreset: .regular,
            optionScrollAction: .fastScroll
        )
        let smoothDecision = smoothEngine.ingest(
            ScrollWheelInput(deltaY: 1, modifiers: [.option], timestamp: 2.0),
            configuration: smoothConfig,
            frontmostBundleIdentifier: "com.apple.Safari"
        )
        XCTAssertEqual(smoothDecision, .animateSmoothly)

        let firstFrame = smoothEngine.advance(dt: 1.0 / 60.0, configuration: smoothConfig)
        XCTAssertEqual(firstFrame?.phase, .began)
        XCTAssertEqual(firstFrame?.stripModifiers, [.option])
    }

    func testZoomModifierEmitsZoomSteps() {
        var engine = SmoothScrollEngine()
        let config = MouseFixConfiguration(
            reverseScrollDirection: true,
            commandScrollAction: .zoom
        )

        let zoomIn = engine.ingest(
            ScrollWheelInput(deltaY: -1, modifiers: [.command], timestamp: 1.0),
            configuration: config,
            frontmostBundleIdentifier: "com.apple.Preview"
        )
        XCTAssertEqual(zoomIn, .emitZoom(steps: 1))

        let zoomOut = engine.ingest(
            ScrollWheelInput(deltaY: 1, modifiers: [.command], timestamp: 1.1),
            configuration: config,
            frontmostBundleIdentifier: "com.apple.Preview"
        )
        XCTAssertEqual(zoomOut, .emitZoom(steps: -1))
    }

    func testSmoothScrollConvergesToIdleWithProperPhases() {
        var engine = SmoothScrollEngine()
        let config = MouseFixConfiguration(
            reverseScrollDirection: true,
            smoothnessPreset: .regular,
            scrollSpeedMultiplier: 1.0
        )

        let decision = engine.ingest(
            ScrollWheelInput(deltaY: -1, timestamp: 1.0),
            configuration: config,
            frontmostBundleIdentifier: "com.apple.Safari"
        )
        XCTAssertEqual(decision, .animateSmoothly)
        XCTAssertTrue(engine.isAnimating)

        var frames: [SmoothScrollFrame] = []
        for _ in 0..<180 {
            guard let frame = engine.advance(dt: 1.0 / 120.0, configuration: config) else {
                break
            }
            frames.append(frame)
        }

        XCTAssertFalse(engine.isAnimating, "Engine must stop animating once settled so timer uses 0% idle CPU")
        XCTAssertGreaterThan(frames.count, 5)
        XCTAssertEqual(frames.first?.phase, .began)
        XCTAssertEqual(frames.last?.phase, .ended)

        let totalPixels = frames.reduce(0) { $0 + Int($1.pixelDeltaY) }
        // Reversed from -1 -> positive ~38px
        XCTAssertGreaterThanOrEqual(totalPixels, 35)
        XCTAssertLessThanOrEqual(totalPixels, 41)
    }

    func testDirectionReversalImmediatelyCancelsOpposingMomentum() {
        var engine = SmoothScrollEngine()
        let config = MouseFixConfiguration(
            reverseScrollDirection: false,
            smoothnessPreset: .high
        )

        _ = engine.ingest(ScrollWheelInput(deltaY: 3, timestamp: 1.0), configuration: config, frontmostBundleIdentifier: nil)
        XCTAssertGreaterThan(engine.remainingY, 0)

        _ = engine.ingest(ScrollWheelInput(deltaY: -1, timestamp: 1.05), configuration: config, frontmostBundleIdentifier: nil)
        XCTAssertLessThan(engine.remainingY, 0)
    }

    func testExcludedAppPassesScrollThroughUntouched() {
        var engine = SmoothScrollEngine()
        let config = MouseFixConfiguration(excludedBundleIdentifiers: ["com.microsoft.rdc.macos"])

        let decision = engine.ingest(
            ScrollWheelInput(deltaY: -2, timestamp: 1.0),
            configuration: config,
            frontmostBundleIdentifier: "com.microsoft.rdc.macos"
        )
        XCTAssertEqual(decision, .passThrough)
        XCTAssertFalse(engine.isAnimating)
    }

    func testDragToScrollCoastsAndSettlesCleanly() {
        var engine = SmoothScrollEngine()
        let config = MouseFixConfiguration(smoothnessPreset: .regular, dragToScrollSpeed: 1.5)

        let frame1 = engine.ingestDragScroll(deltaX: 0, deltaY: 20, dt: 1.0 / 60.0, configuration: config)
        XCTAssertEqual(frame1.phase, .began)
        XCTAssertEqual(frame1.pixelDeltaY, 30)

        let frame2 = engine.ingestDragScroll(deltaX: 0, deltaY: 25, dt: 1.0 / 60.0, configuration: config)
        XCTAssertEqual(frame2.phase, .changed)
        XCTAssertGreaterThan(frame2.pixelDeltaY, 0)

        engine.endDragScroll(configuration: config)
        XCTAssertTrue(engine.isAnimating)

        var coastFrames = 0
        while engine.advance(dt: 1.0 / 60.0, configuration: config) != nil {
            coastFrames += 1
            if coastFrames > 300 { break }
        }
        XCTAssertGreaterThan(coastFrames, 2)
        XCTAssertFalse(engine.isAnimating)
    }

    // MARK: - Button & Click-and-Drag Gesture State Machine Tests

    func testSingleClickOnlyButtonFiresImmediatelyWithoutDelay() {
        var machine = MouseButtonGestureStateMachine()
        let config = MouseFixConfiguration() // Button 4 has only .click -> .navigateBack
        let pt = PointerPoint(x: 300, y: 300)

        let down = machine.process(
            event: .buttonDown(button: .button4, location: pt, timestamp: 1.0),
            configuration: config,
            frontmostBundleIdentifier: "com.apple.Safari"
        )
        XCTAssertTrue(down.consumeOriginalEvent)
        XCTAssertEqual(down.performAction, .navigateBack)
        XCTAssertNil(down.scheduleHoldTimer)
        XCTAssertNil(down.scheduleDoubleClickTimer)
        XCTAssertFalse(machine.needsActiveDragMonitoring)

        let up = machine.process(
            event: .buttonUp(button: .button4, location: pt, timestamp: 1.08),
            configuration: config,
            frontmostBundleIdentifier: "com.apple.Safari"
        )
        XCTAssertTrue(up.consumeOriginalEvent)
        XCTAssertEqual(machine.phase, .idle)
    }

    func testUnboundButtonPassesThroughUntouched() {
        var machine = MouseButtonGestureStateMachine()
        let config = MouseFixConfiguration() // Button 6 is unbound by default
        let pt = PointerPoint(x: 200, y: 200)

        let down = machine.process(
            event: .buttonDown(button: .button6, location: pt, timestamp: 1.0),
            configuration: config,
            frontmostBundleIdentifier: "com.apple.Safari"
        )
        XCTAssertEqual(down, .passThrough)
        XCTAssertEqual(machine.phase, .idle)
    }

    func testMiddleButtonDirectionalDragsTriggerConfiguredActions() {
        let config = MouseFixConfiguration(dragThresholdPoints: 25.0)
        let origin = PointerPoint(x: 500, y: 500)

        let cases: [(PointerPoint, MouseAction)] = [
            (PointerPoint(x: 500, y: 460), .missionControl), // Up (Quartz Y decreases upward)
            (PointerPoint(x: 500, y: 540), .appExpose),      // Down
            (PointerPoint(x: 460, y: 500), .spaceRight),     // Left
            (PointerPoint(x: 540, y: 500), .spaceLeft)       // Right
        ]

        for (target, expectedAction) in cases {
            var machine = MouseButtonGestureStateMachine()
            let down = machine.process(
                event: .buttonDown(button: .middle, location: origin, timestamp: 1.0),
                configuration: config,
                frontmostBundleIdentifier: "com.apple.Safari"
            )
            XCTAssertTrue(down.consumeOriginalEvent)
            XCTAssertTrue(machine.needsActiveDragMonitoring)
            XCTAssertNotNil(down.scheduleHoldTimer)

            let drag = machine.process(
                event: .buttonDragged(button: .middle, location: target, timestamp: 1.05),
                configuration: config,
                frontmostBundleIdentifier: "com.apple.Safari"
            )
            XCTAssertTrue(drag.consumeOriginalEvent)
            XCTAssertTrue(drag.cancelHoldTimer)
            XCTAssertEqual(drag.performAction, expectedAction)

            let up = machine.process(
                event: .buttonUp(button: .middle, location: target, timestamp: 1.1),
                configuration: config,
                frontmostBundleIdentifier: "com.apple.Safari"
            )
            XCTAssertTrue(up.consumeOriginalEvent)
            XCTAssertEqual(machine.phase, .idle)
            XCTAssertFalse(machine.needsActiveDragMonitoring)
        }
    }

    func testMiddleButtonSingleClickReplaysNativeMiddleClickAfterDoubleClickWindow() throws {
        var machine = MouseButtonGestureStateMachine()
        let config = MouseFixConfiguration(doubleClickWindowMs: 250)
        let pt = PointerPoint(x: 400, y: 400)

        let down = machine.process(
            event: .buttonDown(button: .middle, location: pt, timestamp: 1.0),
            configuration: config,
            frontmostBundleIdentifier: "com.apple.Safari"
        )
        XCTAssertTrue(down.consumeOriginalEvent)

        let up = machine.process(
            event: .buttonUp(button: .middle, location: pt, timestamp: 1.06),
            configuration: config,
            frontmostBundleIdentifier: "com.apple.Safari"
        )
        XCTAssertTrue(up.consumeOriginalEvent)
        XCTAssertTrue(up.cancelHoldTimer)
        let dblTimer = try XCTUnwrap(up.scheduleDoubleClickTimer)
        XCTAssertEqual(dblTimer.button, .middle)
        XCTAssertFalse(machine.needsActiveDragMonitoring)

        let timerFired = machine.process(
            event: .doubleClickTimerFired(button: .middle, token: dblTimer.token),
            configuration: config,
            frontmostBundleIdentifier: "com.apple.Safari"
        )
        XCTAssertEqual(timerFired.replayButtonClick?.button, .middle)
        XCTAssertEqual(timerFired.replayButtonClick?.location, pt)
        XCTAssertEqual(machine.phase, .idle)
    }

    func testMiddleButtonDoubleClickTriggersSmartZoom() {
        var machine = MouseButtonGestureStateMachine()
        let config = MouseFixConfiguration(doubleClickWindowMs: 280)
        let pt = PointerPoint(x: 400, y: 400)

        _ = machine.process(event: .buttonDown(button: .middle, location: pt, timestamp: 1.0), configuration: config, frontmostBundleIdentifier: nil)
        _ = machine.process(event: .buttonUp(button: .middle, location: pt, timestamp: 1.05), configuration: config, frontmostBundleIdentifier: nil)

        let down2 = machine.process(event: .buttonDown(button: .middle, location: pt, timestamp: 1.15), configuration: config, frontmostBundleIdentifier: nil)
        XCTAssertTrue(down2.cancelDoubleClickTimer)

        let up2 = machine.process(event: .buttonUp(button: .middle, location: pt, timestamp: 1.20), configuration: config, frontmostBundleIdentifier: nil)
        XCTAssertEqual(up2.performAction, .smartZoom)
        XCTAssertEqual(machine.phase, .idle)
    }

    func testMiddleButtonClickAndHoldTriggersShowDesktop() throws {
        var machine = MouseButtonGestureStateMachine()
        let config = MouseFixConfiguration(holdDurationMs: 300)
        let pt = PointerPoint(x: 400, y: 400)

        let down = machine.process(event: .buttonDown(button: .middle, location: pt, timestamp: 1.0), configuration: config, frontmostBundleIdentifier: nil)
        let holdTimer = try XCTUnwrap(down.scheduleHoldTimer)

        // Small jitter below drag threshold should not cancel hold.
        _ = machine.process(
            event: .buttonDragged(button: .middle, location: PointerPoint(x: 403, y: 402), timestamp: 1.1),
            configuration: config,
            frontmostBundleIdentifier: nil
        )

        let fired = machine.process(
            event: .holdTimerFired(button: .middle, token: holdTimer.token),
            configuration: config,
            frontmostBundleIdentifier: nil
        )
        XCTAssertEqual(fired.performAction, .showDesktop)

        let up = machine.process(
            event: .buttonUp(button: .middle, location: PointerPoint(x: 403, y: 402), timestamp: 1.4),
            configuration: config,
            frontmostBundleIdentifier: nil
        )
        XCTAssertTrue(up.consumeOriginalEvent)
        XCTAssertNil(up.replayButtonClick)
        XCTAssertEqual(machine.phase, .idle)
    }

    func testDragToScrollButtonEmitsContinuousDeltasAndEndsOnRelease() {
        var machine = MouseButtonGestureStateMachine()
        let config = MouseFixConfiguration(dragToScrollButton: .button6)
        let origin = PointerPoint(x: 500, y: 500)

        _ = machine.process(event: .buttonDown(button: .button6, location: origin, timestamp: 1.0), configuration: config, frontmostBundleIdentifier: nil)
        XCTAssertTrue(machine.needsActiveDragMonitoring)

        let drag1 = machine.process(
            event: .buttonDragged(button: .button6, location: PointerPoint(x: 510, y: 520), timestamp: 1.02),
            configuration: config,
            frontmostBundleIdentifier: nil
        )
        XCTAssertTrue(drag1.consumeOriginalEvent)
        XCTAssertEqual(drag1.dragScrollDelta?.deltaX, 10)
        XCTAssertEqual(drag1.dragScrollDelta?.deltaY, 20)

        let drag2 = machine.process(
            event: .buttonDragged(button: .button6, location: PointerPoint(x: 515, y: 535), timestamp: 1.04),
            configuration: config,
            frontmostBundleIdentifier: nil
        )
        XCTAssertEqual(drag2.dragScrollDelta?.deltaX, 5)
        XCTAssertEqual(drag2.dragScrollDelta?.deltaY, 15)

        let up = machine.process(
            event: .buttonUp(button: .button6, location: PointerPoint(x: 515, y: 535), timestamp: 1.06),
            configuration: config,
            frontmostBundleIdentifier: nil
        )
        XCTAssertTrue(up.consumeOriginalEvent)
        XCTAssertTrue(up.endDragScroll)
        XCTAssertEqual(machine.phase, .idle)
        XCTAssertFalse(machine.needsActiveDragMonitoring)
    }

    func testExcludedAppPassesButtonEventsThrough() {
        var machine = MouseButtonGestureStateMachine()
        let config = MouseFixConfiguration(excludedBundleIdentifiers: ["com.valvesoftware.steam"])
        let pt = PointerPoint(x: 300, y: 300)

        let down = machine.process(
            event: .buttonDown(button: .button4, location: pt, timestamp: 1.0),
            configuration: config,
            frontmostBundleIdentifier: "com.valvesoftware.steam"
        )
        XCTAssertEqual(down, .passThrough)
        XCTAssertEqual(machine.phase, .idle)
    }

    func testSimultaneousExtraButtonPressDoesNotCorruptInFlightGesture() throws {
        var machine = MouseButtonGestureStateMachine()
        let config = MouseFixConfiguration(dragThresholdPoints: 30.0, holdDurationMs: 300.0)
        let origin = PointerPoint(x: 400, y: 400)

        // Start a Middle-button press (arms hold timer and drag monitoring).
        let middleDown = machine.process(
            event: .buttonDown(button: .middle, location: origin, timestamp: 1.0),
            configuration: config,
            frontmostBundleIdentifier: "com.apple.Safari"
        )
        XCTAssertTrue(middleDown.consumeOriginalEvent)
        XCTAssertTrue(machine.hasActivePress)
        let holdTimer = try XCTUnwrap(middleDown.scheduleHoldTimer)

        // Press and release Button 4 while Middle is still held down -> must pass through without
        // firing Button 4's action, cancelling Middle's hold timer, or clobbering Middle's phase.
        let sideDown = machine.process(
            event: .buttonDown(button: .button4, location: origin, timestamp: 1.05),
            configuration: config,
            frontmostBundleIdentifier: "com.apple.Safari"
        )
        XCTAssertEqual(sideDown, .passThrough)
        XCTAssertTrue(machine.hasActivePress)

        let sideUp = machine.process(
            event: .buttonUp(button: .button4, location: origin, timestamp: 1.08),
            configuration: config,
            frontmostBundleIdentifier: "com.apple.Safari"
        )
        XCTAssertEqual(sideUp, .passThrough)

        // Middle's hold timer still fires cleanly and Middle's buttonUp stays balanced & consumed.
        let holdFired = machine.process(
            event: .holdTimerFired(button: .middle, token: holdTimer.token),
            configuration: config,
            frontmostBundleIdentifier: "com.apple.Safari"
        )
        XCTAssertEqual(holdFired.performAction, .showDesktop)

        let middleUp = machine.process(
            event: .buttonUp(button: .middle, location: origin, timestamp: 1.4),
            configuration: config,
            frontmostBundleIdentifier: "com.apple.Safari"
        )
        XCTAssertTrue(middleUp.consumeOriginalEvent)
        XCTAssertEqual(machine.phase, .idle)
        XCTAssertFalse(machine.hasActivePress)
    }

    func testSimultaneousButtonPressDuringDragScrollPreservesDragScrollSession() {
        var machine = MouseButtonGestureStateMachine()
        let config = MouseFixConfiguration(dragToScrollButton: .button6)
        let origin = PointerPoint(x: 500, y: 500)

        _ = machine.process(event: .buttonDown(button: .button6, location: origin, timestamp: 1.0), configuration: config, frontmostBundleIdentifier: nil)
        let drag1 = machine.process(
            event: .buttonDragged(button: .button6, location: PointerPoint(x: 500, y: 520), timestamp: 1.02),
            configuration: config,
            frontmostBundleIdentifier: nil
        )
        XCTAssertNotNil(drag1.dragScrollDelta)

        // Simultaneous press of Button 4 passes through without terminating drag-scroll.
        let otherDown = machine.process(
            event: .buttonDown(button: .button4, location: PointerPoint(x: 500, y: 520), timestamp: 1.03),
            configuration: config,
            frontmostBundleIdentifier: nil
        )
        XCTAssertEqual(otherDown, .passThrough)

        let otherUp = machine.process(
            event: .buttonUp(button: .button4, location: PointerPoint(x: 500, y: 520), timestamp: 1.04),
            configuration: config,
            frontmostBundleIdentifier: nil
        )
        XCTAssertEqual(otherUp, .passThrough)

        // Button 6 drag-scroll continues and ends cleanly on Button 6 release.
        let drag2 = machine.process(
            event: .buttonDragged(button: .button6, location: PointerPoint(x: 500, y: 540), timestamp: 1.05),
            configuration: config,
            frontmostBundleIdentifier: nil
        )
        XCTAssertEqual(drag2.dragScrollDelta?.deltaY, 20)

        let up = machine.process(
            event: .buttonUp(button: .button6, location: PointerPoint(x: 500, y: 540), timestamp: 1.08),
            configuration: config,
            frontmostBundleIdentifier: nil
        )
        XCTAssertTrue(up.consumeOriginalEvent)
        XCTAssertTrue(up.endDragScroll)
        XCTAssertEqual(machine.phase, .idle)
    }

    func testDragExceedingJitterThresholdCancelsHoldTimer() throws {
        var machine = MouseButtonGestureStateMachine()
        let config = MouseFixConfiguration(dragThresholdPoints: 30.0, holdDurationMs: 300.0)
        let origin = PointerPoint(x: 400, y: 400)

        let down = machine.process(
            event: .buttonDown(button: .middle, location: origin, timestamp: 1.0),
            configuration: config,
            frontmostBundleIdentifier: nil
        )
        let holdTimer = try XCTUnwrap(down.scheduleHoldTimer)

        // Dragging 12pt (> 6pt jitter threshold, < 30pt drag gesture threshold) cancels hold timer.
        let drag = machine.process(
            event: .buttonDragged(button: .middle, location: PointerPoint(x: 412, y: 400), timestamp: 1.05),
            configuration: config,
            frontmostBundleIdentifier: nil
        )
        XCTAssertTrue(drag.consumeOriginalEvent)
        XCTAssertTrue(drag.cancelHoldTimer)
        XCTAssertNil(drag.performAction)

        // Even if the stale hold timer callback fires afterward, it must NOT perform the hold action.
        let lateHold = machine.process(
            event: .holdTimerFired(button: .middle, token: holdTimer.token),
            configuration: config,
            frontmostBundleIdentifier: nil
        )
        XCTAssertNil(lateHold.performAction)
        XCTAssertEqual(lateHold, .passThrough)
    }

    func testMovingPointerAwayAfterMiddleClickCommitsSingleClickImmediately() throws {
        var machine = MouseButtonGestureStateMachine()
        let config = MouseFixConfiguration(doubleClickWindowMs: 280)
        let linkPoint = PointerPoint(x: 400, y: 300)

        _ = machine.process(
            event: .buttonDown(button: .middle, location: linkPoint, timestamp: 1.0),
            configuration: config,
            frontmostBundleIdentifier: "com.apple.Safari"
        )
        let up = machine.process(
            event: .buttonUp(button: .middle, location: linkPoint, timestamp: 1.05),
            configuration: config,
            frontmostBundleIdentifier: "com.apple.Safari"
        )
        let dblTimer = try XCTUnwrap(up.scheduleDoubleClickTimer)
        XCTAssertTrue(machine.isAwaitingSecondClick)

        // Small pointer jitter within double-click tolerance stays in `.awaitingSecondClick`.
        let smallMove = machine.process(
            event: .pointerMoved(location: PointerPoint(x: 404, y: 302)),
            configuration: config,
            frontmostBundleIdentifier: "com.apple.Safari"
        )
        XCTAssertEqual(smallMove, .passThrough)
        XCTAssertTrue(machine.isAwaitingSecondClick)

        // Moving past the double-click cancel distance commits the click at the original link point immediately.
        let moveAway = machine.process(
            event: .pointerMoved(location: PointerPoint(x: 412, y: 300)),
            configuration: config,
            frontmostBundleIdentifier: "com.apple.Safari"
        )
        XCTAssertTrue(moveAway.cancelDoubleClickTimer)
        XCTAssertEqual(moveAway.replayButtonClick?.button, .middle)
        XCTAssertEqual(moveAway.replayButtonClick?.location, linkPoint)
        XCTAssertEqual(machine.phase, .idle)
        XCTAssertFalse(machine.isAwaitingSecondClick)

        // Stale double-click timer must be a no-op.
        let staleTimer = machine.process(
            event: .doubleClickTimerFired(button: .middle, token: dblTimer.token),
            configuration: config,
            frontmostBundleIdentifier: "com.apple.Safari"
        )
        XCTAssertEqual(staleTimer, .passThrough)
    }

    func testRapidMiddleClicksOnDifferentLinksDoNotTriggerDoubleClick() {
        var machine = MouseButtonGestureStateMachine()
        let config = MouseFixConfiguration(doubleClickWindowMs: 280)
        let firstLink = PointerPoint(x: 400, y: 300)
        let secondLink = PointerPoint(x: 400, y: 360)

        _ = machine.process(
            event: .buttonDown(button: .middle, location: firstLink, timestamp: 1.0),
            configuration: config,
            frontmostBundleIdentifier: "com.apple.Safari"
        )
        _ = machine.process(
            event: .buttonUp(button: .middle, location: firstLink, timestamp: 1.04),
            configuration: config,
            frontmostBundleIdentifier: "com.apple.Safari"
        )
        XCTAssertTrue(machine.isAwaitingSecondClick)

        // Rapid second middle-click on a different link flushes the first click instead of firing Smart Zoom.
        let secondDown = machine.process(
            event: .buttonDown(button: .middle, location: secondLink, timestamp: 1.15),
            configuration: config,
            frontmostBundleIdentifier: "com.apple.Safari"
        )
        XCTAssertTrue(secondDown.consumeOriginalEvent)
        XCTAssertTrue(secondDown.cancelDoubleClickTimer)
        XCTAssertEqual(secondDown.replayButtonClick?.button, .middle)
        XCTAssertEqual(secondDown.replayButtonClick?.location, firstLink)

        let secondUp = machine.process(
            event: .buttonUp(button: .middle, location: secondLink, timestamp: 1.19),
            configuration: config,
            frontmostBundleIdentifier: "com.apple.Safari"
        )
        XCTAssertNil(secondUp.performAction)
        XCTAssertNotNil(secondUp.scheduleDoubleClickTimer)
    }
}

final class MouseFixGestureRegressionTests: XCTestCase {
    func testPendingBoundClickRunsWhenAnotherButtonIsPressed() {
        let config = MouseFixConfiguration(buttonBindings: [
            MouseButtonBinding(button: .middle, trigger: .click, action: .missionControl),
            MouseButtonBinding(button: .middle, trigger: .doubleClick, action: .smartZoom),
            MouseButtonBinding(button: .button4, trigger: .click, action: .navigateBack)
        ])
        var machine = MouseButtonGestureStateMachine()
        let point = PointerPoint(x: 100, y: 100)
        func process(_ event: MouseButtonInputEvent) -> MouseButtonDecision {
            machine.process(event: event, configuration: config, frontmostBundleIdentifier: nil)
        }

        _ = process(.buttonDown(button: .middle, location: point, timestamp: 1.0))
        _ = process(.buttonUp(button: .middle, location: point, timestamp: 1.05))
        let decision = process(.buttonDown(button: .button4, location: point, timestamp: 1.1))

        XCTAssertEqual(decision.precedingAction?.action, .missionControl)
        XCTAssertEqual(decision.performAction, .navigateBack)
    }

    func testDragScrollDoesNotCoastAfterPointerStopped() {
        let config = MouseFixConfiguration(smoothnessPreset: .regular, dragToScrollButton: .button6)
        var machine = MouseButtonGestureStateMachine()
        func process(_ event: MouseButtonInputEvent) -> MouseButtonDecision {
            machine.process(event: event, configuration: config, frontmostBundleIdentifier: nil)
        }

        _ = process(.buttonDown(button: .button6, location: PointerPoint(x: 0, y: 0), timestamp: 1.0))
        _ = process(.buttonDragged(button: .button6, location: PointerPoint(x: 0, y: 40), timestamp: 1.02))
        let up = process(.buttonUp(button: .button6, location: PointerPoint(x: 0, y: 40), timestamp: 1.5))
        XCTAssertTrue(up.dragScrollWasStationary)

        var engine = SmoothScrollEngine()
        _ = engine.ingestDragScroll(deltaX: 0, deltaY: 40, dt: 1.0 / 60.0, configuration: config)
        engine.endDragScroll(configuration: config, pointerWasStationary: up.dragScrollWasStationary)
        XCTAssertEqual(engine.remainingY, 0)
    }

    func testFirstUnusedBindingSlotIsNotShadowedByDefaults() throws {
        let config = MouseFixConfiguration()
        let slot = try XCTUnwrap(config.firstUnusedBindingSlot())

        XCTAssertNil(config.binding(for: slot.button, trigger: slot.trigger))
        XCTAssertNotEqual(slot.button, .middle)
    }
}

final class PointerSnapshotStoreTests: XCTestCase {
    func testPendingSnapshotIsReusedUntilCleared() throws {
        let suiteName = "com.orvoss.dieuthyno.test.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // The linear preference did not exist before Mouse Fix wrote it.
        let original = PointerSettingsSnapshot(
            mouseAcceleration: 0.875,
            linearPreferenceExisted: false,
            linearPreferenceValue: false
        )
        let applied = PointerSettingsSnapshot(
            mouseAcceleration: 2.0,
            linearPreferenceExisted: true,
            linearPreferenceValue: true
        )

        let firstRun = PointerSnapshotStore(defaults: defaults)
        XCTAssertNil(firstRun.pending)
        XCTAssertEqual(firstRun.pendingOrCapture { original }, original)

        // Next launch after a crash: the system now holds Mouse Fix's values.
        let secondRun = PointerSnapshotStore(defaults: defaults)
        XCTAssertEqual(secondRun.pendingOrCapture { applied }, original)

        secondRun.clear()
        XCTAssertNil(secondRun.pending)
        XCTAssertEqual(secondRun.pendingOrCapture { applied }, applied)
    }
}
