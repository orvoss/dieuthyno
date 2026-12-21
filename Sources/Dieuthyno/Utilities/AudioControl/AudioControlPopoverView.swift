import DieuthynoCore
import SwiftUI

public struct AudioControlPopoverView: View {
    @Bindable var utility: AudioControlUtility
    let openSettings: () -> Void

    public init(utility: AudioControlUtility, openSettings: @escaping () -> Void) {
        self.utility = utility
        self.openSettings = openSettings
    }

    public var body: some View {
        UtilityPopoverShell(
            title: utility.descriptor.name,
            subtitle: utility.statusLine,
            symbolName: utility.menuBarSymbolName,
            tint: iconTint,
            isEnabled: $utility.isEnabled,
            openSettings: openSettings,
            content: {
                popoverContent
            },
            footerLeading: {
                Text(footerSummary)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        )
    }

    @ViewBuilder
    private var popoverContent: some View {
        if utility.isEnabled {
            VStack(alignment: .leading, spacing: 11) {
                micMuteBar

                btLockRow

                if let notice = utility.lastGuardNotice {
                    Text(notice)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                Divider()
                    .opacity(0.6)

                deviceSection(
                    title: "Output",
                    devices: utility.outputDevices,
                    activeID: utility.defaultOutputID,
                    isInput: false
                ) { device in
                    utility.selectOutput(device)
                }

                Divider()
                    .opacity(0.6)

                deviceSection(
                    title: "Input",
                    devices: utility.inputDevices,
                    activeID: utility.defaultInputID,
                    isInput: true
                ) { device in
                    utility.selectInput(device)
                }
            }
        } else {
            DieuthynoCard(horizontalPadding: 10, verticalPadding: 10) {
                Text("Turn on Audio & Mic Lock to switch devices quickly, mute your microphone globally, and block Bluetooth mic hijacks.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var micMuteBar: some View {
        Button {
            utility.toggleMicMute(notifyHUD: false)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: utility.isMicMuted ? "mic.slash.fill" : "mic.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(utility.isMicMuted ? .red : .accentColor)

                Text(utility.isMicMuted ? "Microphone Muted" : "Mute Microphone")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(utility.isMicMuted ? .red : .primary)

                Spacer()

                if let shortcut = utility.configuration.micMuteShortcut {
                    Text(shortcut.displayString)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(utility.isMicMuted ? Color.red.opacity(0.14) : Color.primary.opacity(0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(
                        utility.isMicMuted ? Color.red.opacity(0.45) : Color.primary.opacity(0.08),
                        lineWidth: 1
                    )
            )
        }
        .buttonStyle(.plain)
        .disabled(utility.defaultInputID == nil)
    }

    private var btLockRow: some View {
        Toggle(isOn: $utility.configuration.preventBluetoothMicHijack) {
            HStack(spacing: 6) {
                Image(systemName: "lock.shield")
                    .font(.system(size: 11.5))
                    .foregroundStyle(utility.configuration.preventBluetoothMicHijack ? .green : .secondary)
                Text("Prevent Bluetooth Mic Hijack")
                    .font(.system(size: 11.5))
            }
        }
        .toggleStyle(.switch)
        .controlSize(.mini)
    }

    private func deviceSection(
        title: String,
        devices: [AudioDeviceInfo],
        activeID: UInt32?,
        isInput: Bool,
        onSelect: @escaping (AudioDeviceInfo) -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)

            if devices.isEmpty {
                Text("No \(title.lowercased()) devices detected")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 2)
            } else {
                deviceRowsList(devices: devices, activeID: activeID, isInput: isInput, onSelect: onSelect)
            }
        }
    }

    private func deviceRowsList(
        devices: [AudioDeviceInfo],
        activeID: UInt32?,
        isInput: Bool,
        onSelect: @escaping (AudioDeviceInfo) -> Void
    ) -> some View {
        VStack(spacing: 2) {
            ForEach(devices) { device in
                AudioDeviceRow(
                    device: device,
                    isActive: device.id == activeID,
                    isPreferredLock: isInput && utility.configuration.preferredInputDeviceUID == device.uid,
                    isInput: isInput,
                    action: {
                        onSelect(device)
                    }
                )
            }
        }
    }

    private var footerSummary: String {
        guard utility.isEnabled else { return "Off" }
        if let input = utility.activeInputDevice {
            return "Mic: \(input.name)"
        }
        return "Output & Input"
    }

    private var iconTint: Color {
        if !utility.isEnabled {
            return .secondary
        }
        if utility.isMicMuted {
            return .red
        }
        return utility.descriptor.category.tint
    }
}

private struct AudioDeviceRow: View {
    let device: AudioDeviceInfo
    let isActive: Bool
    let isPreferredLock: Bool
    let isInput: Bool
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: isInput ? device.transportType.inputSymbolName : device.transportType.outputSymbolName(isHeadphone: device.isHeadphoneOutput))
                    .font(.system(size: 11.5))
                    .foregroundStyle(isActive ? Color.accentColor : .secondary)
                    .frame(width: 16)

                Text(device.name)
                    .font(.system(size: 11.5, weight: isActive ? .semibold : .regular))
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 4)

                if isPreferredLock {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                        .help("Preferred locked microphone")
                }

                if isActive {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(Color.accentColor)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(
                        isActive
                            ? Color.accentColor.opacity(0.12)
                            : (isHovering ? Color.primary.opacity(0.06) : Color.clear)
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}
