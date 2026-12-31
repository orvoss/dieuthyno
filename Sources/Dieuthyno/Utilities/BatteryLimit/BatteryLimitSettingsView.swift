import DieuthynoCore
import SwiftUI

public struct BatteryLimitSettingsView: View {
    @Bindable var utility: BatteryLimitUtility

    public init(utility: BatteryLimitUtility) {
        self.utility = utility
    }

    public var body: some View {
        Form {
            UtilitySettingsHeader(
                title: utility.descriptor.name,
                subtitle: utility.statusLine,
                symbolName: utility.descriptor.symbolName,
                tint: headerTint,
                isEnabled: utility.snapshot.hasBattery ? $utility.isEnabled : nil
            )

            UtilityMenuBarPinSection(utilityID: utility.id, utilityName: utility.descriptor.name)

            if !utility.snapshot.hasBattery {
                SettingsGroup("Hardware") {
                    Text("This Mac does not have an internal battery. Charge Limit is available on MacBook laptops.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                SettingsGroup("Global Shortcut") {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Toggle Charge Limit")
                            Text("Enable or pause charge limiting from anywhere on macOS.")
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

                SettingsGroup("Charge Limit") {
                    VStack(alignment: .leading, spacing: 8) {
                        LabeledSliderRow(
                            "Maximum Charge Level",
                            valueText: "\(utility.configuration.limitPercent)%",
                            value: Binding(
                                get: { Double(utility.configuration.limitPercent) },
                                set: { utility.setLimitPercent(Int($0.rounded())) }
                            ),
                            in: Double(BatteryLimitConfiguration.minLimitPercent)...Double(BatteryLimitConfiguration.maxLimitPercent),
                            step: 1
                        )

                        HStack(spacing: 8) {
                            ForEach(BatteryLimitConfiguration.presetLimits, id: \.self) { preset in
                                Button("\(preset)%") {
                                    utility.setLimitPercent(preset)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .tint(utility.configuration.limitPercent == preset ? .accentColor : nil)
                            }
                            Spacer()
                            Button("Reset to Defaults") {
                                utility.setLimitPercent(BatteryLimitConfiguration.defaultLimitPercent)
                            }
                            .buttonStyle(.link)
                            .font(.caption)
                            .disabled(utility.configuration.limitPercent == BatteryLimitConfiguration.defaultLimitPercent)
                        }

                        Text("When plugged in, dieuthyno pauses charging at \(utility.configuration.limitPercent)% while keeping your Mac running on AC wall power.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if utility.enforcesHardwareTarget {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("Resume Charging Hysteresis")
                                Spacer()
                                Text("Managed by macOS")
                                    .foregroundStyle(.secondary)
                            }
                            Text("macOS firmware / PowerUI manages the charge target directly on this Mac.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Picker(
                            "Resume Charging Hysteresis",
                            selection: Binding(
                                get: { utility.configuration.resumeDeltaPercent },
                                set: { utility.setResumeDeltaPercent($0) }
                            )
                        ) {
                            Text("1% below limit").tag(1)
                            Text("2% below limit (Recommended)").tag(2)
                            Text("3% below limit").tag(3)
                            Text("5% below limit").tag(5)
                        }
                        Text("Charging resumes only if the battery drops to \(utility.configuration.resumeThresholdPercent)% or lower, preventing micro-charging cycles.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Toggle(
                        "Restore Normal Charging When dieuthyno Quits",
                        isOn: $utility.configuration.restoreChargingOnQuit
                    )
                    Text("Safely re-enables full charging on quit so your Mac is never left unable to charge.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                SettingsGroup("Hardware Control Helper") {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("SMC Helper Status")
                            Text(helperStatusSummary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        if utility.isHelperInstalled && !utility.helperNeedsUpdate {
                            Button("Reinstall") {
                                utility.installHelper()
                            }
                            .controlSize(.small)
                            .disabled(utility.isBusyWithHelper)

                            Button("Remove", role: .destructive) {
                                utility.uninstallHelper()
                            }
                            .controlSize(.small)
                            .disabled(utility.isBusyWithHelper)
                        } else {
                            Button(utility.isBusyWithHelper ? "Installing…" : (utility.helperNeedsUpdate ? "Update Helper" : "Install Helper")) {
                                utility.installHelper()
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(utility.isBusyWithHelper)
                        }
                    }

                    if let backend = utility.backendDisplayName {
                        HStack {
                            Text("Charge Control Backend")
                            Spacer()
                            Text(backend)
                                .font(.system(.body, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    }

                    if let error = utility.lastErrorMessage {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                            Text(error)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    HStack {
                        Text("macOS Native Battery Settings")
                        Spacer()
                        Button("Open Battery Settings…") {
                            utility.openBatterySettings()
                        }
                        .controlSize(.small)
                    }

                    Text("Installs a root-owned helper at /Library/PrivilegedHelperTools/com.orvoss.dieuthyno-smc with a restricted sudoers rule limited solely to pausing and resuming battery charging.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            utility.refreshPermissions()
        }
    }

    private var helperStatusSummary: String {
        if utility.isFirmwareBlocked {
            return "Blocked by macOS firmware"
        }
        if utility.isHelperInstalled {
            if utility.helperNeedsUpdate {
                return "Installed (update required)"
            }
            return "Installed at /Library/PrivilegedHelperTools/com.orvoss.dieuthyno-smc"
        }
        return "Not installed — required for SMC charge control"
    }

    private var headerTint: Color {
        switch utility.healthState {
        case .active:
            return utility.isTopUpActive ? .blue : .green
        case .needsPermission, .error:
            return .orange
        case .disabled:
            return .secondary
        }
    }
}
