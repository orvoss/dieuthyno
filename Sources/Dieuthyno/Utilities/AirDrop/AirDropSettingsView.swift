import DieuthynoCore
import SwiftUI

public struct AirDropSettingsView: View {
    @Bindable var utility: AirDropUtility

    public init(utility: AirDropUtility) {
        self.utility = utility
    }

    public var body: some View {
        Form {
            headerSection
            UtilityMenuBarPinSection(utilityID: utility.id, utilityName: utility.descriptor.name) {
                Picker("Menu Bar Display", selection: $utility.configuration.menuBarStyle) {
                    ForEach(AirDropMenuBarStyle.allCases) { style in
                        Text(style.displayName).tag(style)
                    }
                }
                .disabled(!utility.isEnabled)
                Text("Applies when AirDrop is pinned to the macOS menu bar.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            shortcutsSection
            privacySection
            systemSection
        }
        .formStyle(.grouped)
        .onAppear {
            utility.refreshStatus()
        }
    }

    // MARK: - Sections

    private var headerSection: some View {
        UtilitySettingsHeader(
            title: utility.descriptor.name,
            subtitle: utility.statusLine,
            symbolName: utility.menuBarSymbolName,
            tint: headerTint,
            isEnabled: $utility.isEnabled
        )
    }

    private var privacySection: some View {
        SettingsGroup("Privacy & Auto-Revert") {
            Toggle(
                "Automatically Revert From Everyone",
                isOn: $utility.configuration.autoRevertEveryoneEnabled
            )
            Text("When you switch AirDrop to Everyone, automatically drop back to a safer discoverability level once the timer expires.")
                .font(.caption)
                .foregroundStyle(.secondary)

            if utility.configuration.autoRevertEveryoneEnabled {
                Picker("Revert After", selection: $utility.configuration.autoRevertMinutes) {
                    ForEach(AirDropConfiguration.supportedAutoRevertMinutes, id: \.self) { minutes in
                        Text(minutes == 60 ? "1 hour" : "\(minutes) minutes").tag(minutes)
                    }
                }

                Picker("Revert To", selection: $utility.configuration.autoRevertTargetMode) {
                    Text(AirDropDiscoverableMode.contactsOnly.displayName)
                        .tag(AirDropDiscoverableMode.contactsOnly)
                    Text(AirDropDiscoverableMode.off.displayName)
                        .tag(AirDropDiscoverableMode.off)
                }
            }

            Toggle(
                "Revert From Everyone on Sleep",
                isOn: $utility.configuration.revertEveryoneOnSleep
            )
            Text("Ensures your Mac does not wake up later still discoverable by Everyone.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .disabled(!utility.isEnabled)
    }

    private var shortcutsSection: some View {
        SettingsGroup("Global Shortcuts") {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Cycle Discoverability Mode")
                    Text("Switches between Off, Contacts Only, and Everyone from any app.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                HotkeyRecorderControl(
                    shortcut: Binding(
                        get: { utility.configuration.cycleModeShortcut },
                        set: { utility.setCycleModeShortcut($0) }
                    ),
                    excludingBindingID: utility.settingsShortcuts.first?.id
                )
            }

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Send Files via AirDrop…")
                    Text("Opens a file picker and hands selected files straight to the AirDrop sheet.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                HotkeyRecorderControl(
                    shortcut: Binding(
                        get: { utility.configuration.sendFilesShortcut },
                        set: { utility.setSendFilesShortcut($0) }
                    ),
                    excludingBindingID: utility.settingsShortcuts.last?.id
                )
            }

            if utility.hotkeyRegistrationFailed {
                Text("One of the configured shortcuts could not be registered because another app or macOS already uses it.")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .disabled(!utility.isEnabled)
    }

    private var systemSection: some View {
        SettingsGroup("System") {
            LabeledContent("Current Mode") {
                Text(utility.snapshot.mode.displayName)
                    .foregroundStyle(.secondary)
            }

            if let wifi = utility.snapshot.isWiFiPoweredOn {
                LabeledContent("Wi-Fi") {
                    Text(wifi ? "On" : "Off")
                        .foregroundStyle(wifi ? Color.secondary : Color.orange)
                }
            }

            if let bt = utility.snapshot.isBluetoothPoweredOn {
                LabeledContent("Bluetooth") {
                    Text(bt ? "On" : "Off")
                        .foregroundStyle(bt ? Color.secondary : Color.orange)
                }
            }

            HStack(spacing: 8) {
                Button("Open AirDrop in Finder") {
                    utility.openFinderAirDrop()
                }
                .controlSize(.small)

                Button("AirDrop & Handoff Settings…") {
                    utility.openAirDropSettings()
                }
                .controlSize(.small)

                Spacer()

                Button("Refresh Now") {
                    utility.refreshStatus()
                }
                .controlSize(.small)
                .disabled(!utility.isEnabled || utility.isBusy)
            }
        }
    }

    private var headerTint: Color {
        switch utility.healthState {
        case .disabled:
            return .secondary
        case .needsPermission, .error:
            return .orange
        case .active:
            switch utility.snapshot.mode {
            case .off: return .secondary
            case .contactsOnly: return .green
            case .everyone: return .blue
            }
        }
    }
}
