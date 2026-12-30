//
//  ShortcutsSettingsTab.swift
//  boringNotch
//

import SwiftUI

struct Shortcuts: View {
    var body: some View {
        Form {
            Section {
                NotchShortcutRecorder("Toggle Sneak Peek:", name: .toggleSneakPeek)
            } header: {
                Text("Media")
            } footer: {
                Text(
                    "Sneak Peek shows the media title and artist under the notch for a few seconds."
                )
                .multilineTextAlignment(.trailing)
                .foregroundStyle(.secondary)
                .font(.caption)
            }
            Section {
                NotchShortcutRecorder("Toggle Notch Open:", name: .toggleNotchOpen)
                NotchShortcutRecorder("Open Calendar:", name: .openCalendar)
                NotchShortcutRecorder("Open Clipboard:", name: .clipboardHistoryPanel)
                NotchShortcutRecorder("Open AI Usage:", name: .openAIUsage)
                NotchShortcutRecorder("Open omnia in Notch:", name: .openOmniaNotch)
                NotchShortcutRecorder("Open Proton Pass:", name: .openProtonPass)
            } header: {
                Text("Notch")
            }
        }
        .navigationTitle("Shortcuts")
    }
}
