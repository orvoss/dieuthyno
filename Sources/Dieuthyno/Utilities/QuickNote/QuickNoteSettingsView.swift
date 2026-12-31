import AppKit
import DieuthynoCore
import SwiftUI

public struct QuickNoteSettingsView: View {
    @Bindable var utility: QuickNoteUtility

    public init(utility: QuickNoteUtility) {
        self.utility = utility
    }

    public var body: some View {
        Form {
            headerSection
            UtilityMenuBarPinSection(utilityID: utility.id, utilityName: utility.descriptor.name)
            shortcutSection
            behaviorSection
            appearanceSection
            storageSection
        }
        .formStyle(.grouped)
        .onAppear {
            utility.refreshNoteSnapshot()
        }
    }

    // MARK: - Sections

    private var headerSection: some View {
        UtilitySettingsHeader(
            title: utility.descriptor.name,
            subtitle: utility.statusLine,
            symbolName: utility.descriptor.symbolName,
            tint: headerTint,
            isEnabled: $utility.isEnabled
        )
    }

    private var shortcutSection: some View {
        SettingsGroup("Global Shortcut") {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Open Quick Note")
                    Text("Press it again to save and close the note.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                HotkeyRecorderControl(
                    shortcut: Binding(
                        get: { utility.configuration.toggleShortcut },
                        set: { utility.setToggleShortcut($0) }
                    ),
                    excludingBindingID: utility.settingsShortcuts.first?.id
                )
            }

            if utility.hotkeyRegistrationFailed {
                Text("That shortcut could not be registered because another app or macOS already uses it.")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .disabled(!utility.isEnabled)
    }

    private var behaviorSection: some View {
        SettingsGroup("Behavior") {
            Toggle("Dismiss on Focus Loss", isOn: $utility.configuration.dismissOnBlur)
            Text("The note saves and disappears as soon as you click another app or window.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Toggle("Dismiss on Escape", isOn: $utility.configuration.dismissOnEscape)
            Text("Escape saves and closes the note, even while you are typing.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Toggle("Click Tile Opens Note Directly", isOn: $utility.configuration.openNoteOnTileClick)
            Text("Clicking the Quick Note tile or its pinned menu bar icon opens the note instead of this utility's controls. Right-click or Option-click still opens the controls.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .disabled(!utility.isEnabled)
    }

    private var appearanceSection: some View {
        SettingsGroup("Appearance") {
            LabeledSliderRow(
                "Font Size",
                valueText: "\(Int(utility.configuration.fontSize.rounded())) pt",
                value: $utility.configuration.fontSize,
                in: QuickNoteConfiguration.minFontSize...QuickNoteConfiguration.maxFontSize,
                step: 1
            )

            Toggle("Use Monospace Font", isOn: $utility.configuration.useMonospaceFont)

            Picker("Placement", selection: $utility.configuration.placement) {
                ForEach(QuickNotePlacement.allCases) { placement in
                    Text(placement.displayName).tag(placement)
                }
            }

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Panel Size")
                    Text("\(Int(utility.configuration.panelWidth.rounded())) × \(Int(utility.configuration.panelHeight.rounded())) pt. Drag the note's edges to resize it.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button("Reset to Defaults") {
                    utility.resetPanelSize()
                }
                .controlSize(.small)
                .disabled(isDefaultPanelSize)
            }
        }
        .disabled(!utility.isEnabled)
    }

    private var storageSection: some View {
        SettingsGroup("Storage") {
            VStack(alignment: .leading, spacing: 4) {
                Text("Note File")
                Text(utility.noteFileDisplayPath)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }

            HStack(spacing: 8) {
                Button("Reveal in Finder") {
                    utility.revealFileInFinder()
                }
                .controlSize(.small)

                Button("Choose File…") {
                    utility.chooseStorageFile()
                }
                .controlSize(.small)

                Button("Reset to Defaults") {
                    utility.resetStorageFileToDefault()
                }
                .controlSize(.small)
                .disabled(utility.isUsingDefaultFile)

                Spacer()
            }

            if let error = utility.lastSaveError {
                DieuthynoBanner {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text("Couldn't save the note: \(error)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Text("Your note is saved as plain text while you type and whenever it closes. Switching files loads the new file if it exists, or creates it from your current note.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Helpers

    private var isDefaultPanelSize: Bool {
        utility.configuration.panelWidth == QuickNoteConfiguration.defaultPanelWidth
            && utility.configuration.panelHeight == QuickNoteConfiguration.defaultPanelHeight
    }

    private var headerTint: Color {
        switch utility.healthState {
        case .active:
            return .yellow
        case .needsPermission, .error:
            return .orange
        case .disabled:
            return .secondary
        }
    }
}
