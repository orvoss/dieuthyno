import DieuthynoCore
import SwiftUI

public struct DisplayControlSettingsView: View {
    @Bindable var utility: DisplayControlUtility

    public init(utility: DisplayControlUtility) {
        self.utility = utility
    }

    public var body: some View {
        Form {
            headerSection
            mediaKeysSection
            dimmingAndSyncSection
            menuBarSection
        }
        .formStyle(.grouped)
        .onAppear {
            utility.refreshPermissions()
        }
    }

    private var headerSection: some View {
        UtilitySettingsHeader(
            title: utility.descriptor.name,
            subtitle: utility.statusLine,
            symbolName: utility.descriptor.symbolName,
            tint: utility.isEnabled ? utility.descriptor.category.tint : .secondary,
            isEnabled: $utility.isEnabled
        ) {
            ForEach(utility.externalDisplays) { display in
                HStack {
                    Text(display.name)
                    Spacer()
                    Text("\(display.controlMode.badgeLabel) · \(Int((display.brightness * 100).rounded()))%")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }

            Button("Re-scan External Displays") {
                utility.refreshDisplays()
            }
            .controlSize(.small)
        }
    }

    private var mediaKeysSection: some View {
        Section("Native Mac Media Keys") {
            Toggle("Control External Brightness With Brightness Keys", isOn: $utility.configuration.interceptBrightnessKeys)
            Toggle("Control External Monitor Speakers With Volume Keys", isOn: $utility.configuration.interceptVolumeKeys)
            Text("Hold Option + Shift with media keys for quarter-step fine adjustments.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Picker("Target Displays", selection: $utility.configuration.mediaKeyTargetMode) {
                ForEach(MediaKeyTargetMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }

            Stepper(
                "Brightness Step Size: \(utility.configuration.brightnessStepPercent)%",
                value: $utility.configuration.brightnessStepPercent,
                in: DisplayControlConfiguration.minStepPercent...DisplayControlConfiguration.maxStepPercent
            )

            if utility.configuration.interceptVolumeKeys {
                Stepper(
                    "Volume Step Size: \(utility.configuration.volumeStepPercent)%",
                    value: $utility.configuration.volumeStepPercent,
                    in: DisplayControlConfiguration.minStepPercent...DisplayControlConfiguration.maxStepPercent
                )
            }

            Toggle("Show On-Screen Display (OSD) Feedback", isOn: $utility.configuration.showOSD)

            if utility.configuration.interceptsAnyMediaKey {
                AccessibilityPermissionRow(
                    permissionManager: utility.permissionManager,
                    grantedDetail: "Media keys can be intercepted.",
                    deniedDetail: "Accessibility permission is required to intercept media keys.",
                    onGrant: { utility.requestAccessibilityPermission() },
                    onReset: { utility.resetAndRequestAccessibilityPermission() }
                )
            }
        }
        .disabled(!utility.isEnabled)
    }

    private var dimmingAndSyncSection: some View {
        Section("Controls & Synchronization") {
            Toggle("Software Dimming Fallback", isOn: $utility.configuration.enableSoftwareDimmingFallback)
            Text("Uses smooth gamma scaling for monitors that do not support hardware DDC/CI brightness.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Toggle("Show Contrast Slider in Popover", isOn: $utility.configuration.showContrastSlider)

            Toggle("Sync External Brightness With Built-in MacBook Display", isOn: $utility.configuration.syncWithBuiltInDisplay)
            Text("Automatically mirrors brightness changes from your MacBook's built-in display to external monitors.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .disabled(!utility.isEnabled)
    }

    private var menuBarSection: some View {
        UtilityMenuBarPinSection(utilityID: utility.id, utilityName: utility.descriptor.name) {
            Toggle(
                "Show Brightness Percentage When Pinned",
                isOn: $utility.configuration.showBrightnessInMenuBarWhenPinned
            )
            .disabled(!utility.isEnabled)
            Text("Shows the primary external monitor's brightness next to the pinned Display Control icon.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
