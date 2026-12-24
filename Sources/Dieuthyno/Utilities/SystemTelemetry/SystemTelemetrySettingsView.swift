import DieuthynoCore
import SwiftUI

public struct SystemTelemetrySettingsView: View {
    @Bindable var utility: SystemTelemetryUtility

    public init(utility: SystemTelemetryUtility) {
        self.utility = utility
    }

    public var body: some View {
        Form {
            headerSection
            samplingSection
            menuBarSection
            displaySection
        }
        .formStyle(.grouped)
    }

    // MARK: - Header

    private var headerSection: some View {
        UtilitySettingsHeader(
            title: utility.descriptor.name,
            subtitle: utility.statusLine,
            symbolName: utility.descriptor.symbolName,
            tint: headerTint,
            isEnabled: $utility.isEnabled
        ) {
            Text("Samples live battery wattage, thermal health, CPU load, memory pressure, and network throughput with zero background polling when hidden and unpinned.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Sampling

    private var samplingSection: some View {
        Section("Sampling") {
            Picker("Refresh Interval", selection: $utility.configuration.refreshIntervalSeconds) {
                ForEach(SystemTelemetryConfiguration.supportedRefreshIntervals, id: \.self) { interval in
                    Text("\(Int(interval)) seconds")
                        .tag(interval)
                }
            }

            Text("Polling automatically pauses whenever the popover is closed and the utility is not pinned to the menu bar, as well as while your Mac sleeps.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Menu Bar

    private var menuBarSection: some View {
        UtilityMenuBarPinSection(utilityID: utility.id, utilityName: utility.descriptor.name) {
            Picker("Pinned Metric", selection: $utility.configuration.menuBarMetric) {
                ForEach(MenuBarTelemetryMetric.allCases) { metric in
                    Text(metric.displayName)
                        .tag(metric)
                }
            }

            HStack {
                Text("Current Readout")
                Spacer()
                Text(utility.menuBarTitle ?? "Icon only")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Display

    private var displaySection: some View {
        Section("Display & History") {
            Picker("Temperature Unit", selection: $utility.configuration.temperatureUnit) {
                ForEach(TelemetryTemperatureUnit.allCases) { unit in
                    Text(unit.displayName)
                        .tag(unit)
                }
            }

            Toggle("Show Sparkline Charts", isOn: $utility.configuration.showSparklines)

            LabeledSliderRow(
                "History Window",
                valueText: historyWindowSummary,
                value: historyCapacityBinding,
                in: Double(SystemTelemetryConfiguration.minHistoryCapacity)...Double(SystemTelemetryConfiguration.maxHistoryCapacity),
                step: 10
            )

            HStack {
                Button("Refresh Now") {
                    utility.refreshNow()
                }
                .controlSize(.small)
                .disabled(!utility.isEnabled)

                Button("Clear History") {
                    utility.clearHistory()
                }
                .controlSize(.small)
            }
        }
    }

    // MARK: - Helpers

    private var headerTint: Color {
        utility.isEnabled ? utility.descriptor.category.tint : .secondary
    }

    private var historyCapacityBinding: Binding<Double> {
        Binding(
            get: { Double(utility.configuration.historyCapacity) },
            set: { utility.configuration.historyCapacity = Int($0.rounded()) }
        )
    }

    private var historyWindowSummary: String {
        let samples = utility.configuration.historyCapacity
        let totalSeconds = Int((Double(samples) * utility.configuration.refreshIntervalSeconds).rounded())
        if totalSeconds >= 60 {
            let mins = totalSeconds / 60
            let secs = totalSeconds % 60
            return secs > 0 ? "\(samples) samples (~\(mins)m \(secs)s)" : "\(samples) samples (~\(mins)m)"
        }
        return "\(samples) samples (~\(totalSeconds)s)"
    }
}
