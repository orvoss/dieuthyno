import Foundation

/// Fixed-capacity FIFO ring buffer for rolling telemetry history without unbounded allocations.
public struct TelemetryRingBuffer<Element> {
    public let capacity: Int

    private var storage: [Element?]
    private var startIndex: Int = 0
    public private(set) var count: Int = 0

    public init(capacity: Int) {
        let resolvedCapacity = max(1, capacity)
        self.capacity = resolvedCapacity
        self.storage = Array(repeating: nil, count: resolvedCapacity)
    }

    public var isEmpty: Bool {
        count == 0
    }

    public var isFull: Bool {
        count == capacity
    }

    public var oldest: Element? {
        guard count > 0 else { return nil }
        return storage[startIndex]
    }

    public var latest: Element? {
        guard count > 0 else { return nil }
        return storage[(startIndex + count - 1) % capacity]
    }

    /// Elements ordered oldest-to-newest (FIFO).
    public var elements: [Element] {
        guard count > 0 else { return [] }
        var result: [Element] = []
        result.reserveCapacity(count)
        for offset in 0..<count {
            if let value = storage[(startIndex + offset) % capacity] {
                result.append(value)
            }
        }
        return result
    }

    public subscript(index: Int) -> Element {
        precondition(index >= 0 && index < count, "TelemetryRingBuffer index out of range")
        return storage[(startIndex + index) % capacity]!
    }

    /// Appends a new element, evicting the oldest element when the buffer is at capacity.
    public mutating func append(_ element: Element) {
        if count < capacity {
            storage[(startIndex + count) % capacity] = element
            count += 1
        } else {
            storage[startIndex] = element
            startIndex = (startIndex + 1) % capacity
        }
    }

    public mutating func removeAll() {
        storage = Array(repeating: nil, count: capacity)
        startIndex = 0
        count = 0
    }

    /// Returns a new ring buffer with `newCapacity`, preserving the most recent elements in FIFO order.
    public func resized(capacity newCapacity: Int) -> TelemetryRingBuffer<Element> {
        let resolvedCapacity = max(1, newCapacity)
        var copy = TelemetryRingBuffer<Element>(capacity: resolvedCapacity)
        let retained = elements.suffix(resolvedCapacity)
        for item in retained {
            copy.append(item)
        }
        return copy
    }
}

extension TelemetryRingBuffer: Equatable where Element: Equatable {
    public static func == (lhs: TelemetryRingBuffer<Element>, rhs: TelemetryRingBuffer<Element>) -> Bool {
        lhs.capacity == rhs.capacity && lhs.elements == rhs.elements
    }
}

extension TelemetryRingBuffer: Sendable where Element: Sendable {}
