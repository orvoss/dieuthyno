import Carbon.HIToolbox
import DieuthynoCore
import KeyboardShortcuts
import SwiftUI

/// Settings row that records a Notch shortcut with dieuthyno's own recorder control.
///
/// Don't use `KeyboardShortcuts.Recorder` instead: it loads its text from a SwiftPM resource bundle
/// that is only looked up at the root of the `.app`, where code signing doesn't allow extra files.
/// The packaged app doesn't have that bundle, so showing the package's recorder crashes it.
@MainActor
struct NotchShortcutRecorder: View {
    private let title: String
    private let name: KeyboardShortcuts.Name

    @State private var hotkey: GlobalHotkey?

    init(_ title: String, name: KeyboardShortcuts.Name) {
        self.title = title
        self.name = name
        self._hotkey = State(initialValue: Self.savedHotkey(for: name))
    }

    var body: some View {
        LabeledContent(title) {
            if let makeRecorder = NotchHostActions.shared.makeShortcutRecorder {
                makeRecorder(
                    Binding(
                        get: { hotkey },
                        set: { newValue in
                            KeyboardShortcuts.setShortcut(
                                newValue.map { KeyboardShortcuts.Shortcut(globalHotkey: $0) },
                                for: name
                            )
                            hotkey = newValue
                        }
                    ),
                    NotchController.registryPrefix + name.rawValue
                )
            } else {
                Text(hotkey?.displayString ?? "None")
                    .foregroundStyle(.secondary)
            }
        }
        .onReceive(
            NotificationCenter.default.publisher(for: NotchController.shortcutChangeNotification)
                .receive(on: RunLoop.main)
        ) { _ in
            hotkey = Self.savedHotkey(for: name)
        }
    }

    private static func savedHotkey(for name: KeyboardShortcuts.Name) -> GlobalHotkey? {
        KeyboardShortcuts.getShortcut(for: name).map { GlobalHotkey(notchShortcut: $0) }
    }
}

extension GlobalHotkey {
    init(notchShortcut shortcut: KeyboardShortcuts.Shortcut) {
        var modifiers: GlobalHotkey.Modifiers = []
        let flags = shortcut.modifiers
        if flags.contains(.command) { modifiers.insert(.command) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.control) { modifiers.insert(.control) }
        if flags.contains(.shift) { modifiers.insert(.shift) }
        self.init(keyCode: UInt32(max(0, shortcut.carbonKeyCode)), modifiers: modifiers)
    }
}

extension KeyboardShortcuts.Shortcut {
    init(globalHotkey hotkey: GlobalHotkey) {
        var carbonModifiers = 0
        if hotkey.modifiers.contains(.command) { carbonModifiers |= cmdKey }
        if hotkey.modifiers.contains(.option) { carbonModifiers |= optionKey }
        if hotkey.modifiers.contains(.control) { carbonModifiers |= controlKey }
        if hotkey.modifiers.contains(.shift) { carbonModifiers |= shiftKey }
        self.init(carbonKeyCode: Int(hotkey.keyCode), carbonModifiers: carbonModifiers)
    }
}
