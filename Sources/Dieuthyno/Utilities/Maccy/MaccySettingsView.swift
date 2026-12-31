import AppKit
import DieuthynoCore
import DieuthynoNotch
import SwiftUI

public struct MaccySettingsView: View {
    @Bindable var utility: MaccyUtility
    @State private var notchClipboardEnabled = DieuthynoManager.shared.isNotchClipboardEnabled

    public init(utility: MaccyUtility) {
        self.utility = utility
    }

    public var body: some View {
        Form {
            headerSection
            statusSection
            notchClipboardSection
            triggeringSection
            menuBarSection
            permissionsSection
        }
        .formStyle(.grouped)
        .onAppear {
            notchClipboardEnabled = DieuthynoManager.shared.isNotchClipboardEnabled
            utility.refreshPermissions()
        }
    }

    // MARK: - Notch Clipboard

    private var notchClipboardSection: some View {
        Section {
            Toggle(isOn: Binding(
                get: { notchClipboardEnabled },
                set: { newValue in
                    notchClipboardEnabled = newValue
                    DieuthynoManager.shared.isNotchClipboardEnabled = newValue
                }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Show Clipboard History in Notch")
                    Text("Adds a Clipboard tab to the Notch with your recent Maccy entries.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            HStack {
                Text("Item count, shortcut, and database options live in the Notch's Clipboard settings.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Open Notch Clipboard Settings…") {
                    NotchHostActions.shared.openSettings?(.clipboard)
                }
                .controlSize(.small)
            }
        } header: {
            SettingsSectionTitle("Notch Clipboard")
        }
    }

    private var privacyNote: String {
        if notchClipboardEnabled {
            return "Notch Clipboard is on: dieuthyno reads Maccy's local SQLite history database on this Mac, in read-only mode, to show your recent clipboard entries inside the Notch. Nothing leaves your Mac, and dieuthyno never changes or stores a copy of your history."
        }
        return "Notch Clipboard is off: dieuthyno only presses Maccy's shortcut and reads Maccy's preference file to find it. It does not read your clipboard history."
    }

    // MARK: - Header

    private var headerSection: some View {
        UtilitySettingsHeader(
            title: "Maccy Clipboard",
            subtitle: utility.statusLine,
            symbolName: utility.descriptor.symbolName,
            tint: headerTint,
            isEnabled: $utility.isEnabled
        ) {
            Text(privacyNote)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var headerTint: Color {
        switch utility.healthState {
        case .active:
            return .accentColor
        case .needsPermission, .error:
            return .orange
        case .disabled:
            return .secondary
        }
    }

    // MARK: - Status

    private var statusSection: some View {
        Section {
            LabeledContent("Installed") {
                if let url = utility.maccyApplicationURL {
                    Text(url.path)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                } else {
                    Text("Not installed")
                        .foregroundStyle(.orange)
                }
            }

            if utility.isInstalled {
                HStack {
                    Text("Running")
                    Spacer()
                    Text(utility.isRunning ? "Yes" : "No")
                        .foregroundStyle(utility.isRunning ? .green : .secondary)
                    if utility.isRunning {
                        Button("Quit") {
                            utility.quitMaccy()
                        }
                        .controlSize(.small)
                    } else {
                        Button(utility.isBusyWithMaccy ? "Launching…" : "Launch Maccy") {
                            utility.launchMaccy()
                        }
                        .controlSize(.small)
                        .disabled(utility.isBusyWithMaccy)
                    }
                }

                LabeledContent("Edition") {
                    Text(distributionLabel)
                        .foregroundStyle(.secondary)
                }

                if utility.isMaccySandboxed {
                    Text("Sandboxed Maccy (Maccy 2.x and App Store) keeps its settings in a private container, so changes to Maccy's own settings, such as hiding its menu bar icon, have to be made in Maccy.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if utility.maccyPreferences.pasteByDefault {
                    Text("Maccy pastes the selected item automatically.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                HStack {
                    Text("Maccy is a clipboard manager for macOS. Install it to use this utility.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Get Maccy…") {
                        utility.openMaccyWebsite()
                    }
                    .controlSize(.small)
                }
            }

            HStack {
                if let message = utility.lastActionMessage {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button("Refresh") {
                    utility.refreshMaccyState()
                }
                .controlSize(.small)
            }
        } header: {
            SettingsSectionTitle("Maccy Status")
        }
    }

    private var distributionLabel: String {
        if utility.isMaccyAppStoreBuild {
            return "App Store (sandboxed)"
        }
        return utility.isMaccySandboxed
            ? "Direct download or Homebrew (sandboxed)"
            : "Direct download or Homebrew"
    }

    // MARK: - Triggering

    private var triggeringSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                LabeledContent("Maccy Shortcut") {
                    if let detected = utility.maccyPreferences.popupShortcut {
                        Text(detected.displayString)
                            .font(.system(.body, design: .monospaced))
                            .foregroundStyle(.secondary)
                    } else if utility.isMaccyPreferencesBlocked {
                        Text("Blocked by macOS")
                            .foregroundStyle(.orange)
                    } else {
                        Text("Not detected · assuming \(MaccyDefaultsParser.defaultPopupShortcut.displayString)")
                            .foregroundStyle(.secondary)
                    }
                }

                if utility.isMaccyPreferencesBlocked {
                    Text(
                        utility.configuration.customPopupShortcut != nil
                            ? "macOS blocked dieuthyno from reading Maccy's container settings. Using your Custom Popup Shortcut below, or grant access to auto-detect changes."
                            : "macOS blocked dieuthyno from reading Maccy's container settings, so it's assuming \(MaccyDefaultsParser.defaultPopupShortcut.displayString). Allow access to detect your shortcut automatically, or set Custom Popup Shortcut below."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 6) {
                        Button(utility.isRequestingPreferencesAccess ? "Requesting…" : "Allow Access") {
                            utility.requestMaccyPreferencesAccess()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(utility.isRequestingPreferencesAccess)

                        Button("Full Disk Access…") {
                            utility.openFullDiskAccessSettings()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Custom Popup Shortcut")
                        Text("Only needed if dieuthyno can't read Maccy's shortcut. It must match the shortcut set in Maccy.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    HotkeyRecorderControl(
                        shortcut: Binding(
                            get: { utility.configuration.customPopupShortcut },
                            set: { utility.setCustomPopupShortcut($0) }
                        ),
                        mode: .globalShortcut,
                        placeholder: "Use Detected"
                    )
                }
            }

            Toggle(isOn: $utility.configuration.autoLaunchMaccyIfNotRunning) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Launch Maccy If Not Running")
                    Text("Starts Maccy in the background first, then opens its history.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Toggle(isOn: $utility.configuration.openMaccyOnTileClick) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Open Maccy Directly on Click")
                    Text("Clicking the Clipboard tile or its pinned menu bar icon opens Maccy right away. Option-click or right-click opens these controls instead.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Additional dieuthyno Shortcut")
                        Text("An extra global shortcut handled by dieuthyno that opens Maccy's history.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    HotkeyRecorderControl(
                        shortcut: Binding(
                            get: { utility.configuration.dieuthynoTriggerShortcut },
                            set: { utility.setDieuthynoTriggerShortcut($0) }
                        ),
                        excludingBindingID: utility.settingsShortcuts.first?.id
                    )
                }

                if utility.hasConflictingTriggerShortcut {
                    Text("This shortcut matches Maccy's own popup shortcut (\(utility.effectiveShortcut.displayString)), which would cause a loop. Choose a different combination.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                } else if utility.hotkeyRegistrationFailed {
                    Text("This shortcut is already in use by macOS or another app. Choose a different combination.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
        } header: {
            SettingsSectionTitle("Triggering")
        }
        .disabled(!utility.isEnabled)
    }

    // MARK: - Menu Bar

    private var menuBarSection: some View {
        UtilityMenuBarPinSection(utilityID: utility.id, utilityName: utility.descriptor.name) {
            if utility.isMaccySandboxed {
                LabeledContent("Maccy's Menu Bar Icon") {
                    if utility.isMaccyPreferencesBlocked {
                        Text("Unavailable (access blocked)")
                            .foregroundStyle(.secondary)
                    } else {
                        Text(utility.maccyPreferences.showInStatusBar ? "Visible" : "Hidden")
                            .foregroundStyle(.secondary)
                    }
                }
                Text("To keep only dieuthyno in the menu bar, turn off the menu bar icon in Maccy's Settings.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Toggle(isOn: Binding(
                    get: { !utility.maccyPreferences.showInStatusBar },
                    set: { utility.setMaccyMenuBarIconVisible(!$0) }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Hide Maccy's Menu Bar Icon")
                        Text("Maccy keeps working in the background and dieuthyno opens it for you.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(!utility.isInstalled)

                Toggle(isOn: Binding(
                    get: { utility.maccyPreferences.ignoreEvents },
                    set: { utility.setMaccyClipboardCapturePaused($0) }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Pause Clipboard Capture")
                        Text("Temporarily stop Maccy from recording new clipboard entries.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(!utility.isInstalled)
            }

            if utility.needsMaccyRestart && utility.isRunning {
                HStack {
                    Text("Restart Maccy for this change to take effect.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Spacer()
                    Button(utility.isBusyWithMaccy ? "Restarting…" : "Restart Maccy") {
                        utility.restartMaccy()
                    }
                    .controlSize(.small)
                    .disabled(utility.isBusyWithMaccy)
                }
            }
        }
    }

    // MARK: - Permissions

    private var permissionsSection: some View {
        Section {
            AccessibilityPermissionRow(
                permissionManager: utility.permissionManager,
                grantedDetail: "Granted — dieuthyno can press Maccy's shortcut to open its history.",
                deniedDetail: "Required to press Maccy's shortcut for you.",
                onGrant: { utility.requestAccessibilityPermission() },
                onReset: { utility.resetAndRequestAccessibilityPermission() }
            )
        } header: {
            SettingsSectionTitle("Permissions")
        }
    }
}
