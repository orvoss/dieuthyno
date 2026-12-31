//
//  ShortcutsSettingsTab.swift
//  boringNotch
//

import DieuthynoCore
import SwiftUI

struct Shortcuts: View {
    var body: some View {
        Form {
            Section {
                NotchShortcutRows()
            } header: {
                SettingsSectionTitle("Notch")
            } footer: {
                Text(
                    "Sneak Peek shows the media title and artist under the notch for a few seconds."
                )
                .multilineTextAlignment(.trailing)
                .foregroundStyle(.secondary)
                .font(.caption)
            }
        }
        .navigationTitle("Shortcuts")
    }
}

/// Every Notch shortcut, for the Notch Shortcuts tab and dieuthyno's app-wide Shortcuts page.
public struct NotchShortcutRows: View {
    public init() {}

    public var body: some View {
        NotchShortcutRecorder("Toggle Notch Open", name: .toggleNotchOpen)
        NotchShortcutRecorder("Toggle Sneak Peek", name: .toggleSneakPeek)
        NotchShortcutRecorder("Open Calendar", name: .openCalendar)
        NotchShortcutRecorder("Open Clipboard", name: .clipboardHistoryPanel)
        NotchShortcutRecorder("Open AI Usage", name: .openAIUsage)
        NotchShortcutRecorder("Open omnia in Notch", name: .openOmniaNotch)
        NotchShortcutRecorder("Open Proton Pass", name: .openProtonPass)
    }
}
