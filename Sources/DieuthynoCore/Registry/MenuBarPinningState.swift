import Foundation

/// Pure-Swift model for pinning individual utilities directly to the macOS menu bar.
/// Empty by default so dieuthyno keeps a single menu bar icon until the user toggles specific utilities on.
public struct MenuBarPinningState: Equatable, Codable, Sendable {
    public var isEnabled: Bool
    public var pinnedUtilityIDs: [String]

    public init(isEnabled: Bool = true, pinnedUtilityIDs: [String] = []) {
        self.isEnabled = isEnabled
        self.pinnedUtilityIDs = Self.deduplicated(pinnedUtilityIDs)
    }

    /// Migrates legacy persisted states where the old global switch was turned off,
    /// ensuring previously hidden pins don't unexpectedly appear while per-utility toggles work immediately.
    public func normalizedForPerUtilityToggles() -> MenuBarPinningState {
        guard isEnabled else {
            return MenuBarPinningState(isEnabled: true, pinnedUtilityIDs: [])
        }
        return MenuBarPinningState(isEnabled: true, pinnedUtilityIDs: pinnedUtilityIDs)
    }

    /// Returns whether `utilityID` is marked as pinned in user preferences, regardless of the global switch.
    public func isPinned(_ utilityID: String) -> Bool {
        pinnedUtilityIDs.contains(utilityID)
    }

    /// Returns whether `utilityID` should currently have its own menu bar status item.
    public func isEffectivelyPinned(_ utilityID: String) -> Bool {
        isEnabled && pinnedUtilityIDs.contains(utilityID)
    }

    /// Marks or unmarks `utilityID` as pinned while preserving existing pin order.
    public mutating func setPinned(_ pinned: Bool, for utilityID: String) {
        if pinned {
            if !pinnedUtilityIDs.contains(utilityID) {
                pinnedUtilityIDs.append(utilityID)
            }
        } else {
            pinnedUtilityIDs.removeAll { $0 == utilityID }
        }
    }

    /// Removes all utilities from the individual menu bar pin list.
    public mutating func unpinAll() {
        pinnedUtilityIDs.removeAll()
    }

    /// Toggles the pinned preference for `utilityID` and returns the new pinned state.
    @discardableResult
    public mutating func togglePinned(for utilityID: String) -> Bool {
        let next = !isPinned(utilityID)
        setPinned(next, for: utilityID)
        return next
    }

    /// Returns the ordered list of utility IDs that should currently be rendered in the menu bar,
    /// filtered to known registered IDs and preserving registration order.
    public func effectivePinnedIDs(registeredIDs: [String]) -> [String] {
        guard isEnabled else { return [] }
        let pinnedSet = Set(pinnedUtilityIDs)
        return registeredIDs.filter { pinnedSet.contains($0) }
    }

    private static func deduplicated(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for id in ids where seen.insert(id).inserted {
            result.append(id)
        }
        return result
    }
}
