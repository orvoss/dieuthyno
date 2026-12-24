import DieuthynoCore
import SwiftUI

public struct SpeedtestPopoverView: View {
    @Bindable var utility: SpeedtestUtility
    let openSettings: () -> Void

    public init(utility: SpeedtestUtility, openSettings: @escaping () -> Void) {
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
                VStack(alignment: .leading, spacing: DieuthynoMetrics.popoverSectionSpacing) {
                    if utility.isEnabled {
                        readoutSection

                        if let message = utility.phase.failureMessage {
                            errorBanner(message)
                        }

                        runButton

                        if !utility.history.isEmpty {
                            Divider()
                                .opacity(0.6)

                            recentResults
                        }
                    } else {
                        disabledBanner
                    }
                }
            },
            footerLeading: {
                Text(footerDetail)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        )
    }

    // MARK: - Readout

    private var readoutSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(readoutCaption)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)

            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(readout?.value ?? "—")
                    .font(.system(size: 34, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(readout == nil ? .secondary : .primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(readout?.unit ?? utility.configuration.unit.displayName)
                    .font(.system(size: 13, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }

            progressIndicator

            if !utility.isRunning, let result = displayedResult {
                HStack(spacing: 6) {
                    pill(label: "Peak", value: utility.configuration.unit.compactReadout(bitsPerSecond: result.peakBitsPerSecond))
                    if let latency = result.latencyMilliseconds {
                        pill(label: "Latency", value: Self.formatLatency(latency))
                    }
                    Spacer(minLength: 0)
                }
            } else if case .downloading = utility.phase, let latency = utility.liveLatencyMilliseconds {
                HStack(spacing: 6) {
                    pill(label: "Latency", value: Self.formatLatency(latency))
                    Spacer(minLength: 0)
                }
            }
        }
    }

    @ViewBuilder
    private var progressIndicator: some View {
        switch utility.phase {
        case .measuringLatency:
            ProgressView()
                .progressViewStyle(.linear)
                .controlSize(.small)
        case .downloading(let progress, _):
            ProgressView(value: min(max(progress, 0), 1))
                .progressViewStyle(.linear)
                .controlSize(.small)
        case .idle, .completed, .failed:
            EmptyView()
        }
    }

    private func pill(label: String, value: String) -> some View {
        HStack(spacing: 4) {
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                .monospacedDigit()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(
            Capsule()
                .fill(Color.primary.opacity(0.06))
        )
    }

    /// Live speed while downloading, otherwise the most recent result.
    private var readout: SpeedReadout? {
        let unit = utility.configuration.unit
        switch utility.phase {
        case .downloading(_, let bitsPerSecond):
            return bitsPerSecond > 0 ? unit.fullParts(bitsPerSecond: bitsPerSecond) : nil
        case .measuringLatency:
            return nil
        case .idle, .completed, .failed:
            guard let result = displayedResult else { return nil }
            return unit.fullParts(bitsPerSecond: result.downloadBitsPerSecond)
        }
    }

    private var displayedResult: SpeedtestResult? {
        utility.phase.completedResult ?? utility.latestResult
    }

    private var readoutCaption: String {
        switch utility.phase {
        case .measuringLatency:
            return "Measuring latency…"
        case .downloading:
            return "Downloading…"
        case .failed:
            return displayedResult == nil ? "Download Speed" : "Previous Download Speed"
        case .idle, .completed:
            return "Download Speed"
        }
    }

    private func errorBanner(_ message: String) -> some View {
        DieuthynoBanner(tint: .orange) {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(.system(size: 12))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Speedtest failed")
                        .font(.system(size: 11.5, weight: .semibold))
                    Text(message)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
        }
    }

    private var disabledBanner: some View {
        DieuthynoCard(horizontalPadding: 10, verticalPadding: 7) {
            HStack(spacing: 6) {
                Circle()
                    .fill(Color.secondary.opacity(0.45))
                    .frame(width: 7, height: 7)
                Text("Speedtest is off")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                Spacer()
            }
        }
    }

    // MARK: - Run button

    @ViewBuilder
    private var runButton: some View {
        if utility.isRunning {
            Button {
                utility.cancelTest()
            } label: {
                Label("Stop test", systemImage: "stop.fill")
                    .font(.system(size: 12, weight: .medium))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
        } else {
            Button {
                utility.runTest()
            } label: {
                Label("Run Speedtest", systemImage: "play.fill")
                    .font(.system(size: 12, weight: .medium))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
        }
    }

    // MARK: - Recent results

    private var recentResults: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Recent")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)

            ForEach(utility.history.recent(3)) { result in
                HStack {
                    Text(result.timestamp.formatted(.relative(presentation: .named, unitsStyle: .abbreviated)))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                    Text(utility.configuration.unit.fullReadout(bitsPerSecond: result.downloadBitsPerSecond))
                        .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                }
            }
        }
    }

    // MARK: - Footer

    private var footerDetail: String {
        if utility.configuration.usesCustomEndpoint {
            return "\(utility.configuration.downloadSizeMB) MB · Custom server"
        }
        return "\(utility.configuration.downloadSizeMB) MB download"
    }

    private var iconTint: Color {
        switch utility.healthState {
        case .active:
            return utility.descriptor.category.tint
        case .needsPermission, .error:
            return .orange
        case .disabled:
            return .secondary
        }
    }

    private static func formatLatency(_ milliseconds: Double) -> String {
        if milliseconds >= 100 {
            return "\(Int(milliseconds.rounded())) ms"
        }
        return String(format: "%.1f ms", milliseconds)
    }
}
