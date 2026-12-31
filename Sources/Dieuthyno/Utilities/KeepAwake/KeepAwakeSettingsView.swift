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
            shortcutSection
            sessionSection
            if utility.isPortableMac {
                closedLidSection
            }
            smartTriggersSection
            if utility.configuration.autoActivateForApps {
                triggerAppsSection
            }
            menuBarSection
        }
        .formStyle(.grouped)
        .onAppear {
            utility.refreshPermissions()
        }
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
        SettingsGroup("Session") {
            Picker("Sleep Prevention", selection: $utility.configuration.sleepMode) {
                ForEach(KeepAwakeSleepMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            Text(utility.configuration.sleepMode.description)
                .font(.caption)
                .foregroundStyle(.secondary)

            Picker("Default Quick-Toggle Duration", selection: defaultDurationBinding) {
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

            Toggle("Start a Session When dieuthyno Launches", isOn: $utility.configuration.startSessionAtLaunch)
        }
    }

    // MARK: - Closed Lid

    private var closedLidSection: some View {
        SettingsGroup("Closed Lid") {
            Toggle("Keep Running With Lid Closed", isOn: Binding(
                get: { utility.configuration.keepAwakeWithLidClosed },
                set: { utility.setKeepAwakeWithLidClosed($0) }
            ))
            .disabled(utility.lidSleep.isAuthorizing)

            Text("Stops the Mac sleeping when you close the lid during a Keep Awake session. Asks for an administrator password once. Normal lid sleep returns when the session ends or dieuthyno quits.")
                .font(.caption)
                .foregroundStyle(.secondary)

            if let text = utility.closedLidStatusText {
                Text(text)
                    .font(.caption)
                    .foregroundStyle(utility.lidSleep.errorMessage == nil ? Color.secondary : Color.orange)
            }

            if utility.configuration.keepAwakeWithLidClosed {
                if !utility.lidSleep.isAuthorized {
                    Button("Approve Closed-Lid Mode…") {
                        utility.setKeepAwakeWithLidClosed(true)
                    }
                    .disabled(utility.lidSleep.isAuthorizing)
                }

                Toggle("Only on Power Adapter", isOn: $utility.configuration.lidClosedOnlyOnPowerAdapter)
                Toggle("Allow Sleep if the Mac Gets Hot", isOn: $utility.configuration.lidClosedPauseWhenHot)
            }

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Password After Display Turns Off")
                    Text("macOS may still lock the screen when the lid closes. Apps keep running while locked. Change the delay in Lock Screen settings.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Open Settings…") {
                    utility.openLockScreenSettings()
                }
                .controlSize(.small)
            }

            if utility.lidSleep.isAuthorized {
                Button("Remove Administrator Approval…") {
                    utility.removeLidAuthorization()
                }
                .disabled(utility.lidSleep.isAuthorizing)
            }
        }
    }

    private var defaultDurationBinding: Binding<KeepAwakeDurationPreset> {
        Binding(
            get: { utility.configuration.defaultDuration },
            set: { preset in
                var updated = utility.configuration
                updated.selectDefaultDuration(preset)
                utility.configuration = updated
            }
        )
    }

    private var customDurationMinutesBinding: Binding<Int> {
        Binding(
            get: { utility.configuration.customDurationMinutes },
            set: { newMinutes in
                var updated = utility.configuration
                updated.updateCustomDurationMinutes(newMinutes)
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
        SettingsGroup("Smart Triggers") {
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

            if utility.isPortableMac {
                Toggle("Keep Awake While on Power Adapter", isOn: $utility.configuration.autoActivateOnPowerAdapter)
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
        SettingsGroup("Global Shortcut") {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Toggle Keep Awake")
                    Text("Starts or stops Keep Awake from anywhere on macOS.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                HotkeyRecorderControl(
                    shortcut: $utility.configuration.toggleShortcut,
                    excludingBindingID: utility.settingsShortcuts.first?.id
                )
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
