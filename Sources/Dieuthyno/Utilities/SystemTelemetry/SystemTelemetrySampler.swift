import Darwin
import Foundation
import DieuthynoCore

/// Low-overhead macOS hardware telemetry sampler using the shared `PowerHardwareMonitor` (`AppleSmartBattery` + `IOPowerSources`),
/// Mach `host_statistics64` (`HOST_CPU_LOAD_INFO`, `HOST_VM_INFO64`), `sysctlbyname`, and BSD `getifaddrs`.
public actor SystemTelemetrySampler {
    /// Result of a telemetry sample including whether delta-based metrics (CPU & network) had a valid prior baseline.
    public struct SampleResult: Sendable {
        public let snapshot: SystemTelemetrySnapshot
        public let hasValidCPUDelta: Bool
        public let hasValidNetworkDelta: Bool

        public init(
            snapshot: SystemTelemetrySnapshot,
            hasValidCPUDelta: Bool,
            hasValidNetworkDelta: Bool
        ) {
            self.snapshot = snapshot
            self.hasValidCPUDelta = hasValidCPUDelta
            self.hasValidNetworkDelta = hasValidNetworkDelta
        }

        public var needsWarmupSample: Bool {
            !hasValidCPUDelta || !hasValidNetworkDelta
        }
    }

    private var previousCPUTicks: CPUTicks?
    private var previousNetworkInterfaces: [String: NetworkByteCounters]?
    private var previousNetworkTimestamp: TimeInterval?
    private var previousSampleUptime: TimeInterval?

    public init() {}

    /// Clears stateful delta baselines (e.g. after system sleep/wake, polling pause, or re-enabling)
    /// so the next sample does not compute a stale cross-gap rate.
    public func resetBaselines() {
        previousCPUTicks = nil
        previousNetworkInterfaces = nil
        previousNetworkTimestamp = nil
        previousSampleUptime = nil
    }

    /// Captures a complete point-in-time snapshot of battery, CPU, memory, and network telemetry.
    public func sample(now: Date = Date()) -> SystemTelemetrySnapshot {
        sampleResult(now: now).snapshot
    }

    /// Captures a snapshot along with delta-validity flags so callers can avoid plotting synthetic
    /// cold-start `0` points and schedule an immediate short follow-up sample.
    public func sampleResult(
        now: Date = Date(),
        maxBaselineGap: TimeInterval? = nil,
        resetBaseline: Bool = false
    ) -> SampleResult {
        let uptime = ProcessInfo.processInfo.systemUptime

        if resetBaseline {
            resetBaselines()
        } else if let maxBaselineGap,
                  let previousUptime = previousSampleUptime,
                  uptime < previousUptime || (uptime - previousUptime) > maxBaselineGap {
            resetBaselines()
        }
        previousSampleUptime = uptime

        let battery = Self.readBattery()
        let (cpu, hasValidCPUDelta) = sampleCPU()
        let memory = Self.readMemory()
        let (network, hasValidNetworkDelta) = sampleNetwork(at: uptime)

        let snapshot = SystemTelemetrySnapshot(
            timestamp: now,
            battery: battery,
            cpu: cpu,
            memory: memory,
            network: network
        )
        return SampleResult(
            snapshot: snapshot,
            hasValidCPUDelta: hasValidCPUDelta,
            hasValidNetworkDelta: hasValidNetworkDelta
        )
    }

    // MARK: - Stateful Delta Samplers

    private func sampleCPU() -> (CPUTelemetry, Bool) {
        guard let currentTicks = Self.readCPUTicks() else {
            return (.zero, false)
        }
        defer { previousCPUTicks = currentTicks }

        guard let previousTicks = previousCPUTicks else {
            return (.zero, false)
        }
        return (TelemetryCalculator.cpuTelemetry(previous: previousTicks, current: currentTicks), true)
    }

    private func sampleNetwork(at uptime: TimeInterval) -> (NetworkTelemetry, Bool) {
        let currentInterfaces = Self.readNetworkInterfaceCounters(at: uptime)
        defer {
            previousNetworkInterfaces = currentInterfaces
            previousNetworkTimestamp = uptime
        }

        guard let previousInterfaces = previousNetworkInterfaces,
              let previousTimestamp = previousNetworkTimestamp
        else {
            return (
                NetworkTelemetry(
                    downloadBytesPerSecond: 0.0,
                    uploadBytesPerSecond: 0.0,
                    activeInterfaceCount: currentInterfaces.count
                ),
                false
            )
        }

        let elapsed = uptime - previousTimestamp
        guard elapsed.isFinite, elapsed > 0 else {
            return (
                NetworkTelemetry(
                    downloadBytesPerSecond: 0.0,
                    uploadBytesPerSecond: 0.0,
                    activeInterfaceCount: currentInterfaces.count
                ),
                false
            )
        }

        let telemetry = TelemetryCalculator.networkTelemetry(
            previousInterfaces: previousInterfaces,
            currentInterfaces: currentInterfaces,
            elapsedSeconds: elapsed
        )
        return (telemetry, true)
    }

    // MARK: - Battery & Power (shared `PowerHardwareMonitor` IOKit sampling)

    /// Reads battery telemetry through the shared, off-actor-safe `PowerHardwareMonitor.sampleCurrentHardware()`
    /// so Charge Limit, USB-C Cables, Notch, and System Telemetry all agree on one `AppleSmartBattery` parser.
    public static func readBattery() -> BatteryTelemetry {
        batteryTelemetry(from: PowerHardwareMonitor.sampleCurrentHardware())
    }

    static func batteryTelemetry(from hardware: PowerHardwareSnapshot) -> BatteryTelemetry {
        guard hardware.hasBattery else {
            return .noBattery
        }

        let healthPercent: Double?
        if let maxCapacity = hardware.maxCapacityMah, let designCapacity = hardware.designCapacityMah {
            healthPercent = TelemetryCalculator.batteryHealthPercent(
                maxCapacity: maxCapacity,
                designCapacity: designCapacity
            )
        } else {
            healthPercent = nil
        }

        return BatteryTelemetry(
            hasBattery: true,
            chargePercent: hardware.percentage,
            isPluggedIn: hardware.isPluggedIn,
            isCharging: hardware.isCharging,
            wattage: hardware.batteryWatts,
            voltageMillivolts: hardware.voltageMillivolts,
            amperageMilliamps: hardware.amperageMilliamps,
            adapterWatts: hardware.adapterWatts,
            temperatureCelsius: hardware.temperatureCelsius,
            cycleCount: hardware.cycleCount,
            healthPercent: healthPercent,
            designCapacityMah: hardware.designCapacityMah,
            maxCapacityMah: hardware.maxCapacityMah,
            timeRemainingMinutes: hardware.timeRemainingMinutes
        )
    }

    // MARK: - CPU (Mach host_statistics64 HOST_CPU_LOAD_INFO)

    private static func readCPUTicks() -> CPUTicks? {
        var cpuLoadInfo = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<host_cpu_load_info_data_t>.stride / MemoryLayout<integer_t>.stride
        )
        let hostPort = mach_host_self()
        defer { _ = mach_port_deallocate(mach_task_self_, hostPort) }

        let status = withUnsafeMutablePointer(to: &cpuLoadInfo) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPointer in
                host_statistics64(hostPort, HOST_CPU_LOAD_INFO, intPointer, &count)
            }
        }

        guard status == KERN_SUCCESS else {
            return nil
        }

        return CPUTicks(
            user: UInt64(cpuLoadInfo.cpu_ticks.0),
            system: UInt64(cpuLoadInfo.cpu_ticks.1),
            idle: UInt64(cpuLoadInfo.cpu_ticks.2),
            nice: UInt64(cpuLoadInfo.cpu_ticks.3)
        )
    }

    // MARK: - Memory (Mach HOST_VM_INFO64 + sysctlbyname Pressure Level)

    public static func readMemory() -> MemoryTelemetry {
        let totalBytes = ProcessInfo.processInfo.physicalMemory

        var vmStats = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride
        )
        let hostPort = mach_host_self()
        defer { _ = mach_port_deallocate(mach_task_self_, hostPort) }

        let status = withUnsafeMutablePointer(to: &vmStats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPointer in
                host_statistics64(hostPort, HOST_VM_INFO64, intPointer, &count)
            }
        }

        var pageSize: vm_size_t = 0
        let pageSizeStatus = host_page_size(hostPort, &pageSize)
        let resolvedPageSize: UInt64 = (pageSizeStatus == KERN_SUCCESS && pageSize > 0)
            ? UInt64(pageSize)
            : UInt64(max(1, Int(getpagesize())))

        let pressure = readMemoryPressureLevel()

        guard status == KERN_SUCCESS else {
            return MemoryTelemetry(
                totalBytes: totalBytes,
                usedBytes: 0,
                appBytes: 0,
                wiredBytes: 0,
                activeBytes: 0,
                compressedBytes: 0,
                freeBytes: totalBytes,
                usagePercent: 0.0,
                pressureLevel: pressure
            )
        }

        return TelemetryCalculator.memoryTelemetry(
            totalBytes: totalBytes,
            pageSize: resolvedPageSize,
            internalPages: UInt64(vmStats.internal_page_count),
            purgeablePages: UInt64(vmStats.purgeable_count),
            wiredPages: UInt64(vmStats.wire_count),
            activePages: UInt64(vmStats.active_count),
            compressedPages: UInt64(vmStats.compressor_page_count),
            freePages: UInt64(vmStats.free_count),
            pressureLevel: pressure
        )
    }

    private static func readMemoryPressureLevel() -> MemoryPressureLevel {
        var level: Int32 = 1
        var size = MemoryLayout<Int32>.size
        let status = sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0)
        guard status == 0 else {
            return .normal
        }
        return MemoryPressureLevel(vmPressureLevel: level)
    }

    // MARK: - Network (BSD getifaddrs AF_LINK if_data)

    private static func readNetworkInterfaceCounters(at timestamp: TimeInterval) -> [String: NetworkByteCounters] {
        var ifaddrPointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPointer) == 0, let firstAddress = ifaddrPointer else {
            return [:]
        }
        defer { freeifaddrs(ifaddrPointer) }

        var counters: [String: NetworkByteCounters] = [:]
        var cursor: UnsafeMutablePointer<ifaddrs>? = firstAddress

        while let current = cursor {
            let interface = current.pointee
            cursor = interface.ifa_next

            guard let namePointer = interface.ifa_name,
                  let addrPointer = interface.ifa_addr,
                  addrPointer.pointee.sa_family == UInt8(AF_LINK),
                  let dataPointer = interface.ifa_data
            else {
                continue
            }

            let flags = interface.ifa_flags
            let isUp = (flags & UInt32(IFF_UP)) != 0
            let isRunning = (flags & UInt32(IFF_RUNNING)) != 0
            let isLoopback = (flags & UInt32(IFF_LOOPBACK)) != 0
            guard isUp, isRunning, !isLoopback else {
                continue
            }

            let name = String(cString: namePointer)
            guard TelemetryCalculator.isTrackedNetworkInterface(name) else {
                continue
            }

            let ifData = dataPointer.assumingMemoryBound(to: if_data.self).pointee
            counters[name] = NetworkByteCounters(
                receivedBytes: UInt64(ifData.ifi_ibytes),
                sentBytes: UInt64(ifData.ifi_obytes),
                timestamp: timestamp
            )
        }

        return counters
    }
}
