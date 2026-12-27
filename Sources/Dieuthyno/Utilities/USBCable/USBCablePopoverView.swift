import AppKit
import DieuthynoCore
import DieuthynoNotch
import SwiftUI

public struct USBCablePopoverView: View {
    @Bindable var utility: USBCableUtility
    let openSettings: () -> Void

    @State private var expandedPortIDs: Set<String> = []
    @State private var chargeLimitConfiguration = BatteryLimitConfiguration()

    private static let chargeLimitUtilityID = "battery-charge-limit"
    private static let chargeLimitStorageKey = "dieuthyno.utility.batteryLimit.configuration"

    public init(utility: USBCableUtility, openSettings: @escaping () -> Void) {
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
            width: DieuthynoMetrics.widePopoverWidth,
            spacing: 11,
            openSettings: openSettings,
            headerAccessory: {
                headerAccessory
            },
            content: {
                if !utility.isEnabled {
                    disabledBanner
                } else if let snapshot = utility.latestSnapshot {
                    if let feedback = utility.lastCopyFeedback {
                        copyFeedbackBanner(feedback)
                    }

                    if snapshot.systemPower.hasBattery
                        || snapshot.systemPower.dcInWatts != nil
                        || snapshot.systemPower.adapterRatedWatts != nil
                    {
                        systemPowerCard(snapshot)
                    }

                    if snapshot.systemPower.hasBattery
                        && (!snapshot.systemPower.isPluggedIn || !utility.significantEnergyEntries.isEmpty)
                    {
                        significantEnergySection
                    }

                    if snapshot.systemPower.hasBattery {
                        chargeLimitCrossLinkCard
                    }

                    if !snapshot.isAppleSilicon {
                        intelNoticeBanner
                    }

                    portsSection(snapshot)
                } else {
                    waitingBanner
                }
            },
            footerLeading: {
                footerLeading
            }
        )
        .onAppear {
            utility.setPopoverVisible(true)
            reloadChargeLimitConfiguration()
        }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in
            // `reloadChargeLimitConfiguration()` only assigns `@State` when the stored value differs.
            reloadChargeLimitConfiguration()
        }
        .onDisappear {
            utility.setPopoverVisible(false)
        }
    }

    // MARK: - Header

    @ViewBuilder
    private var headerAccessory: some View {
        if utility.isEnabled && utility.latestSnapshot != nil {
            DieuthynoIconButton(
                symbolName: "doc.on.doc",
                tooltip: "Copy USB-C cable diagnostics report"
            ) {
                utility.copyDiagnosticsReport()
            }

            DieuthynoIconButton(
                symbolName: "arrow.clockwise",
                tooltip: "Refresh USB-C ports and power readings",
                isBusy: utility.isRefreshing
            ) {
                utility.refreshNow()
            }
        }
    }

    // MARK: - System Power Card

    private func systemPowerCard(_ snapshot: USBCableSnapshot) -> some View {
        let power = snapshot.systemPower
        let liveWatts = snapshot.primaryLivePowerWatts
        let accent = powerAccentColor(power: power, liveWatts: liveWatts)

        return DieuthynoCard(horizontalPadding: 10, verticalPadding: 10, cornerRadius: DieuthynoMetrics.tileCornerRadius) {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: Self.powerSymbolName(for: power))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(accent)

                if let liveWatts, liveWatts >= 0.2 {
                    Text(USBCableDiagnostics.formatWatts(liveWatts))
                        .font(.system(size: 18, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(accent)
                } else if let battWatts = power.batteryWatts, abs(battWatts) >= 0.2 {
                    Text(USBCableDiagnostics.formatWatts(abs(battWatts)))
                        .font(.system(size: 18, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(accent)
                } else {
                    Text(power.isPluggedIn ? "AC" : "Battery")
                        .font(.system(size: 15, weight: .semibold, design: .rounded))
                        .foregroundStyle(.secondary)
                }

                if let volts = power.dcInVolts, let amps = power.dcInAmps, volts > 0.5, amps > 0.01 {
                    Text("\(USBCableDiagnostics.formatVolts(volts)) · \(USBCableDiagnostics.formatAmps(amps))")
                        .font(.system(size: 10.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                } else {
                    Text(powerStateLabel(for: power))
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 4)

                if let rated = power.adapterRatedWatts, power.isPluggedIn {
                    Text("\(rated)W Adapter")
                        .font(.system(size: 10, weight: .semibold))
                        .monospacedDigit()
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            Capsule()
                                .fill(accent.opacity(0.14))
                        )
                        .foregroundStyle(accent)
                } else if let pct = power.chargePercent {
                    Text("\(pct)%")
                        .font(.system(size: 10.5, weight: .semibold))
                        .monospacedDigit()
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            Capsule()
                                .fill(Color.primary.opacity(0.08))
                        )
                        .foregroundStyle(.secondary)
                }
            }

            if utility.configuration.showPowerSparkline && utility.powerHistory.elements.count >= 2 && power.isPluggedIn {
                USBCablePowerSparkline(values: utility.powerHistory.elements, tint: accent)
                    .frame(height: 24)
            }

            if power.isPluggedIn {
                HStack(spacing: 8) {
                    if let name = adapterDisplayLabel(for: power) {
                        Text(name)
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else if let pct = power.chargePercent {
                        Text(power.isCharging ? "Charging battery · \(pct)%" : "Holding battery · \(pct)%")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 4)

                    if let pct = power.chargePercent, adapterDisplayLabel(for: power) != nil {
                        Text(power.isCharging ? "Charging \(pct)%" : "\(pct)%")
                            .font(.system(size: 10, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        }
    }

    /// SF Symbol for the system power card: a charging bolt while charging from external power,
    /// a plain bolt while plugged in but not charging, otherwise a battery glyph matching the charge level.
    static func powerSymbolName(for power: USBCableSystemPowerSummary) -> String {
        if power.isPluggedIn {
            return power.hasBattery && power.isCharging ? "battery.100percent.bolt" : "bolt.fill"
        }
        guard let percent = power.chargePercent else {
            return "battery.50percent"
        }
        switch percent {
        case ..<13: return "battery.0percent"
        case ..<38: return "battery.25percent"
        case ..<63: return "battery.50percent"
        case ..<88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }

    // MARK: - Using Significant Energy

    private var significantEnergySection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Using Significant Energy")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)

            if utility.significantEnergyEntries.isEmpty {
                Text("No Apps Using Significant Energy")
                    .font(.system(size: 12))
                    .foregroundStyle(.tertiary)
            } else {
                ForEach(utility.significantEnergyEntries) { entry in
                    Button {
                        open(entry)
                    } label: {
                        HStack(spacing: 8) {
                            energyEntryIcon(entry)
                                .frame(width: 16, height: 16)
                            Text(entry.name)
                                .font(.system(size: 12))
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(entry.averageWatts.map { String(format: "Averaging %.1f W over the last 2 minutes", $0) }
                        ?? "Lowering screen brightness saves battery")
                }
            }
        }
        .padding(.horizontal, 2)
    }

    @ViewBuilder
    private func energyEntryIcon(_ entry: SignificantEnergyEntry) -> some View {
        switch entry.kind {
        case let .app(_, bundleURL):
            if let bundleURL {
                Image(nsImage: NSWorkspace.shared.icon(forFile: bundleURL.path))
                    .resizable()
                    .interpolation(.high)
            } else {
                Image(systemName: "app.dashed")
                    .font(.system(size: 13))
            }
        case .displayBrightness:
            Image(systemName: "sun.max.fill")
                .font(.system(size: 13, weight: .semibold))
        }
    }

    private func open(_ entry: SignificantEnergyEntry) {
        switch entry.kind {
        case let .app(pid, _):
            NSRunningApplication(processIdentifier: pid)?.activate()
        case .displayBrightness:
            if let url = URL(string: "x-apple.systempreferences:com.apple.Displays-Settings.extension") {
                NSWorkspace.shared.open(url)
            }
        }
    }

    // MARK: - Charge Limit Cross-Link

    private var chargeLimitHint: String {
        chargeLimitConfiguration.isEnabled
            ? "Charging held at \(chargeLimitConfiguration.limitPercent)%"
            : "Off. Cap charging to extend battery lifespan"
    }

    private var chargeLimitCrossLinkCard: some View {
        let isEnabled = chargeLimitConfiguration.isEnabled
        let tint: Color = isEnabled ? .green : .secondary

        return DieuthynoCard(horizontalPadding: 10, verticalPadding: 8, cornerRadius: DieuthynoMetrics.tileCornerRadius) {
            HStack(spacing: 8) {
                Image(systemName: isEnabled ? "bolt.batteryblock.fill" : "bolt.batteryblock")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 24, height: 24)
                    .background(
                        Circle()
                            .fill(DieuthynoSurface.iconBadgeFill(tint))
                    )

                VStack(alignment: .leading, spacing: 1) {
                    Text("Battery Charge Limit")
                        .font(.system(size: 11.5, weight: .semibold))
                    Text(chargeLimitHint)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                Button("Open Charge Limit…") {
                    NotchHostActions.shared.openDieuthynoUtilitySettings?(Self.chargeLimitUtilityID)
                }
                .buttonStyle(.link)
                .font(.system(size: 10.5))
                .help("Open Battery Charge Limit settings")
            }
        }
    }

    private func reloadChargeLimitConfiguration() {
        let store = CodableDefaultsStore<BatteryLimitConfiguration>(
            key: Self.chargeLimitStorageKey,
            category: "USBCable"
        )
        let loaded = store.load(default: BatteryLimitConfiguration())
        if loaded != chargeLimitConfiguration {
            chargeLimitConfiguration = loaded
        }
    }

    // MARK: - Ports List

    private func portsSection(_ snapshot: USBCableSnapshot) -> some View {
        let visiblePorts = utility.configuration.hideEmptyPorts
            ? snapshot.ports.filter(\.isConnected)
            : snapshot.ports

        return Group {
            if snapshot.ports.isEmpty {
                emptyPortsCard(
                    title: "No USB-C Ports Reported",
                    message: snapshot.isAppleSilicon
                        ? "macOS did not report any physical USB-C or MagSafe port controllers."
                        : "Port controller diagnostics require an Apple Silicon Mac (M1 or later)."
                )
            } else if visiblePorts.isEmpty {
                emptyPortsCard(
                    title: "No Cables Plugged In",
                    message: "Plug in a USB-C cable, charger, display, or MagSafe cable to inspect its live power, speed, and e-marker identity."
                )
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(visiblePorts) { port in
                        if port.isConnected {
                            connectedPortCard(port, systemPower: snapshot.systemPower)
                        } else {
                            emptyPortRow(port)
                        }
                    }
                }
            }
        }
    }

    private func connectedPortCard(_ port: USBCablePortInfo, systemPower: USBCableSystemPowerSummary) -> some View {
        let verdict = USBCableDiagnostics.verdict(for: port, systemPower: systemPower)
        let verdictTint = color(for: verdict.severity)
        let showTech = utility.configuration.showTechnicalDetails || expandedPortIDs.contains(port.id)
        let trustWarnings = port.cableIdentity?.trustWarnings ?? []

        return DieuthynoCard(horizontalPadding: 10, verticalPadding: 10, cornerRadius: DieuthynoMetrics.tileCornerRadius) {
        VStack(alignment: .leading, spacing: 7) {
            // Port title + live/negotiated power badge
            HStack(spacing: 6) {
                Circle()
                    .fill(verdictTint)
                    .frame(width: 7, height: 7)

                Image(systemName: port.portKind.symbolName)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)

                Text(port.displayName)
                    .font(.system(size: 12, weight: .semibold))

                Spacer(minLength: 4)

                if let live = port.livePower, live.watts >= 0.2 {
                    HStack(spacing: 3) {
                        Image(systemName: "bolt.fill")
                            .font(.system(size: 9, weight: .bold))
                        Text(USBCableDiagnostics.formatWatts(live.watts))
                            .font(.system(size: 11, weight: .semibold))
                            .monospacedDigit()
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        Capsule()
                            .fill(Color.green.opacity(0.15))
                    )
                    .foregroundStyle(.green)
                } else if let negotiated = port.negotiatedPower, negotiated.roundedWatts > 0 {
                    Text("\(negotiated.roundedWatts)W PD")
                        .font(.system(size: 10.5, weight: .semibold))
                        .monospacedDigit()
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            Capsule()
                                .fill(Color.blue.opacity(0.14))
                        )
                        .foregroundStyle(.blue)
                }

                // Nothing to toggle while details are shown for every port.
                if !utility.configuration.showTechnicalDetails {
                    Button {
                        if expandedPortIDs.contains(port.id) {
                            expandedPortIDs.remove(port.id)
                        } else {
                            expandedPortIDs.insert(port.id)
                        }
                    } label: {
                        Image(systemName: showTech ? "chevron.up" : "chevron.down")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 18, height: 18)
                    }
                    .buttonStyle(.plain)
                    .help(showTech ? "Hide technical details" : "Show technical details")
                }
            }

            // Plain-English verdict row
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: verdict.severity.symbolName)
                    .font(.system(size: 11.5))
                    .foregroundStyle(verdictTint)
                    .padding(.top, 1)

                VStack(alignment: .leading, spacing: 2) {
                    Text(verdict.headline)
                        .font(.system(size: 11.5, weight: .semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    if let detail = verdict.detail {
                        Text(detail)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            // Capability badges
            capabilityBadgesRow(for: port)

            // Live power voltage/amps & PD contract details
            if port.livePower != nil || port.negotiatedPower != nil || !port.offeredProfiles.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    if let live = port.livePower, let v = live.voltageVolts, let a = live.currentAmps, v > 0.5 {
                        compactKeyValueRow(
                            label: "Live Draw",
                            value: "\(USBCableDiagnostics.formatWatts(live.watts)) (\(USBCableDiagnostics.formatVolts(v)) × \(USBCableDiagnostics.formatAmps(a)))"
                        )
                    }
                    if let contract = port.negotiatedPower {
                        compactKeyValueRow(label: "PD Contract", value: contract.compactLabel)
                    }
                    if let pdoSummary = USBCableDiagnostics.formatPDOList(port.offeredProfiles) {
                        compactKeyValueRow(label: "Charger PDOs", value: pdoSummary)
                    }
                }
            }

            // Active Display / Transports / Connected Devices
            if let dp = port.transport.displayPort {
                compactKeyValueRow(label: "Display", value: "\(dp.displayTitle) · \(dp.linkSummary)")
            }

            if let cioGbps = port.transport.cioLinkSpeedGbps, cioGbps > 0 {
                let genText = port.transport.cioCableGeneration.map { "Gen \($0) · " } ?? ""
                compactKeyValueRow(label: "Link", value: "Thunderbolt / USB4 (\(genText)\(USBCableDiagnostics.formatSpeed(gbps: cioGbps)))")
            } else if let usb3Gbps = port.transport.usb3MaxGbps, usb3Gbps > 0 {
                let roleText = port.transport.usbDataRole.map { " · \($0)" } ?? ""
                compactKeyValueRow(label: "Link", value: "USB 3 (\(USBCableDiagnostics.formatSpeed(gbps: usb3Gbps))\(roleText))")
            }

            if !port.connectedDeviceNames.isEmpty {
                compactKeyValueRow(
                    label: port.connectedDeviceNames.count == 1 ? "Device" : "Devices",
                    value: port.connectedDeviceNames.prefix(3).joined(separator: ", ")
                )
            }

            // Trust flags warning box
            if !trustWarnings.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 4) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(.orange)
                        Text("Cable Trust Signals")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.orange)
                    }
                    ForEach(trustWarnings, id: \.self) { warning in
                        Text("• \(warning.summary)")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.orange.opacity(0.10))
                )
            }

            // Technical / Engineer Mode details
            if showTech {
                technicalDetailsBlock(for: port)
            }
        }
        }
    }

    private func capabilityBadgesRow(for port: USBCablePortInfo) -> some View {
        ChipFlowLayout(spacing: 5) {
            if let vdo = port.cableIdentity?.cableVDO {
                capabilityChip(vdo.speed.shortLabel, tint: speedChipTint(vdo.speed))
                capabilityChip(
                    "\(vdo.maxWatts)W · \(vdo.current.compactLabel)\(vdo.eprCapable ? " EPR" : "")",
                    tint: vdo.maxWatts >= 100 ? .green : .orange
                )
                capabilityChip(port.constructionType.label, tint: .secondary)
            } else if port.portKind == .magSafe {
                capabilityChip("MagSafe 3", tint: .green)
                if let vendor = port.cableIdentity?.vendorName {
                    capabilityChip(vendor, tint: .secondary)
                }
            } else {
                capabilityChip("Unmarked · 60W max", tint: .secondary)
            }

            if let vendor = port.cableIdentity?.vendorName, port.cableIdentity?.cableVDO != nil {
                capabilityChip(vendor, tint: .secondary)
            }
            if port.cableIdentity?.isUSBIFCertified == true {
                capabilityChip("USB-IF ✓", tint: .teal)
            }
        }
    }

    private func capabilityChip(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .semibold))
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                Capsule()
                    .fill(tint.opacity(tint == .secondary ? 0.12 : 0.14))
            )
            .foregroundStyle(tint == .secondary ? Color.secondary : tint)
    }

    private func compactKeyValueRow(label: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(label)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .frame(width: 72, alignment: .leading)
            Text(value)
                .font(.system(size: 10.5, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(.primary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    private func technicalDetailsBlock(for port: USBCablePortInfo) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Divider()
                .opacity(0.5)
                .padding(.vertical, 2)

            if let identity = port.cableIdentity {
                let vidStr = USBPDVendorDatabase.formattedHexID(identity.effectiveVendorID)
                let pidStr = USBPDVendorDatabase.formattedHexID(identity.productID)
                let vendorPart = identity.vendorName.map { " (\($0))" } ?? ""
                monoTechRow("E-Marker", "\(vidStr)\(vendorPart) · PID \(pidStr)")
                if identity.specRevision > 0 {
                    monoTechRow("PD Spec", "Rev \(identity.specRevision)\(identity.isUSBIFCertified ? " · XID 0x\(String(format: "%08X", identity.certXID))" : "")")
                }
                if let latency = identity.cableVDO?.latencyNanoseconds {
                    monoTechRow("Latency", "~\(latency) ns (\(port.cableIdentity?.cableVDO?.plugType.label ?? "USB-C"))")
                }
                if !identity.rawVDOs.isEmpty {
                    let hexWords = identity.rawVDOs.map { String(format: "0x%08X", $0) }.joined(separator: " ")
                    monoTechRow("Raw VDOs", hexWords)
                }
            }

            if let partner = port.partnerIdentity, partner.vendorID != 0 {
                let vidStr = USBPDVendorDatabase.formattedHexID(partner.vendorID)
                let name = partner.vendorName ?? vidStr
                let role = partner.roleLabel.map { " · \($0)" } ?? ""
                monoTechRow("Partner", "\(name) (\(vidStr))\(role)")
            }

            if !port.transport.activeTransports.isEmpty {
                monoTechRow("Transports", port.transport.activeTransports.joined(separator: ", "))
            }

            if let statsText = portStatsText(for: port) {
                monoTechRow("Port Stats", statsText)
            }

            if let fw = port.firmwareVersion {
                monoTechRow("Controller FW", fw)
            }
        }
    }

    private func portStatsText(for port: USBCablePortInfo) -> String? {
        var parts: [String] = []
        if let orient = port.orientationLabel { parts.append("Orientation \(orient)") }
        if let plugs = port.plugEventCount { parts.append("Plugs \(plugs)") }
        if port.overcurrentCount > 0 { parts.append("Overcurrent \(port.overcurrentCount)") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func monoTechRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(label)
                .font(.system(size: 9.5))
                .foregroundStyle(.secondary)
                .frame(width: 72, alignment: .leading)
            Text(value)
                .font(.system(size: 9.5, design: .monospaced))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    private func emptyPortRow(_ port: USBCablePortInfo) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(Color.secondary.opacity(0.35))
                .frame(width: 6, height: 6)
            Image(systemName: port.portKind.symbolName)
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
            Text(port.displayName)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            Spacer()
            Text("Empty")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.03))
        )
    }

    // MARK: - Banners & Footer

    private var disabledBanner: some View {
        DieuthynoCard(horizontalPadding: 10, verticalPadding: 10, cornerRadius: DieuthynoMetrics.tileCornerRadius) {
            HStack(spacing: 8) {
                Image(systemName: "pause.circle")
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text("USB-C Cable Monitor Off")
                        .font(.system(size: 12, weight: .semibold))
                    Text("Turn on to inspect connected USB-C cables, live wattage, PD contracts, and e-marker speeds.")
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
                Text("Reading USB-C port controllers and power sensors…")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var intelNoticeBanner: some View {
        DieuthynoBanner(tint: .blue, padding: 9) {
            HStack(alignment: .top, spacing: 7) {
                Image(systemName: "info.circle.fill")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.blue)
                    .padding(.top, 1)
                Text("Intel Macs do not expose USB-C e-marker or port-controller state in macOS. Battery and AC adapter power readings still work.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func copyFeedbackBanner(_ message: String) -> some View {
        DieuthynoBanner(tint: .green, padding: 7) {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.green)
                Text(message)
                    .font(.system(size: 10.5, weight: .medium))
                Spacer()
            }
        }
    }

    private func emptyPortsCard(title: String, message: String) -> some View {
        DieuthynoCard(horizontalPadding: 10, verticalPadding: 10, cornerRadius: DieuthynoMetrics.tileCornerRadius) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
                Text(message)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var footerLeading: some View {
        HStack(spacing: 8) {
            Text(footerSamplingStatus)
                .font(.system(size: 10.5))
                .monospacedDigit()
                .foregroundStyle(.secondary)

            if utility.isEnabled {
                Button(utility.configuration.hideEmptyPorts ? "Show Empty" : "Hide Empty") {
                    utility.configuration.hideEmptyPorts.toggle()
                }
                .buttonStyle(.link)
                .font(.system(size: 10.5))

                Button(utility.configuration.showTechnicalDetails ? "Simple" : "Details") {
                    utility.configuration.showTechnicalDetails.toggle()
                }
                .buttonStyle(.link)
                .font(.system(size: 10.5))
            }
        }
    }

    // MARK: - Visual Helpers

    private var iconTint: Color {
        guard utility.isEnabled else { return .secondary }
        if case .error = utility.healthState {
            return .red
        }
        if let snapshot = utility.latestSnapshot, snapshot.activeChargingPort != nil || (snapshot.primaryLivePowerWatts ?? 0) >= 0.5 {
            return .green
        }
        return .accentColor
    }

    private var footerSamplingStatus: String {
        guard utility.isEnabled else { return "Off" }
        let seconds = Int(utility.configuration.refreshIntervalSeconds.rounded())
        return utility.isPollingActive ? "Every \(seconds)s" : "Paused when hidden"
    }

    private func powerAccentColor(power: USBCableSystemPowerSummary, liveWatts: Double?) -> Color {
        if power.isPluggedIn {
            return (liveWatts ?? 0) >= 0.5 ? .green : .blue
        }
        return .orange
    }

    private func powerStateLabel(for power: USBCableSystemPowerSummary) -> String {
        if power.isCharging { return "Charging" }
        if power.isPluggedIn { return "On AC" }
        return "On Battery"
    }

    private func adapterDisplayLabel(for power: USBCableSystemPowerSummary) -> String? {
        let parts = [power.adapterManufacturer, power.adapterName].compactMap { $0 }
        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: " ")
    }

    private func color(for severity: USBCableVerdictSeverity) -> Color {
        switch severity {
        case .good: return .green
        case .info: return .blue
        case .warning: return .orange
        case .fault: return .red
        }
    }

    private func speedChipTint(_ speed: USBCableSpeedRating) -> Color {
        switch speed {
        case .usb20: return .orange
        case .usb32Gen1, .usb32Gen2: return .blue
        case .usb4Gen3, .usb4Gen4: return .teal
        }
    }
}

// MARK: - Live Power Sparkline

private struct USBCablePowerSparkline: View {
    let values: [Double]
    let tint: Color

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let height = geometry.size.height

            if width > 0 && height > 0 && values.count >= 2 {
                let finite = values.filter(\.isFinite)
                let maxVal = max(10.0, (finite.max() ?? 10.0) * 1.15)
                let points = normalizedPoints(values: values, maxVal: maxVal, width: width, height: height)

                ZStack {
                    fillPath(points: points, height: height)
                        .fill(
                            LinearGradient(
                                colors: [tint.opacity(0.24), tint.opacity(0.02)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )

                    strokePath(points: points)
                        .stroke(
                            tint,
                            style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)
                        )
                }
            }
        }
    }

    private func normalizedPoints(values: [Double], maxVal: Double, width: CGFloat, height: CGFloat) -> [CGPoint] {
        guard values.count >= 2 else { return [] }
        let insetY: CGFloat = 2.0
        let drawableHeight = max(1.0, height - insetY * 2.0)
        let stepX = width / CGFloat(values.count - 1)

        return values.enumerated().map { idx, raw in
            let clamped = min(max(raw.isFinite ? raw : 0.0, 0.0), maxVal)
            let normalized = clamped / maxVal
            return CGPoint(
                x: CGFloat(idx) * stepX,
                y: insetY + drawableHeight * (1.0 - CGFloat(normalized))
            )
        }
    }

    private func strokePath(points: [CGPoint]) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: first)
        for pt in points.dropFirst() {
            path.addLine(to: pt)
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

// MARK: - Wrapping Chip Flow Layout

private struct ChipFlowLayout: Layout {
    var spacing: CGFloat = 5

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var totalWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            rowHeight = max(rowHeight, size.height)
            x += size.width + spacing
            totalWidth = max(totalWidth, x - spacing)
        }

        return CGSize(width: min(maxWidth, totalWidth), height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            rowHeight = max(rowHeight, size.height)
            x += size.width + spacing
        }
    }
}
