import Foundation

/// Platform-independent 2D point in AppKit screen coordinates (origin at bottom-left).
public struct ShelfPoint: Codable, Equatable, Hashable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// Platform-independent 2D rectangle in AppKit screen coordinates (origin at bottom-left).
public struct ShelfRect: Codable, Equatable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var minX: Double { x }
    public var maxX: Double { x + width }
    public var midX: Double { x + width / 2 }

    public var minY: Double { y }
    public var maxY: Double { y + height }
    public var midY: Double { y + height / 2 }

    public func contains(_ point: ShelfPoint) -> Bool {
        point.x >= minX && point.x <= maxX && point.y >= minY && point.y <= maxY
    }

    /// Euclidean distance from `point` to the rectangle (`0` when inside or on the boundary).
    public func distance(to point: ShelfPoint) -> Double {
        let dx: Double
        if point.x < minX {
            dx = minX - point.x
        } else if point.x > maxX {
            dx = point.x - maxX
        } else {
            dx = 0
        }

        let dy: Double
        if point.y < minY {
            dy = minY - point.y
        } else if point.y > maxY {
            dy = point.y - maxY
        } else {
            dy = 0
        }

        return hypot(dx, dy)
    }
}

/// Computed frame and vertical placement side for the Quick Send floating dock relative to the shelf.
public struct ShelfQuickDockPlacement: Equatable, Sendable {
    public let frame: ShelfRect
    public let isAboveShelf: Bool

    public init(frame: ShelfRect, isAboveShelf: Bool) {
        self.frame = frame
        self.isAboveShelf = isAboveShelf
    }
}

/// Pure-Swift frame and screen-edge calculator for the floating File Shelf panel.
public enum ShelfPlacementCalculator {
    public static let defaultEdgeInset: Double = 12.0
    public static let defaultCursorOffset: Double = 16.0
    public static let defaultQuickDockGap: Double = 8.0

    /// Computes the panel frame for `edge` with the requested `width` and `height`,
    /// always clamped so the resulting rectangle fits completely inside `visibleBounds`.
    public static func frame(
        edge: ShelfEdge,
        width: Double,
        height: Double,
        visibleBounds: ShelfRect,
        cursor: ShelfPoint?,
        edgeInset: Double = defaultEdgeInset
    ) -> ShelfRect {
        let inset = max(0, edgeInset)
        let clampedWidth = Swift.min(Swift.max(1, width), Swift.max(1, visibleBounds.width))
        let clampedHeight = Swift.min(Swift.max(1, height), Swift.max(1, visibleBounds.height))

        let originX: Double
        let originY: Double

        switch edge {
        case .left:
            originX = visibleBounds.minX + inset
            originY = (cursor?.y ?? visibleBounds.midY) - clampedHeight / 2

        case .right:
            originX = visibleBounds.maxX - inset - clampedWidth
            originY = (cursor?.y ?? visibleBounds.midY) - clampedHeight / 2

        case .top:
            originX = (cursor?.x ?? visibleBounds.midX) - clampedWidth / 2
            originY = visibleBounds.maxY - inset - clampedHeight

        case .bottom:
            originX = (cursor?.x ?? visibleBounds.midX) - clampedWidth / 2
            originY = visibleBounds.minY + inset

        case .nearCursor:
            if let cursor {
                let rightCandidate = cursor.x + defaultCursorOffset
                if rightCandidate + clampedWidth <= visibleBounds.maxX - inset {
                    originX = rightCandidate
                } else {
                    originX = cursor.x - defaultCursorOffset - clampedWidth
                }
                originY = cursor.y - clampedHeight / 2
            } else {
                originX = visibleBounds.midX - clampedWidth / 2
                originY = visibleBounds.midY - clampedHeight / 2
            }
        }

        let raw = ShelfRect(x: originX, y: originY, width: clampedWidth, height: clampedHeight)
        return clamp(raw, into: visibleBounds, inset: inset)
    }

    /// Clamps `rect` so that it stays completely within `bounds`, applying `inset` when space permits.
    public static func clamp(
        _ rect: ShelfRect,
        into bounds: ShelfRect,
        inset: Double = 0
    ) -> ShelfRect {
        let clampedWidth = Swift.min(Swift.max(1, rect.width), Swift.max(1, bounds.width))
        let clampedHeight = Swift.min(Swift.max(1, rect.height), Swift.max(1, bounds.height))

        let effectiveInsetX = clampedWidth + inset * 2 <= bounds.width ? inset : 0
        let effectiveInsetY = clampedHeight + inset * 2 <= bounds.height ? inset : 0

        let minX = bounds.minX + effectiveInsetX
        let maxX = bounds.maxX - effectiveInsetX - clampedWidth
        let minY = bounds.minY + effectiveInsetY
        let maxY = bounds.maxY - effectiveInsetY - clampedHeight

        let x = Swift.min(Swift.max(rect.x, minX), Swift.max(minX, maxX))
        let y = Swift.min(Swift.max(rect.y, minY), Swift.max(minY, maxY))

        return ShelfRect(x: x, y: y, width: clampedWidth, height: clampedHeight)
    }

    /// Resizes `currentFrame` to `newWidth` × `newHeight` while preserving its top-center anchor
    /// and clamping cleanly inside `visibleBounds` (used when expanding/collapsing the floating card).
    public static func resizedInPlace(
        from currentFrame: ShelfRect,
        newWidth: Double,
        newHeight: Double,
        visibleBounds: ShelfRect,
        edgeInset: Double = defaultEdgeInset
    ) -> ShelfRect {
        let clampedWidth = Swift.min(Swift.max(1, newWidth), Swift.max(1, visibleBounds.width))
        let clampedHeight = Swift.min(Swift.max(1, newHeight), Swift.max(1, visibleBounds.height))
        let originX = currentFrame.midX - clampedWidth / 2
        let originY = currentFrame.maxY - clampedHeight
        let raw = ShelfRect(x: originX, y: originY, width: clampedWidth, height: clampedHeight)
        return clamp(raw, into: visibleBounds, inset: max(0, edgeInset))
    }

    /// Computes the frame of the floating Quick Send dock anchored horizontally to `shelfFrame.midX`.
    ///
    /// Prefers placing the dock directly below `shelfFrame`. If there is insufficient vertical room
    /// below `shelfFrame` within `visibleBounds`, flips cleanly above `shelfFrame`.
    public static func quickDockFrame(
        forShelfFrame shelfFrame: ShelfRect,
        dockWidth: Double,
        dockHeight: Double,
        gap: Double = defaultQuickDockGap,
        visibleBounds: ShelfRect,
        edgeInset: Double = defaultEdgeInset
    ) -> ShelfQuickDockPlacement {
        let inset = max(0, edgeInset)
        let effectiveGap = max(0, gap)
        let clampedWidth = Swift.min(Swift.max(1, dockWidth), Swift.max(1, visibleBounds.width))
        let clampedHeight = Swift.min(Swift.max(1, dockHeight), Swift.max(1, visibleBounds.height))

        let originX = shelfFrame.midX - clampedWidth / 2
        let belowY = shelfFrame.minY - effectiveGap - clampedHeight
        let aboveY = shelfFrame.maxY + effectiveGap

        let fitsBelow = belowY >= visibleBounds.minY + inset
        let fitsAbove = aboveY + clampedHeight <= visibleBounds.maxY - inset

        let isAbove: Bool
        let rawY: Double
        if fitsBelow {
            isAbove = false
            rawY = belowY
        } else if fitsAbove {
            isAbove = true
            rawY = aboveY
        } else {
            // Neither side has full clearance; pick whichever side has more room.
            let roomBelow = shelfFrame.minY - visibleBounds.minY
            let roomAbove = visibleBounds.maxY - shelfFrame.maxY
            if roomAbove > roomBelow {
                isAbove = true
                rawY = aboveY
            } else {
                isAbove = false
                rawY = belowY
            }
        }

        let raw = ShelfRect(x: originX, y: rawY, width: clampedWidth, height: clampedHeight)
        let clamped = clamp(raw, into: visibleBounds, inset: inset)
        return ShelfQuickDockPlacement(frame: clamped, isAboveShelf: isAbove)
    }

    /// Picks the index of the screen containing `point`, or the nearest screen if `point` lies outside all screens.
    public static func screenIndex(for point: ShelfPoint, in screens: [ShelfRect]) -> Int? {
        guard !screens.isEmpty else { return nil }
        if let containing = screens.firstIndex(where: { $0.contains(point) }) {
            return containing
        }
        var bestIndex = 0
        var bestDistance = screens[0].distance(to: point)
        for index in 1..<screens.count {
            let candidate = screens[index].distance(to: point)
            if candidate < bestDistance {
                bestDistance = candidate
                bestIndex = index
            }
        }
        return bestIndex
    }

    /// Returns `true` when `point` is within `threshold` points of the configured screen edge.
    ///
    /// For `.nearCursor`, either the left or right screen edge acts as the hover trigger zone.
    public static func isPointNearEdge(
        _ point: ShelfPoint,
        edge: ShelfEdge,
        in screenFrame: ShelfRect,
        threshold: Double
    ) -> Bool {
        let effectiveThreshold = max(1, threshold)
        guard screenFrame.contains(point) else { return false }

        switch edge {
        case .left:
            return point.x - screenFrame.minX <= effectiveThreshold
        case .right:
            return screenFrame.maxX - point.x <= effectiveThreshold
        case .top:
            return screenFrame.maxY - point.y <= effectiveThreshold
        case .bottom:
            return point.y - screenFrame.minY <= effectiveThreshold
        case .nearCursor:
            return (point.x - screenFrame.minX <= effectiveThreshold)
                || (screenFrame.maxX - point.x <= effectiveThreshold)
        }
    }
}
