import DieuthynoCore
import SwiftUI

public struct DeskflowPopoverView: View {
    @Bindable var utility: DeskflowUtility
    let openSettings: () -> Void

    public init(utility: DeskflowUtility, openSettings: @escaping () -> Void) {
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
            openSettings: openSettings,
            content: {
                popoverContent
            },
            footerLeading: {
                footerLeadingContent
            }
        )
        .onAppear {
            utility.refreshStatus()
        }
    }

    @ViewBuilder
    private var popoverContent: some View {
        VStack(alignment: .leading, spacing: DieuthynoMetrics.popoverSectionSpacing) {
            if !utility.isInstalled {
                notInstalledBanner
            } else {
                statusCard

                quickActionsSection

                pairingRow

                if let message = utility.lastActionMessage {
                    Text(message)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if utility.configuration.launchMode == .app {
                    menuBarTipCard
                }
            }

            if utility.hotkeyRegistrationFailed {
                Text("Toggle shortcut is already in use by another app.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Not Installed

    private var notInstalledBanner: some View {
        DieuthynoBanner(tint: .blue) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.down.app.fill")
                        .foregroundStyle(.blue)
                        .font(.system(size: 12))
                    Text("Deskflow Not Installed")
                        .font(.system(size: 11.5, weight: .semibold))
                }

                Text("Install Deskflow to share your keyboard and mouse across machines, then recheck.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 6) {
                    Button("Download Deskflow…") {
                        utility.openDownloadPage()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)

                    Button("Recheck") {
                        utility.refreshStatus()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
    }

    // MARK: - Status Card

    private var statusCard: some View {
        DieuthynoCard(
            horizontalPadding: 10,
            verticalPadding: 10,
            fill: utility.isSharingActive ? Color.green.opacity(0.09) : DieuthynoSurface.subtleFill
        ) {
            statusCardContent
        }
    }

    private var statusCardContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Circle()
                    .fill(utility.isSharingActive ? Color.green : Color.secondary.opacity(0.45))
                    .frame(width: 7, height: 7)

                Text(utility.snapshot.runState.displayName)
                    .font(.system(size: 12, weight: .semibold))

                Spacer(minLength: 4)

                Text(utility.effectiveRole.displayName)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(roleBadgeTint)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(
                        Capsule()
                            .fill(roleBadgeTint.opacity(0.14))
                    )
            }

            HStack(spacing: 10) {
                Label("Port \(utility.snapshot.settings.port)", systemImage: "network")
                    .font(.system(size: 10.5))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)

                Label(
                    utility.snapshot.settings.tlsStatusLabel,
                    systemImage: utility.snapshot.settings.tlsEnabled == false ? "lock.open" : "lock.fill"
                )
                .font(.system(size: 10.5))
                .foregroundStyle(utility.snapshot.settings.tlsEnabled == false ? Color.orange : Color.secondary)

                Spacer(minLength: 0)
            }

            roleDetailsView

            if utility.isAutoConnectActive {
                autoConnectStatusRow
            }

            if utility.snapshot.preferencesAccess == .permissionDenied {
                HStack(alignment: .top, spacing: 5) {
                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.orange)
                        .padding(.top, 1)
                    Text("macOS restricted reading Deskflow's local preferences. Set overrides in Settings if needed.")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    @ViewBuilder
    private var roleDetailsView: some View {
        switch utility.effectiveRole {
        case .client:
            HStack(spacing: 5) {
                Text("Server:")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Text(utility.effectiveServerAddress ?? "Not configured")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(utility.effectiveServerAddress != nil ? Color.primary : Color.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

        case .server:
            let layout = utility.snapshot.settings.layout
            if !layout.screens.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Screens: \(layout.screens.joined(separator: ", "))")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)

                    if !layout.links.isEmpty {
                        ForEach(Array(layout.links.prefix(3)), id: \.self) { link in
                            Text(link.summary)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        if layout.links.count > 3 {
                            Text("+\(layout.links.count - 3) more links")
                                .font(.system(size: 10))
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
            } else {
                Text("No screen layout detected in Deskflow.conf yet.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }

        case .unconfigured:
            Text("Open Deskflow to configure Server or Client mode, or set an override in Settings.")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var autoConnectStatusRow: some View {
        HStack(spacing: 5) {
            Image(systemName: autoConnectSymbolName)
                .font(.system(size: 10.5))
                .foregroundStyle(autoConnectTint)

            if utility.autoConnectStatus.isPendingQuit {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(utility.autoConnectStatusSummary(at: context.date))
                        .font(.system(size: 10.5))
                        .monospacedDigit()
                        .foregroundStyle(autoConnectTint)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            } else {
                Text(utility.autoConnectStatusSummary())
                    .font(.system(size: 10.5))
                    .foregroundStyle(autoConnectTint)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer(minLength: 4)

            if utility.autoConnectStatus == .needsLocationPermission {
                Button("Allow") {
                    utility.requestLocationPermissionForAutoConnect()
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }
        }
        .padding(.top, 2)
    }

    // MARK: - Quick Controls

    private var quickActionsSection: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                Button {
                    utility.toggleSharing()
                } label: {
                    Label(primaryActionTitle, systemImage: utility.isSharingActive ? "stop.fill" : "play.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(utility.isSharingActive ? Color.orange : Color.accentColor)
                .controlSize(.regular)
                .disabled(!utility.isEnabled || utility.isBusy)

                Button {
                    utility.restartSharing()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .disabled(!utility.isEnabled || utility.isBusy || !utility.isSharingActive)
                .help("Restart Deskflow")
            }

            HStack(spacing: 6) {
                Button {
                    utility.openDeskflow()
                } label: {
                    Label("Open Deskflow", systemImage: "macwindow")
                        .font(.system(size: 11.5, weight: .medium))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    utility.copyPairingAddress()
                } label: {
                    Label(
                        utility.copiedPairingFeedback != nil ? "Copied" : "Copy IP / Host",
                        systemImage: utility.copiedPairingFeedback != nil ? "checkmark" : "doc.on.doc"
                    )
                    .font(.system(size: 11.5, weight: .medium))
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(utility.snapshot.networkInfo.preferredPairingTarget == nil)
            }
        }
    }

    // MARK: - Pairing Info

    private var pairingRow: some View {
        DieuthynoCard(horizontalPadding: 8, verticalPadding: 5, cornerRadius: 6, fill: DieuthynoSurface.subtleFill) {
            pairingRowContent
        }
    }

    private var pairingRowContent: some View {
        HStack(spacing: 6) {
            Image(systemName: "desktopcomputer")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)

            if let feedback = utility.copiedPairingFeedback {
                Text(feedback)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.green)
                    .lineLimit(1)
            } else {
                Text(utility.snapshot.networkInfo.pairingSummary)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 0)
        }
    }

    // MARK: - Clean Menu Bar Tip

    private var menuBarTipCard: some View {
        DieuthynoCard(horizontalPadding: 9, verticalPadding: 9) {
            menuBarTipContent
        }
    }

    private var menuBarTipContent: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "menubar.arrow.up.rectangle")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.blue)
                Text("Keep Your Menu Bar Clean")
                    .font(.system(size: 11, weight: .semibold))
            }

            Text("Hide Deskflow's own menu bar icon with Menu Bar Hider, or switch to Headless deskflow-core mode in Settings to avoid its icon completely.")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Button("Configure Menu Bar Hider") {
                if utility.onOpenMenuBarHiderSettings != nil {
                    utility.openMenuBarHiderSettings()
                } else {
                    openSettings()
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
        }
    }

    // MARK: - Footer

    @ViewBuilder
    private var footerLeadingContent: some View {
        if let shortcut = utility.configuration.toggleShortcut {
            Text(shortcut.displayString)
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color.primary.opacity(0.06))
                )
        } else {
            Text(utility.configuration.launchMode == .headlessCore ? "Headless mode" : "App mode")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Styling Helpers

    private var primaryActionTitle: String {
        if utility.isBusy {
            return utility.isSharingActive ? "Stopping…" : "Starting…"
        }
        return utility.isSharingActive ? "Stop Sharing" : "Start Sharing"
    }

    private var iconTint: Color {
        switch utility.healthState {
        case .active:
            return utility.isSharingActive ? .green : utility.descriptor.category.tint
        case .needsPermission, .error:
            return .orange
        case .disabled:
            return .secondary
        }
    }

    private var roleBadgeTint: Color {
        switch utility.effectiveRole {
        case .server:
            return .blue
        case .client:
            return .purple
        case .unconfigured:
            return .secondary
        }
    }

    private var autoConnectSymbolName: String {
        switch utility.autoConnectStatus {
        case .connectedTrusted:
            return "wifi"
        case .startFailed:
            return "exclamationmark.triangle.fill"
        case .needsLocationPermission:
            return "location.slash.fill"
        case .pendingQuit:
            return "timer"
        case .suppressedManualStop, .runningManualOverride:
            return "hand.raised.fill"
        case .disabled, .noTrustedNetworks, .idleOffNetwork:
            return "wifi.slash"
        }
    }

    private var autoConnectTint: Color {
        switch utility.autoConnectStatus {
        case .connectedTrusted:
            return .green
        case .startFailed, .needsLocationPermission, .pendingQuit:
            return .orange
        case .disabled, .noTrustedNetworks, .suppressedManualStop, .idleOffNetwork, .runningManualOverride:
            return .secondary
        }
    }
}
