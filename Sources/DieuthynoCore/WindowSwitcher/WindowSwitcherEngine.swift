import Foundation

/// Tracks most-recently-used activation timestamps for applications and individual windows,
/// providing deterministic MRU ranking with z-order fallback.
public struct WindowMRUTracker: Equatable, Sendable {
    private var windowTimestamps: [String: Double] = [:]
    private var appTimestamps: [Int32: Double] = [:]
    private let maxEntries: Int

    public init(maxEntries: Int = 512) {
        self.maxEntries = max(16, maxEntries)
    }

    /// Records activation of an application process (e.g. from `NSWorkspace.didActivateApplicationNotification`).
    public mutating func recordAppActivation(pid: Int32, at timestamp: Double) {
        guard timestamp.isFinite else { return }
        if let existing = appTimestamps[pid], existing >= timestamp {
            return
        }
        appTimestamps[pid] = timestamp
        Self.trimIfNeeded(&appTimestamps, maxEntries: maxEntries)
    }

    /// Records activation of a specific window (e.g. when selected in the Window Switcher HUD
    /// or when a focused window is resolved on app activation).
    public mutating func recordWindowActivation(itemID: String, pid: Int32, at timestamp: Double) {
        guard timestamp.isFinite, !itemID.isEmpty else { return }
        if (windowTimestamps[itemID] ?? -Double.infinity) < timestamp {
            windowTimestamps[itemID] = timestamp
            Self.trimIfNeeded(&windowTimestamps, maxEntries: maxEntries)
        }
        if (appTimestamps[pid] ?? -Double.infinity) < timestamp {
            appTimestamps[pid] = timestamp
            Self.trimIfNeeded(&appTimestamps, maxEntries: maxEntries)
        }
    }

    public mutating func removeWindow(itemID: String) {
        windowTimestamps.removeValue(forKey: itemID)
    }

    public mutating func removeApp(pid: Int32) {
        appTimestamps.removeValue(forKey: pid)
    }

    public mutating func reset() {
        windowTimestamps.removeAll()
        appTimestamps.removeAll()
    }

    public func timestamp(forWindowID itemID: String) -> Double? {
        windowTimestamps[itemID]
    }

    public func timestamp(forPID pid: Int32) -> Double? {
        appTimestamps[pid]
    }

    /// Ranks `items` in most-recently-used order, falling back to z-order when timestamps tie.
    ///
    /// App-level activation timestamps apply to the frontmost window of that `pid` so background
    /// windows of the active app do not jump ahead of a more recently used window from another app.
    public func rank(_ items: [SwitcherWindowItem]) -> [SwitcherWindowItem] {
        guard items.count > 1 else { return items }

        // Determine the frontmost window for each PID (lowest z-order, preferring visible windows).
        var frontmostIDByPID: [Int32: SwitcherWindowItem] = [:]
        for item in items {
            if let existing = frontmostIDByPID[item.pid] {
                if isMoreFrontmost(item, than: existing) {
                    frontmostIDByPID[item.pid] = item
                }
            } else {
                frontmostIDByPID[item.pid] = item
            }
        }

        // Compute effective timestamps once so sorting is O(n log n) with stable keys.
        var scores: [String: (effective: Double, specific: Double)] = [:]
        scores.reserveCapacity(items.count)
        for item in items {
            let specific = max(item.lastActivatedAt, windowTimestamps[item.id] ?? 0)
            let isFrontmostForApp = frontmostIDByPID[item.pid]?.id == item.id
            let appScore = isFrontmostForApp ? (appTimestamps[item.pid] ?? 0) : 0
            let effective = max(specific, appScore)
            scores[item.id] = (effective: effective, specific: specific)
        }

        return items.sorted { lhs, rhs in
            let leftScore = scores[lhs.id] ?? (effective: lhs.lastActivatedAt, specific: lhs.lastActivatedAt)
            let rightScore = scores[rhs.id] ?? (effective: rhs.lastActivatedAt, specific: rhs.lastActivatedAt)

            if leftScore.effective != rightScore.effective {
                return leftScore.effective > rightScore.effective
            }
            if leftScore.specific != rightScore.specific {
                return leftScore.specific > rightScore.specific
            }
            if lhs.zOrderIndex != rhs.zOrderIndex {
                return lhs.zOrderIndex < rhs.zOrderIndex
            }
            if lhs.isMinimized != rhs.isMinimized {
                return !lhs.isMinimized
            }
            if lhs.isHidden != rhs.isHidden {
                return !lhs.isHidden
            }
            return lhs.id < rhs.id
        }
    }

    private func isMoreFrontmost(_ candidate: SwitcherWindowItem, than current: SwitcherWindowItem) -> Bool {
        if candidate.isMinimized != current.isMinimized {
            return !candidate.isMinimized
        }
        if candidate.isHidden != current.isHidden {
            return !candidate.isHidden
        }
        if candidate.zOrderIndex != current.zOrderIndex {
            return candidate.zOrderIndex < current.zOrderIndex
        }
        let candidateWin = max(candidate.lastActivatedAt, windowTimestamps[candidate.id] ?? 0)
        let currentWin = max(current.lastActivatedAt, windowTimestamps[current.id] ?? 0)
        if candidateWin != currentWin {
            return candidateWin > currentWin
        }
        return candidate.id < current.id
    }

    private static func trimIfNeeded<Key: Hashable>(_ map: inout [Key: Double], maxEntries: Int) {
        guard map.count > maxEntries else { return }
        let excess = map.count - maxEntries
        let oldestKeys = map
            .sorted { $0.value < $1.value }
            .prefix(excess)
            .map(\.key)
        for key in oldestKeys {
            map.removeValue(forKey: key)
        }
    }
}

/// Pure filtering, ranking, and shortcut-matching logic for the Window Switcher.
public enum WindowSwitcherEngine {
    /// Bundle identifier of dieuthyno itself, always excluded so the HUD never lists itself.
    public static let dieuthynoBundleIdentifier = "com.orvoss.dieuthyno"

    /// Filters windows according to scope, minimized/hidden visibility, and bundle exclusions,
    /// deduplicating any repeated window identifiers while preserving input order.
    public static func filter(
        _ items: [SwitcherWindowItem],
        configuration: WindowSwitcherConfiguration,
        activeDisplayID: UInt32? = nil,
        ownBundleIdentifier: String? = dieuthynoBundleIdentifier
    ) -> [SwitcherWindowItem] {
        let ownLowered = ownBundleIdentifier?.lowercased()
        let defaultOwnLowered = dieuthynoBundleIdentifier.lowercased()

        var seenIDs: Set<String> = []
        var seenWindowIDs: Set<UInt32> = []
        var result: [SwitcherWindowItem] = []
        result.reserveCapacity(items.count)

        for item in items {
            if let bundleID = item.bundleID?.lowercased() {
                if bundleID == defaultOwnLowered || (ownLowered != nil && bundleID == ownLowered) {
                    continue
                }
            }

            if configuration.isExcluded(bundleIdentifier: item.bundleID) {
                continue
            }

            if !configuration.includeMinimizedWindows && item.isMinimized {
                continue
            }

            if !configuration.includeHiddenApps && item.isHidden {
                continue
            }

            let inScope: Bool
            switch configuration.filterScope {
            case .allSpaces:
                inScope = true
            case .currentSpace:
                inScope = item.isOnCurrentSpace
            case .activeDisplay:
                if let activeDisplayID {
                    inScope = item.displayID == activeDisplayID
                } else {
                    inScope = true
                }
            }

            guard inScope else { continue }
            guard seenIDs.insert(item.id).inserted else { continue }
            if let windowID = item.windowID, !seenWindowIDs.insert(windowID).inserted {
                continue
            }
            result.append(item)
        }

        return result
    }

    /// Filters and ranks windows in MRU order.
    public static func filterAndRank(
        _ items: [SwitcherWindowItem],
        configuration: WindowSwitcherConfiguration,
        activeDisplayID: UInt32? = nil,
        mruTracker: WindowMRUTracker,
        ownBundleIdentifier: String? = dieuthynoBundleIdentifier
    ) -> [SwitcherWindowItem] {
        let filtered = filter(
            items,
            configuration: configuration,
            activeDisplayID: activeDisplayID,
            ownBundleIdentifier: ownBundleIdentifier
        )
        return mruTracker.rank(filtered)
    }

    /// Evaluates whether a pressed key + modifier chord matches `trigger` (forward) or `Shift + trigger` (reverse).
    public static func matchTrigger(
        keyCode: UInt32,
        modifiers: GlobalHotkey.Modifiers,
        trigger: GlobalHotkey
    ) -> (matched: Bool, reverse: Bool) {
        guard keyCode == trigger.keyCode else {
            return (false, false)
        }
        if modifiers == trigger.modifiers {
            return (true, false)
        }
        if !trigger.modifiers.contains(.shift),
           modifiers == trigger.modifiers.union(.shift) {
            return (true, true)
        }
        return (false, false)
    }

    /// Returns `true` when any hold modifier required by `trigger`
    /// is no longer pressed in `currentModifiers`.
    ///
    /// Uses primary modifiers (`⌘`, `⌥`, `⌃`) when present, falling back to `.shift`
    /// when `trigger` only includes `.shift`.
    public static func areHoldModifiersReleased(
        currentModifiers: GlobalHotkey.Modifiers,
        trigger: GlobalHotkey
    ) -> Bool {
        let primary = trigger.modifiers.intersection([.command, .option, .control])
        let required = primary.isEmpty ? trigger.modifiers.intersection([.shift]) : primary
        guard !required.isEmpty else {
            return false
        }
        return !required.isSubset(of: currentModifiers)
    }
}

/// Deterministic selection state machine for an active Window Switcher HUD session.
public struct WindowSwitcherSession: Equatable, Sendable {
    public private(set) var isOpen: Bool = false
    public private(set) var items: [SwitcherWindowItem] = []
    public private(set) var selectedIndex: Int = 0

    public init() {}

    public var selectedItem: SwitcherWindowItem? {
        guard isOpen, items.indices.contains(selectedIndex) else {
            return nil
        }
        return items[selectedIndex]
    }

    /// Opens the switcher session with `items`.
    ///
    /// When `selectNext` is `true` and at least two windows are present, index `1` is auto-selected
    /// so a quick `⌥Tab` swaps immediately to the previous window. When `reverse` is `true` and
    /// at least two windows are present, the last window is selected.
    public mutating func open(
        with items: [SwitcherWindowItem],
        selectNext: Bool = true,
        reverse: Bool = false
    ) {
        guard !items.isEmpty else {
            self.items = []
            self.selectedIndex = 0
            self.isOpen = false
            return
        }

        self.items = items
        self.isOpen = true

        if items.count >= 2 {
            if reverse {
                self.selectedIndex = items.count - 1
            } else if selectNext {
                self.selectedIndex = 1
            } else {
                self.selectedIndex = 0
            }
        } else {
            self.selectedIndex = 0
        }
    }

    public mutating func selectNext() {
        guard isOpen, !items.isEmpty else { return }
        selectedIndex = (selectedIndex + 1) % items.count
    }

    public mutating func selectPrevious() {
        guard isOpen, !items.isEmpty else { return }
        selectedIndex = (selectedIndex - 1 + items.count) % items.count
    }

    public mutating func select(index: Int) {
        guard isOpen, items.indices.contains(index) else { return }
        selectedIndex = index
    }

    /// Moves selection by `delta` (for grid row up/down navigation), clamping cleanly within bounds.
    public mutating func moveSelection(by delta: Int) {
        guard isOpen, !items.isEmpty else { return }
        let target = selectedIndex + delta
        if target < 0 {
            selectedIndex = 0
        } else if target >= items.count {
            selectedIndex = items.count - 1
        } else {
            selectedIndex = target
        }
    }

    /// Removes the window with `id` while keeping `selectedIndex` valid and stable.
    /// Closes the session automatically if no windows remain.
    public mutating func removeItem(id: String) {
        guard let removedIndex = items.firstIndex(where: { $0.id == id }) else {
            return
        }
        items.remove(at: removedIndex)

        guard !items.isEmpty else {
            selectedIndex = 0
            isOpen = false
            return
        }

        if removedIndex < selectedIndex {
            selectedIndex -= 1
        } else if selectedIndex >= items.count {
            selectedIndex = items.count - 1
        }
    }

    /// Removes all windows belonging to `pid` while preserving selection stability.
    public mutating func removeItems(pid: Int32) {
        let previousSelectedID = selectedItem?.id
        let previousIndex = selectedIndex
        items.removeAll { $0.pid == pid }

        guard !items.isEmpty else {
            selectedIndex = 0
            isOpen = false
            return
        }

        if let previousSelectedID,
           let preservedIndex = items.firstIndex(where: { $0.id == previousSelectedID }) {
            selectedIndex = preservedIndex
        } else {
            selectedIndex = min(previousIndex, items.count - 1)
        }
    }

    /// Replaces an existing item matching `updated.id` in place.
    public mutating func updateItem(_ updated: SwitcherWindowItem) {
        guard let idx = items.firstIndex(where: { $0.id == updated.id }) else {
            return
        }
        items[idx] = updated
    }

    public mutating func close() {
        isOpen = false
        items = []
        selectedIndex = 0
    }
}
