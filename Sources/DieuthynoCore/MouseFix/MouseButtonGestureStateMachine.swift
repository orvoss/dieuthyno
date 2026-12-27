import Foundation

/// Input events fed into `MouseButtonGestureStateMachine`.
public enum MouseButtonInputEvent: Equatable, Sendable {
    case buttonDown(button: MouseButton, location: PointerPoint, timestamp: TimeInterval)
    case buttonDragged(button: MouseButton, location: PointerPoint, timestamp: TimeInterval)
    case buttonUp(button: MouseButton, location: PointerPoint, timestamp: TimeInterval)
    case pointerMoved(location: PointerPoint)
    case holdTimerFired(button: MouseButton, token: UInt64)
    case doubleClickTimerFired(button: MouseButton, token: UInt64)
    case reset
}

/// Deterministic decision returned by `MouseButtonGestureStateMachine`.
public struct MouseButtonDecision: Equatable, Sendable {
    public let consumeOriginalEvent: Bool
    public let performAction: MouseAction?
    public let replayButtonClick: (button: MouseButton, location: PointerPoint)?
    public let scheduleHoldTimer: (button: MouseButton, token: UInt64, delayMs: Double)?
    public let cancelHoldTimer: Bool
    public let scheduleDoubleClickTimer: (button: MouseButton, token: UInt64, delayMs: Double)?
    public let cancelDoubleClickTimer: Bool
    public let dragScrollDelta: (deltaX: Double, deltaY: Double, dt: TimeInterval)?
    public let endDragScroll: Bool
    /// The pointer had stopped before a drag-scroll ended, so nothing should coast.
    public let dragScrollWasStationary: Bool
    /// A pending single click's bound action, to run before `performAction`.
    public let precedingAction: (action: MouseAction, location: PointerPoint)?

    public init(
        consumeOriginalEvent: Bool = false,
        performAction: MouseAction? = nil,
        replayButtonClick: (button: MouseButton, location: PointerPoint)? = nil,
        scheduleHoldTimer: (button: MouseButton, token: UInt64, delayMs: Double)? = nil,
        cancelHoldTimer: Bool = false,
        scheduleDoubleClickTimer: (button: MouseButton, token: UInt64, delayMs: Double)? = nil,
        cancelDoubleClickTimer: Bool = false,
        dragScrollDelta: (deltaX: Double, deltaY: Double, dt: TimeInterval)? = nil,
        endDragScroll: Bool = false,
        dragScrollWasStationary: Bool = false,
        precedingAction: (action: MouseAction, location: PointerPoint)? = nil
    ) {
        self.consumeOriginalEvent = consumeOriginalEvent
        self.performAction = performAction
        self.replayButtonClick = replayButtonClick
        self.scheduleHoldTimer = scheduleHoldTimer
        self.cancelHoldTimer = cancelHoldTimer
        self.scheduleDoubleClickTimer = scheduleDoubleClickTimer
        self.cancelDoubleClickTimer = cancelDoubleClickTimer
        self.dragScrollDelta = dragScrollDelta
        self.endDragScroll = endDragScroll
        self.dragScrollWasStationary = dragScrollWasStationary
        self.precedingAction = precedingAction
    }

    public static let passThrough = MouseButtonDecision(consumeOriginalEvent: false)
    public static let consume = MouseButtonDecision(consumeOriginalEvent: true)

    public static func == (lhs: MouseButtonDecision, rhs: MouseButtonDecision) -> Bool {
        lhs.consumeOriginalEvent == rhs.consumeOriginalEvent
            && lhs.performAction == rhs.performAction
            && lhs.replayButtonClick?.button == rhs.replayButtonClick?.button
            && lhs.replayButtonClick?.location == rhs.replayButtonClick?.location
            && lhs.scheduleHoldTimer?.button == rhs.scheduleHoldTimer?.button
            && lhs.scheduleHoldTimer?.token == rhs.scheduleHoldTimer?.token
            && lhs.scheduleHoldTimer?.delayMs == rhs.scheduleHoldTimer?.delayMs
            && lhs.cancelHoldTimer == rhs.cancelHoldTimer
            && lhs.scheduleDoubleClickTimer?.button == rhs.scheduleDoubleClickTimer?.button
            && lhs.scheduleDoubleClickTimer?.token == rhs.scheduleDoubleClickTimer?.token
            && lhs.scheduleDoubleClickTimer?.delayMs == rhs.scheduleDoubleClickTimer?.delayMs
            && lhs.cancelDoubleClickTimer == rhs.cancelDoubleClickTimer
            && lhs.dragScrollDelta?.deltaX == rhs.dragScrollDelta?.deltaX
            && lhs.dragScrollDelta?.deltaY == rhs.dragScrollDelta?.deltaY
            && lhs.dragScrollDelta?.dt == rhs.dragScrollDelta?.dt
            && lhs.endDragScroll == rhs.endDragScroll
            && lhs.dragScrollWasStationary == rhs.dragScrollWasStationary
            && lhs.precedingAction?.action == rhs.precedingAction?.action
            && lhs.precedingAction?.location == rhs.precedingAction?.location
    }
}

/// Pure, deterministic state machine handling mouse button remapping, double clicks,
/// click-and-hold, directional click-and-drag gestures, and click-and-drag scrolling.
///
/// Key UX guarantees:
/// - Unbound buttons pass through with zero latency.
/// - Buttons that only have a single-click binding fire immediately on press (no click delay).
/// - Buttons with drag/hold/double-click bindings preserve normal single clicks automatically
///   (either running a single-click binding or replaying the native button click if unbound).
public struct MouseButtonGestureStateMachine: Sendable {
    public enum Phase: Equatable, Sendable {
        case idle
        case immediateTriggered(button: MouseButton)
        case pressed(
            button: MouseButton,
            origin: PointerPoint,
            lastLocation: PointerPoint,
            downTimestamp: TimeInterval,
            lastMoveTimestamp: TimeInterval,
            holdToken: UInt64?,
            isSecondClickCandidate: Bool
        )
        case awaitingSecondClick(
            button: MouseButton,
            location: PointerPoint,
            releaseTimestamp: TimeInterval,
            doubleClickToken: UInt64
        )
        case dragTriggered(button: MouseButton)
        case holdTriggered(button: MouseButton)
        case dragScrolling(
            button: MouseButton,
            lastLocation: PointerPoint,
            lastTimestamp: TimeInterval
        )
    }

    private static let dragToScrollActivationDistance: Double = 4.0
    /// Movement distance (points) beyond which a pending click-and-hold timer is cancelled so
    /// intentional drags never accidentally fire a hold action mid-motion.
    public static let holdCancelJitterDistance: Double = 6.0
    /// Movement distance (points) beyond which a pending double-click window is cancelled and
    /// committed immediately as a single click so moving away from a link never waits or jumps back.
    public static let doubleClickCancelDistance: Double = 8.0

    /// A drag-scroll released this long after its last movement does not coast.
    private static let dragScrollCoastTimeout: TimeInterval = 0.1

    public private(set) var phase: Phase = .idle
    private var nextToken: UInt64 = 1

    /// True while a mouse button press/gesture is actively held down in-flight.
    public var hasActivePress: Bool {
        switch phase {
        case .pressed, .dragScrolling, .dragTriggered, .holdTriggered, .immediateTriggered:
            return true
        case .idle, .awaitingSecondClick:
            return false
        }
    }

    /// True only while an active button press needs `.otherMouseDragged` events.
    /// Allows `MouseFixEventTap` to keep the drag tap completely disabled at idle.
    public var needsActiveDragMonitoring: Bool {
        switch phase {
        case .pressed, .dragScrolling, .dragTriggered, .holdTriggered:
            return true
        case .idle, .immediateTriggered, .awaitingSecondClick:
            return false
        }
    }

    /// True while waiting for a possible second click after a button release.
    /// Allows `MouseFixEventTap` to monitor pointer movement only during the brief double-click window.
    public var isAwaitingSecondClick: Bool {
        if case .awaitingSecondClick = phase {
            return true
        }
        return false
    }

    public init() {}

    public mutating func reset() {
        phase = .idle
    }

    public mutating func process(
        event: MouseButtonInputEvent,
        configuration: MouseFixConfiguration,
        frontmostBundleIdentifier: String?
    ) -> MouseButtonDecision {
        switch event {
        case .reset:
            phase = .idle
            return MouseButtonDecision(
                consumeOriginalEvent: false,
                cancelHoldTimer: true,
                cancelDoubleClickTimer: true
            )

        case .buttonDown(let button, let location, let timestamp):
            // Never clobber an in-flight button press/gesture when a second extra button is pressed
            // simultaneously — pass it through so timers, drag-scroll, and buttonUp pairs stay balanced.
            if hasActivePress {
                return .passThrough
            }

            guard configuration.isEnabled,
                  configuration.buttonRemappingEnabled,
                  !configuration.isBundleExcluded(frontmostBundleIdentifier),
                  configuration.hasAnyBinding(for: button)
            else {
                return .passThrough
            }

            let hasDrag = configuration.hasDragBinding(for: button)
            let hasHold = configuration.hasHoldBinding(for: button)
            let hasDoubleClick = configuration.hasDoubleClickBinding(for: button)
            let isDragToScroll = configuration.dragToScrollButton == button

            // Check if this is a rapid second press of a button awaiting double-click.
            var isSecondClickCandidate = false
            var cancelDblTimer = false
            var flushedReplayClick: (button: MouseButton, location: PointerPoint)?
            var flushedAction: (action: MouseAction, location: PointerPoint)?
            if case .awaitingSecondClick(let pendingButton, let pendingLocation, let releaseTime, _) = phase {
                cancelDblTimer = true
                let distance = hypot(location.x - pendingLocation.x, location.y - pendingLocation.y)
                if pendingButton == button
                    && (timestamp - releaseTime) * 1000.0 <= configuration.doubleClickWindowMs
                    && distance <= Self.doubleClickCancelDistance {
                    isSecondClickCandidate = true
                } else {
                    phase = .idle
                    if let pendingBinding = configuration.binding(for: pendingButton, trigger: .click) {
                        flushedAction = (action: pendingBinding.action, location: pendingLocation)
                    } else {
                        flushedReplayClick = (button: pendingButton, location: pendingLocation)
                    }
                }
            }

            // Fast path: button has ONLY a single-click binding -> fire instantly on mouseDown!
            if !hasDrag && !hasHold && !hasDoubleClick && !isDragToScroll {
                if let clickBinding = configuration.binding(for: button, trigger: .click) {
                    phase = .immediateTriggered(button: button)
                    return MouseButtonDecision(
                        consumeOriginalEvent: true,
                        performAction: clickBinding.action,
                        replayButtonClick: flushedReplayClick,
                        cancelDoubleClickTimer: cancelDblTimer,
                        precedingAction: flushedAction
                    )
                }
                return .passThrough
            }

            // If this is clearly the second click and no drag/hold exists, fire double-click right away on press.
            if isSecondClickCandidate && !hasDrag && !hasHold && !isDragToScroll,
               let doubleBinding = configuration.binding(for: button, trigger: .doubleClick) {
                phase = .immediateTriggered(button: button)
                return MouseButtonDecision(
                    consumeOriginalEvent: true,
                    performAction: doubleBinding.action,
                    cancelDoubleClickTimer: true
                )
            }

            var holdToken: UInt64?
            var scheduleHold: (button: MouseButton, token: UInt64, delayMs: Double)?
            if hasHold {
                let token = allocateToken()
                holdToken = token
                scheduleHold = (button: button, token: token, delayMs: configuration.holdDurationMs)
            }

            phase = .pressed(
                button: button,
                origin: location,
                lastLocation: location,
                downTimestamp: timestamp,
                lastMoveTimestamp: timestamp,
                holdToken: holdToken,
                isSecondClickCandidate: isSecondClickCandidate
            )

            return MouseButtonDecision(
                consumeOriginalEvent: true,
                replayButtonClick: flushedReplayClick,
                scheduleHoldTimer: scheduleHold,
                cancelDoubleClickTimer: cancelDblTimer,
                precedingAction: flushedAction
            )

        case .buttonDragged(let button, let location, let timestamp):
            switch phase {
            case .pressed(let activeButton, let origin, let lastLocation, let downTimestamp, let lastMoveTimestamp, let existingHoldToken, let isSecondClickCandidate):
                guard activeButton == button else {
                    return .passThrough
                }

                let dxFromOrigin = location.x - origin.x
                let dyFromOrigin = location.y - origin.y
                let distance = hypot(dxFromOrigin, dyFromOrigin)

                // Drag-to-scroll mode activates quickly once cursor moves past tiny jitter.
                if configuration.dragToScrollButton == button {
                    if distance >= Self.dragToScrollActivationDistance {
                        let stepDx = location.x - lastLocation.x
                        let stepDy = location.y - lastLocation.y
                        let dt = max(timestamp - lastMoveTimestamp, 1.0 / 240.0)
                        phase = .dragScrolling(button: button, lastLocation: location, lastTimestamp: timestamp)
                        return MouseButtonDecision(
                            consumeOriginalEvent: true,
                            cancelHoldTimer: true,
                            dragScrollDelta: (deltaX: stepDx, deltaY: stepDy, dt: dt)
                        )
                    }
                    phase = .pressed(
                        button: activeButton,
                        origin: origin,
                        lastLocation: location,
                        downTimestamp: downTimestamp,
                        lastMoveTimestamp: timestamp,
                        holdToken: existingHoldToken,
                        isSecondClickCandidate: isSecondClickCandidate
                    )
                    return .consume
                }

                // Directional Click & Drag gesture check.
                if distance >= configuration.dragThresholdPoints {
                    let direction = Self.cardinalDirection(dx: dxFromOrigin, dy: dyFromOrigin)
                    if let dragBinding = configuration.binding(for: button, trigger: direction.trigger) {
                        phase = .dragTriggered(button: button)
                        return MouseButtonDecision(
                            consumeOriginalEvent: true,
                            performAction: dragBinding.action,
                            cancelHoldTimer: true
                        )
                    }
                }

                // Once drag movement exceeds tiny hand jitter, cancel any pending hold timer so
                // dragging does not unexpectedly trigger a Click & Hold action mid-drag.
                let shouldCancelHold = existingHoldToken != nil && distance > Self.holdCancelJitterDistance
                let updatedHoldToken: UInt64? = shouldCancelHold ? nil : existingHoldToken

                // Update last location while staying in `.pressed`.
                phase = .pressed(
                    button: activeButton,
                    origin: origin,
                    lastLocation: location,
                    downTimestamp: downTimestamp,
                    lastMoveTimestamp: timestamp,
                    holdToken: updatedHoldToken,
                    isSecondClickCandidate: isSecondClickCandidate
                )
                return MouseButtonDecision(
                    consumeOriginalEvent: true,
                    cancelHoldTimer: shouldCancelHold
                )

            case .dragScrolling(let activeButton, let lastLocation, let lastTimestamp):
                guard activeButton == button else {
                    return .passThrough
                }
                let stepDx = location.x - lastLocation.x
                let stepDy = location.y - lastLocation.y
                let dt = max(timestamp - lastTimestamp, 1.0 / 240.0)
                phase = .dragScrolling(button: button, lastLocation: location, lastTimestamp: timestamp)
                return MouseButtonDecision(
                    consumeOriginalEvent: true,
                    dragScrollDelta: (deltaX: stepDx, deltaY: stepDy, dt: dt)
                )

            case .dragTriggered(let activeButton), .holdTriggered(let activeButton):
                return activeButton == button ? .consume : .passThrough

            case .idle, .immediateTriggered, .awaitingSecondClick:
                return .passThrough
            }

        case .holdTimerFired(let button, let token):
            guard case .pressed(let activeButton, _, _, _, _, let activeToken, _) = phase,
                  activeButton == button,
                  activeToken == token
            else {
                return .passThrough
            }

            guard let holdBinding = configuration.binding(for: button, trigger: .hold) else {
                return .passThrough
            }

            phase = .holdTriggered(button: button)
            return MouseButtonDecision(
                consumeOriginalEvent: false,
                performAction: holdBinding.action
            )

        case .buttonUp(let button, let location, let timestamp):
            switch phase {
            case .immediateTriggered(let activeButton):
                guard activeButton == button else { return .passThrough }
                phase = .idle
                return .consume

            case .dragTriggered(let activeButton), .holdTriggered(let activeButton):
                guard activeButton == button else { return .passThrough }
                phase = .idle
                return MouseButtonDecision(consumeOriginalEvent: true, cancelHoldTimer: true)

            case .dragScrolling(let activeButton, _, let lastTimestamp):
                guard activeButton == button else { return .passThrough }
                phase = .idle
                return MouseButtonDecision(
                    consumeOriginalEvent: true,
                    cancelHoldTimer: true,
                    endDragScroll: true,
                    dragScrollWasStationary: timestamp - lastTimestamp > Self.dragScrollCoastTimeout
                )

            case .pressed(let activeButton, _, _, _, _, _, let isSecondClickCandidate):
                guard activeButton == button else { return .passThrough }

                // Complete a double-click if this release finishes the second press.
                if isSecondClickCandidate,
                   let doubleBinding = configuration.binding(for: button, trigger: .doubleClick) {
                    phase = .idle
                    return MouseButtonDecision(
                        consumeOriginalEvent: true,
                        performAction: doubleBinding.action,
                        cancelHoldTimer: true,
                        cancelDoubleClickTimer: true
                    )
                }

                // If a double-click binding exists, briefly wait before committing single-click.
                if configuration.hasDoubleClickBinding(for: button) {
                    let token = allocateToken()
                    phase = .awaitingSecondClick(
                        button: button,
                        location: location,
                        releaseTimestamp: timestamp,
                        doubleClickToken: token
                    )
                    return MouseButtonDecision(
                        consumeOriginalEvent: true,
                        cancelHoldTimer: true,
                        scheduleDoubleClickTimer: (
                            button: button,
                            token: token,
                            delayMs: configuration.doubleClickWindowMs
                        )
                    )
                }

                // No double-click binding: commit single click immediately on release.
                phase = .idle
                if let clickBinding = configuration.binding(for: button, trigger: .click) {
                    return MouseButtonDecision(
                        consumeOriginalEvent: true,
                        performAction: clickBinding.action,
                        cancelHoldTimer: true
                    )
                } else {
                    return MouseButtonDecision(
                        consumeOriginalEvent: true,
                        replayButtonClick: (button: button, location: location),
                        cancelHoldTimer: true
                    )
                }

            case .idle, .awaitingSecondClick:
                return .passThrough
            }

        case .pointerMoved(let location):
            guard case .awaitingSecondClick(let activeButton, let clickLocation, _, _) = phase else {
                return .passThrough
            }

            let distance = hypot(location.x - clickLocation.x, location.y - clickLocation.y)
            guard distance > Self.doubleClickCancelDistance else {
                return .passThrough
            }

            phase = .idle
            if let clickBinding = configuration.binding(for: activeButton, trigger: .click) {
                return MouseButtonDecision(
                    consumeOriginalEvent: false,
                    performAction: clickBinding.action,
                    cancelDoubleClickTimer: true
                )
            } else {
                return MouseButtonDecision(
                    consumeOriginalEvent: false,
                    replayButtonClick: (button: activeButton, location: clickLocation),
                    cancelDoubleClickTimer: true
                )
            }

        case .doubleClickTimerFired(let button, let token):
            guard case .awaitingSecondClick(let activeButton, let location, _, let activeToken) = phase,
                  activeButton == button,
                  activeToken == token
            else {
                return .passThrough
            }

            phase = .idle
            if let clickBinding = configuration.binding(for: button, trigger: .click) {
                return MouseButtonDecision(
                    consumeOriginalEvent: false,
                    performAction: clickBinding.action
                )
            } else {
                return MouseButtonDecision(
                    consumeOriginalEvent: false,
                    replayButtonClick: (button: button, location: location)
                )
            }
        }
    }

    /// Resolves screen-coordinate drag vector into a cardinal direction.
    /// Note: macOS Quartz global coordinates have `y` increasing downward (`dy < 0` is Up).
    public static func cardinalDirection(dx: Double, dy: Double) -> MouseDragDirection {
        if abs(dx) >= abs(dy) {
            return dx < 0 ? .left : .right
        } else {
            return dy < 0 ? .up : .down
        }
    }

    private mutating func allocateToken() -> UInt64 {
        let token = nextToken
        nextToken &+= 1
        if nextToken == 0 {
            nextToken = 1
        }
        return token
    }
}
