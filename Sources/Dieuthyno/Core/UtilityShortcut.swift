import DieuthynoCore
import SwiftUI

/// One editable global shortcut owned by a utility.
public struct UtilityShortcut: Identifiable {
    /// `ShortcutRegistry` binding ID, so a recorder never reports a conflict with itself.
    public let id: String
    public let title: String
    public let shortcut: Binding<GlobalHotkey?>
    /// `true` when macOS refused to register the shortcut, usually because another app uses it.
    public let registrationFailed: Bool
    public let allowClear: Bool

    public init(
        id: String,
        title: String,
        shortcut: Binding<GlobalHotkey?>,
        registrationFailed: Bool = false,
        allowClear: Bool = true
    ) {
        self.id = id
        self.title = title
        self.shortcut = shortcut
        self.registrationFailed = registrationFailed
        self.allowClear = allowClear
    }
}
