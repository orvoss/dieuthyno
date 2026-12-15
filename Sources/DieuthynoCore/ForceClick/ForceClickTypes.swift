import Foundation

public struct PointerPoint: Equatable, Sendable {
    public let x: Double
    public let y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    public func distance(to other: PointerPoint) -> Double {
        hypot(x - other.x, y - other.y)
    }
}

public enum ForceClickInputEvent: Equatable, Sendable {
    case leftMouseDown(location: PointerPoint, timestamp: TimeInterval)
    case leftMouseDragged(location: PointerPoint, timestamp: TimeInterval)
    case leftMouseUp(location: PointerPoint, timestamp: TimeInterval)
    case pressure(stage: Int, pressure: Double, location: PointerPoint, timestamp: TimeInterval)
    case tapReset
}

public struct ForceClickDecision: Equatable, Sendable {
    public let consumeOriginalEvent: Bool
    public let emitMiddleClickAt: PointerPoint?
    public let performHapticFeedback: Bool

    public init(
        consumeOriginalEvent: Bool = false,
        emitMiddleClickAt: PointerPoint? = nil,
        performHapticFeedback: Bool = false
    ) {
        self.consumeOriginalEvent = consumeOriginalEvent
        self.emitMiddleClickAt = emitMiddleClickAt
        self.performHapticFeedback = performHapticFeedback
    }

    public static let passThrough = ForceClickDecision()
    public static let consume = ForceClickDecision(consumeOriginalEvent: true)
}
