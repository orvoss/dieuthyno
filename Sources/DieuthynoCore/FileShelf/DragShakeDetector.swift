import Foundation

/// Pure-Swift gesture detector that recognizes rapid back-and-forth pointer shaking
/// during an active drag session (Dropover-style reveal).
public struct DragShakeDetector: Equatable, Sendable {
    /// Sliding time window in seconds within which reversals must occur.
    public let windowSeconds: TimeInterval

    /// Minimum travel distance in points along an axis required to confirm a stroke or reversal.
    public let minimumSegmentDistance: Double

    /// Number of rapid direction reversals within `windowSeconds` required to trigger.
    public let requiredReversals: Int

    /// Cooldown duration in seconds after a trigger before another shake can fire.
    public let cooldownSeconds: TimeInterval

    /// Maximum elapsed time between consecutive pointer samples before in-flight strokes reset.
    public let maxIdleGapSeconds: TimeInterval

    private struct AxisTracker: Equatable, Sendable {
        static let jitterThreshold: Double = 1.5

        var confirmedDirection: Int = 0 // -1, 0, +1
        var pendingDirection: Int = 0
        var pendingTravel: Double = 0
        var oppositeTravel: Double = 0
        var accumulatedDelta: Double = 0
        var reversalTimestamps: [TimeInterval] = []

        mutating func resetStroke() {
            confirmedDirection = 0
            pendingDirection = 0
            pendingTravel = 0
            oppositeTravel = 0
            accumulatedDelta = 0
        }

        mutating func resetAll() {
            resetStroke()
            reversalTimestamps.removeAll()
        }

        mutating func feed(
            delta: Double,
            timestamp: TimeInterval,
            minimumSegmentDistance: Double,
            windowSeconds: TimeInterval
        ) {
            prune(olderThan: timestamp - windowSeconds)

            accumulatedDelta += delta
            guard abs(accumulatedDelta) >= Self.jitterThreshold else { return }

            let effectiveDelta = accumulatedDelta
            accumulatedDelta = 0
            let direction = effectiveDelta > 0 ? 1 : -1
            let distance = abs(effectiveDelta)

            if confirmedDirection == 0 {
                if pendingDirection == direction {
                    pendingTravel += distance
                } else {
                    pendingDirection = direction
                    pendingTravel = distance
                }
                if pendingTravel >= minimumSegmentDistance {
                    confirmedDirection = direction
                    pendingDirection = 0
                    pendingTravel = 0
                    oppositeTravel = 0
                }
                return
            }

            if direction == confirmedDirection {
                // Continuing in the confirmed direction cancels any minor jitter in the opposite direction.
                oppositeTravel = 0
            } else {
                oppositeTravel += distance
                if oppositeTravel >= minimumSegmentDistance {
                    confirmedDirection = direction
                    oppositeTravel = 0
                    reversalTimestamps.append(timestamp)
                }
            }
        }

        mutating func prune(olderThan cutoff: TimeInterval) {
            reversalTimestamps.removeAll { $0 < cutoff }
        }
    }

    private var lastX: Double?
    private var lastY: Double?
    private var lastTimestamp: TimeInterval?
    private var lastTriggerTimestamp: TimeInterval?
    private var xAxis = AxisTracker()
    private var yAxis = AxisTracker()

    public init(
        windowSeconds: TimeInterval = 0.70,
        minimumSegmentDistance: Double = 28.0,
        requiredReversals: Int = 3,
        cooldownSeconds: TimeInterval = 1.0,
        maxIdleGapSeconds: TimeInterval = 0.35
    ) {
        self.windowSeconds = max(0.1, windowSeconds)
        self.minimumSegmentDistance = max(4.0, minimumSegmentDistance)
        self.requiredReversals = max(2, requiredReversals)
        self.cooldownSeconds = max(0.0, cooldownSeconds)
        self.maxIdleGapSeconds = max(0.05, maxIdleGapSeconds)
    }

    /// Records a pointer position sample during an active drag.
    /// Returns `true` on the sample that completes a qualifying shake gesture.
    @discardableResult
    public mutating func record(x: Double, y: Double, timestamp: TimeInterval) -> Bool {
        guard x.isFinite, y.isFinite, timestamp.isFinite else { return false }

        if let lastTriggerTimestamp, timestamp - lastTriggerTimestamp < cooldownSeconds {
            lastX = x
            lastY = y
            lastTimestamp = timestamp
            return false
        }

        guard let previousX = lastX,
              let previousY = lastY,
              let previousTimestamp = lastTimestamp
        else {
            lastX = x
            lastY = y
            lastTimestamp = timestamp
            return false
        }

        let dt = timestamp - previousTimestamp
        if dt < 0 || dt > maxIdleGapSeconds {
            xAxis.resetStroke()
            yAxis.resetStroke()
            xAxis.prune(olderThan: timestamp - windowSeconds)
            yAxis.prune(olderThan: timestamp - windowSeconds)
            lastX = x
            lastY = y
            lastTimestamp = timestamp
            return false
        }

        let dx = x - previousX
        let dy = y - previousY

        lastX = x
        lastY = y
        lastTimestamp = timestamp

        xAxis.feed(
            delta: dx,
            timestamp: timestamp,
            minimumSegmentDistance: minimumSegmentDistance,
            windowSeconds: windowSeconds
        )
        yAxis.feed(
            delta: dy,
            timestamp: timestamp,
            minimumSegmentDistance: minimumSegmentDistance,
            windowSeconds: windowSeconds
        )

        if xAxis.reversalTimestamps.count >= requiredReversals
            || yAxis.reversalTimestamps.count >= requiredReversals
        {
            lastTriggerTimestamp = timestamp
            xAxis.resetAll()
            yAxis.resetAll()
            return true
        }

        return false
    }

    /// Clears all in-flight gesture state (call when a drag ends).
    /// Preserves cooldown only if `preserveCooldown` is `true`.
    public mutating func reset(preserveCooldown: Bool = false) {
        lastX = nil
        lastY = nil
        lastTimestamp = nil
        if !preserveCooldown {
            lastTriggerTimestamp = nil
        }
        xAxis.resetAll()
        yAxis.resetAll()
    }
}
