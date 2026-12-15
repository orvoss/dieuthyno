import AppKit
import DieuthynoCore
import SwiftUI

public struct KeepAwakeSettingsView: View {
    @Bindable var utility: KeepAwakeUtility

    public init(utility: KeepAwakeUtility) {
        self.utility = utility
    }

    public var body: some View {
        Form {
            headerSection
            sessionSection
            smartTriggersSection
            if utility.configuration.autoActivateForApps {
                triggerAppsSection
            }
            menuBarSection
            shortcutSection
        }
        .formStyle(.grouped)
    }

    // MARK: - Header

    private var headerSection: some View {
        UtilitySettingsHeader(
            title: utility.descriptor.name,
            subtitle: utility.statusLine,
            symbolName: utility.menuBarSymbolName,
            tint: headerTint,
            isEnabled: $utility.isEnabled
        ) {
            Text("Uses macOS IOKit power assertions with zero idle overhead when inactive.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Session & Sleep Mode

    private var sessionSection: some View {
        Section("Session") {
            Picker("Sleep Prevention", selection: $utility.configuration.sleepMode) {
                ForEach(KeepAwakeSleepMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            Text(utility.configuration.sleepMode.description)
                .font(.caption)
                .foregroundStyle(.secondary)

            Picker("Default Quick-Toggle Duration", selection: $utility.configuration.defaultDuration) {
                ForEach(defaultDurationOptions, id: \.self) { preset in
                    Text(preset.displayLabel).tag(preset)
                }
            }

            Stepper(
                "Custom Preset Duration: \(utility.configuration.customDurationMinutes) min",
                value: customDurationMinutesBinding,
                in: KeepAwakeConfiguration.minCustomMinutes...KeepAwakeConfiguration.maxCustomMinutes,
                step: 5
            )
        }
    }

    private var customDurationMinutesBinding: Binding<Int> {
        Binding(
            get: { utility.configuration.customDurationMinutes },
            set: { newMinutes in
                var updated = utility.configuration
                let previousCustomPreset = updated.customDurationPreset
                updated.customDurationMinutes = newMinutes
                if updated.defaultDuration == previousCustomPreset {
                    updated.defaultDuration = updated.customDurationPreset
                }
                utility.configuration = updated
            }
        )
    }

    private var defaultDurationOptions: [KeepAwakeDurationPreset] {
        var options = KeepAwakeDurationPreset.quickPresets
        let custom = utility.configuration.customDurationPreset
        if !options.contains(custom) {
            options.append(custom)
        }
        let currentDefault = utility.configuration.defaultDuration
        if !options.contains(currentDefault) {
            options.append(currentDefault)
        }
        return options
    }

    // MARK: - Smart Triggers

    private var smartTriggersSection: some View {
        Section("Smart Triggers") {
            Toggle("Pause Automatically on Low Battery", isOn: $utility.configuration.disableOnLowBattery)

            if utility.configuration.disableOnLowBattery {
                LabeledSliderRow(
                    "Battery Threshold",
                    valueText: "\(utility.configuration.lowBatteryThresholdPercent)%",
                    value: Binding(
                        get: { Double(utility.configuration.lowBatteryThresholdPercent) },
                        set: { utility.configuration.lowBatteryThresholdPercent = Int($0.rounded()) }
                    ),
                    in: Double(KeepAwakeConfiguration.minBatteryThreshold)...Double(KeepAwakeConfiguration.maxBatteryThreshold),
                    step: 5,
                    subtitle: "Releases the sleep assertion while running on battery at or below this level."
                )
            }

            Toggle("Keep Awake While Selected Apps Are Running", isOn: $utility.configuration.autoActivateForApps)
        }
    }

    private var triggerAppsSection: some View {
        AppExclusionListSection(
            headerTitle: "Trigger Applications",
            emptyMessage: "No trigger apps configured yet.",
            footerText: "Keep Awake stays active while any of these apps is running.",
            choosePanelTitle: "Choose Trigger Application",
            choosePanelPrompt: "Add",
            removeTooltip: "Remove trigger app",
            bundleIdentifiers: utility.configuration.triggerAppBundleIdentifiers,
            onAdd: { utility.addTriggerApp($0) },
            onRemove: { utility.removeTriggerApp($0) }
        )
    }

    // MARK: - Menu Bar

    private var menuBarSection: some View {
        UtilityMenuBarPinSection(utilityID: utility.id, utilityName: utility.descriptor.name) {
            Toggle(
                "Show Timer or Active Indicator When Pinned",
                isOn: $utility.configuration.showStatusInMenuBarWhenPinned
            )
            Text("Displays the remaining countdown or ∞ next to the pinned Keep Awake icon.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Shortcut

    private var shortcutSection: some View {
        Section("Global Shortcut") {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Toggle Keep Awake")
                    Text("Starts or stops Keep Awake from anywhere on macOS.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                HotkeyRecorderControl(shortcut: $utility.configuration.toggleShortcut)
            }

            if utility.hotkeyRegistrationFailed {
                Text("That shortcut is already in use by another app. Try a different combination.")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }

    private var headerTint: Color {
        if utility.assertionFailed {
            return .orange
        }
        return utility.status.shouldHoldAssertion ? .green : .secondary
    }
}
