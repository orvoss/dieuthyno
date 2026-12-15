import Foundation

/// Which external displays respond when macOS brightness or volume media keys are pressed.
public enum MediaKeyTargetMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case displayUnderCursor
    case allExternalDisplays

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .displayUnderCursor:
            return "Display Under Cursor"
        case .allExternalDisplays:
            return "All External Displays"
        }
    }
}

/// Persisted user configuration for External Monitor Brightness & Volume.
public struct DisplayControlConfiguration: Equatable, Codable, Sendable {
    public static let minStepPercent = 1
    public static let maxStepPercent = 25

    public var isEnabled: Bool
    public var interceptBrightnessKeys: Bool
    public var interceptVolumeKeys: Bool
    public var mediaKeyTargetMode: MediaKeyTargetMode
    public var brightnessStepPercent: Int {
        didSet {
            let clamped = Self.clampStep(brightnessStepPercent)
            if brightnessStepPercent != clamped {
                brightnessStepPercent = clamped
            }
        }
    }
    public var volumeStepPercent: Int {
        didSet {
            let clamped = Self.clampStep(volumeStepPercent)
            if volumeStepPercent != clamped {
                volumeStepPercent = clamped
            }
        }
    }
    public var showContrastSlider: Bool
    public var enableSoftwareDimmingFallback: Bool
    public var syncWithBuiltInDisplay: Bool
    public var showOSD: Bool
    public var showBrightnessInMenuBarWhenPinned: Bool
    public var savedProfiles: [String: SavedDisplayProfile]

    public init(
        isEnabled: Bool = true,
        interceptBrightnessKeys: Bool = true,
        interceptVolumeKeys: Bool = false,
        mediaKeyTargetMode: MediaKeyTargetMode = .displayUnderCursor,
        brightnessStepPercent: Int = 6,
        volumeStepPercent: Int = 6,
        showContrastSlider: Bool = false,
        enableSoftwareDimmingFallback: Bool = true,
        syncWithBuiltInDisplay: Bool = false,
        showOSD: Bool = true,
        showBrightnessInMenuBarWhenPinned: Bool = true,
        savedProfiles: [String: SavedDisplayProfile] = [:]
    ) {
        self.isEnabled = isEnabled
        self.interceptBrightnessKeys = interceptBrightnessKeys
        self.interceptVolumeKeys = interceptVolumeKeys
        self.mediaKeyTargetMode = mediaKeyTargetMode
        self.brightnessStepPercent = Self.clampStep(brightnessStepPercent)
        self.volumeStepPercent = Self.clampStep(volumeStepPercent)
        self.showContrastSlider = showContrastSlider
        self.enableSoftwareDimmingFallback = enableSoftwareDimmingFallback
        self.syncWithBuiltInDisplay = syncWithBuiltInDisplay
        self.showOSD = showOSD
        self.showBrightnessInMenuBarWhenPinned = showBrightnessInMenuBarWhenPinned
        self.savedProfiles = savedProfiles
    }

    public var interceptsAnyMediaKey: Bool {
        interceptBrightnessKeys || interceptVolumeKeys
    }

    public static func clampStep(_ value: Int) -> Int {
        min(max(value, minStepPercent), maxStepPercent)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        self.interceptBrightnessKeys = try container.decodeIfPresent(Bool.self, forKey: .interceptBrightnessKeys) ?? true
        self.interceptVolumeKeys = try container.decodeIfPresent(Bool.self, forKey: .interceptVolumeKeys) ?? false
        self.mediaKeyTargetMode = try container.decodeIfPresent(MediaKeyTargetMode.self, forKey: .mediaKeyTargetMode) ?? .displayUnderCursor
        let rawBStep = try container.decodeIfPresent(Int.self, forKey: .brightnessStepPercent) ?? 6
        self.brightnessStepPercent = Self.clampStep(rawBStep)
        let rawVStep = try container.decodeIfPresent(Int.self, forKey: .volumeStepPercent) ?? 6
        self.volumeStepPercent = Self.clampStep(rawVStep)
        self.showContrastSlider = try container.decodeIfPresent(Bool.self, forKey: .showContrastSlider) ?? false
        self.enableSoftwareDimmingFallback = try container.decodeIfPresent(Bool.self, forKey: .enableSoftwareDimmingFallback) ?? true
        self.syncWithBuiltInDisplay = try container.decodeIfPresent(Bool.self, forKey: .syncWithBuiltInDisplay) ?? false
        self.showOSD = try container.decodeIfPresent(Bool.self, forKey: .showOSD) ?? true
        self.showBrightnessInMenuBarWhenPinned = try container.decodeIfPresent(Bool.self, forKey: .showBrightnessInMenuBarWhenPinned) ?? true
        self.savedProfiles = try container.decodeIfPresent([String: SavedDisplayProfile].self, forKey: .savedProfiles) ?? [:]
    }
}
