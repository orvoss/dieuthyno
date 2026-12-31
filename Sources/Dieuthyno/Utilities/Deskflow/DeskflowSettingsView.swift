import AppKit
import DieuthynoCore
import SwiftUI

public struct DeskflowSettingsView: View {
    @Bindable var utility: DeskflowUtility
    @State private var newTrustedSSID: String = ""

    public init(utility: DeskflowUtility) {
        self.utility = utility
    }

    public var body: some View {
        Form {
            enableSection
            statusSection
            controlsSection
            autoConnectSection
            overridesSection
            pairingSection
            menuBarSection
        }
        .formStyle(.grouped)
        .onAppear {
            utility.refreshStatus()
            utility.refreshNetworkState()
        }
    }

    // MARK: - Enable

    private var enableSection: some View {
        UtilitySettingsHeader(
            title: utility.descriptor.name,
            subtitle: utility.statusLine,
            symbolName: utility.descriptor.symbolName,
            tint: headerTint,
            isEnabled: $utility.isEnabled
        ) {
            Text("Control and monitor Deskflow keyboard and mouse sharing from dieuthyno with zero background polling.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Status

    private var statusSection: some View {
        Section {
            LabeledContent("Installed") {
                if let appPath = utility.snapshot.applicationPath {
                    Text(appPath)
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
                LabeledContent("Headless Core Binary") {
                    if let corePath = utility.snapshot.coreBinaryPath {
                        Text(corePath)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                    } else {
                        Text("Not found")
                            .foregroundStyle(.secondary)
                    }
                }

                HStack {
                    Text("Status")
                    Spacer()
                    Text(utility.snapshot.runState.displayName)
                        .foregroundStyle(utility.isSharingActive ? Color.green : Color.secondary)

                    if utility.isSharingActive {
                        Button(utility.isBusy ? "Stopping…" : "Stop") {
                            utility.stopSharing()
                        }
                        .controlSize(.small)
                        .disabled(utility.isBusy)

                        Button("Restart") {
                            utility.restartSharing()
                        }
                        .controlSize(.small)
                        .disabled(utility.isBusy || !utility.isEnabled)
                    } else {
                        Button(utility.isBusy ? "Starting…" : "Start") {
                            utility.startSharing()
                        }
                        .controlSize(.small)
                        .disabled(utility.isBusy || !utility.isEnabled)
                    }

                    Button("Open App") {
                        utility.openDeskflow()
                    }
                    .controlSize(.small)
                }

                LabeledContent("Active Role") {
                    Text(utility.effectiveRole.displayName)
                        .foregroundStyle(.secondary)
                }

                if let screenName = utility.effectiveScreenName {
                    LabeledContent("Screen Name") {
                        Text(screenName)
                            .font(.system(.body, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }

                if utility.effectiveRole == .client {
                    LabeledContent("Server Address") {
                        Text(utility.effectiveServerAddress ?? "Not configured")
                            .font(.system(.body, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }

                if utility.effectiveRole == .server {
                    let layout = utility.snapshot.settings.layout
                    LabeledContent("Configured Screens") {
                        Text(layout.screens.isEmpty ? "None detected" : layout.screens.joined(separator: ", "))
                            .foregroundStyle(.secondary)
                    }

                    if !layout.links.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Screen Links")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            ForEach(layout.links, id: \.self) { link in
                                Text(link.summary)
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                LabeledContent("Network & TLS") {
                    Text("Port \(utility.snapshot.settings.port) · \(utility.snapshot.settings.tlsStatusLabel)")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }

                if utility.snapshot.preferencesAccess == .permissionDenied {
                    Text("macOS blocked reading Deskflow's local preference file. Deskflow still works normally; use the Optional Overrides section below if you need headless deskflow-core to use specific values.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                HStack {
                    Text("Deskflow is an open-source keyboard and mouse sharing app. Install it to use this utility.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Download Deskflow…") {
                        utility.openDownloadPage()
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
                    utility.refreshStatus()
                    utility.refreshNetworkState()
                }
                .controlSize(.small)
            }
        } header: {
            SettingsSectionTitle("Installation & Status")
        }
    }

    // MARK: - Launch Mode & Controls

    private var controlsSection: some View {
        Section {
            Picker("Launch Mode", selection: $utility.configuration.launchMode) {
                ForEach(DeskflowLaunchMode.allCases, id: \.self) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }

            Text(utility.configuration.launchMode.subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)

            if utility.configuration.launchMode == .headlessCore && !utility.snapshot.hasCoreBinary && utility.isInstalled {
                Text("deskflow-core was not found inside Deskflow.app. Switch to Deskflow App mode or reinstall Deskflow.")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            Picker("Pinned Menu Bar Label", selection: $utility.configuration.menuBarLabelStyle) {
                ForEach(DeskflowMenuBarLabelStyle.allCases, id: \.self) { style in
                    Text(style.displayName).tag(style)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Toggle Sharing Shortcut")
                        Text("Starts or stops Deskflow sharing from anywhere in macOS.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    HotkeyRecorderControl(
                        shortcut: Binding(
                            get: { utility.configuration.toggleShortcut },
                            set: { utility.setToggleShortcut($0) }
                        ),
                        excludingBindingID: utility.settingsShortcuts.first?.id
                    )
                }

                if utility.hotkeyRegistrationFailed {
                    Text("This shortcut is already in use by macOS or another app. Choose a different combination.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
        } header: {
            SettingsSectionTitle("Controls & Menu Bar")
        }
        .disabled(!utility.isEnabled)
    }

    // MARK: - Network Auto-Connect

    private var autoConnectSection: some View {
        Section {
            Toggle("Auto-Start on Trusted Wi-Fi", isOn: $utility.configuration.autoConnectEnabled)

            if utility.configuration.autoConnectEnabled {
                if !utility.locationAuthorization.isAuthorized {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: "location.slash.fill")
                                .foregroundStyle(.orange)
                            Text("macOS 14+ requires Location Services permission to read Wi-Fi network names (SSIDs). dieuthyno never tracks or stores your location.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        HStack(spacing: 8) {
                            if utility.locationAuthorization == .notDetermined {
                                Button("Allow Location Access") {
                                    utility.requestLocationPermissionForAutoConnect()
                                }
                                .controlSize(.small)
                            }

                            Button("Open Location Settings…") {
                                utility.openLocationSettings()
                            }
                            .controlSize(.small)

                            Button("Recheck") {
                                utility.refreshNetworkState()
                            }
                            .controlSize(.small)
                        }
                    }
                }

                HStack {
                    LabeledContent("Current Wi-Fi") {
                        if let ssid = utility.currentWiFiSSID {
                            Text(ssid)
                                .font(.system(.body, design: .monospaced))
                                .foregroundStyle(.secondary)
                        } else if !utility.locationAuthorization.isAuthorized {
                            Text("Permission required")
                                .foregroundStyle(.orange)
                        } else {
                            Text("Not connected")
                                .foregroundStyle(.secondary)
                        }
                    }

                    if let ssid = utility.currentWiFiSSID,
                       !utility.configuration.matchesTrustedWiFiSSID(ssid) {
                        Button("Add Current") {
                            utility.addCurrentWiFiNetwork()
                        }
                        .controlSize(.small)
                    }
                }

                LabeledContent("Automation Status") {
                    if utility.autoConnectStatus.isPendingQuit {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            Text(utility.autoConnectStatusSummary(at: context.date))
                                .monospacedDigit()
                                .foregroundStyle(.orange)
                        }
                    } else {
                        Text(utility.autoConnectStatusSummary())
                            .foregroundStyle(autoConnectStatusColor)
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Trusted Wi-Fi Networks")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if utility.configuration.trustedWiFiSSIDs.isEmpty {
                        Text("No trusted networks added yet. Add your home or office Wi-Fi name below.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(utility.configuration.trustedWiFiSSIDs, id: \.self) { ssid in
                            HStack {
                                Image(systemName: "wifi")
                                    .font(.caption)
                                    .foregroundStyle(
                                        utility.currentWiFiSSID?.caseInsensitiveCompare(ssid) == .orderedSame
                                            ? Color.green
                                            : Color.secondary
                                    )
                                Text(ssid)
                                    .font(.system(.body, design: .monospaced))
                                Spacer()
                                Button {
                                    utility.removeTrustedWiFiSSID(ssid)
                                } label: {
                                    Image(systemName: "minus.circle.fill")
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .help("Remove \(ssid)")
                            }
                        }
                    }

                    HStack(spacing: 6) {
                        TextField(
                            "Wi-Fi network name (e.g. Home Wi-Fi)",
                            text: $newTrustedSSID
                        )
                        .onSubmit {
                            commitNewTrustedSSID()
                        }

                        Button("Add") {
                            commitNewTrustedSSID()
                        }
                        .controlSize(.small)
                        .disabled(newTrustedSSID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }

                Stepper(
                    value: $utility.configuration.disconnectGracePeriodMinutes,
                    in: DeskflowConfiguration.minDisconnectGracePeriodMinutes...DeskflowConfiguration.maxDisconnectGracePeriodMinutes
                ) {
                    LabeledContent("Quit After Off Network") {
                        Text("\(utility.configuration.disconnectGracePeriodMinutes) min")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
            }
        } header: {
            SettingsSectionTitle("Network Auto-Connect")
        } footer: {
            Text("Event-driven via CoreWLAN and macOS network notifications with zero background polling. Turn off Deskflow's own Launch at Login option so it only starts on trusted networks (and keep Start Core on Launch enabled if using Deskflow App mode).")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .disabled(!utility.isEnabled)
    }

    // MARK: - Optional Overrides

    private var overridesSection: some View {
        Section {
            Picker("Role Override", selection: roleOverrideBinding) {
                Text("Auto-detected (\(utility.snapshot.settings.role.displayName))").tag(DeskflowRole.unconfigured)
                Text("Server").tag(DeskflowRole.server)
                Text("Client").tag(DeskflowRole.client)
            }

            TextField(
                "Screen Name Override",
                text: optionalTextBinding(\.customScreenName),
                prompt: Text(utility.snapshot.settings.screenName ?? utility.snapshot.networkInfo.hostName)
            )

            TextField(
                "Client Server Address Override",
                text: optionalTextBinding(\.customServerAddress),
                prompt: Text(utility.snapshot.settings.serverAddress ?? "e.g. 192.168.1.10")
            )

            HStack {
                TextField(
                    "Server Config File Override",
                    text: optionalTextBinding(\.customServerConfigPath),
                    prompt: Text(utility.snapshot.detectedServerConfigPath ?? "~/Library/Deskflow/Deskflow.conf")
                )

                Button("Browse…") {
                    browseForServerConfig()
                }
                .controlSize(.small)
            }
        } header: {
            SettingsSectionTitle("Optional Overrides")
        } footer: {
            Text("Used for headless deskflow-core mode or when Deskflow's local settings are unavailable.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .disabled(!utility.isEnabled)
    }

    // MARK: - Pairing & Network

    private var pairingSection: some View {
        Section {
            HStack {
                LabeledContent("Primary LAN IP") {
                    Text(utility.snapshot.networkInfo.primaryIPv4 ?? "Unavailable")
                        .font(.system(.body, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                Button("Copy") {
                    utility.copyPairingAddress()
                }
                .controlSize(.small)
                .disabled(utility.snapshot.networkInfo.preferredPairingTarget == nil)
            }

            HStack {
                LabeledContent("Local Hostname") {
                    Text(utility.snapshot.networkInfo.hostName.isEmpty ? "Unavailable" : utility.snapshot.networkInfo.hostName)
                        .font(.system(.body, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                Button("Copy") {
                    utility.copyHostName()
                }
                .controlSize(.small)
                .disabled(utility.snapshot.networkInfo.hostName.isEmpty)
            }

            if let feedback = utility.copiedPairingFeedback {
                Text(feedback)
                    .font(.caption)
                    .foregroundStyle(.green)
            }
        } header: {
            SettingsSectionTitle("Pairing Info")
        }
    }

    // MARK: - Clean Menu Bar Workflow

    private var menuBarSection: some View {
        UtilityMenuBarPinSection(utilityID: utility.id, utilityName: utility.descriptor.name) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Deskflow.app adds its own icon to the macOS menu bar while running. You can tuck it behind dieuthyno's divider using Menu Bar Hider, or select Headless Core (deskflow-core) above to avoid Deskflow's menu bar icon entirely.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Button("Configure Menu Bar Hider") {
                    utility.openMenuBarHiderSettings()
                }
                .controlSize(.small)
                .disabled(utility.onOpenMenuBarHiderSettings == nil)
            }
        }
    }

    // MARK: - Helpers

    private var headerTint: Color {
        switch utility.healthState {
        case .active:
            return utility.isSharingActive ? .green : .accentColor
        case .needsPermission, .error:
            return .orange
        case .disabled:
            return .secondary
        }
    }

    private var autoConnectStatusColor: Color {
        switch utility.autoConnectStatus {
        case .connectedTrusted:
            return .green
        case .startFailed, .needsLocationPermission, .pendingQuit:
            return .orange
        case .disabled, .noTrustedNetworks, .suppressedManualStop, .idleOffNetwork, .runningManualOverride:
            return .secondary
        }
    }

    private func commitNewTrustedSSID() {
        let trimmed = newTrustedSSID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        utility.addTrustedWiFiSSID(trimmed)
        newTrustedSSID = ""
    }

    private var roleOverrideBinding: Binding<DeskflowRole> {
        Binding(
            get: { utility.configuration.preferredRoleOverride ?? .unconfigured },
            set: { newValue in
                utility.configuration.preferredRoleOverride = (newValue == .unconfigured) ? nil : newValue
            }
        )
    }

    private func optionalTextBinding(_ keyPath: WritableKeyPath<DeskflowConfiguration, String?>) -> Binding<String> {
        Binding(
            get: { utility.configuration[keyPath: keyPath] ?? "" },
            set: { newValue in
                utility.configuration[keyPath: keyPath] = newValue.isEmpty ? nil : newValue
            }
        )
    }

    private func browseForServerConfig() {
        let panel = NSOpenPanel()
        panel.title = "Select Deskflow Server Configuration"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true

        let defaultDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Deskflow", isDirectory: true)
        if FileManager.default.fileExists(atPath: defaultDir.path) {
            panel.directoryURL = defaultDir
        }

        panel.begin { response in
            guard response == .OK, let selectedPath = panel.url?.path else { return }
            Task { @MainActor in
                utility.configuration.customServerConfigPath = selectedPath
            }
        }
    }
}
