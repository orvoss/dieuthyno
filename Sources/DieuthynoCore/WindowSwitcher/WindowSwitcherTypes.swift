import Foundation

/// Controls which macOS Spaces and displays are included in the Window Switcher list.
public enum WindowFilterScope: String, CaseIterable, Identifiable, Equatable, Hashable, Codable, Sendable {
    case allSpaces
    case currentSpace
    case activeDisplay

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .allSpaces:
            return "All Spaces"
        case .currentSpace:
            return "Current Space"
        case .activeDisplay:
            return "Active Display"
        }
    }

    public var subtitle: String {
        switch self {
        case .allSpaces:
            return "Show windows across every Space and display."
        case .currentSpace:
            return "Show windows on the active Space across all displays."
        case .activeDisplay:
            return "Show only windows on the display containing the cursor."
        }
    }
}

/// Pure-Swift snapshot of an enumerated application window for the Window Switcher HUD.
public struct SwitcherWindowItem: Identifiable, Equatable, Hashable, Codable, Sendable {
    public let id: String
    public let windowID: UInt32?
    public let pid: Int32
    public let bundleID: String?
    public let appName: String
    public let title: String
    public let isMinimized: Bool
    public let isHidden: Bool
    public let isOnCurrentSpace: Bool
    public let displayID: UInt32?
    public let zOrderIndex: Int
    public let lastActivatedAt: Double

    public init(
        id: String,
        windowID: UInt32? = nil,
        pid: Int32,
        bundleID: String? = nil,
        appName: String,
        title: String,
        isMinimized: Bool = false,
        isHidden: Bool = false,
        isOnCurrentSpace: Bool = true,
        displayID: UInt32? = nil,
        zOrderIndex: Int = Int.max,
        lastActivatedAt: Double = 0
    ) {
        self.id = id
        self.windowID = windowID
        self.pid = pid
        self.bundleID = bundleID
        self.appName = appName
        self.title = title
        self.isMinimized = isMinimized
        self.isHidden = isHidden
        self.isOnCurrentSpace = isOnCurrentSpace
        self.displayID = displayID
        self.zOrderIndex = zOrderIndex
        self.lastActivatedAt = lastActivatedAt
    }

    /// Non-empty display title, falling back to the owning application's name.
    public var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? appName : trimmed
    }

    /// Returns a copy with updated minimized / hidden flags.
    public func updating(isMinimized: Bool? = nil, isHidden: Bool? = nil) -> SwitcherWindowItem {
        SwitcherWindowItem(
            id: id,
            windowID: windowID,
            pid: pid,
            bundleID: bundleID,
            appName: appName,
            title: title,
            isMinimized: isMinimized ?? self.isMinimized,
            isHidden: isHidden ?? self.isHidden,
            isOnCurrentSpace: isOnCurrentSpace,
            displayID: displayID,
            zOrderIndex: zOrderIndex,
            lastActivatedAt: lastActivatedAt
        )
    }
}

/// Actions that can be triggered on the highlighted window inside the Window Switcher HUD.
public enum WindowSwitcherAction: String, CaseIterable, Identifiable, Equatable, Hashable, Codable, Sendable {
    case activate
    case close
    case minimize
    case hideApp
    case quitApp

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .activate:
            return "Switch"
        case .close:
            return "Close"
        case .minimize:
            return "Minimize"
        case .hideApp:
            return "Hide App"
        case .quitApp:
            return "Quit App"
        }
    }

    public var symbolName: String {
        switch self {
        case .activate:
            return "arrow.up.forward.app"
        case .close:
            return "xmark.circle"
        case .minimize:
            return "minus.circle"
        case .hideApp:
            return "eye.slash"
        case .quitApp:
            return "power"
        }
    }
}
