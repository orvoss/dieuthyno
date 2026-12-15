import DieuthynoCore
import SwiftUI

public struct BatteryLimitPopoverView: View {
    @Bindable var utility: BatteryLimitUtility
    let openSettings: () -> Void

    public init(utility: BatteryLimitUtility, openSettings: @escaping () -> Void) {
        self.utility = utility
        self.openSettings = openSettings
    }

    public var body: some View {
        UtilityPopoverShell(
            title: utility.descriptor.name,
            subtitle: utility.statusLine,
            symbolName: utility.descriptor.symbolName,
            tint: iconTint,
            isEnabled: utility.snapshot.hasBattery ? $utility.isEnabled : nil,
            openSettings: openSettings,
            content: {
                VStack(alignment: .leading, spacing: DieuthynoMetrics.popoverSectionSpacing) {
                    statusBanner

                    if utility.snapshot.hasBattery {
                        Divider()
                            .opacity(0.6)

                        limitControls
                    }
                }
            },
            footerLeading: {
                if utility.snapshot.hasBattery {
                    Text(utility.enforcesHardwareTarget ? "Firmware-enforced limit" : "Resumes at \(utility.configuration.resumeThresholdPercent)%")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
        )
        .onAppear {
            utility.refreshPermissions()
        }
    }

    @ViewBuilder
    private var statusBanner: some View {
        if !utility.snapshot.hasBattery {
            DieuthynoCard(horizontalPadding: 10, verticalPadding: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "desktopcomputer")
                        .foregroundStyle(.secondary)
                        .font(.system(size: 12))
                    Text("No internal battery detected on this Mac.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            }
        } else if utility.isFirmwareBlocked {
            DieuthynoBanner(tint: .orange) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .font(.system(size: 12))
                        Text("Controlled by macOS")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    Text(utility.lastErrorMessage ?? "This Mac's firmware blocks direct SMC charge-limit writes.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Open Battery Settings") {
                        utility.openBatterySettings()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        } else if utility.isEnabled && (!utility.isHelperInstalled || utility.helperNeedsUpdate) {
            DieuthynoBanner(tint: .orange) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "lock.shield.fill")
                            .foregroundStyle(.orange)
                            .font(.system(size: 12))
                        Text(utility.helperNeedsUpdate ? "Update Battery Helper" : "One-Time Setup Required")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    Text("Install the small root-owned battery helper so dieuthyno can enforce your \(utility.configuration.limitPercent)% limit without asking for your password again.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 8) {
                        Button(utility.isBusyWithHelper ? "Installing…" : (utility.helperNeedsUpdate ? "Update Helper" : "Set Up Battery Control")) {
                            utility.installHelper()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(utility.isBusyWithHelper)
                    }
                }
            }
        } else if let error = utility.lastErrorMessage, utility.isEnabled {
            DieuthynoBanner(tint: .orange) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Image(systemName: "bolt.slash.fill")
                            .foregroundStyle(.orange)
                            .font(.system(size: 12))
                        Text("Charge limit paused")
                            .font(.system(size: 11.5, weight: .semibold))
                        Spacer()
                        Button("Retry") {
                            utility.retryApply()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                    Text(error)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } else if utility.isEnabled {
            DieuthynoCard(
                horizontalPadding: 10,
                verticalPadding: 7,
                fill: (utility.isTopUpActive ? Color.blue : Color.green).opacity(0.09)
            ) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(utility.isTopUpActive ? Color.blue : Color.green)
                        .frame(width: 7, height: 7)
                    Text(activeBadgeText)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(utility.snapshot.levelPercent)%")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            Capsule()
                                .fill(Color.primary.opacity(0.06))
                        )
                }
            }
        } else {
            DieuthynoCard(horizontalPadding: 10, verticalPadding: 7) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(Color.secondary.opacity(0.45))
                        .frame(width: 7, height: 7)
                    Text("Charge limit is off")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(utility.snapshot.levelPercent)%")
                        .font(.system(size: 11, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var activeBadgeText: String {
        switch utility.phase {
        case .holdingAtLimit:
            return "Holding charge on AC power"
        case .topUpOverride:
            return "Topping up to 100%"
        case .chargingToLimit:
            return utility.snapshot.isCharging ? "Charging to limit" : "Plugged in"
        case .onBattery:
            return "Running on battery"
        case .disabled, .unavailable:
            return "Charge limit active"
        }
    }

    private var limitControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            LabeledSliderRow(
                "Maximum Charge",
                valueText: "\(utility.configuration.limitPercent)%",
                value: Binding(
                    get: { Double(utility.configuration.limitPercent) },
                    set: { utility.setLimitPercent(Int($0.rounded())) }
                ),
                in: Double(BatteryLimitConfiguration.minLimitPercent)...Double(BatteryLimitConfiguration.maxLimitPercent),
                step: 1
            )
            .font(.system(size: 11.5, weight: .medium))
            .controlSize(.small)

            HStack(spacing: 6) {
                ForEach(BatteryLimitConfiguration.presetLimits, id: \.self) { preset in
                    let isCurrent = utility.configuration.limitPercent == preset
                    Button {
                        utility.setLimitPercent(preset)
                    } label: {
                        Text("\(preset)%")
                            .font(.system(size: 11, weight: isCurrent ? .semibold : .medium, design: .rounded))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(isCurrent ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.06))
                            )
                            .foregroundStyle(isCurrent ? Color.accentColor : .primary)
                    }
                    .buttonStyle(.plain)
                }
            }

            if canShowTopUpButton {
                Button {
                    utility.toggleTopUp()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: utility.isTopUpActive ? "stop.circle.fill" : "bolt.fill")
                            .font(.system(size: 11))
                        Text(utility.isTopUpActive ? "Cancel Top Up (Return to \(utility.configuration.limitPercent)%)" : "Top Up to 100% Once")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .disabled(!areLimitControlsEnabled)
        .opacity(areLimitControlsEnabled ? 1.0 : 0.55)
    }

    private var areLimitControlsEnabled: Bool {
        utility.isEnabled && utility.isHelperInstalled && !utility.isFirmwareBlocked
    }

    private var canShowTopUpButton: Bool {
        guard areLimitControlsEnabled && utility.snapshot.isPluggedIn else {
            return false
        }
        return utility.isTopUpActive || utility.canStartTopUp
    }

    private var iconTint: Color {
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
