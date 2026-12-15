import DieuthynoCore
import SwiftUI

public struct SystemTelemetryPopoverView: View {
    @Bindable var utility: SystemTelemetryUtility
    let openSettings: () -> Void

    public init(utility: SystemTelemetryUtility, openSettings: @escaping () -> Void) {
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
            width: DieuthynoMetrics.widePopoverWidth,
            spacing: 11,
            openSettings: openSettings,
            headerAccessory: {
                if utility.isEnabled {
                    Button {
                        utility.refreshNow()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 22, height: 22)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(DieuthynoSurface.subtleFill)
                            )
                    }
                    .buttonStyle(.plain)
                    .help("Refresh telemetry now")
                }
            },
            content: {
                if !utility.isEnabled {
                    disabledBanner
                } else if let snapshot = utility.latestSnapshot {
                    if snapshot.battery.hasBattery {
                        batteryPowerSection(snapshot.battery)
                    }

                    metricsStack(snapshot)
                } else {
                    waitingBanner
                }
            },
            footerLeading: {
                Text(footerSamplingStatus)
                    .font(.system(size: 10.5))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        )
        .onAppear {
            utility.setPopoverVisible(true)
        }
        .onDisappear {
            utility.setPopoverVisible(false)
        }
    }

    // MARK: - Battery & Power Section

    private func batteryPowerSection(_ battery: BatteryTelemetry) -> some View {
        DieuthynoCard(horizontalPadding: 10, verticalPadding: 10, cornerRadius: DieuthynoMetrics.tileCornerRadius) {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: batterySymbolName(for: battery))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(wattageTint(for: battery))

                Text(battery.wattage.map { TelemetryCalculator.formatWattage($0) } ?? "--")
                    .font(.system(size: 18, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(wattageTint(for: battery))

                Text(powerStateLabel(for: battery))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                if let charge = battery.chargePercent {
                    Text("\(charge)%")
                        .font(.system(size: 11, weight: .semibold))
                        .monospacedDigit()
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            Capsule()
                                .fill(wattageTint(for: battery).opacity(0.14))
                        )
                        .foregroundStyle(wattageTint(for: battery))
                }
            }

            if utility.configuration.showSparklines {
                TelemetrySparklineView(
                    values: utility.powerHistory.elements,
                    tint: wattageTint(for: battery),
                    fixedRange: nil,
                    showZeroReferenceLine: true
                )
                .frame(height: 28)
            }

            let columns = [
                GridItem(.flexible(), spacing: 6),
                GridItem(.flexible(), spacing: 6),
                GridItem(.flexible(), spacing: 6),
                GridItem(.flexible(), spacing: 6)
            ]

            LazyVGrid(columns: columns, alignment: .leading, spacing: 6) {
                detailCell(
                    label: "Adapter",
                    value: battery.adapterWatts.map { "\($0)W" } ?? (battery.isPluggedIn ? "AC" : "Battery")
                )
                detailCell(
                    label: "Temp",
                    value: battery.temperatureCelsius.map {
                        TelemetryCalculator.formatTemperature(
                            celsius: $0,
                            unit: utility.configuration.temperatureUnit
                        )
                    } ?? "--"
                )
                detailCell(
                    label: "Cycles",
                    value: battery.cycleCount.map(String.init) ?? "--"
                )
                detailCell(
                    label: "Health",
                    value: battery.healthPercent.map { TelemetryCalculator.formatPercent($0) } ?? "--"
                )
            }

            if let timeText = batteryTimeSummary(for: battery) {
                HStack(spacing: 4) {
                    Text("Estimate")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(timeText)
                        .font(.system(size: 10.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                }
                .padding(.top, 1)
            }
        }
        }
    }

    private func detailCell(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .font(.system(size: 9.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(value)
                .font(.system(size: 11, weight: .semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - System Metrics (CPU, Memory, Network)

    private func metricsStack(_ snapshot: SystemTelemetrySnapshot) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                cpuCard(snapshot.cpu)
                memoryCard(snapshot.memory)
            }

            networkCard(snapshot.network)
        }
    }

    private func cpuCard(_ cpu: CPUTelemetry) -> some View {
        DieuthynoCard(horizontalPadding: 9, verticalPadding: 9, cornerRadius: DieuthynoMetrics.tileCornerRadius) {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: "cpu")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.blue)
                Text("CPU")
                    .font(.system(size: 11, weight: .semibold))
                Spacer()
                Text(TelemetryCalculator.formatPercent(cpu.totalPercent))
                    .font(.system(size: 12.5, weight: .semibold))
                    .monospacedDigit()
            }

            if utility.configuration.showSparklines {
                TelemetrySparklineView(
                    values: utility.cpuHistory.elements,
                    tint: .blue,
                    fixedRange: 0...100
                )
                .frame(height: 24)
            }

            HStack {
                Text("Usr \(TelemetryCalculator.formatPercent(cpu.userPercent))")
                Spacer()
                Text("Sys \(TelemetryCalculator.formatPercent(cpu.systemPercent))")
            }
            .font(.system(size: 9.5))
            .monospacedDigit()
            .foregroundStyle(.secondary)
        }
        }
    }

    private func memoryCard(_ memory: MemoryTelemetry) -> some View {
        DieuthynoCard(horizontalPadding: 9, verticalPadding: 9, cornerRadius: DieuthynoMetrics.tileCornerRadius) {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: "memorychip")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(pressureTint(memory.pressureLevel))
                Text("Memory")
                    .font(.system(size: 11, weight: .semibold))
                Spacer()
                Text(TelemetryCalculator.formatPercent(memory.usagePercent))
                    .font(.system(size: 12.5, weight: .semibold))
                    .monospacedDigit()
            }

            if utility.configuration.showSparklines {
                TelemetrySparklineView(
                    values: utility.memoryHistory.elements,
                    tint: pressureTint(memory.pressureLevel),
                    fixedRange: 0...100
                )
                .frame(height: 24)
            }

            HStack(spacing: 4) {
                Text("\(TelemetryCalculator.formatBytes(memory.usedBytes)) / \(TelemetryCalculator.formatBytes(memory.totalBytes))")
                    .font(.system(size: 9.5))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 2)
                Text(memory.pressureLevel.displayName)
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(pressureTint(memory.pressureLevel))
            }
        }
        }
    }

    private func networkCard(_ network: NetworkTelemetry) -> some View {
        DieuthynoCard(horizontalPadding: 9, verticalPadding: 9, cornerRadius: DieuthynoMetrics.tileCornerRadius) {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Image(systemName: "network")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.teal)
                    Text("Network")
                        .font(.system(size: 11, weight: .semibold))
                }

                Spacer()

                HStack(spacing: 10) {
                    HStack(spacing: 2) {
                        Image(systemName: "arrow.down")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(.teal)
                        Text(TelemetryCalculator.formatRate(bytesPerSecond: network.downloadBytesPerSecond))
                            .font(.system(size: 11, weight: .semibold))
                            .monospacedDigit()
                    }

                    HStack(spacing: 2) {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(.indigo)
                        Text(TelemetryCalculator.formatRate(bytesPerSecond: network.uploadBytesPerSecond))
                            .font(.system(size: 11, weight: .semibold))
                            .monospacedDigit()
                    }
                }
            }

            if utility.configuration.showSparklines {
                TelemetrySparklineView(
                    values: utility.networkDownloadHistory.elements,
                    tint: .teal,
                    fixedRange: nil,
                    zeroBased: true,
                    secondaryValues: utility.networkUploadHistory.elements,
                    secondaryTint: .indigo
                )
                .frame(height: 22)
            }
        }
        }
    }

    // MARK: - Banners & Footer

    private var disabledBanner: some View {
        DieuthynoCard(horizontalPadding: 10, verticalPadding: 10, cornerRadius: DieuthynoMetrics.tileCornerRadius) {
            HStack(spacing: 8) {
                Image(systemName: "pause.circle")
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Telemetry Paused")
                        .font(.system(size: 12, weight: .semibold))
                    Text("Turn on to sample live battery wattage, CPU, memory, and network.")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var waitingBanner: some View {
        DieuthynoCard(horizontalPadding: 10, verticalPadding: 10, cornerRadius: DieuthynoMetrics.tileCornerRadius) {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Collecting initial telemetry sample…")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Helpers

    private var iconTint: Color {
        utility.isEnabled ? .accentColor : .secondary
    }

    private var footerSamplingStatus: String {
        guard utility.isEnabled else { return "Sampling off" }
        let seconds = Int(utility.configuration.refreshIntervalSeconds.rounded())
        return utility.isPollingActive ? "Updating every \(seconds)s" : "Paused when hidden"
    }

    private func batterySymbolName(for battery: BatteryTelemetry) -> String {
        if battery.isCharging {
            return "bolt.fill"
        }
        if battery.isPluggedIn {
            return "powerplug.fill"
        }
        guard let charge = battery.chargePercent else {
            return "battery.50percent"
        }
        switch charge {
        case 88...:
            return "battery.100percent"
        case 63..<88:
            return "battery.75percent"
        case 38..<63:
            return "battery.50percent"
        case 13..<38:
            return "battery.25percent"
        default:
            return "battery.0percent"
        }
    }

    private func wattageTint(for battery: BatteryTelemetry) -> Color {
        guard let watts = battery.wattage else { return .secondary }
        if watts > 0.05 {
            return .green
        }
        if watts < -0.05 {
            return .orange
        }
        return .secondary
    }

    private func powerStateLabel(for battery: BatteryTelemetry) -> String {
        if battery.isCharging {
            return "Charging"
        }
        if battery.isPluggedIn {
            return "On AC"
        }
        return "Discharging"
    }

    private func batteryTimeSummary(for battery: BatteryTelemetry) -> String? {
        if let formatted = TelemetryCalculator.formatTimeRemaining(minutes: battery.timeRemainingMinutes) {
            return battery.isCharging ? "\(formatted) to full" : "\(formatted) remaining"
        }
        if battery.isPluggedIn && !battery.isCharging {
            return "Power adapter (holding charge)"
        }
        return nil
    }

    private func pressureTint(_ level: MemoryPressureLevel) -> Color {
        switch level {
        case .normal:
            return .green
        case .warning:
            return .orange
        case .critical:
            return .red
        }
    }
}

// MARK: - Sparkline View

private struct TelemetrySparklineView: View {
    let values: [Double]
    let tint: Color
    let fixedRange: ClosedRange<Double>?
    var zeroBased: Bool = false
    var showZeroReferenceLine: Bool = false
    var secondaryValues: [Double]? = nil
    var secondaryTint: Color = .indigo

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let height = geometry.size.height

            if width > 0 && height > 0 {
                let range = resolvedRange()
                let primaryPoints = normalizedPoints(for: values, range: range, width: width, height: height)
                let secondaryPoints = secondaryValues.map {
                    normalizedPoints(for: $0, range: range, width: width, height: height)
                } ?? []

                ZStack {
                    if showZeroReferenceLine, let zeroY = zeroReferenceY(range: range, height: height) {
                        Path { path in
                            path.move(to: CGPoint(x: 0, y: zeroY))
                            path.addLine(to: CGPoint(x: width, y: zeroY))
                        }
                        .stroke(
                            Color.secondary.opacity(0.35),
                            style: StrokeStyle(lineWidth: 0.75, dash: [2.5, 2.5])
                        )
                    }

                    if primaryPoints.count >= 2 || secondaryPoints.count >= 2 {
                        if secondaryPoints.count >= 2 {
                            fillPath(points: secondaryPoints, height: height)
                                .fill(
                                    LinearGradient(
                                        colors: [secondaryTint.opacity(0.14), secondaryTint.opacity(0.01)],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )

                            strokePath(points: secondaryPoints)
                                .stroke(
                                    secondaryTint,
                                    style: StrokeStyle(lineWidth: 1.25, lineCap: .round, lineJoin: .round)
                                )
                        }

                        if primaryPoints.count >= 2 {
                            fillPath(points: primaryPoints, height: height)
                                .fill(
                                    LinearGradient(
                                        colors: [tint.opacity(0.24), tint.opacity(0.02)],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )

                            strokePath(points: primaryPoints)
                                .stroke(
                                    tint,
                                    style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)
                                )
                        }
                    } else {
                        Path { path in
                            let y = zeroBased ? (height - 2.0) : (height * 0.72)
                            path.move(to: CGPoint(x: 0, y: y))
                            path.addLine(to: CGPoint(x: width, y: y))
                        }
                        .stroke(tint.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    }
                }
            }
        }
    }

    private func resolvedRange() -> (min: Double, max: Double) {
        if let fixedRange {
            return (fixedRange.lowerBound, fixedRange.upperBound)
        }

        var finite = values.filter(\.isFinite)
        if let secondaryValues {
            finite.append(contentsOf: secondaryValues.filter(\.isFinite))
        }

        if zeroBased {
            let rawMax = finite.max() ?? 0.0
            if rawMax <= 0.001 {
                return (0.0, 1.0)
            }
            return (0.0, rawMax * 1.12)
        }

        let rawMin = finite.min() ?? 0.0
        let rawMax = finite.max() ?? 1.0
        if abs(rawMax - rawMin) < 0.001 {
            return (rawMin - 1.0, rawMax + 1.0)
        }
        let pad = (rawMax - rawMin) * 0.12
        return (rawMin - pad, rawMax + pad)
    }

    private func zeroReferenceY(range: (min: Double, max: Double), height: CGFloat) -> CGFloat? {
        guard range.min < 0.0 && range.max > 0.0 else { return nil }
        let span = max(0.0001, range.max - range.min)
        let insetY: CGFloat = 2.0
        let drawableHeight = max(1.0, height - insetY * 2.0)
        let normalized = min(max((0.0 - range.min) / span, 0.0), 1.0)
        return insetY + drawableHeight * (1.0 - CGFloat(normalized))
    }

    private func normalizedPoints(
        for series: [Double],
        range: (min: Double, max: Double),
        width: CGFloat,
        height: CGFloat
    ) -> [CGPoint] {
        guard series.count >= 2 else { return [] }

        let minVal = range.min
        let span = max(0.0001, range.max - minVal)
        let insetY: CGFloat = 2.0
        let drawableHeight = max(1.0, height - insetY * 2.0)
        let stepX = width / CGFloat(series.count - 1)

        return series.enumerated().map { index, raw in
            let safe = raw.isFinite ? raw : minVal
            let normalized = min(max((safe - minVal) / span, 0.0), 1.0)
            let x = CGFloat(index) * stepX
            let y = insetY + drawableHeight * (1.0 - CGFloat(normalized))
            return CGPoint(x: x, y: y)
        }
    }

    private func strokePath(points: [CGPoint]) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: first)
        for point in points.dropFirst() {
            path.addLine(to: point)
        }
        return path
    }

    private func fillPath(points: [CGPoint], height: CGFloat) -> Path {
        var path = strokePath(points: points)
        guard let first = points.first, let last = points.last else { return path }
        path.addLine(to: CGPoint(x: last.x, y: height))
        path.addLine(to: CGPoint(x: first.x, y: height))
        path.closeSubpath()
        return path
    }
}
