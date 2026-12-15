import XCTest
@testable import DieuthynoCore

final class SpeedtestTests: XCTestCase {
    // MARK: - Display unit: Mbps

    func testMbpsFullReadoutScalesAcrossKbpsMbpsGbps() {
        let unit = SpeedDisplayUnit.mbps
        XCTAssertEqual(unit.fullReadout(bitsPerSecond: 342_500_000), "342.5 Mbps")
        XCTAssertEqual(unit.fullReadout(bitsPerSecond: 8_000_000), "8.0 Mbps")
        XCTAssertEqual(unit.fullReadout(bitsPerSecond: 512_000), "512 Kbps")
        XCTAssertEqual(unit.fullReadout(bitsPerSecond: 1_234_000_000), "1.23 Gbps")
    }

    func testMbpsCompactReadout() {
        let unit = SpeedDisplayUnit.mbps
        XCTAssertEqual(unit.compactReadout(bitsPerSecond: 342_400_000), "342 Mbps")
        XCTAssertEqual(unit.compactReadout(bitsPerSecond: 285_600_000), "286 Mbps")
        XCTAssertEqual(unit.compactReadout(bitsPerSecond: 28_460_000), "28.5 Mbps")
        XCTAssertEqual(unit.compactReadout(bitsPerSecond: 512_000), "512 Kbps")
        XCTAssertEqual(unit.compactReadout(bitsPerSecond: 1_234_000_000), "1.2 Gbps")
    }

    func testRoundingPromotesToNextTier() {
        // 999.96 Kbps would otherwise print as "1000 Kbps".
        XCTAssertEqual(SpeedDisplayUnit.mbps.fullReadout(bitsPerSecond: 999_960), "1.0 Mbps")
        // 999.6 Mbps in compact form would otherwise print as "1000 Mbps".
        XCTAssertEqual(SpeedDisplayUnit.mbps.compactReadout(bitsPerSecond: 999_600_000), "1.0 Gbps")
    }

    func testZeroAndInvalidInputsReadAsZero() {
        XCTAssertEqual(SpeedDisplayUnit.mbps.fullReadout(bitsPerSecond: 0), "0.0 Mbps")
        XCTAssertEqual(SpeedDisplayUnit.mbps.fullReadout(bitsPerSecond: -5_000_000), "0.0 Mbps")
        XCTAssertEqual(SpeedDisplayUnit.mbps.fullReadout(bitsPerSecond: .nan), "0.0 Mbps")
        XCTAssertEqual(SpeedDisplayUnit.mbps.fullReadout(bitsPerSecond: .infinity), "0.0 Mbps")
        XCTAssertEqual(SpeedDisplayUnit.megaBytesPerSecond.fullReadout(bitsPerSecond: 0), "0.0 MB/s")
    }

    // MARK: - Display unit: MB/s

    func testMegaBytesPerSecondReadout() {
        let unit = SpeedDisplayUnit.megaBytesPerSecond
        // 342.4 Mbps = 42.8 MB/s.
        XCTAssertEqual(unit.fullReadout(bitsPerSecond: 342_400_000), "42.8 MB/s")
        XCTAssertEqual(unit.compactReadout(bitsPerSecond: 342_400_000), "42.8 MB/s")
        // 4 Mbps = 500 KB/s.
        XCTAssertEqual(unit.fullReadout(bitsPerSecond: 4_000_000), "500 KB/s")
        // 8 Gbps = 1 GB/s.
        XCTAssertEqual(unit.fullReadout(bitsPerSecond: 8_000_000_000), "1.00 GB/s")
        XCTAssertEqual(unit.compactReadout(bitsPerSecond: 8_000_000_000), "1.0 GB/s")
        // 1 Gbps = 125 MB/s; compact drops the decimal at 100 and above.
        XCTAssertEqual(unit.fullReadout(bitsPerSecond: 1_000_000_000), "125.0 MB/s")
        XCTAssertEqual(unit.compactReadout(bitsPerSecond: 1_000_000_000), "125 MB/s")
    }

    func testReadoutPartsSplitValueAndUnit() {
        let parts = SpeedDisplayUnit.mbps.fullParts(bitsPerSecond: 342_500_000)
        XCTAssertEqual(parts.value, "342.5")
        XCTAssertEqual(parts.unit, "Mbps")
        XCTAssertEqual(parts.text, "342.5 Mbps")

        let compact = SpeedDisplayUnit.megaBytesPerSecond.compactParts(bitsPerSecond: 342_400_000)
        XCTAssertEqual(compact, SpeedReadout(value: "42.8", unit: "MB/s"))
    }

    func testDisplayUnitNamesAndCodable() throws {
        XCTAssertEqual(SpeedDisplayUnit.mbps.displayName, "Mbps")
        XCTAssertEqual(SpeedDisplayUnit.megaBytesPerSecond.displayName, "MB/s")
        XCTAssertEqual(SpeedDisplayUnit.allCases.count, 2)

        let data = try JSONEncoder().encode(SpeedDisplayUnit.megaBytesPerSecond)
        let decoded = try JSONDecoder().decode(SpeedDisplayUnit.self, from: data)
        XCTAssertEqual(decoded, .megaBytesPerSecond)
    }

    // MARK: - Throughput calculator

    func testSlidingWindowTracksRecentSpeedWhileAverageCoversWholeTest() {
        var calculator = SpeedtestThroughputCalculator(windowSeconds: 1.0)
        calculator.record(bytesReceived: 0, at: 0)
        calculator.record(bytesReceived: 1_000_000, at: 1.0)
        XCTAssertEqual(calculator.currentBitsPerSecond, 8_000_000, accuracy: 1)

        // 2.5 MB in the last second: 20 Mbps now, 14 Mbps on average.
        calculator.record(bytesReceived: 3_500_000, at: 2.0)
        XCTAssertEqual(calculator.currentBitsPerSecond, 20_000_000, accuracy: 1)
        XCTAssertEqual(calculator.averageBitsPerSecond, 14_000_000, accuracy: 1)

        // 0.25 MB in the last second: speed drops to 2 Mbps.
        calculator.record(bytesReceived: 3_750_000, at: 3.0)
        XCTAssertEqual(calculator.currentBitsPerSecond, 2_000_000, accuracy: 1)
        XCTAssertEqual(calculator.averageBitsPerSecond, 10_000_000, accuracy: 1)
    }

    func testPeakIsHighestWindowSpeedAndNeverBelowAverage() {
        var calculator = SpeedtestThroughputCalculator(windowSeconds: 1.0)
        calculator.record(bytesReceived: 0, at: 0)
        calculator.record(bytesReceived: 1_000_000, at: 1.0)
        calculator.record(bytesReceived: 3_500_000, at: 2.0)
        calculator.record(bytesReceived: 3_750_000, at: 3.0)

        XCTAssertEqual(calculator.peakBitsPerSecond, 20_000_000, accuracy: 1)
        XCTAssertGreaterThanOrEqual(calculator.peakBitsPerSecond, calculator.averageBitsPerSecond)
    }

    func testPeakIgnoresStartupBurstBeforeWarmup() {
        var calculator = SpeedtestThroughputCalculator(windowSeconds: 1.0)
        calculator.record(bytesReceived: 0, at: 0)
        // A huge first 250 ms burst is inside the warm-up period and must not set the peak,
        // so the reported peak is just the (lower-bound) average.
        calculator.record(bytesReceived: 10_000_000, at: 0.25)
        XCTAssertEqual(calculator.currentBitsPerSecond, 320_000_000, accuracy: 1)
        XCTAssertEqual(calculator.peakBitsPerSecond, calculator.averageBitsPerSecond, accuracy: 1)

        // After warm-up the window only covers the slower second: 2.5 MB = 20 Mbps, below the 80 Mbps average.
        calculator.record(bytesReceived: 12_500_000, at: 1.25)
        XCTAssertEqual(calculator.currentBitsPerSecond, 20_000_000, accuracy: 1)
        XCTAssertEqual(calculator.averageBitsPerSecond, 80_000_000, accuracy: 1)
        XCTAssertEqual(calculator.peakBitsPerSecond, 80_000_000, accuracy: 1)
    }

    func testZeroDeltaSamplesProduceZeroSpeedWithoutDividingByZero() {
        var calculator = SpeedtestThroughputCalculator()
        XCTAssertEqual(calculator.currentBitsPerSecond, 0)
        XCTAssertEqual(calculator.averageBitsPerSecond, 0)
        XCTAssertEqual(calculator.peakBitsPerSecond, 0)

        calculator.record(bytesReceived: 100, at: 5.0)
        XCTAssertEqual(calculator.currentBitsPerSecond, 0)
        XCTAssertEqual(calculator.averageBitsPerSecond, 0)

        calculator.record(bytesReceived: 5_000, at: 5.0)
        XCTAssertEqual(calculator.currentBitsPerSecond, 0)
        XCTAssertEqual(calculator.averageBitsPerSecond, 0)
        XCTAssertTrue(calculator.currentBitsPerSecond.isFinite)
        XCTAssertTrue(calculator.averageBitsPerSecond.isFinite)
    }

    func testNearlyIdenticalTimestampsDoNotSpikeSpeed() {
        var calculator = SpeedtestThroughputCalculator(windowSeconds: 1.0)
        calculator.record(bytesReceived: 0, at: 0)
        calculator.record(bytesReceived: 1_000_000, at: 1.0)
        XCTAssertEqual(calculator.currentBitsPerSecond, 8_000_000, accuracy: 1)

        // A sample 0.1 ms later is measured over the whole window, not over its own 0.1 ms gap,
        // so 100 extra bytes do not turn into a multi-Gbps spike.
        calculator.record(bytesReceived: 1_000_100, at: 1.0001)
        XCTAssertTrue(calculator.currentBitsPerSecond.isFinite)
        XCTAssertEqual(calculator.currentBitsPerSecond, 8_000_000, accuracy: 20_000)
    }

    func testIntervalBelowMinimumKeepsInitialZeroAndAverageRequiresMinimumElapsed() {
        var calculator = SpeedtestThroughputCalculator()
        calculator.record(bytesReceived: 0, at: 0)
        calculator.record(bytesReceived: 1_000, at: 0.0001)

        XCTAssertEqual(calculator.currentBitsPerSecond, 0)
        XCTAssertEqual(calculator.averageBitsPerSecond, 0)
    }

    func testBackwardsTimestampsAndByteCountsAreClamped() {
        var calculator = SpeedtestThroughputCalculator()
        calculator.record(bytesReceived: 0, at: 1.0)
        calculator.record(bytesReceived: 2_000_000, at: 2.0)

        // Clock goes backwards and the byte count shrinks: both are clamped to the previous sample.
        calculator.record(bytesReceived: 500_000, at: 1.5)
        XCTAssertEqual(calculator.totalBytesReceived, 2_000_000)
        XCTAssertEqual(calculator.elapsedSeconds, 1.0, accuracy: 0.000_001)
        XCTAssertGreaterThanOrEqual(calculator.currentBitsPerSecond, 0)
        XCTAssertEqual(calculator.averageBitsPerSecond, 16_000_000, accuracy: 1)

        // Negative byte counts and non-finite timestamps are ignored or floored.
        calculator.record(bytesReceived: -10, at: 3.0)
        XCTAssertEqual(calculator.totalBytesReceived, 2_000_000)
        let countBefore = calculator.sampleCount
        calculator.record(bytesReceived: 3_000_000, at: .nan)
        XCTAssertEqual(calculator.sampleCount, countBefore)
    }

    func testStalledTransferReportsZeroNotStaleSpeed() {
        var calculator = SpeedtestThroughputCalculator(windowSeconds: 1.0)
        calculator.record(bytesReceived: 0, at: 0)
        calculator.record(bytesReceived: 1_000_000, at: 1.0)
        XCTAssertGreaterThan(calculator.currentBitsPerSecond, 0)

        // Periodic stall ticks decay live speed smoothly before reaching zero past the window.
        calculator.record(bytesReceived: 1_000_000, at: 1.5)
        XCTAssertLessThan(calculator.currentBitsPerSecond, 8_000_000)

        // Ten seconds pass with no new bytes.
        calculator.record(bytesReceived: 1_000_000, at: 11.0)
        XCTAssertEqual(calculator.currentBitsPerSecond, 0, accuracy: 0.000_001)
    }

    func testMeasuredBytesMatchesAverageWindowExcludingBaseline() {
        var calculator = SpeedtestThroughputCalculator(windowSeconds: 1.0)
        // Baseline chunk of 64 KB arrives at t=0, followed by 2 MB over 2 seconds.
        calculator.record(bytesReceived: 64_000, at: 0)
        XCTAssertEqual(calculator.totalBytesReceived, 64_000)
        XCTAssertEqual(calculator.measuredBytes, 0)

        calculator.record(bytesReceived: 2_064_000, at: 2.0)
        XCTAssertEqual(calculator.totalBytesReceived, 2_064_000)
        XCTAssertEqual(calculator.measuredBytes, 2_000_000)
        XCTAssertEqual(
            Double(calculator.measuredBytes) * 8 / calculator.elapsedSeconds,
            calculator.averageBitsPerSecond,
            accuracy: 0.01
        )
    }

    func testProgressIsClampedToUnitRange() {
        var calculator = SpeedtestThroughputCalculator()
        XCTAssertEqual(calculator.progress(targetBytes: 10_000_000), 0)

        calculator.record(bytesReceived: 0, at: 0)
        calculator.record(bytesReceived: 2_500_000, at: 1.0)
        XCTAssertEqual(calculator.progress(targetBytes: 10_000_000), 0.25, accuracy: 0.000_001)
        XCTAssertEqual(calculator.progress(targetBytes: 0), 0)
        XCTAssertEqual(calculator.progress(targetBytes: -1), 0)

        calculator.record(bytesReceived: 15_000_000, at: 2.0)
        XCTAssertEqual(calculator.progress(targetBytes: 10_000_000), 1.0)
    }

    func testResetClearsAllState() {
        var calculator = SpeedtestThroughputCalculator()
        calculator.record(bytesReceived: 0, at: 0)
        calculator.record(bytesReceived: 5_000_000, at: 1.0)
        XCTAssertGreaterThan(calculator.averageBitsPerSecond, 0)

        calculator.reset()
        XCTAssertEqual(calculator.currentBitsPerSecond, 0)
        XCTAssertEqual(calculator.averageBitsPerSecond, 0)
        XCTAssertEqual(calculator.peakBitsPerSecond, 0)
        XCTAssertEqual(calculator.elapsedSeconds, 0)
        XCTAssertEqual(calculator.totalBytesReceived, 0)
        XCTAssertEqual(calculator.sampleCount, 0)
        XCTAssertEqual(calculator.progress(targetBytes: 1_000), 0)

        // A fresh baseline is established after reset.
        calculator.record(bytesReceived: 1_000_000, at: 100)
        calculator.record(bytesReceived: 2_000_000, at: 101)
        XCTAssertEqual(calculator.averageBitsPerSecond, 8_000_000, accuracy: 1)
    }

    func testRetainedSamplesStayBounded() {
        var calculator = SpeedtestThroughputCalculator(windowSeconds: 1.0)
        // 5,000 samples one millisecond apart, all inside a handful of windows.
        for index in 0..<5_000 {
            calculator.record(bytesReceived: Int64(index) * 1_000, at: Double(index) * 0.001)
        }
        XCTAssertLessThanOrEqual(calculator.sampleCount, 512)
        XCTAssertEqual(calculator.currentBitsPerSecond, 8_000_000, accuracy: 100_000)
    }

    // MARK: - Configuration

    func testDefaultConfiguration() {
        let config = SpeedtestConfiguration()
        XCTAssertTrue(config.isEnabled)
        XCTAssertEqual(config.unit, .mbps)
        XCTAssertEqual(config.downloadSizeMB, 25)
        XCTAssertTrue(config.measureLatency)
        XCTAssertTrue(config.showSpeedInMenuBarWhenPinned)
        XCTAssertEqual(config.customEndpointURL, "")
        XCTAssertNil(config.runShortcut)
        XCTAssertEqual(SpeedtestConfiguration.presetDownloadSizesMB, [10, 25, 50, 100])
    }

    func testConfigurationClampsPayloadSize() throws {
        var config = SpeedtestConfiguration(downloadSizeMB: 1)
        XCTAssertEqual(config.downloadSizeMB, SpeedtestConfiguration.minDownloadSizeMB)

        config.downloadSizeMB = 500
        XCTAssertEqual(config.downloadSizeMB, SpeedtestConfiguration.maxDownloadSizeMB)

        config.downloadSizeMB = 50
        XCTAssertEqual(config.downloadSizeMB, 50)

        let rawJSON = #"{"isEnabled":true,"downloadSizeMB":9000}"#
        let decoded = try JSONDecoder().decode(SpeedtestConfiguration.self, from: Data(rawJSON.utf8))
        XCTAssertEqual(decoded.downloadSizeMB, 100)
        XCTAssertEqual(SpeedtestConfiguration.clampDownloadSizeMB(-3), 5)
    }

    func testConfigurationCodableRoundTrip() throws {
        let shortcut = GlobalHotkey(keyCode: 1, modifiers: [.command, .option])
        let original = SpeedtestConfiguration(
            isEnabled: false,
            unit: .megaBytesPerSecond,
            downloadSizeMB: 50,
            measureLatency: false,
            showSpeedInMenuBarWhenPinned: false,
            customEndpointURL: "https://example.com/file?size={bytes}",
            runShortcut: shortcut
        )

        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(SpeedtestConfiguration.self, from: data)
        XCTAssertEqual(decoded, original)
        XCTAssertEqual(decoded.runShortcut, shortcut)
    }

    func testConfigurationDecodesMissingAndUnknownFieldsWithDefaults() throws {
        let empty = try JSONDecoder().decode(SpeedtestConfiguration.self, from: Data("{}".utf8))
        XCTAssertEqual(empty, SpeedtestConfiguration())

        let unknownUnit = #"{"unit":"furlongsPerFortnight","downloadSizeMB":10}"#
        let decoded = try JSONDecoder().decode(SpeedtestConfiguration.self, from: Data(unknownUnit.utf8))
        XCTAssertEqual(decoded.unit, .mbps)
        XCTAssertEqual(decoded.downloadSizeMB, 10)
    }

    func testDefaultEndpointURLsUseConfiguredPayloadSize() {
        let config = SpeedtestConfiguration(downloadSizeMB: 25)
        XCTAssertEqual(config.downloadBytes, 25_000_000)
        XCTAssertEqual(
            config.downloadURL()?.absoluteString,
            "https://speed.cloudflare.com/__down?bytes=25000000"
        )
        XCTAssertEqual(
            config.latencyURL()?.absoluteString,
            "https://speed.cloudflare.com/__down?bytes=0"
        )
        XCTAssertFalse(config.usesCustomEndpoint)
        XCTAssertFalse(config.latencyProbeUsesHead)
        XCTAssertTrue(config.hasValidEndpoint)
    }

    func testCustomEndpointSubstitutesBytesPlaceholder() {
        let config = SpeedtestConfiguration(
            downloadSizeMB: 10,
            customEndpointURL: "  https://example.com/test?size={bytes}  "
        )
        XCTAssertTrue(config.usesCustomEndpoint)
        XCTAssertEqual(config.downloadURL()?.absoluteString, "https://example.com/test?size=10000000")
        XCTAssertEqual(config.latencyURL()?.absoluteString, "https://example.com/test?size=10000000")
        XCTAssertTrue(config.latencyProbeUsesHead)
    }

    func testInvalidCustomEndpointsAreRejected() {
        for raw in ["not a url", "ftp://example.com/file", "https://", "example.com/file", "file:///etc/hosts"] {
            let config = SpeedtestConfiguration(customEndpointURL: raw)
            XCTAssertNil(config.downloadURL(), "\(raw) should be rejected")
            XCTAssertFalse(config.hasValidEndpoint, "\(raw) should be invalid")
        }

        let whitespaceOnly = SpeedtestConfiguration(customEndpointURL: "   ")
        XCTAssertFalse(whitespaceOnly.usesCustomEndpoint)
        XCTAssertTrue(whitespaceOnly.hasValidEndpoint)
    }

    // MARK: - History

    private func makeResult(
        offset: TimeInterval,
        mbps: Double = 100,
        id: UUID = UUID()
    ) -> SpeedtestResult {
        SpeedtestResult(
            id: id,
            timestamp: Date(timeIntervalSince1970: 1_700_000_000 + offset),
            downloadBitsPerSecond: mbps * 1_000_000,
            peakBitsPerSecond: mbps * 1_200_000,
            latencyMilliseconds: 12.5,
            bytesTransferred: 25_000_000,
            durationSeconds: 2.0
        )
    }

    func testHistoryIsNewestFirst() {
        var history = SpeedtestHistory()
        XCTAssertTrue(history.isEmpty)
        XCTAssertNil(history.latest)

        let first = makeResult(offset: 0, mbps: 100)
        let second = makeResult(offset: 60, mbps: 200)
        let third = makeResult(offset: 120, mbps: 300)
        history.add(first)
        history.add(second)
        history.add(third)

        XCTAssertEqual(history.count, 3)
        XCTAssertEqual(history.latest, third)
        XCTAssertEqual(history.results.map(\.id), [third.id, second.id, first.id])
        XCTAssertEqual(history.recent(2).map(\.id), [third.id, second.id])
        XCTAssertEqual(history.recent(0), [])
        XCTAssertEqual(history.recent(99).count, 3)
    }

    func testHistoryIsCappedAndDropsOldest() {
        var history = SpeedtestHistory()
        let results = (0..<15).map { makeResult(offset: Double($0) * 60, mbps: Double($0 + 1)) }
        results.forEach { history.add($0) }

        XCTAssertEqual(SpeedtestHistory.maxEntries, 10)
        XCTAssertEqual(history.count, 10)
        XCTAssertEqual(history.latest, results[14])
        XCTAssertEqual(history.results.last, results[5])
        XCTAssertFalse(history.results.contains(results[4]))
    }

    func testHistoryReplacesEntryWithSameID() {
        var history = SpeedtestHistory()
        let id = UUID()
        history.add(makeResult(offset: 0, mbps: 100, id: id))
        history.add(makeResult(offset: 10, mbps: 150))
        history.add(makeResult(offset: 20, mbps: 200, id: id))

        XCTAssertEqual(history.count, 2)
        XCTAssertEqual(history.latest?.id, id)
        XCTAssertEqual(history.latest?.downloadBitsPerSecond, 200_000_000)
    }

    func testHistoryClear() {
        var history = SpeedtestHistory(results: [makeResult(offset: 0), makeResult(offset: 60)])
        XCTAssertEqual(history.count, 2)
        history.clear()
        XCTAssertTrue(history.isEmpty)
        XCTAssertNil(history.latest)
    }

    func testHistoryInitializerCapsResults() {
        let results = (0..<25).map { makeResult(offset: Double($0)) }
        XCTAssertEqual(SpeedtestHistory(results: results).count, 10)
    }

    func testHistoryCodableRoundTripAndNormalisation() throws {
        var history = SpeedtestHistory()
        history.add(makeResult(offset: 0, mbps: 100))
        history.add(makeResult(offset: 60, mbps: 200))

        let encoder = JSONEncoder()
        let data = try encoder.encode(history)
        let decoded = try JSONDecoder().decode(SpeedtestHistory.self, from: data)
        XCTAssertEqual(decoded, history)

        // Data written out of order (or with too many entries) is reordered and capped on load.
        struct RawPayload: Codable {
            let results: [SpeedtestResult]
        }
        // 5 is coprime with 14, so this is a permutation of offsets 0...13.
        let scrambled = (0..<14).map { makeResult(offset: Double(($0 * 5) % 14)) }
        let scrambledData = try encoder.encode(RawPayload(results: scrambled))
        let normalised = try JSONDecoder().decode(SpeedtestHistory.self, from: scrambledData)
        XCTAssertEqual(normalised.count, 10)
        let timestamps = normalised.results.map(\.timestamp)
        XCTAssertEqual(timestamps, timestamps.sorted(by: >))
        XCTAssertEqual(normalised.latest?.timestamp, Date(timeIntervalSince1970: 1_700_000_013))
    }

    func testResultCodableRoundTripPreservesOptionalLatency() throws {
        let withLatency = makeResult(offset: 0)
        let withoutLatency = SpeedtestResult(
            downloadBitsPerSecond: 1_000_000,
            peakBitsPerSecond: 2_000_000,
            latencyMilliseconds: nil,
            bytesTransferred: 10_000_000,
            durationSeconds: 5
        )

        for result in [withLatency, withoutLatency] {
            let data = try JSONEncoder().encode(result)
            let decoded = try JSONDecoder().decode(SpeedtestResult.self, from: data)
            XCTAssertEqual(decoded, result)
        }
        XCTAssertNil(withoutLatency.latencyMilliseconds)
    }

    // MARK: - Phase

    func testPhaseRunningState() {
        let result = makeResult(offset: 0)
        XCTAssertFalse(SpeedtestPhase.idle.isRunning)
        XCTAssertTrue(SpeedtestPhase.measuringLatency.isRunning)
        XCTAssertTrue(SpeedtestPhase.downloading(progress: 0.5, currentBitsPerSecond: 1_000_000).isRunning)
        XCTAssertFalse(SpeedtestPhase.completed(result).isRunning)
        XCTAssertFalse(SpeedtestPhase.failed("offline").isRunning)

        XCTAssertEqual(SpeedtestPhase.completed(result).completedResult, result)
        XCTAssertNil(SpeedtestPhase.idle.completedResult)
        XCTAssertEqual(SpeedtestPhase.failed("offline").failureMessage, "offline")
        XCTAssertNil(SpeedtestPhase.measuringLatency.failureMessage)
        XCTAssertEqual(
            SpeedtestPhase.downloading(progress: 0.5, currentBitsPerSecond: 10),
            SpeedtestPhase.downloading(progress: 0.5, currentBitsPerSecond: 10)
        )
    }
}
