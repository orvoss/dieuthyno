import DieuthynoCore
import SwiftUI

public struct KeyboardLockSettingsView: View {
    @Bindable var utility: KeyboardLockUtility

    public init(utility: KeyboardLockUtility) {
        self.utility = utility
    }

    public var body: some View {
        Form {
            headerSection
            if !utility.permissionManager.isTrusted || utility.lastErrorMessage != nil {
                permissionSection
            }
            UtilityMenuBarPinSection(utilityID: utility.id, utilityName: utility.descriptor.name)
            shortcutSection
            cleaningBehaviorSection
            hudSection
        }
        .formStyle(.grouped)
        .onAppear {
            utility.refreshPermissions()
            utility.refreshHardwareSnapshot()
        }
    }

    // MARK: - Header

    private var headerSection: some View {
        UtilitySettingsHeader(
            title: utility.descriptor.name,
            subtitle: utility.statusLine,
            symbolName: utility.menuBarSymbolName,
            tint: headerTint,
            isEnabled: $utility.isEnabled
        ) {
            HStack {
                Text("Blocks keystrokes, modifier keys, and media/brightness/volume keys while leaving your mouse and trackpad active. Zero background overhead when unlocked.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Spacer(minLength: 8)

                if utility.isLocked {
                    Button {
                        utility.unlockKeyboard(reason: .manual)
                    } label: {
                        Label("Unlock", systemImage: "lock.open.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .controlSize(.small)
                } else {
                    Button {
                        utility.lockKeyboard()
                    } label: {
                        Label("Lock Now", systemImage: "lock.fill")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!utility.isEnabled || !utility.permissionManager.isTrusted)
                }
            }
        }
    }

    // MARK: - Accessibility Permission

    private var permissionSection: some View {
        SettingsGroup("Accessibility Permission") {
            AccessibilityPermissionRow(
                permissionManager: utility.permissionManager,
                grantedDetail: "dieuthyno can suppress keyboard events while locked.",
                deniedDetail: "Accessibility permission is required so dieuthyno can suppress keyboard events while locked.",
                onGrant: { utility.requestAccessibilityPermission() },
                onReset: { utility.resetAndRequestAccessibilityPermission() }
            )

            if let errorMessage = utility.lastErrorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }

    // MARK: - Cleaning Behavior

    private var cleaningBehaviorSection: some View {
        SettingsGroup("Cleaning Behavior") {
            Picker("Keyboard Scope", selection: $utility.configuration.lockScope) {
                ForEach(KeyboardLockScope.allCases) { scope in
                    Text(scope.displayName).tag(scope)
                }
            }

            Text(utility.configuration.lockScope.description)
                .font(.caption)
                .foregroundStyle(.secondary)

            Text(detectedHardwareSummary)
                .font(.caption)
                .foregroundStyle(.secondary)

            if utility.configuration.lockScope == .builtInOnly
                && utility.hardwareSnapshot.hasAmbiguousBuiltInClassification {
                Label(
                    "Your external keyboard shares the same macOS keyboard type ID as the built-in keyboard, so Built-In Only cannot reliably distinguish them. Use All Keyboards for guaranteed cleaning protection.",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.caption)
                .foregroundStyle(.orange)
            }

            Picker("Auto-Unlock Timer", selection: $utility.configuration.autoUnlockSeconds) {
                ForEach(autoUnlockPickerOptions, id: \.self) { seconds in
                    Text(KeyboardLockConfiguration.formatAutoUnlockLongLabel(seconds)).tag(seconds)
                }
            }

            Text("Built-in failsafes automatically unlock your keyboard on system sleep, display sleep, screen lock, Accessibility revocation, or app quit.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var autoUnlockPickerOptions: [Int] {
        var options = KeyboardLockConfiguration.autoUnlockPresets
        let current = utility.configuration.autoUnlockSeconds
        if !options.contains(current) {
            options.append(current)
            options.sort()
        }
        return options
    }

    private var detectedHardwareSummary: String {
        let hw = utility.hardwareSnapshot
        switch (hw.hasBuiltInKeyboard, hw.hasExternalKeyboard) {
        case (true, true):
            return "Detected hardware: Built-in keyboard and external keyboard."
        case (true, false):
            return "Detected hardware: Built-in keyboard."
        case (false, true):
            return "Detected hardware: External keyboard only."
        case (false, false):
            return "Detected hardware: No HID keyboards reported yet."
        }
    }

    // MARK: - Floating HUD

    private var hudSection: some View {
        SettingsGroup("Locked State Banner") {
            Toggle(
                "Show Floating Unlock Banner While Locked",
                isOn: $utility.configuration.showFloatingHUD
            )

            Toggle(
                "Show Blocked Keystroke Counter",
                isOn: $utility.configuration.showBlockedKeyCount
            )

            Toggle(
                "Show Hardware Power / Touch ID Note",
                isOn: $utility.configuration.showHardwareKeyNote
            )

            Text("Hardware Power and Touch ID presses are handled by macOS at the kernel level and cannot be suppressed by any app.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Global Shortcut

    private var shortcutSection: some View {
        SettingsGroup("Global Shortcut") {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Toggle Keyboard Clean Lock")
                    Text("Locks or unlocks the keyboard from anywhere on macOS.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                HotkeyRecorderControl(
                    shortcut: $utility.configuration.toggleHotkey,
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

    private var headerTint: Color {
        if utility.isLocked {
            return .orange
        }
        switch utility.healthState {
        case .active:
            return .accentColor
        case .needsPermission, .error:
            return .orange
        case .disabled:
            return .secondary
        }
    }
}
