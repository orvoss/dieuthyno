import DieuthynoCore
import SwiftUI

public struct WindowSwitcherSettingsView: View {
    @Bindable var utility: WindowSwitcherUtility

    public init(utility: WindowSwitcherUtility) {
        self.utility = utility
    }

    public var body: some View {
        Form {
            headerSection
            UtilityMenuBarPinSection(utilityID: utility.id, utilityName: utility.descriptor.name)
            shortcutSection
            filteringSection
            previewsSection
            excludedAppsSection
        }
        .formStyle(.grouped)
        .onAppear {
            utility.refreshPermissions()
        }
    }

    // MARK: - Header & Accessibility Permission

    private var headerSection: some View {
        UtilitySettingsHeader(
            title: utility.descriptor.name,
            subtitle: utility.statusLine,
            symbolName: utility.descriptor.symbolName,
            tint: .accentColor,
            isEnabled: $utility.isEnabled
        ) {
            AccessibilityPermissionRow(
                permissionManager: utility.permissionManager,
                grantedDetail: "Granted — dieuthyno can intercept the switcher shortcut and raise, close, or minimize windows.",
                deniedDetail: "Required to intercept the switcher shortcut and switch between individual application windows.",
                onGrant: { utility.requestAccessibilityPermission() },
                onReset: { utility.resetAndRequestAccessibilityPermission() }
            )

            if utility.isEnabled && utility.permissionManager.isTrusted && !utility.isTapRunning {
                HStack {
                    Label("Window Switcher event tap is currently paused.", systemImage: "bolt.slash.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Spacer()
                    Button("Restart Tap") {
                        utility.restartTap()
                    }
                    .controlSize(.small)
                }
            }
        }
    }

    // MARK: - Shortcut

    private var shortcutSection: some View {
        SettingsGroup("Activation Shortcut") {
            HStack {
                Text("Cycle Windows")
                Spacer()
                HotkeyRecorderControl(
                    shortcut: Binding(
                        get: { utility.configuration.triggerShortcut },
                        set: { utility.setTriggerShortcut($0) }
                    ),
                    mode: .globalShortcut,
                    placeholder: "Record Shortcut",
                    allowClear: false,
                    excludingBindingID: utility.settingsShortcuts.first?.id
                )
            }

            HStack {
                Text("Add ⇧ to cycle backward. Release the modifier key to switch immediately.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Reset to Defaults") {
                    utility.resetTriggerShortcut()
                }
                .controlSize(.small)
                .disabled(utility.configuration.triggerShortcut == WindowSwitcherConfiguration.defaultTriggerShortcut)
            }

            Text("⌘⇥ replaces the macOS app switcher while Window Switcher is on. macOS keeps ⌘⇥ from being recorded, so use Reset to Defaults to get it back.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Text("While open: press W to close window, M to minimize, H to hide app, Q to quit app, or ⎋ to cancel.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .disabled(!utility.isEnabled)
    }

    // MARK: - Filtering

    private var filteringSection: some View {
        SettingsGroup("Window Filtering") {
            Picker("Scope", selection: $utility.configuration.filterScope) {
                ForEach(WindowFilterScope.allCases) { scope in
                    Text(scope.displayName).tag(scope)
                }
            }

            Text(utility.configuration.filterScope.subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)

            Toggle("Include Minimized Windows", isOn: $utility.configuration.includeMinimizedWindows)
            Toggle("Include Hidden Apps", isOn: $utility.configuration.includeHiddenApps)
        }
        .disabled(!utility.isEnabled)
    }

    // MARK: - Previews & Screen Recording

    private var previewsSection: some View {
        SettingsGroup("Window Previews") {
            HStack {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Screen Recording Permission")
                        Text(screenRecordingSubtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: utility.hasScreenRecordingPermission ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                        .foregroundStyle(utility.hasScreenRecordingPermission ? .green : .orange)
                }

                Spacer()

                if utility.hasScreenRecordingPermission {
                    Text("Granted")
                        .font(.caption)
                        .foregroundStyle(.green)
                } else {
                    Button("Grant Screen Recording…") {
                        utility.requestScreenRecordingPermission()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }

            Toggle("Show Live Window Thumbnails", isOn: $utility.configuration.showWindowThumbnails)
                .disabled(!utility.isEnabled)

            Text("Live previews are opt-in and only use ScreenCaptureKit when enabled and Screen Recording permission is granted.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var screenRecordingSubtitle: String {
        if utility.hasScreenRecordingPermission {
            return "Granted — live window preview thumbnails can be captured when enabled."
        }
        return "Optional — required only if you enable live window thumbnails."
    }

    // MARK: - Excluded Apps

    private var excludedAppsSection: some View {
        AppExclusionListSection(
            emptyMessage: "All regular applications are shown in the switcher.",
            bundleIdentifiers: utility.configuration.excludedBundleIdentifiers,
            onAdd: { utility.addExcludedApp($0) },
            onRemove: { utility.removeExcludedApp($0) }
        )
    }
}
