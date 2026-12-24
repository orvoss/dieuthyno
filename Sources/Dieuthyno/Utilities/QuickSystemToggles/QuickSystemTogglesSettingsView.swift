import AppKit
import DieuthynoCore
import SwiftUI
import UniformTypeIdentifiers

public struct QuickSystemTogglesSettingsView: View {
    @Bindable var utility: QuickSystemTogglesUtility

    public init(utility: QuickSystemTogglesUtility) {
        self.utility = utility
    }

    public var body: some View {
        Form {
            headerSection
            UtilityMenuBarPinSection(utilityID: utility.id, utilityName: utility.descriptor.name)
            holdCmdQSection
            holdCmdQAppListSection
            popoverVisibilitySection
            ProtectionIndicatorSettingsSection()
            quickActionsSection
        }
        .formStyle(.grouped)
        .onAppear {
            utility.refreshSystemStates()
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
            Text("Finder and macOS toggles run on demand with zero idle overhead. Accessibility access is only needed if you turn on Hold ⌘Q.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Hold ⌘Q Guard

    private var holdCmdQSection: some View {
        Section("Hold ⌘Q to Quit") {
            Toggle(
                "Require Holding ⌘Q Before Quitting Apps",
                isOn: Binding(
                    get: { utility.configuration.holdCmdQEnabled },
                    set: { utility.setHoldCmdQEnabled($0) }
                )
            )

            if utility.configuration.holdCmdQEnabled {
                if !utility.permissionManager.isTrusted {
                    AccessibilityPermissionBanner(
                        permissionManager: utility.permissionManager,
                        reason: "Accessibility permission is required to intercept ⌘Q before apps quit.",
                        onGrant: { utility.requestAccessibilityPermission() },
                        onReset: { utility.resetAndRequestAccessibilityPermission() }
                    )
                } else if !utility.isTapRunning && utility.isEnabled {
                    HStack {
                        Text("Hold ⌘Q event tap is currently paused.")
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

            Group {
                LabeledSliderRow(
                    "Hold Duration",
                    valueText: utility.formattedHoldDuration,
                    value: Binding(
                        get: { utility.configuration.holdCmdQDurationSeconds },
                        set: { utility.configuration.holdCmdQDurationSeconds = ($0 * 10).rounded() / 10 }
                    ),
                    in: QuickSystemTogglesConfiguration.minHoldCmdQDuration...QuickSystemTogglesConfiguration.maxHoldCmdQDuration,
                    step: 0.1
                )

                Picker("App Filter", selection: $utility.configuration.holdCmdQFilterMode) {
                    ForEach(HoldCmdQFilterMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }

                Text("\(utility.configuration.holdCmdQFilterMode.description) Finder and dieuthyno are never intercepted.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .disabled(!utility.configuration.holdCmdQEnabled)
        }
        .disabled(!utility.isEnabled)
    }

    private var holdCmdQAppListSection: some View {
        let isExclude = utility.configuration.holdCmdQFilterMode == .excludeApps
        return AppExclusionListSection(
            headerTitle: isExclude ? "Excluded Applications" : "Guarded Applications",
            emptyMessage: isExclude
                ? "No excluded apps configured."
                : "No apps selected yet. Add at least one app to activate Hold ⌘Q.",
            choosePanelPrompt: "Add",
            bundleIdentifiers: utility.configuration.holdCmdQAppBundleIdentifiers,
            onAdd: { utility.addHoldCmdQApp($0) },
            onRemove: { utility.removeHoldCmdQApp($0) }
        )
        .disabled(!utility.isEnabled || !utility.configuration.holdCmdQEnabled)
    }

    // MARK: - Popover Visibility

    private var popoverVisibilitySection: some View {
        Section("Popover Visibility") {
            ForEach(QuickSystemToggleItem.allCases) { item in
                let isVisible = utility.configuration.isItemVisible(item)
                let isLastVisible = isVisible && utility.configuration.visibleItems.count <= 1

                Toggle(
                    isOn: Binding(
                        get: { utility.configuration.isItemVisible(item) },
                        set: { utility.setItemVisible(item, visible: $0) }
                    )
                ) {
                    Label {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.displayName)
                            Text(item.subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: item.symbolName)
                    }
                }
                .disabled(isLastVisible)
            }

            HStack {
                Text("Choose which controls appear in the Quick System Toggles popover.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Reset to Defaults") {
                    utility.resetVisibleItems()
                }
                .controlSize(.small)
                .disabled(utility.configuration.visibleItems == QuickSystemToggleItem.allCases)
            }
        }
        .disabled(!utility.isEnabled)
    }

    // MARK: - Quick Actions

    private var quickActionsSection: some View {
        Section("Quick Actions") {
            Toggle(
                "Hide Desktop Icons",
                isOn: Binding(
                    get: { utility.isDesktopIconsHidden },
                    set: { utility.setDesktopIconsHidden($0) }
                )
            )
            .disabled(utility.busyItems.contains(.hideDesktopIcons))

            Toggle(
                "Show Hidden Files in Finder",
                isOn: Binding(
                    get: { utility.isShowingHiddenFiles },
                    set: { utility.setShowingHiddenFiles($0) }
                )
            )
            .disabled(utility.busyItems.contains(.showHiddenFiles))

            Toggle(
                "Dark Mode",
                isOn: Binding(
                    get: { utility.isDarkModeEnabled },
                    set: { utility.setDarkModeEnabled($0) }
                )
            )
            .disabled(utility.busyItems.contains(.darkMode))

            HStack(spacing: 10) {
                Button {
                    utility.sleepDisplay()
                } label: {
                    Label("Sleep Display", systemImage: QuickSystemToggleItem.sleepDisplay.symbolName)
                }
                .disabled(utility.busyItems.contains(.sleepDisplay))

                Button {
                    utility.lockScreen()
                } label: {
                    Label("Lock Screen", systemImage: QuickSystemToggleItem.lockScreen.symbolName)
                }
                .disabled(utility.busyItems.contains(.lockScreen))
            }

            if let errorMessage = utility.lastErrorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .disabled(!utility.isEnabled)
    }

    private var headerTint: Color {
        switch utility.healthState {
        case .active:
            return utility.descriptor.category.tint
        case .needsPermission, .error:
            return .orange
        case .disabled:
            return .secondary
        }
    }
}
