import AppKit
import SwiftUI

public struct GeneralSettingsView: View {
    @Bindable var preferences: AppPreferences
    @Bindable var registry: UtilityRegistry
    @Bindable var launchAtLogin: LaunchAtLoginManager
    @Bindable var updateManager: AppUpdateManager
    @Bindable var boringNotchBridge: BoringNotchBridge
    let onSelectUtility: (String) -> Void
    let onOpenUtilitiesOverview: () -> Void
    let onQuit: () -> Void

    public init(
        preferences: AppPreferences,
        registry: UtilityRegistry,
        launchAtLogin: LaunchAtLoginManager,
        updateManager: AppUpdateManager,
        boringNotchBridge: BoringNotchBridge,
        onSelectUtility: @escaping (String) -> Void,
        onOpenUtilitiesOverview: @escaping () -> Void = {},
        onQuit: @escaping () -> Void
    ) {
        self.preferences = preferences
        self.registry = registry
        self.launchAtLogin = launchAtLogin
        self.updateManager = updateManager
        self.boringNotchBridge = boringNotchBridge
        self.onSelectUtility = onSelectUtility
        self.onOpenUtilitiesOverview = onOpenUtilitiesOverview
        self.onQuit = onQuit
    }

    public var body: some View {
        let _ = registry.metadataRevision

        Form {
            Section("Startup") {
                Toggle(
                    "Launch at Login",
                    isOn: Binding(
                        get: { launchAtLogin.isEnabled },
                        set: { launchAtLogin.setEnabled($0) }
                    )
                )

                if !launchAtLogin.statusDescription.isEmpty {
                    Text(launchAtLogin.statusDescription)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if let error = launchAtLogin.lastErrorMessage {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }

            Section("Menu Bar Hub") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Open Hub Shortcut")
                        Text("Opens the hub with search ready. Use the arrow keys and Return to pick a utility.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    HotkeyRecorderControl(
                        shortcut: $preferences.hubShortcut,
                        excludingBindingID: "hotkey.hub.toggle"
                    )
                }

                if preferences.hubShortcutRegistrationFailed {
                    Text("That shortcut could not be registered because another app or macOS already uses it.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                Picker("Menu Bar Icon", selection: $preferences.menuBarIcon) {
                    ForEach(MenuBarIconStyle.allCases) { style in
                        Label(style.title, systemImage: style.symbolName)
                            .tag(style)
                    }
                }

                Picker("Utility Icon Click", selection: $preferences.tileClickBehavior) {
                    ForEach(UtilityTileClickBehavior.allCases) { behavior in
                        Text(behavior.title).tag(behavior)
                    }
                }
                Text(preferences.tileClickBehavior.hint)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Toggle("Close Utility Bar After Quick Toggle", isOn: $preferences.autoCloseAfterQuickToggle)

                let pinnedCount = preferences.pinningState.effectivePinnedIDs(
                    registeredIDs: registry.entries.map(\.id)
                ).count
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Individual Menu Bar Icons")
                        Text(
                            pinnedCount == 0
                                ? "Use the pin button in Utilities or the “Show in Menu Bar” toggle in any utility to show it individually."
                                : "\(pinnedCount) \(pinnedCount == 1 ? "utility is" : "utilities are") shown individually in the menu bar."
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if pinnedCount > 0 {
                        Button("Hide All") {
                            preferences.unpinAllUtilities()
                        }
                        .controlSize(.small)
                    }
                }
            }

            Section("Notch") {
                HStack(spacing: 8) {
                    Circle()
                        .fill(boringNotchBridge.isBoringNotchRunning ? Color.green : Color.secondary.opacity(0.45))
                        .frame(width: 8, height: 8)
                    Text(boringNotchBridge.isIntegratedNotchActive
                         ? "Notch active inside dieuthyno"
                         : (boringNotchBridge.isBoringNotchRunning ? "Connected to boring.notch" : "Notch is turned off"))
                    Spacer()
                    Button("Notch Settings…") {
                        onSelectUtility("notch")
                    }
                    .controlSize(.small)
                }

                Toggle(
                    "Hide Menu Bar Icon While Notch Is Active",
                    isOn: $preferences.hideMenuBarIconWhenBoringNotchRunning
                )
                Text("Hides the main dieuthyno menu bar icon while the integrated Notch is active, and restores it automatically if the Notch is disabled.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Utilities") {
                let utilities = registry.utilities
                let activeCount = utilities.filter { $0.healthState.isHealthyActive }.count
                let pinnedCount = utilities.filter { preferences.isUtilityEffectivelyPinned($0.id) }.count

                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(activeCount) of \(utilities.count) active")
                        Text(
                            pinnedCount == 0
                                ? "None pinned to the menu bar"
                                : "\(pinnedCount) pinned to the menu bar"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Manage Utilities…") {
                        onOpenUtilitiesOverview()
                    }
                    .controlSize(.small)
                }
            }

            Section("Updates") {
                Toggle("Automatically Check for Updates", isOn: $preferences.automaticallyCheckForUpdates)

                HStack(alignment: .center, spacing: 10) {
                    updateStatusSummary

                    Spacer()

                    updateActionButtons
                }

                if case .downloading(let progress) = updateManager.status {
                    VStack(alignment: .leading, spacing: 4) {
                        ProgressView(value: progress, total: 1.0)
                            .progressViewStyle(.linear)
                        Text("Downloading update… \(Int((progress * 100).rounded()))%")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }

                if case .installing = updateManager.status {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Verifying and installing update… dieuthyno will relaunch automatically.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if let release = updateManager.latestRelease,
                   updateManager.hasUpdate,
                   !release.noteLines.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Recent Changes")
                            .font(.caption)
                            .fontWeight(.semibold)
                            .foregroundStyle(.secondary)
                        ForEach(Array(release.noteLines.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                    .padding(.top, 2)
                }
            }

            Section("About") {
                HStack {
                    Text("Version")
                    Spacer()
                    Text(appVersionString)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }

                if let commit = Bundle.main.object(forInfoDictionaryKey: "DieuthynoBuildShortCommit") as? String,
                   !commit.isEmpty {
                    HStack {
                        Text("Build Commit")
                        Spacer()
                        Text(commit)
                            .foregroundStyle(.secondary)
                            .font(.system(.body, design: .monospaced))
                    }
                }

                HStack {
                    Spacer()
                    Button("Quit dieuthyno", role: .destructive) {
                        onQuit()
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            launchAtLogin.refresh()
        }
    }

    private var appVersionString: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "\(short) (\(build))"
    }

    @ViewBuilder
    private var updateStatusSummary: some View {
        switch updateManager.status {
        case .idle:
            VStack(alignment: .leading, spacing: 2) {
                Text("Installed: \(updateManager.installedBuildLabel)")
                if let lastChecked = updateManager.lastChecked {
                    Text("Last checked \(lastChecked.formatted(date: .omitted, time: .shortened))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

        case .checking:
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Checking for updates…")
                    .foregroundStyle(.secondary)
            }

        case .upToDate:
            VStack(alignment: .leading, spacing: 2) {
                Label("dieuthyno is up to date", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Text(updateManager.installedBuildLabel)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

        case .updateAvailable:
            VStack(alignment: .leading, spacing: 2) {
                if let release = updateManager.latestRelease {
                    let sizeSuffix = release.formattedSize.map { " · \($0)" } ?? ""
                    Text("Update available: \(release.shortSha)\(sizeSuffix)")
                        .fontWeight(.medium)
                    if !release.title.isEmpty {
                        Text(release.title)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                } else {
                    Text("Update available")
                        .fontWeight(.medium)
                }
            }

        case .downloading:
            Text("Downloading latest build…")
                .foregroundStyle(.secondary)

        case .installing:
            Text("Installing update…")
                .foregroundStyle(.secondary)

        case .failed(let message):
            VStack(alignment: .leading, spacing: 2) {
                Label("Update failed", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var updateActionButtons: some View {
        HStack(spacing: 8) {
            if updateManager.isDownloading {
                Button("Cancel") {
                    updateManager.cancelUpdate()
                }
                .controlSize(.small)
            } else if updateManager.hasUpdate && !updateManager.isInstalling {
                Button("Release Notes") {
                    updateManager.openReleasePage()
                }
                .controlSize(.small)

                Button("Install & Relaunch") {
                    updateManager.downloadAndInstallUpdate()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            } else {
                Button("Check for Updates") {
                    updateManager.checkForUpdates(userInitiated: true)
                }
                .controlSize(.small)
                .disabled(updateManager.isChecking || updateManager.isInstalling)
            }
        }
    }
}
