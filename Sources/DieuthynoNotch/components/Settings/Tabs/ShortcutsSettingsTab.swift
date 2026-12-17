//
//  ShortcutsSettingsTab.swift
//  boringNotch
//

import KeyboardShortcuts
import SwiftUI

struct Shortcuts: View {
    var body: some View {
        Form {
            Section {
                KeyboardShortcuts.Recorder("Toggle Sneak Peek:", name: .toggleSneakPeek)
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
                KeyboardShortcuts.Recorder("Toggle Notch Open:", name: .toggleNotchOpen)
                KeyboardShortcuts.Recorder("Open Calendar:", name: .openCalendar)
                KeyboardShortcuts.Recorder("Open Clipboard:", name: .clipboardHistoryPanel)
                KeyboardShortcuts.Recorder("Open AI Usage:", name: .openAIUsage)
                KeyboardShortcuts.Recorder("Open omnia in Notch:", name: .openOmniaNotch)
                KeyboardShortcuts.Recorder("Open Proton Pass:", name: .openProtonPass)
            } header: {
                Text("Notch")
            }
        }
        .navigationTitle("Shortcuts")
    }
}
