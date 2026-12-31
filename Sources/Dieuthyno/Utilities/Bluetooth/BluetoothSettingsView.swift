import DieuthynoCore
import SwiftUI

public struct BluetoothSettingsView: View {
    @Bindable var utility: BluetoothUtility

    public init(utility: BluetoothUtility) {
        self.utility = utility
    }

    public var body: some View {
        Form {
            headerSection
            UtilityMenuBarPinSection(utilityID: utility.id, utilityName: utility.descriptor.name) {
                Picker("Menu Bar Display", selection: $utility.configuration.menuBarStyle) {
                    ForEach(BluetoothMenuBarStyle.allCases) { style in
                        Text(style.displayName).tag(style)
                    }
                }
                .disabled(!utility.isEnabled)
                Text("Shows icon only, connected device count, or live battery readout when Bluetooth is pinned to the menu bar.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            shortcutSection
            behaviorSection
            systemSection
        }
        .formStyle(.grouped)
        .onAppear {
            utility.refreshStatus(allowAuthorizationPrompt: false)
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

    private var behaviorSection: some View {
        SettingsGroup("Behavior") {
            Picker("Low Battery Warning", selection: $utility.configuration.lowBatteryWarningThreshold) {
                ForEach(BluetoothConfiguration.supportedLowBatteryThresholds, id: \.self) { threshold in
                    Text("\(threshold)%").tag(threshold)
                }
            }

            Toggle("Show Disconnected Paired Devices", isOn: $utility.configuration.showDisconnectedDevices)

            Toggle("Click Tile Toggles Bluetooth Power Directly", isOn: $utility.configuration.openDirectActionTogglesPower)
            Text("Clicking the Bluetooth tile or pinned icon toggles Bluetooth power immediately. Right-click or Option-click still opens the device list.")
                .font(.caption)
                .foregroundStyle(.secondary)

            if let pinnedAddress = utility.configuration.pinnedDeviceAddress {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Pinned Battery Device")
                        let name = utility.snapshot.devices.first(where: { $0.address == pinnedAddress })?.name
                            ?? pinnedAddress.uppercased()
                        Text(name)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Use Automatic") {
                        utility.configuration.pinnedDeviceAddress = nil
                    }
                    .controlSize(.small)
                }
            }
        }
        .disabled(!utility.isEnabled)
    }

    private var shortcutSection: some View {
        SettingsGroup("Global Shortcut") {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Toggle Bluetooth Power")
                    Text("Turns Bluetooth on or off from any app.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                HotkeyRecorderControl(
                    shortcut: Binding(
                        get: { utility.configuration.togglePowerShortcut },
                        set: { utility.setTogglePowerShortcut($0) }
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

    private var systemSection: some View {
        SettingsGroup("System & Privacy") {
            LabeledContent("Bluetooth Permission") {
                Text(utility.snapshot.authorization.displayLabel)
                    .foregroundStyle(utility.snapshot.authorization.needsUserPermissionSettings ? Color.orange : Color.secondary)
            }

            if let address = utility.snapshot.controllerAddress {
                LabeledContent("Controller Address") {
                    Text(address.uppercased())
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 8) {
                Button("Bluetooth Settings…") {
                    utility.openBluetoothSettings()
                }
                .controlSize(.small)

                Button("Privacy Settings…") {
                    utility.openBluetoothPrivacySettings()
                }
                .controlSize(.small)

                Spacer()

                Button("Refresh Now") {
                    utility.refreshStatus(allowAuthorizationPrompt: true)
                }
                .controlSize(.small)
                .disabled(!utility.isEnabled || utility.isPowerBusy)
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
            return utility.snapshot.isPoweredOn ? .blue : .secondary
        }
    }
}
