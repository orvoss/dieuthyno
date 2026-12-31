import DieuthynoCore
import SwiftUI

public struct USBCableSettingsView: View {
    @Bindable var utility: USBCableUtility

    public init(utility: USBCableUtility) {
        self.utility = utility
    }

    public var body: some View {
        Form {
            headerSection
            menuBarSection
            displaySection
            diagnosticsSection
            hardwareSection
        }
        .formStyle(.grouped)
        .onAppear {
            if utility.isEnabled {
                utility.refreshNow()
            }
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

    private var menuBarSection: some View {
        UtilityMenuBarPinSection(utilityID: utility.id, utilityName: utility.descriptor.name) {
            Picker("Menu Bar Display", selection: $utility.configuration.menuBarStyle) {
                ForEach(USBCableMenuBarStyle.allCases) { style in
                    Text(style.displayName).tag(style)
                }
            }
            .disabled(!utility.isEnabled)

            Text("Displayed next to the icon when USB-C Cables is pinned directly to the macOS menu bar.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var displaySection: some View {
        SettingsGroup("Popover & Refresh") {
            Picker("Live Refresh Interval", selection: $utility.configuration.refreshIntervalSeconds) {
                ForEach(USBCableConfiguration.supportedRefreshIntervals, id: \.self) { interval in
                    Text("Every \(Int(interval)) second\(interval == 1 ? "" : "s")").tag(interval)
                }
            }
            Text("Live polling runs only while the popover is open or a live readout is pinned to the menu bar.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Toggle("Hide Empty Ports", isOn: $utility.configuration.hideEmptyPorts)

            Toggle("Show Live Power Sparkline", isOn: $utility.configuration.showPowerSparkline)

            Toggle("Always Show Technical Details (Engineer Mode)", isOn: $utility.configuration.showTechnicalDetails)
            Text("Shows raw USB-PD VDO words, vendor/product hex IDs, cable latency, plug counts, and controller firmware.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .disabled(!utility.isEnabled)
    }

    private var diagnosticsSection: some View {
        SettingsGroup("Diagnostics & Fault Alerts") {
            Toggle("Alert on Mid-Session Port Faults", isOn: $utility.configuration.notifyOnFaults)
            Text("Flags overcurrent events or liquid detection warnings while a cable is plugged in.")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                Button("Copy Diagnostics Report") {
                    utility.copyDiagnosticsReport()
                }
                .controlSize(.small)
                .disabled(utility.latestSnapshot == nil)

                if let feedback = utility.lastCopyFeedback {
                    Text(feedback)
                        .font(.caption)
                        .foregroundStyle(.green)
                }

                Spacer()

                Button("Refresh Now") {
                    utility.refreshNow()
                }
                .controlSize(.small)
                .disabled(!utility.isEnabled || utility.isRefreshing)
            }
        }
    }

    private var hardwareSection: some View {
        SettingsGroup("Hardware Status") {
            LabeledContent("Architecture") {
                Text(utility.latestSnapshot.map { $0.isAppleSilicon ? "Apple Silicon" : "Intel (Limited)" } ?? "Not sampled yet")
                    .foregroundStyle(.secondary)
            }

            LabeledContent("Detected Ports") {
                let total = utility.latestSnapshot?.ports.count ?? 0
                let active = utility.latestSnapshot?.connectedPorts.count ?? 0
                Text("\(active) connected / \(total) total")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            LabeledContent("Live SMC Power Metering") {
                let smc = utility.latestSnapshot?.systemPower.smcAvailable ?? false
                Text(smc ? "Available" : "Battery Telemetry Fallback")
                    .foregroundStyle(smc ? Color.green : Color.secondary)
            }
        }
    }

    private var headerTint: Color {
        switch utility.healthState {
        case .disabled:
            return .secondary
        case .needsPermission:
            return .orange
        case .error:
            return .red
        case .active:
            let isCharging = utility.latestSnapshot?.activeChargingPort != nil
            return isCharging || (utility.latestSnapshot?.primaryLivePowerWatts ?? 0) >= 0.5 ? .green : .accentColor
        }
    }
}
