import AppKit
import DieuthynoCore
import SwiftUI
import UniformTypeIdentifiers

public struct AirDropPopoverView: View {
    @Bindable var utility: AirDropUtility
    let openSettings: () -> Void

    @State private var isDropTargeted: Bool = false

    public init(utility: AirDropUtility, openSettings: @escaping () -> Void) {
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
            headerAccessory: {
                if utility.isEnabled {
                    refreshButton
                }
            },
            content: {
                popoverContent
            },
            footerLeading: {
                Button("Open AirDrop") {
                    utility.openFinderAirDrop()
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

    @ViewBuilder
    private var popoverContent: some View {
        if !utility.isEnabled {
            disabledCard
        } else {
            VStack(alignment: .leading, spacing: 11) {
                if utility.snapshot.isRestrictedByPolicy {
                    policyBanner
                } else if let radioWarning = utility.snapshot.missingRadioWarning {
                    radioWarningBanner(radioWarning)
                }

                discoverabilitySection

                if utility.snapshot.mode == .everyone,
                   let remaining = utility.remainingAutoRevertSeconds,
                   remaining > 0
                {
                    autoRevertCountdownBar(remaining: remaining)
                }

                quickShareSection

                if let message = utility.lastActionMessage {
                    feedbackBanner(message)
                }
            }
        }
    }

    // MARK: - Header

    private var refreshButton: some View {
        Button {
            utility.refreshStatus()
            utility.refreshClipboardKind()
        } label: {
            Group {
                if utility.isBusy {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.75)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12, weight: .medium))
                }
            }
            .frame(width: 22, height: 22)
        }
        .buttonStyle(.borderless)
        .disabled(utility.isBusy)
        .help("Refresh AirDrop status")
    }

    // MARK: - Disabled / Warnings

    private var disabledCard: some View {
        DieuthynoCard(horizontalPadding: 10, verticalPadding: 10) {
            Text("Turn on AirDrop above to switch discoverability, auto-revert Everyone mode for privacy, and send files or clipboard items instantly.")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var policyBanner: some View {
        DieuthynoBanner(tint: .orange, padding: 8) {
            HStack(alignment: .top, spacing: 7) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
                    .padding(.top, 1)
                Text("AirDrop is disabled by a macOS configuration profile on this Mac.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func radioWarningBanner(_ warning: String) -> some View {
        DieuthynoBanner(tint: .orange, padding: 8) {
            HStack(alignment: .top, spacing: 7) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
                    .padding(.top, 1)
                Text(warning)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Discoverability Switcher

    private var discoverabilitySection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Discoverability")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)

                Spacer()

                if let shortcut = utility.configuration.cycleModeShortcut {
                    Text(shortcut.displayString)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 6) {
                ForEach(AirDropDiscoverableMode.allCases) { mode in
                    modeTile(mode)
                }
            }

            Text(utility.snapshot.mode.detailText)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func modeTile(_ mode: AirDropDiscoverableMode) -> some View {
        let isSelected = utility.snapshot.mode == mode
        let tint = tintForMode(mode)

        return Button {
            utility.setDiscoverableMode(mode, notifyHUD: false)
        } label: {
            VStack(spacing: 4) {
                Image(systemName: mode.symbolName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(isSelected ? tint : Color.secondary)
                Text(mode.shortLabel)
                    .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .padding(.horizontal, 4)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? tint.opacity(0.15) : Color.primary.opacity(0.05))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(
                        isSelected ? tint.opacity(0.45) : Color.primary.opacity(0.07),
                        lineWidth: 1
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(utility.isBusy || utility.snapshot.isRestrictedByPolicy)
    }

    private func autoRevertCountdownBar(remaining: TimeInterval) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "timer")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.blue)

            Text("Reverts to \(utility.configuration.autoRevertTargetMode.shortLabel) in \(AirDropStateMachine.formatCountdown(remaining))")
                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                .lineLimit(1)

            Spacer(minLength: 4)

            Button("+10m") {
                utility.extendEveryoneTimer(byMinutes: 10)
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
            .help("Extend Everyone discoverability by 10 minutes")

            Button {
                utility.revertFromEveryoneNow()
            } label: {
                Image(systemName: "arrow.uturn.backward")
                    .font(.system(size: 9.5, weight: .semibold))
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
            .help("Revert now to \(utility.configuration.autoRevertTargetMode.displayName)")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: DieuthynoMetrics.innerCornerRadius, style: .continuous)
                .fill(Color.blue.opacity(0.10))
        )
    }

    // MARK: - Quick Share

    private var quickShareSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Quick Share")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)

            Button {
                utility.pickAndSendFiles()
            } label: {
                VStack(spacing: 4) {
                    Image(systemName: isDropTargeted ? "arrow.down.doc.fill" : "square.and.arrow.up")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(isDropTargeted ? Color.accentColor : Color.secondary)
                    Text(isDropTargeted ? "Drop to Send via AirDrop" : "Drop files here or click to browse")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(isDropTargeted ? Color.accentColor : Color.primary)
                    Text("Opens the native macOS AirDrop sheet")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .padding(.horizontal, 10)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(isDropTargeted ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.045))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(
                            isDropTargeted ? Color.accentColor : Color.primary.opacity(0.14),
                            style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                        )
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onDrop(of: [UTType.fileURL], isTargeted: $isDropTargeted) { providers in
                handleFileDrop(providers: providers)
            }

            HStack(spacing: 7) {
                Button {
                    utility.pickAndSendFiles()
                } label: {
                    Label("Send Files…", systemImage: "folder.fill")
                        .font(.system(size: 11.5, weight: .medium))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    utility.sendClipboardViaAirDrop()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: utility.clipboardKind.symbolName)
                            .font(.system(size: 10.5))
                        Text(utility.clipboardKind.isShareable ? "Send Clipboard" : "Clipboard Empty")
                            .font(.system(size: 11.5, weight: .medium))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!utility.clipboardKind.isShareable)
                .help(utility.clipboardKind.isShareable ? "AirDrop: \(utility.clipboardKind.summaryLabel)" : "Copy a file, image, link, or text first")
            }
        }
    }

    private func handleFileDrop(providers: [NSItemProvider]) -> Bool {
        let matching = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !matching.isEmpty else { return false }

        final class URLCollector: @unchecked Sendable {
            private let lock = NSLock()
            private var urls: [URL] = []

            func append(_ url: URL) {
                lock.lock()
                urls.append(url)
                lock.unlock()
            }

            func snapshot() -> [URL] {
                lock.lock()
                let copy = urls
                lock.unlock()
                return copy
            }
        }

        let collector = URLCollector()
        let group = DispatchGroup()

        for provider in matching {
            group.enter()
            provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
                defer { group.leave() }
                guard let data,
                      let url = URL(dataRepresentation: data, relativeTo: nil)
                else { return }
                collector.append(url)
            }
        }

        let targetUtility = utility
        group.notify(queue: .main) {
            let urls = collector.snapshot()
            guard !urls.isEmpty else { return }
            Task { @MainActor in
                targetUtility.sendFiles(urls)
            }
        }
        return true
    }

    // MARK: - Banner & Footer

    private func feedbackBanner(_ text: String) -> some View {
        DieuthynoCard(horizontalPadding: 8, verticalPadding: 5, cornerRadius: 7, fill: DieuthynoSurface.elevatedFill) {
            HStack(spacing: 6) {
                Image(systemName: "info.circle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Text(text)
                    .font(.system(size: 11))
                    .lineLimit(2)
            }
        }
    }

    // MARK: - Styling Helpers

    private func tintForMode(_ mode: AirDropDiscoverableMode) -> Color {
        switch mode {
        case .off:
            return .secondary
        case .contactsOnly:
            return .green
        case .everyone:
            return .blue
        }
    }

    private var iconTint: Color {
        switch utility.healthState {
        case .disabled:
            return .secondary
        case .needsPermission, .error:
            return .orange
        case .active:
            return tintForMode(utility.snapshot.mode)
        }
    }
}
