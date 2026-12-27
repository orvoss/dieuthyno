import Foundation

/// Pure deterministic layout, edge-snapping, multi-display, and modifier-resize math for Window Snap.
public enum WindowSnapLayoutEngine {
    /// Computes the destination Quartz/AX frame for a snap action.
    /// Returns `nil` for `.restore` (handled via `WindowRestoreStore`) or when moving across displays with only 1 display.
    public static func targetFrame(
        for action: WindowSnapAction,
        currentFrame: WindowRect,
        display: DisplaySpace,
        allDisplays: [DisplaySpace],
        windowGap: Double = 0,
        screenEdgeGap: Double = 0
    ) -> WindowRect? {
        let gap = max(0, windowGap)
        let edgeGap = max(0, screenEdgeGap)
        let area = display.visibleFrame.insetBy(dx: edgeGap, dy: edgeGap)

        switch action {
        case .leftHalf:
            let w = floor((area.width - gap) / 2.0)
            return WindowRect(x: area.minX, y: area.minY, width: max(1, w), height: area.height)

        case .rightHalf:
            let w = floor((area.width - gap) / 2.0)
            return WindowRect(x: area.maxX - w, y: area.minY, width: max(1, w), height: area.height)

        case .topHalf:
            let h = floor((area.height - gap) / 2.0)
            return WindowRect(x: area.minX, y: area.minY, width: area.width, height: max(1, h))

        case .bottomHalf:
            let h = floor((area.height - gap) / 2.0)
            return WindowRect(x: area.minX, y: area.maxY - h, width: area.width, height: max(1, h))

        case .firstThird:
            let w = floor((area.width - gap * 2.0) / 3.0)
            return WindowRect(x: area.minX, y: area.minY, width: max(1, w), height: area.height)

        case .centerThird:
            let w = floor((area.width - gap * 2.0) / 3.0)
            return WindowRect(x: area.minX + w + gap, y: area.minY, width: max(1, w), height: area.height)

        case .lastThird:
            let w = floor((area.width - gap * 2.0) / 3.0)
            return WindowRect(x: area.maxX - w, y: area.minY, width: max(1, w), height: area.height)

        case .firstTwoThirds:
            let single = floor((area.width - gap * 2.0) / 3.0)
            let w = single * 2.0 + gap
            return WindowRect(x: area.minX, y: area.minY, width: max(1, w), height: area.height)

        case .lastTwoThirds:
            let single = floor((area.width - gap * 2.0) / 3.0)
            let w = single * 2.0 + gap
            return WindowRect(x: area.maxX - w, y: area.minY, width: max(1, w), height: area.height)

        case .topLeftQuarter:
            let w = floor((area.width - gap) / 2.0)
            let h = floor((area.height - gap) / 2.0)
            return WindowRect(x: area.minX, y: area.minY, width: max(1, w), height: max(1, h))

        case .topRightQuarter:
            let w = floor((area.width - gap) / 2.0)
            let h = floor((area.height - gap) / 2.0)
            return WindowRect(x: area.maxX - w, y: area.minY, width: max(1, w), height: max(1, h))

        case .bottomLeftQuarter:
            let w = floor((area.width - gap) / 2.0)
            let h = floor((area.height - gap) / 2.0)
            return WindowRect(x: area.minX, y: area.maxY - h, width: max(1, w), height: max(1, h))

        case .bottomRightQuarter:
            let w = floor((area.width - gap) / 2.0)
            let h = floor((area.height - gap) / 2.0)
            return WindowRect(x: area.maxX - w, y: area.maxY - h, width: max(1, w), height: max(1, h))

        case .maximize:
            return area

        case .almostMaximize:
            let w = floor(area.width * 0.9)
            let h = floor(area.height * 0.9)
            let x = floor(area.minX + (area.width - w) / 2.0)
            let y = floor(area.minY + (area.height - h) / 2.0)
            return WindowRect(x: x, y: y, width: max(1, w), height: max(1, h))

        case .center:
            let clampedW = min(currentFrame.width, area.width)
            let clampedH = min(currentFrame.height, area.height)
            let x = floor(area.minX + (area.width - clampedW) / 2.0)
            let y = floor(area.minY + (area.height - clampedH) / 2.0)
            return WindowRect(x: x, y: y, width: max(1, clampedW), height: max(1, clampedH))

        case .restore:
            return nil

        case .nextDisplay:
            return moveAcrossDisplays(
                currentFrame: currentFrame,
                from: display,
                allDisplays: allDisplays,
                step: 1,
                screenEdgeGap: edgeGap
            )

        case .previousDisplay:
            return moveAcrossDisplays(
                currentFrame: currentFrame,
                from: display,
                allDisplays: allDisplays,
                step: -1,
                screenEdgeGap: edgeGap
            )
        }
    }

    /// Detects whether the pointer is inside a screen-edge or corner drag-snap zone.
    public static func edgeSnapZone(
        cursor: WindowPoint,
        in display: DisplaySpace,
        threshold: Double = 14,
        cornerSize: Double = 80
    ) -> WindowSnapAction? {
        let frame = display.visibleFrame
        let t = max(4, threshold)
        let corner = max(t * 2, cornerSize)

        let nearLeft = cursor.x <= frame.minX + t && cursor.x >= display.frame.minX - 2
        let nearRight = cursor.x >= frame.maxX - t && cursor.x <= display.frame.maxX + 2
        let nearTop = cursor.y <= frame.minY + t && cursor.y >= display.frame.minY - 2
        let nearBottom = cursor.y >= frame.maxY - t && cursor.y <= display.frame.maxY + 2

        let inTopBand = cursor.y <= frame.minY + corner
        let inBottomBand = cursor.y >= frame.maxY - corner
        let inLeftBand = cursor.x <= frame.minX + corner
        let inRightBand = cursor.x >= frame.maxX - corner

        if (nearLeft && inTopBand) || (nearTop && inLeftBand) {
            return .topLeftQuarter
        }
        if (nearRight && inTopBand) || (nearTop && inRightBand) {
            return .topRightQuarter
        }
        if (nearLeft && inBottomBand) || (nearBottom && inLeftBand) {
            return .bottomLeftQuarter
        }
        if (nearRight && inBottomBand) || (nearBottom && inRightBand) {
            return .bottomRightQuarter
        }

        if nearTop {
            return .maximize
        }
        if nearLeft {
            return .leftHalf
        }
        if nearRight {
            return .rightHalf
        }

        return nil
    }

    /// Finds the display containing `point`, falling back to the primary display.
    public static func displayContaining(point: WindowPoint, in displays: [DisplaySpace]) -> DisplaySpace? {
        if let exact = displays.first(where: { $0.frame.contains(point) }) {
            return exact
        }
        return displays.first(where: { $0.isPrimary }) ?? displays.first
    }

    /// Finds the display with the largest overlap area with `windowFrame`.
    public static func displayForWindow(_ windowFrame: WindowRect, in displays: [DisplaySpace]) -> DisplaySpace? {
        guard !displays.isEmpty else { return nil }
        var best: DisplaySpace?
        var bestArea: Double = -1
        for display in displays {
            let overlap = windowFrame.intersectionArea(with: display.frame)
            if overlap > bestArea {
                bestArea = overlap
                best = display
            }
        }
        if bestArea > 0, let best {
            return best
        }
        let center = WindowPoint(x: windowFrame.midX, y: windowFrame.midY)
        return displayContaining(point: center, in: displays)
    }

    /// Picks the nearest quadrant corner for modifier-assisted window resizing.
    public static func resizeAnchor(pointer: WindowPoint, windowFrame: WindowRect) -> ResizeAnchor {
        let isLeft = pointer.x < windowFrame.midX
        let isTop = pointer.y < windowFrame.midY
        switch (isLeft, isTop) {
        case (true, true):   return .topLeft
        case (false, true):  return .topRight
        case (true, false):  return .bottomLeft
        case (false, false): return .bottomRight
        }
    }

    /// Computes the resized window rect while keeping the opposite corner anchored and enforcing `minimumSize`.
    public static func resizedFrame(
        initialFrame: WindowRect,
        anchor: ResizeAnchor,
        deltaX: Double,
        deltaY: Double,
        minimumSize: WindowSize = WindowSize(width: 180, height: 120)
    ) -> WindowRect {
        let minW = max(1, minimumSize.width)
        let minH = max(1, minimumSize.height)

        var newX = initialFrame.x
        var newY = initialFrame.y
        var newW = initialFrame.width
        var newH = initialFrame.height

        switch anchor {
        case .bottomRight:
            newW = max(minW, initialFrame.width + deltaX)
            newH = max(minH, initialFrame.height + deltaY)

        case .bottomLeft:
            let proposedW = max(minW, initialFrame.width - deltaX)
            newX = initialFrame.maxX - proposedW
            newW = proposedW
            newH = max(minH, initialFrame.height + deltaY)

        case .topRight:
            newW = max(minW, initialFrame.width + deltaX)
            let proposedH = max(minH, initialFrame.height - deltaY)
            newY = initialFrame.maxY - proposedH
            newH = proposedH

        case .topLeft:
            let proposedW = max(minW, initialFrame.width - deltaX)
            let proposedH = max(minH, initialFrame.height - deltaY)
            newX = initialFrame.maxX - proposedW
            newY = initialFrame.maxY - proposedH
            newW = proposedW
            newH = proposedH
        }

        return WindowRect(x: newX, y: newY, width: newW, height: newH)
    }

    // MARK: - Private

    private static func moveAcrossDisplays(
        currentFrame: WindowRect,
        from currentDisplay: DisplaySpace,
        allDisplays: [DisplaySpace],
        step: Int,
        screenEdgeGap: Double
    ) -> WindowRect? {
        guard allDisplays.count > 1 else { return nil }

        let ordered = allDisplays.sorted { lhs, rhs in
            if lhs.frame.minX != rhs.frame.minX {
                return lhs.frame.minX < rhs.frame.minX
            }
            if lhs.frame.minY != rhs.frame.minY {
                return lhs.frame.minY < rhs.frame.minY
            }
            return lhs.id < rhs.id
        }

        guard let currentIndex = ordered.firstIndex(where: { $0.id == currentDisplay.id }) else {
            return nil
        }

        let count = ordered.count
        let targetIndex = ((currentIndex + step) % count + count) % count
        let targetDisplay = ordered[targetIndex]

        let sourceVisible = currentDisplay.visibleFrame
        let targetVisible = targetDisplay.visibleFrame.insetBy(dx: screenEdgeGap, dy: screenEdgeGap)

        let targetW = min(currentFrame.width, targetVisible.width)
        let targetH = min(currentFrame.height, targetVisible.height)

        let relX: Double = sourceVisible.width > 0
            ? (currentFrame.minX - sourceVisible.minX) / sourceVisible.width
            : 0
        let relY: Double = sourceVisible.height > 0
            ? (currentFrame.minY - sourceVisible.minY) / sourceVisible.height
            : 0

        let rawX = targetVisible.minX + relX * targetVisible.width
        let rawY = targetVisible.minY + relY * targetVisible.height

        let clampedX = min(max(rawX, targetVisible.minX), max(targetVisible.minX, targetVisible.maxX - targetW))
        let clampedY = min(max(rawY, targetVisible.minY), max(targetVisible.minY, targetVisible.maxY - targetH))

        return WindowRect(x: floor(clampedX), y: floor(clampedY), width: floor(targetW), height: floor(targetH))
    }
}

/// Bounded in-memory history of original pre-snap window frames so `Restore` returns a window
/// to its size and position before snapping.
public struct WindowRestoreStore: Equatable, Sendable {
    public struct Entry: Equatable, Sendable {
        public let key: String
        public let originalFrame: WindowRect
        public var lastSnappedFrame: WindowRect
        /// Frame the window really took, when the app did not accept `lastSnappedFrame` exactly.
        public var actualSnappedFrame: WindowRect?
    }

    public let maxEntries: Int
    private var entries: [Entry] = []

    public init(maxEntries: Int = 64) {
        self.maxEntries = max(1, maxEntries)
    }

    public var count: Int { entries.count }

    /// Records `currentFrame` before snapping to `targetFrame`.
    /// If the window was already snapped (i.e. `currentFrame` still matches its last snapped frame),
    /// keeps the original pre-snap frame intact and updates only `lastSnappedFrame`.
    public mutating func recordSnap(windowKey: String, currentFrame: WindowRect, targetFrame: WindowRect) {
        if let index = entries.firstIndex(where: { $0.key == windowKey }) {
            var existing = entries.remove(at: index)
            if existing.lastSnappedFrame.approxEqual(to: currentFrame, tolerance: 8.0)
                || existing.actualSnappedFrame?.approxEqual(to: currentFrame, tolerance: 8.0) == true {
                existing.lastSnappedFrame = targetFrame
                existing.actualSnappedFrame = nil
                entries.append(existing)
            } else {
                entries.append(Entry(key: windowKey, originalFrame: currentFrame, lastSnappedFrame: targetFrame))
            }
        } else {
            entries.append(Entry(key: windowKey, originalFrame: currentFrame, lastSnappedFrame: targetFrame))
            if entries.count > maxEntries {
                entries.removeFirst(entries.count - maxEntries)
            }
        }
    }

    /// Records the frame read back after a snap (apps may enforce minimum sizes or size increments).
    public mutating func recordActualFrame(_ frame: WindowRect, for windowKey: String) {
        guard let index = entries.firstIndex(where: { $0.key == windowKey }) else { return }
        entries[index].actualSnappedFrame = frame
    }

    /// Pops and returns the original pre-snap frame for `windowKey`.
    public mutating func popOriginalFrame(for windowKey: String) -> WindowRect? {
        guard let index = entries.firstIndex(where: { $0.key == windowKey }) else {
            return nil
        }
        return entries.remove(at: index).originalFrame
    }

    public func hasRestoreFrame(for windowKey: String) -> Bool {
        entries.contains { $0.key == windowKey }
    }

    public mutating func clear() {
        entries.removeAll()
    }
}
