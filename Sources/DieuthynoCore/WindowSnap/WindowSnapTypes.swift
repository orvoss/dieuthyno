import Foundation

/// Platform-independent 2D point in Quartz/Accessibility display coordinates
/// (origin at top-left of the primary display, +Y downward).
public struct WindowPoint: Equatable, Hashable, Codable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// Platform-independent 2D size in screen points.
public struct WindowSize: Equatable, Hashable, Codable, Sendable {
    public var width: Double
    public var height: Double

    public init(width: Double, height: Double) {
        self.width = width
        self.height = height
    }
}

/// Platform-independent window or screen frame in Quartz/Accessibility top-left coordinates.
public struct WindowRect: Equatable, Hashable, Codable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = max(0, width)
        self.height = max(0, height)
    }

    public init(origin: WindowPoint, size: WindowSize) {
        self.init(x: origin.x, y: origin.y, width: size.width, height: size.height)
    }

    public var origin: WindowPoint { WindowPoint(x: x, y: y) }
    public var size: WindowSize { WindowSize(width: width, height: height) }
    public var minX: Double { x }
    public var maxX: Double { x + width }
    public var minY: Double { y }
    public var maxY: Double { y + height }
    public var midX: Double { x + width / 2.0 }
    public var midY: Double { y + height / 2.0 }
    public var area: Double { width * height }

    public func contains(_ point: WindowPoint) -> Bool {
        point.x >= minX && point.x <= maxX && point.y >= minY && point.y <= maxY
    }

    public func insetBy(dx: Double, dy: Double) -> WindowRect {
        let clampedDX = max(0, dx)
        let clampedDY = max(0, dy)
        let newWidth = max(1, width - clampedDX * 2.0)
        let newHeight = max(1, height - clampedDY * 2.0)
        return WindowRect(
            x: x + clampedDX,
            y: y + clampedDY,
            width: newWidth,
            height: newHeight
        )
    }

    public func intersectionArea(with other: WindowRect) -> Double {
        let ix = max(0, min(maxX, other.maxX) - max(minX, other.minX))
        let iy = max(0, min(maxY, other.maxY) - max(minY, other.minY))
        return ix * iy
    }

    public func approxEqual(to other: WindowRect, tolerance: Double = 1.0) -> Bool {
        abs(x - other.x) <= tolerance
            && abs(y - other.y) <= tolerance
            && abs(width - other.width) <= tolerance
            && abs(height - other.height) <= tolerance
    }

    /// Converts an AppKit/Cocoa bottom-left-origin rect into Quartz/AX top-left-origin coordinates.
    public static func fromCocoaRect(
        x: Double,
        y: Double,
        width: Double,
        height: Double,
        primaryScreenHeight: Double
    ) -> WindowRect {
        let quartzY = primaryScreenHeight - (y + height)
        return WindowRect(x: x, y: quartzY, width: width, height: height)
    }

    /// Converts this Quartz/AX top-left-origin rect back into AppKit/Cocoa bottom-left coordinates.
    public func toCocoaRect(primaryScreenHeight: Double) -> (x: Double, y: Double, width: Double, height: Double) {
        let cocoaY = primaryScreenHeight - (y + height)
        return (x: x, y: cocoaY, width: width, height: height)
    }
}

/// Logical display geometry in Quartz/AX top-left coordinates.
public struct DisplaySpace: Identifiable, Equatable, Hashable, Codable, Sendable {
    public let id: UInt32
    public let name: String
    public let frame: WindowRect
    public let visibleFrame: WindowRect
    public let isPrimary: Bool

    public init(
        id: UInt32,
        name: String,
        frame: WindowRect,
        visibleFrame: WindowRect,
        isPrimary: Bool
    ) {
        self.id = id
        self.name = name
        self.frame = frame
        self.visibleFrame = visibleFrame
        self.isPrimary = isPrimary
    }
}

/// Grouping for Window Snap actions in settings and UI.
public enum WindowSnapCategory: String, CaseIterable, Identifiable, Sendable {
    case halves
    case thirds
    case quarters
    case sizing
    case displays

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .halves: return "Halves"
        case .thirds: return "Thirds & Two-Thirds"
        case .quarters: return "Quarters"
        case .sizing: return "Sizing & Restore"
        case .displays: return "Displays"
        }
    }
}

/// Supported keyboard and edge-drag window snapping actions.
public enum WindowSnapAction: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case leftHalf
    case rightHalf
    case topHalf
    case bottomHalf

    case firstThird
    case centerThird
    case lastThird
    case firstTwoThirds
    case lastTwoThirds

    case topLeftQuarter
    case topRightQuarter
    case bottomLeftQuarter
    case bottomRightQuarter

    case maximize
    case almostMaximize
    case center
    case restore

    case nextDisplay
    case previousDisplay

    public var id: String { rawValue }

    public var category: WindowSnapCategory {
        switch self {
        case .leftHalf, .rightHalf, .topHalf, .bottomHalf:
            return .halves
        case .firstThird, .centerThird, .lastThird, .firstTwoThirds, .lastTwoThirds:
            return .thirds
        case .topLeftQuarter, .topRightQuarter, .bottomLeftQuarter, .bottomRightQuarter:
            return .quarters
        case .maximize, .almostMaximize, .center, .restore:
            return .sizing
        case .nextDisplay, .previousDisplay:
            return .displays
        }
    }

    public var displayName: String {
        switch self {
        case .leftHalf: return "Left Half"
        case .rightHalf: return "Right Half"
        case .topHalf: return "Top Half"
        case .bottomHalf: return "Bottom Half"
        case .firstThird: return "First Third"
        case .centerThird: return "Center Third"
        case .lastThird: return "Last Third"
        case .firstTwoThirds: return "First Two Thirds"
        case .lastTwoThirds: return "Last Two Thirds"
        case .topLeftQuarter: return "Top Left"
        case .topRightQuarter: return "Top Right"
        case .bottomLeftQuarter: return "Bottom Left"
        case .bottomRightQuarter: return "Bottom Right"
        case .maximize: return "Maximize"
        case .almostMaximize: return "Almost Maximize"
        case .center: return "Center"
        case .restore: return "Restore Previous Size"
        case .nextDisplay: return "Next Display"
        case .previousDisplay: return "Previous Display"
        }
    }

    public var shortLabel: String {
        switch self {
        case .leftHalf: return "Left"
        case .rightHalf: return "Right"
        case .topHalf: return "Top"
        case .bottomHalf: return "Bottom"
        case .firstThird: return "1/3 L"
        case .centerThird: return "1/3 C"
        case .lastThird: return "1/3 R"
        case .firstTwoThirds: return "2/3 L"
        case .lastTwoThirds: return "2/3 R"
        case .topLeftQuarter: return "TL"
        case .topRightQuarter: return "TR"
        case .bottomLeftQuarter: return "BL"
        case .bottomRightQuarter: return "BR"
        case .maximize: return "Max"
        case .almostMaximize: return "90%"
        case .center: return "Center"
        case .restore: return "Restore"
        case .nextDisplay: return "Next"
        case .previousDisplay: return "Prev"
        }
    }

    public var symbolName: String {
        switch self {
        case .leftHalf: return "rectangle.lefthalf.filled"
        case .rightHalf: return "rectangle.righthalf.filled"
        case .topHalf: return "rectangle.tophalf.filled"
        case .bottomHalf: return "rectangle.bottomhalf.filled"
        case .firstThird: return "rectangle.leadingthird.inset.filled"
        case .centerThird: return "rectangle.center.inset.filled"
        case .lastThird: return "rectangle.trailingthird.inset.filled"
        case .firstTwoThirds: return "sidebar.leading"
        case .lastTwoThirds: return "sidebar.trailing"
        case .topLeftQuarter: return "rectangle.inset.topleft.filled"
        case .topRightQuarter: return "rectangle.inset.topright.filled"
        case .bottomLeftQuarter: return "rectangle.inset.bottomleft.filled"
        case .bottomRightQuarter: return "rectangle.inset.bottomright.filled"
        case .maximize: return "arrow.up.left.and.arrow.down.right"
        case .almostMaximize: return "rectangle.inset.filled"
        case .center: return "viewfinder"
        case .restore: return "arrow.uturn.backward"
        case .nextDisplay: return "display.and.arrow.down"
        case .previousDisplay: return "display"
        }
    }

    /// Rectangle-style default global shortcuts.
    public var defaultShortcut: GlobalHotkey? {
        let ctrlOpt: GlobalHotkey.Modifiers = [.control, .option]
        let ctrlOptCmd: GlobalHotkey.Modifiers = [.control, .option, .command]
        switch self {
        case .leftHalf:           return GlobalHotkey(keyCode: 123, modifiers: ctrlOpt) // ⌃⌥←
        case .rightHalf:          return GlobalHotkey(keyCode: 124, modifiers: ctrlOpt) // ⌃⌥→
        case .topHalf:            return GlobalHotkey(keyCode: 126, modifiers: ctrlOpt) // ⌃⌥↑
        case .bottomHalf:         return GlobalHotkey(keyCode: 125, modifiers: ctrlOpt) // ⌃⌥↓
        case .firstThird:         return GlobalHotkey(keyCode: 2, modifiers: ctrlOpt)   // ⌃⌥D
        case .centerThird:        return GlobalHotkey(keyCode: 3, modifiers: ctrlOpt)   // ⌃⌥F
        case .lastThird:          return GlobalHotkey(keyCode: 5, modifiers: ctrlOpt)   // ⌃⌥G
        case .firstTwoThirds:     return GlobalHotkey(keyCode: 14, modifiers: ctrlOpt)  // ⌃⌥E
        case .lastTwoThirds:      return GlobalHotkey(keyCode: 17, modifiers: ctrlOpt)  // ⌃⌥T
        case .topLeftQuarter:     return GlobalHotkey(keyCode: 32, modifiers: ctrlOpt)  // ⌃⌥U
        case .topRightQuarter:    return GlobalHotkey(keyCode: 34, modifiers: ctrlOpt)  // ⌃⌥I
        case .bottomLeftQuarter:  return GlobalHotkey(keyCode: 38, modifiers: ctrlOpt)  // ⌃⌥J
        case .bottomRightQuarter: return GlobalHotkey(keyCode: 40, modifiers: ctrlOpt)  // ⌃⌥K
        case .maximize:           return GlobalHotkey(keyCode: 36, modifiers: ctrlOpt)  // ⌃⌥↩
        case .almostMaximize:     return nil
        case .center:             return GlobalHotkey(keyCode: 8, modifiers: ctrlOpt)   // ⌃⌥C
        case .restore:            return GlobalHotkey(keyCode: 51, modifiers: ctrlOpt)  // ⌃⌥⌫
        case .nextDisplay:        return GlobalHotkey(keyCode: 124, modifiers: ctrlOptCmd) // ⌃⌥⌘→
        case .previousDisplay:    return GlobalHotkey(keyCode: 123, modifiers: ctrlOptCmd) // ⌃⌥⌘←
        }
    }

    public static func actions(in category: WindowSnapCategory) -> [WindowSnapAction] {
        allCases.filter { $0.category == category }
    }
}

/// How modifier-assisted resizing anywhere inside a window is triggered.
public enum WindowResizeTrigger: String, CaseIterable, Identifiable, Codable, Sendable {
    case rightDragWithModifiers
    case leftDragWithShift
    case both

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .rightDragWithModifiers:
            return "Modifiers + Right-Drag"
        case .leftDragWithShift:
            return "Modifiers + Shift + Left-Drag"
        case .both:
            return "Right-Drag or Shift + Left-Drag"
        }
    }
}

/// Curated modifier chord presets for EasyMove+Resize style pointer window dragging.
public enum WindowDragModifierPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case controlOption
    case controlCommand
    case optionCommand
    case controlShift

    public var id: String { rawValue }

    public var modifiers: GlobalHotkey.Modifiers {
        switch self {
        case .controlOption:  return [.control, .option]
        case .controlCommand: return [.control, .command]
        case .optionCommand:  return [.option, .command]
        case .controlShift:   return [.control, .shift]
        }
    }

    public var displayName: String {
        switch self {
        case .controlOption:  return "⌃⌥ (Control + Option)"
        case .controlCommand: return "⌃⌘ (Control + Command)"
        case .optionCommand:  return "⌥⌘ (Option + Command)"
        case .controlShift:   return "⌃⇧ (Control + Shift)"
        }
    }

    public var compactSymbol: String {
        switch self {
        case .controlOption:  return "⌃⌥"
        case .controlCommand: return "⌃⌘"
        case .optionCommand:  return "⌥⌘"
        case .controlShift:   return "⌃⇧"
        }
    }
}

/// Which corner of a window is dragged during modifier resize.
public enum ResizeAnchor: Equatable, Sendable {
    case topLeft
    case topRight
    case bottomLeft
    case bottomRight
}
