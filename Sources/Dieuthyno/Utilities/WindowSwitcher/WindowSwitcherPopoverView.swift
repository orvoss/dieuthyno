import DieuthynoCore
import SwiftUI

public struct WindowSwitcherPopoverView: View {
    @Bindable var utility: WindowSwitcherUtility
    let openSettings: () -> Void

    public init(utility: WindowSwitcherUtility, openSettings: @escaping () -> Void) {
        self.utility = utility
        self.openSettings = openSettings
    }

    public var body: some View {
        UtilityPopoverShell(
            title: utility.descriptor.name,
            subtitle: utility.statusLine,
            symbolName: utility.descriptor.symbolName,
            tint: iconTint,
            isEnabled: $utility.isEnabled,
            width: DieuthynoMetrics.popoverWidth,
            openSettings: openSettings,
            content: {
                statusBanner

                if utility.isEnabled {
                    openSwitcherButton

                    Divider()
                        .opacity(0.6)

                    controlsSection
                } else {
                    Text("Turn on Window Switcher to cycle between individual windows with \(utility.configuration.triggerShortcut.displayString) and quick keyboard actions.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            },
            footerLeading: {
                triggerChip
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
            VStack(alignment: .leading, spacing: 6) {
                AccessibilityPermissionBanner(
                    permissionManager: utility.permissionManager,
                    reason: "Grant access to switch and manage windows.",
                    onGrant: { utility.requestAccessibilityPermission() },
                    onReset: { utility.resetAndRequestAccessibilityPermission() }
                )

                Button("Check Again") {
                    utility.refreshPermissions()
                }
                .buttonStyle(.link)
                .font(.system(size: 11))
                .disabled(utility.permissionManager.isResettingPermission)
            }

        case .error:
            DieuthynoBanner(tint: .orange, padding: 9) {
                HStack(spacing: 8) {
                    Image(systemName: "bolt.slash.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.orange)
                    Text("Window Switcher event tap is paused.")
                        .font(.system(size: 11.5))
                    Spacer()
                    Button("Restart") {
                        utility.restartTap()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

        case .active, .disabled:
            EmptyView()
        }
    }

    private var openSwitcherButton: some View {
        Button {
            utility.openSwitcherNow()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "macwindow.on.rectangle")
                    .font(.system(size: 12, weight: .semibold))
                Text("Open Switcher")
                    .font(.system(size: 12, weight: .medium))
                Spacer()
                Text(utility.configuration.triggerShortcut.displayString)
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(Color.primary.opacity(0.08))
                    )
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.accentColor.opacity(0.14))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(0.32), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .disabled(!utility.permissionManager.isTrusted)
        .opacity(utility.permissionManager.isTrusted ? 1 : 0.5)
    }

    private var controlsSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("Window Scope")
                    .font(.system(size: 11.5))
                Spacer()
                Picker("", selection: $utility.configuration.filterScope) {
                    ForEach(WindowFilterScope.allCases) { scope in
                        Text(scope.displayName).tag(scope)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .controlSize(.small)
                .frame(maxWidth: 140)
            }

            Toggle(isOn: $utility.configuration.showWindowThumbnails) {
                Text("Show Live Thumbnails")
                    .font(.system(size: 11.5))
            }
            .toggleStyle(.switch)
            .controlSize(.mini)

            if utility.configuration.showWindowThumbnails && !utility.hasScreenRecordingPermission {
                DieuthynoBanner(tint: .orange, padding: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: "rectangle.dashed.badge.record")
                            .font(.system(size: 12))
                            .foregroundStyle(.orange)

                        Text("Screen Recording needed for previews.")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)

                        Spacer(minLength: 4)

                        Button("Grant") {
                            utility.requestScreenRecordingPermission()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                }
            }
        }
    }

    private var triggerChip: some View {
        Text(utility.configuration.triggerShortcut.displayString)
            .font(.system(size: 10.5, design: .monospaced))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(DieuthynoSurface.subtleFill)
            )
    }

    private var iconTint: Color {
        switch utility.healthState {
        case .active:
            return utility.descriptor.category.tint
        case .disabled:
            return .secondary
        case .needsPermission, .error:
            return .orange
        }
    }
}
