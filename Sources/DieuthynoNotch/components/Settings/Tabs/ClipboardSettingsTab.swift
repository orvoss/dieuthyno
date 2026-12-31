//
//  ClipboardSettingsTab.swift
//  boringNotch
//

import Defaults
import DieuthynoCore
import SwiftUI

struct MaccySettings: View {
    @ObservedObject var manager = MaccyManager.shared
    @Default(.enableMaccyClipboard) var enableMaccyClipboard
    @Default(.maccyCustomDatabasePath) var customDatabasePath
    @Default(.maccyMaxItems) var maxItems
    @Default(.maccyPasteOnSelect) var pasteOnSelect
    @Default(.maccyCloseOnCopy) var closeOnCopy

    var body: some View {
        Form {
            Section {
                Defaults.Toggle(key: .enableMaccyClipboard) {
                    Text("Show Clipboard Tab in Notch")
                }

                Defaults.Toggle(key: .maccyCloseOnCopy) {
                    Text("Close Notch After Copying an Item")
                }

                Defaults.Toggle(key: .maccyPasteOnSelect) {
                    Text("Paste Automatically After Copying (Requires Accessibility)")
                }

                Picker("History Items to Load", selection: $maxItems) {
                    Text("50").tag(50)
                    Text("100").tag(100)
                    Text("150").tag(150)
                    Text("250").tag(250)
                    Text("500").tag(500)
                }
            } header: {
                SettingsSectionTitle("General")
            }

            Section {
                HStack {
                    Text("Detected Source")
                    Spacer()
                    Text(manager.detectedSource.displayName)
                        .foregroundStyle(manager.detectedSource == .notFound ? .secondary : .primary)
                }

                if let path = manager.detectedDatabasePath {
                    HStack {
                        Text("Database Path")
                        Spacer()
                        Text(path)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }

                TextField(
                    "Custom Storage.sqlite Path (Optional)",
                    text: $customDatabasePath,
                    prompt: Text("~/Library/Containers/org.p0deje.Maccy/Data/Library/Application Support/Maccy/Storage.sqlite")
                )
                .textFieldStyle(.roundedBorder)

                HStack {
                    Button("Locate Storage.sqlite…") {
                        manager.pickCustomDatabase()
                    }
                    Button("Refresh Now") {
                        manager.refresh(force: true)
                    }
                    if manager.permissionDeniedPath != nil {
                        Button("Open Full Disk Access") {
                            manager.openFullDiskAccessSettings()
                        }
                    }
                    Spacer()
                }
            } header: {
                SettingsSectionTitle("Maccy Database")
            } footer: {
                Text("Reads Maccy's SQLite database in read-only mode (supports both Mac App Store and direct/Homebrew installs).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                NotchShortcutRecorder("Open Clipboard", name: .clipboardHistoryPanel)
            } header: {
                SettingsSectionTitle("Keyboard Shortcut")
            }
        }
        .navigationTitle("Clipboard")
        .onAppear {
            manager.refresh(force: true)
        }
    }
}
