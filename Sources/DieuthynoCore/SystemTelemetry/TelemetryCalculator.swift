import Foundation

/// Pure-Swift delta calculations and display formatters for Power & System Telemetry.
public enum TelemetryCalculator {
    private static let posixLocale = Locale(identifier: "en_US_POSIX")
    private static let max32BitWrapDelta = UInt64(UInt32.max / 2)

    // MARK: - CPU Delta

    /// Computes instantaneous CPU load percentages from two sequential `CPUTicks` readings.
    /// Counter regressions on individual buckets are clamped to zero rather than underflowing.
    public static func cpuTelemetry(previous: CPUTicks, current: CPUTicks) -> CPUTelemetry {
        let userDelta = monotonicDelta(previous: previous.user, current: current.user)
            &+ monotonicDelta(previous: previous.nice, current: current.nice)
        let systemDelta = monotonicDelta(previous: previous.system, current: current.system)
        let idleDelta = monotonicDelta(previous: previous.idle, current: current.idle)

        let totalDelta = userDelta &+ systemDelta &+ idleDelta
        guard totalDelta > 0 else {
            return .zero
        }

        let totalDouble = Double(totalDelta)
        let userPercent = clampPercent((Double(userDelta) / totalDouble) * 100.0)
        let systemPercent = clampPercent((Double(systemDelta) / totalDouble) * 100.0)
        let idlePercent = clampPercent((Double(idleDelta) / totalDouble) * 100.0)
        let totalPercent = clampPercent(userPercent + systemPercent)

        return CPUTelemetry(
            userPercent: userPercent,
            systemPercent: systemPercent,
            idlePercent: idlePercent,
            totalPercent: totalPercent
        )
    }

    // MARK: - Memory Calculation

    /// Computes macOS Activity Monitor-aligned memory metrics from `vm_statistics64` page counts.
    public static func memoryTelemetry(
        totalBytes: UInt64,
        pageSize: UInt64,
        internalPages: UInt64,
        purgeablePages: UInt64,
        wiredPages: UInt64,
        activePages: UInt64,
        compressedPages: UInt64,
        freePages: UInt64,
        pressureLevel: MemoryPressureLevel
    ) -> MemoryTelemetry {
        let appPages = internalPages >= purgeablePages ? (internalPages - purgeablePages) : 0
        let appBytes = saturatingMultiply(appPages, pageSize)
        let wiredBytes = saturatingMultiply(wiredPages, pageSize)
        let activeBytes = saturatingMultiply(activePages, pageSize)
        let compressedBytes = saturatingMultiply(compressedPages, pageSize)
        let freeBytes = saturatingMultiply(freePages, pageSize)

        let rawUsed = saturatingAdd(saturatingAdd(appBytes, wiredBytes), compressedBytes)
        let usedBytes = totalBytes > 0 ? min(rawUsed, totalBytes) : rawUsed
        let usagePercent: Double
        if totalBytes > 0 {
            usagePercent = clampPercent((Double(usedBytes) / Double(totalBytes)) * 100.0)
        } else {
            usagePercent = 0.0
        }

        return MemoryTelemetry(
            totalBytes: totalBytes,
            usedBytes: usedBytes,
            appBytes: appBytes,
            wiredBytes: wiredBytes,
            activeBytes: activeBytes,
            compressedBytes: compressedBytes,
            freeBytes: freeBytes,
            usagePercent: usagePercent,
            pressureLevel: pressureLevel
        )
    }

    // MARK: - Network Delta & Wraparound

    /// Determines whether a BSD interface name should be included in throughput sampling.
    /// Includes physical interfaces (`en*`, `pdp_ip*`) while excluding loopback (`lo*`),
    /// VPN/tunnel interfaces (`utun*`, `ppp*`, `ipsec*`, whose bytes also traverse physical
    /// interfaces and would otherwise be double-counted), and internal virtual interfaces
    /// (`awdl*`, `llw*`, `anpi*`, `ap*`, `gif*`, `stf*`).
    public static func isTrackedNetworkInterface(_ name: String) -> Bool {
        guard !name.isEmpty else { return false }
        if name.hasPrefix("lo")
            || name.hasPrefix("awdl")
            || name.hasPrefix("llw")
            || name.hasPrefix("anpi")
            || name.hasPrefix("ap")
            || name.hasPrefix("gif")
            || name.hasPrefix("stf")
            || name.hasPrefix("utun")
            || name.hasPrefix("ppp")
            || name.hasPrefix("ipsec") {
            return false
        }
        return name.hasPrefix("en")
            || name.hasPrefix("pdp_ip")
    }

    /// Computes byte counter delta with 32-bit `if_data` wraparound support and counter-reset protection.
    ///
    /// When `current < previous` and `previous` fits in `UInt32`, treats the transition as a 32-bit
    /// wraparound if the wrapped distance is plausible (`<= UInt32.max / 2`); otherwise treats it as an
    /// interface counter reset and returns `0` to prevent artificial throughput spikes.
    public static func networkByteDelta(previous: UInt64, current: UInt64) -> UInt64 {
        if current >= previous {
            return current - previous
        }
        let max32 = UInt64(UInt32.max)
        if previous <= max32 {
            let wrapped = (max32 - previous) + current + 1
            return wrapped <= max32BitWrapDelta ? wrapped : 0
        }
        return 0
    }

    /// Computes network throughput from two sequential aggregate `NetworkByteCounters` samples.
    public static func networkTelemetry(
        previous: NetworkByteCounters,
        current: NetworkByteCounters,
        elapsedSeconds: TimeInterval? = nil,
        activeInterfaceCount: Int = 1
    ) -> NetworkTelemetry {
        let elapsed = elapsedSeconds ?? (current.timestamp - previous.timestamp)
        guard elapsed.isFinite, elapsed > 0 else {
            return NetworkTelemetry(
                downloadBytesPerSecond: 0.0,
                uploadBytesPerSecond: 0.0,
                activeInterfaceCount: activeInterfaceCount
            )
        }

        let rxDelta = networkByteDelta(previous: previous.receivedBytes, current: current.receivedBytes)
        let txDelta = networkByteDelta(previous: previous.sentBytes, current: current.sentBytes)

        return NetworkTelemetry(
            downloadBytesPerSecond: Double(rxDelta) / elapsed,
            uploadBytesPerSecond: Double(txDelta) / elapsed,
            activeInterfaceCount: activeInterfaceCount
        )
    }

    /// Computes aggregate throughput across per-interface counter dictionaries so newly appearing
    /// or disappearing interfaces do not introduce spikes or negative deltas.
    public static func networkTelemetry(
        previousInterfaces: [String: NetworkByteCounters],
        currentInterfaces: [String: NetworkByteCounters],
        elapsedSeconds: TimeInterval
    ) -> NetworkTelemetry {
        let activeCount = currentInterfaces.count
        guard elapsedSeconds.isFinite, elapsedSeconds > 0 else {
            return NetworkTelemetry(
                downloadBytesPerSecond: 0.0,
                uploadBytesPerSecond: 0.0,
                activeInterfaceCount: activeCount
            )
        }

        var totalRxDelta: UInt64 = 0
        var totalTxDelta: UInt64 = 0

        for (interfaceName, current) in currentInterfaces {
            guard let previous = previousInterfaces[interfaceName] else {
                continue
            }
            totalRxDelta = saturatingAdd(
                totalRxDelta,
                networkByteDelta(previous: previous.receivedBytes, current: current.receivedBytes)
            )
            totalTxDelta = saturatingAdd(
                totalTxDelta,
                networkByteDelta(previous: previous.sentBytes, current: current.sentBytes)
            )
        }

        return NetworkTelemetry(
            downloadBytesPerSecond: Double(totalRxDelta) / elapsedSeconds,
            uploadBytesPerSecond: Double(totalTxDelta) / elapsedSeconds,
            activeInterfaceCount: activeCount
        )
    }

    // MARK: - Battery Math

    /// Interprets raw 64-bit `AppleSmartBattery` `InstantAmperage`/`Amperage` as signed milliamps.
    /// macOS IOKit stores negative discharge current in 64-bit two's-complement representation.
    public static func signedMilliamps(fromRawUnsigned raw: UInt64) -> Int {
        Int(clamping: Int64(bitPattern: raw))
    }

    /// Computes signed battery power in watts from voltage (mV) and signed current (mA).
    /// Positive = charging, negative = discharging, `0.0` = idle.
    public static func batteryWattage(voltageMillivolts: Int, amperageMilliamps: Int) -> Double {
        guard voltageMillivolts > 0 else { return 0.0 }
        let watts = (Double(voltageMillivolts) * Double(amperageMilliamps)) / 1_000_000.0
        guard watts.isFinite else { return 0.0 }
        return abs(watts) < 0.0001 ? 0.0 : watts
    }

    /// Computes battery health percentage clamped to `0...100`.
    public static func batteryHealthPercent(maxCapacity: Int, designCapacity: Int) -> Double? {
        guard designCapacity > 0, maxCapacity >= 0 else { return nil }
        let percent = (Double(maxCapacity) / Double(designCapacity)) * 100.0
        return clampPercent(percent)
    }

    /// Converts raw `AppleSmartBattery` `Temperature` (hundredths of a degree Celsius) into °C.
    public static func batteryTemperatureCelsius(rawCentiDegrees: Int) -> Double? {
        let celsius = Double(rawCentiDegrees) / 100.0
        guard celsius >= -20.0, celsius <= 120.0 else { return nil }
        return celsius
    }

    public static func celsiusToFahrenheit(_ celsius: Double) -> Double {
        (celsius * 9.0 / 5.0) + 32.0
    }

    // MARK: - Formatting

    /// Formats signed wattage: full mode (`"+28.4W"`, `"-12.3W"`, `"0.0W"`) or compact menu bar mode
    /// (`"-11.4W"`, `"+42W"`, `"0W"`).
    public static func formatWattage(_ watts: Double, compact: Bool = false) -> String {
        guard watts.isFinite else {
            return compact ? "0W" : "0.0W"
        }
        let magnitude = abs(watts)
        if magnitude < 0.05 {
            return compact ? "0W" : "0.0W"
        }
        let sign = watts > 0 ? "+" : "-"
        if compact && magnitude >= 20.0 {
            return "\(sign)\(String(format: "%.0f", locale: posixLocale, magnitude))W"
        }
        return "\(sign)\(String(format: "%.1f", locale: posixLocale, magnitude))W"
    }

    /// Formats temperature in the requested unit (e.g. `"31.4°C"` or `"88.5°F"`).
    public static func formatTemperature(celsius: Double, unit: TelemetryTemperatureUnit) -> String {
        guard celsius.isFinite else { return "--" }
        let value = unit == .celsius ? celsius : celsiusToFahrenheit(celsius)
        return "\(String(format: "%.1f", locale: posixLocale, value))\(unit.symbol)"
    }

    /// Formats remaining battery time in minutes as `"Xh Ym"` (or `"Ym"` under one hour).
    /// Returns `nil` when `minutes` is `nil`, negative, or IOKit's unknown sentinel (`>= 65535`).
    public static func formatTimeRemaining(minutes: Int?) -> String? {
        guard let minutes, minutes >= 0, minutes < 65_535 else {
            return nil
        }
        let hours = minutes / 60
        let remainingMinutes = minutes % 60
        if hours > 0 {
            return "\(hours)h \(remainingMinutes)m"
        }
        return "\(remainingMinutes)m"
    }

    /// Formats a percentage clamped to `0...100` (e.g. `"24%"` or `"24.5%"`).
    public static func formatPercent(_ percent: Double, decimals: Int = 0) -> String {
        let clamped = clampPercent(percent)
        let resolvedDecimals = max(0, decimals)
        return "\(String(format: "%.\(resolvedDecimals)f", locale: posixLocale, clamped))%"
    }

    /// Formats byte counts in binary units matching macOS memory readouts (e.g. `"12.4 GB"`, `"512 MB"`).
    public static func formatBytes(_ bytes: UInt64) -> String {
        let gib = 1_073_741_824.0
        let mib = 1_048_576.0
        let kib = 1_024.0
        let value = Double(bytes)

        if value >= gib {
            return "\(String(format: "%.1f", locale: posixLocale, value / gib)) GB"
        }
        if value >= mib {
            return "\(String(format: "%.0f", locale: posixLocale, value / mib)) MB"
        }
        if value >= kib {
            return "\(String(format: "%.0f", locale: posixLocale, value / kib)) KB"
        }
        return "\(bytes) B"
    }

    /// Formats network throughput in bytes/sec (full e.g. `"1.2 MB/s"`, compact e.g. `"1.2M"`).
    public static func formatRate(bytesPerSecond: Double, compact: Bool = false) -> String {
        let rate = bytesPerSecond.isFinite ? max(0.0, bytesPerSecond) : 0.0

        // Each unit starts where the one below would round up to 1000.
        if rate >= (compact ? 999_500_000.0 : 999_950_000.0) {
            let scaled = rate / 1_000_000_000.0
            let number = String(format: "%.1f", locale: posixLocale, scaled)
            return compact ? "\(number)G" : "\(number) GB/s"
        }
        if rate >= 999_500.0 {
            let scaled = rate / 1_000_000.0
            let decimals = (compact && scaled >= 100.0) ? 0 : 1
            let number = String(format: "%.\(decimals)f", locale: posixLocale, scaled)
            return compact ? "\(number)M" : "\(number) MB/s"
        }
        if rate >= 999.5 {
            let scaled = rate / 1_000.0
            let number = String(format: "%.0f", locale: posixLocale, scaled)
            return compact ? "\(number)K" : "\(number) KB/s"
        }
        let number = String(format: "%.0f", locale: posixLocale, rate)
        return compact ? "\(number)B" : "\(number) B/s"
    }

    /// Builds the compact menu bar readout string for the selected `MenuBarTelemetryMetric`.
    public static func menuBarTitle(
        for snapshot: SystemTelemetrySnapshot?,
        metric: MenuBarTelemetryMetric
    ) -> String? {
        if metric == .iconOnly {
            return nil
        }
        guard let snapshot else {
            return nil
        }

        switch metric {
        case .iconOnly:
            return nil
        case .powerWatts:
            guard snapshot.battery.hasBattery, let watts = snapshot.battery.wattage else {
                return nil
            }
            return formatWattage(watts, compact: true)
        case .cpuPercent:
            return formatPercent(snapshot.cpu.totalPercent)
        case .memoryPercent:
            return formatPercent(snapshot.memory.usagePercent)
        case .networkSpeed:
            let down = snapshot.network.downloadBytesPerSecond
            let up = snapshot.network.uploadBytesPerSecond
            if up > down && up >= 1_000.0 {
                return "↑\(formatRate(bytesPerSecond: up, compact: true))"
            }
            return "↓\(formatRate(bytesPerSecond: down, compact: true))"
        case .powerAndCPU:
            let cpuText = formatPercent(snapshot.cpu.totalPercent)
            if snapshot.battery.hasBattery, let watts = snapshot.battery.wattage {
                return "\(formatWattage(watts, compact: true)) · \(cpuText)"
            }
            return cpuText
        }
    }

    // MARK: - Private Helpers

    private static func monotonicDelta(previous: UInt64, current: UInt64) -> UInt64 {
        current >= previous ? (current - previous) : 0
    }

    private static func clampPercent(_ value: Double) -> Double {
        guard value.isFinite else { return 0.0 }
        return min(max(value, 0.0), 100.0)
    }

    private static func saturatingAdd(_ lhs: UInt64, _ rhs: UInt64) -> UInt64 {
        let (sum, overflow) = lhs.addingReportingOverflow(rhs)
        return overflow ? UInt64.max : sum
    }

    private static func saturatingMultiply(_ lhs: UInt64, _ rhs: UInt64) -> UInt64 {
        let (product, overflow) = lhs.multipliedReportingOverflow(by: rhs)
        return overflow ? UInt64.max : product
    }
}
