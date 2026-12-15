import Foundation

/// Persistent user configuration for the Speedtest utility.
public struct SpeedtestConfiguration: Codable, Equatable, Sendable {
    public static let minDownloadSizeMB = 5
    public static let maxDownloadSizeMB = 100
    public static let defaultDownloadSizeMB = 25
    public static let presetDownloadSizesMB = [10, 25, 50, 100]

    /// Default speed endpoint. The `bytes` query item controls the payload size.
    public static let defaultEndpointBase = "https://speed.cloudflare.com/__down"

    /// Placeholder a custom endpoint may contain; it is replaced with the payload size in bytes.
    public static let bytesPlaceholder = "{bytes}"

    /// Whether the utility is enabled.
    public var isEnabled: Bool

    /// Unit used for every speed readout.
    public var unit: SpeedDisplayUnit

    /// Download payload size in megabytes (`5...100`), defaulting to `25`.
    public var downloadSizeMB: Int {
        didSet {
            downloadSizeMB = Self.clampDownloadSizeMB(downloadSizeMB)
        }
    }

    /// Whether to measure round-trip latency before the download starts.
    public var measureLatency: Bool

    /// Whether the pinned menu bar item shows the live or latest speed next to its icon.
    public var showSpeedInMenuBarWhenPinned: Bool

    /// Optional override for the test URL. Empty uses the default Cloudflare speed endpoint.
    /// May contain `{bytes}`, which is replaced with the payload size in bytes.
    public var customEndpointURL: String

    /// Optional global keyboard shortcut that starts (or cancels) a speed test.
    public var runShortcut: GlobalHotkey?

    public init(
        isEnabled: Bool = true,
        unit: SpeedDisplayUnit = .mbps,
        downloadSizeMB: Int = SpeedtestConfiguration.defaultDownloadSizeMB,
        measureLatency: Bool = true,
        showSpeedInMenuBarWhenPinned: Bool = true,
        customEndpointURL: String = "",
        runShortcut: GlobalHotkey? = nil
    ) {
        self.isEnabled = isEnabled
        self.unit = unit
        self.downloadSizeMB = Self.clampDownloadSizeMB(downloadSizeMB)
        self.measureLatency = measureLatency
        self.showSpeedInMenuBarWhenPinned = showSpeedInMenuBarWhenPinned
        self.customEndpointURL = customEndpointURL
        self.runShortcut = runShortcut
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        self.unit = (try? container.decodeIfPresent(SpeedDisplayUnit.self, forKey: .unit)) ?? .mbps
        let decodedSize = try container.decodeIfPresent(Int.self, forKey: .downloadSizeMB)
            ?? Self.defaultDownloadSizeMB
        self.downloadSizeMB = Self.clampDownloadSizeMB(decodedSize)
        self.measureLatency = try container.decodeIfPresent(Bool.self, forKey: .measureLatency) ?? true
        self.showSpeedInMenuBarWhenPinned = try container.decodeIfPresent(
            Bool.self,
            forKey: .showSpeedInMenuBarWhenPinned
        ) ?? true
        self.customEndpointURL = try container.decodeIfPresent(String.self, forKey: .customEndpointURL) ?? ""
        self.runShortcut = try container.decodeIfPresent(GlobalHotkey.self, forKey: .runShortcut)
    }

    public static func clampDownloadSizeMB(_ value: Int) -> Int {
        min(max(value, minDownloadSizeMB), maxDownloadSizeMB)
    }

    // MARK: - Endpoint resolution

    /// Payload size in bytes (decimal megabytes, matching how ISPs quote speeds).
    public var downloadBytes: Int64 {
        Int64(downloadSizeMB) * 1_000_000
    }

    public var trimmedCustomEndpoint: String {
        customEndpointURL.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var usesCustomEndpoint: Bool {
        !trimmedCustomEndpoint.isEmpty
    }

    /// `true` when no custom endpoint is set, or when the custom endpoint is a usable HTTP(S) URL.
    public var hasValidEndpoint: Bool {
        downloadURL() != nil
    }

    /// URL the download stream is requested from, or `nil` when a custom endpoint is not a valid HTTP(S) URL.
    public func downloadURL() -> URL? {
        if usesCustomEndpoint {
            let resolved = trimmedCustomEndpoint.replacingOccurrences(
                of: Self.bytesPlaceholder,
                with: String(downloadBytes)
            )
            return Self.validatedURL(resolved)
        }
        return URL(string: "\(Self.defaultEndpointBase)?bytes=\(downloadBytes)")
    }

    /// URL used for the quick latency probe. The default endpoint serves an empty body for `bytes=0`;
    /// custom endpoints are probed with a `HEAD` request against the download URL.
    public func latencyURL() -> URL? {
        if usesCustomEndpoint {
            return downloadURL()
        }
        return URL(string: "\(Self.defaultEndpointBase)?bytes=0")
    }

    /// Custom endpoints are probed with `HEAD`; the default endpoint with a zero-byte `GET`.
    public var latencyProbeUsesHead: Bool {
        usesCustomEndpoint
    }

    static func validatedURL(_ string: String) -> URL? {
        guard let url = URL(string: string),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              let host = url.host,
              !host.isEmpty
        else {
            return nil
        }
        return url
    }
}
