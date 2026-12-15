import Foundation

/// Metadata describing an enumerated macOS HID keyboard service.
public struct KeyboardDeviceDescriptor: Equatable, Hashable, Codable, Sendable, Identifiable {
    public let id: String
    public let builtIn: Bool?
    public let transport: String?
    public let product: String?
    public let vendorID: Int?
    public let productID: Int?

    public init(
        id: String = "",
        builtIn: Bool? = nil,
        transport: String? = nil,
        product: String? = nil,
        vendorID: Int? = nil,
        productID: Int? = nil
    ) {
        self.id = id
        self.builtIn = builtIn
        self.transport = transport
        self.product = product
        self.vendorID = vendorID
        self.productID = productID
    }

    /// Determines whether this keyboard is an internal MacBook keyboard.
    /// Explicit `Built-In` IOKit metadata takes precedence over transport heuristics
    /// (older Intel MacBooks connected their internal keyboard over internal USB with `Built-In == true`).
    public var isBuiltIn: Bool {
        if let builtIn {
            return builtIn
        }
        if let transport {
            let normalized = transport.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if normalized == "spi" || normalized == "fifo" || normalized == "i2c" || normalized == "adb" {
                return true
            }
            if normalized.contains("bluetooth") || normalized == "usb" {
                return false
            }
        }
        return false
    }

    public var displayName: String {
        if let product = product?.trimmingCharacters(in: .whitespacesAndNewlines), !product.isEmpty {
            return product
        }
        return isBuiltIn ? "Built-in Keyboard" : "External Keyboard"
    }
}

/// Controls which attached HID keyboards receive hardware remaps.
public enum KeyboardTargetScope: String, CaseIterable, Codable, Sendable, Identifiable {
    case allKeyboards
    case builtInOnly
    case externalOnly

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .allKeyboards:
            return "All Keyboards"
        case .builtInOnly:
            return "Built-in Only"
        case .externalOnly:
            return "External Only"
        }
    }

    public var shortLabel: String {
        switch self {
        case .allKeyboards:
            return "All"
        case .builtInOnly:
            return "Built-in"
        case .externalOnly:
            return "External"
        }
    }

    public var subtitle: String {
        switch self {
        case .allKeyboards:
            return "Apply remaps to both built-in and external keyboards."
        case .builtInOnly:
            return "Apply remaps only to the MacBook built-in keyboard."
        case .externalOnly:
            return "Apply remaps only to external USB and Bluetooth keyboards."
        }
    }

    public var symbolName: String {
        switch self {
        case .allKeyboards:
            return "keyboard"
        case .builtInOnly:
            return "laptopcomputer"
        case .externalOnly:
            return "keyboard.badge.ellipsis"
        }
    }

    public func matches(_ device: KeyboardDeviceDescriptor) -> Bool {
        switch self {
        case .allKeyboards:
            return true
        case .builtInOnly:
            return device.isBuiltIn
        case .externalOnly:
            return !device.isBuiltIn
        }
    }
}

/// Mutually exclusive Caps Lock remapping modes.
public enum CapsLockPreset: String, CaseIterable, Codable, Sendable, Identifiable {
    case none
    case escape
    case control
    case hyperKey

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .none:
            return "Default (Caps Lock)"
        case .escape:
            return "Caps Lock → Escape"
        case .control:
            return "Caps Lock → Control"
        case .hyperKey:
            return "Caps Lock → Hyper Key (⌃⌥⇧⌘)"
        }
    }

    public var shortLabel: String {
        switch self {
        case .none:
            return "Default"
        case .escape:
            return "Escape"
        case .control:
            return "Control"
        case .hyperKey:
            return "Hyper"
        }
    }

    public var subtitle: String {
        switch self {
        case .none:
            return "Standard Caps Lock behavior"
        case .escape:
            return "Instant hardware remap, no Accessibility required"
        case .control:
            return "Classic Unix / Emacs Control on the home row"
        case .hyperKey:
            return "Hold for ⌃⌥⇧⌘ chord, optional tap for Escape"
        }
    }
}

/// Quick remap options for the Right Command key.
public enum RightCommandPreset: String, CaseIterable, Codable, Sendable, Identifiable {
    case none
    case escape
    case rightOption
    case forwardDelete
    case rightControl

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .none:
            return "Default (Right ⌘)"
        case .escape:
            return "Right ⌘ → Escape"
        case .rightOption:
            return "Right ⌘ → Right Option"
        case .forwardDelete:
            return "Right ⌘ → Forward Delete"
        case .rightControl:
            return "Right ⌘ → Right Control"
        }
    }

    public var shortLabel: String {
        switch self {
        case .none:
            return "Default"
        case .escape:
            return "Escape"
        case .rightOption:
            return "Option"
        case .forwardDelete:
            return "Fwd Delete"
        case .rightControl:
            return "Control"
        }
    }

    public var destinationKey: HIDKeyCode? {
        switch self {
        case .none:
            return nil
        case .escape:
            return .escape
        case .rightOption:
            return .rightOption
        case .forwardDelete:
            return .forwardDelete
        case .rightControl:
            return .rightControl
        }
    }
}

/// Quick remap options for the Right Option key.
public enum RightOptionPreset: String, CaseIterable, Codable, Sendable, Identifiable {
    case none
    case rightControl
    case rightCommand
    case escape
    case forwardDelete

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .none:
            return "Default (Right ⌥)"
        case .rightControl:
            return "Right ⌥ → Right Control"
        case .rightCommand:
            return "Right ⌥ → Right Command"
        case .escape:
            return "Right ⌥ → Escape"
        case .forwardDelete:
            return "Right ⌥ → Forward Delete"
        }
    }

    public var shortLabel: String {
        switch self {
        case .none:
            return "Default"
        case .rightControl:
            return "Control"
        case .rightCommand:
            return "Command"
        case .escape:
            return "Escape"
        case .forwardDelete:
            return "Fwd Delete"
        }
    }

    public var destinationKey: HIDKeyCode? {
        switch self {
        case .none:
            return nil
        case .rightControl:
            return .rightControl
        case .rightCommand:
            return .rightCommand
        case .escape:
            return .escape
        case .forwardDelete:
            return .forwardDelete
        }
    }
}

/// Convenience preset identifiers for one-click toggle buttons with automatic mutual exclusion.
public enum KeyRemapQuickPreset: String, CaseIterable, Codable, Sendable, Identifiable {
    case capsLockToEscape
    case capsLockToControl
    case capsLockToHyper
    case swapFnAndLeftControl

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .capsLockToEscape:
            return "Caps Lock → Escape"
        case .capsLockToControl:
            return "Caps Lock → Control"
        case .capsLockToHyper:
            return "Caps Lock → Hyper Key"
        case .swapFnAndLeftControl:
            return "Swap Fn/Globe ↔ Left Ctrl"
        }
    }
}

/// User-defined simple 1-to-1 hardware HID key mapping.
public struct CustomKeyMapping: Identifiable, Equatable, Hashable, Codable, Sendable {
    public let id: UUID
    public var source: HIDKeyCode
    public var destination: HIDKeyCode
    public var isEnabled: Bool

    public init(
        id: UUID = UUID(),
        source: HIDKeyCode,
        destination: HIDKeyCode,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.source = source
        self.destination = destination
        self.isEnabled = isEnabled
    }
}

/// Validation errors returned when adding or editing a custom 1-to-1 HID key mapping.
public enum CustomKeyMappingValidationError: Equatable, LocalizedError, Sendable {
    case selfMapping
    case duplicateSource(HIDKeyCode)

    public var errorDescription: String? {
        switch self {
        case .selfMapping:
            return "Source and destination keys cannot be the same."
        case .duplicateSource(let key):
            return "A custom mapping for \(key.displayName) already exists."
        }
    }
}

/// Persistent configuration for the Key Remaps utility.
public struct KeyRemapsConfiguration: Equatable, Codable, Sendable {
    public static let minHyperTapThresholdMs: Int = 80
    public static let maxHyperTapThresholdMs: Int = 500
    public static let defaultHyperTapThresholdMs: Int = 200

    public var isEnabled: Bool
    public var keyboardScope: KeyboardTargetScope
    public var capsLockPreset: CapsLockPreset
    public var hyperTapForEscape: Bool
    public var hyperTapThresholdMs: Int {
        didSet {
            let clamped = Self.clampHyperTapThresholdMs(hyperTapThresholdMs)
            if hyperTapThresholdMs != clamped {
                hyperTapThresholdMs = clamped
            }
        }
    }
    public var swapFnAndLeftControl: Bool
    public var rightCommandPreset: RightCommandPreset
    public var rightOptionPreset: RightOptionPreset
    public var customMappings: [CustomKeyMapping]
    public var toggleShortcut: GlobalHotkey?

    public init(
        isEnabled: Bool = true,
        keyboardScope: KeyboardTargetScope = .allKeyboards,
        capsLockPreset: CapsLockPreset = .none,
        hyperTapForEscape: Bool = true,
        hyperTapThresholdMs: Int = KeyRemapsConfiguration.defaultHyperTapThresholdMs,
        swapFnAndLeftControl: Bool = false,
        rightCommandPreset: RightCommandPreset = .none,
        rightOptionPreset: RightOptionPreset = .none,
        customMappings: [CustomKeyMapping] = [],
        toggleShortcut: GlobalHotkey? = nil
    ) {
        self.isEnabled = isEnabled
        self.keyboardScope = keyboardScope
        self.capsLockPreset = capsLockPreset
        self.hyperTapForEscape = hyperTapForEscape
        self.hyperTapThresholdMs = Self.clampHyperTapThresholdMs(hyperTapThresholdMs)
        self.swapFnAndLeftControl = swapFnAndLeftControl
        self.rightCommandPreset = rightCommandPreset
        self.rightOptionPreset = rightOptionPreset
        self.customMappings = Self.sanitizeCustomMappings(customMappings)
        self.toggleShortcut = toggleShortcut
    }

    private enum CodingKeys: String, CodingKey {
        case isEnabled
        case keyboardScope
        case capsLockPreset
        case hyperTapForEscape
        case hyperTapThresholdMs
        case swapFnAndLeftControl
        case rightCommandPreset
        case rightOptionPreset
        case customMappings
        case toggleShortcut
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        self.keyboardScope = try container.decodeIfPresent(KeyboardTargetScope.self, forKey: .keyboardScope) ?? .allKeyboards
        self.capsLockPreset = try container.decodeIfPresent(CapsLockPreset.self, forKey: .capsLockPreset) ?? .none
        self.hyperTapForEscape = try container.decodeIfPresent(Bool.self, forKey: .hyperTapForEscape) ?? true
        let rawThreshold = try container.decodeIfPresent(Int.self, forKey: .hyperTapThresholdMs)
            ?? Self.defaultHyperTapThresholdMs
        self.hyperTapThresholdMs = Self.clampHyperTapThresholdMs(rawThreshold)
        self.swapFnAndLeftControl = try container.decodeIfPresent(Bool.self, forKey: .swapFnAndLeftControl) ?? false
        self.rightCommandPreset = try container.decodeIfPresent(RightCommandPreset.self, forKey: .rightCommandPreset) ?? .none
        self.rightOptionPreset = try container.decodeIfPresent(RightOptionPreset.self, forKey: .rightOptionPreset) ?? .none
        let rawMappings = try container.decodeIfPresent([CustomKeyMapping].self, forKey: .customMappings) ?? []
        self.customMappings = Self.sanitizeCustomMappings(rawMappings)
        self.toggleShortcut = try container.decodeIfPresent(GlobalHotkey.self, forKey: .toggleShortcut)
    }

    // MARK: - Computed Properties

    /// `true` only when the utility is enabled AND dual-role Hyper Key mode is active
    /// (pure 1-to-1 HID hardware remaps require zero Accessibility permissions).
    public var requiresEventTap: Bool {
        isEnabled && capsLockPreset == .hyperKey
    }

    public var hasAnyActivePreset: Bool {
        capsLockPreset != .none
            || swapFnAndLeftControl
            || rightCommandPreset != .none
            || rightOptionPreset != .none
    }

    public var hasAnyActiveRemap: Bool {
        hasAnyActivePreset
            || customMappings.contains(where: { $0.isEnabled && $0.source != $0.destination })
    }

    /// Returns the display name of the active preset that overrides `source`, or `nil` if no preset uses `source`.
    public func conflictingPresetName(for source: HIDKeyCode) -> String? {
        if source == .capsLock && capsLockPreset != .none {
            return capsLockPreset.displayName
        }
        if swapFnAndLeftControl && (source == .fnGlobe || source == .leftControl) {
            return KeyRemapQuickPreset.swapFnAndLeftControl.displayName
        }
        if source == .rightCommand && rightCommandPreset != .none {
            return rightCommandPreset.displayName
        }
        if source == .rightOption && rightOptionPreset != .none {
            return rightOptionPreset.displayName
        }
        return nil
    }

    // MARK: - Preset Helpers (with Caps Lock mutual exclusion)

    public func isPresetActive(_ preset: KeyRemapQuickPreset) -> Bool {
        switch preset {
        case .capsLockToEscape:
            return capsLockPreset == .escape
        case .capsLockToControl:
            return capsLockPreset == .control
        case .capsLockToHyper:
            return capsLockPreset == .hyperKey
        case .swapFnAndLeftControl:
            return swapFnAndLeftControl
        }
    }

    public mutating func setPreset(_ preset: KeyRemapQuickPreset, enabled: Bool) {
        switch preset {
        case .capsLockToEscape:
            if enabled {
                capsLockPreset = .escape
            } else if capsLockPreset == .escape {
                capsLockPreset = .none
            }
        case .capsLockToControl:
            if enabled {
                capsLockPreset = .control
            } else if capsLockPreset == .control {
                capsLockPreset = .none
            }
        case .capsLockToHyper:
            if enabled {
                capsLockPreset = .hyperKey
            } else if capsLockPreset == .hyperKey {
                capsLockPreset = .none
            }
        case .swapFnAndLeftControl:
            swapFnAndLeftControl = enabled
        }
    }

    public mutating func togglePreset(_ preset: KeyRemapQuickPreset) {
        setPreset(preset, enabled: !isPresetActive(preset))
    }

    public mutating func resetPresets() {
        capsLockPreset = .none
        swapFnAndLeftControl = false
        rightCommandPreset = .none
        rightOptionPreset = .none
    }

    public mutating func resetAllRemaps() {
        resetPresets()
        customMappings.removeAll()
    }

    // MARK: - Custom Mapping Validation & CRUD

    public func validateCustomMapping(
        source: HIDKeyCode,
        destination: HIDKeyCode,
        excludingID: UUID? = nil
    ) -> CustomKeyMappingValidationError? {
        if source == destination {
            return .selfMapping
        }
        if customMappings.contains(where: { $0.id != excludingID && $0.source == source }) {
            return .duplicateSource(source)
        }
        return nil
    }

    @discardableResult
    public mutating func addCustomMapping(
        source: HIDKeyCode,
        destination: HIDKeyCode,
        isEnabled: Bool = true
    ) -> Result<CustomKeyMapping, CustomKeyMappingValidationError> {
        if let error = validateCustomMapping(source: source, destination: destination) {
            return .failure(error)
        }
        let mapping = CustomKeyMapping(
            source: source,
            destination: destination,
            isEnabled: isEnabled
        )
        customMappings.append(mapping)
        return .success(mapping)
    }

    @discardableResult
    public mutating func updateCustomMapping(
        id: UUID,
        source: HIDKeyCode,
        destination: HIDKeyCode,
        isEnabled: Bool
    ) -> Result<CustomKeyMapping, CustomKeyMappingValidationError> {
        if let error = validateCustomMapping(source: source, destination: destination, excludingID: id) {
            return .failure(error)
        }
        guard let index = customMappings.firstIndex(where: { $0.id == id }) else {
            let mapping = CustomKeyMapping(id: id, source: source, destination: destination, isEnabled: isEnabled)
            customMappings.append(mapping)
            return .success(mapping)
        }
        customMappings[index].source = source
        customMappings[index].destination = destination
        customMappings[index].isEnabled = isEnabled
        return .success(customMappings[index])
    }

    public mutating func setCustomMappingEnabled(id: UUID, isEnabled: Bool) {
        guard let index = customMappings.firstIndex(where: { $0.id == id }) else { return }
        customMappings[index].isEnabled = isEnabled
    }

    public mutating func removeCustomMapping(id: UUID) {
        customMappings.removeAll { $0.id == id }
    }

    // MARK: - Normalization

    public static func clampHyperTapThresholdMs(_ value: Int) -> Int {
        min(max(value, minHyperTapThresholdMs), maxHyperTapThresholdMs)
    }

    public static func sanitizeCustomMappings(_ mappings: [CustomKeyMapping]) -> [CustomKeyMapping] {
        var seenSources: Set<HIDKeyCode> = []
        var sanitized: [CustomKeyMapping] = []
        for mapping in mappings {
            guard mapping.source != mapping.destination else { continue }
            guard seenSources.insert(mapping.source).inserted else { continue }
            sanitized.append(mapping)
        }
        return sanitized
    }
}
