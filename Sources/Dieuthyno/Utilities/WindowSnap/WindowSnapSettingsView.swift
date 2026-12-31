import DieuthynoCore
import SwiftUI

public struct WindowSnapSettingsView: View {
    @Bindable var utility: WindowSnapUtility

    public init(utility: WindowSnapUtility) {
        self.utility = utility
    }

    public var body: some View {
        Form {
            headerSection
            UtilityMenuBarPinSection(utilityID: utility.id, utilityName: utility.descriptor.name)
            modifierDragSection
            edgeSnapSection
            gapsSection
            shortcutsSection
            excludedAppsSection
        }
        .formStyle(.grouped)
        .onAppear {
            utility.refreshPermissions()
        }
    }

    // MARK: - Header & Permission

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
                grantedDetail: "Granted — dieuthyno can position and resize windows across displays.",
                deniedDetail: "Required to move and resize application windows via macOS Accessibility.",
                onGrant: { utility.requestAccessibilityPermission() },
                onReset: { utility.resetAndRequestAccessibilityPermission() }
            )

            if utility.isEnabled && utility.permissionManager.isTrusted && utility.configuration.needsEventTap && !utility.isTapRunning {
                HStack {
                    Label("Modifier drag / edge-snap event tap is currently paused.", systemImage: "bolt.slash.fill")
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

    // MARK: - Modifier Move & Resize

    private var modifierDragSection: some View {
        SettingsGroup("Modifier Move & Resize (EasyMove+Resize)") {
            Toggle("Move Windows by Holding Modifiers + Left-Drag", isOn: $utility.configuration.modifierMoveEnabled)
            Toggle("Resize Windows Anywhere Inside Frame", isOn: $utility.configuration.modifierResizeEnabled)

            Picker("Modifier Keys", selection: $utility.configuration.dragModifierPreset) {
                ForEach(WindowDragModifierPreset.allCases) { preset in
                    Text(preset.displayName).tag(preset)
                }
            }

            if utility.configuration.modifierResizeEnabled {
                Picker("Resize Trigger", selection: $utility.configuration.resizeTrigger) {
                    ForEach(WindowResizeTrigger.allCases) { trigger in
                        Text(trigger.displayName).tag(trigger)
                    }
                }

                if utility.configuration.dragModifierPreset == .controlShift {
                    if utility.configuration.resizeTrigger == .leftDragWithShift {
                        HStack(alignment: .center, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                            Text("⌃⇧ already includes Shift, so Modifiers + Shift + Left-Drag conflicts with Move and will not resize windows.")
                                .font(.caption)
                                .foregroundStyle(.orange)
                            Spacer(minLength: 4)
                            Button("Use Right-Drag") {
                                utility.configuration.resizeTrigger = .rightDragWithModifiers
                            }
                            .controlSize(.small)
                        }
                    } else if utility.configuration.resizeTrigger == .both {
                        Text("⌃⇧ already includes Shift, so resizing uses ⌃⇧ + Right-Drag.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Text("Hold the chosen modifiers and drag anywhere inside a window without aiming for title bars or thin edges.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .disabled(!utility.isEnabled)
    }

    // MARK: - Drag to Edge

    private var edgeSnapSection: some View {
        SettingsGroup("Drag-to-Edge Snapping") {
            Toggle("Snap Windows When Dragged to Screen Edges & Corners", isOn: $utility.configuration.dragToEdgeEnabled)

            if utility.configuration.dragToEdgeEnabled {
                Toggle("Show Translucent Snap Preview Overlay", isOn: $utility.configuration.showSnapPreviewOverlay)

                LabeledSliderRow(
                    "Edge Sensitivity",
                    valueText: "\(Int(utility.configuration.edgeSnapThreshold)) pt",
                    value: $utility.configuration.edgeSnapThreshold,
                    in: WindowSnapConfiguration.minEdgeThreshold...WindowSnapConfiguration.maxEdgeThreshold,
                    step: 2
                )
            }
        }
        .disabled(!utility.isEnabled)
    }

    // MARK: - Gaps

    private var gapsSection: some View {
        SettingsGroup("Window Padding & Gaps") {
            LabeledSliderRow(
                "Gap Between Windows",
                valueText: "\(Int(utility.configuration.windowGap)) pt",
                value: $utility.configuration.windowGap,
                in: WindowSnapConfiguration.minGap...WindowSnapConfiguration.maxGap,
                step: 2
            )

            LabeledSliderRow(
                "Screen Edge Margin",
                valueText: "\(Int(utility.configuration.screenEdgeGap)) pt",
                value: $utility.configuration.screenEdgeGap,
                in: WindowSnapConfiguration.minGap...WindowSnapConfiguration.maxGap,
                step: 2
            )
        }
        .disabled(!utility.isEnabled)
    }

    // MARK: - Keyboard Shortcuts

    private var shortcutsSection: some View {
        Section {
            HStack {
                Text("Customize global shortcuts for any layout.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Reset to Defaults") {
                    utility.resetShortcutsToDefaults()
                }
                .controlSize(.small)
            }

            ForEach(WindowSnapCategory.allCases) { category in
                Text(category.title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)

                ForEach(WindowSnapAction.actions(in: category)) { action in
                    HStack {
                        Label(action.displayName, systemImage: action.symbolName)
                        Spacer()
                        if utility.failedShortcutActions.contains(action) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                                .help("Shortcut already in use by another app")
                        }
                        HotkeyRecorderControl(
                            shortcut: Binding(
                                get: { utility.configuration.shortcuts[action] },
                                set: { utility.setShortcut($0, for: action) }
                            ),
                            excludingBindingID: WindowSnapHotkeyRouter.bindingID(for: action)
                        )
                    }
                }
            }
        } header: {
            SettingsSectionTitle("Keyboard Shortcuts")
        }
        .disabled(!utility.isEnabled)
    }

    // MARK: - Excluded Apps

    private var excludedAppsSection: some View {
        AppExclusionListSection(
            emptyMessage: "Window Snap is active in all applications.",
            bundleIdentifiers: utility.configuration.excludedBundleIdentifiers,
            onAdd: { utility.addExcludedApp($0) },
            onRemove: { utility.removeExcludedApp($0) }
        )
    }
}
