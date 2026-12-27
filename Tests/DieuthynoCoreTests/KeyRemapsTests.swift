import XCTest
@testable import DieuthynoCore

final class KeyRemapsTests: XCTestCase {
    // MARK: - HID Key Catalog

    func testStandardHIDKeyCodesAndCatalogIntegrity() {
        XCTAssertEqual(HIDKeyCode.capsLock.rawValue, 0x700000039)
        XCTAssertEqual(HIDKeyCode.escape.rawValue, 0x700000029)
        XCTAssertEqual(HIDKeyCode.leftControl.rawValue, 0x7000000E0)
        XCTAssertEqual(HIDKeyCode.leftShift.rawValue, 0x7000000E1)
        XCTAssertEqual(HIDKeyCode.leftOption.rawValue, 0x7000000E2)
        XCTAssertEqual(HIDKeyCode.leftCommand.rawValue, 0x7000000E3)
        XCTAssertEqual(HIDKeyCode.rightControl.rawValue, 0x7000000E4)
        XCTAssertEqual(HIDKeyCode.rightShift.rawValue, 0x7000000E5)
        XCTAssertEqual(HIDKeyCode.rightOption.rawValue, 0x7000000E6)
        XCTAssertEqual(HIDKeyCode.rightCommand.rawValue, 0x7000000E7)
        XCTAssertEqual(HIDKeyCode.fnGlobe.rawValue, 0xFF00000003)
        XCTAssertEqual(HIDKeyCode.f18.rawValue, 0x70000006D)
        XCTAssertEqual(HIDKeyCode.forwardDelete.rawValue, 0x70000004C)
        XCTAssertEqual(HIDKeyCode.graveAccent.rawValue, 0x700000035)
        XCTAssertEqual(HIDKeyCode.isoSection.rawValue, 0x700000064)

        XCTAssertEqual(HIDKeyCode.capsLock.hexString, "0x700000039")
        XCTAssertEqual(HIDKeyCode.fnGlobe.hexString, "0xFF00000003")

        // Ensure catalog has no duplicate raw codes and every category is populated.
        let uniqueCodes = Set(HIDKeyCode.catalog)
        XCTAssertEqual(uniqueCodes.count, HIDKeyCode.catalog.count)
        for category in HIDKeyCategory.allCases {
            XCTAssertFalse(HIDKeyCode.catalogEntries(in: category).isEmpty)
        }
    }

    // MARK: - Presets & Mutual Exclusion

    func testCapsLockPresetsAreMutuallyExclusive() {
        var config = KeyRemapsConfiguration()
        XCTAssertEqual(config.capsLockPreset, .none)
        XCTAssertFalse(config.requiresEventTap)

        config.togglePreset(.capsLockToEscape)
        XCTAssertEqual(config.capsLockPreset, .escape)
        XCTAssertTrue(config.isPresetActive(.capsLockToEscape))
        XCTAssertFalse(config.isPresetActive(.capsLockToControl))
        XCTAssertFalse(config.isPresetActive(.capsLockToHyper))
        XCTAssertFalse(config.requiresEventTap)

        // Enabling Caps Lock -> Control automatically disables Caps Lock -> Escape.
        config.togglePreset(.capsLockToControl)
        XCTAssertEqual(config.capsLockPreset, .control)
        XCTAssertFalse(config.isPresetActive(.capsLockToEscape))
        XCTAssertTrue(config.isPresetActive(.capsLockToControl))
        XCTAssertFalse(config.requiresEventTap)

        // Enabling Caps Lock -> Hyper automatically disables Caps Lock -> Control.
        config.togglePreset(.capsLockToHyper)
        XCTAssertEqual(config.capsLockPreset, .hyperKey)
        XCTAssertFalse(config.isPresetActive(.capsLockToControl))
        XCTAssertTrue(config.isPresetActive(.capsLockToHyper))
        XCTAssertTrue(config.requiresEventTap)

        // Toggling the active Caps Lock preset off returns to .none.
        config.togglePreset(.capsLockToHyper)
        XCTAssertEqual(config.capsLockPreset, .none)
        XCTAssertFalse(config.requiresEventTap)

        // Disabling an inactive Caps Lock preset does not clobber the active one.
        config.setPreset(.capsLockToEscape, enabled: true)
        config.setPreset(.capsLockToControl, enabled: false)
        XCTAssertEqual(config.capsLockPreset, .escape)
    }

    func testRequiresEventTapTruthTable() {
        var config = KeyRemapsConfiguration(isEnabled: true, capsLockPreset: .escape)
        XCTAssertFalse(config.requiresEventTap)

        config.capsLockPreset = .hyperKey
        XCTAssertTrue(config.requiresEventTap)

        config.isEnabled = false
        XCTAssertFalse(config.requiresEventTap)
    }

    // MARK: - HID Mapping Compilation

    func testCompilePresetsAndDisabledState() {
        let disabled = KeyRemapsConfiguration(
            isEnabled: false,
            capsLockPreset: .escape,
            swapFnAndLeftControl: true,
            rightCommandPreset: .forwardDelete
        )
        XCTAssertTrue(HIDKeyMappingCompiler.compile(configuration: disabled).isEmpty)

        let capsEscape = KeyRemapsConfiguration(capsLockPreset: .escape)
        XCTAssertEqual(
            HIDKeyMappingCompiler.compile(configuration: capsEscape),
            [HIDKeyMappingPair(source: .capsLock, destination: .escape)]
        )

        let capsControl = KeyRemapsConfiguration(capsLockPreset: .control)
        XCTAssertEqual(
            HIDKeyMappingCompiler.compile(configuration: capsControl),
            [HIDKeyMappingPair(source: .capsLock, destination: .leftControl)]
        )

        let capsHyper = KeyRemapsConfiguration(capsLockPreset: .hyperKey)
        XCTAssertEqual(
            HIDKeyMappingCompiler.compile(configuration: capsHyper),
            [HIDKeyMappingPair(source: .capsLock, destination: .f18)]
        )
        // Without running event tap, Hyper hardware F18 remap is withheld so Caps Lock is not broken.
        XCTAssertTrue(
            HIDKeyMappingCompiler.compile(configuration: capsHyper, includeHyperHardwareMapping: false).isEmpty
        )
    }

    func testCompileFnCtrlSwapAndRightModifierPresets() {
        let config = KeyRemapsConfiguration(
            swapFnAndLeftControl: true,
            rightCommandPreset: .forwardDelete,
            rightOptionPreset: .rightControl
        )
        let compiled = HIDKeyMappingCompiler.compile(configuration: config)
        XCTAssertEqual(
            compiled,
            [
                HIDKeyMappingPair(source: .fnGlobe, destination: .leftControl),
                HIDKeyMappingPair(source: .leftControl, destination: .fnGlobe),
                HIDKeyMappingPair(source: .rightCommand, destination: .forwardDelete),
                HIDKeyMappingPair(source: .rightOption, destination: .rightControl)
            ]
        )
    }

    func testCompileDeduplicationSelfMapRejectionAndDisabledCustomRules() {
        let config = KeyRemapsConfiguration(
            capsLockPreset: .hyperKey,
            customMappings: [
                // Conflicts with Caps Lock preset -> preset takes priority.
                CustomKeyMapping(source: .capsLock, destination: .tab, isEnabled: true),
                // Disabled custom rule -> ignored.
                CustomKeyMapping(source: .graveAccent, destination: .escape, isEnabled: false),
                // Valid custom rule -> included.
                CustomKeyMapping(source: .isoSection, destination: .graveAccent, isEnabled: true)
            ]
        )

        let compiled = HIDKeyMappingCompiler.compile(configuration: config)
        XCTAssertEqual(
            compiled,
            [
                HIDKeyMappingPair(source: .capsLock, destination: .f18),
                HIDKeyMappingPair(source: .isoSection, destination: .graveAccent)
            ]
        )

        // Direct normalize check for self-maps and duplicate sources.
        let normalized = HIDKeyMappingCompiler.normalize([
            HIDKeyMappingPair(source: .tab, destination: .tab),
            HIDKeyMappingPair(source: .isoSection, destination: .graveAccent),
            HIDKeyMappingPair(source: .isoSection, destination: .escape)
        ])
        XCTAssertEqual(
            normalized,
            [HIDKeyMappingPair(source: .isoSection, destination: .graveAccent)]
        )
    }

    func testMergePreservesUnrelatedOriginalMappingsAndOverridesConflicts() {
        let originals = [
            HIDKeyMappingPair(source: .capsLock, destination: .leftControl),
            HIDKeyMappingPair(source: .isoSection, destination: .graveAccent)
        ]
        let overrides = [
            HIDKeyMappingPair(source: .capsLock, destination: .f18),
            HIDKeyMappingPair(source: .rightCommand, destination: .escape)
        ]

        let merged = HIDKeyMappingCompiler.merge(originalMappings: originals, overrides: overrides)
        XCTAssertEqual(
            merged,
            [
                HIDKeyMappingPair(source: .isoSection, destination: .graveAccent),
                HIDKeyMappingPair(source: .capsLock, destination: .f18),
                HIDKeyMappingPair(source: .rightCommand, destination: .escape)
            ]
        )
    }

    func testHidutilJSONPayloadGeneration() throws {
        let pairs = [
            HIDKeyMappingPair(source: .capsLock, destination: .escape),
            HIDKeyMappingPair(source: .fnGlobe, destination: .leftControl)
        ]

        let setJSON = HIDKeyMappingCompiler.hidutilSetJSON(for: pairs)
        let setObj = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(setJSON.utf8)) as? [String: Any]
        )
        let mappings = try XCTUnwrap(setObj["UserKeyMapping"] as? [[String: Any]])
        XCTAssertEqual(mappings.count, 2)
        XCTAssertEqual((mappings[0]["HIDKeyboardModifierMappingSrc"] as? NSNumber)?.uint64Value, 0x700000039)
        XCTAssertEqual((mappings[0]["HIDKeyboardModifierMappingDst"] as? NSNumber)?.uint64Value, 0x700000029)
        XCTAssertEqual((mappings[1]["HIDKeyboardModifierMappingSrc"] as? NSNumber)?.uint64Value, 0xFF00000003)
        XCTAssertEqual((mappings[1]["HIDKeyboardModifierMappingDst"] as? NSNumber)?.uint64Value, 0x7000000E0)

        let emptyJSON = HIDKeyMappingCompiler.hidutilSetJSON(for: [])
        XCTAssertEqual(emptyJSON, "{\"UserKeyMapping\":[]}")

        let allMatchObj = try XCTUnwrap(
            JSONSerialization.jsonObject(
                with: Data(HIDKeyMappingCompiler.hidutilMatchingJSON(for: .allKeyboards).utf8)
            ) as? [String: Any]
        )
        XCTAssertEqual((allMatchObj["PrimaryUsagePage"] as? NSNumber)?.intValue, 1)
        XCTAssertEqual((allMatchObj["PrimaryUsage"] as? NSNumber)?.intValue, 6)
        XCTAssertNil(allMatchObj["Built-In"])

        let builtInObj = try XCTUnwrap(
            JSONSerialization.jsonObject(
                with: Data(HIDKeyMappingCompiler.hidutilMatchingJSON(for: .builtInOnly).utf8)
            ) as? [String: Any]
        )
        XCTAssertEqual((builtInObj["Built-In"] as? NSNumber)?.boolValue, true)

        let externalObj = try XCTUnwrap(
            JSONSerialization.jsonObject(
                with: Data(HIDKeyMappingCompiler.hidutilMatchingJSON(for: .externalOnly).utf8)
            ) as? [String: Any]
        )
        XCTAssertEqual((externalObj["Built-In"] as? NSNumber)?.boolValue, false)
    }

    // MARK: - Custom Mapping Validation & CRUD

    func testCustomMappingValidationAndCRUD() {
        var config = KeyRemapsConfiguration()

        // Reject self-mapping.
        let selfResult = config.addCustomMapping(source: .capsLock, destination: .capsLock)
        XCTAssertEqual(selfResult, .failure(.selfMapping))
        XCTAssertTrue(config.customMappings.isEmpty)

        // Add valid mapping.
        let addedResult = config.addCustomMapping(source: .isoSection, destination: .graveAccent)
        guard case .success(let added) = addedResult else {
            XCTFail("Expected valid custom mapping to succeed")
            return
        }
        XCTAssertEqual(config.customMappings.count, 1)

        // Reject duplicate source.
        let dupResult = config.addCustomMapping(source: .isoSection, destination: .escape)
        XCTAssertEqual(dupResult, .failure(.duplicateSource(.isoSection)))
        XCTAssertEqual(config.customMappings.count, 1)

        // Updating the same mapping ID with the same source is allowed.
        let editSameSource = config.updateCustomMapping(
            id: added.id,
            source: .isoSection,
            destination: .escape,
            isEnabled: true
        )
        guard case .success(let edited) = editSameSource else {
            XCTFail("Expected editing same mapping ID to succeed")
            return
        }
        XCTAssertEqual(edited.destination, .escape)

        // Updating to a self-mapping fails cleanly.
        let badEdit = config.updateCustomMapping(
            id: added.id,
            source: .escape,
            destination: .escape,
            isEnabled: true
        )
        XCTAssertEqual(badEdit, .failure(.selfMapping))

        // Toggle enabled and remove.
        config.setCustomMappingEnabled(id: added.id, isEnabled: false)
        XCTAssertEqual(config.customMappings.first?.isEnabled, false)

        config.removeCustomMapping(id: added.id)
        XCTAssertTrue(config.customMappings.isEmpty)
    }

    // MARK: - Hyper Key State Machine

    func testHyperKeyQuickTapEmitsEscape() {
        var sm = HyperKeyStateMachine()
        let trigger = HIDKeyMappingCompiler.hyperTriggerCGKeyCode

        XCTAssertEqual(sm.handleKeyDown(keyCode: trigger, isRepeat: false, timestamp: 10.0), .suppressTrigger)
        XCTAssertEqual(sm.phase, .holding(downTimestamp: 10.0, usedAsModifier: false))
        XCTAssertTrue(sm.isHoldingHyper)

        // Quick release at 120ms (<= 200ms) emits Escape.
        XCTAssertEqual(
            sm.handleKeyUp(keyCode: trigger, timestamp: 10.12, tapForEscapeEnabled: true, tapThresholdMs: 200),
            .suppressTriggerAndEmitEscape
        )
        XCTAssertEqual(sm.phase, .idle)
        XCTAssertFalse(sm.isHoldingHyper)

        // Exact threshold boundary (200ms) also emits Escape.
        _ = sm.handleKeyDown(keyCode: trigger, isRepeat: false, timestamp: 20.0)
        XCTAssertEqual(
            sm.handleKeyUp(keyCode: trigger, timestamp: 20.20, tapForEscapeEnabled: true, tapThresholdMs: 200),
            .suppressTriggerAndEmitEscape
        )
    }

    func testHyperKeySlowHoldDoesNotEmitEscape() {
        var sm = HyperKeyStateMachine()
        let trigger = HIDKeyMappingCompiler.hyperTriggerCGKeyCode

        XCTAssertEqual(sm.handleKeyDown(keyCode: trigger, isRepeat: false, timestamp: 10.0), .suppressTrigger)
        // Autorepeat while held must NOT reset downTimestamp.
        XCTAssertEqual(sm.handleKeyDown(keyCode: trigger, isRepeat: true, timestamp: 10.35), .suppressTrigger)
        XCTAssertEqual(sm.phase, .holding(downTimestamp: 10.0, usedAsModifier: false))

        // Release at 380ms (> 200ms) suppresses without emitting Escape.
        XCTAssertEqual(
            sm.handleKeyUp(keyCode: trigger, timestamp: 10.38, tapForEscapeEnabled: true, tapThresholdMs: 200),
            .suppressTrigger
        )
        XCTAssertEqual(sm.phase, .idle)
    }

    func testHyperKeyChordInjectsModifiersAndSuppressesEscape() {
        var sm = HyperKeyStateMachine()
        let trigger = HIDKeyMappingCompiler.hyperTriggerCGKeyCode
        let keyA: UInt16 = 0
        let keyS: UInt16 = 1

        XCTAssertEqual(sm.handleKeyDown(keyCode: trigger, isRepeat: false, timestamp: 50.0), .suppressTrigger)

        // Press and release chorded keys quickly (within tap threshold).
        XCTAssertEqual(sm.handleKeyDown(keyCode: keyA, isRepeat: false, timestamp: 50.04), .injectHyperModifiers)
        XCTAssertEqual(sm.phase, .holding(downTimestamp: 50.0, usedAsModifier: true))
        XCTAssertEqual(
            sm.handleKeyUp(keyCode: keyA, timestamp: 50.07, tapForEscapeEnabled: true, tapThresholdMs: 200),
            .injectHyperModifiers
        )

        // Trigger autorepeat after chord must preserve usedAsModifier = true.
        XCTAssertEqual(sm.handleKeyDown(keyCode: trigger, isRepeat: true, timestamp: 50.09), .suppressTrigger)
        XCTAssertEqual(sm.phase, .holding(downTimestamp: 50.0, usedAsModifier: true))

        // Second chorded key also gets Hyper modifiers.
        XCTAssertEqual(sm.handleKeyDown(keyCode: keyS, isRepeat: false, timestamp: 50.10), .injectHyperModifiers)
        XCTAssertEqual(
            sm.handleKeyUp(keyCode: keyS, timestamp: 50.12, tapForEscapeEnabled: true, tapThresholdMs: 200),
            .injectHyperModifiers
        )

        // Releasing trigger within 150ms must NOT emit Escape because it was used as a modifier.
        XCTAssertEqual(
            sm.handleKeyUp(keyCode: trigger, timestamp: 50.15, tapForEscapeEnabled: true, tapThresholdMs: 200),
            .suppressTrigger
        )
        XCTAssertEqual(sm.phase, .idle)
    }

    func testHyperKeyTapForEscapeDisabledAndIdleResetBehavior() {
        var sm = HyperKeyStateMachine()
        let trigger = HIDKeyMappingCompiler.hyperTriggerCGKeyCode
        let keyK: UInt16 = 40

        // Unrelated keys pass through when idle.
        XCTAssertEqual(sm.handleKeyDown(keyCode: keyK, isRepeat: false, timestamp: 1.0), .passThrough)
        XCTAssertEqual(
            sm.handleKeyUp(keyCode: keyK, timestamp: 1.05, tapForEscapeEnabled: true, tapThresholdMs: 200),
            .passThrough
        )

        // Stray trigger keyUp while idle is suppressed cleanly.
        XCTAssertEqual(
            sm.handleKeyUp(keyCode: trigger, timestamp: 1.1, tapForEscapeEnabled: true, tapThresholdMs: 200),
            .suppressTrigger
        )

        // Tap-for-Escape disabled never emits Escape even on ultra-fast tap.
        _ = sm.handleKeyDown(keyCode: trigger, isRepeat: false, timestamp: 2.0)
        XCTAssertEqual(
            sm.handleKeyUp(keyCode: trigger, timestamp: 2.03, tapForEscapeEnabled: false, tapThresholdMs: 200),
            .suppressTrigger
        )

        // Reset mid-hold clears state so subsequent keys are never stuck with Hyper modifiers.
        _ = sm.handleKeyDown(keyCode: trigger, isRepeat: false, timestamp: 3.0)
        XCTAssertTrue(sm.isHoldingHyper)
        sm.reset()
        XCTAssertEqual(sm.phase, .idle)
        XCTAssertFalse(sm.isHoldingHyper)
        XCTAssertEqual(sm.handleKeyDown(keyCode: keyK, isRepeat: false, timestamp: 3.05), .passThrough)
    }

    // MARK: - Keyboard Target Scope

    func testKeyboardTargetScopeMatching() {
        let appleSiliconBuiltIn = KeyboardDeviceDescriptor(
            id: "1",
            builtIn: true,
            transport: "SPI",
            product: "Apple Internal Keyboard / Trackpad"
        )
        let intelUSBBuiltIn = KeyboardDeviceDescriptor(
            id: "2",
            builtIn: true,
            transport: "USB",
            product: "Apple Internal Keyboard"
        )
        let spiFallbackBuiltIn = KeyboardDeviceDescriptor(
            id: "3",
            builtIn: nil,
            transport: "SPI",
            product: nil
        )
        let usbExternal = KeyboardDeviceDescriptor(
            id: "4",
            builtIn: false,
            transport: "USB",
            product: "HHKB Professional"
        )
        let bluetoothExternal = KeyboardDeviceDescriptor(
            id: "5",
            builtIn: nil,
            transport: "BluetoothLowEnergy",
            product: "Magic Keyboard"
        )

        for keyboard in [appleSiliconBuiltIn, intelUSBBuiltIn, spiFallbackBuiltIn, usbExternal, bluetoothExternal] {
            XCTAssertTrue(KeyboardTargetScope.allKeyboards.matches(keyboard))
        }

        XCTAssertTrue(KeyboardTargetScope.builtInOnly.matches(appleSiliconBuiltIn))
        XCTAssertTrue(KeyboardTargetScope.builtInOnly.matches(intelUSBBuiltIn))
        XCTAssertTrue(KeyboardTargetScope.builtInOnly.matches(spiFallbackBuiltIn))
        XCTAssertFalse(KeyboardTargetScope.builtInOnly.matches(usbExternal))
        XCTAssertFalse(KeyboardTargetScope.builtInOnly.matches(bluetoothExternal))

        XCTAssertFalse(KeyboardTargetScope.externalOnly.matches(appleSiliconBuiltIn))
        XCTAssertFalse(KeyboardTargetScope.externalOnly.matches(intelUSBBuiltIn))
        XCTAssertFalse(KeyboardTargetScope.externalOnly.matches(spiFallbackBuiltIn))
        XCTAssertTrue(KeyboardTargetScope.externalOnly.matches(usbExternal))
        XCTAssertTrue(KeyboardTargetScope.externalOnly.matches(bluetoothExternal))
    }

    // MARK: - Codable Round-Trip

    func testConfigurationCodableRoundTripAndPartialJSONFallback() throws {
        let original = KeyRemapsConfiguration(
            isEnabled: true,
            keyboardScope: .externalOnly,
            capsLockPreset: .hyperKey,
            hyperTapForEscape: true,
            hyperTapThresholdMs: 240,
            swapFnAndLeftControl: true,
            rightCommandPreset: .forwardDelete,
            rightOptionPreset: .rightControl,
            customMappings: [
                CustomKeyMapping(source: .isoSection, destination: .graveAccent, isEnabled: true),
                CustomKeyMapping(source: .f13, destination: .forwardDelete, isEnabled: false)
            ],
            toggleShortcut: GlobalHotkey(keyCode: 40, modifiers: [.command, .option])
        )

        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(KeyRemapsConfiguration.self, from: data)
        XCTAssertEqual(decoded, original)

        // Partial JSON with out-of-range threshold and invalid custom mappings should sanitize cleanly.
        let rawJSON = """
        {
            "capsLockPreset": "hyperKey",
            "hyperTapThresholdMs": 9999,
            "customMappings": [
                {
                    "id": "11111111-1111-1111-1111-111111111111",
                    "source": 30064771129,
                    "destination": 30064771129,
                    "isEnabled": true
                },
                {
                    "id": "22222222-2222-2222-2222-222222222222",
                    "source": 30064771172,
                    "destination": 30064771125,
                    "isEnabled": true
                },
                {
                    "id": "33333333-3333-3333-3333-333333333333",
                    "source": 30064771172,
                    "destination": 30064771113,
                    "isEnabled": true
                }
            ]
        }
        """

        let partial = try JSONDecoder().decode(KeyRemapsConfiguration.self, from: Data(rawJSON.utf8))
        XCTAssertTrue(partial.isEnabled)
        XCTAssertEqual(partial.keyboardScope, .allKeyboards)
        XCTAssertEqual(partial.capsLockPreset, .hyperKey)
        XCTAssertTrue(partial.hyperTapForEscape)
        XCTAssertEqual(partial.hyperTapThresholdMs, KeyRemapsConfiguration.maxHyperTapThresholdMs)
        XCTAssertEqual(partial.customMappings.count, 1)
        XCTAssertEqual(partial.customMappings.first?.source, .isoSection)
        XCTAssertEqual(partial.customMappings.first?.destination, .graveAccent)
    }

    func testHasAnyActivePresetAndPresetCollisionDetection() {
        var config = KeyRemapsConfiguration(
            customMappings: [
                CustomKeyMapping(source: .isoSection, destination: .graveAccent, isEnabled: true)
            ]
        )

        // Custom-only config has active remaps, but NO active presets.
        XCTAssertTrue(config.hasAnyActiveRemap)
        XCTAssertFalse(config.hasAnyActivePreset)
        XCTAssertNil(config.conflictingPresetName(for: .capsLock))
        XCTAssertNil(config.conflictingPresetName(for: .isoSection))

        config.capsLockPreset = .hyperKey
        XCTAssertTrue(config.hasAnyActivePreset)
        XCTAssertEqual(config.conflictingPresetName(for: .capsLock), CapsLockPreset.hyperKey.displayName)

        config.swapFnAndLeftControl = true
        XCTAssertEqual(config.conflictingPresetName(for: .fnGlobe), KeyRemapQuickPreset.swapFnAndLeftControl.displayName)
        XCTAssertEqual(config.conflictingPresetName(for: .leftControl), KeyRemapQuickPreset.swapFnAndLeftControl.displayName)

        config.rightCommandPreset = .forwardDelete
        config.rightOptionPreset = .rightControl
        XCTAssertEqual(config.conflictingPresetName(for: .rightCommand), RightCommandPreset.forwardDelete.displayName)
        XCTAssertEqual(config.conflictingPresetName(for: .rightOption), RightOptionPreset.rightControl.displayName)
        XCTAssertNil(config.conflictingPresetName(for: .isoSection))
    }

    func testSanitizeOriginalSnapshotStripsCrashPoisonedHyperAndLeftoverMappings() {
        let poisonedSnapshot = [
            HIDKeyMappingPair(source: .capsLock, destination: .f18),
            HIDKeyMappingPair(source: .fnGlobe, destination: .leftControl),
            HIDKeyMappingPair(source: .isoSection, destination: .graveAccent)
        ]

        // Even without a persisted marker, an orphaned CapsLock -> F18 Hyper bridge is always stripped.
        let withoutMarker = HIDKeyMappingCompiler.sanitizeOriginalSnapshot(poisonedSnapshot)
        XCTAssertEqual(
            withoutMarker,
            [
                HIDKeyMappingPair(source: .fnGlobe, destination: .leftControl),
                HIDKeyMappingPair(source: .isoSection, destination: .graveAccent)
            ]
        )

        // With crash-leftover mappings persisted from an unclean exit, those mappings are stripped
        // while unrelated pre-existing user mappings are preserved.
        let withMarker = HIDKeyMappingCompiler.sanitizeOriginalSnapshot(
            poisonedSnapshot,
            previouslyAppliedByDieuthyno: [
                HIDKeyMappingPair(source: .fnGlobe, destination: .leftControl)
            ]
        )
        XCTAssertEqual(
            withMarker,
            [HIDKeyMappingPair(source: .isoSection, destination: .graveAccent)]
        )
    }
}

final class HidutilOutputParsingTests: XCTestCase {
    func testParsesOpenStepOutputWithStringValues() {
        let output = """
        (
                {
                HIDKeyboardModifierMappingDst = 30064771113;
                HIDKeyboardModifierMappingSrc = 30064771129;
            }
        )
        """
        let mappings = HIDKeyMappingCompiler.parseHidutilOutput(output)

        XCTAssertEqual(mappings.map(\.source.rawValue), [30064771129])
        XCTAssertEqual(mappings.map(\.destination.rawValue), [30064771113])
        XCTAssertTrue(HIDKeyMappingCompiler.parseHidutilOutput("(null)").isEmpty)
    }
}
