import DieuthynoCore
import SwiftUI

public struct ForceClickPopoverView: View {
    @Bindable var utility: ForceClickUtility
    let openSettings: () -> Void

    public init(utility: ForceClickUtility, openSettings: @escaping () -> Void) {
        self.utility = utility
        self.openSettings = openSettings
    }

    public var body: some View {
        UtilityPopoverShell(
            title: utility.descriptor.name,
            subtitle: "Force Click → Middle Click",
            symbolName: utility.descriptor.symbolName,
            tint: iconTint,
            isEnabled: $utility.isEnabled,
            openSettings: openSettings,
            content: {
                statusBanner

                if utility.permissionManager.isSystemForceClickSuppressed && utility.isEnabled {
                    trackpadTipBanner
                }

                Divider()
                    .opacity(0.6)

                quickControls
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
                reason: "Allow dieuthyno in Accessibility settings so it can turn Force Clicks into middle clicks. If it already looks enabled, use Reset Entry.",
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
            DieuthynoBanner(tint: .green, padding: 8) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(Color.green)
                        .frame(width: 7, height: 7)
                    Text("Listening on trackpad")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if utility.sessionMiddleClickCount > 0 {
                        let count = utility.sessionMiddleClickCount
                        Text("\(count) \(count == 1 ? "click" : "clicks")")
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
            DieuthynoCard(horizontalPadding: 8, verticalPadding: 8) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(Color.secondary.opacity(0.45))
                        .frame(width: 7, height: 7)
                    Text("Force Click middle-click is off")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            }
        }
    }

    private var trackpadTipBanner: some View {
        DieuthynoBanner(tint: .blue, padding: 8) {
          HStack(spacing: 8) {
            Image(systemName: "info.circle.fill")
                .foregroundStyle(.blue)
                .font(.system(size: 12))
            Text("Enable Force Click in macOS Trackpad Settings.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button("Open") {
                utility.permissionManager.openTrackpadSettings()
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
          }
        }
    }

    private var quickControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Trigger Timing")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)

                Picker("Trigger Timing", selection: $utility.configuration.triggerTiming) {
                    ForEach(ForceClickTriggerTiming.allCases) { timing in
                        Text(timing.title).tag(timing)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
            }

            Toggle(isOn: $utility.configuration.cancelLeftClick) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Cancel Left-Click")
                        .font(.system(size: 12))
                    Text("Prevents links from also opening in the current tab")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.checkbox)

            Toggle(isOn: $utility.configuration.extraHapticFeedback) {
                Text("Extra Haptic Tap")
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
