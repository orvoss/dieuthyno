import AppKit
import DieuthynoCore
import SwiftUI

public struct TailscalePopoverView: View {
    @Bindable var utility: TailscaleUtility
    let openSettings: () -> Void

    @State private var searchQuery: String = ""

    public init(utility: TailscaleUtility, openSettings: @escaping () -> Void) {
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
            width: DieuthynoMetrics.popoverWidth,
            openSettings: openSettings,
            headerAccessory: {
                headerAccessory
            },
            content: {
                if !utility.isEnabled {
                    disabledCard
                } else if !utility.hasCompletedInitialRefresh {
                    checkingCard
                } else if !utility.isInstalled {
                    notInstalledCard
                } else {
                    connectionCard

                    if let banner = feedbackBannerText {
                        feedbackBanner(banner.text, isCopied: banner.isCopied)
                    }

                    if let transfer = utility.fileTransferDescription {
                        fileTransferBanner(transfer)
                    }

                    if utility.isConnected && (!utility.snapshot.exitNodeOptions.isEmpty || utility.snapshot.activeExitNode != nil) {
                        exitNodeSection
                    }

                    if utility.isConnected {
                        peersSection
                    }

                    if !utility.snapshot.healthWarnings.isEmpty {
                        healthWarningsSection
                    }
                }
            },
            footerLeading: {
                Button("Admin Console") {
                    utility.openAdminConsole()
                }
                .buttonStyle(.link)
                .font(.system(size: 11.5, weight: .medium))
            }
        )
        .onAppear {
            utility.setPopoverVisible(true)
        }
        .onDisappear {
            utility.setPopoverVisible(false)
        }
    }

    // MARK: - Header

    @ViewBuilder
    private var headerAccessory: some View {
        if let tailnet = utility.snapshot.tailnetName, utility.isConnected {
            Text(tailnet)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 90)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(
                    Capsule()
                        .fill(DieuthynoSurface.subtleFill)
                )
        }

        if utility.isEnabled && utility.isInstalled {
            DieuthynoIconButton(
                symbolName: "arrow.clockwise",
                tooltip: "Refresh Tailscale status",
                isBusy: utility.isRefreshing || utility.isBusy
            ) {
                utility.refreshStatus()
            }
        }
    }

    // MARK: - Empty / Disabled States

    private var disabledCard: some View {
        DieuthynoCard(horizontalPadding: 10, verticalPadding: 10) {
            Text("Turn on Tailscale above to monitor your Tailnet, switch exit nodes, and copy device addresses.")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var checkingCard: some View {
        DieuthynoCard(horizontalPadding: 10, verticalPadding: 10) {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Checking Tailscale…")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var notInstalledCard: some View {
        DieuthynoCard(horizontalPadding: 10, verticalPadding: 10) {
        VStack(alignment: .leading, spacing: 8) {
            Text("Tailscale was not found on this Mac.")
                .font(.system(size: 12, weight: .medium))
            Text("Install the Tailscale Mac app or Homebrew CLI, or set a custom CLI path in Settings.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Button("Download Tailscale") {
                    utility.openDownloadPage()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button("Set CLI Path…") {
                    openSettings()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        }
    }

    // MARK: - Connection & Self Node

    private var connectionCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            if utility.snapshot.backendState == .needsLogin {
                Button {
                    utility.openAuthURL()
                } label: {
                    Label("Sign In to Tailscale…", systemImage: "person.badge.key")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
            } else if !utility.snapshot.daemonReachable && utility.snapshot.appPath != nil {
                Button {
                    utility.launchTailscaleApp()
                } label: {
                    Label("Launch Tailscale App", systemImage: "play.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .disabled(utility.isBusy)
            } else {
                Button {
                    utility.toggleConnection()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: utility.isConnected ? "power" : "bolt.horizontal.fill")
                            .font(.system(size: 12, weight: .semibold))
                        Text(utility.isConnected ? "Disconnect" : "Connect")
                            .font(.system(size: 12, weight: .semibold))
                        Spacer(minLength: 0)
                        if let shortcut = utility.configuration.toggleShortcut {
                            Text(shortcut.displayString)
                                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                .opacity(0.8)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(utility.isConnected ? .green : .accentColor)
                .controlSize(.regular)
                .disabled(utility.isBusy)
            }

            if let selfNode = utility.snapshot.selfNode, utility.isConnected {
                DieuthynoCard(horizontalPadding: 8, verticalPadding: 6, cornerRadius: 7) {
                HStack(spacing: 8) {
                    Image(systemName: "laptopcomputer")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .frame(width: 16)

                    VStack(alignment: .leading, spacing: 1) {
                        Text(selfNode.displayName)
                            .font(.system(size: 11.5, weight: .medium))
                            .lineLimit(1)
                        if let ip = selfNode.primaryIPv4 {
                            Text(ip)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    }

                    Spacer(minLength: 4)

                    if let ip = selfNode.primaryIPv4 {
                        Button {
                            utility.copyToClipboard(ip, label: ip)
                        } label: {
                            Image(systemName: "doc.on.doc")
                                .font(.system(size: 10.5))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .help("Copy this Mac's Tailscale IP")
                    }

                    if !selfNode.dnsName.isEmpty {
                        Button {
                            utility.copyToClipboard(selfNode.dnsName, label: selfNode.shortDNSName)
                        } label: {
                            Text("DNS")
                                .font(.system(size: 9.5, weight: .medium))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .help("Copy MagicDNS name (\(selfNode.dnsName))")
                    }
                }
                }
            }
        }
    }

    // MARK: - Exit Node

    private var exitNodeSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Exit Node")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)

                Spacer()

                if utility.snapshot.activeExitNode != nil {
                    Button("Disable") {
                        utility.selectExitNode(nil)
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 10.5, weight: .medium))
                    .disabled(utility.isBusy)
                }
            }

            Menu {
                Button {
                    utility.selectExitNode(nil)
                } label: {
                    if utility.snapshot.activeExitNode == nil {
                        Label("None", systemImage: "checkmark")
                    } else {
                        Text("None")
                    }
                }

                let personalExitNodes = utility.snapshot.personalExitNodeOptions
                if !personalExitNodes.isEmpty {
                    Divider()

                    ForEach(personalExitNodes) { node in
                        Button {
                            utility.selectExitNode(node)
                        } label: {
                            let statusSuffix = node.isOnline ? "" : " (Offline)"
                            let labelText = "\(node.displayName)\(statusSuffix)"
                            if node.isActiveExitNode {
                                Label(labelText, systemImage: "checkmark")
                            } else {
                                Text(labelText)
                            }
                        }
                    }
                }

                let locationCountries = utility.snapshot.locationExitNodeCountries
                if !locationCountries.isEmpty {
                    Divider()

                    Section("Location Based Exit Nodes") {
                        Menu {
                            ForEach(locationCountries) { country in
                                if country.cities.count == 1, let onlyCity = country.cities.first {
                                    Button {
                                        utility.selectExitNode(onlyCity.bestPeer)
                                    } label: {
                                        let statusSuffix = onlyCity.isOnline ? "" : " (Offline)"
                                        let labelText = "\(onlyCity.fullDisplayName)\(statusSuffix)"
                                        if onlyCity.isActive {
                                            Label(labelText, systemImage: "checkmark")
                                        } else {
                                            Text(labelText)
                                        }
                                    }
                                } else {
                                    Menu {
                                        Button {
                                            utility.selectExitNode(country.bestPeer)
                                        } label: {
                                            Text("Best Available")
                                        }

                                        Divider()

                                        ForEach(country.cities) { city in
                                            Button {
                                                utility.selectExitNode(city.bestPeer)
                                            } label: {
                                                let statusSuffix = city.isOnline ? "" : " (Offline)"
                                                let labelText = "\(city.menuCityTitle)\(statusSuffix)"
                                                if city.isActive {
                                                    Label(labelText, systemImage: "checkmark")
                                                } else {
                                                    Text(labelText)
                                                }
                                            }
                                        }
                                    } label: {
                                        if country.isActive {
                                            Label(country.displayName, systemImage: "checkmark")
                                        } else {
                                            Text(country.displayName)
                                        }
                                    }
                                }
                            }
                        } label: {
                            if locationCountries.contains(where: \.isActive) {
                                Label("Countries", systemImage: "checkmark")
                            } else {
                                Text("Countries")
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Circle()
                        .fill(exitNodeDotColor)
                        .frame(width: 7, height: 7)
                    Text(utility.snapshot.activeExitNode?.displayName ?? "None")
                        .font(.system(size: 11.5, weight: .medium))
                        .lineLimit(1)
                    Spacer()
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.primary.opacity(0.06))
                )
            }
            .menuStyle(.borderlessButton)
            .disabled(utility.isBusy)
        }
    }

    // MARK: - Peers List

    private var peersSection: some View {
        let filtered = filteredPeers
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Devices (\(utility.snapshot.onlinePeerCount) online)")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)

                Spacer()

                Button {
                    utility.configuration.showOfflinePeers.toggle()
                } label: {
                    Text(utility.configuration.showOfflinePeers ? "Hide Offline" : "Show Offline")
                        .font(.system(size: 10.5, weight: .medium))
                }
                .buttonStyle(.link)
            }

            if utility.snapshot.devicePeers.count > 5 {
                TextField("Filter devices…", text: $searchQuery)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
            }

            if filtered.isEmpty {
                Text(searchQuery.isEmpty ? "No online devices found." : "No devices match \"\(searchQuery)\".")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .center)
            } else {
                VStack(spacing: 4) {
                    ForEach(filtered) { peer in
                        peerRow(peer)
                    }
                }
            }
        }
    }

    private func peerRow(_ peer: TailscalePeer) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(peer.isOnline ? Color.green : Color.secondary.opacity(0.4))
                .frame(width: 6.5, height: 6.5)

            Image(systemName: peer.osSymbolName)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(width: 14)

            Button {
                if let ip = peer.primaryIPv4 {
                    utility.copyToClipboard(ip, label: "\(peer.displayName) (\(ip))")
                } else if !peer.dnsName.isEmpty {
                    utility.copyToClipboard(peer.dnsName, label: peer.displayName)
                }
            } label: {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Text(peer.displayName)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(peer.isOnline ? .primary : .secondary)
                            .lineLimit(1)

                        if peer.isActiveExitNode {
                            Text("EXIT")
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(Color.accentColor))
                        }
                    }

                    if let ip = peer.primaryIPv4 {
                        let subtitle = peer.location != nil ? "\(peer.deviceName) · \(ip)" : ip
                        Text(subtitle)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Click to copy \(peer.primaryIPv4 ?? peer.dnsName)")

            if !peer.dnsName.isEmpty {
                Button {
                    utility.copyToClipboard(peer.dnsName, label: peer.shortDNSName)
                } label: {
                    Image(systemName: "link")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Copy MagicDNS name")
            }

            if peer.isOnline {
                Button {
                    utility.sendFilesViaTaildrop(to: peer)
                } label: {
                    Image(systemName: "paperplane.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .disabled(utility.isBusy || utility.fileTransferDescription != nil)
                .help("Send file to \(peer.displayName) via Taildrop")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.primary.opacity(0.045))
        )
    }

    // MARK: - Banners & Footer

    private var feedbackBannerText: (text: String, isCopied: Bool)? {
        if let copied = utility.copiedFeedback {
            return (copied, true)
        }
        if let message = utility.lastActionMessage {
            return (message, false)
        }
        return nil
    }

    private func feedbackBanner(_ text: String, isCopied: Bool) -> some View {
        DieuthynoBanner(tint: isCopied ? .green : .secondary, padding: 8) {
            HStack(spacing: 6) {
                Image(systemName: isCopied ? "checkmark.circle.fill" : "info.circle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(isCopied ? .green : .secondary)
                Text(text)
                    .font(.system(size: 11))
                    .lineLimit(2)
            }
        }
    }

    private func fileTransferBanner(_ text: String) -> some View {
        DieuthynoBanner(tint: .secondary, padding: 8) {
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.mini)
                Text(text)
                    .font(.system(size: 11))
                    .lineLimit(2)
                Spacer(minLength: 4)
                Button("Cancel") {
                    utility.cancelFileTransfer()
                }
                .buttonStyle(.link)
                .font(.system(size: 10.5, weight: .medium))
            }
        }
    }

    private var healthWarningsSection: some View {
        DieuthynoBanner(tint: .orange, padding: 8) {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(Array(utility.snapshot.healthWarnings.prefix(2)), id: \.self) { warning in
                    HStack(alignment: .top, spacing: 5) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(.orange)
                            .padding(.top, 1)
                        Text(warning)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private var filteredPeers: [TailscalePeer] {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return utility.snapshot.devicePeers.filter { peer in
            if !utility.configuration.showOfflinePeers && !peer.isOnline && !peer.isActiveExitNode {
                return false
            }
            guard !query.isEmpty else { return true }
            return peer.displayName.lowercased().contains(query)
                || peer.deviceName.lowercased().contains(query)
                || peer.hostName.lowercased().contains(query)
                || peer.dnsName.lowercased().contains(query)
                || (peer.location?.country.lowercased().contains(query) ?? false)
                || (peer.location?.city.lowercased().contains(query) ?? false)
                || (peer.location?.countryCode.lowercased().contains(query) ?? false)
                || (peer.location?.cityCode.lowercased().contains(query) ?? false)
                || (peer.primaryIPv4?.lowercased().contains(query) ?? false)
        }
    }

    private var exitNodeDotColor: Color {
        guard utility.snapshot.activeExitNode != nil else { return .secondary.opacity(0.45) }
        return utility.snapshot.exitNodeOnline ? .green : .orange
    }

    private var iconTint: Color {
        switch utility.healthState {
        case .active:
            return utility.isConnected ? .green : .blue
        case .needsPermission, .error:
            return .orange
        case .disabled:
            return .secondary
        }
    }
}
