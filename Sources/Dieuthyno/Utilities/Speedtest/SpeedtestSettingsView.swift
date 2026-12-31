import DieuthynoCore
import SwiftUI

public struct SpeedtestSettingsView: View {
    @Bindable var utility: SpeedtestUtility

    public init(utility: SpeedtestUtility) {
        self.utility = utility
    }

    public var body: some View {
        Form {
            UtilitySettingsHeader(
                title: utility.descriptor.name,
                subtitle: utility.statusLine,
                symbolName: utility.descriptor.symbolName,
                tint: headerTint,
                isEnabled: $utility.isEnabled
            ) {
                Text("Speedtest only uses the network while a test is running. Nothing runs in the background.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            SettingsGroup("Test") {
                Picker("Speed Unit", selection: $utility.configuration.unit) {
                    ForEach(SpeedDisplayUnit.allCases) { unit in
                        Text(unit.displayName).tag(unit)
                    }
                }

                Picker("Test Payload Size", selection: $utility.configuration.downloadSizeMB) {
                    ForEach(payloadSizeOptions, id: \.self) { size in
                        Text("\(size) MB").tag(size)
                    }
                }
                Text("Larger payloads give steadier results on fast connections but use more data. Slow connections stop early after 20 seconds.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Toggle("Measure Latency", isOn: $utility.configuration.measureLatency)
                Text("Pings the test server a few times before the download starts.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .disabled(!utility.isEnabled)

            UtilityMenuBarPinSection(utilityID: utility.id, utilityName: utility.descriptor.name) {
                Toggle(
                    "Show Speed in Menu Bar When Pinned",
                    isOn: $utility.configuration.showSpeedInMenuBarWhenPinned
                )
                .disabled(!utility.isEnabled)
                Text("Shows the live speed during a test and the latest result afterwards, next to the pinned icon.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            SettingsGroup("Global Shortcut") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Run Speedtest")
                        Text("Start or stop a test from anywhere on macOS.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    HotkeyRecorderControl(
                        shortcut: $utility.configuration.runShortcut,
                        excludingBindingID: utility.settingsShortcuts.first?.id
                    )
                }

                if utility.hotkeyRegistrationFailed {
                    Text("That shortcut could not be registered because another app or macOS already uses it.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }

            SettingsGroup("Custom Server") {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Custom Test URL")
                        Spacer()
                        Button("Reset") {
                            utility.resetCustomEndpoint()
                        }
                        .buttonStyle(.link)
                        .font(.caption)
                        .disabled(!utility.configuration.usesCustomEndpoint)
                    }

                    TextField(
                        "Custom Test URL",
                        text: $utility.configuration.customEndpointURL,
                        prompt: Text(SpeedtestConfiguration.defaultEndpointBase + "?bytes={bytes}")
                    )
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12, design: .monospaced))

                    if utility.configuration.usesCustomEndpoint && !utility.configuration.hasValidEndpoint {
                        Text("That isn't a valid HTTP or HTTPS address, so tests will not start.")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    } else {
                        Text("Leave empty to use Cloudflare's speed endpoint. Use {bytes} to insert the payload size.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .disabled(!utility.isEnabled)

            SettingsGroup("History") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Recent Results")
                        Text(historySummary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Button("Clear History", role: .destructive) {
                        utility.clearHistory()
                    }
                    .controlSize(.small)
                    .disabled(utility.history.isEmpty)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var payloadSizeOptions: [Int] {
        var options = SpeedtestConfiguration.presetDownloadSizesMB
        let current = utility.configuration.downloadSizeMB
        if !options.contains(current) {
            options.append(current)
            options.sort()
        }
        return options
    }

    private var historySummary: String {
        let count = utility.history.count
        if count == 0 {
            return "No saved results"
        }
        let noun = count == 1 ? "result" : "results"
        return "\(count) saved \(noun) (newest \(SpeedtestHistory.maxEntries) kept)"
    }

    private var headerTint: Color {
        switch utility.healthState {
        case .active:
            return .blue
        case .needsPermission, .error:
            return .orange
        case .disabled:
            return .secondary
        }
    }
}
