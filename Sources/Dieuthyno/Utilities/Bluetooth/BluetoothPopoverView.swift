import DieuthynoCore
import SwiftUI

public struct BluetoothPopoverView: View {
    @Bindable var utility: BluetoothUtility
    let openSettings: () -> Void

    @State private var searchQuery: String = ""

    public init(utility: BluetoothUtility, openSettings: @escaping () -> Void) {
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
            headerAccessory: {
                if utility.isEnabled && !utility.snapshot.authorization.needsUserPermissionSettings {
                    refreshButton
                }
            },
            content: {
                popoverContent
            },
            footerLeading: {
                Button("Bluetooth Settings…") {
                    utility.openBluetoothSettings()
                }
                .buttonStyle(.link)
                .font(.system(size: 11.5, weight: .medium))
            }
        )
        .onAppear {
            utility.setPopoverVisible(true)
        }
        .onDisappear {
            utility.setPopoverVisible(false)
        }
    }

    @ViewBuilder
    private var popoverContent: some View {
        if !utility.isEnabled {
            disabledCard
        } else if utility.snapshot.authorization.needsUserPermissionSettings {
            permissionCard
        } else if !utility.snapshot.isHardwareAvailable {
            unavailableCard
        } else {
            VStack(alignment: .leading, spacing: 11) {
                powerToggleBar

                if let message = utility.lastActionMessage {
                    feedbackBanner(message)
                }

                if utility.snapshot.isPoweredOn {
                    devicesSection
                } else {
                    poweredOffCard
                }
            }
        }
    }

    // MARK: - Header

    private var refreshButton: some View {
        Button {
            utility.refreshStatus(allowAuthorizationPrompt: true)
        } label: {
            Group {
                if utility.isPowerBusy {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.75)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12, weight: .medium))
                }
            }
            .frame(width: 22, height: 22)
        }
        .buttonStyle(.borderless)
        .disabled(utility.isPowerBusy)
        .help("Refresh Bluetooth devices and battery levels")
    }

    // MARK: - State Cards

    private var disabledCard: some View {
        DieuthynoCard(horizontalPadding: 10, verticalPadding: 10) {
            Text("Turn on Bluetooth above to toggle radio power, connect or disconnect paired devices, and view AirPods and accessory battery levels.")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var permissionCard: some View {
        DieuthynoBanner(tint: .orange) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.orange)
                    Text("Bluetooth Permission Required")
                        .font(.system(size: 12, weight: .semibold))
                }

                Text("Allow dieuthyno in System Settings → Privacy & Security → Bluetooth to list paired devices and manage connections.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Button("Open Bluetooth Privacy Settings…") {
                    utility.openBluetoothPrivacySettings()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
    }

    private var unavailableCard: some View {
        DieuthynoCard(horizontalPadding: 10, verticalPadding: 10) {
            Text("No Bluetooth hardware controller was detected on this Mac.")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var poweredOffCard: some View {
        DieuthynoCard(horizontalPadding: 10, verticalPadding: 10) {
            Text("Bluetooth is turned off. Turn it back on above to reconnect your paired devices.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Power Control Bar

    private var powerToggleBar: some View {
        Button {
            utility.togglePower(notifyHUD: false)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: utility.snapshot.isPoweredOn ? "power.circle.fill" : "power.circle")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(utility.snapshot.isPoweredOn ? Color.blue : Color.secondary)

                Text(utility.snapshot.isPoweredOn ? "Bluetooth On" : "Turn On Bluetooth")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary)

                Spacer()

                if utility.isPowerBusy {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.75)
                } else if let shortcut = utility.configuration.togglePowerShortcut {
                    Text(shortcut.displayString)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                } else {
                    Text(utility.snapshot.isPoweredOn ? "Turn Off" : "Off")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(utility.snapshot.isPoweredOn ? Color.blue.opacity(0.13) : Color.primary.opacity(0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(
                        utility.snapshot.isPoweredOn ? Color.blue.opacity(0.35) : Color.primary.opacity(0.08),
                        lineWidth: 1
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(utility.isPowerBusy)
    }

    // MARK: - Devices Section

    private var devicesSection: some View {
        let connected = filteredDevices(utility.snapshot.connectedDevices)
        let disconnected = utility.configuration.showDisconnectedDevices
            ? filteredDevices(utility.snapshot.disconnectedDevices)
            : []

        return VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("Devices (\(utility.snapshot.connectedCount) connected)")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)

                Spacer()

                if !utility.snapshot.disconnectedDevices.isEmpty {
                    Button {
                        utility.configuration.showDisconnectedDevices.toggle()
                    } label: {
                        Text(utility.configuration.showDisconnectedDevices ? "Hide Paired" : "Show Paired")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .buttonStyle(.link)
                }
            }

            if utility.snapshot.devices.count > 6 {
                TextField("Filter devices…", text: $searchQuery)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
            }

            if connected.isEmpty && disconnected.isEmpty {
                Text(emptyDevicesMessage)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .center)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        if !connected.isEmpty {
                            ForEach(connected) { device in
                                deviceRow(device)
                            }
                        }

                        if !connected.isEmpty && !disconnected.isEmpty {
                            Text("Paired")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .padding(.top, 4)
                                .padding(.leading, 2)
                        }

                        if !disconnected.isEmpty {
                            ForEach(disconnected) { device in
                                deviceRow(device)
                            }
                        }
                    }
                }
                .frame(maxHeight: 224)
            }
        }
    }

    private func deviceRow(_ device: BluetoothDeviceInfo) -> some View {
        let isBusy = utility.busyDeviceAddresses.contains(device.address)
        let isPinnedForMenuBar = utility.configuration.pinnedDeviceAddress == device.address
        let isLowBattery = device.battery?.isLow(threshold: utility.configuration.lowBatteryWarningThreshold) ?? false

        return HStack(spacing: 8) {
            ZStack {
                Circle()
                    .fill(device.isConnected ? Color.blue.opacity(0.16) : Color.primary.opacity(0.06))
                    .frame(width: 26, height: 26)
                Image(systemName: device.category.symbolName)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(device.isConnected ? Color.blue : Color.secondary)
            }

            Button {
                utility.toggleDeviceConnection(device)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(device.name)
                        .font(.system(size: 11.5, weight: device.isConnected ? .semibold : .regular))
                        .foregroundStyle(device.isConnected ? Color.primary : Color.secondary)
                        .lineLimit(1)

                    if let battery = device.battery, let summary = battery.compactSummary {
                        HStack(spacing: 4) {
                            Image(systemName: battery.batterySymbolName)
                                .font(.system(size: 10))
                                .foregroundStyle(isLowBattery ? Color.orange : Color.green)
                            Text(summary)
                                .font(.system(size: 10, weight: .medium, design: .monospaced))
                                .foregroundStyle(isLowBattery ? Color.orange : Color.secondary)
                                .lineLimit(1)
                        }
                    } else {
                        Text(device.isConnected ? "Connected" : device.category.displayName)
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isBusy)
            .help(device.isConnected ? "Click to disconnect \(device.name)" : "Click to connect \(device.name)")

            if device.isConnected && device.battery?.primaryPercent != nil {
                Button {
                    utility.togglePinnedBatteryDevice(device)
                } label: {
                    Image(systemName: isPinnedForMenuBar ? "pin.fill" : "pin")
                        .font(.system(size: 9.5))
                        .foregroundStyle(isPinnedForMenuBar ? Color.accentColor : Color.secondary.opacity(0.65))
                }
                .buttonStyle(.plain)
                .help(isPinnedForMenuBar ? "Unpin from menu bar battery readout" : "Pin this device for menu bar battery readout")
            }

            if isBusy {
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.7)
                    .frame(width: 24)
            } else {
                Button {
                    utility.toggleDeviceConnection(device)
                } label: {
                    Text(device.isConnected ? "Disconnect" : "Connect")
                        .font(.system(size: 10, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(device.isConnected ? Color.blue.opacity(0.08) : Color.primary.opacity(0.04))
        )
    }

    // MARK: - Banner & Footer

    private func feedbackBanner(_ text: String) -> some View {
        DieuthynoCard(horizontalPadding: 8, verticalPadding: 5, cornerRadius: 7, fill: DieuthynoSurface.elevatedFill) {
            HStack(spacing: 6) {
                Image(systemName: "info.circle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Text(text)
                    .font(.system(size: 11))
                    .lineLimit(2)
            }
        }
    }

    // MARK: - Helpers

    private func filteredDevices(_ devices: [BluetoothDeviceInfo]) -> [BluetoothDeviceInfo] {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return devices }
        return devices.filter { device in
            device.name.lowercased().contains(query)
                || device.category.displayName.lowercased().contains(query)
                || device.address.lowercased().contains(query)
        }
    }

    private var emptyDevicesMessage: String {
        if !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "No devices match \"\(searchQuery)\"."
        }
        if !utility.configuration.showDisconnectedDevices && !utility.snapshot.disconnectedDevices.isEmpty {
            return "No devices connected. Click Show Paired to connect one."
        }
        return "No paired Bluetooth devices found."
    }

    private var iconTint: Color {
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
