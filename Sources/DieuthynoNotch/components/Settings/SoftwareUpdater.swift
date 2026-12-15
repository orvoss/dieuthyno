//
//  SoftwareUpdater.swift
//  DieuthynoNotch
//
//  Surfaces dieuthyno's unified AppUpdateManager inside the Notch About tab.
//

import Defaults
import SwiftUI

struct CheckForUpdatesView: View {
    @ObservedObject private var hostActions = NotchHostActions.shared
    private let openSettingsOnAction: Bool

    init(openSettingsOnAction: Bool = false) {
        self.openSettingsOnAction = openSettingsOnAction
    }

    private var buttonTitle: String {
        let update = hostActions.updateSnapshot
        if update.isDownloading {
            return "Downloading Update (\(Int((update.downloadProgress * 100).rounded()))%)…"
        }
        if update.isInstalling {
            return "Installing Update…"
        }
        if update.isChecking {
            return "Checking for Updates…"
        }
        if update.hasUpdate, let shortSha = update.shortSha, !shortSha.isEmpty {
            return "Install Update (\(shortSha))…"
        }
        return "Check for Updates…"
    }

    var body: some View {
        let update = hostActions.updateSnapshot
        Button(buttonTitle) {
            if openSettingsOnAction {
                DispatchQueue.main.async {
                    SettingsWindowController.shared.showWindow(tab: .about)
                }
            }
            if update.hasUpdate {
                hostActions.downloadAndInstallUpdate?()
            } else {
                hostActions.checkForUpdates?()
            }
        }
        .disabled(update.isChecking || update.isBusy)
    }
}

struct UpdaterSettingsView: View {
    @ObservedObject private var hostActions = NotchHostActions.shared

    init() {}

    var body: some View {
        let update = hostActions.updateSnapshot
        Section {
            Toggle(
                "Automatically check for dieuthyno updates",
                isOn: Binding(
                    get: { hostActions.autoCheckUpdatesEnabled },
                    set: { hostActions.setAutoCheckUpdatesEnabled?($0) }
                )
            )

            HStack {
                Text("Installed build")
                Spacer()
                Text(update.installedBuildLabel.isEmpty ? "Local build" : update.installedBuildLabel)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            HStack {
                Text("Update status")
                Spacer()
                if update.isChecking {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Text(update.statusText)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(update.hasUpdate ? .green : (update.errorMessage != nil ? .red : .secondary))
                        .lineLimit(2)
                        .multilineTextAlignment(.trailing)
                }
            }

            if update.isDownloading {
                ProgressView(value: update.downloadProgress)
                    .progressViewStyle(.linear)
            }

            if update.hasUpdate {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        if let shortSha = update.shortSha, !shortSha.isEmpty {
                            Text(shortSha)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        if !update.title.isEmpty {
                            Text(update.title)
                                .font(.caption)
                                .lineLimit(2)
                        }
                        Spacer(minLength: 0)
                        if let size = update.formattedSize {
                            Text(size)
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    }

                    ForEach(Array(update.noteLines.prefix(4).enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .padding(.vertical, 2)
            }

            HStack {
                if update.isDownloading {
                    Button("Cancel") {
                        hostActions.cancelUpdate?()
                    }
                } else if update.hasUpdate {
                    Button("Update & Relaunch") {
                        hostActions.downloadAndInstallUpdate?()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(update.isInstalling)

                    Button("Check Again") {
                        hostActions.checkForUpdates?()
                    }
                    .disabled(update.isChecking || update.isBusy)
                } else {
                    Button("Check Now") {
                        hostActions.checkForUpdates?()
                    }
                    .disabled(update.isChecking || update.isBusy)
                }

                Spacer()

                if update.shortSha != nil {
                    Button("Release Notes") {
                        hostActions.openReleasePage?()
                    }
                }
            }
        } header: {
            Text("Software Updates (orvoss/dieuthyno)")
        } footer: {
            Text("Notch is built into dieuthyno and updates automatically through orvoss/dieuthyno releases.")
        }
    }
}
