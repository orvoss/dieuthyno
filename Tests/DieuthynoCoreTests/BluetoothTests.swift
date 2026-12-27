import Foundation
import XCTest
@testable import DieuthynoCore

final class BluetoothTests: XCTestCase {
    // MARK: - Device Classification

    func testDeviceCategoryClassificationFromNameAndClassOfDevice() {
        XCTAssertEqual(BluetoothDeviceCategory.classify(name: "Alex's AirPods Pro", majorClass: 0, minorClass: 0), .airPodsPro)
        XCTAssertEqual(BluetoothDeviceCategory.classify(name: "AirPods Max", majorClass: 0, minorClass: 0), .airPodsMax)
        XCTAssertEqual(BluetoothDeviceCategory.classify(name: "AirPods (3rd Gen)", majorClass: 0, minorClass: 0), .airPods)
        XCTAssertEqual(BluetoothDeviceCategory.classify(name: "Magic Trackpad", majorClass: 0, minorClass: 0), .trackpad)
        XCTAssertEqual(BluetoothDeviceCategory.classify(name: "Keychron Q1 Pro", majorClass: 0, minorClass: 0), .keyboard)
        XCTAssertEqual(BluetoothDeviceCategory.classify(name: "MX Master 3S", majorClass: 0, minorClass: 0), .mouse)
        XCTAssertEqual(BluetoothDeviceCategory.classify(name: "DualSense Wireless Controller", majorClass: 0, minorClass: 0), .gamepad)
        XCTAssertEqual(BluetoothDeviceCategory.classify(name: "Sony WH-1000XM5", majorClass: 0, minorClass: 0), .headphones)
        XCTAssertEqual(BluetoothDeviceCategory.classify(name: "JBL Flip 6", majorClass: 0, minorClass: 0), .speaker)

        // Fallback to Bluetooth SIG Major/Minor Class of Device when name is generic.
        XCTAssertEqual(BluetoothDeviceCategory.classify(name: "BT-01", majorClass: 0x04, minorClass: 0x01), .headphones)
        XCTAssertEqual(BluetoothDeviceCategory.classify(name: "BT-02", majorClass: 0x04, minorClass: 0x05), .speaker)
        XCTAssertEqual(BluetoothDeviceCategory.classify(name: "BT-03", majorClass: 0x05, minorClass: 0x20), .mouse)
        XCTAssertEqual(BluetoothDeviceCategory.classify(name: "BT-04", majorClass: 0x05, minorClass: 0x10), .keyboard)
        XCTAssertEqual(BluetoothDeviceCategory.classify(name: "BT-05", majorClass: 0x05, minorClass: 0x02), .gamepad)
        XCTAssertEqual(BluetoothDeviceCategory.classify(name: "BT-06", majorClass: 0x02, minorClass: 0x00), .phone)
        XCTAssertEqual(BluetoothDeviceCategory.classify(name: "BT-07", majorClass: 0x01, minorClass: 0x00), .computer)
        XCTAssertEqual(BluetoothDeviceCategory.classify(name: "BT-08", majorClass: 0x07, minorClass: 0x00), .watch)
        XCTAssertEqual(BluetoothDeviceCategory.classify(name: "Mystery", majorClass: 0x00, minorClass: 0x00), .other)
    }

    // MARK: - Battery Model & Merging

    func testBatteryInfoSanitizationAndFormatting() {
        let airPods = BluetoothBatteryInfo(leftPercent: 92, rightPercent: 84, casePercent: 60)
        XCTAssertTrue(airPods.hasAnyReading)
        XCTAssertTrue(airPods.isMultiPart)
        XCTAssertEqual(airPods.primaryPercent, 84) // Uses lower bud so low charge is visible
        XCTAssertEqual(airPods.compactSummary, "L 92% · R 84% · Case 60%")
        XCTAssertEqual(airPods.shortMenuBarText, "84%")
        XCTAssertFalse(airPods.isLow(threshold: 20))
        XCTAssertEqual(airPods.batterySymbolName, "battery.75percent")

        let lowSingle = BluetoothBatteryInfo(singlePercent: 15)
        XCTAssertFalse(lowSingle.isMultiPart)
        XCTAssertEqual(lowSingle.primaryPercent, 15)
        XCTAssertTrue(lowSingle.isLow(threshold: 20))
        XCTAssertEqual(lowSingle.compactSummary, "15%")
        XCTAssertEqual(lowSingle.batterySymbolName, "battery.25percent")

        let invalid = BluetoothBatteryInfo(singlePercent: 255, leftPercent: 0, rightPercent: -1, casePercent: 101)
        XCTAssertFalse(invalid.hasAnyReading)
        XCTAssertNil(invalid.primaryPercent)
        XCTAssertNil(invalid.compactSummary)
    }

    func testAddressNormalizationAndBatteryMerge() {
        XCTAssertEqual(BluetoothDevicePolicy.normalizeAddress("AA-BB-CC-DD-EE-FF"), "aa:bb:cc:dd:ee:ff")
        XCTAssertEqual(BluetoothDevicePolicy.normalizeAddress("  aabbccddeeff "), "aa:bb:cc:dd:ee:ff")
        XCTAssertEqual(BluetoothDevicePolicy.normalizeAddress("11:22:33:44:55:66"), "11:22:33:44:55:66")

        let mergedFromIORegistry = BluetoothDevicePolicy.mergeBatteryReadings(
            ioBluetoothBattery: nil,
            ioRegistryByAddress: ["aa:bb:cc:dd:ee:ff": 72],
            ioRegistryByProductName: [:],
            plistCacheByAddress: [:],
            deviceAddress: "AA-BB-CC-DD-EE-FF",
            deviceName: "Magic Mouse"
        )
        XCTAssertEqual(mergedFromIORegistry?.singlePercent, 72)

        let mergedFromProductName = BluetoothDevicePolicy.mergeBatteryReadings(
            ioBluetoothBattery: nil,
            ioRegistryByAddress: [:],
            ioRegistryByProductName: ["magic keyboard": 54],
            plistCacheByAddress: [:],
            deviceAddress: "11:22:33:44:55:66",
            deviceName: "Magic Keyboard"
        )
        XCTAssertEqual(mergedFromProductName?.singlePercent, 54)

        let mergedAirPods = BluetoothDevicePolicy.mergeBatteryReadings(
            ioBluetoothBattery: BluetoothBatteryInfo(leftPercent: 80, rightPercent: 75),
            ioRegistryByAddress: [:],
            ioRegistryByProductName: [:],
            plistCacheByAddress: [
                "aa:bb:cc:dd:ee:ff": BluetoothBatteryInfo(leftPercent: 50, rightPercent: 50, casePercent: 45)
            ],
            deviceAddress: "aa:bb:cc:dd:ee:ff",
            deviceName: "AirPods Pro"
        )
        XCTAssertEqual(mergedAirPods?.leftPercent, 80)
        XCTAssertEqual(mergedAirPods?.rightPercent, 75)
        XCTAssertEqual(mergedAirPods?.casePercent, 45)
    }

    func testParseBluetoothPlistCache() throws {
        let plistDict: [String: Any] = [
            "DeviceCache": [
                "AA-BB-CC-DD-EE-01": [
                    "Name": "AirPods Pro",
                    "BatteryPercentLeft": 95,
                    "BatteryPercentRight": 90,
                    "BatteryPercentCase": 70
                ],
                "AA-BB-CC-DD-EE-02": [
                    "Name": "Magic Mouse",
                    "BatteryPercent": 42
                ],
                "AA-BB-CC-DD-EE-03": [
                    "Name": "Old Keyboard",
                    "BatteryPercent": 255
                ]
            ]
        ]

        let data = try PropertyListSerialization.data(fromPropertyList: plistDict, format: .xml, options: 0)
        let parsed = BluetoothDevicePolicy.parseBluetoothPlistCache(data: data)

        XCTAssertEqual(parsed["aa:bb:cc:dd:ee:01"]?.leftPercent, 95)
        XCTAssertEqual(parsed["aa:bb:cc:dd:ee:01"]?.rightPercent, 90)
        XCTAssertEqual(parsed["aa:bb:cc:dd:ee:01"]?.casePercent, 70)
        XCTAssertEqual(parsed["aa:bb:cc:dd:ee:02"]?.singlePercent, 42)
        XCTAssertNil(parsed["aa:bb:cc:dd:ee:03"])
    }

    // MARK: - Sorting, Selection & Formatting

    func testDeviceSortingAndMenuBarBatterySelection() {
        let keyboard = BluetoothDeviceInfo(
            address: "00:00:00:00:00:01",
            name: "Magic Keyboard",
            isConnected: true,
            battery: BluetoothBatteryInfo(singlePercent: 80)
        )
        let airPods = BluetoothDeviceInfo(
            address: "00:00:00:00:00:02",
            name: "AirPods Pro",
            isConnected: true,
            battery: BluetoothBatteryInfo(leftPercent: 30, rightPercent: 25, casePercent: 60)
        )
        let speaker = BluetoothDeviceInfo(
            address: "00:00:00:00:00:03",
            name: "JBL Speaker",
            isConnected: false
        )

        let sorted = BluetoothDevicePolicy.sortDevices([speaker, keyboard, airPods])
        XCTAssertEqual(sorted.map(\.name), ["AirPods Pro", "Magic Keyboard", "JBL Speaker"])

        // Without preferred device, picks lowest battery connected device (AirPods 25%).
        let autoPicked = BluetoothDevicePolicy.selectMenuBarBatteryDevice(from: sorted, preferredAddress: nil)
        XCTAssertEqual(autoPicked?.address, airPods.address)

        // With preferred device, honors pinned device when connected.
        let pinnedPicked = BluetoothDevicePolicy.selectMenuBarBatteryDevice(
            from: sorted,
            preferredAddress: "00-00-00-00-00-01"
        )
        XCTAssertEqual(pinnedPicked?.address, keyboard.address)

        let snapshot = BluetoothSnapshot(
            isHardwareAvailable: true,
            isPoweredOn: true,
            authorization: .allowed,
            devices: sorted
        )

        XCTAssertNil(
            BluetoothDevicePolicy.formatMenuBarTitle(
                snapshot: snapshot,
                configuration: BluetoothConfiguration(menuBarStyle: .iconOnly)
            )
        )
        XCTAssertEqual(
            BluetoothDevicePolicy.formatMenuBarTitle(
                snapshot: snapshot,
                configuration: BluetoothConfiguration(menuBarStyle: .connectedCount)
            ),
            "2"
        )
        XCTAssertEqual(
            BluetoothDevicePolicy.formatMenuBarTitle(
                snapshot: snapshot,
                configuration: BluetoothConfiguration(menuBarStyle: .batteryPercent)
            ),
            "25%"
        )
        XCTAssertEqual(
            BluetoothDevicePolicy.formatMenuBarTitle(
                snapshot: snapshot,
                configuration: BluetoothConfiguration(menuBarStyle: .deviceAndBattery)
            ),
            "AirPods Pro 25%"
        )

        let poweredOff = BluetoothSnapshot(isHardwareAvailable: true, isPoweredOn: false, authorization: .allowed)
        XCTAssertEqual(
            BluetoothDevicePolicy.formatMenuBarTitle(
                snapshot: poweredOff,
                configuration: BluetoothConfiguration(menuBarStyle: .batteryPercent)
            ),
            "Off"
        )
        XCTAssertEqual(
            BluetoothDevicePolicy.formatStatusLine(snapshot: poweredOff, isEnabled: true),
            "Bluetooth Off"
        )
    }

    // MARK: - Configuration

    func testConfigurationCodableRoundTripAndFallbacks() throws {
        let defaults = BluetoothConfiguration()
        XCTAssertTrue(defaults.isEnabled)
        XCTAssertEqual(defaults.menuBarStyle, .iconOnly)
        XCTAssertTrue(defaults.showDisconnectedDevices)
        XCTAssertEqual(defaults.lowBatteryWarningThreshold, 20)
        XCTAssertNil(defaults.pinnedDeviceAddress)
        XCTAssertNil(defaults.togglePowerShortcut)
        XCTAssertFalse(defaults.openDirectActionTogglesPower)

        var custom = BluetoothConfiguration(
            isEnabled: false,
            menuBarStyle: .deviceAndBattery,
            showDisconnectedDevices: false,
            lowBatteryWarningThreshold: 1,
            pinnedDeviceAddress: "AA-BB-CC-DD-EE-FF",
            togglePowerShortcut: GlobalHotkey(keyCode: 11, modifiers: [.option, .command]),
            openDirectActionTogglesPower: true
        )
        XCTAssertEqual(custom.lowBatteryWarningThreshold, BluetoothConfiguration.minLowBatteryThreshold)
        XCTAssertEqual(custom.pinnedDeviceAddress, "aa:bb:cc:dd:ee:ff")

        custom.lowBatteryWarningThreshold = 99
        XCTAssertEqual(custom.lowBatteryWarningThreshold, BluetoothConfiguration.maxLowBatteryThreshold)

        let data = try JSONEncoder().encode(custom)
        let decoded = try JSONDecoder().decode(BluetoothConfiguration.self, from: data)
        XCTAssertEqual(decoded, custom)

        let empty = try JSONDecoder().decode(BluetoothConfiguration.self, from: Data("{}".utf8))
        XCTAssertEqual(empty, BluetoothConfiguration())

        let bogus = """
        {
            "menuBarStyle": "nonexistent",
            "lowBatteryWarningThreshold": -10,
            "pinnedDeviceAddress": "   "
        }
        """
        let fallback = try JSONDecoder().decode(BluetoothConfiguration.self, from: Data(bogus.utf8))
        XCTAssertEqual(fallback.menuBarStyle, .iconOnly)
        XCTAssertEqual(fallback.lowBatteryWarningThreshold, BluetoothConfiguration.minLowBatteryThreshold)
        XCTAssertNil(fallback.pinnedDeviceAddress)
    }

    func testSnapshotEqualityIgnoresFetchTime() {
        let first = BluetoothSnapshot(isPoweredOn: true, lastUpdatedAt: Date(timeIntervalSince1970: 1))
        let later = BluetoothSnapshot(isPoweredOn: true, lastUpdatedAt: Date(timeIntervalSince1970: 2))
        XCTAssertEqual(first, later)
        XCTAssertNotEqual(first, BluetoothSnapshot(isPoweredOn: false, lastUpdatedAt: first.lastUpdatedAt))
    }
}
