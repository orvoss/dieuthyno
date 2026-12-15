import Foundation

public enum ForceClickTriggerTiming: String, CaseIterable, Codable, Sendable, Identifiable {
    case onForceClick
    case onRelease

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .onForceClick:
            return "On Force Click"
        case .onRelease:
            return "On Release"
        }
    }

    public var description: String {
        switch self {
        case .onForceClick:
            return "Sends middle click immediately when Stage 2 Force Click engages."
        case .onRelease:
            return "Waits until you lift your finger after Stage 2 to send middle click."
        }
    }
}

public struct ForceClickConfiguration: Equatable, Codable, Sendable {
    public static let minDragTolerancePoints: Double = 0.0
    public static let maxDragTolerancePoints: Double = 40.0
    public static let defaultDragTolerancePoints: Double = 8.0

    public var isEnabled: Bool
    public var triggerTiming: ForceClickTriggerTiming
    public var cancelLeftClick: Bool
    public var preserveModifierKeys: Bool
    public var extraHapticFeedback: Bool
    public var dragTolerancePoints: Double
    public var disableDuringScreenCapture: Bool
    public var excludedBundleIdentifiers: [String]
    public var toggleShortcut: GlobalHotkey?

    public init(
        isEnabled: Bool = true,
        triggerTiming: ForceClickTriggerTiming = .onForceClick,
        cancelLeftClick: Bool = true,
        preserveModifierKeys: Bool = true,
        extraHapticFeedback: Bool = false,
        dragTolerancePoints: Double = ForceClickConfiguration.defaultDragTolerancePoints,
        disableDuringScreenCapture: Bool = true,
        excludedBundleIdentifiers: [String] = [],
        toggleShortcut: GlobalHotkey? = nil
    ) {
        self.isEnabled = isEnabled
        self.triggerTiming = triggerTiming
        self.cancelLeftClick = cancelLeftClick
        self.preserveModifierKeys = preserveModifierKeys
        self.extraHapticFeedback = extraHapticFeedback
        self.dragTolerancePoints = Self.clampDragTolerance(dragTolerancePoints)
        self.disableDuringScreenCapture = disableDuringScreenCapture
        self.excludedBundleIdentifiers = Self.normalizeBundleIdentifiers(excludedBundleIdentifiers)
        self.toggleShortcut = toggleShortcut
    }

    private enum CodingKeys: String, CodingKey {
        case isEnabled
        case triggerTiming
        case cancelLeftClick
        case preserveModifierKeys
        case extraHapticFeedback
        case dragTolerancePoints
        case disableDuringScreenCapture
        case excludedBundleIdentifiers
        case toggleShortcut
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        let triggerTiming = try container.decodeIfPresent(ForceClickTriggerTiming.self, forKey: .triggerTiming) ?? .onForceClick
        let cancelLeftClick = try container.decodeIfPresent(Bool.self, forKey: .cancelLeftClick) ?? true
        let preserveModifierKeys = try container.decodeIfPresent(Bool.self, forKey: .preserveModifierKeys) ?? true
        let extraHapticFeedback = try container.decodeIfPresent(Bool.self, forKey: .extraHapticFeedback) ?? false
        let dragTolerancePoints = try container.decodeIfPresent(Double.self, forKey: .dragTolerancePoints)
            ?? ForceClickConfiguration.defaultDragTolerancePoints
        let disableDuringScreenCapture = try container.decodeIfPresent(Bool.self, forKey: .disableDuringScreenCapture) ?? true
        let excludedBundleIdentifiers = try container.decodeIfPresent([String].self, forKey: .excludedBundleIdentifiers) ?? []
        let toggleShortcut = try container.decodeIfPresent(GlobalHotkey.self, forKey: .toggleShortcut)

        self.init(
            isEnabled: isEnabled,
            triggerTiming: triggerTiming,
            cancelLeftClick: cancelLeftClick,
            preserveModifierKeys: preserveModifierKeys,
            extraHapticFeedback: extraHapticFeedback,
            dragTolerancePoints: dragTolerancePoints,
            disableDuringScreenCapture: disableDuringScreenCapture,
            excludedBundleIdentifiers: excludedBundleIdentifiers,
            toggleShortcut: toggleShortcut
        )
    }

    public func isBundleExcluded(_ bundleIdentifier: String?) -> Bool {
        guard let bundleIdentifier else { return false }
        let normalized = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return false }
        return excludedBundleIdentifiers.contains { $0.lowercased() == normalized }
    }

    public mutating func addExcludedBundle(_ bundleIdentifier: String) {
        let trimmed = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if !isBundleExcluded(trimmed) {
            excludedBundleIdentifiers.append(trimmed)
            excludedBundleIdentifiers.sort { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        }
    }

    public mutating func removeExcludedBundle(_ bundleIdentifier: String) {
        let target = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        excludedBundleIdentifiers.removeAll { $0.lowercased() == target }
    }

    public mutating func setDragTolerance(_ points: Double) {
        dragTolerancePoints = Self.clampDragTolerance(points)
    }

    private static func clampDragTolerance(_ value: Double) -> Double {
        min(max(value, minDragTolerancePoints), maxDragTolerancePoints)
    }

    private static func normalizeBundleIdentifiers(_ list: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for raw in list {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            if seen.insert(key).inserted {
                result.append(trimmed)
            }
        }
        return result.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }
}
