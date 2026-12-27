import XCTest
@testable import DieuthynoCore

final class SystemTelemetryTests: XCTestCase {
    // MARK: - TelemetryRingBuffer

    func testRingBufferFIFOOrderingAndEviction() {
        var buffer = TelemetryRingBuffer<Int>(capacity: 3)
        XCTAssertTrue(buffer.isEmpty)
        XCTAssertFalse(buffer.isFull)
        XCTAssertEqual(buffer.count, 0)
        XCTAssertNil(buffer.oldest)
        XCTAssertNil(buffer.latest)
        XCTAssertEqual(buffer.elements, [])

        buffer.append(10)
        buffer.append(20)
        XCTAssertEqual(buffer.count, 2)
        XCTAssertFalse(buffer.isFull)
        XCTAssertEqual(buffer.oldest, 10)
        XCTAssertEqual(buffer.latest, 20)
        XCTAssertEqual(buffer.elements, [10, 20])
        XCTAssertEqual(buffer[0], 10)
        XCTAssertEqual(buffer[1], 20)

        buffer.append(30)
        XCTAssertTrue(buffer.isFull)
        XCTAssertEqual(buffer.elements, [10, 20, 30])

        // Overflow evicts oldest (10), preserving FIFO order.
        buffer.append(40)
        XCTAssertEqual(buffer.count, 3)
        XCTAssertEqual(buffer.oldest, 20)
        XCTAssertEqual(buffer.latest, 40)
        XCTAssertEqual(buffer.elements, [20, 30, 40])
        XCTAssertEqual(buffer[0], 20)
        XCTAssertEqual(buffer[2], 40)

        buffer.append(50)
        buffer.append(60)
        XCTAssertEqual(buffer.elements, [40, 50, 60])

        buffer.removeAll()
        XCTAssertTrue(buffer.isEmpty)
        XCTAssertEqual(buffer.count, 0)
        XCTAssertEqual(buffer.elements, [])
    }

    func testRingBufferCapacityClampingResizingAndEquatableAcrossWrapPhases() {
        var minimumBuffer = TelemetryRingBuffer<String>(capacity: 0)
        XCTAssertEqual(minimumBuffer.capacity, 1)
        minimumBuffer.append("a")
        minimumBuffer.append("b")
        XCTAssertEqual(minimumBuffer.elements, ["b"])

        var wrapped = TelemetryRingBuffer<Int>(capacity: 3)
        for value in 1...5 {
            wrapped.append(value)
        }
        var unwrapped = TelemetryRingBuffer<Int>(capacity: 3)
        for value in 3...5 {
            unwrapped.append(value)
        }
        // Same capacity and logical FIFO contents must compare equal regardless of internal head offset.
        XCTAssertEqual(wrapped, unwrapped)

        let shrunk = wrapped.resized(capacity: 2)
        XCTAssertEqual(shrunk.capacity, 2)
        XCTAssertEqual(shrunk.elements, [4, 5])

        let grown = wrapped.resized(capacity: 5)
        XCTAssertEqual(grown.capacity, 5)
        XCTAssertEqual(grown.elements, [3, 4, 5])
    }

    // MARK: - CPU Delta Calculations

    func testCPUDeltaComputesUserSystemIdleAndIncludesNiceInUser() {
        let prev = CPUTicks(user: 1_000, system: 500, idle: 8_500, nice: 100)
        let curr = CPUTicks(user: 1_200, system: 650, idle: 9_100, nice: 150)
        // Deltas: user = 200 + 50 nice = 250, system = 150, idle = 600, total = 1000.

        let cpu = TelemetryCalculator.cpuTelemetry(previous: prev, current: curr)
        XCTAssertEqual(cpu.userPercent, 25.0, accuracy: 0.001)
        XCTAssertEqual(cpu.systemPercent, 15.0, accuracy: 0.001)
        XCTAssertEqual(cpu.idlePercent, 60.0, accuracy: 0.001)
        XCTAssertEqual(cpu.totalPercent, 40.0, accuracy: 0.001)
    }

    func testCPUDeltaHandlesZeroDeltaAndCounterRegression() {
        let ticks = CPUTicks(user: 500, system: 300, idle: 2_000, nice: 10)
        let same = TelemetryCalculator.cpuTelemetry(previous: ticks, current: ticks)
        XCTAssertEqual(same.userPercent, 0.0, accuracy: 0.001)
        XCTAssertEqual(same.systemPercent, 0.0, accuracy: 0.001)
        XCTAssertEqual(same.idlePercent, 100.0, accuracy: 0.001)
        XCTAssertEqual(same.totalPercent, 0.0, accuracy: 0.001)

        // All buckets regressing should return zero rather than trapping on unsigned underflow.
        let earlier = CPUTicks(user: 100, system: 100, idle: 1_000, nice: 0)
        let regressed = TelemetryCalculator.cpuTelemetry(previous: ticks, current: earlier)
        XCTAssertEqual(regressed.totalPercent, 0.0, accuracy: 0.001)
        XCTAssertEqual(regressed.idlePercent, 100.0, accuracy: 0.001)

        // Partial regression on one bucket only zeroes that bucket.
        let partial = CPUTicks(user: 700, system: 200, idle: 2_200, nice: 10)
        let partialCPU = TelemetryCalculator.cpuTelemetry(previous: ticks, current: partial)
        XCTAssertEqual(partialCPU.userPercent, 50.0, accuracy: 0.001)
        XCTAssertEqual(partialCPU.systemPercent, 0.0, accuracy: 0.001)
        XCTAssertEqual(partialCPU.idlePercent, 50.0, accuracy: 0.001)
        XCTAssertEqual(partialCPU.totalPercent, 50.0, accuracy: 0.001)
    }

    // MARK: - Memory Telemetry & Pressure Level

    func testMemoryPressureLevelMapping() {
        XCTAssertEqual(MemoryPressureLevel(vmPressureLevel: 0), .normal)
        XCTAssertEqual(MemoryPressureLevel(vmPressureLevel: 1), .normal)
        XCTAssertEqual(MemoryPressureLevel(vmPressureLevel: 2), .warning)
        XCTAssertEqual(MemoryPressureLevel(vmPressureLevel: 3), .critical)
        XCTAssertEqual(MemoryPressureLevel(vmPressureLevel: 4), .critical)
    }

    func testMemoryTelemetryCalculationAndClamping() {
        let gib: UInt64 = 1_073_741_824
        let pageSize: UInt64 = 16_384 // 16 KB Apple Silicon page
        let pagesPerGiB = gib / pageSize

        let memory = TelemetryCalculator.memoryTelemetry(
            totalBytes: 16 * gib,
            pageSize: pageSize,
            internalPages: 7 * pagesPerGiB,
            purgeablePages: 1 * pagesPerGiB, // App = 6 GiB
            wiredPages: 2 * pagesPerGiB,     // Wired = 2 GiB
            activePages: 5 * pagesPerGiB,
            compressedPages: 2 * pagesPerGiB, // Compressed = 2 GiB
            freePages: 4 * pagesPerGiB,
            pressureLevel: .warning
        )

        XCTAssertEqual(memory.appBytes, 6 * gib)
        XCTAssertEqual(memory.wiredBytes, 2 * gib)
        XCTAssertEqual(memory.compressedBytes, 2 * gib)
        XCTAssertEqual(memory.usedBytes, 10 * gib)
        XCTAssertEqual(memory.usedGigabytes, 10.0, accuracy: 0.001)
        XCTAssertEqual(memory.totalGigabytes, 16.0, accuracy: 0.001)
        XCTAssertEqual(memory.usagePercent, 62.5, accuracy: 0.001)
        XCTAssertEqual(memory.pressureLevel, .warning)

        // Purgeable > internal must not underflow; totalBytes == 0 must not divide by zero.
        let edge = TelemetryCalculator.memoryTelemetry(
            totalBytes: 0,
            pageSize: pageSize,
            internalPages: 10,
            purgeablePages: 50,
            wiredPages: 0,
            activePages: 0,
            compressedPages: 0,
            freePages: 0,
            pressureLevel: .normal
        )
        XCTAssertEqual(edge.appBytes, 0)
        XCTAssertEqual(edge.usagePercent, 0.0, accuracy: 0.001)
    }

    // MARK: - Network Throughput & Wraparound

    func testNetworkInterfaceFiltering() {
        XCTAssertTrue(TelemetryCalculator.isTrackedNetworkInterface("en0"))
        XCTAssertTrue(TelemetryCalculator.isTrackedNetworkInterface("en7"))
        XCTAssertTrue(TelemetryCalculator.isTrackedNetworkInterface("pdp_ip0"))

        XCTAssertFalse(TelemetryCalculator.isTrackedNetworkInterface(""))
        XCTAssertFalse(TelemetryCalculator.isTrackedNetworkInterface("lo0"))
        XCTAssertFalse(TelemetryCalculator.isTrackedNetworkInterface("awdl0"))
        XCTAssertFalse(TelemetryCalculator.isTrackedNetworkInterface("llw0"))
        XCTAssertFalse(TelemetryCalculator.isTrackedNetworkInterface("anpi0"))
        XCTAssertFalse(TelemetryCalculator.isTrackedNetworkInterface("ap1"))
        XCTAssertFalse(TelemetryCalculator.isTrackedNetworkInterface("gif0"))
        XCTAssertFalse(TelemetryCalculator.isTrackedNetworkInterface("stf0"))
        // VPN/tunnel interfaces traverse physical interfaces and are excluded to avoid double-counting.
        XCTAssertFalse(TelemetryCalculator.isTrackedNetworkInterface("utun3"))
        XCTAssertFalse(TelemetryCalculator.isTrackedNetworkInterface("ppp0"))
        XCTAssertFalse(TelemetryCalculator.isTrackedNetworkInterface("ipsec0"))
    }

    func testNetworkThroughputNormalWraparoundAndResetProtection() {
        let prev = NetworkByteCounters(receivedBytes: 10_000, sentBytes: 5_000, timestamp: 100.0)
        let curr = NetworkByteCounters(receivedBytes: 25_000, sentBytes: 8_000, timestamp: 103.0)

        let normal = TelemetryCalculator.networkTelemetry(previous: prev, current: curr)
        XCTAssertEqual(normal.downloadBytesPerSecond, 5_000.0, accuracy: 0.001)
        XCTAssertEqual(normal.uploadBytesPerSecond, 1_000.0, accuracy: 0.001)

        // Zero or negative elapsed time yields zero throughput cleanly.
        let zeroElapsed = TelemetryCalculator.networkTelemetry(previous: prev, current: curr, elapsedSeconds: 0.0)
        XCTAssertEqual(zeroElapsed.downloadBytesPerSecond, 0.0, accuracy: 0.001)
        XCTAssertEqual(zeroElapsed.uploadBytesPerSecond, 0.0, accuracy: 0.001)

        // Genuine 32-bit wraparound near UInt32.max.
        let nearMax = UInt64(UInt32.max) - 999
        let wrappedDelta = TelemetryCalculator.networkByteDelta(previous: nearMax, current: 500)
        XCTAssertEqual(wrappedDelta, 1_500)

        let wrapPrev = NetworkByteCounters(receivedBytes: nearMax, sentBytes: UInt64(UInt32.max) - 199, timestamp: 10.0)
        let wrapCurr = NetworkByteCounters(receivedBytes: 500, sentBytes: 300, timestamp: 13.0)
        let wrappedNet = TelemetryCalculator.networkTelemetry(previous: wrapPrev, current: wrapCurr)
        XCTAssertEqual(wrappedNet.downloadBytesPerSecond, 500.0, accuracy: 0.001)
        XCTAssertEqual(wrappedNet.uploadBytesPerSecond, 500.0 / 3.0, accuracy: 0.001)

        // Interface reset (e.g. 50 MB -> 1 KB) must NOT produce a ~4.2 GB wrapped spike.
        let resetDelta = TelemetryCalculator.networkByteDelta(previous: 50_000_000, current: 1_000)
        XCTAssertEqual(resetDelta, 0)

        // 64-bit regression must clamp to 0.
        let regressed64 = TelemetryCalculator.networkByteDelta(previous: UInt64(UInt32.max) + 50_000, current: 10_000)
        XCTAssertEqual(regressed64, 0)
    }

    func testPerInterfaceNetworkDeltaIgnoresNewlyAddedOrRemovedInterfaces() {
        let prev: [String: NetworkByteCounters] = [
            "en0": NetworkByteCounters(receivedBytes: 1_000, sentBytes: 500, timestamp: 10.0),
            "en1": NetworkByteCounters(receivedBytes: 50_000, sentBytes: 20_000, timestamp: 10.0)
        ]
        // en1 disappeared, utun2 newly appeared with pre-existing cumulative bytes, en0 advanced by +6000 rx / +3000 tx.
        let curr: [String: NetworkByteCounters] = [
            "en0": NetworkByteCounters(receivedBytes: 7_000, sentBytes: 3_500, timestamp: 13.0),
            "utun2": NetworkByteCounters(receivedBytes: 900_000, sentBytes: 400_000, timestamp: 13.0)
        ]

        let net = TelemetryCalculator.networkTelemetry(
            previousInterfaces: prev,
            currentInterfaces: curr,
            elapsedSeconds: 3.0
        )
        XCTAssertEqual(net.downloadBytesPerSecond, 2_000.0, accuracy: 0.001)
        XCTAssertEqual(net.uploadBytesPerSecond, 1_000.0, accuracy: 0.001)
        XCTAssertEqual(net.activeInterfaceCount, 2)
    }

    // MARK: - Battery Math & Formatting

    func testBatteryAmperageWattageHealthAndTemperature() {
        // Signed 64-bit two's complement decoding for IOKit InstantAmperage.
        let rawNegative = UInt64(bitPattern: Int64(-1_025))
        XCTAssertEqual(TelemetryCalculator.signedMilliamps(fromRawUnsigned: rawNegative), -1_025)
        XCTAssertEqual(TelemetryCalculator.signedMilliamps(fromRawUnsigned: 2_272), 2_272)

        // Wattage: mV * mA / 1_000_000
        let chargingWatts = TelemetryCalculator.batteryWattage(voltageMillivolts: 12_500, amperageMilliamps: 2_272)
        XCTAssertEqual(chargingWatts, 28.4, accuracy: 0.001)

        let dischargingWatts = TelemetryCalculator.batteryWattage(voltageMillivolts: 12_000, amperageMilliamps: -1_025)
        XCTAssertEqual(dischargingWatts, -12.3, accuracy: 0.001)

        let idleWatts = TelemetryCalculator.batteryWattage(voltageMillivolts: 12_400, amperageMilliamps: 0)
        XCTAssertEqual(idleWatts, 0.0, accuracy: 0.0001)

        XCTAssertEqual(TelemetryCalculator.batteryWattage(voltageMillivolts: 0, amperageMilliamps: -1_000), 0.0, accuracy: 0.0001)

        // Health clamping
        let health = TelemetryCalculator.batteryHealthPercent(maxCapacity: 5_100, designCapacity: 5_500)
        XCTAssertNotNil(health)
        XCTAssertEqual(health ?? 0, 92.727, accuracy: 0.01)

        // Brand-new battery exceeding design capacity clamps to 100%.
        let overHealth = TelemetryCalculator.batteryHealthPercent(maxCapacity: 5_700, designCapacity: 5_500)
        XCTAssertEqual(overHealth ?? 0, 100.0, accuracy: 0.001)
        XCTAssertNil(TelemetryCalculator.batteryHealthPercent(maxCapacity: 5_000, designCapacity: 0))

        // Temperature conversion & formatting
        let tempC = TelemetryCalculator.batteryTemperatureCelsius(rawCentiDegrees: 3_145)
        XCTAssertNotNil(tempC)
        XCTAssertEqual(tempC ?? 0, 31.45, accuracy: 0.001)
        XCTAssertNil(TelemetryCalculator.batteryTemperatureCelsius(rawCentiDegrees: 25_000))

        XCTAssertEqual(TelemetryCalculator.celsiusToFahrenheit(0.0), 32.0, accuracy: 0.001)
        XCTAssertEqual(TelemetryCalculator.celsiusToFahrenheit(100.0), 212.0, accuracy: 0.001)
        XCTAssertEqual(TelemetryCalculator.formatTemperature(celsius: 31.4, unit: .celsius), "31.4°C")
        XCTAssertEqual(TelemetryCalculator.formatTemperature(celsius: 31.4, unit: .fahrenheit), "88.5°F")
    }

    func testWattageTimeBytesAndRateFormatting() {
        // Full wattage formatting
        XCTAssertEqual(TelemetryCalculator.formatWattage(28.4), "+28.4W")
        XCTAssertEqual(TelemetryCalculator.formatWattage(-12.3), "-12.3W")
        XCTAssertEqual(TelemetryCalculator.formatWattage(0.0), "0.0W")
        XCTAssertEqual(TelemetryCalculator.formatWattage(-0.01), "0.0W")
        XCTAssertEqual(TelemetryCalculator.formatWattage(.nan), "0.0W")

        // Compact wattage formatting
        XCTAssertEqual(TelemetryCalculator.formatWattage(-11.4, compact: true), "-11.4W")
        XCTAssertEqual(TelemetryCalculator.formatWattage(42.2, compact: true), "+42W")
        XCTAssertEqual(TelemetryCalculator.formatWattage(0.0, compact: true), "0W")

        // Time remaining formatting
        XCTAssertNil(TelemetryCalculator.formatTimeRemaining(minutes: nil))
        XCTAssertNil(TelemetryCalculator.formatTimeRemaining(minutes: -1))
        XCTAssertNil(TelemetryCalculator.formatTimeRemaining(minutes: 65_535))
        XCTAssertEqual(TelemetryCalculator.formatTimeRemaining(minutes: 0), "0m")
        XCTAssertEqual(TelemetryCalculator.formatTimeRemaining(minutes: 45), "45m")
        XCTAssertEqual(TelemetryCalculator.formatTimeRemaining(minutes: 60), "1h 0m")
        XCTAssertEqual(TelemetryCalculator.formatTimeRemaining(minutes: 135), "2h 15m")

        // Bytes formatting
        XCTAssertEqual(TelemetryCalculator.formatBytes(512), "512 B")
        XCTAssertEqual(TelemetryCalculator.formatBytes(4_096), "4 KB")
        XCTAssertEqual(TelemetryCalculator.formatBytes(256 * 1_048_576), "256 MB")
        XCTAssertEqual(TelemetryCalculator.formatBytes(12 * 1_073_741_824), "12.0 GB")

        // Rate formatting
        XCTAssertEqual(TelemetryCalculator.formatRate(bytesPerSecond: 500), "500 B/s")
        XCTAssertEqual(TelemetryCalculator.formatRate(bytesPerSecond: 340_000), "340 KB/s")
        XCTAssertEqual(TelemetryCalculator.formatRate(bytesPerSecond: 1_200_000), "1.2 MB/s")
        XCTAssertEqual(TelemetryCalculator.formatRate(bytesPerSecond: 1_500_000_000), "1.5 GB/s")

        XCTAssertEqual(TelemetryCalculator.formatRate(bytesPerSecond: 1_200_000, compact: true), "1.2M")
        XCTAssertEqual(TelemetryCalculator.formatRate(bytesPerSecond: 450_000, compact: true), "450K")
        XCTAssertEqual(TelemetryCalculator.formatRate(bytesPerSecond: 0, compact: true), "0B")
    }

    // MARK: - Menu Bar Label Formatting

    func testMenuBarTitleForAllMetrics() {
        let laptopSnapshot = SystemTelemetrySnapshot(
            timestamp: Date(timeIntervalSince1970: 1_000),
            battery: BatteryTelemetry(
                hasBattery: true,
                chargePercent: 76,
                isPluggedIn: false,
                isCharging: false,
                wattage: -11.4,
                temperatureCelsius: 32.0,
                cycleCount: 120,
                healthPercent: 95.0,
                timeRemainingMinutes: 210
            ),
            cpu: CPUTelemetry(userPercent: 18.0, systemPercent: 6.0, idlePercent: 76.0, totalPercent: 24.0),
            memory: MemoryTelemetry(
                totalBytes: 16 * 1_073_741_824,
                usedBytes: 11 * 1_073_741_824,
                appBytes: 7 * 1_073_741_824,
                wiredBytes: 2 * 1_073_741_824,
                activeBytes: 6 * 1_073_741_824,
                compressedBytes: 2 * 1_073_741_824,
                freeBytes: 5 * 1_073_741_824,
                usagePercent: 68.75,
                pressureLevel: .normal
            ),
            network: NetworkTelemetry(
                downloadBytesPerSecond: 1_200_000,
                uploadBytesPerSecond: 200_000,
                activeInterfaceCount: 1
            )
        )

        XCTAssertEqual(
            TelemetryCalculator.menuBarTitle(for: laptopSnapshot, metric: .powerWatts),
            "-11.4W"
        )
        XCTAssertEqual(
            TelemetryCalculator.menuBarTitle(for: laptopSnapshot, metric: .cpuPercent),
            "24%"
        )
        XCTAssertEqual(
            TelemetryCalculator.menuBarTitle(for: laptopSnapshot, metric: .memoryPercent),
            "69%"
        )
        XCTAssertEqual(
            TelemetryCalculator.menuBarTitle(for: laptopSnapshot, metric: .networkSpeed),
            "↓1.2M"
        )
        XCTAssertEqual(
            TelemetryCalculator.menuBarTitle(for: laptopSnapshot, metric: .powerAndCPU),
            "-11.4W · 24%"
        )
        XCTAssertNil(
            TelemetryCalculator.menuBarTitle(for: laptopSnapshot, metric: .iconOnly)
        )
        XCTAssertNil(
            TelemetryCalculator.menuBarTitle(for: nil, metric: .cpuPercent)
        )

        // Upload-dominant network switches arrow to ↑, high charging wattage uses compact integer "+42W".
        let chargingUploadSnapshot = SystemTelemetrySnapshot(
            timestamp: Date(timeIntervalSince1970: 1_003),
            battery: BatteryTelemetry(hasBattery: true, chargePercent: 45, isPluggedIn: true, isCharging: true, wattage: 42.1),
            cpu: CPUTelemetry(userPercent: 10.0, systemPercent: 5.0, idlePercent: 85.0, totalPercent: 15.0),
            memory: .zero,
            network: NetworkTelemetry(downloadBytesPerSecond: 10_000, uploadBytesPerSecond: 450_000, activeInterfaceCount: 1)
        )
        XCTAssertEqual(
            TelemetryCalculator.menuBarTitle(for: chargingUploadSnapshot, metric: .powerWatts),
            "+42W"
        )
        XCTAssertEqual(
            TelemetryCalculator.menuBarTitle(for: chargingUploadSnapshot, metric: .networkSpeed),
            "↑450K"
        )

        // Desktop Mac without a battery degrades cleanly.
        let desktopSnapshot = SystemTelemetrySnapshot(
            timestamp: Date(timeIntervalSince1970: 1_006),
            battery: .noBattery,
            cpu: CPUTelemetry(userPercent: 20.0, systemPercent: 4.0, idlePercent: 76.0, totalPercent: 24.0),
            memory: .zero,
            network: .zero
        )
        XCTAssertNil(TelemetryCalculator.menuBarTitle(for: desktopSnapshot, metric: .powerWatts))
        XCTAssertEqual(TelemetryCalculator.menuBarTitle(for: desktopSnapshot, metric: .powerAndCPU), "24%")
        XCTAssertEqual(TelemetryCalculator.menuBarTitle(for: desktopSnapshot, metric: .networkSpeed), "↓0B")
    }

    // MARK: - Configuration Clamping & Codable

    func testConfigurationDefaultsClampingAndCodableRoundTrip() throws {
        let defaults = SystemTelemetryConfiguration()
        XCTAssertTrue(defaults.isEnabled)
        XCTAssertEqual(defaults.refreshIntervalSeconds, 3.0, accuracy: 0.001)
        XCTAssertEqual(defaults.menuBarMetric, .powerWatts)
        XCTAssertEqual(defaults.temperatureUnit, .celsius)
        XCTAssertTrue(defaults.showSparklines)
        XCTAssertEqual(defaults.historyCapacity, 40)

        var config = SystemTelemetryConfiguration(
            isEnabled: false,
            refreshIntervalSeconds: 60.0,
            menuBarMetric: .powerAndCPU,
            temperatureUnit: .fahrenheit,
            showSparklines: false,
            historyCapacity: 500
        )
        XCTAssertEqual(config.refreshIntervalSeconds, SystemTelemetryConfiguration.maxRefreshIntervalSeconds, accuracy: 0.001)
        XCTAssertEqual(config.historyCapacity, SystemTelemetryConfiguration.maxHistoryCapacity)

        config.refreshIntervalSeconds = 0.25
        XCTAssertEqual(config.refreshIntervalSeconds, SystemTelemetryConfiguration.minRefreshIntervalSeconds, accuracy: 0.001)

        config.refreshIntervalSeconds = .nan
        XCTAssertEqual(config.refreshIntervalSeconds, SystemTelemetryConfiguration.defaultRefreshIntervalSeconds, accuracy: 0.001)

        config.refreshIntervalSeconds = .infinity
        XCTAssertEqual(config.refreshIntervalSeconds, SystemTelemetryConfiguration.defaultRefreshIntervalSeconds, accuracy: 0.001)

        config.historyCapacity = 2
        XCTAssertEqual(config.historyCapacity, SystemTelemetryConfiguration.minHistoryCapacity)

        config.refreshIntervalSeconds = 5.0
        config.historyCapacity = 60

        let encoded = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(SystemTelemetryConfiguration.self, from: encoded)
        XCTAssertEqual(decoded, config)

        // Empty JSON decodes defaults.
        let emptyDecoded = try JSONDecoder().decode(SystemTelemetryConfiguration.self, from: Data("{}".utf8))
        XCTAssertEqual(emptyDecoded, SystemTelemetryConfiguration())

        // Out-of-range JSON clamps cleanly.
        let clampedJSON = Data(#"{"refreshIntervalSeconds": 0.5, "historyCapacity": 999, "isEnabled": true}"#.utf8)
        let clampedDecoded = try JSONDecoder().decode(SystemTelemetryConfiguration.self, from: clampedJSON)
        XCTAssertEqual(clampedDecoded.refreshIntervalSeconds, SystemTelemetryConfiguration.minRefreshIntervalSeconds, accuracy: 0.001)
        XCTAssertEqual(clampedDecoded.historyCapacity, SystemTelemetryConfiguration.maxHistoryCapacity)
    }

    func testEnumMetadataIsPopulated() {
        XCTAssertEqual(
            MenuBarTelemetryMetric.allCases,
            [.powerWatts, .cpuPercent, .memoryPercent, .networkSpeed, .powerAndCPU, .iconOnly]
        )
        for metric in MenuBarTelemetryMetric.allCases {
            XCTAssertFalse(metric.id.isEmpty)
            XCTAssertFalse(metric.displayName.isEmpty)
            XCTAssertFalse(metric.shortLabel.isEmpty)
        }

        XCTAssertEqual(TelemetryTemperatureUnit.allCases, [.celsius, .fahrenheit])
        for unit in TelemetryTemperatureUnit.allCases {
            XCTAssertFalse(unit.id.isEmpty)
            XCTAssertFalse(unit.displayName.isEmpty)
            XCTAssertFalse(unit.symbol.isEmpty)
        }
    }

    func testRatePromotesInsteadOfPrintingOneThousand() {
        XCTAssertEqual(TelemetryCalculator.formatRate(bytesPerSecond: 999.6), "1 KB/s")
        XCTAssertEqual(TelemetryCalculator.formatRate(bytesPerSecond: 999_600), "1.0 MB/s")
        XCTAssertEqual(TelemetryCalculator.formatRate(bytesPerSecond: 999_600, compact: true), "1.0M")
        XCTAssertEqual(TelemetryCalculator.formatRate(bytesPerSecond: 999_960_000), "1.0 GB/s")
        XCTAssertEqual(TelemetryCalculator.formatRate(bytesPerSecond: 999_400), "999 KB/s")
    }
}
