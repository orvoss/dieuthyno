import DieuthynoCore
import SwiftUI

public struct KeyboardLockPopoverView: View {
    @Bindable var utility: KeyboardLockUtility
    let openSettings: () -> Void

    public init(utility: KeyboardLockUtility, openSettings: @escaping () -> Void) {
        self.utility = utility
        self.openSettings = openSettings
    }

    public var body: some View {
        UtilityPopoverShell(
            title: utility.descriptor.name,
            subtitle: utility.statusLine,
            symbolName: utility.menuBarSymbolName,
            tint: iconTint,
            isEnabled: $utility.isEnabled,
            openSettings: openSettings,
            content: {
                VStack(alignment: .leading, spacing: DieuthynoMetrics.popoverSectionSpacing) {
                    statusBanner

                    primaryLockSection

                    autoUnlockSection

                    scopeSection

                    if utility.configuration.showHardwareKeyNote {
                        hardwareKeyNote
                    }

                    footerNotes
                }
            },
            footerLeading: {
                if let shortcut = utility.configuration.toggleHotkey {
                    Text(shortcut.displayString)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(Color.primary.opacity(0.06))
                        )
                }
            }
        )
        .onAppear {
            utility.refreshPermissions()
            utility.refreshHardwareSnapshot()
        }
    }

    // MARK: - Permission / Error Banner

    @ViewBuilder
    private var statusBanner: some View {
        switch utility.healthState {
        case .needsPermission:
            AccessibilityPermissionBanner(
                permissionManager: utility.permissionManager,
                reason: "Allow dieuthyno in Accessibility settings so it can temporarily block keystrokes while you clean.",
                onGrant: { utility.requestAccessibilityPermission() },
                onReset: { utility.resetAndRequestAccessibilityPermission() }
            )

        case .error(let message):
            DieuthynoBanner(tint: .orange, padding: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(.orange)
                        .font(.system(size: 12))
                    Text(message)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

        case .active, .disabled:
            EmptyView()
        }
    }

    // MARK: - Primary Lock / Unlock

    @ViewBuilder
    private var primaryLockSection: some View {
        if utility.isLocked {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 8) {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.orange)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Keyboard Locked")
                            .font(.system(size: 12.5, weight: .semibold))

                        HStack(spacing: 8) {
                            if let remaining = utility.remainingSeconds {
                                HStack(spacing: 3) {
                                    Image(systemName: "timer")
                                        .font(.system(size: 10))
                                    Text(KeyboardLockStateMachine.formatCountdown(seconds: remaining))
                                        .monospacedDigit()
                                }
                                .foregroundStyle(.orange)
                            } else {
                                Text("Manual unlock")
                                    .foregroundStyle(.secondary)
                            }

                            if utility.configuration.showBlockedKeyCount {
                                HStack(spacing: 3) {
                                    Image(systemName: "hand.raised.fill")
                                        .font(.system(size: 9.5))
                                    Text("\(utility.blockedEventCount) blocked")
                                        .monospacedDigit()
                                }
                                .foregroundStyle(.secondary)
                            }
                        }
                        .font(.system(size: 11))
                    }

                    Spacer()
                }

                Button {
                    utility.unlockKeyboard(reason: .manual)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "lock.open.fill")
                            .font(.system(size: 12, weight: .semibold))
                        Text("Unlock Keyboard")
                            .font(.system(size: 12.5, weight: .semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .controlSize(.regular)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: DieuthynoMetrics.tileCornerRadius, style: .continuous)
                    .fill(DieuthynoSurface.bannerFill(.orange))
            )
            .overlay(
                RoundedRectangle(cornerRadius: DieuthynoMetrics.tileCornerRadius, style: .continuous)
                    .strokeBorder(Color.orange.opacity(0.32), lineWidth: 1)
            )
        } else {
            Button {
                utility.lockKeyboard()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 12, weight: .semibold))
                    Text("Lock Keyboard for Cleaning")
                        .font(.system(size: 12.5, weight: .semibold))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 7)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
            .disabled(!utility.isEnabled || !utility.permissionManager.isTrusted)
        }
    }

    // MARK: - Auto-Unlock Timer

    private var autoUnlockSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Auto-Unlock Timer")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(KeyboardLockConfiguration.formatAutoUnlockPreset(utility.configuration.autoUnlockSeconds))
                    .font(.system(size: 11, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 3)
            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(KeyboardLockConfiguration.autoUnlockPresets, id: \.self) { seconds in
                    let isSelected = utility.configuration.autoUnlockSeconds == seconds
                    Button {
                        utility.configuration.autoUnlockSeconds = seconds
                    } label: {
                        Text(KeyboardLockConfiguration.formatAutoUnlockPreset(seconds))
                            .font(.system(size: 11.5, weight: .medium))
                            .monospacedDigit()
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(isSelected ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.06))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .strokeBorder(
                                        isSelected ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.08),
                                        lineWidth: 1
                                    )
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .disabled(!utility.isEnabled)
        .opacity(utility.isEnabled ? 1.0 : 0.55)
    }

    // MARK: - Scope

    private var scopeSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Keyboard Scope")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)

            Picker("Keyboard Scope", selection: $utility.configuration.lockScope) {
                ForEach(KeyboardLockScope.allCases) { scope in
                    Text(scope.shortName).tag(scope)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .controlSize(.small)

            if utility.configuration.lockScope == .builtInOnly
                && utility.hardwareSnapshot.hasAmbiguousBuiltInClassification {
                HStack(alignment: .top, spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.orange)
                        .padding(.top, 1)
                    Text("Built-in and external keyboards share the same macOS type ID; use All Keyboards for guaranteed protection.")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .disabled(!utility.isEnabled)
        .opacity(utility.isEnabled ? 1.0 : 0.55)
    }

    // MARK: - Hardware Note

    private var hardwareKeyNote: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 10.5))
                .foregroundStyle(.orange.opacity(0.85))
                .padding(.top, 1)
            Text("Mouse and trackpad stay active. Hardware Power / Touch ID presses cannot be blocked by macOS.")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Footer Notes

    @ViewBuilder
    private var footerNotes: some View {
        if utility.hotkeyRegistrationFailed {
            Text("Toggle shortcut is already in use by another app.")
                .font(.system(size: 10.5))
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }

        if !utility.isLocked, let reason = utility.lastUnlockReason, reason.isFailsafe {
            HStack(spacing: 5) {
                Image(systemName: "info.circle")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                Text(reason.displayMessage)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private var iconTint: Color {
        if utility.isLocked {
            return .orange
        }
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
