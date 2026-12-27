import Foundation

/// Full persisted configuration for the Mouse Fix utility.
public struct MouseFixConfiguration: Equatable, Codable, Sendable {
    public static let minScrollSpeed: Double = 0.25
    public static let maxScrollSpeed: Double = 4.0
    public static let defaultScrollSpeed: Double = 1.0

    public static let minSmoothnessDurationMs: Double = 40.0
    public static let maxSmoothnessDurationMs: Double = 400.0
    public static let defaultSmoothnessDurationMs: Double = 160.0

    public static let minScrollAcceleration: Double = 1.0
    public static let maxScrollAcceleration: Double = 3.0
    public static let defaultScrollAcceleration: Double = 1.35

    public static let minDragThresholdPoints: Double = 8.0
    public static let maxDragThresholdPoints: Double = 120.0
    public static let defaultDragThresholdPoints: Double = 28.0

    public static let minHoldDurationMs: Double = 150.0
    public static let maxHoldDurationMs: Double = 1000.0
    public static let defaultHoldDurationMs: Double = 320.0

    public static let minDoubleClickWindowMs: Double = 120.0
    public static let maxDoubleClickWindowMs: Double = 600.0
    public static let defaultDoubleClickWindowMs: Double = 280.0

    public static let minDragToScrollSpeed: Double = 0.3
    public static let maxDragToScrollSpeed: Double = 5.0
    public static let defaultDragToScrollSpeed: Double = 1.5

    public static let minPointerSensitivity: Double = 0.1
    public static let maxPointerSensitivity: Double = 3.0
    public static let defaultPointerSensitivity: Double = 1.0

    public var isEnabled: Bool

    // MARK: - Scrolling
    public var reverseScrollDirection: Bool
    public var reverseHorizontalScroll: Bool
    public var onlyAffectDiscreteMice: Bool
    public var smoothnessPreset: ScrollSmoothnessPreset
    public var scrollSpeedMultiplier: Double
    public var smoothnessDurationMs: Double
    public var scrollAcceleration: Double
    public var shiftScrollAction: ScrollModifierAction
    public var optionScrollAction: ScrollModifierAction
    public var commandScrollAction: ScrollModifierAction
    public var controlScrollAction: ScrollModifierAction

    // MARK: - Buttons & Click-and-Drag Gestures
    public var buttonRemappingEnabled: Bool
    public var buttonBindings: [MouseButtonBinding]
    public var dragToScrollButton: MouseButton?
    public var dragToScrollSpeed: Double
    public var dragToScrollInvert: Bool
    public var dragThresholdPoints: Double
    public var holdDurationMs: Double
    public var doubleClickWindowMs: Double

    // MARK: - Pointer Sensitivity & Acceleration
    public var pointerMode: PointerAccelerationMode
    public var pointerSensitivity: Double
    public var disablePointerAcceleration: Bool

    // MARK: - Exclusions & Global Hotkey
    public var excludedBundleIdentifiers: [String]
    public var toggleShortcut: GlobalHotkey?

    public init(
        isEnabled: Bool = true,
        reverseScrollDirection: Bool = true,
        reverseHorizontalScroll: Bool = false,
        onlyAffectDiscreteMice: Bool = true,
        smoothnessPreset: ScrollSmoothnessPreset = .high,
        scrollSpeedMultiplier: Double = MouseFixConfiguration.defaultScrollSpeed,
        smoothnessDurationMs: Double = MouseFixConfiguration.defaultSmoothnessDurationMs,
        scrollAcceleration: Double = MouseFixConfiguration.defaultScrollAcceleration,
        shiftScrollAction: ScrollModifierAction = .horizontalScroll,
        optionScrollAction: ScrollModifierAction = .fastScroll,
        commandScrollAction: ScrollModifierAction = .none,
        controlScrollAction: ScrollModifierAction = .none,
        buttonRemappingEnabled: Bool = true,
        buttonBindings: [MouseButtonBinding] = MouseFixConfiguration.defaultButtonBindings,
        dragToScrollButton: MouseButton? = nil,
        dragToScrollSpeed: Double = MouseFixConfiguration.defaultDragToScrollSpeed,
        dragToScrollInvert: Bool = false,
        dragThresholdPoints: Double = MouseFixConfiguration.defaultDragThresholdPoints,
        holdDurationMs: Double = MouseFixConfiguration.defaultHoldDurationMs,
        doubleClickWindowMs: Double = MouseFixConfiguration.defaultDoubleClickWindowMs,
        pointerMode: PointerAccelerationMode = .systemDefault,
        pointerSensitivity: Double = MouseFixConfiguration.defaultPointerSensitivity,
        disablePointerAcceleration: Bool = false,
        excludedBundleIdentifiers: [String] = [],
        toggleShortcut: GlobalHotkey? = nil
    ) {
        self.isEnabled = isEnabled
        self.reverseScrollDirection = reverseScrollDirection
        self.reverseHorizontalScroll = reverseHorizontalScroll
        self.onlyAffectDiscreteMice = onlyAffectDiscreteMice
        self.smoothnessPreset = smoothnessPreset
        self.scrollSpeedMultiplier = Self.clampScrollSpeed(scrollSpeedMultiplier)
        self.smoothnessDurationMs = Self.clampSmoothnessDurationMs(smoothnessDurationMs)
        self.scrollAcceleration = Self.clampScrollAcceleration(scrollAcceleration)
        self.shiftScrollAction = shiftScrollAction
        self.optionScrollAction = optionScrollAction
        self.commandScrollAction = commandScrollAction
        self.controlScrollAction = controlScrollAction
        self.buttonRemappingEnabled = buttonRemappingEnabled
        self.buttonBindings = buttonBindings
        self.dragToScrollButton = dragToScrollButton
        self.dragToScrollSpeed = Self.clampDragToScrollSpeed(dragToScrollSpeed)
        self.dragToScrollInvert = dragToScrollInvert
        self.dragThresholdPoints = Self.clampDragThresholdPoints(dragThresholdPoints)
        self.holdDurationMs = Self.clampHoldDurationMs(holdDurationMs)
        self.doubleClickWindowMs = Self.clampDoubleClickWindowMs(doubleClickWindowMs)
        self.pointerMode = pointerMode
        self.pointerSensitivity = Self.clampPointerSensitivity(pointerSensitivity)
        self.disablePointerAcceleration = disablePointerAcceleration
        self.excludedBundleIdentifiers = Self.normalizeBundleIdentifiers(excludedBundleIdentifiers)
        self.toggleShortcut = toggleShortcut
    }

    /// Out-of-the-box Mac Mouse Fix-inspired defaults:
    /// - Middle button single click stays native (open/close tabs).
    /// - Middle button drag up/down/left/right triggers Mission Control, App Exposé, and Spaces.
    /// - Middle button double-click triggers Smart Zoom; hold triggers Show Desktop.
    /// - Side buttons 4 & 5 navigate Back / Forward instantly.
    public static let defaultButtonBindings: [MouseButtonBinding] = [
        MouseButtonBinding(
            id: UUID(uuidString: "A1000001-0000-4000-8000-000000000001")!,
            button: .middle,
            trigger: .dragUp,
            action: .missionControl
        ),
        MouseButtonBinding(
            id: UUID(uuidString: "A1000001-0000-4000-8000-000000000002")!,
            button: .middle,
            trigger: .dragDown,
            action: .appExpose
        ),
        MouseButtonBinding(
            id: UUID(uuidString: "A1000001-0000-4000-8000-000000000003")!,
            button: .middle,
            trigger: .dragLeft,
            action: .spaceRight
        ),
        MouseButtonBinding(
            id: UUID(uuidString: "A1000001-0000-4000-8000-000000000004")!,
            button: .middle,
            trigger: .dragRight,
            action: .spaceLeft
        ),
        MouseButtonBinding(
            id: UUID(uuidString: "A1000001-0000-4000-8000-000000000005")!,
            button: .middle,
            trigger: .doubleClick,
            action: .smartZoom
        ),
        MouseButtonBinding(
            id: UUID(uuidString: "A1000001-0000-4000-8000-000000000006")!,
            button: .middle,
            trigger: .hold,
            action: .showDesktop
        ),
        MouseButtonBinding(
            id: UUID(uuidString: "A1000001-0000-4000-8000-000000000007")!,
            button: .button4,
            trigger: .click,
            action: .navigateBack
        ),
        MouseButtonBinding(
            id: UUID(uuidString: "A1000001-0000-4000-8000-000000000008")!,
            button: .button5,
            trigger: .click,
            action: .navigateForward
        )
    ]

    private enum CodingKeys: String, CodingKey {
        case isEnabled
        case reverseScrollDirection
        case reverseHorizontalScroll
        case onlyAffectDiscreteMice
        case smoothnessPreset
        case scrollSpeedMultiplier
        case smoothnessDurationMs
        case scrollAcceleration
        case shiftScrollAction
        case optionScrollAction
        case commandScrollAction
        case controlScrollAction
        case buttonRemappingEnabled
        case buttonBindings
        case dragToScrollButton
        case dragToScrollSpeed
        case dragToScrollInvert
        case dragThresholdPoints
        case holdDurationMs
        case doubleClickWindowMs
        case pointerMode
        case pointerSensitivity
        case disablePointerAcceleration
        case excludedBundleIdentifiers
        case toggleShortcut
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            isEnabled: try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true,
            reverseScrollDirection: try c.decodeIfPresent(Bool.self, forKey: .reverseScrollDirection) ?? true,
            reverseHorizontalScroll: try c.decodeIfPresent(Bool.self, forKey: .reverseHorizontalScroll) ?? false,
            onlyAffectDiscreteMice: try c.decodeIfPresent(Bool.self, forKey: .onlyAffectDiscreteMice) ?? true,
            smoothnessPreset: try c.decodeIfPresent(ScrollSmoothnessPreset.self, forKey: .smoothnessPreset) ?? .high,
            scrollSpeedMultiplier: try c.decodeIfPresent(Double.self, forKey: .scrollSpeedMultiplier) ?? Self.defaultScrollSpeed,
            smoothnessDurationMs: try c.decodeIfPresent(Double.self, forKey: .smoothnessDurationMs) ?? Self.defaultSmoothnessDurationMs,
            scrollAcceleration: try c.decodeIfPresent(Double.self, forKey: .scrollAcceleration) ?? Self.defaultScrollAcceleration,
            shiftScrollAction: try c.decodeIfPresent(ScrollModifierAction.self, forKey: .shiftScrollAction) ?? .horizontalScroll,
            optionScrollAction: try c.decodeIfPresent(ScrollModifierAction.self, forKey: .optionScrollAction) ?? .fastScroll,
            commandScrollAction: try c.decodeIfPresent(ScrollModifierAction.self, forKey: .commandScrollAction) ?? .none,
            controlScrollAction: try c.decodeIfPresent(ScrollModifierAction.self, forKey: .controlScrollAction) ?? .none,
            buttonRemappingEnabled: try c.decodeIfPresent(Bool.self, forKey: .buttonRemappingEnabled) ?? true,
            buttonBindings: try c.decodeIfPresent([MouseButtonBinding].self, forKey: .buttonBindings) ?? Self.defaultButtonBindings,
            dragToScrollButton: try c.decodeIfPresent(MouseButton.self, forKey: .dragToScrollButton),
            dragToScrollSpeed: try c.decodeIfPresent(Double.self, forKey: .dragToScrollSpeed) ?? Self.defaultDragToScrollSpeed,
            dragToScrollInvert: try c.decodeIfPresent(Bool.self, forKey: .dragToScrollInvert) ?? false,
            dragThresholdPoints: try c.decodeIfPresent(Double.self, forKey: .dragThresholdPoints) ?? Self.defaultDragThresholdPoints,
            holdDurationMs: try c.decodeIfPresent(Double.self, forKey: .holdDurationMs) ?? Self.defaultHoldDurationMs,
            doubleClickWindowMs: try c.decodeIfPresent(Double.self, forKey: .doubleClickWindowMs) ?? Self.defaultDoubleClickWindowMs,
            pointerMode: try c.decodeIfPresent(PointerAccelerationMode.self, forKey: .pointerMode) ?? .systemDefault,
            pointerSensitivity: try c.decodeIfPresent(Double.self, forKey: .pointerSensitivity) ?? Self.defaultPointerSensitivity,
            disablePointerAcceleration: try c.decodeIfPresent(Bool.self, forKey: .disablePointerAcceleration) ?? false,
            excludedBundleIdentifiers: try c.decodeIfPresent([String].self, forKey: .excludedBundleIdentifiers) ?? [],
            toggleShortcut: try c.decodeIfPresent(GlobalHotkey.self, forKey: .toggleShortcut)
        )
    }

    // MARK: - Derived Capabilities (for zero-idle-overhead tap gating)

    /// True when the scroll-wheel `CGEventTap` needs to be enabled.
    public var needsScrollTap: Bool {
        guard isEnabled else { return false }
        return reverseScrollDirection
            || reverseHorizontalScroll
            || smoothnessPreset != .off
            || abs(scrollSpeedMultiplier - 1.0) > 0.001
            || shiftScrollAction != .none
            || optionScrollAction != .none
            || commandScrollAction != .none
            || controlScrollAction != .none
    }

    /// True when the extra-mouse-button `CGEventTap` needs to be enabled.
    public var needsButtonTap: Bool {
        guard isEnabled, buttonRemappingEnabled else { return false }
        if dragToScrollButton != nil {
            return true
        }
        return buttonBindings.contains { $0.isEnabled && $0.action != .none }
    }

    /// True when any `CGEventTap` needs to be running.
    public var needsEventTap: Bool {
        needsScrollTap || needsButtonTap
    }

    /// Number of currently enabled, non-empty button bindings.
    public var activeBindingCount: Int {
        guard buttonRemappingEnabled else { return 0 }
        return buttonBindings.filter { $0.isEnabled && $0.action != .none }.count
            + (dragToScrollButton != nil ? 1 : 0)
    }

    // MARK: - Binding Lookup

    public func binding(for button: MouseButton, trigger: MouseButtonTrigger) -> MouseButtonBinding? {
        guard buttonRemappingEnabled else { return nil }
        return buttonBindings.first {
            $0.isEnabled && $0.button == button && $0.trigger == trigger && $0.action != .none
        }
    }

    /// The first button and trigger pair that no binding row uses, or `nil` when all are taken.
    /// Extra buttons come before Middle so a new row does not take over the native middle click.
    public func firstUnusedBindingSlot() -> (button: MouseButton, trigger: MouseButtonTrigger)? {
        let buttons: [MouseButton] = [.button4, .button5, .button6, .button7, .middle]
        for trigger in MouseButtonTrigger.allCases {
            for button in buttons where button != dragToScrollButton {
                if !buttonBindings.contains(where: { $0.button == button && $0.trigger == trigger }) {
                    return (button: button, trigger: trigger)
                }
            }
        }
        return nil
    }

    public func hasAnyBinding(for button: MouseButton) -> Bool {
        guard buttonRemappingEnabled else { return false }
        if dragToScrollButton == button {
            return true
        }
        return buttonBindings.contains { $0.isEnabled && $0.button == button && $0.action != .none }
    }

    public func hasDragBinding(for button: MouseButton) -> Bool {
        guard buttonRemappingEnabled else { return false }
        if dragToScrollButton == button {
            return true
        }
        return buttonBindings.contains {
            $0.isEnabled && $0.button == button && $0.trigger.isDragTrigger && $0.action != .none
        }
    }

    public func hasHoldBinding(for button: MouseButton) -> Bool {
        binding(for: button, trigger: .hold) != nil
    }

    public func hasDoubleClickBinding(for button: MouseButton) -> Bool {
        binding(for: button, trigger: .doubleClick) != nil
    }

    public func resolvedScrollModifier(for modifiers: MouseModifierFlags) -> (action: ScrollModifierAction, triggerModifiers: MouseModifierFlags) {
        if modifiers.contains(.command), commandScrollAction != .none {
            return (commandScrollAction, .command)
        }
        if modifiers.contains(.option), optionScrollAction != .none {
            return (optionScrollAction, .option)
        }
        if modifiers.contains(.control), controlScrollAction != .none {
            return (controlScrollAction, .control)
        }
        if modifiers.contains(.shift), shiftScrollAction != .none {
            return (shiftScrollAction, .shift)
        }
        return (.none, [])
    }

    public func resolvedScrollModifierAction(for modifiers: MouseModifierFlags) -> ScrollModifierAction {
        resolvedScrollModifier(for: modifiers).action
    }

    // MARK: - Excluded Applications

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

    // MARK: - Clamping Helpers

    public static func clampScrollSpeed(_ value: Double) -> Double {
        min(max(value, minScrollSpeed), maxScrollSpeed)
    }

    public static func clampSmoothnessDurationMs(_ value: Double) -> Double {
        min(max(value, minSmoothnessDurationMs), maxSmoothnessDurationMs)
    }

    public static func clampScrollAcceleration(_ value: Double) -> Double {
        min(max(value, minScrollAcceleration), maxScrollAcceleration)
    }

    public static func clampDragThresholdPoints(_ value: Double) -> Double {
        min(max(value, minDragThresholdPoints), maxDragThresholdPoints)
    }

    public static func clampHoldDurationMs(_ value: Double) -> Double {
        min(max(value, minHoldDurationMs), maxHoldDurationMs)
    }

    public static func clampDoubleClickWindowMs(_ value: Double) -> Double {
        min(max(value, minDoubleClickWindowMs), maxDoubleClickWindowMs)
    }

    public static func clampDragToScrollSpeed(_ value: Double) -> Double {
        min(max(value, minDragToScrollSpeed), maxDragToScrollSpeed)
    }

    public static func clampPointerSensitivity(_ value: Double) -> Double {
        min(max(value, minPointerSensitivity), maxPointerSensitivity)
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
