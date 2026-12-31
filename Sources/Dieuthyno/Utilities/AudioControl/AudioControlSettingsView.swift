import DieuthynoCore
import SwiftUI

public struct AudioControlSettingsView: View {
    @Bindable var utility: AudioControlUtility

    public init(utility: AudioControlUtility) {
        self.utility = utility
    }

    public var body: some View {
        Form {
            headerSection
            bluetoothMicLockSection
            micMuteSection
            autoMuteGuardsSection
            menuBarSection
        }
        .formStyle(.grouped)
    }

    private var headerSection: some View {
        UtilitySettingsHeader(
            title: utility.descriptor.name,
            subtitle: utility.statusLine,
            symbolName: utility.menuBarSymbolName,
            tint: headerTint,
            isEnabled: $utility.isEnabled
        ) {
            Text("Uses CoreAudio property listeners with zero background polling and no extra macOS permissions.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var bluetoothMicLockSection: some View {
        SettingsGroup("Bluetooth Mic Hijack Prevention") {
            Toggle(
                "Prevent Bluetooth Headsets From Taking Over Microphone",
                isOn: $utility.configuration.preventBluetoothMicHijack
            )
            Text("Keeps AirPods and Bluetooth headphones in high-quality stereo output instead of dropping to low-bitrate SCO mono.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Picker(
                "Preferred Microphone",
                selection: Binding<String>(
                    get: { utility.configuration.preferredInputDeviceUID ?? "" },
                    set: { selectedUID in
                        if selectedUID.isEmpty {
                            utility.setPreferredInput(nil)
                        } else if let device = utility.inputDevices.first(where: { $0.uid == selectedUID }) {
                            utility.setPreferredInput(device)
                        }
                    }
                )
            ) {
                Text("Automatic (Built-in / USB Mic)").tag("")

                ForEach(nonBluetoothInputs) { device in
                    Text(device.name).tag(device.uid)
                }

                if let savedUID = utility.configuration.preferredInputDeviceUID,
                   !nonBluetoothInputs.contains(where: { $0.uid == savedUID }) {
                    Text("\(utility.configuration.preferredInputDeviceName ?? savedUID) (Disconnected)")
                        .tag(savedUID)
                }
            }

            if utility.configuration.preferredInputDeviceUID != nil {
                Toggle(
                    "Always Keep Preferred Microphone When Connected",
                    isOn: $utility.configuration.enforcePreferredInputWhenAvailable
                )
                Text("Automatically switches back to your preferred microphone whenever it is available, not only for Bluetooth devices.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .disabled(!utility.isEnabled)
    }

    private var nonBluetoothInputs: [AudioDeviceInfo] {
        utility.inputDevices.filter { !$0.transportType.isBluetooth }
    }

    private var micMuteSection: some View {
        SettingsGroup("Global Microphone Mute") {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Toggle Microphone Mute")
                    Text("Mute or unmute the active microphone from anywhere on macOS.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                HotkeyRecorderControl(
                    shortcut: $utility.configuration.micMuteShortcut,
                    excludingBindingID: utility.settingsShortcuts.first?.id
                )
            }

            if utility.hotkeyRegistrationFailed {
                Text("That shortcut is already in use by another app. Try a different combination.")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .disabled(!utility.isEnabled)
    }

    private var autoMuteGuardsSection: some View {
        SettingsGroup("Auto-Mute Guards") {
            Toggle(
                "Mute Output When Headphones Disconnect",
                isOn: $utility.configuration.muteOutputOnHeadphonesUnplug
            )
            Text("Automatically mutes built-in speakers if headphones or Bluetooth headsets disconnect, and unmutes them when headphones are back.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Toggle(
                "Mute Output on System Sleep",
                isOn: $utility.configuration.muteOutputOnSleep
            )
            Text("Mutes the built-in speakers right before your Mac sleeps so playback never blares on wake. Headphones and other outputs are left alone.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .disabled(!utility.isEnabled)
    }

    private var menuBarSection: some View {
        UtilityMenuBarPinSection(utilityID: utility.id, utilityName: utility.descriptor.name) {
            Toggle(
                "Show Muted Badge When Pinned",
                isOn: $utility.configuration.showStatusInMenuBarWhenPinned
            )
            .disabled(!utility.isEnabled)
            Text("Displays “Muted” alongside the pinned icon whenever your microphone is muted.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var headerTint: Color {
        if !utility.isEnabled { return .secondary }
        return utility.isMicMuted ? .red : .accentColor
    }
}
