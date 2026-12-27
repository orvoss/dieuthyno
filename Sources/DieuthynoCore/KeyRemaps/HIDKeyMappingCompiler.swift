import Foundation

/// A single hardware 1-to-1 HID key remap pair for macOS `UserKeyMapping`.
public struct HIDKeyMappingPair: Equatable, Hashable, Codable, Sendable {
    public let source: HIDKeyCode
    public let destination: HIDKeyCode

    public init(source: HIDKeyCode, destination: HIDKeyCode) {
        self.source = source
        self.destination = destination
    }

    public var hidPropertyDictionary: [String: UInt64] {
        [
            HIDKeyMappingCompiler.hidMappingSourceKey: source.rawValue,
            HIDKeyMappingCompiler.hidMappingDestinationKey: destination.rawValue
        ]
    }
}

/// Pure compiler translating `KeyRemapsConfiguration` into deduplicated macOS HID
/// `UserKeyMapping` pairs and `hidutil` JSON payloads.
public enum HIDKeyMappingCompiler {
    /// Hardware HID destination for Caps Lock when Hyper Key mode is active (`F18`, `0x70000006D`),
    /// preventing macOS from toggling the Caps Lock LED.
    public static let hyperTriggerHIDKey: HIDKeyCode = .f18

    /// macOS virtual key code (`kVK_F18`) intercepted by `HyperKeyEventTap`.
    public static let hyperTriggerCGKeyCode: UInt16 = 79

    /// macOS virtual key code (`kVK_Escape`) synthesized on quick Hyper Key tap.
    public static let escapeCGKeyCode: UInt16 = 53

    /// IOKit / `hidutil` keyboard service property keys.
    public static let hidUserKeyMappingPropertyKey = "UserKeyMapping"
    public static let hidMappingSourceKey = "HIDKeyboardModifierMappingSrc"
    public static let hidMappingDestinationKey = "HIDKeyboardModifierMappingDst"
    public static let hidPrimaryUsagePageKey = "PrimaryUsagePage"
    public static let hidPrimaryUsageKey = "PrimaryUsage"
    public static let hidBuiltInKey = "Built-In"

    /// USB HID Generic Desktop (0x01) / Keyboard (0x06).
    public static let keyboardUsagePage = 1
    public static let keyboardUsage = 6

    /// Compiles enabled presets and custom mappings into a deduplicated, self-map-free list of
    /// hardware HID pairs. Presets take priority over custom mappings for the same source key
    /// so Hyper Key bridging cannot be silently shadowed.
    ///
    /// Pass `includeHyperHardwareMapping: false` when Hyper Key is selected but the companion
    /// `CGEventTap` is not yet running (for example, before Accessibility permission is granted)
    /// so Caps Lock is not left emitting a dead `F18` key.
    public static func compile(
        configuration: KeyRemapsConfiguration,
        includeHyperHardwareMapping: Bool = true
    ) -> [HIDKeyMappingPair] {
        guard configuration.isEnabled else {
            return []
        }

        var rawPairs: [HIDKeyMappingPair] = []

        // 1. Caps Lock preset (mutually exclusive by enum).
        switch configuration.capsLockPreset {
        case .none:
            break
        case .escape:
            rawPairs.append(HIDKeyMappingPair(source: .capsLock, destination: .escape))
        case .control:
            rawPairs.append(HIDKeyMappingPair(source: .capsLock, destination: .leftControl))
        case .hyperKey:
            if includeHyperHardwareMapping {
                rawPairs.append(HIDKeyMappingPair(source: .capsLock, destination: hyperTriggerHIDKey))
            }
        }

        // 2. Swap Fn/Globe and Left Control.
        if configuration.swapFnAndLeftControl {
            rawPairs.append(HIDKeyMappingPair(source: .fnGlobe, destination: .leftControl))
            rawPairs.append(HIDKeyMappingPair(source: .leftControl, destination: .fnGlobe))
        }

        // 3. Right Command quick preset.
        if let dest = configuration.rightCommandPreset.destinationKey {
            rawPairs.append(HIDKeyMappingPair(source: .rightCommand, destination: dest))
        }

        // 4. Right Option quick preset.
        if let dest = configuration.rightOptionPreset.destinationKey {
            rawPairs.append(HIDKeyMappingPair(source: .rightOption, destination: dest))
        }

        // 5. Enabled custom 1-to-1 mappings.
        for custom in configuration.customMappings where custom.isEnabled {
            rawPairs.append(HIDKeyMappingPair(source: custom.source, destination: custom.destination))
        }

        return normalize(rawPairs)
    }

    /// Removes self-mappings and deduplicates by source key (first entry wins).
    public static func normalize(_ pairs: [HIDKeyMappingPair]) -> [HIDKeyMappingPair] {
        var seenSources: Set<HIDKeyCode> = []
        var result: [HIDKeyMappingPair] = []
        for pair in pairs {
            guard pair.source != pair.destination else { continue }
            guard seenSources.insert(pair.source).inserted else { continue }
            result.append(pair)
        }
        return result
    }

    /// Merges pre-existing keyboard `UserKeyMapping` entries with dieuthyno overrides so unrelated
    /// user mappings remain intact while conflicting sources are replaced cleanly.
    public static func merge(
        originalMappings: [HIDKeyMappingPair],
        overrides: [HIDKeyMappingPair]
    ) -> [HIDKeyMappingPair] {
        let normalizedOverrides = normalize(overrides)
        let overriddenSources = Set(normalizedOverrides.map(\.source))
        let preservedOriginals = normalize(originalMappings).filter { !overriddenSources.contains($0.source) }
        return preservedOriginals + normalizedOverrides
    }

    /// Filters out mappings left behind by an unclean previous exit (such as an orphaned
    /// `CapsLock → F18` Hyper Key bridge or previously applied dieuthyno mappings) so they are
    /// never mistakenly captured as the user's pre-existing hardware snapshot.
    public static func sanitizeOriginalSnapshot(
        _ snapshot: [HIDKeyMappingPair],
        previouslyAppliedByDieuthyno: [HIDKeyMappingPair] = []
    ) -> [HIDKeyMappingPair] {
        let poisonedSet = Set(previouslyAppliedByDieuthyno)
        return normalize(snapshot).filter { pair in
            if pair.source == .capsLock && pair.destination == hyperTriggerHIDKey {
                return false
            }
            if poisonedSet.contains(pair) {
                return false
            }
            return true
        }
    }

    /// Parses raw `UserKeyMapping` dictionaries (read from IOKit or `hidutil`) into typed pairs.
    public static func parseMappings(from dictionaries: [[String: UInt64]]) -> [HIDKeyMappingPair] {
        let parsed = dictionaries.compactMap { dict -> HIDKeyMappingPair? in
            guard let src = dict[hidMappingSourceKey],
                  let dst = dict[hidMappingDestinationKey]
            else {
                return nil
            }
            return HIDKeyMappingPair(
                source: HIDKeyCode(rawValue: src),
                destination: HIDKeyCode(rawValue: dst)
            )
        }
        return normalize(parsed)
    }

    /// Parses the OpenStep plist array printed by `hidutil property --get UserKeyMapping`.
    /// OpenStep plists have no number type, so values arrive as strings.
    public static func parseHidutilOutput(_ output: String) -> [HIDKeyMappingPair] {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "(null)",
              let plist = try? PropertyListSerialization.propertyList(
                  from: Data(trimmed.utf8),
                  options: [],
                  format: nil
              ) as? [[String: Any]]
        else {
            return []
        }

        func number(_ value: Any?) -> UInt64? {
            if let string = value as? String {
                return UInt64(string)
            }
            return (value as? NSNumber)?.uint64Value
        }

        var dicts: [[String: UInt64]] = []
        for entry in plist {
            guard let src = number(entry[hidMappingSourceKey]),
                  let dst = number(entry[hidMappingDestinationKey])
            else {
                continue
            }
            dicts.append([hidMappingSourceKey: src, hidMappingDestinationKey: dst])
        }
        return parseMappings(from: dicts)
    }

    /// Generates the JSON argument for `/usr/bin/hidutil property --set <json>`.
    public static func hidutilSetJSON(for mappings: [HIDKeyMappingPair]) -> String {
        struct Entry: Encodable {
            let HIDKeyboardModifierMappingSrc: UInt64
            let HIDKeyboardModifierMappingDst: UInt64
        }
        struct Payload: Encodable {
            let UserKeyMapping: [Entry]
        }

        let payload = Payload(
            UserKeyMapping: normalize(mappings).map {
                Entry(
                    HIDKeyboardModifierMappingSrc: $0.source.rawValue,
                    HIDKeyboardModifierMappingDst: $0.destination.rawValue
                )
            }
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(payload),
              let json = String(data: data, encoding: .utf8)
        else {
            return "{\"UserKeyMapping\":[]}"
        }
        return json
    }

    /// Generates the JSON argument for `/usr/bin/hidutil property --matching <json>`.
    public static func hidutilMatchingJSON(for scope: KeyboardTargetScope) -> String {
        struct Payload: Encodable {
            let primaryUsagePage: Int
            let primaryUsage: Int
            let builtIn: Bool?

            enum CodingKeys: String, CodingKey {
                case primaryUsagePage = "PrimaryUsagePage"
                case primaryUsage = "PrimaryUsage"
                case builtIn = "Built-In"
            }
        }

        let builtInFlag: Bool?
        switch scope {
        case .allKeyboards:
            builtInFlag = nil
        case .builtInOnly:
            builtInFlag = true
        case .externalOnly:
            builtInFlag = false
        }

        let payload = Payload(
            primaryUsagePage: keyboardUsagePage,
            primaryUsage: keyboardUsage,
            builtIn: builtInFlag
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(payload),
              let json = String(data: data, encoding: .utf8)
        else {
            return "{\"PrimaryUsage\":6,\"PrimaryUsagePage\":1}"
        }
        return json
    }
}
