import Foundation

/// Pure helpers for the macOS 27.3+ System & App Protection Override indicator: the blue Live
/// Activity pill and the white fallback menu bar icon that `AXVisualSupportAgent` shows when the
/// Live Activity is hidden.
///
/// The approach follows Disbar (https://github.com/stuible/disbar, MIT):
/// - The Live Activity is hidden per app through the `APIUsageLiveActivityHiddenClients` list in
///   `com.apple.universalaccess`.
/// - The fallback icon is hidden by marking `AXVisualSupportAgent` as not allowed in Control
///   Center's `trackedApplications` list (System Settings › Menu Bar › Allow in the Menu Bar) and
///   setting its `NSStatusItem VisibleCC Item-0` preference to false.
///
/// These are undocumented macOS settings, so a macOS update can change them.
public enum ProtectionIndicatorPreferences {
    public static let agentBundleID = "com.apple.accessibility.AXVisualSupportAgent"
    public static let menuBarAgentBundleID = "com.apple.MenuBarAgent"
    public static let statusItemVisibilityKey = "NSStatusItem VisibleCC Item-0"

    public static let universalAccessDomain = "com.apple.universalaccess"
    public static let hiddenClientsKey = "APIUsageLiveActivityHiddenClients"
    public static let displayInUseStateKey = "DisplayInUseState"
    /// Posted after the hidden-clients list changes; `AXVisualSupportAgent` re-reads it.
    public static let hiddenClientsChangedNotification =
        "com.apple.accessibility.api-usage.live-activity-hidden-clients.changed"

    public static let trackedApplicationsKey = "trackedApplications"
    public static let controlCenterPreferencesRelativePath =
        "Library/Group Containers/group.com.apple.controlcenter/Library/Preferences"
    public static let controlCenterDomainFileName = "group.com.apple.controlcenter"
    public static let universalAccessRelativePath = "Library/Preferences/com.apple.universalaccess.plist"

    // MARK: - Live Activity clients

    /// Strips the `bundle:` / `path:` prefix macOS uses in `DisplayInUseState` identity keys.
    public static func normalizeIdentityKey(_ key: String) -> String {
        if key.hasPrefix("bundle:") {
            return String(key.dropFirst("bundle:".count))
        }
        if key.hasPrefix("path:") {
            return String(key.dropFirst("path:".count))
        }
        return key
    }

    /// Client IDs (bundle IDs or executable paths) of the apps listed in `DisplayInUseState`, in
    /// order and without duplicates. Unreadable data yields an empty list.
    public static func clientIDs(fromDisplayInUseState data: Data?) -> [String] {
        guard let data,
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)
                as? [String: Any],
              let entries = plist["clients"] as? [[String: Any]]
        else {
            return []
        }
        var seen = Set<String>()
        var result: [String] = []
        for entry in entries {
            guard let client = entry["client"] as? [String: Any],
                  let identityKey = client["identityKey"] as? String
            else { continue }
            let id = normalizeIdentityKey(identityKey)
            guard !id.isEmpty, seen.insert(id).inserted else { continue }
            result.append(id)
        }
        return result
    }

    /// The saved hidden-clients list. `nil` when it can't be trusted (unreadable domain, or the key
    /// holds something other than a list of strings): callers must never write back on `nil`, or
    /// other apps' choices would be lost. A missing key is an empty list.
    public static func hiddenClients(in domain: [String: Any]?) -> [String]? {
        guard let domain else { return nil }
        guard let value = domain[hiddenClientsKey] else { return [] }
        return value as? [String]
    }

    /// `current` with `ids` added (appended in order, no duplicates) or removed.
    public static func updatedHiddenClients(_ current: [String], ids: [String], hidden: Bool) -> [String] {
        var seen = Set<String>()
        let deduped = current.filter { seen.insert($0).inserted }
        if hidden {
            return deduped + ids.filter { seen.insert($0).inserted }
        }
        let removing = Set(ids)
        return deduped.filter { !removing.contains($0) }
    }

    // MARK: - Control Center trackedApplications

    /// Decodes the `trackedApplications` value: a binary plist holding a flat array of
    /// alternating key/value entries. `nil` when it isn't in that shape (e.g. a newer macOS format).
    public static func decodeTrackedApplications(_ data: Data) -> [Any]? {
        guard let entries = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [Any],
              entries.count.isMultiple(of: 2)
        else {
            return nil
        }
        return entries
    }

    public static func encodeTrackedApplications(_ entries: [Any]) -> Data? {
        try? PropertyListSerialization.data(fromPropertyList: entries, format: .binary, options: 0)
    }

    /// The bundle ID in a tracked-application key (`{"bundle": {"_0": "<id>"}}`).
    public static func trackedBundleID(fromKey key: Any) -> String? {
        guard let dict = key as? [String: Any],
              let bundle = dict["bundle"] as? [String: Any],
              let id = bundle["_0"] as? String
        else {
            return nil
        }
        return id
    }

    /// Index of the key for `bundleID`; its value is at `index + 1`.
    public static func trackedEntryIndex(_ entries: [Any], bundleID: String) -> Int? {
        stride(from: 0, to: entries.count - 1, by: 2).first { trackedBundleID(fromKey: entries[$0]) == bundleID }
    }

    /// `isAllowed` for `bundleID`, or `nil` when there's no entry (or it has no such field).
    public static func trackedIsAllowed(_ entries: [Any], bundleID: String) -> Bool? {
        guard let index = trackedEntryIndex(entries, bundleID: bundleID),
              let value = entries[index + 1] as? [String: Any]
        else {
            return nil
        }
        return value["isAllowed"] as? Bool
    }

    /// The key/value pair for `bundleID`, or an empty array when there's none (used as a backup).
    public static func trackedEntryPair(_ entries: [Any], bundleID: String) -> [Any] {
        guard let index = trackedEntryIndex(entries, bundleID: bundleID) else { return [] }
        return [entries[index], entries[index + 1]]
    }

    /// `entries` with `isAllowed` set for `bundleID`, keeping every other field. Adds a new entry at
    /// the front when there's none. `nil` if the existing value isn't a dictionary.
    public static func settingTrackedAllowed(_ entries: [Any], bundleID: String, allowed: Bool) -> [Any]? {
        var updated = entries
        if let index = trackedEntryIndex(entries, bundleID: bundleID) {
            guard var value = entries[index + 1] as? [String: Any] else { return nil }
            value["isAllowed"] = allowed
            updated[index + 1] = value
        } else {
            let key: [String: Any] = ["bundle": ["_0": bundleID]]
            let value: [String: Any] = ["isAllowed": allowed, "location": key, "menuItemLocations": [key]]
            updated.insert(contentsOf: [key, value], at: 0)
        }
        return updated
    }

    /// `entries` with the entry for `bundleID` replaced by a saved `pair` (or removed when `pair` is
    /// empty, meaning there was no entry originally). `nil` if `pair` isn't 0 or 2 items.
    public static func restoringTrackedEntry(_ entries: [Any], bundleID: String, pair: [Any]) -> [Any]? {
        guard pair.isEmpty || pair.count == 2 else { return nil }
        var updated = entries
        if let index = trackedEntryIndex(entries, bundleID: bundleID) {
            updated.replaceSubrange(index..<(index + 2), with: pair)
        } else if !pair.isEmpty {
            updated.insert(contentsOf: pair, at: 0)
        }
        return updated
    }
}
