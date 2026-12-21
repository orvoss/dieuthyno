import DieuthynoCore
import SwiftUI

public struct MouseFixPopoverView: View {
    @Bindable var utility: MouseFixUtility
    let openSettings: () -> Void

    public init(utility: MouseFixUtility, openSettings: @escaping () -> Void) {
        self.utility = utility
        self.openSettings = openSettings
    }

    public var body: some View {
        UtilityPopoverShell(
            title: utility.descriptor.name,
            subtitle: utility.popoverSubtitle,
            symbolName: utility.descriptor.symbolName,
            tint: iconTint,
            isEnabled: $utility.isEnabled,
            openSettings: openSettings,
            content: {
                VStack(alignment: .leading, spacing: DieuthynoMetrics.popoverSectionSpacing) {
                    statusBanner

                    Divider()
                        .opacity(0.6)

                    quickControls
                }
            },
            footerLeading: {
                let excludedCount = utility.configuration.excludedBundleIdentifiers.count
                Text(excludedCount == 0 ? "Active in all apps" : "\(excludedCount) excluded \(excludedCount == 1 ? "app" : "apps")")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        )
        .onAppear {
            utility.refreshPermissions()
        }
    }

    @ViewBuilder
    private var statusBanner: some View {
        switch utility.healthState {
        case .needsPermission:
            AccessibilityPermissionBanner(
                permissionManager: utility.permissionManager,
                reason: "Allow dieuthyno in Accessibility settings so it can smooth mouse scrolling and remap mouse buttons. If it already looks enabled, use Reset Entry.",
                onGrant: { utility.requestAccessibilityPermission() },
                onReset: { utility.resetAndRequestAccessibilityPermission() }
            )

        case .error:
            DieuthynoBanner(tint: .orange, padding: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "bolt.slash.fill")
                        .foregroundStyle(.orange)
                        .font(.system(size: 12))
                    Text("Event tap is paused.")
                        .font(.system(size: 11.5))
                    Spacer()
                    Button("Restart") {
                        utility.restartTap()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

        case .active:
            DieuthynoCard(horizontalPadding: 10, verticalPadding: 7, fill: Color.green.opacity(0.09)) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(Color.green)
                        .frame(width: 7, height: 7)
                    Text(activeDeviceLabel)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer()
                    if utility.sessionActionCount > 0 {
                        let count = utility.sessionActionCount
                        Text("\(count) \(count == 1 ? "gesture" : "gestures")")
                            .font(.system(size: 11, design: .rounded))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                Capsule()
                                    .fill(Color.primary.opacity(0.06))
                            )
                    }
                }
            }

        case .disabled:
            DieuthynoCard(horizontalPadding: 10, verticalPadding: 7) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(Color.secondary.opacity(0.45))
                        .frame(width: 7, height: 7)
                    Text("Mouse Fix is off")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            }
        }
    }

    private var activeDeviceLabel: String {
        if let firstMouse = utility.connectedMice.first {
            if utility.connectedMice.count == 1 {
                return firstMouse.name
            }
            return "\(firstMouse.name) +\(utility.connectedMice.count - 1)"
        }
        return "Listening for mouse input"
    }

    private var quickControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Smooth Scrolling")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)

                Picker("Smooth Scrolling", selection: $utility.configuration.smoothnessPreset) {
                    ForEach(ScrollSmoothnessPreset.allCases) { preset in
                        Text(preset.title).tag(preset)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Scroll Speed")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(String(format: "%.2g×", utility.configuration.scrollSpeedMultiplier))
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                Slider(
                    value: Binding(
                        get: { utility.configuration.scrollSpeedMultiplier },
                        set: { utility.configuration.scrollSpeedMultiplier = MouseFixConfiguration.clampScrollSpeed($0) }
                    ),
                    in: MouseFixConfiguration.minScrollSpeed...MouseFixConfiguration.maxScrollSpeed,
                    step: 0.05
                )
                .controlSize(.small)
            }

            Toggle(isOn: $utility.configuration.reverseScrollDirection) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Reverse Mouse Scroll")
                        .font(.system(size: 12))
                    Text("Flips mouse wheel while keeping trackpad natural")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.checkbox)

            Toggle(isOn: $utility.configuration.buttonRemappingEnabled) {
                Text("Button Remapping & Drag Gestures")
                    .font(.system(size: 12))
            }
            .toggleStyle(.checkbox)

            Toggle(
                isOn: Binding(
                    get: { utility.configuration.pointerMode == .custom && utility.configuration.disablePointerAcceleration },
                    set: { utility.setLinearPointerQuickToggle($0) }
                )
            ) {
                Text("Disable Pointer Acceleration")
                    .font(.system(size: 12))
            }
            .toggleStyle(.checkbox)
        }
        .disabled(!utility.isEnabled)
        .opacity(utility.isEnabled ? 1.0 : 0.55)
    }

    private var iconTint: Color {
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
