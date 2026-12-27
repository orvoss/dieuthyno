import Foundation

/// Input scroll event passed into `SmoothScrollEngine`.
public struct ScrollWheelInput: Equatable, Sendable {
    /// Raw vertical line/notch delta (positive = up in macOS Quartz coordinates).
    public let deltaY: Double
    /// Raw horizontal line/notch delta (positive = left in macOS Quartz coordinates).
    public let deltaX: Double
    /// True for trackpads, Magic Mouse, and continuous precision wheels (`scrollWheelEventIsContinuous != 0`).
    public let isContinuous: Bool
    /// Non-zero when macOS reports a trackpad gesture scroll phase.
    public let scrollPhase: Int64
    /// Non-zero when macOS reports a trackpad momentum phase.
    public let momentumPhase: Int64
    public let modifiers: MouseModifierFlags
    public let timestamp: TimeInterval

    public init(
        deltaY: Double,
        deltaX: Double = 0,
        isContinuous: Bool = false,
        scrollPhase: Int64 = 0,
        momentumPhase: Int64 = 0,
        modifiers: MouseModifierFlags = [],
        timestamp: TimeInterval
    ) {
        self.deltaY = deltaY
        self.deltaX = deltaX
        self.isContinuous = isContinuous
        self.scrollPhase = scrollPhase
        self.momentumPhase = momentumPhase
        self.modifiers = modifiers
        self.timestamp = timestamp
    }

    /// True if this scroll event originated from a trackpad or continuous-touch surface.
    public var isTrackpadLike: Bool {
        isContinuous || scrollPhase != 0 || momentumPhase != 0
    }
}

/// Action returned immediately by `SmoothScrollEngine.ingest(_:configuration:frontmostBundleIdentifier:)`.
public enum ScrollIngestDecision: Equatable, Sendable {
    /// Do not touch the incoming event; let macOS deliver it untouched.
    case passThrough
    /// Swallow the raw discrete event and emit an immediate transformed event (when smoothing is `.off`).
    case emitImmediate(deltaY: Int32, deltaX: Int32, stripModifiers: MouseModifierFlags)
    /// Swallow the raw discrete event and run the display-synced smooth animation loop.
    case animateSmoothly
    /// Swallow the raw discrete event and emit a zoom step (`steps > 0` zooms in, `< 0` zooms out).
    case emitZoom(steps: Int)
}

/// Phase emitted on synthetic smooth-scroll pixel events so macOS rubber-banding and momentum feel native.
public enum SyntheticScrollPhase: Equatable, Sendable {
    case none
    case began
    case changed
    case ended
}

/// Output frame produced by `SmoothScrollEngine.advance(dt:configuration:)`.
public struct SmoothScrollFrame: Equatable, Sendable {
    public let pixelDeltaY: Int32
    public let pixelDeltaX: Int32
    public let phase: SyntheticScrollPhase
    public let stripModifiers: MouseModifierFlags

    public var stripShiftModifier: Bool {
        stripModifiers.contains(.shift)
    }

    public init(
        pixelDeltaY: Int32,
        pixelDeltaX: Int32,
        phase: SyntheticScrollPhase,
        stripModifiers: MouseModifierFlags = []
    ) {
        self.pixelDeltaY = pixelDeltaY
        self.pixelDeltaX = pixelDeltaX
        self.phase = phase
        self.stripModifiers = stripModifiers
    }
}

/// Pure, deterministic smooth-scrolling, momentum, reverse-direction, and drag-to-scroll engine.
///
/// Designed for zero idle CPU: `isAnimating` becomes `false` as soon as remaining motion settles
/// below sub-pixel threshold, allowing the host timer/display-link to stop completely.
public struct SmoothScrollEngine: Sendable {
    private static let basePixelsPerLine: Double = 38.0
    private static let settleThresholdPixels: Double = 0.35
    private static let rapidTickWindowSeconds: TimeInterval = 0.14
    private static let precisionScale: Double = 0.28
    private static let fastScale: Double = 2.8

    public private(set) var remainingY: Double = 0
    public private(set) var remainingX: Double = 0
    private var subpixelY: Double = 0
    private var subpixelX: Double = 0
    private var lastTickTimestamp: TimeInterval?
    private var lastDirectionY: Double = 0
    private var lastDirectionX: Double = 0
    private var consecutiveRapidTicks: Int = 0
    private var hasEmittedBeganPhase: Bool = false
    private var activeStripModifiers: MouseModifierFlags = []

    // Drag-to-scroll velocity tracking for coasting momentum on release
    private var dragVelocityX: Double = 0
    private var dragVelocityY: Double = 0
    private var isDragCoasting: Bool = false

    public var isAnimating: Bool {
        abs(remainingY) >= Self.settleThresholdPixels
            || abs(remainingX) >= Self.settleThresholdPixels
            || hasEmittedBeganPhase
            || isDragCoasting
    }

    public init() {}

    public mutating func reset() {
        remainingY = 0
        remainingX = 0
        subpixelY = 0
        subpixelX = 0
        lastTickTimestamp = nil
        lastDirectionY = 0
        lastDirectionX = 0
        consecutiveRapidTicks = 0
        hasEmittedBeganPhase = false
        activeStripModifiers = []
        dragVelocityX = 0
        dragVelocityY = 0
        isDragCoasting = false
    }

    /// Processes an incoming scroll wheel event and returns how the event tap should handle it.
    public mutating func ingest(
        _ input: ScrollWheelInput,
        configuration: MouseFixConfiguration,
        frontmostBundleIdentifier: String?
    ) -> ScrollIngestDecision {
        guard configuration.isEnabled,
              !configuration.isBundleExcluded(frontmostBundleIdentifier)
        else {
            return .passThrough
        }

        if configuration.onlyAffectDiscreteMice && input.isTrackpadLike {
            return .passThrough
        }

        if input.deltaY == 0 && input.deltaX == 0 {
            return .passThrough
        }

        let (modifierAction, triggerModifiers) = configuration.resolvedScrollModifier(for: input.modifiers)

        // Zoom modifier takes precedence over scrolling.
        if modifierAction == .zoom {
            let primaryDelta = input.deltaY != 0 ? input.deltaY : input.deltaX
            let directed = configuration.reverseScrollDirection ? -primaryDelta : primaryDelta
            let steps = directed > 0 ? 1 : -1
            return .emitZoom(steps: steps)
        }

        var transformedY = input.deltaY
        var transformedX = input.deltaX

        // Apply vertical direction reversal first so converting vertical wheel motion to
        // horizontal (e.g. Shift+Scroll) respects both vertical and horizontal reversal toggles
        // independently without swallowing `reverseHorizontalScroll`.
        if configuration.reverseScrollDirection {
            transformedY = -transformedY
        }

        if modifierAction == .horizontalScroll && transformedY != 0 && transformedX == 0 {
            transformedX = transformedY
            transformedY = 0
        }

        if configuration.reverseHorizontalScroll {
            transformedX = -transformedX
        }

        let stripModifiers: MouseModifierFlags = modifierAction != .none ? triggerModifiers : []

        var scale = configuration.scrollSpeedMultiplier
        switch modifierAction {
        case .precisionScroll:
            scale *= Self.precisionScale
        case .fastScroll:
            scale *= Self.fastScale
        case .none, .horizontalScroll, .zoom:
            break
        }

        // If smoothness is off, apply reverse/speed/modifier immediately without starting the timer.
        if configuration.smoothnessPreset == .off {
            let outY = Int32((transformedY * scale).rounded(.towardZero))
            let outX = Int32((transformedX * scale).rounded(.towardZero))
            let clampedY: Int32 = (transformedY != 0 && outY == 0) ? (transformedY > 0 ? 1 : -1) : outY
            let clampedX: Int32 = (transformedX != 0 && outX == 0) ? (transformedX > 0 ? 1 : -1) : outX
            return .emitImmediate(deltaY: clampedY, deltaX: clampedX, stripModifiers: stripModifiers)
        }

        // Direction reversal immediately cancels opposing residual momentum so scrolling feels crisp.
        if transformedY != 0 && remainingY != 0 && (transformedY > 0) != (remainingY > 0) {
            remainingY = 0
            subpixelY = 0
            consecutiveRapidTicks = 0
        }
        if transformedX != 0 && remainingX != 0 && (transformedX > 0) != (remainingX > 0) {
            remainingX = 0
            subpixelX = 0
            consecutiveRapidTicks = 0
        }

        // Rapid-tick acceleration: fast flicks build smooth extra distance; single clicks stay precise.
        let accelMultiplier = computeAccelerationMultiplier(
            directionY: transformedY,
            directionX: transformedX,
            timestamp: input.timestamp,
            maxAcceleration: configuration.scrollAcceleration
        )

        let pixelsPerUnit = Self.basePixelsPerLine * scale * accelMultiplier
        remainingY += transformedY * pixelsPerUnit
        remainingX += transformedX * pixelsPerUnit
        activeStripModifiers = stripModifiers
        isDragCoasting = false

        return .animateSmoothly
    }

    /// Injects a live 1:1 drag-to-scroll pointer movement delta (in screen points) and returns
    /// an immediate pixel scroll frame while updating momentum velocity for release coasting.
    public mutating func ingestDragScroll(
        deltaX: Double,
        deltaY: Double,
        dt: TimeInterval,
        configuration: MouseFixConfiguration
    ) -> SmoothScrollFrame {
        let sign = configuration.dragToScrollInvert ? -1.0 : 1.0
        let scaledX = deltaX * configuration.dragToScrollSpeed * sign
        let scaledY = deltaY * configuration.dragToScrollSpeed * sign

        let clampedDt = max(min(dt, 0.05), 1.0 / 240.0)
        // Exponential moving average of pointer velocity for smooth post-release momentum.
        let instVx = scaledX / clampedDt
        let instVy = scaledY / clampedDt
        dragVelocityX = dragVelocityX * 0.6 + instVx * 0.4
        dragVelocityY = dragVelocityY * 0.6 + instVy * 0.4
        isDragCoasting = false

        subpixelX += scaledX
        subpixelY += scaledY
        let emitX = Int32(subpixelX.rounded(.towardZero))
        let emitY = Int32(subpixelY.rounded(.towardZero))
        subpixelX -= Double(emitX)
        subpixelY -= Double(emitY)

        let phase: SyntheticScrollPhase = hasEmittedBeganPhase ? .changed : .began
        hasEmittedBeganPhase = true

        return SmoothScrollFrame(
            pixelDeltaY: emitY,
            pixelDeltaX: emitX,
            phase: phase
        )
    }

    /// Converts accumulated drag velocity into smooth coasting momentum when the drag button is released.
    public mutating func endDragScroll(
        configuration: MouseFixConfiguration,
        pointerWasStationary: Bool = false
    ) {
        // Velocity is only updated by movement, so it is stale once the pointer has stopped.
        let speed = pointerWasStationary ? 0 : hypot(dragVelocityX, dragVelocityY)
        guard configuration.smoothnessPreset != .off, speed > 90.0 else {
            dragVelocityX = 0
            dragVelocityY = 0
            isDragCoasting = false
            return
        }
        // Convert pixels/sec velocity into coasting distance (~0.18s equivalent throw).
        let throwScale = 0.16
        remainingX += dragVelocityX * throwScale
        remainingY += dragVelocityY * throwScale
        dragVelocityX = 0
        dragVelocityY = 0
        isDragCoasting = true
    }

    /// Advances the smooth-scroll animation by `dt` seconds (typically 1/60s or 1/120s).
    /// Returns `nil` when the animation is completely idle.
    public mutating func advance(
        dt: TimeInterval,
        configuration: MouseFixConfiguration
    ) -> SmoothScrollFrame? {
        guard isAnimating else {
            return nil
        }

        let clampedDt = max(min(dt, 1.0 / 20.0), 1.0 / 240.0)
        let tau = timeConstantSeconds(for: configuration)

        if abs(remainingY) < Self.settleThresholdPixels && abs(remainingX) < Self.settleThresholdPixels {
            let finalY = Int32((remainingY + subpixelY).rounded())
            let finalX = Int32((remainingX + subpixelX).rounded())
            remainingY = 0
            remainingX = 0
            subpixelY = 0
            subpixelX = 0
            isDragCoasting = false
            let stripMods = activeStripModifiers
            activeStripModifiers = []

            if hasEmittedBeganPhase {
                hasEmittedBeganPhase = false
                return SmoothScrollFrame(
                    pixelDeltaY: finalY,
                    pixelDeltaX: finalX,
                    phase: .ended,
                    stripModifiers: stripMods
                )
            }
            return nil
        }

        let alpha = 1.0 - exp(-clampedDt / tau)
        let stepY = remainingY * alpha
        let stepX = remainingX * alpha
        remainingY -= stepY
        remainingX -= stepX

        subpixelY += stepY
        subpixelX += stepX

        let emitY = Int32(subpixelY.rounded(.towardZero))
        let emitX = Int32(subpixelX.rounded(.towardZero))
        subpixelY -= Double(emitY)
        subpixelX -= Double(emitX)

        let phase: SyntheticScrollPhase
        if !hasEmittedBeganPhase {
            hasEmittedBeganPhase = true
            phase = .began
        } else {
            phase = .changed
        }

        return SmoothScrollFrame(
            pixelDeltaY: emitY,
            pixelDeltaX: emitX,
            phase: phase,
            stripModifiers: activeStripModifiers
        )
    }

    // MARK: - Private Helpers

    private func timeConstantSeconds(for configuration: MouseFixConfiguration) -> Double {
        switch configuration.smoothnessPreset {
        case .off:
            return 0.015
        case .regular:
            return 0.055
        case .high:
            return 0.105
        case .custom:
            return max(0.025, (configuration.smoothnessDurationMs / 1000.0) * 0.65)
        }
    }

    private mutating func computeAccelerationMultiplier(
        directionY: Double,
        directionX: Double,
        timestamp: TimeInterval,
        maxAcceleration: Double
    ) -> Double {
        defer {
            lastTickTimestamp = timestamp
            if directionY != 0 { lastDirectionY = directionY > 0 ? 1 : -1 }
            if directionX != 0 { lastDirectionX = directionX > 0 ? 1 : -1 }
        }

        guard maxAcceleration > 1.001, let prevTime = lastTickTimestamp else {
            consecutiveRapidTicks = 0
            return 1.0
        }

        let dt = timestamp - prevTime
        let sameDirY = (directionY == 0) || (lastDirectionY == 0) || ((directionY > 0 ? 1.0 : -1.0) == lastDirectionY)
        let sameDirX = (directionX == 0) || (lastDirectionX == 0) || ((directionX > 0 ? 1.0 : -1.0) == lastDirectionX)

        guard dt > 0, dt < Self.rapidTickWindowSeconds, sameDirY, sameDirX else {
            consecutiveRapidTicks = 0
            return 1.0
        }

        consecutiveRapidTicks = min(consecutiveRapidTicks + 1, 8)
        let speedRatio = max(0.0, min(1.0, (Self.rapidTickWindowSeconds - dt) / Self.rapidTickWindowSeconds))
        let ramp = min(1.0, Double(consecutiveRapidTicks) / 4.0)
        return 1.0 + (maxAcceleration - 1.0) * speedRatio * ramp
    }
}
