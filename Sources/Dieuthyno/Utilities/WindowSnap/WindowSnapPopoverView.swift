import DieuthynoCore
import SwiftUI

public struct WindowSnapPopoverView: View {
    @Bindable var utility: WindowSnapUtility
    let openSettings: () -> Void

    public init(utility: WindowSnapUtility, openSettings: @escaping () -> Void) {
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
                    quickSnapGrid

                    Divider()
                        .opacity(0.6)

                    quickToggles
                } else {
                    Text("Turn on Window Snap for keyboard shortcuts, edge-drag snapping, and modifier move/resize.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            },
            footerLeading: {
                modifierChip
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
                    reason: "Grant access so dieuthyno can position and resize windows.",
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
                    Text("Pointer snap event tap is paused.")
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

    private var quickSnapGrid: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Snap Active Window")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)

            actionRow([.leftHalf, .rightHalf, .topHalf, .bottomHalf])
            actionRow([.maximize, .almostMaximize, .center, .restore])
            actionRow([.topLeftQuarter, .topRightQuarter, .bottomLeftQuarter, .bottomRightQuarter])
            actionRow([.firstThird, .centerThird, .lastThird, .nextDisplay])
        }
        .disabled(!utility.permissionManager.isTrusted)
    }

    private func actionRow(_ actions: [WindowSnapAction]) -> some View {
        HStack(spacing: 6) {
            ForEach(actions) { action in
                Button {
                    utility.performSnap(action)
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: action.symbolName)
                            .font(.system(size: 12, weight: .medium))
                        Text(action.shortLabel)
                            .font(.system(size: 10, weight: .medium))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.primary.opacity(0.06))
                    )
                }
                .buttonStyle(.plain)
                .help(shortcutTooltip(for: action))
            }
        }
    }

    private var quickToggles: some View {
        VStack(spacing: 6) {
            Toggle(isOn: $utility.configuration.dragToEdgeEnabled) {
                Text("Drag to Screen Edge")
                    .font(.system(size: 11.5))
            }
            .toggleStyle(.switch)
            .controlSize(.mini)

            Toggle(isOn: $utility.configuration.modifierMoveEnabled) {
                Text("Hold \(utility.configuration.dragModifierPreset.compactSymbol) to Move Windows")
                    .font(.system(size: 11.5))
            }
            .toggleStyle(.switch)
            .controlSize(.mini)

            Toggle(isOn: $utility.configuration.modifierResizeEnabled) {
                Text("Hold \(utility.configuration.dragModifierPreset.compactSymbol) to Resize Windows")
                    .font(.system(size: 11.5))
            }
            .toggleStyle(.switch)
            .controlSize(.mini)
        }
    }

    private var modifierChip: some View {
        Text("\(utility.configuration.dragModifierPreset.compactSymbol) drag")
            .font(.system(size: 10.5, design: .monospaced))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(DieuthynoSurface.subtleFill)
            )
    }

    private func shortcutTooltip(for action: WindowSnapAction) -> String {
        if let shortcut = utility.configuration.shortcuts[action] {
            return "\(action.displayName) (\(shortcut.displayString))"
        }
        return action.displayName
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
