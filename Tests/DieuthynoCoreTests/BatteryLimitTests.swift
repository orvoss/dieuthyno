import XCTest
@testable import DieuthynoCore

final class BatteryLimitTests: XCTestCase {
    func testDefaultConfigurationIs80PercentWith2PercentHysteresis() {
        let config = BatteryLimitConfiguration()
        XCTAssertTrue(config.isEnabled)
        XCTAssertEqual(config.limitPercent, 80)
        XCTAssertEqual(config.resumeDeltaPercent, 2)
        XCTAssertEqual(config.resumeThresholdPercent, 78)
        XCTAssertTrue(config.restoreChargingOnQuit)
    }

    func testConfigurationClampsOutOfRangeValues() throws {
        var config = BatteryLimitConfiguration(limitPercent: 10, resumeDeltaPercent: 99)
        XCTAssertEqual(config.limitPercent, BatteryLimitConfiguration.minLimitPercent)
        XCTAssertEqual(config.resumeDeltaPercent, BatteryLimitConfiguration.maxResumeDeltaPercent)

        config.limitPercent = 140
        config.resumeDeltaPercent = 0
        XCTAssertEqual(config.limitPercent, 100)
        XCTAssertEqual(config.resumeDeltaPercent, 1)

        let rawJSON = #"{"isEnabled":true,"limitPercent":25,"resumeDeltaPercent":0}"#
        let decoded = try JSONDecoder().decode(BatteryLimitConfiguration.self, from: Data(rawJSON.utf8))
        XCTAssertEqual(decoded.limitPercent, 50)
        XCTAssertEqual(decoded.resumeDeltaPercent, 1)
    }

    func testInhibitsAtLimitAndUsesHysteresisBeforeResuming() {
        var machine = BatteryLimitStateMachine()
        let config = BatteryLimitConfiguration(isEnabled: true, limitPercent: 80, resumeDeltaPercent: 2)

        // Charging up to 79%: keep charging allowed.
        let at79 = machine.evaluate(
            snapshot: BatterySnapshot(hasBattery: true, levelPercent: 79, isPluggedIn: true, isCharging: true),
            configuration: config
        )
        XCTAssertEqual(at79, .noChange)
        XCTAssertEqual(machine.phase, .chargingToLimit)
        XCTAssertFalse(machine.isHardwareInhibited)

        // Reaches 80%: inhibit charging.
        let at80 = machine.evaluate(
            snapshot: BatterySnapshot(hasBattery: true, levelPercent: 80, isPluggedIn: true, isCharging: true),
            configuration: config
        )
        XCTAssertEqual(at80, .inhibitCharging(limitPercent: 80))
        XCTAssertEqual(machine.phase, .holdingAtLimit)
        XCTAssertTrue(machine.isHardwareInhibited)

        // Stays at 80%: no duplicate write.
        let still80 = machine.evaluate(
            snapshot: BatterySnapshot(hasBattery: true, levelPercent: 80, isPluggedIn: true, isCharging: false),
            configuration: config
        )
        XCTAssertEqual(still80, .noChange)
        XCTAssertEqual(machine.phase, .holdingAtLimit)

        // Drifts to 79% (above 78% resume threshold): stay inhibited to avoid micro-cycling.
        let drift79 = machine.evaluate(
            snapshot: BatterySnapshot(hasBattery: true, levelPercent: 79, isPluggedIn: true, isCharging: false),
            configuration: config
        )
        XCTAssertEqual(drift79, .noChange)
        XCTAssertEqual(machine.phase, .holdingAtLimit)
        XCTAssertTrue(machine.isHardwareInhibited)

        // Drops to 78% (at resume threshold): resume charging.
        let drop78 = machine.evaluate(
            snapshot: BatterySnapshot(hasBattery: true, levelPercent: 78, isPluggedIn: true, isCharging: false),
            configuration: config
        )
        XCTAssertEqual(drop78, .allowCharging)
        XCTAssertEqual(machine.phase, .chargingToLimit)
        XCTAssertFalse(machine.isHardwareInhibited)
    }

    func testRaisingLimitImmediatelyResumesChargingWithoutWaitingForHysteresis() {
        var machine = BatteryLimitStateMachine()
        var config = BatteryLimitConfiguration(isEnabled: true, limitPercent: 80, resumeDeltaPercent: 2)

        let inhibit = machine.evaluate(
            snapshot: BatterySnapshot(hasBattery: true, levelPercent: 80, isPluggedIn: true, isCharging: true),
            configuration: config
        )
        XCTAssertEqual(inhibit, .inhibitCharging(limitPercent: 80))

        // User raises target from 80% to 85% while sitting at 80%.
        config.limitPercent = 85
        let raised = machine.evaluate(
            snapshot: BatterySnapshot(hasBattery: true, levelPercent: 80, isPluggedIn: true, isCharging: false),
            configuration: config
        )
        XCTAssertEqual(raised, .allowCharging)
        XCTAssertEqual(machine.phase, .chargingToLimit)
        XCTAssertFalse(machine.isHardwareInhibited)
    }

    func testLoweringLimitWhileHoldingInSoftwareInhibitSkipsRedundantWrite() {
        var machine = BatteryLimitStateMachine()
        var config = BatteryLimitConfiguration(isEnabled: true, limitPercent: 80)

        let initial = machine.evaluate(
            snapshot: BatterySnapshot(hasBattery: true, levelPercent: 82, isPluggedIn: true, isCharging: false),
            configuration: config,
            enforcementMode: .softwareInhibit
        )
        XCTAssertEqual(initial, .inhibitCharging(limitPercent: 80))
        XCTAssertTrue(machine.isHardwareInhibited)
        XCTAssertEqual(machine.lastAppliedLimitPercent, 80)

        config.limitPercent = 70
        let updated = machine.evaluate(
            snapshot: BatterySnapshot(hasBattery: true, levelPercent: 82, isPluggedIn: true, isCharging: false),
            configuration: config,
            enforcementMode: .softwareInhibit
        )
        XCTAssertEqual(updated, .noChange)
        XCTAssertTrue(machine.isHardwareInhibited)
        XCTAssertEqual(machine.lastAppliedLimitPercent, 70)

        // Raising the limit above the current level still resumes charging immediately.
        config.limitPercent = 85
        let raised = machine.evaluate(
            snapshot: BatterySnapshot(hasBattery: true, levelPercent: 82, isPluggedIn: true, isCharging: false),
            configuration: config,
            enforcementMode: .softwareInhibit
        )
        XCTAssertEqual(raised, .allowCharging)
        XCTAssertFalse(machine.isHardwareInhibited)
        XCTAssertNil(machine.lastAppliedLimitPercent)
    }

    func testLoweringLimitWhileHoldingInHardwareTargetModeUpdatesLimit() {
        var machine = BatteryLimitStateMachine()
        var config = BatteryLimitConfiguration(isEnabled: true, limitPercent: 80)

        let initial = machine.evaluate(
            snapshot: BatterySnapshot(hasBattery: true, levelPercent: 82, isPluggedIn: true, isCharging: false),
            configuration: config,
            enforcementMode: .hardwareTarget
        )
        XCTAssertEqual(initial, .inhibitCharging(limitPercent: 80))
        XCTAssertTrue(machine.isHardwareInhibited)

        config.limitPercent = 70
        let updated = machine.evaluate(
            snapshot: BatterySnapshot(hasBattery: true, levelPercent: 82, isPluggedIn: true, isCharging: false),
            configuration: config,
            enforcementMode: .hardwareTarget
        )
        XCTAssertEqual(updated, .inhibitCharging(limitPercent: 70))
        XCTAssertEqual(machine.lastAppliedLimitPercent, 70)
    }

    func testTopUpOverrideAllowsChargingTo100ThenAutoResets() {
        var machine = BatteryLimitStateMachine()
        let config = BatteryLimitConfiguration(isEnabled: true, limitPercent: 80)

        _ = machine.evaluate(
            snapshot: BatterySnapshot(hasBattery: true, levelPercent: 80, isPluggedIn: true, isCharging: false),
            configuration: config
        )
        XCTAssertTrue(machine.isHardwareInhibited)

        machine.setTopUpActive(true)
        let startTopUp = machine.evaluate(
            snapshot: BatterySnapshot(hasBattery: true, levelPercent: 80, isPluggedIn: true, isCharging: false),
            configuration: config
        )
        XCTAssertEqual(startTopUp, .allowCharging)
        XCTAssertEqual(machine.phase, .topUpOverride)
        XCTAssertTrue(machine.isTopUpActive)

        // Reaching 100% automatically clears Top Up and re-engages limit protection.
        let reachedFull = machine.evaluate(
            snapshot: BatterySnapshot(hasBattery: true, levelPercent: 100, isPluggedIn: true, isCharging: false),
            configuration: config
        )
        XCTAssertFalse(machine.isTopUpActive)
        XCTAssertEqual(reachedFull, .inhibitCharging(limitPercent: 80))
        XCTAssertEqual(machine.phase, .holdingAtLimit)
    }

    func testDisablingUtilityRestoresNormalCharging() {
        var machine = BatteryLimitStateMachine()
        var config = BatteryLimitConfiguration(isEnabled: true, limitPercent: 80)

        _ = machine.evaluate(
            snapshot: BatterySnapshot(hasBattery: true, levelPercent: 85, isPluggedIn: true, isCharging: false),
            configuration: config
        )
        XCTAssertTrue(machine.isHardwareInhibited)

        config.isEnabled = false
        let action = machine.evaluate(
            snapshot: BatterySnapshot(hasBattery: true, levelPercent: 85, isPluggedIn: true, isCharging: false),
            configuration: config
        )
        XCTAssertEqual(action, .allowCharging)
        XCTAssertEqual(machine.phase, .disabled)
        XCTAssertFalse(machine.isHardwareInhibited)
    }

    func testNoBatteryReportsUnavailableWithNoHardwareWrites() {
        var machine = BatteryLimitStateMachine()
        let config = BatteryLimitConfiguration(isEnabled: true, limitPercent: 80)

        let action = machine.evaluate(snapshot: .noBattery, configuration: config)
        XCTAssertEqual(action, .noChange)
        XCTAssertEqual(machine.phase, .unavailable)
    }

    func testSMCPacketMatchesExact80ByteCABIOffsets() {
        XCTAssertEqual(SMCPacket.size, 80)
        XCTAssertEqual(SMCPacket.fourCC("CHTE"), 0x43485445)
        XCTAssertEqual(SMCPacket.fourCC("CH0B"), 0x43483042)
        XCTAssertEqual(SMCPacket.fourCC("BCLM"), 0x42434C4D)
        XCTAssertNil(SMCPacket.fourCC("TOO_LONG"))

        guard let writePacket = SMCPacket.makeWriteRequest(key: "CHTE", bytes: [0x01, 0x00, 0x00, 0x00]) else {
            return XCTFail("Expected valid write packet")
        }

        XCTAssertEqual(writePacket.buffer.count, 80)
        // key at offset 0 (host little-endian for 0x43485445)
        XCTAssertEqual(writePacket.key, 0x43485445)
        XCTAssertEqual(Array(writePacket.buffer[0..<4]), [0x45, 0x54, 0x48, 0x43])
        // dataSize at offset 28
        XCTAssertEqual(writePacket.dataSize, 4)
        XCTAssertEqual(Array(writePacket.buffer[28..<32]), [0x04, 0x00, 0x00, 0x00])
        // selector writeKey (6) at offset 42
        XCTAssertEqual(writePacket.data8, SMCPacket.Selector.writeKey.rawValue)
        XCTAssertEqual(writePacket.buffer[42], 6)
        // payload bytes at offset 48
        XCTAssertEqual(writePacket.payloadBytes(count: 4), [0x01, 0x00, 0x00, 0x00])
        XCTAssertEqual(Array(writePacket.buffer[48..<52]), [0x01, 0x00, 0x00, 0x00])

        guard let typedPacket = SMCPacket.makeWriteRequest(
            key: "CHTE",
            bytes: [0x01, 0x00, 0x00, 0x00],
            dataType: SMCPacket.fourCC("ui32") ?? 0
        ) else {
            return XCTFail("Expected valid typed write packet")
        }
        XCTAssertEqual(typedPacket.dataType, SMCPacket.fourCC("ui32"))
    }

    func testHardwareTargetModeProgramsLimitContinuouslyAndUpdatesOnChange() {
        var machine = BatteryLimitStateMachine()
        var config = BatteryLimitConfiguration(isEnabled: true, limitPercent: 80)

        // Even while on battery at 100%, hardware-target mode (e.g. PowerUI) programs the 80% target.
        let initial = machine.evaluate(
            snapshot: BatterySnapshot(hasBattery: true, levelPercent: 100, isPluggedIn: false, isCharging: false),
            configuration: config,
            enforcementMode: .hardwareTarget
        )
        XCTAssertEqual(initial, .inhibitCharging(limitPercent: 80))
        XCTAssertEqual(machine.phase, .onBattery)
        XCTAssertTrue(machine.isHardwareInhibited)

        // Plugged in below target: still keeps the 80% ceiling programmed without re-writing.
        let belowTarget = machine.evaluate(
            snapshot: BatterySnapshot(hasBattery: true, levelPercent: 65, isPluggedIn: true, isCharging: true),
            configuration: config,
            enforcementMode: .hardwareTarget
        )
        XCTAssertEqual(belowTarget, .noChange)
        XCTAssertEqual(machine.phase, .chargingToLimit)

        // Lowering limit to 70% pushes the new target immediately.
        config.limitPercent = 70
        let lowered = machine.evaluate(
            snapshot: BatterySnapshot(hasBattery: true, levelPercent: 65, isPluggedIn: true, isCharging: true),
            configuration: config,
            enforcementMode: .hardwareTarget
        )
        XCTAssertEqual(lowered, .inhibitCharging(limitPercent: 70))

        // Top Up releases the native limit; disabling also releases cleanly.
        machine.setTopUpActive(true)
        let topUp = machine.evaluate(
            snapshot: BatterySnapshot(hasBattery: true, levelPercent: 65, isPluggedIn: true, isCharging: true),
            configuration: config,
            enforcementMode: .hardwareTarget
        )
        XCTAssertEqual(topUp, .allowCharging)
        XCTAssertEqual(machine.phase, .topUpOverride)
        XCTAssertFalse(machine.isHardwareInhibited)
    }
}
