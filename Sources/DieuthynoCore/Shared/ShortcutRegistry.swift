import Foundation
import Observation

/// Unified global shortcut registry providing real-time conflict detection across
/// `GlobalHotkeyManager`, `WindowSnapHotkeyRouter`, and Notch's `KeyboardShortcuts`.
@MainActor
@Observable
public final class ShortcutRegistry {
    public struct BindingEntry: Equatable, Identifiable, Sendable {
        public let id: String
        public let ownerName: String
        public let actionName: String
        public let shortcut: GlobalHotkey

        public init(id: String, ownerName: String, actionName: String, shortcut: GlobalHotkey) {
            self.id = id
            self.ownerName = ownerName
            self.actionName = actionName
            self.shortcut = shortcut
        }
    }

    public static let shared = ShortcutRegistry()

    public private(set) var bindings: [String: BindingEntry] = [:]

    public init() {}

    /// Registers or updates a named global shortcut binding. Pass `nil` to clear it.
    public func setBinding(
        id: String,
        ownerName: String,
        actionName: String,
        shortcut: GlobalHotkey?
    ) {
        guard let shortcut, shortcut.isValidGlobalShortcut else {
            bindings.removeValue(forKey: id)
            return
        }
        bindings[id] = BindingEntry(
            id: id,
            ownerName: ownerName,
            actionName: actionName,
            shortcut: shortcut
        )
    }

    public func removeBinding(id: String) {
        bindings.removeValue(forKey: id)
    }

    public func removeBindings(withPrefix prefix: String) {
        bindings = bindings.filter { !$0.key.hasPrefix(prefix) }
    }

    /// Returns every registered binding that collides with `shortcut`, excluding `excludingID`.
    public func conflicts(for shortcut: GlobalHotkey?, excluding excludingID: String? = nil) -> [BindingEntry] {
        guard let shortcut, shortcut.isValidGlobalShortcut else { return [] }
        return bindings.values
            .filter { entry in
                entry.id != excludingID && entry.shortcut == shortcut
            }
            .sorted {
                if $0.ownerName != $1.ownerName { return $0.ownerName < $1.ownerName }
                return $0.actionName < $1.actionName
            }
    }

    /// Returns a user-facing warning message if `shortcut` collides with another registered dieuthyno binding.
    public func conflictWarningMessage(for shortcut: GlobalHotkey?, excluding excludingID: String? = nil) -> String? {
        let matches = conflicts(for: shortcut, excluding: excludingID)
        guard !matches.isEmpty else { return nil }
        let descriptions = matches.map { "\($0.ownerName) (\($0.actionName))" }
        if descriptions.count == 1 {
            return "Conflicts with \(descriptions[0])."
        }
        return "Conflicts with \(descriptions.joined(separator: ", "))."
    }
}
