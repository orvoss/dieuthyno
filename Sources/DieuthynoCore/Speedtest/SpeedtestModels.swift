import Foundation

// MARK: - Display unit

/// A speed split into a numeric string and its unit, e.g. `"342.5"` + `"Mbps"`.
public struct SpeedReadout: Equatable, Sendable {
    public let value: String
    public let unit: String

    public init(value: String, unit: String) {
        self.value = value
        self.unit = unit
    }

    public var text: String {
        "\(value) \(unit)"
    }
}

/// How speeds are presented to the user.
public enum SpeedDisplayUnit: String, Codable, CaseIterable, Identifiable, Equatable, Sendable {
    /// Megabits per second (scales to Kbps / Gbps).
    case mbps
    /// Megabytes per second (scales to KB/s / GB/s).
    case megaBytesPerSecond

    public var id: String { rawValue }

    /// Short label for pickers and placeholders.
    public var displayName: String {
        switch self {
        case .mbps:
            return "Mbps"
        case .megaBytesPerSecond:
            return "MB/s"
        }
    }

    /// Full readout such as `"342.5 Mbps"`, `"1.23 Gbps"`, `"512 Kbps"`, or `"42.8 MB/s"`.
    public func fullReadout(bitsPerSecond: Double) -> String {
        fullParts(bitsPerSecond: bitsPerSecond).text
    }

    /// Compact readout for the menu bar such as `"342 Mbps"`, `"1.2 Gbps"`, or `"42.8 MB/s"`.
    public func compactReadout(bitsPerSecond: Double) -> String {
        compactParts(bitsPerSecond: bitsPerSecond).text
    }

    public func fullParts(bitsPerSecond: Double) -> SpeedReadout {
        readout(bitsPerSecond: bitsPerSecond, compact: false)
    }

    public func compactParts(bitsPerSecond: Double) -> SpeedReadout {
        readout(bitsPerSecond: bitsPerSecond, compact: true)
    }

    // MARK: Private

    private static let divisors: [Double] = [1_000, 1_000_000, 1_000_000_000]

    private var suffixes: [String] {
        switch self {
        case .mbps:
            return ["Kbps", "Mbps", "Gbps"]
        case .megaBytesPerSecond:
            return ["KB/s", "MB/s", "GB/s"]
        }
    }

    private func readout(bitsPerSecond: Double, compact: Bool) -> SpeedReadout {
        let bits = bitsPerSecond.isFinite ? max(0, bitsPerSecond) : 0
        let base: Double
        switch self {
        case .mbps:
            base = bits
        case .megaBytesPerSecond:
            base = bits / 8
        }

        let divisors = Self.divisors
        let suffixes = self.suffixes
        let lastIndex = divisors.count - 1

        var index: Int
        if base >= divisors[2] {
            index = 2
        } else if base >= divisors[1] {
            index = 1
        } else if base > 0 {
            index = 0
        } else {
            // Zero reads best in the unit's headline scale ("0.0 Mbps").
            index = 1
        }

        while true {
            let scaled = base / divisors[index]
            let text = String(format: "%.\(Self.decimals(tier: index, value: scaled, compact: compact))f", scaled)
            // Rounding can push e.g. 999.96 Kbps to "1000"; promote to the next tier instead.
            if index < lastIndex, let rounded = Double(text), rounded >= 1_000 {
                index += 1
                continue
            }
            return SpeedReadout(value: text, unit: suffixes[index])
        }
    }

    private static func decimals(tier: Int, value: Double, compact: Bool) -> Int {
        switch tier {
        case 0:
            return 0
        case 1:
            if compact {
                return value >= 100 ? 0 : 1
            }
            return 1
        default:
            return compact ? 1 : 2
        }
    }
}

// MARK: - Samples and throughput

/// A point-in-time cumulative byte count.
public struct SpeedtestSample: Equatable, Sendable {
    /// Monotonic timestamp in seconds (e.g. `ProcessInfo.systemUptime`).
    public let timestamp: Double
    /// Total bytes received so far.
    public let bytesReceived: Int64

    public init(timestamp: Double, bytesReceived: Int64) {
        self.timestamp = timestamp
        self.bytesReceived = bytesReceived
    }
}

/// Pure sliding-window throughput calculator.
///
/// Feed it cumulative byte counts with monotonic timestamps. The first sample is the baseline:
/// the average and the sliding-window speed measure only what arrives after it, which keeps
/// connection setup out of the result.
///
/// - Timestamps and byte counts that go backwards are clamped to the previous sample.
/// - A window shorter than `minimumIntervalSeconds` keeps the previous live speed instead of
///   producing a noisy spike.
public struct SpeedtestThroughputCalculator: Sendable {
    public static let defaultWindowSeconds = 1.0
    /// Shortest window span used to compute a live speed.
    public static let minimumIntervalSeconds = 0.05
    /// Shortest elapsed time used to compute an overall average.
    public static let minimumAverageIntervalSeconds = 0.001
    /// Elapsed time before the live speed is allowed to count towards the peak.
    public static let peakWarmupSeconds = 0.5

    private static let maximumRetainedSamples = 512

    public let windowSeconds: Double

    private var samples: [SpeedtestSample] = []
    private var baseline: SpeedtestSample?
    private var heldBitsPerSecond: Double = 0
    private var recordedPeakBitsPerSecond: Double = 0

    public init(windowSeconds: Double = SpeedtestThroughputCalculator.defaultWindowSeconds) {
        self.windowSeconds = max(windowSeconds, Self.minimumIntervalSeconds)
    }

    /// Records a cumulative byte count observed at `timestamp` (seconds).
    public mutating func record(bytesReceived: Int64, at timestamp: Double) {
        guard timestamp.isFinite else { return }

        var time = timestamp
        var bytes = max(0, bytesReceived)

        if let last = samples.last {
            time = max(time, last.timestamp)
            bytes = max(bytes, last.bytesReceived)
        } else {
            baseline = SpeedtestSample(timestamp: time, bytesReceived: bytes)
        }

        samples.append(SpeedtestSample(timestamp: time, bytesReceived: bytes))
        pruneSamples()
        updateLiveSpeed()
    }

    /// Speed over the most recent window, in bits per second.
    public var currentBitsPerSecond: Double {
        heldBitsPerSecond
    }

    /// Average speed since the baseline sample, in bits per second.
    public var averageBitsPerSecond: Double {
        guard let baseline, let latest = samples.last else { return 0 }
        let elapsed = latest.timestamp - baseline.timestamp
        guard elapsed >= Self.minimumAverageIntervalSeconds else { return 0 }
        let delta = latest.bytesReceived - baseline.bytesReceived
        return Double(delta) * 8 / elapsed
    }

    /// Highest sliding-window speed seen after the warm-up period, never lower than the average.
    public var peakBitsPerSecond: Double {
        max(recordedPeakBitsPerSecond, averageBitsPerSecond)
    }

    /// Seconds between the baseline and the latest sample.
    public var elapsedSeconds: Double {
        guard let baseline, let latest = samples.last else { return 0 }
        return max(0, latest.timestamp - baseline.timestamp)
    }

    /// Cumulative bytes in the latest sample (including bytes received before the baseline).
    public var totalBytesReceived: Int64 {
        samples.last?.bytesReceived ?? 0
    }

    /// Bytes received after the baseline sample, matching `averageBitsPerSecond` and `elapsedSeconds`.
    public var measuredBytes: Int64 {
        guard let baseline, let latest = samples.last else { return 0 }
        return max(0, latest.bytesReceived - baseline.bytesReceived)
    }

    public var sampleCount: Int {
        samples.count
    }

    /// Fraction of `targetBytes` received so far, clamped to `0...1`.
    public func progress(targetBytes: Int64) -> Double {
        guard targetBytes > 0 else { return 0 }
        let fraction = Double(totalBytesReceived) / Double(targetBytes)
        return min(max(fraction, 0), 1)
    }

    public mutating func reset() {
        samples.removeAll(keepingCapacity: true)
        baseline = nil
        heldBitsPerSecond = 0
        recordedPeakBitsPerSecond = 0
    }

    // MARK: Private

    private mutating func pruneSamples() {
        guard let latest = samples.last else { return }
        let cutoff = latest.timestamp - windowSeconds
        // Keep one sample at or before the cutoff so the window always spans its full duration.
        while samples.count > 2, samples[1].timestamp <= cutoff {
            samples.removeFirst()
        }
        if samples.count > Self.maximumRetainedSamples {
            samples.removeFirst(samples.count - Self.maximumRetainedSamples)
        }
    }

    private mutating func updateLiveSpeed() {
        guard samples.count >= 2, let first = samples.first, let last = samples.last else { return }
        let span = last.timestamp - first.timestamp
        guard span >= Self.minimumIntervalSeconds else { return }

        let delta = max(0, last.bytesReceived - first.bytesReceived)
        let bitsPerSecond = Double(delta) * 8 / span
        heldBitsPerSecond = bitsPerSecond

        if elapsedSeconds >= Self.peakWarmupSeconds {
            recordedPeakBitsPerSecond = max(recordedPeakBitsPerSecond, bitsPerSecond)
        }
    }
}

// MARK: - Result and history

/// The outcome of one completed speed test.
public struct SpeedtestResult: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let timestamp: Date
    public let downloadBitsPerSecond: Double
    public let peakBitsPerSecond: Double
    public let latencyMilliseconds: Double?
    public let bytesTransferred: Int64
    public let durationSeconds: Double

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        downloadBitsPerSecond: Double,
        peakBitsPerSecond: Double,
        latencyMilliseconds: Double? = nil,
        bytesTransferred: Int64,
        durationSeconds: Double
    ) {
        self.id = id
        self.timestamp = timestamp
        self.downloadBitsPerSecond = downloadBitsPerSecond
        self.peakBitsPerSecond = peakBitsPerSecond
        self.latencyMilliseconds = latencyMilliseconds
        self.bytesTransferred = bytesTransferred
        self.durationSeconds = durationSeconds
    }
}

/// Capped list of recent results, newest first.
public struct SpeedtestHistory: Codable, Equatable, Sendable {
    public static let maxEntries = 10

    public private(set) var results: [SpeedtestResult]

    public init(results: [SpeedtestResult] = []) {
        self.results = Array(results.prefix(Self.maxEntries))
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decoded = try container.decodeIfPresent([SpeedtestResult].self, forKey: .results) ?? []
        // Newest first, regardless of how the data was written. Stable for equal timestamps.
        let ordered = decoded.enumerated()
            .sorted { lhs, rhs in
                if lhs.element.timestamp != rhs.element.timestamp {
                    return lhs.element.timestamp > rhs.element.timestamp
                }
                return lhs.offset < rhs.offset
            }
            .map { $0.element }
        self.results = Array(ordered.prefix(Self.maxEntries))
    }

    public var latest: SpeedtestResult? {
        results.first
    }

    public var isEmpty: Bool {
        results.isEmpty
    }

    public var count: Int {
        results.count
    }

    /// The newest `limit` results.
    public func recent(_ limit: Int) -> [SpeedtestResult] {
        Array(results.prefix(max(0, limit)))
    }

    /// Inserts `result` as the newest entry (replacing any entry with the same id) and drops the oldest overflow.
    public mutating func add(_ result: SpeedtestResult) {
        results.removeAll { $0.id == result.id }
        results.insert(result, at: 0)
        if results.count > Self.maxEntries {
            results.removeLast(results.count - Self.maxEntries)
        }
    }

    public mutating func clear() {
        results.removeAll()
    }
}

// MARK: - Phase

/// What a speed test is doing right now.
public enum SpeedtestPhase: Equatable, Sendable {
    case idle
    case measuringLatency
    case downloading(progress: Double, currentBitsPerSecond: Double)
    case completed(SpeedtestResult)
    case failed(String)

    /// `true` while latency or download measurement is in flight.
    public var isRunning: Bool {
        switch self {
        case .measuringLatency, .downloading:
            return true
        case .idle, .completed, .failed:
            return false
        }
    }

    public var completedResult: SpeedtestResult? {
        if case .completed(let result) = self { return result }
        return nil
    }

    public var failureMessage: String? {
        if case .failed(let message) = self { return message }
        return nil
    }
}
