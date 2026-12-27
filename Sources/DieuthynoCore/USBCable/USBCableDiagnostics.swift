import Foundation

public enum USBCableVerdictSeverity: String, Codable, Equatable, Hashable, Sendable {
    case good
    case info
    case warning
    case fault

    public var symbolName: String {
        switch self {
        case .good:
            return "checkmark.circle.fill"
        case .info:
            return "info.circle.fill"
        case .warning:
            return "exclamationmark.triangle.fill"
        case .fault:
            return "exclamationmark.octagon.fill"
        }
    }
}

/// Plain-English summary verdict for a physical port and its connected cable/device/charger.
public struct USBCableVerdict: Equatable, Hashable, Sendable {
    public let severity: USBCableVerdictSeverity
    public let headline: String
    public let detail: String?

    public init(severity: USBCableVerdictSeverity, headline: String, detail: String? = nil) {
        self.severity = severity
        self.headline = headline
        self.detail = detail
    }
}

/// Plain-English diagnostics, bottleneck detection, and formatting for USB-C cables and ports.
public enum USBCableDiagnostics {

    // MARK: - Port Verdict Engine

    public static func verdict(
        for port: USBCablePortInfo,
        systemPower: USBCableSystemPowerSummary
    ) -> USBCableVerdict {
        guard port.isConnected else {
            return USBCableVerdict(
                severity: .info,
                headline: "Nothing plugged in",
                detail: nil
            )
        }

        // 1. Hardware faults always take highest precedence.
        if port.isLiquidDetected {
            return USBCableVerdict(
                severity: .fault,
                headline: "Liquid detected in port",
                detail: "Unplug the cable and let the connector dry before charging (\(port.ldcmState ?? "Alert"))."
            )
        }

        if port.overcurrentCount > 0 {
            let suffix = port.overcurrentCount == 1 ? "event" : "events"
            return USBCableVerdict(
                severity: .fault,
                headline: "Overcurrent fault detected",
                detail: "\(port.overcurrentCount) overcurrent \(suffix) recorded on this port. Inspect the cable or connected device."
            )
        }

        // 2. Charging / power delivery bottleneck analysis.
        if let chargingVerdict = evaluateChargingVerdict(for: port, systemPower: systemPower) {
            return chargingVerdict
        }

        // 3. DisplayPort / Thunderbolt / USB data link diagnostics.
        if let dp = port.transport.displayPort {
            let cableSpeed = effectiveCableSpeedLabel(for: port)
            let isReducedLanes = (dp.laneCount ?? 4) <= 2 && (dp.maxLaneCount ?? 4) >= 4
            if isReducedLanes {
                return USBCableVerdict(
                    severity: .info,
                    headline: "Display connected on 2 lanes",
                    detail: "\(dp.displayTitle) (\(dp.linkSummary)). Sharing lanes with USB data."
                )
            }
            return USBCableVerdict(
                severity: .good,
                headline: "Display connected",
                detail: "\(dp.displayTitle) · \(dp.linkSummary)\(cableSpeed.map { " · \($0)" } ?? "")"
            )
        }

        if let cioGbps = port.transport.cioLinkSpeedGbps, cioGbps > 0 {
            let genLabel = port.transport.cioCableGeneration.map { "Gen \($0) " } ?? ""
            return USBCableVerdict(
                severity: .good,
                headline: "Thunderbolt / USB4 active at \(formatSpeed(gbps: cioGbps))",
                detail: "\(genLabel)\(cableCapabilitySummary(for: port))"
            )
        }

        if let usb3Gbps = port.transport.usb3MaxGbps, usb3Gbps > 0 {
            return USBCableVerdict(
                severity: .good,
                headline: "USB data active at \(formatSpeed(gbps: usb3Gbps))",
                detail: cableCapabilitySummary(for: port)
            )
        }

        if let vdo = port.cableIdentity?.cableVDO {
            // A reserved speed code also decodes as `.usb20`, but says nothing about the real speed.
            let isSpeedReserved = vdo.warnings.contains { warning in
                if case .reservedSpeedEncoding = warning { return true }
                return false
            }
            if vdo.speed == .usb20 && !isSpeedReserved && !port.connectedDeviceNames.isEmpty {
                return USBCableVerdict(
                    severity: .warning,
                    headline: "USB 2.0 cable limiting data speed",
                    detail: "Cable tops out at 480 Mbps (\(vdo.maxWatts)W charging). Swap for a USB 3 / USB4 cable for faster transfers."
                )
            }
            if !vdo.warnings.isEmpty || (port.cableIdentity?.trustWarnings.isEmpty == false) {
                return USBCableVerdict(
                    severity: .warning,
                    headline: "Cable e-marker has unusual fields",
                    detail: port.cableIdentity?.trustWarnings.first?.summary
                )
            }
            return USBCableVerdict(
                severity: .good,
                headline: "\(vdo.speed.shortLabel) · \(vdo.maxWatts)W cable",
                detail: "\(port.constructionType.label) cable rated for \(vdo.current.compactLabel) up to \(vdo.maxWatts)W."
            )
        }

        if port.portKind == .magSafe {
            return USBCableVerdict(
                severity: .good,
                headline: "MagSafe 3 connected",
                detail: systemPower.adapterRatedWatts.map { "\($0)W power adapter attached." }
            )
        }

        if !port.connectedDeviceNames.isEmpty {
            return USBCableVerdict(
                severity: .info,
                headline: "Connected (\(port.connectedDeviceNames.first ?? "USB device"))",
                detail: "Unmarked cable (no e-marker chip; standard up to 60W / 3A)."
            )
        }

        return USBCableVerdict(
            severity: .info,
            headline: "Cable connected",
            detail: "Unmarked USB-C cable (up to 60W / 3A) or reading e-marker."
        )
    }

    private static func evaluateChargingVerdict(
        for port: USBCablePortInfo,
        systemPower: USBCableSystemPowerSummary
    ) -> USBCableVerdict? {
        guard port.isChargingInput else { return nil }

        let negotiatedWatts = port.negotiatedPower?.roundedWatts
        let liveWatts = port.livePower?.watts
        let maxOfferedWatts = port.offeredProfiles.map(\.roundedWatts).max()
        let cableMaxWatts = port.cableIdentity?.cableVDO?.maxWatts
        let isUnmarkedUSBC = port.portKind == .usbC && port.cableIdentity?.cableVDO == nil

        // Case A: Cable is clearly bottlenecking a higher-power charger (e.g. 96W/100W/140W charger capped at 60W by a 3A/unmarked cable).
        if let negotiated = negotiatedWatts, negotiated <= 65 {
            if let cableMax = cableMaxWatts, cableMax <= 65 {
                let chargerCeiling = max(maxOfferedWatts ?? 0, systemPower.adapterRatedWatts ?? 0)
                if chargerCeiling >= 70 {
                    return USBCableVerdict(
                        severity: .warning,
                        headline: "Cable is limiting charging speed",
                        detail: "Charger can deliver \(chargerCeiling)W, but this \(cableMax)W (3A) cable caps negotiation at \(negotiated)W."
                    )
                }
            } else if isUnmarkedUSBC, let rated = systemPower.adapterRatedWatts, rated >= 70 {
                return USBCableVerdict(
                    severity: .warning,
                    headline: "Cable may be limiting charging speed",
                    detail: "Unmarked USB-C cable (3A / 60W max) is capping a \(rated)W charger at \(negotiated)W."
                )
            }
        }

        // Case B: Charger is limiting a high-power cable (e.g. 100W/240W cable plugged into a <=45W charger).
        if let negotiated = negotiatedWatts, negotiated <= 45 {
            if let cableMax = cableMaxWatts, cableMax >= 100 {
                return USBCableVerdict(
                    severity: .warning,
                    headline: "Charger is limiting charging speed",
                    detail: "Cable supports up to \(cableMax)W, but the connected power source only offers \(negotiated)W."
                )
            }
            return USBCableVerdict(
                severity: .info,
                headline: "Low-power charger (\(negotiated)W)",
                detail: liveWatts.map { "Currently drawing \(formatWatts($0)). Battery may charge slowly under load." }
            )
        }

        // Case C: EPR fast charging (>100W)
        if let negotiated = negotiatedWatts, negotiated > 100 {
            let liveSuffix = liveWatts.map { " · drawing \(formatWatts($0)) now" } ?? ""
            return USBCableVerdict(
                severity: .good,
                headline: "EPR fast charging at \(negotiated)W",
                detail: "Extended Power Range negotiated\(liveSuffix)."
            )
        }

        // Case D: Healthy charging (or Mac is holding charge / near full)
        if let negotiated = negotiatedWatts, negotiated > 0 {
            if let live = liveWatts, live > 0.5 {
                if !systemPower.isCharging, let pct = systemPower.chargePercent {
                    return USBCableVerdict(
                        severity: .good,
                        headline: "Charger and cable are fine (\(negotiated)W)",
                        detail: "Drawing \(formatWatts(live)) while holding battery at \(pct)%."
                    )
                }
                return USBCableVerdict(
                    severity: .good,
                    headline: "Charging well at \(negotiated)W",
                    detail: "Drawing \(formatWatts(live)) live (up to \(negotiated)W negotiated)."
                )
            }
            return USBCableVerdict(
                severity: .good,
                headline: "Charging well at \(negotiated)W",
                detail: cableCapabilitySummary(for: port)
            )
        }

        if let live = liveWatts, live >= 1.0 {
            return USBCableVerdict(
                severity: .good,
                headline: "Drawing \(formatWatts(live))",
                detail: cableCapabilitySummary(for: port)
            )
        }

        return nil
    }

    // MARK: - Cable Summary Helpers

    public static func cableCapabilitySummary(for port: USBCablePortInfo) -> String {
        if port.portKind == .magSafe {
            if let negotiated = port.negotiatedPower {
                return "MagSafe 3 · \(negotiated.compactLabel)"
            }
            return "MagSafe 3 power cable"
        }

        if let vdo = port.cableIdentity?.cableVDO {
            var parts: [String] = [
                vdo.current.compactLabel,
                "\(vdo.maxWatts)W\(vdo.eprCapable ? " EPR" : "")",
                vdo.speed.shortLabel
            ]
            if port.constructionType == .optical {
                parts.append("Optical")
            } else if port.constructionType == .active {
                parts.append("Active")
            }
            return parts.joined(separator: " · ")
        }

        return "Unmarked USB-C · 3A · 60W max"
    }

    public static func effectiveCableSpeedLabel(for port: USBCablePortInfo) -> String? {
        if let vdo = port.cableIdentity?.cableVDO {
            return vdo.speed.shortLabel
        }
        if let cioGbps = port.transport.cioLinkSpeedGbps, cioGbps > 0 {
            return "USB4 / TB \(formatSpeed(gbps: cioGbps))"
        }
        if let usb3Gbps = port.transport.usb3MaxGbps, usb3Gbps > 0 {
            return "USB 3 \(formatSpeed(gbps: usb3Gbps))"
        }
        return nil
    }

    public static func effectiveCableSpeedBadge(for port: USBCablePortInfo) -> String? {
        if let vdo = port.cableIdentity?.cableVDO {
            return vdo.speed.compactBadge
        }
        if let cioGbps = port.transport.cioLinkSpeedGbps, cioGbps >= 1.0 {
            return "\(Int(cioGbps.rounded()))G"
        }
        if let usb3Gbps = port.transport.usb3MaxGbps, usb3Gbps >= 1.0 {
            return "\(Int(usb3Gbps.rounded()))G"
        }
        return nil
    }

    // MARK: - Formatting & Menu Bar Strings

    public static func formatWatts(_ watts: Double) -> String {
        guard watts.isFinite else { return "--" }
        let absVal = abs(watts)
        if absVal >= 100.0 {
            return String(format: "%.0fW", absVal)
        }
        return String(format: "%.1fW", absVal)
    }

    public static func formatCompactWatts(_ watts: Double) -> String {
        guard watts.isFinite else { return "--" }
        let absVal = abs(watts)
        if absVal >= 10.0 {
            return String(format: "%.0fW", absVal)
        }
        return String(format: "%.1fW", absVal)
    }

    public static func formatVolts(_ volts: Double) -> String {
        guard volts.isFinite else { return "--" }
        return String(format: "%.1fV", volts)
    }

    public static func formatAmps(_ amps: Double) -> String {
        guard amps.isFinite else { return "--" }
        return String(format: "%.2fA", amps)
    }

    public static func formatSpeed(gbps: Double) -> String {
        guard gbps.isFinite, gbps > 0 else { return "--" }
        if gbps < 1.0 {
            let mbps = Int((gbps * 1000.0).rounded())
            return "\(mbps) Mbps"
        }
        if abs(gbps - gbps.rounded()) < 0.05 {
            return "\(Int(gbps.rounded())) Gbps"
        }
        return String(format: "%.1f Gbps", gbps)
    }

    public static func formatPDOList(_ profiles: [USBPDPowerProfile]) -> String? {
        guard !profiles.isEmpty else { return nil }
        var seen: Set<String> = []
        let sorted = profiles.sorted { $0.voltageMillivolts < $1.voltageMillivolts }
        let labels = sorted.compactMap { profile -> String? in
            let label = profile.voltageShortLabel
            guard seen.insert(label).inserted else { return nil }
            return label
        }
        return labels.isEmpty ? nil : labels.joined(separator: " / ")
    }

    public static func menuBarTitle(
        snapshot: USBCableSnapshot?,
        style: USBCableMenuBarStyle
    ) -> String? {
        guard style != .iconOnly, let snapshot else { return nil }

        switch style {
        case .iconOnly:
            return nil

        case .batteryPercent:
            // Drawn as a battery glyph with the percentage inside; only fall back to text
            // (live watts) on Macs without a battery.
            guard snapshot.systemPower.hasBattery, snapshot.systemPower.chargePercent != nil else {
                return menuBarTitle(snapshot: snapshot, style: .powerWatts)
            }
            return nil

        case .powerWatts:
            if let watts = snapshot.primaryLivePowerWatts, watts >= 0.5 {
                return formatCompactWatts(watts)
            }
            return nil

        case .powerAndSpeed:
            let wattsPart = snapshot.primaryLivePowerWatts.flatMap { $0 >= 0.5 ? formatCompactWatts($0) : nil }
            let primaryPort = snapshot.activeChargingPort ?? snapshot.connectedPorts.first
            let speedPart = primaryPort.flatMap { effectiveCableSpeedBadge(for: $0) }
            switch (wattsPart, speedPart) {
            case (let w?, let s?):
                return "\(w) · \(s)"
            case (let w?, nil):
                return w
            case (nil, let s?):
                return s
            case (nil, nil):
                return nil
            }

        case .connectedCount:
            let count = snapshot.connectedPorts.count
            guard count > 0 else { return nil }
            return "\(count)"
        }
    }

    public static func statusLine(for snapshot: USBCableSnapshot?) -> String {
        guard let snapshot else {
            return "Scanning USB-C ports…"
        }

        let connected = snapshot.connectedPorts
        if let watts = snapshot.primaryLivePowerWatts, watts >= 0.5 {
            if connected.isEmpty {
                return "\(formatWatts(watts)) in"
            }
            let suffix = connected.count == 1 ? "1 cable" : "\(connected.count) cables"
            return "\(formatWatts(watts)) in · \(suffix)"
        }

        if connected.isEmpty {
            if !snapshot.isAppleSilicon {
                return "Intel Mac · power only"
            }
            return "No cables plugged in"
        }

        if connected.count == 1, let port = connected.first {
            if let speed = effectiveCableSpeedBadge(for: port) {
                return "\(port.displayName) · \(speed)"
            }
            return "\(port.displayName) connected"
        }

        return "\(connected.count) cables connected"
    }

    // MARK: - Plain-Text Diagnostic Report (Clipboard Export)

    public static func plainTextReport(for snapshot: USBCableSnapshot) -> String {
        var lines: [String] = []
        lines.append("dieuthyno USB-C Cable Diagnostics")
        lines.append("Architecture: \(snapshot.isAppleSilicon ? "Apple Silicon" : "Intel (limited port data)")")

        let power = snapshot.systemPower
        if let dcIn = power.dcInWatts, dcIn > 0.1 {
            var detail = "System Power In: \(formatWatts(dcIn))"
            if let v = power.dcInVolts, let a = power.dcInAmps, v > 0 {
                detail += " (\(formatVolts(v)) × \(formatAmps(a)))"
            }
            if let rated = power.adapterRatedWatts {
                detail += " · \(rated)W Adapter"
            }
            lines.append(detail)
        } else if power.isPluggedIn, let rated = power.adapterRatedWatts {
            lines.append("Power Adapter: \(rated)W connected")
        }

        if snapshot.ports.isEmpty {
            lines.append("")
            lines.append("No USB-C or MagSafe ports detected.")
            return lines.joined(separator: "\n")
        }

        for port in snapshot.ports {
            lines.append("")
            let v = verdict(for: port, systemPower: power)
            lines.append("\(port.displayName) — \(v.headline)")
            guard port.isConnected else { continue }

            if let detail = v.detail {
                lines.append("  Summary: \(detail)")
            }
            lines.append("  Cable: \(cableCapabilitySummary(for: port))")

            if let live = port.livePower, live.watts >= 0.2 {
                var liveLine = "  Live Power: \(formatWatts(live.watts))"
                if let volts = live.voltageVolts, let amps = live.currentAmps, volts > 0 {
                    liveLine += " (\(formatVolts(volts)) × \(formatAmps(amps)))"
                }
                lines.append(liveLine)
            }

            if let contract = port.negotiatedPower {
                lines.append("  PD Contract: \(contract.compactLabel)")
            }

            if let pdos = formatPDOList(port.offeredProfiles) {
                lines.append("  Charger PDOs: \(pdos)")
            }

            if let identity = port.cableIdentity {
                let vid = USBPDVendorDatabase.formattedHexID(identity.effectiveVendorID)
                let pid = USBPDVendorDatabase.formattedHexID(identity.productID)
                let vendorSuffix = identity.vendorName.map { " (\($0))" } ?? ""
                lines.append("  E-Marker: VID \(vid)\(vendorSuffix) · PID \(pid) · PD Rev \(identity.specRevision)\(identity.isUSBIFCertified ? " · USB-IF XID 0x\(String(format: "%08X", identity.certXID))" : "")")
            }

            if !port.transport.activeTransports.isEmpty {
                lines.append("  Transports: \(port.transport.activeTransports.joined(separator: ", "))")
            }

            if let dp = port.transport.displayPort {
                lines.append("  Display: \(dp.displayTitle) (\(dp.linkSummary))")
            }

            if !port.connectedDeviceNames.isEmpty {
                lines.append("  Devices: \(port.connectedDeviceNames.joined(separator: ", "))")
            }

            if let warnings = port.cableIdentity?.trustWarnings, !warnings.isEmpty {
                for warning in warnings {
                    lines.append("  Trust Flag: \(warning.summary)")
                }
            }
        }

        return lines.joined(separator: "\n")
    }
}
