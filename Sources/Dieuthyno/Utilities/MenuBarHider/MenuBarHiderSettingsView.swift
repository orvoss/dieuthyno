import DieuthynoCore
import SwiftUI

public struct MenuBarHiderSettingsView: View {
    @Bindable var utility: MenuBarHiderUtility

    public init(utility: MenuBarHiderUtility) {
        self.utility = utility
    }

    public var body: some View {
        Form {
            headerSection
            UtilityMenuBarPinSection(utilityID: utility.id, utilityName: utility.descriptor.name)
            shortcutSection
            sectionsSection
            behaviorSection
            floatingBarSection
            ProtectionIndicatorSettingsSection()
            setupTipsSection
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
            symbolName: utility.descriptor.symbolName,
            tint: headerTint,
            isEnabled: $utility.isEnabled
        ) {
            Text("Adds a lightweight menu bar toggle and divider so you can tuck third-party icons out of sight until needed.")
                .font(.caption)
                .foregroundStyle(.secondary)

            if let warning = utility.dividerOrderWarning {
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }

    // MARK: - Sections

    private var sectionsSection: some View {
        SettingsGroup("Sections") {
            Toggle("Always-Hidden Section", isOn: $utility.configuration.useAlwaysHiddenSection)
            Text("Adds a second divider further left for rarely used icons. Option-click the toggle icon or choose Show All to reveal them.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Picker("Separator Style", selection: $utility.configuration.separatorStyle) {
                ForEach(MenuBarSeparatorStyle.allCases) { style in
                    Label(style.displayName, systemImage: style.collapsedSymbolName)
                        .tag(style)
                }
            }
        }
    }

    // MARK: - Behavior

    private var behaviorSection: some View {
        SettingsGroup("Behavior") {
            Toggle("Auto-Rehide Expanded Icons", isOn: $utility.configuration.autoRehideEnabled)

            if utility.configuration.autoRehideEnabled {
                LabeledSliderRow(
                    "Auto-Rehide Delay",
                    valueText: "\(Int(utility.configuration.autoRehideDelaySeconds.rounded()))s",
                    value: $utility.configuration.autoRehideDelaySeconds,
                    in: MenuBarHiderConfiguration.minAutoRehideDelaySeconds...MenuBarHiderConfiguration.maxAutoRehideDelaySeconds,
                    step: 1
                )
            }

            Toggle("Re-hide on Click Outside", isOn: $utility.configuration.rehideOnClickOutside)
            Text("Automatically collapses revealed icons when you click outside the menu bar.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Toggle("Expand on Hover", isOn: $utility.configuration.expandOnHover)
            Text("Briefly hovering over the menu bar toggle reveals hidden icons without clicking.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Notch Floating Bar

    private var floatingBarSection: some View {
        SettingsGroup("Notch Floating Bar") {
            Toggle("Show Floating Bar Below Notch", isOn: $utility.configuration.useFloatingBarForNotch)
            Text("When expanding on notched MacBooks, displays a translucent preview strip of the menu bar right below the notch.")
                .font(.caption)
                .foregroundStyle(.secondary)

            if utility.configuration.useFloatingBarForNotch {
                HStack(spacing: 10) {
                    Image(
                        systemName: utility.hasScreenRecordingPermission
                            ? "checkmark.circle.fill"
                            : "exclamationmark.triangle.fill"
                    )
                    .foregroundStyle(utility.hasScreenRecordingPermission ? .green : .orange)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(
                            utility.hasScreenRecordingPermission
                                ? "Screen Recording Permission Granted"
                                : "Screen Recording Permission Needed"
                        )
                        .font(.subheadline)
                        Text("Used lazily only when expanding the floating bar preview.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    if !utility.hasScreenRecordingPermission {
                        Button("Grant…") {
                            utility.requestScreenRecordingPermission()
                        }
                        .controlSize(.small)
                    }
                }

                if !utility.hasScreenRecordingPermission {
                    HStack(spacing: 8) {
                        Button("Open Screen Recording Settings…") {
                            utility.openScreenRecordingSettings()
                        }
                        .controlSize(.small)

                        Button("Refresh Status") {
                            utility.refreshPermissions()
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
    }

    // MARK: - Global Shortcut

    private var shortcutSection: some View {
        SettingsGroup("Global Shortcut") {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Toggle Hidden Icons")
                    Text("Shows or hides collapsed menu bar icons from anywhere on macOS.")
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

    // MARK: - Setup Tips

    private var setupTipsSection: some View {
        SettingsGroup("Setup Tips") {
            VStack(alignment: .leading, spacing: 6) {
                tipRow(
                    number: "1",
                    text: "Show the icons, then hold ⌘ and drag the divider line right next to the toggle icon. Everything to its left gets hidden."
                )
                tipRow(
                    number: "2",
                    text: "Keep dieuthyno and any pinned utilities to the right of the divider so they stay always visible."
                )
                tipRow(
                    number: "3",
                    text: "Click the toggle icon to show or hide icons, Option-click for Always-Hidden, or right-click for quick actions."
                )
            }
            .padding(.vertical, 2)
        }
    }

    private func tipRow(number: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(number)
                .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                .foregroundStyle(.secondary)
                .frame(width: 16, height: 16)
                .background(
                    Circle()
                        .fill(Color.primary.opacity(0.08))
                )
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var headerTint: Color {
        utility.isEnabled ? .accentColor : .secondary
    }
}
